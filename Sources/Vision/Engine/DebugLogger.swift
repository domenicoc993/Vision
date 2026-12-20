import AppKit
import CoreMedia
import Foundation

public final class DebugLogger {
    public static let shared = DebugLogger()

    public struct LogEntry: Identifiable {
        public let id = UUID()
        public let timestamp: Date
        public let level: Level
        public let message: String

        public enum Level: String {
            case info = "INFO"
            case warning = "WARN"
            case error = "ERROR"
            case playback = "PLAY"
            case perf = "PERF"
        }

        private static let entryDateFormatter: DateFormatter = {
            let df = DateFormatter()
            df.dateFormat = "HH:mm:ss.SSS"
            return df
        }()

        public var formattedString: String {
            "[\(Self.entryDateFormatter.string(from: timestamp))] [\(level.rawValue)] \(message)"
        }
    }

    public struct CompositorFrameSample: Sendable {
        public let totalMs: Double
        public let gradeMs: Double
        public let stabLookupMs: Double
        public let ciRenderMs: Double
        public let interFrameMs: Double
        public let stabApplied: Bool
        public let gradeApplied: Bool
        public let lutApplied: Bool
        public let dualView: Bool
        public let width: Int
        public let height: Int
    }

    public struct CompositionBuildSample: Sendable {
        public let timestamp: String
        public let totalMs: Double
        public let videoClips: Int
        public let audioClips: Int
        public let viActiveClips: Int
        public let viStemHits: Int
        public let stabActiveClips: Int
        public let viewerMode: String
        public let renderSize: String
    }

    public static let didAddLogNotification = Notification.Name("DebugLogger.didAddLog")

    public var logs: [LogEntry] = []
    public var onLogAdded: ((LogEntry) -> Void)?

    private let perfLock = NSLock()
    private var perfEvents: [String] = []
    private var frameSamples: [CompositorFrameSample] = []
    private var lastFrameTimestamp: CFAbsoluteTime = 0
    private var lastSlowFrameLogTime: CFAbsoluteTime = 0
    private var buildSamples: [CompositionBuildSample] = []
    private var currentActiveTrace: String = "idle"
    private var traceStartTime: CFAbsoluteTime = 0
    private var lastResignActiveTime: CFAbsoluteTime?
    private var lastWillBecomeActiveTime: CFAbsoluteTime?
    private var isMonitoringStarted = false
    private var watchdogThread: Thread?
    private var runLoopObserver: CFRunLoopObserver?
    private var lastRunLoopWakeTime: CFAbsoluteTime = 0
    private let appLaunchTime = CFAbsoluteTimeGetCurrent()

    private init() {}

    public func log(_ message: String, level: LogEntry.Level = .info) {
        let entry = LogEntry(timestamp: Date(), level: level, message: message)
        DispatchQueue.main.async {
            self.logs.append(entry)
            if self.logs.count > 2500 {
                self.logs.removeFirst(500)
            }
            self.onLogAdded?(entry)
            NotificationCenter.default.post(name: Self.didAddLogNotification, object: nil, userInfo: ["entry": entry])
            print(entry.formattedString)
        }
    }

    public func recordPerf(_ message: String) {
        let ts = LogEntry.entryDateFormatterStatic.string(from: Date())
        let line = "[\(ts)] \(message)"
        perfLock.lock()
        perfEvents.append(line)
        if perfEvents.count > 250 {
            perfEvents.removeFirst(50)
        }
        perfLock.unlock()
    }

