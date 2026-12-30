import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox
import AudioToolbox

public final class VideoExportEngine: @unchecked Sendable {
    public static let shared = VideoExportEngine()

    private static let registerProCodecsOnce: Void = {
        VTRegisterProfessionalVideoWorkflowVideoDecoders()
        VTRegisterProfessionalVideoWorkflowVideoEncoders()
    }()

    private let controlLock = NSLock()
    private var isCancelledFlag: Bool = false
    private var activeReader: AVAssetReader?
    private var activeWriter: AVAssetWriter?

    private init() {}

    public func cancel() {
        controlLock.lock()
        isCancelledFlag = true
        let reader = activeReader
        controlLock.unlock()
        reader?.cancelReading()
    }

    private func resetCancellation() {
        controlLock.lock()
        isCancelledFlag = false
        controlLock.unlock()
    }

    private func isCancelled() -> Bool {
        controlLock.lock()
        let flag = isCancelledFlag
        controlLock.unlock()
        return flag
    }

    private func setActiveHandles(reader: AVAssetReader?, writer: AVAssetWriter?) {
        controlLock.lock()
        activeReader = reader
        activeWriter = writer
        controlLock.unlock()
    }

    public func exportTimeline(
        _ timeline: TimelineModel,
        settings rawSettings: VideoExportSettings,
        progressHandler: @escaping @Sendable (VideoExportProgress) -> Void
    ) async throws -> [VideoExportJobResult] {
        _ = Self.registerProCodecsOnce
        resetCancellation()

        let settings = rawSettings.normalized()
        let jobs = settings.resolvedExportJobs(for: timeline)
        guard !jobs.isEmpty else {
            throw VideoExportError.incompatibleConfiguration("Nessun job di esportazione generabile.")
        }

        // Snapshot immutabile della LUT all'avvio: immune a toggle utente durante il rendering.
        let frozenLUT: LUTParameters?
        switch settings.lutMode {
        case .followViewer:
            frozenLUT = LUTEngine.shared.currentLUTParameters()
        case .forceEnabled:
            frozenLUT = LUTEngine.shared.configuredLUTParameters()
        case .bypass:
            frozenLUT = nil
        }

        let destinationFolder = settings.outputFolderURL
        try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        let batchStart = CFAbsoluteTimeGetCurrent()
        var results: [VideoExportJobResult] = []
        results.reserveCapacity(jobs.count)

        DebugLogger.shared.log(
            "Avvio export standalone (\(jobs.count) file) — container: .\(settings.container.fileExtension), codec: \(settings.container.isAudioOnly ? settings.audioFormat.rawValue : settings.videoCodec.shortLabel), media originali: \(settings.useOriginalMedia)",
            level: .info
        )

        if settings.container.isAudioOnly || settings.audioFormat != .none {
            try await VoiceIsolationEngine.shared.prepareCacheForExport(timeline: timeline) { viProgress, statusText in
                progressHandler(VideoExportProgress(
                    jobIndex: 0,
                    jobCount: jobs.count,
                    jobLabel: jobs.first?.label ?? "Audio",
                    jobProgress: viProgress * 0.12,
                    overallProgress: 0.0,
                    currentFPS: 0.0,
                    elapsedSeconds: CFAbsoluteTimeGetCurrent() - batchStart,
                    etaSeconds: nil,
                    statusText: statusText
                ))
            }
            if isCancelled() || Task.isCancelled {
                throw VideoExportError.cancelled
            }
            try await AudioDuckerEngine.shared.prepareCacheForExport(timeline: timeline) { dkProgress, statusText in
                progressHandler(VideoExportProgress(
                    jobIndex: 0,
                    jobCount: jobs.count,
                    jobLabel: jobs.first?.label ?? "Audio",
                    jobProgress: 0.12 + dkProgress * 0.05,
                    overallProgress: 0.0,
                    currentFPS: 0.0,
                    elapsedSeconds: CFAbsoluteTimeGetCurrent() - batchStart,
                    etaSeconds: nil,
                    statusText: statusText
                ))
            }
            if isCancelled() || Task.isCancelled {
                throw VideoExportError.cancelled
            }
        }

        if !settings.container.isAudioOnly {
            try await VideoStabilizationEngine.shared.prepareCacheForExport(timeline: timeline) { stabProgress, statusText in
                progressHandler(VideoExportProgress(
                    jobIndex: 0,
                    jobCount: jobs.count,
                    jobLabel: jobs.first?.label ?? "Video",
                    jobProgress: stabProgress * 0.15,
                    overallProgress: 0.0,
                    currentFPS: 0.0,
                    elapsedSeconds: CFAbsoluteTimeGetCurrent() - batchStart,
                    etaSeconds: nil,
                    statusText: statusText
                ))
            }
            if isCancelled() || Task.isCancelled {
                throw VideoExportError.cancelled
            }
        }

        for (jobIdx, job) in jobs.enumerated() {
            if isCancelled() || Task.isCancelled {
                throw VideoExportError.cancelled
            }

            let result = try await exportSingleJob(
                timeline: timeline,
                job: job,
                jobIndex: jobIdx,
                jobCount: jobs.count,
                batchStart: batchStart,
                settings: settings,
                frozenLUT: frozenLUT,
                progressHandler: progressHandler
            )
            results.append(result)
        }

        DebugLogger.shared.log("Export standalone completato: \(results.count) file esportati.", level: .info)
        return results
    }

