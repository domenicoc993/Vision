import Foundation
import CoreGraphics
import CoreMedia

/// Stato live 60 fps dei parametri di stabilizzazione dentro `VisionLUTCompositor` (zero rebuild AVComposition).
public final class LiveStabilizationEngine: @unchecked Sendable {
    public static let shared = LiveStabilizationEngine()

    private let lock = NSLock()
    private var settingsByClip: [UUID: ClipStabilization] = [:]

    private init() {}

    public func sync(from model: TimelineModel) {
        var next: [UUID: ClipStabilization] = [:]
        for track in model.videoTracks {
            for clip in track.clips where clip.stabilization.isEnabled {
                next[clip.id] = clip.stabilization
            }
        }
        lock.lock()
        settingsByClip = next
        lock.unlock()
    }

    public func update(_ stabilization: ClipStabilization, for clipID: UUID) {
        lock.lock()
        settingsByClip[clipID] = stabilization.clamped()
        lock.unlock()
    }

    public func resolvedStabilization(for clipID: UUID, fallback: ClipStabilization) -> ClipStabilization {
        lock.lock()
        let entry = settingsByClip[clipID]
        lock.unlock()
        return entry ?? fallback
    }
}

/// Coordinatore singleton per Stabilizzazione Video Pro:
/// cache persistente binaria `.vstab` (`~/Library/Caches/Vision/Stabilization`), solver in memoria instant-preview,
/// deduplicazione analisi background e pre-warm unico prima dell'export `R1 + R2`.
public final class VideoStabilizationEngine: @unchecked Sendable {
    public static let shared = VideoStabilizationEngine()

    /// Provider pluggable: oggi ottico/pixel (`PixelOpticalFlowMotionProvider`),
    /// domani sostituibile/affiancabile da provider metadati Gyro Lumix.
    public var motionProvider: StabilizationMotionProvider = PixelOpticalFlowMotionProvider()

