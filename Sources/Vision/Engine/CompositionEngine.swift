import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import AppKit
import Metal

public final class VisionLUTInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public struct ClipTransformSegment {
        public let clipID: UUID
        public let start: CMTime
        public let end: CMTime
        public let transform: CGAffineTransform
        public let colorGrade: ClipColorGrade
    }

    public struct TrackLayer {
        public let trackID: CMPersistentTrackID
        public let segments: [ClipTransformSegment]
        public let offlineRanges: [CMTimeRange]

        public init(trackID: CMPersistentTrackID, segments: [ClipTransformSegment], offlineRanges: [CMTimeRange] = []) {
            self.trackID = trackID
            self.segments = segments
            self.offlineRanges = offlineRanges
        }
    }

    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    public let trackLayers: [TrackLayer] // Ordered bottom-most track to top-most track

    public init(timeRange: CMTimeRange, trackLayers: [TrackLayer]) {
        self.timeRange = timeRange
        self.trackLayers = trackLayers
        self.requiredSourceTrackIDs = trackLayers.map { NSNumber(value: $0.trackID) }
        super.init()
    }
}

public final class VisionLUTCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let offlineImageLock = NSLock()
    private static var cachedOfflineImages: [String: CIImage] = [:]

    private static func offlineImage(for size: CGSize) -> CIImage {
        let w = max(64, Int(size.width.rounded()))
        let h = max(64, Int(size.height.rounded()))
        let key = "\(w)x\(h)"
        offlineImageLock.lock()
        if let cached = cachedOfflineImages[key] {
            offlineImageLock.unlock()
            return cached
        }
        offlineImageLock.unlock()

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 32
        )

        var builtImage: CIImage?
        if let rep = rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let cg = nsCtx.cgContext

            cg.setFillColor(NSColor(calibratedRed: 0.14, green: 0.02, blue: 0.03, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))

            let barH = max(8.0, CGFloat(h) * 0.018)
            cg.setFillColor(NSColor(calibratedRed: 0.85, green: 0.16, blue: 0.18, alpha: 0.95).cgColor)
            cg.fill(CGRect(x: 0, y: CGFloat(h) - barH, width: CGFloat(w), height: barH))
            cg.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: barH))

            let titleSize = max(18.0, min(96.0, CGFloat(h) * 0.075))
            let subSize = max(11.0, min(32.0, titleSize * 0.34))

            let titlePara = NSMutableParagraphStyle()
            titlePara.alignment = .center
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: titleSize, weight: .heavy),
                .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.28, alpha: 1.0),
                .paragraphStyle: titlePara
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: subSize, weight: .semibold),
                .foregroundColor: NSColor(calibratedWhite: 0.86, alpha: 0.9),
                .paragraphStyle: titlePara
            ]

            let titleStr = "MEDIA OFFLINE" as NSString
            let subStr = "File sorgente non disponibile su disco" as NSString
            let tSz = titleStr.size(withAttributes: titleAttrs)
            let sSz = subStr.size(withAttributes: subAttrs)
            let totalH = tSz.height + sSz.height + 8
            let startY = (CGFloat(h) - totalH) * 0.5
            subStr.draw(in: CGRect(x: 20, y: startY, width: CGFloat(w) - 40, height: sSz.height + 4), withAttributes: subAttrs)
            titleStr.draw(in: CGRect(x: 20, y: startY + sSz.height + 8, width: CGFloat(w) - 40, height: tSz.height + 4), withAttributes: titleAttrs)

            NSGraphicsContext.restoreGraphicsState()
            if let cgImg = rep.cgImage {
                builtImage = CIImage(cgImage: cgImg)
            }
        }

        let finalImg = builtImage ?? CIImage(color: CIColor(red: 0.25, green: 0.03, blue: 0.04, alpha: 1.0))
            .cropped(to: CGRect(origin: .zero, size: size))
        offlineImageLock.lock()
        cachedOfflineImages[key] = finalImg
        offlineImageLock.unlock()
        return finalImg
    }

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf]]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func cancelAllPendingVideoCompositionRequests() {}

    public func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = asyncVideoCompositionRequest.videoCompositionInstruction as? VisionLUTInstruction else {
                asyncVideoCompositionRequest.finishCancelledRequest()
                return
            }

            guard let dstBuffer = asyncVideoCompositionRequest.renderContext.newPixelBuffer() else {
                asyncVideoCompositionRequest.finish(with: NSError(domain: "VisionLUTCompositor", code: -1))
                return
            }

            let renderSize = asyncVideoCompositionRequest.renderContext.size
            let renderRect = CGRect(origin: .zero, size: renderSize)
            let compTime = asyncVideoCompositionRequest.compositionTime

            var composited = CIImage(color: CIColor.black).cropped(to: renderRect)

            for layer in instruction.trackLayers {
                if layer.offlineRanges.contains(where: { CMTimeRangeContainsTime($0, time: compTime) }) {
                    composited = Self.offlineImage(for: renderSize).composited(over: composited)
                    continue
                }

                guard let seg = layer.segments.first(where: {
                    CMTimeCompare(compTime, $0.start) >= 0 && CMTimeCompare(compTime, $0.end) < 0
                }) ?? layer.segments.first(where: {
                    CMTimeCompare(compTime, $0.start) >= 0 && CMTimeCompare(compTime, $0.end) <= 0
                }) else {
                    continue
                }

                guard let srcBuffer = asyncVideoCompositionRequest.sourceFrame(byTrackID: layer.trackID) else {
                    continue
                }

                var srcImg = LUTEngine.makeUnColorManagedImage(cvPixelBuffer: srcBuffer)
                let liveGrade = LUTEngine.shared.resolvedColorGrade(for: seg.clipID, fallback: seg.colorGrade)
                if !liveGrade.isIdentity {
                    srcImg = LUTEngine.applyGrade(liveGrade, to: srcImg).cropped(to: srcImg.extent)
                }
                let srcExtent = srcImg.extent
                let toTopLeft = CGAffineTransform(translationX: 0, y: srcExtent.height).scaledBy(x: 1, y: -1)
                let backToBottomLeft = CGAffineTransform(translationX: 0, y: renderSize.height).scaledBy(x: 1, y: -1)
                let ciTransform = toTopLeft.concatenating(seg.transform).concatenating(backToBottomLeft)
                let transformed = srcImg.transformed(by: ciTransform)
                composited = transformed.composited(over: composited)
            }

            if let lutParams = LUTEngine.shared.currentLUTParameters() {
                composited = LUTEngine.apply(lutParams, to: composited.clampedToExtent()).cropped(to: renderRect)
            } else {
                composited = composited.cropped(to: renderRect)
            }

            LUTEngine.unColorManagedCIContext.render(composited, to: dstBuffer, bounds: renderRect, colorSpace: nil)
            LUTEngine.applyOutputColorAttachments(to: dstBuffer)
            if VectorscopeEngine.shared.isVisible {
                VectorscopeEngine.shared.submitFrame(ciImage: composited, extent: renderRect)
            }
            asyncVideoCompositionRequest.finish(withComposedVideoFrame: dstBuffer)
        }
    }
}

