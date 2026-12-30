import Foundation
import AVFoundation
import CoreMedia

/// Stem isolato al 100% (PCM Float32 48 kHz `.caf`) salvato in cache su disco.
public struct CachedVoiceIsolationStem: Sendable {
    public let fileURL: URL
    public let engine: VoiceIsolationEngineMode
    public let fingerprint: String
    public let rangeStartSeconds: Double
    public let rangeEndSeconds: Double
}

/// Errori operativi di `VoiceIsolationEngine`.
public enum VoiceIsolationEngineError: LocalizedError {
    case sourceMissing(String)
    case noAudioTracks(String)
    case readerFailed(String)
    case writeFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let name):
            return "File sorgente audio non trovato per \"\(name)\"."
        case .noAudioTracks(let name):
            return "Nessuna traccia audio leggibile in \"\(name)\"."
        case .readerFailed(let msg):
            return "Lettura audio sorgente fallita: \(msg)"
        case .writeFailed(let msg):
            return "Scrittura stem cache .caf fallita: \(msg)"
        case .cancelled:
            return "Elaborazione isolamento vocale annullata."
        }
    }
}

/// Coordinatore singleton per Isolamento Vocale AI (Apple Neural `AUSoundIsolation` + `DeepFilterNet3-CoreML`).
/// Gestisce cache persistente 48 kHz Float32 `.caf` (zero priming delay AAC) condivisa tra playback ed export.
public final class VoiceIsolationEngine: @unchecked Sendable {
    public static let shared = VoiceIsolationEngine()
    public static let workingSampleRate: Double = 48_000.0