    private func exportSingleJob(
        timeline: TimelineModel,
        job: VideoExportJobSpec,
        jobIndex: Int,
        jobCount: Int,
        batchStart: CFAbsoluteTime,
        settings: VideoExportSettings,
        frozenLUT: LUTParameters?,
        progressHandler: @escaping @Sendable (VideoExportProgress) -> Void
    ) async throws -> VideoExportJobResult {
        let jobStart = CFAbsoluteTimeGetCurrent()
        let isAudioOnly = settings.container.isAudioOnly
        let wantsAudio = isAudioOnly || settings.audioFormat != .none

        let resolvedTL = timeline.materializedForExport(resolvingSlot: job.slot)
        let (composition, videoComp, audioMix) = try await CompositionEngine.shared.buildComposition(
            from: resolvedTL,
            forcedSlot: .primary,
            preferOriginalMedia: settings.useOriginalMedia,
            overrideRenderSize: isAudioOnly ? nil : job.targetSize,
            overrideFrameDuration: isAudioOnly ? nil : job.frameDuration,
            renderMode: .offlineExport(lutParameters: frozenLUT),
            useHighBitDepthCompositor: !isAudioOnly && settings.videoCodec.isHighBitDepth,
            includeVideo: !isAudioOnly,
            includeAudio: wantsAudio
        )

        let compDuration = composition.duration
        let compDurationSec = CMTimeGetSeconds(compDuration)
        guard compDurationSec.isFinite && compDurationSec > 0.01 else {
            throw VideoExportError.emptyTimeline
        }

        // Calcola intervallo di esportazione (intera timeline o custom)
        let exportRange: CMTimeRange
        if settings.rangeMode == .customRange {
            let startSec = max(0.0, min(compDurationSec, settings.customStartSeconds.isFinite ? settings.customStartSeconds : 0.0))
            let endSec = max(0.0, min(compDurationSec, settings.customEndSeconds.isFinite ? settings.customEndSeconds : compDurationSec))
            let spanSec = endSec - startSec
            guard spanSec >= 0.04 else {
                throw VideoExportError.invalidTimeRange
            }
            let startT = CMTime(seconds: startSec, preferredTimescale: 60000)
            let durT = CMTime(seconds: spanSec, preferredTimescale: 60000)
            exportRange = CMTimeRange(start: startT, duration: durT)
        } else {
            exportRange = CMTimeRange(start: .zero, duration: compDuration)
        }

        let rangeStartSec = CMTimeGetSeconds(exportRange.start)
        let rangeDurationSec = max(0.04, CMTimeGetSeconds(exportRange.duration))

        let videoTracks = isAudioOnly ? [] : (try await composition.loadTracks(withMediaType: .video))
        let audioTracks = wantsAudio ? (try await composition.loadTracks(withMediaType: .audio)) : []

        if !isAudioOnly {
            guard !videoTracks.isEmpty else {
                throw VideoExportError.noVideoTracks
            }
            guard videoComp != nil else {
                throw VideoExportError.cannotCreateComposition
            }
        } else if audioTracks.isEmpty {
            throw VideoExportError.noAudioTracks
        }

        // Scrive su file temporaneo nella stessa directory e sostituisce il file finale solo a scrittura completata.
        let parentDir = job.outputURL.deletingLastPathComponent()
        let stem = job.outputURL.deletingPathExtension().lastPathComponent
        let ext = settings.container.fileExtension
        let tempURL = parentDir.appendingPathComponent(".\(stem)_vision_tmp_\(UUID().uuidString.prefix(8)).\(ext)")
        if FileManager.default.fileExists(atPath: tempURL.path) {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let reader = try AVAssetReader(asset: composition)
        if settings.rangeMode == .customRange {
            reader.timeRange = exportRange
        }

        var readerVideoOutput: AVAssetReaderVideoCompositionOutput?
        if !isAudioOnly, let vComp = videoComp {
            let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: nil)
            vOut.videoComposition = vComp
            vOut.alwaysCopiesSampleData = false
            guard reader.canAdd(vOut) else {
                throw VideoExportError.cannotStartReading("Impossibile collegare l'output video della composizione.")
            }
            reader.add(vOut)
            readerVideoOutput = vOut
        }

        var readerAudioOutput: AVAssetReaderAudioMixOutput?
        if wantsAudio && !audioTracks.isEmpty {
            let readerAudioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: settings.audioSampleRate.rawValue,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let aOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: readerAudioSettings)
            aOut.audioMix = audioMix
            aOut.alwaysCopiesSampleData = false
            guard reader.canAdd(aOut) else {
                throw VideoExportError.cannotStartReading("Impossibile collegare l'output audio della composizione.")
            }
            reader.add(aOut)
            readerAudioOutput = aOut
        }

