import Foundation
import AppKit

public enum BackgroundJobKind: String, Sendable {
    case voiceIsolation
    case audioDucker
    case proxyGeneration
}

public struct BackgroundJobItem: Identifiable, Sendable {
    public let id: UUID
    public let kind: BackgroundJobKind
    public var title: String
    public var detail: String
    public var progress: Double
    public var isCompleted: Bool
    public var errorMessage: String?
    public var clipIds: Set<UUID>
    public var trackIds: Set<Int>

    public init(
        id: UUID = UUID(),
        kind: BackgroundJobKind,
        title: String,
        detail: String,
        progress: Double = 0.0,
        isCompleted: Bool = false,
        errorMessage: String? = nil,
        clipIds: Set<UUID> = [],
        trackIds: Set<Int> = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.progress = progress
        self.isCompleted = isCompleted
        self.errorMessage = errorMessage
        self.clipIds = clipIds
        self.trackIds = trackIds
    }
}

/// Centralized non-blocking queue for heavy background tasks:
/// AI Voice Isolation audio cache, post-VI Auto-Ducker analysis, and video Proxy generation.
public final class BackgroundJobsManager: @unchecked Sendable {
    public static let shared = BackgroundJobsManager()
    public static let stateChangedNotification = Notification.Name("BackgroundJobsManager.stateChanged")
    public static let jobStartedNotification = Notification.Name("BackgroundJobsManager.jobStarted")

    private let lock = NSLock()
    private var jobs: [BackgroundJobItem] = []
    private var tasksByJobId: [UUID: Task<Void, Never>] = [:]
    private var processingClipIds: Set<UUID> = []
    private var processingTrackIds: Set<Int> = []
    private var activeAuditTask: Task<Void, Never>?
    private var activeAuditJobId: UUID?
    private var activeAuditTimelineId: UUID?

    private init() {}

