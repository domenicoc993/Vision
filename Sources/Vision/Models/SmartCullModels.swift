import CoreMedia
import Foundation

// MARK: - Input Clip Descriptor

public struct SmartCullInputClip: Sendable {
    public let mediaItem: MediaItem
    public let sourceInSeconds: Double
    public let sourceOutSeconds: Double
    public let orientation: ClipOrientation

    public var durationSeconds: Double {
        max(0.0, sourceOutSeconds - sourceInSeconds)
    }

    public init(
        mediaItem: MediaItem,
        sourceInSeconds: Double,
        sourceOutSeconds: Double,
        orientation: ClipOrientation? = nil
    ) {
        let totalDur = max(0.0, CMTimeGetSeconds(mediaItem.duration))
        let clampedIn = max(0.0, min(totalDur, sourceInSeconds))
        let clampedOut = max(clampedIn, min(totalDur, sourceOutSeconds))
        self.mediaItem = mediaItem
        self.sourceInSeconds = clampedIn
        self.sourceOutSeconds = clampedOut
        self.orientation = orientation ?? mediaItem.orientation
    }

    /// Costruisce la lista di clip video da una selezione del Media Pool / cartella.
    public static func fromMediaItems(_ items: [MediaItem]) -> [SmartCullInputClip] {
        items
            .filter { $0.hasVideo && CMTimeGetSeconds($0.duration) >= 0.6 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map {
                SmartCullInputClip(
                    mediaItem: $0,
                    sourceInSeconds: 0.0,
                    sourceOutSeconds: max(0.0, CMTimeGetSeconds($0.duration)),
                    orientation: $0.orientation
                )
            }
    }

    /// Costruisce la lista di spezzoni video da una Selezione o Timeline esistente.
    public static func fromTimeline(_ timeline: TimelineModel) -> [SmartCullInputClip] {
        var entries: [(start: Double, track: Int, clip: TimelineClip)] = []
        for track in timeline.videoTracks {
            for clip in track.clips where clip.mediaItem.hasVideo {
                let sIn = CMTimeGetSeconds(clip.sourceIn)
                let sOut = CMTimeGetSeconds(clip.sourceOut)
                if sOut - sIn >= 0.6 {
                    entries.append((CMTimeGetSeconds(clip.timelineStart), track.id, clip))
                }
            }
        }
        entries.sort {
            if abs($0.start - $1.start) > 0.001 { return $0.start < $1.start }
            return $0.track < $1.track
        }
        return entries.map { entry in
            SmartCullInputClip(
                mediaItem: entry.clip.mediaItem,
                sourceInSeconds: CMTimeGetSeconds(entry.clip.sourceIn),
                sourceOutSeconds: CMTimeGetSeconds(entry.clip.sourceOut),
                orientation: entry.clip.orientation
            )
        }
    }
}

// MARK: - Options & Presets

public enum SmartCullLUTMode: String, CaseIterable, Codable, Sendable {
    case visionConfigured = "LUT configurata in Vision"
    case panasonicVLog = "Panasonic V-Log -> Rec.709 (Integrata)"
    case none = "Nessuna LUT (Clip già Rec.709)"
}

public enum SmartCullDedupStrength: String, CaseIterable, Codable, Sendable {
    case off = "Disattivo"
    case light = "Leggero"
    case balanced = "Bilanciato (Consigliato)"
    case aggressive = "Aggressivo"

    public var thresholds: (crossClip: Double, sameClip: Double)? {
        switch self {
        case .off: return nil
        case .light: return (0.18, 0.26)
        case .balanced: return (0.24, 0.34)
        case .aggressive: return (0.30, 0.42)
        }
    }
}

public enum SmartCullMaxClipDuration: String, CaseIterable, Codable, Sendable {
    case six = "6 secondi"
    case ten = "10 secondi (Consigliato)"
    case fifteen = "15 secondi"
    case unlimited = "Intera porzione buona"

    public var seconds: Double? {
        switch self {
        case .six: return 6.0
        case .ten: return 10.0
        case .fifteen: return 15.0
        case .unlimited: return nil
        }
    }
}

public struct SmartCullOptions: Codable, Sendable {
    public var outputSelectionName: String
    public var targetNetRatio: Double
    public var maxSubClipDuration: SmartCullMaxClipDuration
    public var dedupStrength: SmartCullDedupStrength
    public var lutMode: SmartCullLUTMode
    public var useProxiesWhenAvailable: Bool
    public var addPeakMarkers: Bool
    public var includeLinkedAudio: Bool

    public init(
        outputSelectionName: String = "Selezione AI",
        targetNetRatio: Double = 0.28,
        maxSubClipDuration: SmartCullMaxClipDuration = .ten,
        dedupStrength: SmartCullDedupStrength = .balanced,
        lutMode: SmartCullLUTMode = .visionConfigured,
        useProxiesWhenAvailable: Bool = true,
        addPeakMarkers: Bool = true,
        includeLinkedAudio: Bool = true
    ) {
        self.outputSelectionName = outputSelectionName
        self.targetNetRatio = max(0.10, min(0.80, targetNetRatio))
        self.maxSubClipDuration = maxSubClipDuration
        self.dedupStrength = dedupStrength
        self.lutMode = lutMode
        self.useProxiesWhenAvailable = useProxiesWhenAvailable
        self.addPeakMarkers = addPeakMarkers
        self.includeLinkedAudio = includeLinkedAudio
    }
}

// MARK: - Live Progress

public struct SmartCullProgress: Sendable {
    public let currentIndex: Int
    public let totalClips: Int
    public let clipName: String
    public let phase: String
    public let fractionCompleted: Double
    public let elapsedSeconds: Double
    public let estimatedRemainingSeconds: Double?