        let writer = try AVAssetWriter(outputURL: tempURL, fileType: settings.container.avFileType)
        writer.shouldOptimizeForNetworkUse = settings.optimizeForNetworkUse && settings.container.supportsNetworkOptimization

        var writerVideoInput: AVAssetWriterInput?
        if readerVideoOutput != nil {
            let targetW = max(64, Int(job.targetSize.width.rounded()))
            let targetH = max(64, Int(job.targetSize.height.rounded()))
            let videoSettings = Self.makeVideoOutputSettings(
                settings: settings,
                width: targetW,
                height: targetH,
                fps: job.fps
            )
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(vIn) else {
                try? FileManager.default.removeItem(at: tempURL)
                throw VideoExportError.incompatibleConfiguration("Codec \(settings.videoCodec.shortLabel) non accettato dal contenitore .\(ext).")
            }
            writer.add(vIn)
            writerVideoInput = vIn
        }

        var writerAudioInput: AVAssetWriterInput?
        if readerAudioOutput != nil {
            let audioSettings = Self.makeAudioOutputSettings(settings: settings)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aIn.expectsMediaDataInRealTime = false
            guard writer.canAdd(aIn) else {
                try? FileManager.default.removeItem(at: tempURL)
                throw VideoExportError.incompatibleConfiguration("Formato audio \(settings.audioFormat.rawValue) non accettato dal contenitore .\(ext).")
            }
            writer.add(aIn)
            writerAudioInput = aIn
        }

        guard writerVideoInput != nil || writerAudioInput != nil else {
            try? FileManager.default.removeItem(at: tempURL)
            throw VideoExportError.emptyTimeline
        }

        setActiveHandles(reader: reader, writer: writer)
        defer { setActiveHandles(reader: nil, writer: nil) }

        guard writer.startWriting() else {
            let errMsg = writer.error?.localizedDescription ?? "errore sconosciuto"
            try? FileManager.default.removeItem(at: tempURL)
            throw VideoExportError.cannotStartWriting(errMsg)
        }