    public var isBusy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return jobs.contains { !$0.isCompleted }
    }

    public var activeJobsSnapshot: [BackgroundJobItem] {
        lock.lock()
        defer { lock.unlock() }
        return jobs
    }

    public var overallActiveProgress: Double {
        lock.lock()
        defer { lock.unlock() }
        let active = jobs.filter { !$0.isCompleted }
        guard !active.isEmpty else { return 1.0 }
        return active.reduce(0.0) { $0 + $1.progress } / Double(active.count)
    }

    public func isClipCaching(_ clipId: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return processingClipIds.contains(clipId)
    }

    public func isTrackCaching(_ trackId: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return processingTrackIds.contains(trackId)
    }

    public var hasAnyCachingAudio: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !processingClipIds.isEmpty || !processingTrackIds.isEmpty
    }

    // MARK: - Audio Cache Audit (Voice Isolation + Post-VI Auto-Ducker)

    public func auditTimelineAudioCache(
        for timeline: TimelineModel,
        forceDuckerRecompute: Bool = false,
        onNeedsCompositionRebuild: @escaping @MainActor () -> Void
    ) {
        let missingVI = VoiceIsolationEngine.shared.missingAudioCacheClips(in: timeline)
        let missingDuckers: [AudioDuckingRule]
        if forceDuckerRecompute {
            missingDuckers = timeline.audioDuckingRules.filter { $0.isEnabled && !$0.targetTrackIds.isEmpty && !$0.sourceTrackIds.isEmpty }
        } else {
            missingDuckers = AudioDuckerEngine.shared.missingRules(in: timeline)
        }

        // Also check duckers whose source track has pending VI clips (they MUST run after VI finishes!)
        let viSourceTrackIds = Set(missingVI.map { $0.track.id })
        let dependentDuckers = timeline.audioDuckingRules.filter { rule in
            rule.isEnabled &&
            !rule.targetTrackIds.isEmpty &&
            !rule.sourceTrackIds.isEmpty &&
            !Set(rule.sourceTrackIds).isDisjoint(with: viSourceTrackIds)
        }
        var duckerOrder: [AudioDuckingRule] = []
        var seenRuleIds: Set<UUID> = []
        for r in missingDuckers + dependentDuckers {
            if seenRuleIds.insert(r.id).inserted {
                duckerOrder.append(r)
            }
        }

        guard !missingVI.isEmpty || !duckerOrder.isEmpty else {
            return
        }

        let jobId = UUID()
        let tlId = timeline.id

        // Cancel any previous audit for the same timeline if re-triggered
        lock.lock()
        if let prevId = activeAuditJobId, activeAuditTimelineId == tlId {
            activeAuditTask?.cancel()
            tasksByJobId[prevId]?.cancel()
            tasksByJobId.removeValue(forKey: prevId)
            if let prevJob = jobs.first(where: { $0.id == prevId }) {
                processingClipIds.subtract(prevJob.clipIds)
                processingTrackIds.subtract(prevJob.trackIds)
            }
            jobs.removeAll { $0.id == prevId }
        }
        let allClipIds = Set(missingVI.map { $0.clip.id })
        let allDuckerTargetIds = Set(duckerOrder.flatMap { $0.targetTrackIds })
        processingClipIds.formUnion(allClipIds)
        processingTrackIds.formUnion(allDuckerTargetIds)

        let totalSteps = Double(missingVI.count + duckerOrder.count)
        let initialDetail: String
        if !missingVI.isEmpty {
            initialDetail = "Preparazione isolamento vocale (\(missingVI.count) clip)..."
        } else {
            initialDetail = "Analisi Auto-Ducker (\(duckerOrder.count) regole)..."
        }
        let kind: BackgroundJobKind = !missingVI.isEmpty ? .voiceIsolation : .audioDucker
        let title = !missingVI.isEmpty
            ? "Cache Audio AI (\(missingVI.count) clip)"
            : "Auto-Ducker Organico"

        let item = BackgroundJobItem(
            id: jobId,
            kind: kind,
            title: title,
            detail: initialDetail,
            progress: 0.0,
            clipIds: allClipIds,
            trackIds: allDuckerTargetIds
        )
        jobs.removeAll { $0.isCompleted }
        jobs.append(item)
        activeAuditJobId = jobId
        activeAuditTimelineId = tlId
        lock.unlock()

        postNotification(Self.jobStartedNotification)
        postNotification(Self.stateChangedNotification)

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return }
            var completedSteps = 0.0
            var anyRebuildNeeded = false
            var firstError: String? = nil

            // Phase 1: Cache all missing Voice Isolation stems
            for entry in missingVI {
                if Task.isCancelled { break }
                self.updateJob(id: jobId) { j in
                    j.detail = "Isolamento vocale: \(entry.clip.mediaItem.name)"
                    j.progress = completedSteps / max(1.0, totalSteps)
                }
                do {
                    _ = try await VoiceIsolationEngine.shared.ensureProcessedAsync(
                        for: entry.clip,
                        effectiveVI: entry.effectiveVI
                    )
                    anyRebuildNeeded = true
                } catch is CancellationError {
                    break
                } catch {
                    firstError = firstError ?? error.localizedDescription
                    DebugLogger.shared.log("Cache VI errore su '\(entry.clip.mediaItem.name)': \(error.localizedDescription)", level: .warning)
                }

                self.lock.lock()
                self.processingClipIds.remove(entry.clip.id)
                self.lock.unlock()

                completedSteps += 1.0
                self.updateJob(id: jobId) { j in
                    j.clipIds.remove(entry.clip.id)
                    j.progress = completedSteps / max(1.0, totalSteps)
                }
                await MainActor.run { onNeedsCompositionRebuild() }
            }

            // Phase 2: Compute post-VI Auto-Ducker envelopes
            for rule in duckerOrder {
                if Task.isCancelled { break }
                let targetLabel = rule.targetTrackIds.map { "A\($0 + 1)" }.joined(separator: ", ")
                self.updateJob(id: jobId) { j in
                    j.title = "Auto-Ducker (\(targetLabel))"
                    j.detail = "Calcolo envelope organico post-VI..."
                    j.progress = completedSteps / max(1.0, totalSteps)
                }
                do {
                    _ = try await AudioDuckerEngine.shared.computeEnvelope(
                        for: rule,
                        in: timeline,
                        forceRecompute: forceDuckerRecompute || dependentDuckers.contains(where: { $0.id == rule.id })
                    ) { p in
                        self.updateJob(id: jobId) { j in
                            j.progress = (completedSteps + p) / max(1.0, totalSteps)
                        }
                    }
                    anyRebuildNeeded = true
                } catch is CancellationError {
                    break
                } catch {
                    firstError = firstError ?? error.localizedDescription
                    DebugLogger.shared.log("Cache Ducker errore su \(targetLabel): \(error.localizedDescription)", level: .warning)
                }

                self.lock.lock()
                self.processingTrackIds.subtract(rule.targetTrackIds)
                self.lock.unlock()

                completedSteps += 1.0
                self.updateJob(id: jobId) { j in
                    j.trackIds.subtract(rule.targetTrackIds)
                    j.progress = completedSteps / max(1.0, totalSteps)
                }
            }

            self.lock.lock()
            self.processingClipIds.subtract(allClipIds)
            self.processingTrackIds.subtract(allDuckerTargetIds)
            self.tasksByJobId.removeValue(forKey: jobId)
            if self.activeAuditJobId == jobId {
                self.activeAuditJobId = nil
                self.activeAuditTask = nil
                self.activeAuditTimelineId = nil
            }
            self.lock.unlock()

            self.updateJob(id: jobId) { j in
                j.isCompleted = true
                j.progress = 1.0
                j.errorMessage = firstError
                j.detail = firstError != nil ? "Completato con avvisi" : "Cache audio aggiornata"
            }

            if anyRebuildNeeded {
                await MainActor.run { onNeedsCompositionRebuild() }
            }
            self.scheduleCleanupCompleted(after: 2.0, jobId: jobId)
        }

        lock.lock()
        activeAuditTask = task
        tasksByJobId[jobId] = task
        lock.unlock()
    }

    // MARK: - Background Proxy Generation

    public func enqueueProxyGeneration(
        mediaItems: [MediaItem],
        codec: ProxyCodec,
        scale: ProxyScale,
        destinationFolder: URL,
        onCompletion: (@MainActor () -> Void)? = nil
    ) {
        let validItems = mediaItems.filter { $0.hasVideo && !$0.isStillImage }
        guard !validItems.isEmpty else { return }

        let jobId = UUID()
        let item = BackgroundJobItem(
            id: jobId,
            kind: .proxyGeneration,
            title: "Generazione Proxy (\(validItems.count) clip)",
            detail: "Preparazione...",
            progress: 0.0
        )

        lock.lock()
        jobs.removeAll { $0.isCompleted }
        jobs.append(item)
        lock.unlock()

        postNotification(Self.jobStartedNotification)
        postNotification(Self.stateChangedNotification)

        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            let total = Double(validItems.count)
            var done = 0
            var firstErr: String? = nil

            for (idx, media) in validItems.enumerated() {
                if Task.isCancelled { break }
                self.updateJob(id: jobId) { j in
                    j.detail = "[\(idx + 1)/\(validItems.count)] \(media.name)"
                    j.progress = Double(idx) / total
                }
                do {
                    let proxyURL = try await ProxyEngine.shared.generateProxy(
                        for: media,
                        codec: codec,
                        scale: scale,
                        destinationFolder: destinationFolder
                    ) { p in
                        let overall = (Double(idx) + p) / total
                        self.updateJob(id: jobId) { j in
                            j.progress = overall
                        }
                    }
                    done += 1
                    await MainActor.run {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MediaItemProxyGenerated"),
                            object: nil,
                            userInfo: ["itemId": media.id, "proxyURL": proxyURL]
                        )
                    }
                } catch is CancellationError {
                    break
                } catch {
                    firstErr = firstErr ?? error.localizedDescription
                    DebugLogger.shared.log("Errore proxy su \(media.name): \(error.localizedDescription)", level: .error)
                }
            }

            self.lock.lock()
            self.tasksByJobId.removeValue(forKey: jobId)
            self.lock.unlock()

            self.updateJob(id: jobId) { j in
                j.isCompleted = true
                j.progress = 1.0
                j.errorMessage = firstErr
                j.detail = Task.isCancelled ? "Annullato" : "\(done)/\(validItems.count) proxy pronti"
            }
            if let onCompletion = onCompletion {
                await MainActor.run { onCompletion() }
            }
            self.scheduleCleanupCompleted(after: 2.5, jobId: jobId)
        }

        lock.lock()
        tasksByJobId[jobId] = task
        lock.unlock()
    }

    // MARK: - Cancellation & Helpers

    public func cancelJob(id: UUID) {
        lock.lock()
        let task = tasksByJobId.removeValue(forKey: id)
        if let job = jobs.first(where: { $0.id == id }) {
            if job.kind == .proxyGeneration {
                ProxyEngine.shared.cancel()
            }
            processingClipIds.subtract(job.clipIds)
            processingTrackIds.subtract(job.trackIds)
        }
        jobs.removeAll { $0.id == id }
        if activeAuditJobId == id {
            activeAuditJobId = nil
            activeAuditTask = nil
            activeAuditTimelineId = nil
        }
        lock.unlock()
        task?.cancel()
        postNotification(Self.stateChangedNotification)
    }

    public func cancelAllJobs() {
        lock.lock()
        let allTasks = Array(tasksByJobId.values)
        tasksByJobId.removeAll()
        let hadProxy = jobs.contains { $0.kind == .proxyGeneration && !$0.isCompleted }
        jobs.removeAll()
        processingClipIds.removeAll()
        processingTrackIds.removeAll()
        activeAuditJobId = nil
        activeAuditTask = nil
        activeAuditTimelineId = nil
        lock.unlock()
        if hadProxy { ProxyEngine.shared.cancel() }
        allTasks.forEach { $0.cancel() }
        postNotification(Self.stateChangedNotification)
    }

    private func updateJob(id: UUID, mutate: (inout BackgroundJobItem) -> Void) {
        lock.lock()
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            mutate(&jobs[idx])
        }
        lock.unlock()
        postNotification(Self.stateChangedNotification)
    }

    private func scheduleCleanupCompleted(after seconds: Double, jobId: UUID) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let before = self.jobs.count
            self.jobs.removeAll { $0.id == jobId && $0.isCompleted }
            let changed = self.jobs.count != before
            self.lock.unlock()
            if changed {
                self.postNotification(Self.stateChangedNotification)
            }
        }
    }

    private func postNotification(_ name: Notification.Name) {
        let post = {
            NotificationCenter.default.post(name: name, object: nil)
        }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }
}