public final class CompositionEngine {
    public static let shared = CompositionEngine()

    public struct CachedAssetMetadata {
        public let asset: AVURLAsset
        public let videoTrack: AVAssetTrack?
        public let naturalSize: CGSize
        public let preferredTransform: CGAffineTransform
        public let audioTracks: [AVAssetTrack]
    }

    private var metadataCache: [URL: CachedAssetMetadata] = [:]
    private let cacheLock = NSLock()
    private var offlineBlankVideoURL: URL?

    public init() {}

    private func getCachedOfflineURL() -> URL? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = offlineBlankVideoURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        return nil
    }

    private func setCachedOfflineURL(_ url: URL) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        offlineBlankVideoURL = url
    }

    private func ensureOfflineBlankVideoURL() async -> URL? {
        if let existing = getCachedOfflineURL() {
            return existing
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vision_offline_blank_v1.mov")
        if FileManager.default.fileExists(atPath: url.path) {
            setCachedOfflineURL(url)
            return url
        }

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64
            ]
        )
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        if let buffer = pb {
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * 64)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            adaptor.append(buffer, withPresentationTime: .zero)
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            adaptor.append(buffer, withPresentationTime: CMTime(value: 1, timescale: 25))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { return nil }
        setCachedOfflineURL(url)
        return url
    }

    private func getCachedMetadata(for url: URL) -> CachedAssetMetadata? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return metadataCache[url]
    }

    private func setCachedMetadata(_ metadata: CachedAssetMetadata, for url: URL) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        metadataCache[url] = metadata
    }

    /// Preloads and caches track metadata in memory to guarantee 0ms rebuild latency during trimming and editing
    public func preloadMetadata(for url: URL) async {
        _ = try? await getMetadata(for: url)
    }

    private func getMetadata(for url: URL) async throws -> CachedAssetMetadata {
        if let cached = getCachedMetadata(for: url) {
            return cached
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let videoTrack = vTracks.first

        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        if let vt = videoTrack {
            naturalSize = try await vt.load(.naturalSize)
            preferredTransform = try await vt.load(.preferredTransform)
        } else {
            naturalSize = .zero
            preferredTransform = .identity
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let metadata = CachedAssetMetadata(
            asset: asset,
            videoTrack: videoTrack,
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            audioTracks: audioTracks
        )

        setCachedMetadata(metadata, for: url)
        return metadata
    }

    public func buildComposition(from model: TimelineModel) async throws -> (AVComposition, AVVideoComposition?, AVAudioMix?) {
        let startTime = CFAbsoluteTimeGetCurrent()
        let composition = AVMutableComposition()
        
        let renderSize = model.format.size
        let frameRate: Float = model.format.fps

        var compVideoTracks: [Int: AVMutableCompositionTrack] = [:]
        var clipTransforms: [Int: [(clipID: UUID, start: CMTime, end: CMTime, transform: CGAffineTransform, colorGrade: ClipColorGrade)]] = [:]
        var offlineVideoRanges: [Int: [CMTimeRange]] = [:]
        var audioMixParameters: [AVMutableAudioMixInputParameters] = []
        var totalClipsCount = 0
        var urlExistsCache: [URL: Bool] = [:]

        LUTEngine.shared.syncLiveColorGrades(from: model.videoTracks)

        func fileExistsCached(_ url: URL) -> Bool {
            if let cached = urlExistsCache[url] { return cached }
            let exists = FileManager.default.fileExists(atPath: url.path)
            urlExistsCache[url] = exists
            return exists
        }

        // 1. Populate Video Tracks that have clips and are enabled
        for track in model.videoTracks {
            guard track.isEnabled else { continue }
            guard !track.clips.isEmpty else { continue }
            
            guard let compTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            compVideoTracks[track.id] = compTrack
            clipTransforms[track.id] = []
            offlineVideoRanges[track.id] = []

            for clip in track.clips {
                guard clip.isEnabled else { continue }
                let effURL = clip.mediaItem.effectiveURL
                let isAvailable = !clip.isOrphan && fileExistsCached(effURL)
                if !isAvailable {
                    DebugLogger.shared.log("Media offline per '\(clip.mediaItem.name)' in V\(track.id + 1)", level: .warning)
                    if let blankURL = await ensureOfflineBlankVideoURL(),
                       let blankMeta = try? await getMetadata(for: blankURL),
                       let blankTrack = blankMeta.videoTrack {
                        let baseRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 25))
                        if (try? compTrack.insertTimeRange(baseRange, of: blankTrack, at: clip.timelineStart)) != nil {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: baseRange.duration)
                            compTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }
                    }
                    offlineVideoRanges[track.id]?.append(CMTimeRange(start: clip.timelineStart, duration: clip.duration))
                    totalClipsCount += 1
                    continue
                }
                totalClipsCount += 1
                do {
                    let metadata = try await getMetadata(for: effURL)
                    if let videoTrack = metadata.videoTrack {
                        try compTrack.insertTimeRange(
                            clip.sourceTimeRange,
                            of: videoTrack,
                            at: clip.timelineStart
                        )

                        if clip.speed != 1.0 && clip.speed > 0 {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                            compTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }

                        // Calculate frame transform for orientation and aspect-fit into project resolution
                        let transform = makeTransform(
                            naturalSize: metadata.naturalSize,
                            preferredTransform: metadata.preferredTransform,
                            orientationAngle: clip.orientation.radians,
                            renderSize: renderSize
                        )
                        let grade = clip.colorGrade
                        clipTransforms[track.id]?.append((
                            clipID: clip.id,
                            start: clip.timelineStart,
                            end: clip.timelineEnd,
                            transform: transform,
                            colorGrade: grade
                        ))
                    }
                } catch {
                    DebugLogger.shared.log("ERRORE inserimento video '\(clip.mediaItem.name)': \(error)", level: .error)
                }
            }
        }

        // 2. Populate Audio Tracks that have clips and are enabled (mute check), reusing channel tracks per TimelineTrack
        //    so 65 clips x 4 channels uses only 4 composition tracks instead of 260 parallel pipelines.
        for track in model.audioTracks {
            guard track.isEnabled else { continue }
            guard !track.clips.isEmpty else { continue }

            var trackAudioChannels: [AVMutableCompositionTrack] = []
            var spilloverAudioTracks: [AVMutableCompositionTrack] = []
            var audioSegmentsByTrackID: [CMPersistentTrackID: [(start: CMTime, duration: CMTime, gain: Float, fadeIn: Double, fadeOut: Double)]] = [:]

            for clip in track.clips {
                guard clip.isEnabled else { continue }
                guard !clip.isOrphan else { continue }
                let effURL = clip.mediaItem.effectiveURL
                guard fileExistsCached(effURL) else {
                    DebugLogger.shared.log("Media offline per '\(clip.mediaItem.name)' in A\(track.id + 1)", level: .warning)
                    continue
                }
                let clipGain = clip.linearGain
                let clipFadeIn = clip.fadeInSeconds
                let clipFadeOut = clip.fadeOutSeconds
                do {
                    let metadata = try await getMetadata(for: effURL)
                    for (chIdx, srcAudioTrack) in metadata.audioTracks.enumerated() {
                        let compAudioTrack: AVMutableCompositionTrack
                        if chIdx < trackAudioChannels.count {
                            compAudioTrack = trackAudioChannels[chIdx]
                        } else if let newTrack = composition.addMutableTrack(
                            withMediaType: .audio,
                            preferredTrackID: kCMPersistentTrackID_Invalid
                        ) {
                            trackAudioChannels.append(newTrack)
                            compAudioTrack = newTrack
                        } else {
                            continue
                        }

                        do {
                            try compAudioTrack.insertTimeRange(
                                clip.sourceTimeRange,
                                of: srcAudioTrack,
                                at: clip.timelineStart
                            )
                            if clip.speed != 1.0 && clip.speed > 0 {
                                let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                                compAudioTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                            }
                            audioSegmentsByTrackID[compAudioTrack.trackID, default: []].append(
                                (start: clip.timelineStart, duration: clip.duration, gain: clipGain, fadeIn: clipFadeIn, fadeOut: clipFadeOut)
                            )
                        } catch {
                            // Overlapping clip fallback on dedicated spillover track
                            if let spill = composition.addMutableTrack(
                                withMediaType: .audio,
                                preferredTrackID: kCMPersistentTrackID_Invalid
                            ) {
                                try spill.insertTimeRange(
                                    clip.sourceTimeRange,
                                    of: srcAudioTrack,
                                    at: clip.timelineStart
                                )
                                if clip.speed != 1.0 && clip.speed > 0 {
                                    let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                                    spill.scaleTimeRange(insertedRange, toDuration: clip.duration)
                                }
                                spilloverAudioTracks.append(spill)
                                audioSegmentsByTrackID[spill.trackID, default: []].append(
                                    (start: clip.timelineStart, duration: clip.duration, gain: clipGain, fadeIn: clipFadeIn, fadeOut: clipFadeOut)
                                )
                            }
                        }
                    }
                } catch {
                    DebugLogger.shared.log("ERRORE inserimento audio '\(clip.mediaItem.name)': \(error)", level: .error)
                }
            }

            for chTrack in trackAudioChannels + spilloverAudioTracks {
                let inputParam = AVMutableAudioMixInputParameters(track: chTrack)
                let segs = (audioSegmentsByTrackID[chTrack.trackID] ?? []).sorted { CMTimeCompare($0.start, $1.start) < 0 }
                if segs.isEmpty {
                    inputParam.setVolume(1.0, at: .zero)
                } else {
                    let oneTick = CMTime(value: 1, timescale: 600)
                    for seg in segs {
                        let durSec = CMTimeGetSeconds(seg.duration)
                        guard durSec > 0.01 else { continue }
                        let fadeInSec = min(max(0.0, seg.fadeIn), durSec)
                        let fadeOutSec = min(max(0.0, seg.fadeOut), max(0.0, durSec - fadeInSec))
                        let gain = max(0.0, seg.gain)
                        let segEnd = CMTimeAdd(seg.start, seg.duration)

                        var outStart: CMTime? = nil
                        var safeOutDur: CMTime = .zero
                        if fadeOutSec > 0.005 {
                            safeOutDur = max(oneTick, CMTimeSubtract(CMTime(seconds: fadeOutSec, preferredTimescale: 600), oneTick))
                            let candidateStart = CMTimeSubtract(segEnd, CMTimeAdd(safeOutDur, oneTick))
                            if CMTimeCompare(candidateStart, seg.start) >= 0 {
                                outStart = candidateStart
                            }
                        }

                        if fadeInSec > 0.005 {
                            var inDur = max(oneTick, CMTime(seconds: fadeInSec, preferredTimescale: 600))
                            if let oStart = outStart {
                                let maxIn = CMTimeSubtract(oStart, seg.start)
                                if CMTimeCompare(maxIn, oneTick) >= 0 && CMTimeCompare(inDur, maxIn) > 0 {
                                    inDur = maxIn
                                }
                            }
                            inputParam.setVolumeRamp(
                                fromStartVolume: 0.0,
                                toEndVolume: gain,
                                timeRange: CMTimeRange(start: seg.start, duration: inDur)
                            )
                        } else {
                            inputParam.setVolume(gain, at: seg.start)
                        }

                        if let oStart = outStart {
                            inputParam.setVolumeRamp(
                                fromStartVolume: gain,
                                toEndVolume: 0.0,
                                timeRange: CMTimeRange(start: oStart, duration: safeOutDur)
                            )
                        }
                    }
                }
                audioMixParameters.append(inputParam)
            }
        }

        // Build Audio Mix if active
        var audioMix: AVMutableAudioMix? = nil
        if !audioMixParameters.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioMixParameters
            audioMix = mix
        }

        // If timeline has offline audio-only clips extending beyond composition.duration, pad a silent video range so playback works
        if CMTimeCompare(composition.duration, model.totalDuration) < 0 {
            let anyOfflineAudio = model.audioTracks.contains { tr in
                tr.isEnabled && tr.clips.contains { $0.isOrphan || !fileExistsCached($0.mediaItem.effectiveURL) }
            }
            if anyOfflineAudio,
               let blankURL = await ensureOfflineBlankVideoURL(),
               let blankMeta = try? await getMetadata(for: blankURL),
               let blankTrack = blankMeta.videoTrack,
               let padTrack = compVideoTracks[0] ?? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let targetTrackId = compVideoTracks.first(where: { $0.value === padTrack })?.key ?? 0
                compVideoTracks[targetTrackId] = padTrack
                let startT = composition.duration
                let missingDur = CMTimeSubtract(model.totalDuration, startT)
                if CMTimeGetSeconds(missingDur) > 0.01 {
                    let baseRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 25))
                    if (try? padTrack.insertTimeRange(baseRange, of: blankTrack, at: startT)) != nil {
                        padTrack.scaleTimeRange(CMTimeRange(start: startT, duration: baseRange.duration), toDuration: missingDur)
                        var arr = offlineVideoRanges[targetTrackId] ?? []
                        arr.append(CMTimeRange(start: startT, duration: missingDur))
                        offlineVideoRanges[targetTrackId] = arr
                    }
                }
            }
        }

        // 3. Build Video Composition if we have active video tracks
        // composition.duration is synchronous and instant in memory!
        let totalDuration = composition.duration
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        var videoComposition: AVVideoComposition? = nil
        if CMTimeCompare(totalDuration, .zero) > 0 && !compVideoTracks.isEmpty {
            let vComp = AVMutableVideoComposition()
            vComp.renderSize = renderSize
            vComp.frameDuration = CMTime(value: 1, timescale: Int32(frameRate > 0 ? frameRate : 30))

            // Always attach VisionLUTCompositor so live Color Grading, Auto-Sat x5 boost, LUT,
            // Vectorscope, and Offline frames respond immediately without rebuilding the composition.
            var layers: [VisionLUTInstruction.TrackLayer] = []
            for track in model.videoTracks where track.isEnabled {
                if let compTrack = compVideoTracks[track.id] {
                    let segs = (clipTransforms[track.id] ?? []).map {
                        VisionLUTInstruction.ClipTransformSegment(
                            clipID: $0.clipID,
                            start: $0.start,
                            end: $0.end,
                            transform: $0.transform,
                            colorGrade: $0.colorGrade
                        )
                    }
                    let offRanges = offlineVideoRanges[track.id] ?? []
                    layers.append(VisionLUTInstruction.TrackLayer(trackID: compTrack.trackID, segments: segs, offlineRanges: offRanges))
                }
            }
            if layers.isEmpty, let firstTrack = compVideoTracks.sorted(by: { $0.key < $1.key }).first {
                let offRanges = offlineVideoRanges[firstTrack.key] ?? []
                layers.append(VisionLUTInstruction.TrackLayer(trackID: firstTrack.value.trackID, segments: [], offlineRanges: offRanges))
            }
            vComp.customVideoCompositorClass = VisionLUTCompositor.self
            vComp.instructions = [VisionLUTInstruction(timeRange: CMTimeRange(start: .zero, duration: totalDuration), trackLayers: layers)]
            videoComposition = vComp
        }

        DebugLogger.shared.log("Composizione rigenerata in \(elapsedMs)ms (\(totalClipsCount) clip su timeline)", level: .playback)

        return (composition, videoComposition, audioMix)
    }

    private func makeTransform(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        orientationAngle: Double,
        renderSize: CGSize
    ) -> CGAffineTransform {
        var t = preferredTransform
        if orientationAngle != 0 {
            let rot = CGAffineTransform(rotationAngle: CGFloat(orientationAngle))
            t = t.concatenating(rot)
        }

        let rect = CGRect(origin: .zero, size: naturalSize).applying(t)
        let normalize = CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y)
        t = t.concatenating(normalize)

        let orientedSize = rect.size
        let scaleX = renderSize.width / max(1, orientedSize.width)
        let scaleY = renderSize.height / max(1, orientedSize.height)
        let scale = min(scaleX, scaleY)

        let scaledTransform = CGAffineTransform(scaleX: scale, y: scale)
        t = t.concatenating(scaledTransform)

        let finalW = orientedSize.width * scale
        let finalH = orientedSize.height * scale
        let tx = (renderSize.width - finalW) / 2.0
        let ty = (renderSize.height - finalH) / 2.0
        let center = CGAffineTransform(translationX: tx, y: ty)
        t = t.concatenating(center)

        return t
    }

    @MainActor
    public func createPlayerItem(from model: TimelineModel) async throws -> AVPlayerItem? {
        guard CMTimeCompare(model.totalDuration, .zero) > 0 else {
            return nil
        }
        let (composition, videoComp, audioMix) = try await buildComposition(from: model)
        guard CMTimeCompare(composition.duration, .zero) > 0 else {
            return nil
        }
        let item = AVPlayerItem(asset: composition)
        if let videoComp = videoComp {
            item.videoComposition = videoComp
        }
        if let audioMix = audioMix {
            item.audioMix = audioMix
        }
        return item
    }
}