    private let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Vision/Stabilization", isDirectory: true)
    }()

    private struct JobKey: Hashable {
        let fingerprint: String
        let startMs: Int64
        let endMs: Int64
        let orientationKey: Int

        var fileName: String {
            "stab_\(fingerprint)_\(startMs)_\(endMs)_\(orientationKey).vstab"
        }
    }

    private struct SolvedCacheKey: Hashable {
        let trackFile: String
        let settings: ClipStabilization
        let rectX: Int
        let rectY: Int
        let rectW: Int
        let rectH: Int
    }

    private struct FingerprintCacheEntry {
        let value: String
        let timestamp: TimeInterval
    }

    private let lock = NSLock()
    private var fingerprintCache: [String: FingerprintCacheEntry] = [:]
    private var diskIndex: [String: [URL]] = [:] // fingerprint -> [URL .vstab]
    private var loadedTracks: [URL: StabilizationMotionTrack] = [:]
    private var solvedCache: [SolvedCacheKey: SolvedStabilizationSequence] = [:]
    private struct QueuedJob {
        let key: JobKey
        let sourceURL: URL
        let orientationRadians: Double
        let clipName: String
        let forceRecompute: Bool
    }

    private var activeTasks: [JobKey: Task<StabilizationMotionTrack, Error>] = [:]
    private var pendingQueue: [QueuedJob] = []
    private var isQueueRunning: Bool = false
    private var jobProgress: [JobKey: Double] = [:]
    private var lastErrors: [JobKey: String] = [:]
    private var cancelledKeys: Set<JobKey> = []

    private init() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        rebuildDiskIndex()
    }

    /// Usa sempre il media originale se disponibile su disco (100% cache hit tra playback ed export).
    public func sourceVideoURL(for clip: TimelineClip) -> URL {
        let raw = clip.mediaItem.url
        if FileManager.default.fileExists(atPath: raw.path) {
            return raw
        }
        return clip.mediaItem.effectiveURL
    }

    // MARK: - Cache Lookup & State

    public func cachedTrack(for clip: TimelineClip) -> StabilizationMotionTrack? {
        let url = sourceVideoURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else { return nil }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        let orientKey = orientationBucket(clip.orientation.radians)
        return findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: orientKey)?.track
    }

    /// Lookup leggero in sola memoria per il badge timeline (zero `fileExists()` e zero solver su main thread).
    public func badgeState(for clip: TimelineClip) -> StabilizationClipState {
        let rawPath = clip.mediaItem.url.standardizedFileURL.path
        let effPath = clip.mediaItem.effectiveURL.standardizedFileURL.path

        lock.lock()
        let cachedFP = fingerprintCache[rawPath]?.value ?? fingerprintCache[effPath]?.value
        lock.unlock()

        let fp: String
        if let existing = cachedFP {
            fp = existing
        } else {
            let url = sourceVideoURL(for: clip)
            guard let computed = sourceFingerprint(for: url) else {
                return .failed(message: "File sorgente non accessibile.")
            }
            fp = computed
        }

        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        let orientKey = orientationBucket(clip.orientation.radians)

        lock.lock()
        defer { lock.unlock() }
        let urls = diskIndex[fp] ?? []
        for trackURL in urls {
            guard let parsed = parseFilename(trackURL) else { continue }
            guard parsed.orientKey == orientKey,
                  parsed.startSec <= sIn + 0.05,
                  parsed.endSec >= sOut - 0.05 else {
                continue
            }
            let frameCount = loadedTracks[trackURL]?.frames.count ?? 0
            return .ready(frameCount: frameCount, appliedZoom: 1.0)
        }
        for (key, prog) in jobProgress where key.fingerprint == fp && key.orientationKey == orientKey {
            if Double(key.startMs) / 1000.0 <= sIn + 0.05 && Double(key.endMs) / 1000.0 >= sOut - 0.05 {
                return .analyzing(progress: prog)
            }
        }
        if let err = lastErrors.first(where: { (key, _) in
            key.fingerprint == fp &&
            key.orientationKey == orientKey &&
            Double(key.startMs) / 1000.0 <= sIn + 0.05 &&
            Double(key.endMs) / 1000.0 >= sOut - 0.05
        })?.value {
            return .failed(message: err)
        }
        return .idle
    }

    public func clipState(for clip: TimelineClip) -> StabilizationClipState {
        let url = sourceVideoURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else {
            return .failed(message: "File sorgente non accessibile.")
        }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        let orientKey = orientationBucket(clip.orientation.radians)

        if let found = findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: orientKey) {
            let clampedSettings = clip.stabilization.clamped()
            let trackName = found.url.lastPathComponent
            lock.lock()
            let existingSolved = solvedCache.first(where: { (key, _) in
                key.trackFile == trackName && key.settings == clampedSettings
            })?.value
            lock.unlock()
            let solved = existingSolved ?? getOrSolve(
                trackURL: found.url,
                track: found.track,
                settings: clampedSettings,
                visibleSourceRect: CGRect(x: 0, y: 0, width: 1, height: 1)
            )
            return .ready(frameCount: found.track.frames.count, appliedZoom: solved.globalAutoZoom)
        }

        lock.lock()
        defer { lock.unlock() }
        for (key, prog) in jobProgress where key.fingerprint == fp && key.orientationKey == orientKey {
            if Double(key.startMs) / 1000.0 <= sIn + 0.05 && Double(key.endMs) / 1000.0 >= sOut - 0.05 {
                return .analyzing(progress: prog)
            }
        }
        if let err = lastErrors.first(where: { (key, _) in
            key.fingerprint == fp &&
            key.orientationKey == orientKey &&
            Double(key.startMs) / 1000.0 <= sIn + 0.05 &&
            Double(key.endMs) / 1000.0 >= sOut - 0.05
        })?.value {
            return .failed(message: err)
        }
        return .idle
    }

    /// Lookup sincrono ultra-rapido chiamato da `VisionLUTCompositor.renderPane` a 60 fps.
    public func solvedFrameWarp(
        for clipID: UUID,
        sourceURL: URL,
        sourceTimeSeconds: Double,
        orientationRadians: Double,
        settings: ClipStabilization,
        visibleSourceRect: CGRect
    ) -> SolvedFrameWarp? {
        guard settings.isActive else { return nil }
        guard let fp = sourceFingerprint(for: sourceURL) else { return nil }
        let orientKey = orientationBucket(orientationRadians)
        guard let found = findCoveringTrack(
            fingerprint: fp,
            startSec: sourceTimeSeconds,
            endSec: sourceTimeSeconds,
            orientationKey: orientKey
        ) else {
            return nil
        }
        let solved = getOrSolve(
            trackURL: found.url,
            track: found.track,
            settings: settings,
            visibleSourceRect: visibleSourceRect
        )
        return solved.interpolatedWarp(at: sourceTimeSeconds)
    }

    // MARK: - Background Analysis & Export Pre-Warm

    /// Pre-analizza in batch una lista di clip mantenendo `stabilization.isEnabled` invariato (disattivato):
    /// così l'utente potrà attivarla istantaneamente in seguito senza attendere una nuova scansione.
    @discardableResult
    public func preanalyzeClips(_ clips: [TimelineClip]) -> (queued: Int, alreadyCached: Int) {
        var queued = 0
        var alreadyCached = 0
        for clip in clips where clip.mediaType == .video && !clip.isOrphan {
            let url = sourceVideoURL(for: clip)
            guard FileManager.default.fileExists(atPath: url.path),
                  let fp = sourceFingerprint(for: url) else {
                continue
            }
            let key = makeJobKey(for: clip, fingerprint: fp)
            let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
            if findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: key.orientationKey) != nil {
                alreadyCached += 1
            } else {
                enqueueSerialJob(
                    key: key,
                    sourceURL: url,
                    orientationRadians: clip.orientation.radians,
                    clipName: clip.mediaItem.name,
                    forceRecompute: false
                )
                queued += 1
            }
        }
        return (queued, alreadyCached)
    }

    /// Dopo un trim/slip/allungamento: se una clip ha già un file `.vstab` in cache (o la stabilizzazione attiva)
    /// ma il nuovo intervallo `[sourceIn, sourceOut]` esce dalla porzione già analizzata, avvia l'analisi in background.
    public func ensureCacheExtendedForEditedClips(_ clips: [TimelineClip]) {
        for clip in clips where clip.mediaType == .video && !clip.isOrphan {
            let url = sourceVideoURL(for: clip)
            guard FileManager.default.fileExists(atPath: url.path),
                  let fp = sourceFingerprint(for: url) else { continue }
            lock.lock()
            let hasAnyCachedFile = !(diskIndex[fp] ?? []).isEmpty
            lock.unlock()
            guard clip.stabilization.isEnabled || hasAnyCachedFile else { continue }

            let key = makeJobKey(for: clip, fingerprint: fp)
            let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
            if findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: key.orientationKey) == nil {
                enqueueSerialJob(
                    key: key,
                    sourceURL: url,
                    orientationRadians: clip.orientation.radians,
                    clipName: clip.mediaItem.name,
                    forceRecompute: false
                )
            }
        }
    }

    public func analyzeClip(_ clip: TimelineClip, forceRecompute: Bool = false) {
        let url = sourceVideoURL(for: clip)
        guard FileManager.default.fileExists(atPath: url.path),
              let fp = sourceFingerprint(for: url) else {
            postStateNotification(fingerprint: nil, analysisReady: false)
            return
        }
        let key = makeJobKey(for: clip, fingerprint: fp)
        if !forceRecompute {
            let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
            if findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: key.orientationKey) != nil {
                postStateNotification(fingerprint: fp, analysisReady: true)
                return
            }
        }
        enqueueSerialJob(
            key: key,
            sourceURL: url,
            orientationRadians: clip.orientation.radians,
            clipName: clip.mediaItem.name,
            forceRecompute: forceRecompute
        )
    }

    private func enqueueSerialJob(
        key: JobKey,
        sourceURL: URL,
        orientationRadians: Double,
        clipName: String,
        forceRecompute: Bool
    ) {
        lock.lock()
        if !forceRecompute && (activeTasks[key] != nil || pendingQueue.contains(where: { $0.key == key })) {
            lock.unlock()
            return
        }
        if forceRecompute {
            pendingQueue.removeAll { $0.key == key }
        }
        lastErrors.removeValue(forKey: key)
        cancelledKeys.remove(key)
        if jobProgress[key] == nil {
            jobProgress[key] = 0.0
        }
        pendingQueue.append(QueuedJob(
            key: key,
            sourceURL: sourceURL,
            orientationRadians: orientationRadians,
            clipName: clipName,
            forceRecompute: forceRecompute
        ))
        let shouldStartWorker = !isQueueRunning
        if shouldStartWorker {
            isQueueRunning = true
        }
        lock.unlock()

        postStateNotification(fingerprint: key.fingerprint, analysisReady: false)
        if shouldStartWorker {
            drainSerialQueue()
        }
    }

    private func drainSerialQueue() {
        Task.detached(priority: .userInitiated) { [weak self] in
            while let self = self {
                self.lock.lock()
                if self.pendingQueue.isEmpty {
                    self.isQueueRunning = false
                    self.lock.unlock()
                    break
                }
                let next = self.pendingQueue.removeFirst()
                if self.cancelledKeys.contains(next.key) {
                    self.cancelledKeys.remove(next.key)
                    self.jobProgress.removeValue(forKey: next.key)
                    self.lock.unlock()
                    self.postStateNotification(fingerprint: next.key.fingerprint, analysisReady: false)
                    continue
                }
                self.lock.unlock()

                let task = self.startOrJoinJob(
                    key: next.key,
                    sourceURL: next.sourceURL,
                    orientationRadians: next.orientationRadians,
                    clipName: next.clipName,
                    forceRecompute: next.forceRecompute
                )
                _ = try? await task.value
            }
        }
    }

    public func cancelAnalysis(for clip: TimelineClip) {
        let url = sourceVideoURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else { return }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        let orientKey = orientationBucket(clip.orientation.radians)

        lock.lock()
        var tasks: [Task<StabilizationMotionTrack, Error>] = []
        pendingQueue.removeAll { job in
            let matches = job.key.fingerprint == fp &&
                job.key.orientationKey == orientKey &&
                Double(job.key.startMs) / 1000.0 <= sIn + 0.05 &&
                Double(job.key.endMs) / 1000.0 >= sOut - 0.05
            if matches {
                jobProgress.removeValue(forKey: job.key)
                cancelledKeys.remove(job.key)
            }
            return matches
        }
        for (key, task) in activeTasks where key.fingerprint == fp && key.orientationKey == orientKey {
            if Double(key.startMs) / 1000.0 <= sIn + 0.05 && Double(key.endMs) / 1000.0 >= sOut - 0.05 {
                cancelledKeys.insert(key)
                tasks.append(task)
            }
        }
        lock.unlock()
        tasks.forEach { $0.cancel() }
        postStateNotification(fingerprint: fp, analysisReady: false)
    }

    public func prepareCacheForExport(
        timeline: TimelineModel,
        progressHandler: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {
        var uniqueJobs: [(key: JobKey, url: URL, orient: Double, name: String)] = []
        var seen: Set<JobKey> = []

        for track in timeline.videoTracks where track.isEnabled {
            for clip in track.clips where clip.isEnabled && !clip.isOrphan && clip.stabilization.isActive {
                let url = sourceVideoURL(for: clip)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw StabilizationError.sourceMissing(clip.mediaItem.name)
                }
                guard let fp = sourceFingerprint(for: url) else {
                    throw StabilizationError.sourceMissing(clip.mediaItem.name)
                }
                let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
                let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
                let orientKey = orientationBucket(clip.orientation.radians)
                if findCoveringTrack(fingerprint: fp, startSec: sIn, endSec: sOut, orientationKey: orientKey) != nil {
                    continue
                }
                let key = makeJobKey(for: clip, fingerprint: fp)
                if seen.insert(key).inserted {
                    uniqueJobs.append((key, url, clip.orientation.radians, clip.mediaItem.name))
                }
            }
        }

        guard !uniqueJobs.isEmpty else { return }

        let total = Double(uniqueJobs.count)
        for (idx, item) in uniqueJobs.enumerated() {
            if Task.isCancelled {
                throw StabilizationError.cancelled
            }
            progressHandler?(
                Double(idx) / total,
                "Analisi stabilizzazione (\(idx + 1)/\(uniqueJobs.count)): \(item.name)..."
            )
            let task = startOrJoinJob(
                key: item.key,
                sourceURL: item.url,
                orientationRadians: item.orient,
                clipName: item.name,
                forceRecompute: false
            )
            _ = try await task.value
            progressHandler?(
                Double(idx + 1) / total,
                "Stabilizzazione (\(idx + 1)/\(uniqueJobs.count)) completata."
            )
        }
    }

    public func clearCache() {
        lock.lock()
        let running = Array(activeTasks.values)
        for key in activeTasks.keys { cancelledKeys.insert(key) }
        activeTasks.removeAll()
        pendingQueue.removeAll()
        jobProgress.removeAll()
        lastErrors.removeAll()
        diskIndex.removeAll()
        loadedTracks.removeAll()
        solvedCache.removeAll()
        lock.unlock()

        running.forEach { $0.cancel() }
        if let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
        postStateNotification(fingerprint: nil, analysisReady: false)
    }

    public struct DiagnosticSnapshot: Sendable {
        public let providerIdentifier: String
        public let activeJobCount: Int
        public let loadedTrackCount: Int
        public let solvedCacheCount: Int
        public let indexedFileCount: Int
        public let errorCount: Int
        public let cacheSizeMB: Double?
        public let recentErrors: [String]
    }

    public func diagnosticSnapshot(includeDiskSize: Bool = false) -> DiagnosticSnapshot {
        lock.lock()
        let activeCount = activeTasks.count + pendingQueue.count
        let loadedCount = loadedTracks.count
        let solvedCount = solvedCache.count
        let indexedCount = diskIndex.values.reduce(0) { $0 + $1.count }
        let errCount = lastErrors.count
        let errList = Array(lastErrors.values.prefix(5))
        lock.unlock()

        let providerId = motionProvider.providerIdentifier
        var sizeMB: Double? = nil
        if includeDiskSize {
            let fm = FileManager.default
            if let urls = try? fm.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                var totalBytes: Int64 = 0
                for u in urls where u.pathExtension.lowercased() == "vstab" {
                    if let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                        totalBytes += Int64(sz)
                    }
                }
                sizeMB = Double(totalBytes) / (1024.0 * 1024.0)
            }
        }

        return DiagnosticSnapshot(
            providerIdentifier: providerId,
            activeJobCount: activeCount,
            loadedTrackCount: loadedCount,
            solvedCacheCount: solvedCount,
            indexedFileCount: indexedCount,
            errorCount: errCount,
            cacheSizeMB: sizeMB,
            recentErrors: errList
        )
    }

    // MARK: - Internal Job Execution & Caching

    private func startOrJoinJob(
        key: JobKey,
        sourceURL: URL,
        orientationRadians: Double,
        clipName: String,
        forceRecompute: Bool
    ) -> Task<StabilizationMotionTrack, Error> {
        lock.lock()
        if !forceRecompute, let existing = activeTasks[key] {
            lock.unlock()
            return existing
        }
        lastErrors.removeValue(forKey: key)
        cancelledKeys.remove(key)
        jobProgress[key] = 0.0

        let provider = self.motionProvider
        let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> StabilizationMotionTrack in
            guard let self = self else { throw StabilizationError.cancelled }
            defer {
                self.lock.lock()
                self.activeTasks.removeValue(forKey: key)
                self.jobProgress.removeValue(forKey: key)
                self.cancelledKeys.remove(key)
                self.lock.unlock()
            }

            let rangeStart = Double(key.startMs) / 1000.0
            let rangeEnd = Double(key.endMs) / 1000.0
            let outURL = self.cacheDirectory.appendingPathComponent(key.fileName)

            let shouldCancelBlock: @Sendable () -> Bool = { [weak self] in
                guard let self = self else { return true }
                if Task.isCancelled { return true }
                self.lock.lock()
                let flag = self.cancelledKeys.contains(key)
                self.lock.unlock()
                return flag
            }

            var lastNotify: CFAbsoluteTime = 0
            let reportProgress: @Sendable (Double) -> Void = { [weak self] p in
                guard let self = self else { return }
                let clamped = max(0.0, min(1.0, p))
                self.lock.lock()
                self.jobProgress[key] = clamped
                self.lock.unlock()
                let now = CFAbsoluteTimeGetCurrent()
                if now - lastNotify >= 0.12 || clamped >= 0.99 {
                    lastNotify = now
                    self.postStateNotification(fingerprint: key.fingerprint, analysisReady: false)
                }
            }

            do {
                let track = try await provider.analyzeMotion(
                    assetURL: sourceURL,
                    sourceFingerprint: key.fingerprint,
                    startSeconds: rangeStart,
                    endSeconds: rangeEnd,
                    orientationRadians: orientationRadians,
                    shouldCancel: shouldCancelBlock,
                    progress: reportProgress
                )

                // Salva traccia binaria compatta su disco (.vstab)
                try FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                let encoded = try encoder.encode(track)
                try encoded.write(to: outURL, options: .atomic)

                self.lock.lock()
                var urls = self.diskIndex[key.fingerprint] ?? []
                urls.removeAll { $0 == outURL }
                urls.append(outURL)
                self.diskIndex[key.fingerprint] = urls
                self.loadedTracks[outURL] = track
                self.solvedCache = self.solvedCache.filter { $0.key.trackFile != outURL.lastPathComponent }
                self.lock.unlock()

                DebugLogger.shared.log(
                    "Stabilizzazione analizzata per '\(clipName)' (\(track.frames.count) frame, provider: \(track.providerIdentifier))",
                    level: .info
                )
                self.postStateNotification(fingerprint: key.fingerprint, analysisReady: true)
                return track
            } catch {
                if error is CancellationError || (error as? StabilizationError).map({
                    if case .cancelled = $0 { return true }; return false
                }) == true {
                    self.postStateNotification(fingerprint: key.fingerprint, analysisReady: false)
                    throw StabilizationError.cancelled
                }
                self.lock.lock()
                self.lastErrors[key] = error.localizedDescription
                self.lock.unlock()
                DebugLogger.shared.log("Errore Stabilizzazione '\(clipName)': \(error.localizedDescription)", level: .error)
                self.postStateNotification(fingerprint: key.fingerprint, analysisReady: false)
                throw error
            }
        }

        activeTasks[key] = task
        lock.unlock()
        postStateNotification(fingerprint: key.fingerprint, analysisReady: false)
        return task
    }

    private func getOrSolve(
        trackURL: URL,
        track: StabilizationMotionTrack,
        settings: ClipStabilization,
        visibleSourceRect: CGRect
    ) -> SolvedStabilizationSequence {
        let key = SolvedCacheKey(
            trackFile: trackURL.lastPathComponent,
            settings: settings.clamped(),
            rectX: Int((visibleSourceRect.minX * 1000.0).rounded()),
            rectY: Int((visibleSourceRect.minY * 1000.0).rounded()),
            rectW: Int((visibleSourceRect.width * 1000.0).rounded()),
            rectH: Int((visibleSourceRect.height * 1000.0).rounded())
        )
        lock.lock()
        if let cached = solvedCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let solved = StabilizationTrajectorySolver.solve(
            track: track,
            settings: settings,
            visibleSourceRect: visibleSourceRect
        )
        lock.lock()
        if solvedCache.count > 64 {
            solvedCache.removeAll(keepingCapacity: true)
        }
        solvedCache[key] = solved
        lock.unlock()
        return solved
    }

    private func findCoveringTrack(
        fingerprint: String,
        startSec: Double,
        endSec: Double,
        orientationKey: Int
    ) -> (url: URL, track: StabilizationMotionTrack)? {
        lock.lock()
        let urls = diskIndex[fingerprint] ?? []
        lock.unlock()

        for url in urls {
            guard let parsed = parseFilename(url) else { continue }
            guard parsed.orientKey == orientationKey,
                  parsed.startSec <= startSec + 0.05,
                  parsed.endSec >= endSec - 0.05,
                  FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            lock.lock()
            let mem = loadedTracks[url]
            lock.unlock()
            if let mem = mem {
                return (url, mem)
            }
            if let data = try? Data(contentsOf: url),
               let track = try? PropertyListDecoder().decode(StabilizationMotionTrack.self, from: data) {
                lock.lock()
                loadedTracks[url] = track
                lock.unlock()
                return (url, track)
            }
        }
        return nil
    }

    private func rebuildDiskIndex() {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
        var map: [String: [URL]] = [:]
        for url in urls where url.pathExtension.lowercased() == "vstab" {
            if let parsed = parseFilename(url) {
                map[parsed.fp, default: []].append(url)
            }
        }
        lock.lock()
        diskIndex = map
        lock.unlock()
    }

    private func parseFilename(_ url: URL) -> (fp: String, startSec: Double, endSec: Double, orientKey: Int)? {
        let name = url.deletingPathExtension().lastPathComponent
        guard name.hasPrefix("stab_") else { return nil }
        let parts = name.dropFirst(5).split(separator: "_")
        guard parts.count == 4,
              let orientKey = Int(parts[3]),
              let endMs = Int64(parts[2]),
              let startMs = Int64(parts[1]) else {
            return nil
        }
        return (String(parts[0]), Double(startMs) / 1000.0, Double(endMs) / 1000.0, orientKey)
    }

    private func makeJobKey(for clip: TimelineClip, fingerprint: String) -> JobKey {
        let assetDur = max(0.2, CMTimeGetSeconds(clip.mediaItem.duration))
        let srcIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let srcOut = min(assetDur, max(srcIn + 0.1, CMTimeGetSeconds(clip.sourceOut)))

        let rangeStart: Double
        let rangeEnd: Double
        if assetDur <= 60.0 {
            rangeStart = 0.0
            rangeEnd = assetDur
        } else {
            rangeStart = max(0.0, floor((srcIn - 2.0) / 2.0) * 2.0)
            rangeEnd = min(assetDur, ceil((srcOut + 2.0) / 2.0) * 2.0)
        }
        return JobKey(
            fingerprint: fingerprint,
            startMs: Int64((rangeStart * 1000.0).rounded()),
            endMs: Int64((rangeEnd * 1000.0).rounded()),
            orientationKey: orientationBucket(clip.orientation.radians)
        )
    }

    private func orientationBucket(_ radians: Double) -> Int {
        Int(((radians * 180.0 / .pi).rounded()))
    }

    private func sourceFingerprint(for url: URL) -> String? {
        let path = url.standardizedFileURL.path
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if let cached = fingerprintCache[path], now - cached.timestamp < 10.0 {
            lock.unlock()
            return cached.value
        }
        lock.unlock()

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let signature = "\(path)|\(fileSize)|\(Int64(mtime.rounded()))"
        var hash: UInt64 = 14695981039346656037
        for byte in signature.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let fp = String(format: "%016llx", hash)

        lock.lock()
        fingerprintCache[path] = FingerprintCacheEntry(value: fp, timestamp: now)
        lock.unlock()
        return fp
    }

    private func postStateNotification(fingerprint: String?, analysisReady: Bool) {
        var info: [String: Any] = ["analysisReady": analysisReady]
        if let fp = fingerprint {
            info["fingerprint"] = fp
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .visionVideoStabilizationStateDidChange,
                object: self,
                userInfo: info
            )
        }
    }
}