        guard reader.startReading() else {
            let errMsg = reader.error?.localizedDescription ?? "errore sconosciuto"
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: tempURL)
            throw VideoExportError.cannotStartReading(errMsg)
        }

        writer.startSession(atSourceTime: exportRange.start)

        // Progresso iniziale del job
        progressHandler(VideoExportProgress(
            jobIndex: jobIndex,
            jobCount: jobCount,
            jobLabel: job.label,
            jobProgress: 0.0,
            overallProgress: Double(jobIndex) / Double(jobCount),
            currentFPS: 0.0,
            elapsedSeconds: CFAbsoluteTimeGetCurrent() - batchStart,
            etaSeconds: nil,
            statusText: "[\(jobIndex + 1)/\(jobCount)] Preparazione \(job.label)..."
        ))

        let videoQueue = DispatchQueue(label: "com.vision.export.video", qos: .userInitiated)
        let audioQueue = DispatchQueue(label: "com.vision.export.audio", qos: .userInitiated)
        let notifyQueue = DispatchQueue(label: "com.vision.export.notify", qos: .userInitiated)

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                let stateLock = NSLock()
                var videoFinished = false
                var audioFinished = false
                var appendError: Error? = nil
                var videoProgress: Double = 0.0
                var audioProgress: Double = 0.0
                var framesWritten: Int64 = 0
                var lastReportTime: CFAbsoluteTime = 0.0

                let hasVideoTrack = (readerVideoOutput != nil && writerVideoInput != nil)

                func emitProgressIfNeeded(force: Bool = false) {
                    let now = CFAbsoluteTimeGetCurrent()
                    let snapshot: (jobProg: Double, fps: Double, shouldSend: Bool) = {
                        stateLock.lock()
                        defer { stateLock.unlock() }
                        let prog = hasVideoTrack ? videoProgress : audioProgress
                        let should = force || (now - lastReportTime) >= 0.06 || prog >= 1.0
                        if !should { return (prog, 0.0, false) }
                        lastReportTime = now
                        let jobElapsed = max(0.05, now - jobStart)
                        let fps = Double(framesWritten) / jobElapsed
                        return (prog, fps, true)
                    }()

                    guard snapshot.shouldSend else { return }
                    let clampedJob = max(0.0, min(1.0, snapshot.jobProg))
                    let overall = (Double(jobIndex) + clampedJob) / Double(jobCount)
                    let totalElapsed = max(0.01, now - batchStart)
                    let eta: Double? = overall > 0.02
                        ? max(0.0, totalElapsed * (1.0 - overall) / overall)
                        : nil

                    let pct = Int((clampedJob * 100.0).rounded())
                    let prefix = jobCount > 1 ? "[\(jobIndex + 1)/\(jobCount)] " : ""
                    let text: String
                    if hasVideoTrack && snapshot.fps >= 0.5 {
                        text = String(format: "%@Esportazione %@ — %d%% • %.0f fps", prefix, job.label, pct, snapshot.fps)
                    } else {
                        text = "\(prefix)Esportazione \(job.label) — \(pct)%"
                    }

                    progressHandler(VideoExportProgress(
                        jobIndex: jobIndex,
                        jobCount: jobCount,
                        jobLabel: job.label,
                        jobProgress: clampedJob,
                        overallProgress: overall,
                        currentFPS: snapshot.fps,
                        elapsedSeconds: totalElapsed,
                        etaSeconds: eta,
                        statusText: text
                    ))
                }

                func recordErrorAndCancelReader(_ error: Error) {
                    stateLock.lock()
                    if appendError == nil {
                        appendError = error
                    }
                    stateLock.unlock()
                    reader.cancelReading()
                }

                func finishVideoOnce(_ input: AVAssetWriterInput) {
                    stateLock.lock()
                    guard !videoFinished else {
                        stateLock.unlock()
                        return
                    }
                    videoFinished = true
                    stateLock.unlock()
                    input.markAsFinished()
                    group.leave()
                }

                func finishAudioOnce(_ input: AVAssetWriterInput) {
                    stateLock.lock()
                    guard !audioFinished else {
                        stateLock.unlock()
                        return
                    }
                    audioFinished = true
                    stateLock.unlock()
                    input.markAsFinished()
                    group.leave()
                }

                if let vOut = readerVideoOutput, let vIn = writerVideoInput {
                    group.enter()
                    vIn.requestMediaDataWhenReady(on: videoQueue) { [weak self] in
                        guard let self = self else {
                            finishVideoOnce(vIn)
                            return
                        }
                        while vIn.isReadyForMoreMediaData {
                            if self.isCancelled() {
                                reader.cancelReading()
                                finishVideoOnce(vIn)
                                return
                            }
                            if let sample = vOut.copyNextSampleBuffer() {
                                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                                let relSec = max(0.0, CMTimeGetSeconds(pts) - rangeStartSec)
                                let prog = min(1.0, relSec / rangeDurationSec)

                                if !vIn.append(sample) {
                                    let err = writer.error ?? VideoExportError.exportFailed("Impossibile scrivere frame video.")
                                    recordErrorAndCancelReader(err)
                                    finishVideoOnce(vIn)
                                    return
                                }

                                stateLock.lock()
                                videoProgress = max(videoProgress, prog)
                                framesWritten += 1
                                stateLock.unlock()
                                emitProgressIfNeeded()
                            } else {
                                stateLock.lock()
                                if !self.isCancelled() && reader.status != .failed {
                                    videoProgress = 1.0
                                }
                                stateLock.unlock()
                                finishVideoOnce(vIn)
                                return
                            }
                        }
                    }
                }

                if let aOut = readerAudioOutput, let aIn = writerAudioInput {
                    group.enter()
                    aIn.requestMediaDataWhenReady(on: audioQueue) { [weak self] in
                        guard let self = self else {
                            finishAudioOnce(aIn)
                            return
                        }
                        while aIn.isReadyForMoreMediaData {
                            if self.isCancelled() {
                                reader.cancelReading()
                                finishAudioOnce(aIn)
                                return
                            }
                            if let sample = aOut.copyNextSampleBuffer() {
                                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                                let relSec = max(0.0, CMTimeGetSeconds(pts) - rangeStartSec)
                                let prog = min(1.0, relSec / rangeDurationSec)

                                if !aIn.append(sample) {
                                    let err = writer.error ?? VideoExportError.exportFailed("Impossibile scrivere campioni audio.")
                                    recordErrorAndCancelReader(err)
                                    finishAudioOnce(aIn)
                                    return
                                }

                                stateLock.lock()
                                audioProgress = max(audioProgress, prog)
                                stateLock.unlock()
                                if !hasVideoTrack {
                                    emitProgressIfNeeded()
                                }
                            } else {
                                stateLock.lock()
                                if !self.isCancelled() && reader.status != .failed {
                                    audioProgress = 1.0
                                }
                                stateLock.unlock()
                                finishAudioOnce(aIn)
                                return
                            }
                        }
                    }
                }

                group.notify(queue: notifyQueue) { [weak self] in
                    let cancelled = self?.isCancelled() ?? false
                    stateLock.lock()
                    let recordedError = appendError
                    stateLock.unlock()

                    if cancelled {
                        writer.cancelWriting()
                        continuation.resume(throwing: VideoExportError.cancelled)
                        return
                    }

                    if let recordedError = recordedError {
                        writer.cancelWriting()
                        continuation.resume(throwing: recordedError)
                        return
                    }

                    if reader.status == .failed {
                        writer.cancelWriting()
                        let err = reader.error ?? VideoExportError.exportFailed("Lettura timeline interrotta.")
                        continuation.resume(throwing: err)
                        return
                    }

                    writer.finishWriting {
                        if self?.isCancelled() == true {
                            continuation.resume(throwing: VideoExportError.cancelled)
                            return
                        }
                        if writer.status == .completed {
                            emitProgressIfNeeded(force: true)
                            continuation.resume()
                        } else if let err = writer.error {
                            continuation.resume(throwing: err)
                        } else {
                            continuation.resume(throwing: VideoExportError.exportFailed("Finalizzazione file non riuscita (stato: \(writer.status.rawValue))."))
                        }
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }

        // Sposta il file completato sulla destinazione finale
        let fm = FileManager.default
        if fm.fileExists(atPath: job.outputURL.path) {
            try fm.removeItem(at: job.outputURL)
        }
        try fm.moveItem(at: tempURL, to: job.outputURL)

        let fileSize = MediaItem.measureFileSizeBytes(at: job.outputURL) ?? 0
        let jobElapsed = max(0.01, CFAbsoluteTimeGetCurrent() - jobStart)
        return VideoExportJobResult(
            slot: job.slot,
            label: job.label,
            outputURL: job.outputURL,
            durationSeconds: rangeDurationSec,
            fileSizeBytes: fileSize,
            elapsedSeconds: jobElapsed
        )
    }

    private static func makeVideoOutputSettings(
        settings: VideoExportSettings,
        width: Int,
        height: Int,
        fps: Float
    ) -> [String: Any] {
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: LUTEngine.unifiedTransferFunctionString,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]

        var outputSettings: [String: Any] = [
            AVVideoCodecKey: settings.videoCodec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: colorProperties
        ]

        // Mai passare AVVideoCompressionPropertiesKey (bitrate / profile) a Apple ProRes.
        if !settings.videoCodec.isProRes {
            let safeFPS = max(1.0, Double(fps.isFinite ? fps : 30.0))
            let mbps = VideoExportQualityTier.recommendedVideoBitrateMbps(
                codec: settings.videoCodec,
                width: width,
                height: height,
                fps: fps,
                tier: settings.qualityTier,
                customMbps: settings.customVideoBitrateMbps
            )
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: Int((mbps * 1_000_000.0).rounded()),
                AVVideoExpectedSourceFrameRateKey: safeFPS,
                AVVideoMaxKeyFrameIntervalKey: max(1, Int((safeFPS * 2.0).rounded())),
                AVVideoAllowFrameReorderingKey: true
            ]
            if let profile = settings.videoCodec.profileLevel {
                compression[AVVideoProfileLevelKey] = profile
            }
            outputSettings[AVVideoCompressionPropertiesKey] = compression
        }

        return outputSettings
    }

    private static func makeAudioOutputSettings(settings: VideoExportSettings) -> [String: Any] {
        var stereoLayout = AudioChannelLayout()
        stereoLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let channelLayoutData = Data(bytes: &stereoLayout, count: MemoryLayout<AudioChannelLayout>.size)

        var outputSettings: [String: Any] = [
            AVSampleRateKey: settings.audioSampleRate.rawValue,
            AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: channelLayoutData
        ]

        switch settings.audioFormat {
        case .aac:
            outputSettings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            outputSettings[AVEncoderBitRateKey] = settings.aacBitrate.rawValue
        case .alac:
            outputSettings[AVFormatIDKey] = kAudioFormatAppleLossless
            outputSettings[AVEncoderBitDepthHintKey] = 24
        case .pcm24Bit:
            outputSettings[AVFormatIDKey] = kAudioFormatLinearPCM
            outputSettings[AVLinearPCMBitDepthKey] = 24
            outputSettings[AVLinearPCMIsFloatKey] = false
            outputSettings[AVLinearPCMIsBigEndianKey] = false
            outputSettings[AVLinearPCMIsNonInterleaved] = false
        case .pcm16Bit:
            outputSettings[AVFormatIDKey] = kAudioFormatLinearPCM
            outputSettings[AVLinearPCMBitDepthKey] = 16
            outputSettings[AVLinearPCMIsFloatKey] = false
            outputSettings[AVLinearPCMIsBigEndianKey] = false
            outputSettings[AVLinearPCMIsNonInterleaved] = false
        case .none:
            outputSettings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            outputSettings[AVEncoderBitRateKey] = VideoExportAACBitrate.kbps256.rawValue
        }

        return outputSettings
    }
}