    public init(
        currentIndex: Int,
        totalClips: Int,
        clipName: String,
        phase: String,
        fractionCompleted: Double,
        elapsedSeconds: Double,
        estimatedRemainingSeconds: Double?
    ) {
        self.currentIndex = currentIndex
        self.totalClips = totalClips
        self.clipName = clipName
        self.phase = phase
        self.fractionCompleted = fractionCompleted
        self.elapsedSeconds = elapsedSeconds
        self.estimatedRemainingSeconds = estimatedRemainingSeconds
    }
}

// MARK: - Diagnostic Trace & Report Models

public struct SmartCullFrameMetric: Codable, Sendable {
    public let timeSeconds: Double
    public let aesRaw: Double
    public let aesNorm: Double
    public let sharpNorm: Double
    public let stabilityNorm: Double
    public let exposureNorm: Double
    public let faceCount: Int
    public let bestFaceQuality: Double
    public let isUtility: Bool
    public let category: String
    public let rawScore: Double
    public let smoothScore: Double
}

public struct SmartCullClipTrace: Codable, Sendable {
    public let mediaItemId: UUID
    public let fileName: String
    public let matchFileName: String
    public let durationSeconds: Double
    public let analyzedStart: Double
    public let analyzedEnd: Double
    public let usedProxy: Bool
    public let frames: [SmartCullFrameMetric]
}

public struct SmartCullSubClipRecord: Codable, Sendable {
    public let id: String
    public let inputIndex: Int
    public let mediaItemId: UUID
    public let fileName: String
    public let matchFileName: String
    public let filePath: String
    public let clipDurationSeconds: Double
    public let sourceIn: Double
    public let sourceOut: Double
    public let duration: Double
    public let peakTimeSeconds: Double
    public let orientationRaw: String
    public let category: String
    public let topLabel: String
    public let meanScore: Double
    public let peakScore: Double
    public let aesRaw: Double
    public let aesNorm: Double
    public let sharpNorm: Double
    public let stabilityNorm: Double
    public let exposureNorm: Double
    public let faceCount: Int
    public let bestFaceQuality: Double
    public let utilityFlag: Bool
    public var priority: Int?
    public var status: String // "P1", "P2", "P3", "duplicate", "rejected_low_score"
    public var isDuplicateOf: String?
    public var duplicateDistance: Double?
    public var rejectReason: String?
}

public struct SmartCullDuplicatePairRecord: Codable, Sendable {
    public let winnerId: String
    public let winnerFile: String
    public let winnerPeakTime: Double
    public let winnerScore: Double
    public let dupId: String
    public let dupFile: String
    public let dupPeakTime: Double
    public let dupScore: Double
    public let distance: Double
    public let category: String
}

public struct SmartCullRejectedClipRecord: Codable, Sendable {
    public let mediaItemId: UUID
    public let fileName: String
    public let matchFileName: String
    public let filePath: String
    public let durationSeconds: Double
    public let peakTimeSeconds: Double
    public let bestScore: Double
    public let aesRaw: Double
    public let aesNorm: Double
    public let sharpNorm: Double
    public let stabilityNorm: Double
    public let exposureNorm: Double
    public let isUtility: Bool
    public let reason: String
}

public struct SmartCullReport: Codable, Sendable {
    public let reportId: UUID
    public let generatedAt: String
    public let projectId: UUID
    public let projectName: String
    public let sourceLabel: String
    public var generatedTimelineId: UUID?
    public var generatedTimelineName: String
    public let options: SmartCullOptions
    public let usedAestheticsAPI: Bool
    public let proxyClipsCount: Int
    public let totalClips: Int
    public let failedClips: Int
    public let totalRawDurationSec: Double
    public let totalNetDurationSec: Double
    public let netPercentOfRaw: Double
    public let elapsedSec: Double
    public let sharpP10: Double
    public let sharpP90: Double
    public let p1Count: Int
    public let p1DurationSec: Double
    public let p2Count: Int
    public let p2DurationSec: Double
    public let p3Count: Int
    public let p3DurationSec: Double
    public let duplicateCount: Int
    public let rejectedClipCount: Int
    public let rejectedLowScoreCount: Int
    public let rejectedByReason: [String: Int]
    public let selectedByCategory: [String: Int]
    public let candidates: [SmartCullSubClipRecord]
    public let duplicatePairs: [SmartCullDuplicatePairRecord]
    public let rejectedClips: [SmartCullRejectedClipRecord]
    public let clipTraces: [SmartCullClipTrace]
}

// MARK: - Persistent Report Store

public enum SmartCullReportStore {
    public static var reportsDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("Vision", isDirectory: true)
            .appendingPathComponent("SmartCullReports", isDirectory: true)
    }

    @discardableResult
    public static func save(_ report: SmartCullReport) -> URL? {
        let fm = FileManager.default
        let dir = reportsDirectoryURL
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(report.reportId.uuidString).json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            DebugLogger.shared.log("SmartCullReportStore: errore salvataggio report: \(error.localizedDescription)", level: .error)
            return nil
        }
    }

    public static func loadReport(at url: URL) -> SmartCullReport? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SmartCullReport.self, from: data)
    }

    public static func allReports(forProjectId projectId: UUID? = nil) -> [SmartCullReport] {
        let fm = FileManager.default
        let dir = reportsDirectoryURL
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return []
        }
        var reports: [SmartCullReport] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let rep = loadReport(at: url) else { continue }
            if let pid = projectId, rep.projectId != pid { continue }
            reports.append(rep)
        }
        reports.sort { $0.generatedAt > $1.generatedAt }
        return reports
    }

    public static func loadReport(forTimelineId id: UUID) -> SmartCullReport? {
        let all = allReports(forProjectId: nil)
        return all.first(where: { $0.generatedTimelineId == id })
    }
}