    public func recordCompositorFrame(
        totalMs: Double,
        gradeMs: Double,
        stabLookupMs: Double,
        ciRenderMs: Double,
        stabApplied: Bool,
        gradeApplied: Bool,
        lutApplied: Bool,
        dualView: Bool,
        width: Int,
        height: Int
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        var slowMessage: String? = nil
        perfLock.lock()
        let rawDeltaMs = (lastFrameTimestamp > 0) ? (now - lastFrameTimestamp) * 1000.0 : 0.0
        lastFrameTimestamp = now
        let interFrameMs = (rawDeltaMs > 0.0 && rawDeltaMs <= 1500.0) ? rawDeltaMs : 0.0
        let sample = CompositorFrameSample(
            totalMs: totalMs,
            gradeMs: gradeMs,
            stabLookupMs: stabLookupMs,
            ciRenderMs: ciRenderMs,
            interFrameMs: interFrameMs,
            stabApplied: stabApplied,
            gradeApplied: gradeApplied,
            lutApplied: lutApplied,
            dualView: dualView,
            width: width,
            height: height
        )
        frameSamples.append(sample)
        if frameSamples.count > 120 {
            frameSamples.removeFirst(frameSamples.count - 120)
        }
        if sample.totalMs >= 28.0 && (now - lastSlowFrameLogTime) >= 0.5 {
            lastSlowFrameLogTime = now
            var tags: [String] = []
            if sample.dualView { tags.append("DUAL") }
            if sample.gradeApplied { tags.append("GRADE") }
            if sample.lutApplied { tags.append("LUT") }
            if sample.stabApplied { tags.append("STAB") }
            let tagStr = tags.isEmpty ? "BASE" : tags.joined(separator: "+")
            slowMessage = String(
                format: "SLOW FRAME %.1f ms (grade=%.1f stab=%.1f ci=%.1f inter=%.0f) %dx%d [%@]",
                sample.totalMs, sample.gradeMs, sample.stabLookupMs, sample.ciRenderMs,
                sample.interFrameMs, sample.width, sample.height, tagStr
            )
        }
        perfLock.unlock()
        if let msg = slowMessage {
            recordPerf(msg)
        }
    }

    public func recordCompositionBuild(
        totalMs: Double,
        videoClips: Int,
        audioClips: Int,
        viActiveClips: Int,
        viStemHits: Int,
        stabActiveClips: Int,
        viewerMode: String,
        renderSize: CGSize
    ) {
        let ts = LogEntry.entryDateFormatterStatic.string(from: Date())
        let sample = CompositionBuildSample(
            timestamp: ts,
            totalMs: totalMs,
            videoClips: videoClips,
            audioClips: audioClips,
            viActiveClips: viActiveClips,
            viStemHits: viStemHits,
            stabActiveClips: stabActiveClips,
            viewerMode: viewerMode,
            renderSize: "\(Int(renderSize.width))x\(Int(renderSize.height))"
        )
        perfLock.lock()
        buildSamples.append(sample)
        if buildSamples.count > 12 {
            buildSamples.removeFirst(buildSamples.count - 12)
        }
        perfLock.unlock()
        if totalMs >= 120.0 {
            recordPerf(
                String(
                    format: "SLOW BUILD %.0f ms (V=%d A=%d VI=%d/%d STAB=%d mode=%@ %@)",
                    totalMs, videoClips, audioClips, viStemHits, viActiveClips,
                    stabActiveClips, viewerMode, sample.renderSize
                )
            )
        }
    }