    private let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Vision/VoiceIsolation", isDirectory: true)
    }()

    private struct JobKey: Hashable {
        let fingerprint: String
        let engine: VoiceIsolationEngineMode
        let startMs: Int64
        let endMs: Int64

        var cacheFileName: String {
            "vi_\(fingerprint)_\(engine.rawValue)_\(startMs)_\(endMs).caf"
        }
    }

    private struct FingerprintCacheEntry {
        let value: String
        let timestamp: TimeInterval
    }

    private let lock = NSLock()
    private var fingerprintCache: [String: FingerprintCacheEntry] = [:]
    private var indexedStems: [String: [CachedVoiceIsolationStem]] = [:] // key: "\(fingerprint)|\(engine.rawValue)"
    private var activeTasks: [JobKey: Task<URL, Error>] = [:]
    private var jobProgress: [JobKey: Double] = [:]
    private var lastErrors: [JobKey: String] = [:]
    private var cancelledKeys: Set<JobKey> = []

    private var modelDownloadTask: Task<Void, Never>?
    private var _modelDownloadProgress: Double?
    private var _modelDownloadError: String?

    private let dfnLock = NSLock()
    private var dfnProcessor: DeepFilterNet3Processor?

    private init() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        rebuildDiskIndex()
    }

    // MARK: - Public Status & Cache Inspection

    public var isDownloadingModel: Bool {
        lock.lock()
        defer { lock.unlock() }
        return modelDownloadTask != nil
    }

    public var modelDownloadProgress: Double? {
        lock.lock()
        defer { lock.unlock() }
        return _modelDownloadProgress
    }

    public var modelDownloadError: String? {
        lock.lock()
        defer { lock.unlock() }
        return _modelDownloadError
    }

    /// Preferisce sempre il file originale (se presente su disco) così playback ed export condividono la stessa cache.
    public func sourceAudioURL(for clip: TimelineClip) -> URL {
        let raw = clip.mediaItem.url
        if FileManager.default.fileExists(atPath: raw.path) {
            return raw
        }
        return clip.mediaItem.effectiveURL
    }

    /// Ricerca sincrona veloce dello stem `.caf` già pronto su disco che copra l'intera porzione `[sourceIn, sourceOut]` della clip.
    public func cachedStem(for clip: TimelineClip) -> CachedVoiceIsolationStem? {
        cachedStem(for: clip, effectiveVI: clip.voiceIsolation)
    }

    public func cachedStem(for clip: TimelineClip, effectiveVI vi: ClipVoiceIsolation) -> CachedVoiceIsolationStem? {
        guard vi.isEnabled else { return nil }
        let url = sourceAudioURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else { return nil }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        return findCoveringStem(fingerprint: fp, engine: vi.engine, startSec: sIn, endSec: sOut)
    }

    /// Stato live della clip per Inspector e badge Timeline.
    public func clipState(for clip: TimelineClip) -> VoiceIsolationClipState {
        clipState(for: clip, effectiveVI: clip.voiceIsolation)
    }

    public func clipState(for clip: TimelineClip, effectiveVI vi: ClipVoiceIsolation) -> VoiceIsolationClipState {
        guard vi.isEnabled else { return .idle }

        if let ready = cachedStem(for: clip, effectiveVI: vi) {
            return .ready(cacheURL: ready.fileURL)
        }

        switch vi.engine {
        case .appleNeural:
            if !AppleSoundIsolationProcessor.isAvailable {
                return .engineUnavailable(reason: "Apple Neural richiede macOS 13+ Apple Silicon. Usa AI Studio 48 kHz.")
            }
        case .deepFilterNet3:
            if let dlProg = modelDownloadProgress {
                return .downloadingModel(progress: dlProg)
            }
            if !DeepFilterNet3ModelManager.shared.isModelInstalled {
                return .modelMissing
            }
        }

        let url = sourceAudioURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else {
            return .failed(message: "File sorgente non accessibile.")
        }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))

        lock.lock()
        defer { lock.unlock() }
        // Controlla se è già in elaborazione un job che copre questa porzione.
        for (key, prog) in jobProgress where key.fingerprint == fp && key.engine == vi.engine {
            let kStart = Double(key.startMs) / 1000.0
            let kEnd = Double(key.endMs) / 1000.0
            if kStart <= sIn + 0.02 && kEnd >= sOut - 0.02 {
                return .processing(progress: prog)
            }
        }
        if let err = lastErrors.first(where: { (key, _) in
            key.fingerprint == fp &&
            key.engine == vi.engine &&
            Double(key.startMs) / 1000.0 <= sIn + 0.02 &&
            Double(key.endMs) / 1000.0 >= sOut - 0.02
        })?.value {
            return .failed(message: err)
        }
        return .idle
    }

    /// Lookup ultra-leggero in memoria per il badge in timeline (zero `fileExists()` durante lo scroll).
    public func badgeState(for clip: TimelineClip) -> VoiceIsolationClipState {
        badgeState(for: clip, effectiveVI: clip.voiceIsolation)
    }

    public func badgeState(for clip: TimelineClip, effectiveVI vi: ClipVoiceIsolation) -> VoiceIsolationClipState {
        guard vi.isEnabled else { return .idle }

        if let dlProg = modelDownloadProgress, vi.engine == .deepFilterNet3 {
            return .downloadingModel(progress: dlProg)
        }

        let rawPath = clip.mediaItem.url.standardizedFileURL.path
        let effPath = clip.mediaItem.effectiveURL.standardizedFileURL.path

        lock.lock()
        let cachedFP = fingerprintCache[rawPath]?.value ?? fingerprintCache[effPath]?.value
        lock.unlock()

        let fp: String
        if let existing = cachedFP {
            fp = existing
        } else {
            let url = sourceAudioURL(for: clip)
            guard let computed = sourceFingerprint(for: url) else {
                return .failed(message: "File sorgente non accessibile.")
            }
            fp = computed
        }

        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        let bucketKey = "\(fp)|\(vi.engine.rawValue)"

        lock.lock()
        defer { lock.unlock() }
        if let stems = indexedStems[bucketKey],
           let found = stems.first(where: { $0.rangeStartSeconds <= sIn + 0.02 && $0.rangeEndSeconds >= sOut - 0.02 }) {
            return .ready(cacheURL: found.fileURL)
        }
        for (key, prog) in jobProgress where key.fingerprint == fp && key.engine == vi.engine {
            if Double(key.startMs) / 1000.0 <= sIn + 0.02 && Double(key.endMs) / 1000.0 >= sOut - 0.02 {
                return .processing(progress: prog)
            }
        }
        if let err = lastErrors.first(where: { (key, _) in
            key.fingerprint == fp &&
            key.engine == vi.engine &&
            Double(key.startMs) / 1000.0 <= sIn + 0.02 &&
            Double(key.endMs) / 1000.0 >= sOut - 0.02
        })?.value {
            return .failed(message: err)
        }
        return .idle
    }

    // MARK: - Background Processing

    /// Avvia in background la generazione dello stem isolato `.caf` (deduplicata per chiave cache).
    public func ensureProcessed(for clip: TimelineClip, forceRecompute: Bool = false) {
        ensureProcessed(for: clip, effectiveVI: clip.voiceIsolation, forceRecompute: forceRecompute)
    }

    public func ensureProcessed(for clip: TimelineClip, effectiveVI vi: ClipVoiceIsolation, forceRecompute: Bool = false) {
        guard vi.isActive else { return }

        if vi.engine == .appleNeural && !AppleSoundIsolationProcessor.isAvailable {
            postStateNotification(fingerprint: nil, engine: vi.engine, stemReady: false)
            return
        }
        if vi.engine == .deepFilterNet3 && !DeepFilterNet3ModelManager.shared.isModelInstalled {
            postStateNotification(fingerprint: nil, engine: vi.engine, stemReady: false)
            return
        }

        let url = sourceAudioURL(for: clip)
        guard FileManager.default.fileExists(atPath: url.path),
              let fp = sourceFingerprint(for: url) else {
            return
        }

        let key = makeJobKey(for: clip, engine: vi.engine, sourceURL: url, fingerprint: fp)
        if !forceRecompute, findCoveringStem(fingerprint: fp, engine: vi.engine, startSec: max(0.0, CMTimeGetSeconds(clip.sourceIn)), endSec: max(0.0, CMTimeGetSeconds(clip.sourceOut))) != nil {
            return
        }

        _ = startOrJoinJob(key: key, sourceURL: url, clipName: clip.mediaItem.name, forceRecompute: forceRecompute)
    }

    @discardableResult
    public func ensureProcessedAsync(
        for clip: TimelineClip,
        effectiveVI vi: ClipVoiceIsolation,
        forceRecompute: Bool = false
    ) async throws -> URL? {
        guard vi.isActive else { return nil }
        if vi.engine == .appleNeural && !AppleSoundIsolationProcessor.isAvailable {
            throw AppleSoundIsolationError.unavailableOnHardware
        }
        if vi.engine == .deepFilterNet3 && !DeepFilterNet3ModelManager.shared.isModelInstalled {
            throw DeepFilterNet3Error.modelMissing
        }
        let url = sourceAudioURL(for: clip)
        guard FileManager.default.fileExists(atPath: url.path),
              let fp = sourceFingerprint(for: url) else {
            throw VoiceIsolationEngineError.sourceMissing(clip.mediaItem.name)
        }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
        if !forceRecompute, let existing = findCoveringStem(fingerprint: fp, engine: vi.engine, startSec: sIn, endSec: sOut) {
            return existing.fileURL
        }
        let key = makeJobKey(for: clip, engine: vi.engine, sourceURL: url, fingerprint: fp)
        let task = startOrJoinJob(key: key, sourceURL: url, clipName: clip.mediaItem.name, forceRecompute: forceRecompute)
        return try await task.value
    }

    public func missingAudioCacheClips(in timeline: TimelineModel) -> [(clip: TimelineClip, track: TimelineTrack, effectiveVI: ClipVoiceIsolation)] {
        var missing: [(clip: TimelineClip, track: TimelineTrack, effectiveVI: ClipVoiceIsolation)] = []
        for track in timeline.audioTracks where track.isEnabled {
            for clip in track.clips where clip.isEnabled && !clip.isOrphan {
                let effVI = timeline.effectiveVoiceIsolation(for: clip, on: track)
                guard effVI.isActive else { continue }
                let url = sourceAudioURL(for: clip)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                if cachedStem(for: clip, effectiveVI: effVI) == nil {
                    missing.append((clip: clip, track: track, effectiveVI: effVI))
                }
            }
        }
        return missing
    }

    public func cancelProcessing(for clip: TimelineClip) {
        let url = sourceAudioURL(for: clip)
        guard let fp = sourceFingerprint(for: url) else { return }
        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))

        lock.lock()
        var tasksToCancel: [Task<URL, Error>] = []
        for (key, task) in activeTasks where key.fingerprint == fp {
            if Double(key.startMs) / 1000.0 <= sIn + 0.02 && Double(key.endMs) / 1000.0 >= sOut - 0.02 {
                cancelledKeys.insert(key)
                tasksToCancel.append(task)
            }
        }
        lock.unlock()
        tasksToCancel.forEach { $0.cancel() }
    }

    // MARK: - Model Download (DeepFilterNet3)

    public func startModelDownload() {
        lock.lock()
        if modelDownloadTask != nil {
            lock.unlock()
            return
        }
        _modelDownloadProgress = 0.0
        _modelDownloadError = nil
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            do {
                _ = try await DeepFilterNet3ModelManager.shared.downloadModel { p in
                    self.lock.lock()
                    self._modelDownloadProgress = p
                    self.lock.unlock()
                    self.postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false)
                }
                self.lock.lock()
                self._modelDownloadProgress = nil
                self._modelDownloadError = nil
                self.modelDownloadTask = nil
                self.lock.unlock()
                self.postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false, modelDownloaded: true)
            } catch is CancellationError {
                self.lock.lock()
                self._modelDownloadProgress = nil
                self.modelDownloadTask = nil
                self.lock.unlock()
                self.postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false)
            } catch {
                self.lock.lock()
                self._modelDownloadProgress = nil
                self._modelDownloadError = error.localizedDescription
                self.modelDownloadTask = nil
                self.lock.unlock()
                self.postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false)
            }
        }
        modelDownloadTask = task
        lock.unlock()
        postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false)
    }

    public func cancelModelDownload() {
        lock.lock()
        let task = modelDownloadTask
        modelDownloadTask = nil
        _modelDownloadProgress = nil
        lock.unlock()
        task?.cancel()
        postStateNotification(fingerprint: nil, engine: .deepFilterNet3, stemReady: false)
    }

    // MARK: - Export Pre-Warm

    /// Garantisce che ogni clip audio abilitata con Isolamento Vocale abbia il suo stem `.caf` pronto prima dell'export.
    public func prepareCacheForExport(
        timeline: TimelineModel,
        progressHandler: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {
        var uniqueJobs: [(key: JobKey, url: URL, name: String)] = []
        var seenKeys: Set<JobKey> = []

        for track in timeline.audioTracks where track.isEnabled {
            for clip in track.clips where clip.isEnabled && !clip.isOrphan {
                let vi = timeline.effectiveVoiceIsolation(for: clip, on: track)
                guard vi.isActive else { continue }
                let url = sourceAudioURL(for: clip)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw VoiceIsolationEngineError.sourceMissing(clip.mediaItem.name)
                }
                if vi.engine == .appleNeural && !AppleSoundIsolationProcessor.isAvailable {
                    throw AppleSoundIsolationError.unavailableOnHardware
                }
                if vi.engine == .deepFilterNet3 && !DeepFilterNet3ModelManager.shared.isModelInstalled {
                    throw DeepFilterNet3Error.modelMissing
                }
                guard let fp = sourceFingerprint(for: url) else {
                    throw VoiceIsolationEngineError.sourceMissing(clip.mediaItem.name)
                }
                let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
                let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
                if findCoveringStem(fingerprint: fp, engine: vi.engine, startSec: sIn, endSec: sOut) != nil {
                    continue
                }
                let key = makeJobKey(for: clip, engine: vi.engine, sourceURL: url, fingerprint: fp)
                if seenKeys.insert(key).inserted {
                    uniqueJobs.append((key, url, clip.mediaItem.name))
                }
            }
        }

        guard !uniqueJobs.isEmpty else { return }

        let total = Double(uniqueJobs.count)
        for (idx, item) in uniqueJobs.enumerated() {
            if Task.isCancelled {
                throw VoiceIsolationEngineError.cancelled
            }
            progressHandler?(
                Double(idx) / total,
                "Isolamento vocale AI (\(idx + 1)/\(uniqueJobs.count)): \(item.name)..."
            )
            let task = startOrJoinJob(key: item.key, sourceURL: item.url, clipName: item.name, forceRecompute: false)
            _ = try await task.value
            progressHandler?(
                Double(idx + 1) / total,
                "Isolamento vocale AI (\(idx + 1)/\(uniqueJobs.count)) completato."
            )
        }
    }

    // MARK: - Cache Maintenance

    public func cacheStats(forProjectMediaURLs urls: Set<URL>) -> (projectBytes: Int64, projectCount: Int, totalBytes: Int64, totalCount: Int) {
        var projectFPs: Set<String> = []
        for u in urls where FileManager.default.fileExists(atPath: u.path) {
            if let fp = sourceFingerprint(for: u) {
                projectFPs.insert(fp)
            }
        }
        var projBytes: Int64 = 0
        var projCount = 0
        var totBytes: Int64 = 0
        var totCount = 0
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for f in files where f.pathExtension.lowercased() == "caf" {
                let sz = Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                totBytes += sz
                totCount += 1
                let name = f.deletingPathExtension().lastPathComponent
                let parts = name.split(separator: "_")
                if parts.count >= 2 && projectFPs.contains(String(parts[1])) {
                    projBytes += sz
                    projCount += 1
                }
            }
        }
        return (projBytes, projCount, totBytes, totCount)
    }

    public func clearCache(forProjectMediaURLs urls: Set<URL>) {
        var projectFPs: Set<String> = []
        for u in urls where FileManager.default.fileExists(atPath: u.path) {
            if let fp = sourceFingerprint(for: u) {
                projectFPs.insert(fp)
            }
        }
        guard !projectFPs.isEmpty else { return }

        lock.lock()
        var toCancel: [Task<URL, Error>] = []
        for (key, task) in activeTasks where projectFPs.contains(key.fingerprint) {
            cancelledKeys.insert(key)
            toCancel.append(task)
            activeTasks.removeValue(forKey: key)
            jobProgress.removeValue(forKey: key)
        }
        for bKey in Array(indexedStems.keys) {
            if let fp = bKey.split(separator: "|").first, projectFPs.contains(String(fp)) {
                indexedStems.removeValue(forKey: bKey)
            }
        }
        lock.unlock()
        toCancel.forEach { $0.cancel() }

        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension.lowercased() == "caf" {
                let parts = f.deletingPathExtension().lastPathComponent.split(separator: "_")
                if parts.count >= 2 && projectFPs.contains(String(parts[1])) {
                    try? fm.removeItem(at: f)
                }
            }
        }
        postStateNotification(fingerprint: nil, engine: .appleNeural, stemReady: false)
    }

    public func clearCache() {
        lock.lock()
        let running = Array(activeTasks.values)
        for key in activeTasks.keys {
            cancelledKeys.insert(key)
        }
        activeTasks.removeAll()
        jobProgress.removeAll()
        lastErrors.removeAll()
        indexedStems.removeAll()
        lock.unlock()

        running.forEach { $0.cancel() }

        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                try? fm.removeItem(at: f)
            }
        }
        postStateNotification(fingerprint: nil, engine: .appleNeural, stemReady: false)
    }

    public struct DiagnosticSnapshot: Sendable {
        public let activeJobCount: Int
        public let indexedStemCount: Int
        public let errorCount: Int
        public let dfnModelLoadedInRAM: Bool
        public let isDownloading: Bool
        public let downloadProgress: Double?
        public let downloadError: String?
        public let diskFileCount: Int?
        public let cacheSizeMB: Double?
        public let recentErrors: [String]
    }

    public func diagnosticSnapshot(includeDiskSize: Bool = false) -> DiagnosticSnapshot {
        lock.lock()
        let activeCount = activeTasks.count
        let stemCount = indexedStems.values.reduce(0) { $0 + $1.count }
        let errCount = lastErrors.count
        let errList = Array(lastErrors.values.prefix(5))
        let downloading = modelDownloadTask != nil
        let dlProg = _modelDownloadProgress
        let dlErr = _modelDownloadError
        lock.unlock()

        dfnLock.lock()
        let dfnLoaded = (dfnProcessor != nil)
        dfnLock.unlock()

        var fileCount: Int? = nil
        var sizeMB: Double? = nil
        if includeDiskSize {
            let fm = FileManager.default
            if let urls = try? fm.contentsOfDirectory(
                at: cacheDirectory,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                var totalBytes: Int64 = 0
                var cnt = 0
                for u in urls where u.pathExtension.lowercased() == "caf" {
                    cnt += 1
                    if let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                        totalBytes += Int64(sz)
                    }
                }
                fileCount = cnt
                sizeMB = Double(totalBytes) / (1024.0 * 1024.0)
            }
        }

        return DiagnosticSnapshot(
            activeJobCount: activeCount,
            indexedStemCount: stemCount,
            errorCount: errCount,
            dfnModelLoadedInRAM: dfnLoaded,
            isDownloading: downloading,
            downloadProgress: dlProg,
            downloadError: dlErr,
            diskFileCount: fileCount,
            cacheSizeMB: sizeMB,
            recentErrors: errList
        )
    }

    // MARK: - Internal Job Orchestration

    private func startOrJoinJob(
        key: JobKey,
        sourceURL: URL,
        clipName: String,
        forceRecompute: Bool
    ) -> Task<URL, Error> {
        lock.lock()
        if !forceRecompute, let existing = activeTasks[key] {
            lock.unlock()
            return existing
        }
        lastErrors.removeValue(forKey: key)
        cancelledKeys.remove(key)
        jobProgress[key] = 0.0

        let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> URL in
            guard let self = self else { throw VoiceIsolationEngineError.cancelled }
            defer {
                self.lock.lock()
                self.activeTasks.removeValue(forKey: key)
                self.jobProgress.removeValue(forKey: key)
                self.cancelledKeys.remove(key)
                self.lock.unlock()
            }

            let outURL = self.cacheDirectory.appendingPathComponent(key.cacheFileName)
            let rangeStart = Double(key.startMs) / 1000.0
            let rangeEnd = Double(key.endMs) / 1000.0

            do {
                let isCancelledBlock: () -> Bool = { [weak self] in
                    guard let self = self else { return true }
                    if Task.isCancelled { return true }
                    self.lock.lock()
                    let flag = self.cancelledKeys.contains(key)
                    self.lock.unlock()
                    return flag
                }

                // 1) Estrai PCM Float32 48 kHz da tutte le tracce audio dell'asset sorgente.
                let extracted = try await Self.extractPCM48k(
                    from: sourceURL,
                    startSeconds: rangeStart,
                    endSeconds: rangeEnd,
                    clipName: clipName,
                    shouldCancel: isCancelledBlock
                )
                if isCancelledBlock() { throw CancellationError() }

                var lastNotifyTime: CFAbsoluteTime = 0
                let reportProgress: (Double) -> Void = { [weak self] p in
                    guard let self = self else { return }
                    let clamped = max(0.0, min(1.0, p))
                    self.lock.lock()
                    self.jobProgress[key] = clamped
                    self.lock.unlock()
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastNotifyTime >= 0.12 || clamped >= 0.99 {
                        lastNotifyTime = now
                        self.postStateNotification(fingerprint: key.fingerprint, engine: key.engine, stemReady: false)
                    }
                }

                // 2) Esegue il motore neurale selezionato al 100% Wet.
                let processed: [[Float]]
                switch key.engine {
                case .appleNeural:
                    processed = try AppleSoundIsolationProcessor.process(
                        channels: extracted.channels,
                        sampleRate: Self.workingSampleRate,
                        shouldCancel: isCancelledBlock,
                        progress: reportProgress
                    )
                case .deepFilterNet3:
                    let proc = try self.loadDFN3Processor()
                    processed = try proc.process(
                        channels: extracted.channels,
                        shouldCancel: isCancelledBlock,
                        progress: reportProgress
                    )
                }

                if isCancelledBlock() { throw CancellationError() }

                // 3) Scrive lo stem PCM Float32 48 kHz lossless (.caf) in modo atomico.
                try FileManager.default.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
                let tmpURL = self.cacheDirectory.appendingPathComponent(".tmp_\(UUID().uuidString.prefix(8)).caf")
                defer {
                    if FileManager.default.fileExists(atPath: tmpURL.path) {
                        try? FileManager.default.removeItem(at: tmpURL)
                    }
                }
                try Self.writeLosslessCAF(channels: processed, sampleRate: Self.workingSampleRate, to: tmpURL)

                let fm = FileManager.default
                if fm.fileExists(atPath: outURL.path) {
                    try fm.removeItem(at: outURL)
                }
                try fm.moveItem(at: tmpURL, to: outURL)

                let stem = CachedVoiceIsolationStem(
                    fileURL: outURL,
                    engine: key.engine,
                    fingerprint: key.fingerprint,
                    rangeStartSeconds: rangeStart,
                    rangeEndSeconds: rangeEnd
                )
                self.registerStem(stem)

                await MainActor.run {
                    CompositionEngine.shared.invalidateMetadata(for: outURL)
                }

                DebugLogger.shared.log(
                    "Voice Isolation pronto (\(key.engine.shortLabel)) per '\(clipName)' [\(String(format: "%.1f", rangeStart))s–\(String(format: "%.1f", rangeEnd))s]",
                    level: .info
                )
                self.postStateNotification(fingerprint: key.fingerprint, engine: key.engine, stemReady: true)
                return outURL
            } catch is CancellationError {
                self.postStateNotification(fingerprint: key.fingerprint, engine: key.engine, stemReady: false)
                throw VoiceIsolationEngineError.cancelled
            } catch {
                self.lock.lock()
                self.lastErrors[key] = error.localizedDescription
                self.lock.unlock()
                DebugLogger.shared.log("Errore Voice Isolation '\(clipName)': \(error.localizedDescription)", level: .error)
                self.postStateNotification(fingerprint: key.fingerprint, engine: key.engine, stemReady: false)
                throw error
            }
        }

        activeTasks[key] = task
        lock.unlock()
        postStateNotification(fingerprint: key.fingerprint, engine: key.engine, stemReady: false)
        return task
    }

    private func loadDFN3Processor() throws -> DeepFilterNet3Processor {
        dfnLock.lock()
        defer { dfnLock.unlock() }
        if let existing = dfnProcessor {
            return existing
        }
        let created = try DeepFilterNet3Processor()
        dfnProcessor = created
        return created
    }

    // MARK: - Audio I/O (Multi-Track Source -> 48 kHz Float32 Non-Interleaved -> Lossless .caf)

    private static func extractPCM48k(
        from sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        clipName: String,
        shouldCancel: () -> Bool
    ) async throws -> (channels: [[Float]], sampleRate: Double) {
        let asset = AVURLAsset(url: sourceURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw VoiceIsolationEngineError.noAudioTracks(clipName)
        }

        // Determina se l'asset è nativamente mono singolo o stereo/multitraccia (es. Lumix 2× mono / 4 ch).
        var isSingleMonoTrack = false
        if audioTracks.count == 1,
           let descs = try? await audioTracks[0].load(.formatDescriptions),
           let first = descs.first,
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(first) {
            isSingleMonoTrack = (asbd.pointee.mChannelsPerFrame == 1)
        }
        let targetChannels = isSingleMonoTrack ? 1 : 2

        let duration = max(0.05, endSeconds - startSeconds)
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0.0, startSeconds), preferredTimescale: 48000),
            duration: CMTime(seconds: duration, preferredTimescale: 48000)
        )

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: workingSampleRate,
            AVNumberOfChannelsKey: targetChannels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: true
        ]
        // AVAssetReaderAudioMixOutput somma automaticamente tutte le tracce audio (inclusi multi-mono Lumix).
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VoiceIsolationEngineError.readerFailed("Impossibile aggiungere output audio per \"\(clipName)\".")
        }
        reader.add(output)

        guard reader.startReading() else {
            throw VoiceIsolationEngineError.readerFailed(reader.error?.localizedDescription ?? "errore avvio lettura.")
        }

        var channels = (0..<targetChannels).map { _ -> [Float] in
            var arr = [Float]()
            arr.reserveCapacity(Int(duration * workingSampleRate) + 4096)
            return arr
        }

        while reader.status == .reading {
            if shouldCancel() {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                break
            }
            let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
            guard numSamples > 0 else { continue }

            let bufferListSize = MemoryLayout<AudioBufferList>.size + max(0, targetChannels - 1) * MemoryLayout<AudioBuffer>.size
            let ablRaw = UnsafeMutableRawPointer.allocate(byteCount: bufferListSize, alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { ablRaw.deallocate() }
            let ablPtr = ablRaw.bindMemory(to: AudioBufferList.self, capacity: 1)

            var blockBuffer: CMBlockBuffer?
            let err = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: ablPtr,
                bufferListSize: bufferListSize,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                blockBufferOut: &blockBuffer
            )
            if err == noErr {
                let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
                for c in 0..<min(targetChannels, buffers.count) {
                    if let mData = buffers[c].mData {
                        let count = Int(buffers[c].mDataByteSize) / MemoryLayout<Float>.size
                        let floats = UnsafeBufferPointer(start: mData.assumingMemoryBound(to: Float.self), count: count)
                        channels[c].append(contentsOf: floats)
                    }
                }
            }
        }

        if reader.status == .failed {
            throw VoiceIsolationEngineError.readerFailed(reader.error?.localizedDescription ?? "lettura interrotta.")
        }

        guard let firstLen = channels.first?.count, firstLen > 0 else {
            throw VoiceIsolationEngineError.noAudioTracks(clipName)
        }
        return (channels, workingSampleRate)
    }

    private static func writeLosslessCAF(channels: [[Float]], sampleRate: Double, to url: URL) throws {
        guard !channels.isEmpty, let frameCount = channels.first?.count, frameCount > 0 else {
            throw VoiceIsolationEngineError.writeFailed("Nessun campione da scrivere.")
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels.count),
            interleaved: false
        ) else {
            throw VoiceIsolationEngineError.writeFailed("Formato CAF non valido.")
        }

        var fileSettings = format.settings
        fileSettings[AVLinearPCMIsNonInterleaved] = false
        let audioFile = try AVAudioFile(
            forWriting: url,
            settings: fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let chunkSize = 16384
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkSize)) else {
            throw VoiceIsolationEngineError.writeFailed("Impossibile allocare buffer di scrittura.")
        }

        var offset = 0
        while offset < frameCount {
            let count = min(chunkSize, frameCount - offset)
            buffer.frameLength = AVAudioFrameCount(count)
            if let ptrs = buffer.floatChannelData {
                for c in 0..<channels.count {
                    channels[c].withUnsafeBufferPointer { src in
                        if let base = src.baseAddress {
                            ptrs[c].update(from: base.advanced(by: offset), count: count)
                        }
                    }
                }
            }
            try audioFile.write(from: buffer)
            offset += count
        }
    }

    // MARK: - Cache Indexing & Fingerprinting

    private func makeJobKey(for clip: TimelineClip, engine: VoiceIsolationEngineMode, sourceURL: URL, fingerprint: String) -> JobKey {
        let assetDur = max(0.1, CMTimeGetSeconds(clip.mediaItem.duration))
        let srcIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let srcOut = min(assetDur, max(srcIn + 0.05, CMTimeGetSeconds(clip.sourceOut)))

        let rangeStart: Double
        let rangeEnd: Double
        if assetDur <= 90.0 {
            rangeStart = 0.0
            rangeEnd = assetDur
        } else {
            rangeStart = max(0.0, floor((srcIn - 5.0) / 5.0) * 5.0)
            rangeEnd = min(assetDur, ceil((srcOut + 5.0) / 5.0) * 5.0)
        }
        return JobKey(
            fingerprint: fingerprint,
            engine: engine,
            startMs: Int64((rangeStart * 1000.0).rounded()),
            endMs: Int64((rangeEnd * 1000.0).rounded())
        )
    }

    private func findCoveringStem(fingerprint: String, engine: VoiceIsolationEngineMode, startSec: Double, endSec: Double) -> CachedVoiceIsolationStem? {
        let bucketKey = "\(fingerprint)|\(engine.rawValue)"
        lock.lock()
        let candidates = indexedStems[bucketKey] ?? []
        lock.unlock()

        for stem in candidates {
            if stem.rangeStartSeconds <= startSec + 0.02 &&
               stem.rangeEndSeconds >= endSec - 0.02 &&
               FileManager.default.fileExists(atPath: stem.fileURL.path) {
                return stem
            }
        }
        return nil
    }

    private func registerStem(_ stem: CachedVoiceIsolationStem) {
        let bucketKey = "\(stem.fingerprint)|\(stem.engine.rawValue)"
        lock.lock()
        defer { lock.unlock() }
        var list = indexedStems[bucketKey] ?? []
        list.removeAll { $0.fileURL == stem.fileURL }
        list.append(stem)
        indexedStems[bucketKey] = list
    }

    private func rebuildDiskIndex() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) else { return }
        var newIndex: [String: [CachedVoiceIsolationStem]] = [:]
        for url in urls where url.pathExtension.lowercased() == "caf" {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("vi_") else { continue }
            let body = String(name.dropFirst(3))
            // Formato: <fp16>_<engine_raw>_<startMs>_<endMs>
            let parts = body.split(separator: "_")
            guard parts.count >= 4,
                  let endMs = Int64(parts[parts.count - 1]),
                  let startMs = Int64(parts[parts.count - 2]) else {
                continue
            }
            let fp = String(parts[0])
            let engineRaw = parts[1..<(parts.count - 2)].joined(separator: "_")
            guard let engine = VoiceIsolationEngineMode(rawValue: engineRaw) else { continue }
            let stem = CachedVoiceIsolationStem(
                fileURL: url,
                engine: engine,
                fingerprint: fp,
                rangeStartSeconds: Double(startMs) / 1000.0,
                rangeEndSeconds: Double(endMs) / 1000.0
            )
            let bucketKey = "\(fp)|\(engine.rawValue)"
            newIndex[bucketKey, default: []].append(stem)
        }
        lock.lock()
        indexedStems = newIndex
        lock.unlock()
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
        let fp = fnv1a64Hex(signature)

        lock.lock()
        fingerprintCache[path] = FingerprintCacheEntry(value: fp, timestamp: now)
        lock.unlock()
        return fp
    }

    private func fnv1a64Hex(_ string: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private func postStateNotification(
        fingerprint: String?,
        engine: VoiceIsolationEngineMode,
        stemReady: Bool,
        modelDownloaded: Bool = false
    ) {
        var info: [String: Any] = [
            "engine": engine.rawValue,
            "stemReady": stemReady,
            "modelDownloaded": modelDownloaded
        ]
        if let fp = fingerprint {
            info["fingerprint"] = fp
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .visionVoiceIsolationStateDidChange,
                object: self,
                userInfo: info
            )
        }
    }
}