    public func systemMemorySummary() -> (rssMB: Double, footprintMB: Double, physicalGB: Double) {
        var basicInfo = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let basicErr = withUnsafeMutablePointer(to: &basicInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
            }
        }
        let rssMB = (basicErr == KERN_SUCCESS) ? Double(basicInfo.resident_size) / (1024.0 * 1024.0) : -1.0

        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let vmErr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        let footprintMB = (vmErr == KERN_SUCCESS) ? Double(vmInfo.phys_footprint) / (1024.0 * 1024.0) : -1.0
        let physicalGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        return (rssMB, footprintMB, physicalGB)
    }

    private func thermalStateLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "SERIOUS"
        case .critical: return "CRITICAL"
        @unknown default: return "unknown"
        }
    }

    /// Telemetria sintetica 100% in memoria per l'header della finestra Log (zero I/O disco).
    public func shortLiveTelemetry() -> String {
        let mem = systemMemorySummary()
        let vi = VoiceIsolationEngine.shared.diagnosticSnapshot(includeDiskSize: false)
        let stab = VideoStabilizationEngine.shared.diagnosticSnapshot(includeDiskSize: false)
        perfLock.lock()
        let lastFrameMs = frameSamples.last?.totalMs
        perfLock.unlock()

        let memStr = mem.footprintMB >= 0
            ? String(format: "RAM %.0f MB", mem.footprintMB)
            : String(format: "RSS %.0f MB", mem.rssMB)
        let frameStr = lastFrameMs.map { String(format: " • Frame %.1fms", $0) } ?? ""
        let viStr = vi.activeJobCount > 0 ? " • VI:\(vi.activeJobCount) run" : ""
        let stabStr = stab.activeJobCount > 0 ? " • STAB:\(stab.activeJobCount) run" : ""
        let dfnStr = vi.dfnModelLoadedInRAM ? " • DFN:RAM" : ""
        return "\(memStr)\(frameStr)\(viStr)\(stabStr)\(dfnStr) • \(logs.count) log"
    }

    public func setTrace(_ phase: String) {
        perfLock.lock()
        currentActiveTrace = phase
        traceStartTime = CFAbsoluteTimeGetCurrent()
        perfLock.unlock()
    }

    public func measure<T>(_ label: String, thresholdMs: Double = 25.0, block: () -> T) -> T {
        let start = CFAbsoluteTimeGetCurrent()
        setTrace(label)
        defer {
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            setTrace("idle")
            if elapsedMs >= thresholdMs {
                recordPerf("SLOW [\(label)] \(String(format: "%.1f", elapsedMs)) ms")
            }
        }
        return block()
    }

    public func startPerformanceMonitoring() {
        guard !isMonitoringStarted else { return }
        isMonitoringStarted = true

        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.lastResignActiveTime = CFAbsoluteTimeGetCurrent()
            self.recordPerf("FOCUS -> didResignActive")
        }

        NotificationCenter.default.addObserver(forName: NSApplication.willBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            self.lastWillBecomeActiveTime = now
            let awaySec = self.lastResignActiveTime.map { now - $0 } ?? 0
            self.recordPerf("FOCUS -> willBecomeActive (away \(String(format: "%.1f", awaySec))s)")
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let deltaMs = self.lastWillBecomeActiveTime.map { (now - $0) * 1000.0 } ?? 0
            self.recordPerf("FOCUS -> didBecomeActive (will->did: \(String(format: "%.1f", deltaMs)) ms)")
            // Schedule an async tick to measure how long it takes main RunLoop to become responsive after activation
            DispatchQueue.main.async {
                let responsiveMs = (CFAbsoluteTimeGetCurrent() - now) * 1000.0
                self.recordPerf("FOCUS -> mainRunLoopReady afterBecomeActive: \(String(format: "%.1f", responsiveMs)) ms")
            }
        }

        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let title = (note.object as? NSWindow)?.title ?? "window"
            self?.recordPerf("WINDOW -> didBecomeKey (\(title))")
        }

        // CFRunLoop stall detector (>40ms single main-thread pass)
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, activity in
            guard let self = self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if activity.contains(.afterWaiting) {
                self.lastRunLoopWakeTime = now
            } else if activity.contains(.beforeWaiting), self.lastRunLoopWakeTime > 0 {
                let busyMs = (now - self.lastRunLoopWakeTime) * 1000.0
                if busyMs >= 45.0 {
                    self.perfLock.lock()
                    let trace = self.currentActiveTrace
                    self.perfLock.unlock()
                    self.recordPerf("RUNLOOP BUSY \(String(format: "%.1f", busyMs)) ms (trace: \(trace))")
                }
                self.lastRunLoopWakeTime = 0
            }
        }
        if let observer = observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            self.runLoopObserver = observer
        }

        // Background watchdog thread checking main-thread responsiveness every 250ms
        let thread = Thread { [weak self] in
            while let self = self, !Thread.current.isCancelled {
                let sem = DispatchSemaphore(value: 0)
                let pingStart = CFAbsoluteTimeGetCurrent()
                DispatchQueue.main.async {
                    sem.signal()
                }
                let res = sem.wait(timeout: .now() + 0.25)
                if res == .timedOut {
                    // Wait until main responds to measure exact duration of hang
                    _ = sem.wait(timeout: .now() + 10.0)
                    let hangMs = (CFAbsoluteTimeGetCurrent() - pingStart) * 1000.0
                    self.perfLock.lock()
                    let trace = self.currentActiveTrace
                    self.perfLock.unlock()
                    self.recordPerf("⚠️ MAIN THREAD HANG DETECTED: \(String(format: "%.0f", hangMs)) ms (trace: \(trace))")
                }
                Thread.sleep(forTimeInterval: 0.35)
            }
        }
        thread.name = "com.vision.hangwatchdog"
        thread.qualityOfService = .utility
        thread.start()
        self.watchdogThread = thread
    }

    public func buildDiagnosticReport(
        activeTimeline: TimelineModel?,
        playerStatus: String?,
        mediaPoolCount: Int
    ) -> String {
        let uptimeSec = CFAbsoluteTimeGetCurrent() - appLaunchTime
        let mem = systemMemorySummary()
        let thermal = thermalStateLabel(ProcessInfo.processInfo.thermalState)
        let cores = ProcessInfo.processInfo.activeProcessorCount

        var lines: [String] = []
        lines.append("=== VISION DIAGNOSTIC REPORT ===")
        lines.append("Timestamp: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append(String(
            format: "Uptime: %.1fs | Footprint: %.1f MB | RSS: %.1f MB | RAM Sistema: %.0f GB | CPU cores: %d | Thermal: %@",
            uptimeSec, mem.footprintMB, mem.rssMB, mem.physicalGB, cores, thermal
        ))
        lines.append("OS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("App Active: \(NSApp.isActive) | KeyWindow: \(NSApp.keyWindow?.title ?? "nil") | Modal: \(NSApp.modalWindow != nil)")

        let se = SpeedEditorManager.shared
        lines.append("Speed Editor: connected=\(se.isConnected) auth=\(se.isAuthenticated) mode=\(se.currentWheelMode.rawValue) sensitivity=\(String(format: "%.2fx", se.wheelSensitivity))")

        // Progetto, Timeline e Proxy
        lines.append("")
        lines.append("--- PROGETTO & TIMELINE ATTIVA ---")
        if let tl = activeTimeline {
            let vAll = tl.videoTracks.flatMap(\.clips)
            let aAll = tl.audioTracks.flatMap(\.clips)
            let pSize = tl.format.size
            let sSize = tl.effectiveSecondaryFormat.size
            let durSec = max(0.0, CMTimeGetSeconds(tl.totalDuration))
            let proxyCount = vAll.filter { $0.mediaItem.proxyURL != nil }.count
            let orphanCount = (vAll + aAll).filter(\.isOrphan).count
            let gradedCount = vAll.filter { !$0.colorGrade.isIdentity }.count
            let customTransformCount = vAll.filter { !$0.transformPrimary.isIdentity || $0.transformSecondary != nil }.count

            lines.append("Progetto: '\(EditorProject.shared.projectName)' | Timeline: '\(tl.name)' (tot timeline progetto: \(EditorProject.shared.timelines.count))")
            lines.append(String(
                format: "Formato R1: %dx%d @ %.2ffps | Hybrid: %@ | R2: %dx%d | Viewer: %@ | Slot edit: %@",
                Int(pSize.width), Int(pSize.height), tl.format.fps,
                tl.isHybridMode ? "ON" : "OFF",
                Int(sSize.width), Int(sSize.height),
                tl.hybridViewerMode.rawValue,
                tl.activeEditingSlot.shortTag
            ))
            lines.append(String(
                format: "Playhead: %.2fs / %.2fs | V(%d):%d clip (proxy=%d, graded=%d, transform=%d) | A(%d):%d clip | Offline:%d | MediaPool:%d",
                tl.playheadSeconds, durSec,
                tl.videoTracks.count, vAll.count, proxyCount, gradedCount, customTransformCount,
                tl.audioTracks.count, aAll.count, orphanCount, mediaPoolCount
            ))
            lines.append("Selection: isSelection=\(tl.isSelection) | filterActive=\(tl.isSmartFilterActive)")
        } else {
            lines.append("(nessuna timeline attiva)")
        }
        if let st = playerStatus {
            lines.append("Player: \(st)")
        }
        let lutActive = (LUTEngine.shared.currentLUTParameters() != nil)
        lines.append("LUT Viewer: \(lutActive ? "ATTIVA" : "OFF/BYPASS") | Vectorscope visibile: \(VectorscopeEngine.shared.isVisible)")

        // Voice Isolation (AI Audio)
        lines.append("")
        lines.append("--- VOICE ISOLATION (AI AUDIO) ---")
        let viSnap = VoiceIsolationEngine.shared.diagnosticSnapshot(includeDiskSize: true)
        lines.append(String(
            format: "Task attivi: %d | Stem indicizzati: %d | Cache disco: %d file (%.1f MB) | DeepFilterNet3 in RAM: %@ | Errori: %d",
            viSnap.activeJobCount,
            viSnap.indexedStemCount,
            viSnap.diskFileCount ?? -1,
            viSnap.cacheSizeMB ?? -1.0,
            viSnap.dfnModelLoadedInRAM ? "SI" : "NO",
            viSnap.errorCount
        ))
        if viSnap.isDownloading {
            lines.append(String(format: "Download DeepFilterNet3 in corso: %.0f%%", (viSnap.downloadProgress ?? 0.0) * 100.0))
        }
        if let dlErr = viSnap.downloadError {
            lines.append("Ultimo errore download VI: \(dlErr)")
        }
        if let tl = activeTimeline {
            var activeVI: [(track: Int, clip: TimelineClip)] = []
            var byEngine: [String: Int] = [:]
            for tr in tl.audioTracks {
                for clip in tr.clips where clip.voiceIsolation.isActive {
                    activeVI.append((tr.id, clip))
                    byEngine[clip.voiceIsolation.engine.shortLabel, default: 0] += 1
                }
            }
            let summary = byEngine.sorted(by: { $0.key < $1.key }).map { "\($0.key):\($0.value)" }.joined(separator: ", ")
            lines.append("Clip VI attive in timeline: \(activeVI.count)" + (summary.isEmpty ? "" : " [\(summary)]"))
            for item in activeVI.prefix(15) {
                let c = item.clip
                let t0 = max(0.0, CMTimeGetSeconds(c.timelineStart))
                let t1 = max(t0, CMTimeGetSeconds(c.timelineEnd))
                let stLabel: String
                switch VoiceIsolationEngine.shared.clipState(for: c) {
                case .ready: stLabel = "ready"
                case .processing(let p): stLabel = String(format: "processing %.0f%%", p * 100.0)
                case .downloadingModel(let p): stLabel = String(format: "downloading %.0f%%", p * 100.0)
                case .modelMissing: stLabel = "modelMissing"
                case .engineUnavailable: stLabel = "unavailable"
                case .failed(let m): stLabel = "failed(\(m))"
                case .idle: stLabel = "idle"
                }
                lines.append(String(
                    format: "  • A%d [%.2fs–%.2fs] '%@' | engine=%@ | int=%.0f%% | state=%@",
                    item.track + 1, t0, t1, c.mediaItem.name,
                    c.voiceIsolation.engine.shortLabel,
                    c.voiceIsolation.clampedIntensity * 100.0,
                    stLabel
                ))
            }
            if activeVI.count > 15 {
                lines.append("  … altre \(activeVI.count - 15) clip VI omesse")
            }
        }
        for err in viSnap.recentErrors {
            lines.append("  ! VI Error: \(err)")
        }

        // Video Stabilization (Pro)
        lines.append("")
        lines.append("--- STABILIZZAZIONE VIDEO (PRO) ---")
        let stabSnap = VideoStabilizationEngine.shared.diagnosticSnapshot(includeDiskSize: true)
        lines.append(String(
            format: "Provider: %@ | Task attivi: %d | Tracce in RAM: %d | SolvedCache in RAM: %d | Cache disco: %d file (%.1f MB) | Errori: %d",
            stabSnap.providerIdentifier,
            stabSnap.activeJobCount,
            stabSnap.loadedTrackCount,
            stabSnap.solvedCacheCount,
            stabSnap.indexedFileCount,
            stabSnap.cacheSizeMB ?? -1.0,
            stabSnap.errorCount
        ))
        if let tl = activeTimeline {
            var activeStab: [(track: Int, clip: TimelineClip)] = []
            var byMode: [String: Int] = [:]
            for tr in tl.videoTracks {
                for clip in tr.clips where clip.stabilization.isActive {
                    activeStab.append((tr.id, clip))
                    byMode[clip.stabilization.mode.shortLabel, default: 0] += 1
                }
            }
            let summary = byMode.sorted(by: { $0.key < $1.key }).map { "\($0.key):\($0.value)" }.joined(separator: ", ")
            lines.append("Clip STAB attive in timeline: \(activeStab.count)" + (summary.isEmpty ? "" : " [\(summary)]"))
            for item in activeStab.prefix(15) {
                let c = item.clip
                let t0 = max(0.0, CMTimeGetSeconds(c.timelineStart))
                let t1 = max(t0, CMTimeGetSeconds(c.timelineEnd))
                let stLabel: String
                switch VideoStabilizationEngine.shared.badgeState(for: c) {
                case .ready(let frames, _): stLabel = "ready(\(frames)f)"
                case .analyzing(let p): stLabel = String(format: "analyzing %.0f%%", p * 100.0)
                case .failed(let m): stLabel = "failed(\(m))"
                case .idle: stLabel = "idle"
                }
                lines.append(String(
                    format: "  • V%d [%.2fs–%.2fs] '%@' | mode=%@ | lock=%@ zoom=%@ sm=%.2f st=%.2f | state=%@",
                    item.track + 1, t0, t1, c.mediaItem.name,
                    c.stabilization.mode.shortLabel,
                    c.stabilization.cameraLock ? "Y" : "N",
                    c.stabilization.zoomEnabled ? "Y" : "N",
                    c.stabilization.clampedSmooth,
                    c.stabilization.clampedStrength,
                    stLabel
                ))
            }
            if activeStab.count > 15 {
                lines.append("  … altre \(activeStab.count - 15) clip STAB omesse")
            }
        }
        for err in stabSnap.recentErrors {
            lines.append("  ! STAB Error: \(err)")
        }

        // Compositor Frame Metrics
        lines.append("")
        lines.append("--- COMPOSITOR / RENDERING (ULTIMI 120 FRAME) ---")
        perfLock.lock()
        let samples = frameSamples
        let builds = buildSamples
        let recentPerf = perfEvents.suffix(80)
        perfLock.unlock()

        if samples.isEmpty {
            lines.append("(nessun frame renderizzato finora)")
        } else {
            let n = Double(samples.count)
            let totals = samples.map(\.totalMs).sorted()
            let avgTotal = totals.reduce(0, +) / n
            let p95Total = totals[min(totals.count - 1, Int(Double(totals.count - 1) * 0.95))]
            let maxTotal = totals.last ?? 0
            let avgGrade = samples.reduce(0.0) { $0 + $1.gradeMs } / n
            let avgStab = samples.reduce(0.0) { $0 + $1.stabLookupMs } / n
            let avgCI = samples.reduce(0.0) { $0 + $1.ciRenderMs } / n
            let stabPct = Double(samples.filter(\.stabApplied).count) * 100.0 / n
            let gradePct = Double(samples.filter(\.gradeApplied).count) * 100.0 / n
            let lutPct = Double(samples.filter(\.lutApplied).count) * 100.0 / n
            let dualPct = Double(samples.filter(\.dualView).count) * 100.0 / n
            let last = samples.last!
            let interSamples = samples.map(\.interFrameMs).filter { $0 > 0 }
            lines.append(String(
                format: "Frame (%d): avg=%.1fms p95=%.1fms max=%.1fms | last=%dx%d",
                samples.count, avgTotal, p95Total, maxTotal, last.width, last.height
            ))
            if !interSamples.isEmpty {
                let avgInter = interSamples.reduce(0.0, +) / Double(interSamples.count)
                let maxInter = interSamples.max() ?? 0.0
                let effFPS = avgInter > 0.1 ? (1000.0 / avgInter) : 0.0
                lines.append(String(
                    format: "Consegna AVFoundation: ~%.1f fps | interFrame avg=%.1fms max=%.1fms (%d intervalli)",
                    effFPS, avgInter, maxInter, interSamples.count
                ))
            }
            lines.append(String(
                format: "Breakdown medio: grade=%.2fms stabLookup=%.2fms ciRender=%.2fms",
                avgGrade, avgStab, avgCI
            ))
            lines.append(String(
                format: "Attivi sui frame: STAB=%.0f%% GRADE=%.0f%% LUT=%.0f%% DUAL=%.0f%%",
                stabPct, gradePct, lutPct, dualPct
            ))
        }

        // Ultime ricomposizioni AVFoundation
        lines.append("")
        lines.append("--- ULTIME RICOMPOSIZIONI AVFOUNDATION ---")
        if builds.isEmpty {
            lines.append("(nessuna ricomposizione registrata)")
        } else {
            for b in builds {
                lines.append(String(
                    format: "[%@] %.0fms | V=%d A=%d | VI=%d/%d | STAB=%d | mode=%@ | %@",
                    b.timestamp, b.totalMs, b.videoClips, b.audioClips,
                    b.viStemHits, b.viActiveClips, b.stabActiveClips,
                    b.viewerMode, b.renderSize
                ))
            }
        }

        lines.append("")
        lines.append("--- FOCUS / HANG / RUNLOOP / SLOW FRAME EVENTS ---")
        if recentPerf.isEmpty {
            lines.append("(nessun evento perf > soglia registrato)")
        } else {
            lines.append(contentsOf: recentPerf)
        }

        lines.append("")
        lines.append("--- RECENT APP LOGS ---")
        for entry in logs.suffix(80) {
            lines.append(entry.formattedString)
        }
        return lines.joined(separator: "\n")
    }
}

private extension DebugLogger.LogEntry {
    static let entryDateFormatterStatic: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()
}
