import Foundation
import AVFoundation

public enum ClipEdge {
    case start
    case end
}

public struct ClipboardClipEntry {
    public let mediaItem: MediaItem
    public let sourceIn: CMTime
    public let sourceOut: CMTime
    public let relativeStart: CMTime
    public let trackIndex: Int
    public let isVideo: Bool
    public let orientation: ClipOrientation
    public let linkGroupId: UUID?
    public let speed: Double
    public let span: Int
    public let beatMarkers: [Double]
    public let beatBPM: Double?
    public let markers: [Double]
    public let priority: Int?
    public let selectionSourceIn: Double?
    public let selectionSourceOut: Double?
    public let colorTag: ClipColorTag?
    public let volumeDb: Double
    public let fadeInSeconds: Double
    public let fadeOutSeconds: Double
    public let voiceIsolation: ClipVoiceIsolation
    public let exposureOffset: Double
    public let shadows: Double
    public let highlights: Double
    public let wbTemp: Double
    public let wbTint: Double
    public let contrastLum: Double
    public let contrastNorm: Double
    public let hsvSaturation: Double
    public let transformPrimary: ClipTransform
    public let transformSecondary: ClipTransform?
    public let stabilization: ClipStabilization
}

public final class VisionTimelineClipboard {
    public static let shared = VisionTimelineClipboard()
    public var entries: [ClipboardClipEntry] = []
    private init() {}
}

public struct SelectionSmartFilter: Equatable {
    public var includePriority1: Bool = false
    public var includePriority2: Bool = false
    public var includePriority3: Bool = false
    public var includePriority4: Bool = false
    public var includeNoPriority: Bool = false
    public var includeWithMarkers: Bool = false
    public var includeWithoutMarkers: Bool = false

    public var isActive: Bool {
        includePriority1 || includePriority2 || includePriority3 || includePriority4 || includeNoPriority || includeWithMarkers || includeWithoutMarkers
    }

    public func matches(_ clip: TimelineClip) -> Bool {
        guard isActive else { return true }

        let hasPriorityFilter = includePriority1 || includePriority2 || includePriority3 || includePriority4 || includeNoPriority
        if hasPriorityFilter {
            let pOk: Bool
            switch clip.priority {
            case 1?: pOk = includePriority1
            case 2?: pOk = includePriority2
            case 3?: pOk = includePriority3
            case 4?: pOk = includePriority4
            default: pOk = includeNoPriority
            }
            if !pOk { return false }
        }

        let hasMarkerFilter = includeWithMarkers || includeWithoutMarkers
        if hasMarkerFilter {
            let hasMarkers = !clip.markers.isEmpty
            if !((hasMarkers && includeWithMarkers) || (!hasMarkers && includeWithoutMarkers)) {
                return false
            }
        }

        return true
    }
}

public enum AutoFillOrderMode: String, CaseIterable {
    case chronological = "Cronologia Elastica (ordine Selezione)"
    case random = "Casuale (Random)"
    case chronologicalRandom = "Random Cronologico (1ª…ultima)"
    case inclusive = "Tutte le Clip (anche più corte)"
}

public enum AutoFillTargetScope: Int, CaseIterable {
    case emptyCagesOnly = 0
    case replaceUnlocked = 1

    public var title: String {
        switch self {
        case .emptyCagesOnly: return "Solo gabbie vuote"
        case .replaceUnlocked: return "Rigenera non spuntate"
        }
    }
}

public enum AutoFillStartMode: Int, CaseIterable {
    case fromFirstCage = 0
    case fromPlayhead = 1
}

public enum AutoFillOverflowMode: Int, CaseIterable {
    case excludeRemaining = 0
    case appendRemaining = 1

    public var title: String {
        switch self {
        case .excludeRemaining: return "Escludi rimanenti"
        case .appendRemaining: return "Accoda rimanenti"
        }
    }
}

public struct DraggedTimelineSegmentPayload: Codable, Sendable {
    public let sourceTimelineId: UUID
    public let mediaItemId: UUID
    public let mediaURLPath: String
    public let sourceClipId: UUID
    public let isVideo: Bool
    public let sourceInSeconds: Double
    public let sourceOutSeconds: Double
    public let speed: Double
    public let orientationRaw: String
    public let markers: [Double]
    public let priority: Int?
    public let colorTagRaw: String?
    public let volumeDb: Double
    public let fadeInSeconds: Double
    public let fadeOutSeconds: Double
    public let voiceIsolation: ClipVoiceIsolation?
    public let exposureOffset: Double
    public let shadows: Double
    public let highlights: Double
    public let wbTemp: Double
    public let wbTint: Double
    public let contrastLum: Double
    public let contrastNorm: Double
    public let hsvSaturation: Double
    public let linkedAudioSourceInSeconds: Double?
    public let linkedAudioSourceOutSeconds: Double?
    public let linkedAudioVolumeDb: Double?
    public let linkedAudioFadeIn: Double?
    public let linkedAudioFadeOut: Double?
    public let linkedAudioVoiceIsolation: ClipVoiceIsolation?
    public let transformPrimary: ClipTransform?
    public let transformSecondary: ClipTransform?
    public let stabilization: ClipStabilization?

    public var durationSeconds: Double {
        max(0.05, (sourceOutSeconds - sourceInSeconds) / max(0.01, speed))
    }

    public var isAudioOnly: Bool {
        !isVideo
    }

    public var mediaFileURL: URL {
        URL(fileURLWithPath: mediaURLPath)
    }
}

public struct GridCageSlot {
    public let cage: RhythmicCage
    public let clip: TimelineClip?
    public let isContinuation: Bool
    public let isAppendedTail: Bool

    public init(cage: RhythmicCage, clip: TimelineClip?, isContinuation: Bool, isAppendedTail: Bool = false) {
        self.cage = cage
        self.clip = clip
        self.isContinuation = isContinuation
        self.isAppendedTail = isAppendedTail
    }
}

public struct QuickFillMarkerSegment {
    public let payload: DraggedTimelineSegmentPayload
    public let mediaItem: MediaItem
    public let anchorMarkerSeconds: Double
}

public struct QuickFillResult {
    public let filledCagesCount: Int
    public let appendedCount: Int
    public let totalMarkersUsed: Int
    public let emptyCagesRemaining: Int
    public let markerCount: Int
    public let totalCagesCount: Int
}

public struct AutoFillForecast {
    public let totalTargetCages: Int
    public let lockedCagesCount: Int
    public let unlockedCagesCount: Int
    public let selectionClipCount: Int
    public let p4Count: Int
    public let p1Count: Int
    public let p2Count: Int
    public let p3Count: Int
    public let predictedUniqueCount: Int
    public let predictedSubsegmentCount: Int
    public let predictedFilledCount: Int
    public let predictedEmptyCount: Int
    public let startingCageNumber: Int // 1-based index in full cage list
    public let averageCageDurationSeconds: Double
    public let availableCagesDurationSeconds: Double
    public let singleSliceEstimatedSeconds: Double
    public let singleSliceEstimatedCount: Int
    public let multiSliceEstimatedSeconds: Double
    public let multiSliceEstimatedCount: Int
}

public struct AutoFillResult {
    public let filledCount: Int
    public let totalUnlockedCages: Int
    public let lockedCagesCount: Int
    public let primaryUniqueCount: Int
    public let subsegmentCount: Int
    public let remainingEmptyCages: Int
    public let movedAudioToA2: Bool
    public let appendedCount: Int

    public init(
        filledCount: Int,
        totalUnlockedCages: Int,
        lockedCagesCount: Int,
        primaryUniqueCount: Int,
        subsegmentCount: Int,
        remainingEmptyCages: Int,
        movedAudioToA2: Bool,
        appendedCount: Int = 0
    ) {
        self.filledCount = filledCount
        self.totalUnlockedCages = totalUnlockedCages
        self.lockedCagesCount = lockedCagesCount
        self.primaryUniqueCount = primaryUniqueCount
        self.subsegmentCount = subsegmentCount
        self.remainingEmptyCages = remainingEmptyCages
        self.movedAudioToA2 = movedAudioToA2
        self.appendedCount = appendedCount
    }
}

public enum AudioTrackChannelFormat: String, Codable, CaseIterable, Sendable {
    case mono
    case stereo
    case surround51
    case surround71

    public var displayName: String {
        switch self {
        case .mono: return "Mono (1.0)"
        case .stereo: return "Stereo (2.0)"
        case .surround51: return "5.1 Surround"
        case .surround71: return "7.1 Surround"
        }
    }

    public var shortTag: String {
        switch self {
        case .mono: return "1.0"
        case .stereo: return "2.0"
        case .surround51: return "5.1"
        case .surround71: return "7.1"
        }
    }

    public var shortButtonTitle: String {
        switch self {
        case .mono: return "Mono"
        case .stereo: return "Stereo"
        case .surround51: return "5.1"
        case .surround71: return "7.1"
        }
    }

    public var channelCount: Int {
        switch self {
        case .mono: return 1
        case .stereo: return 2
        case .surround51: return 6
        case .surround71: return 8
        }
    }
}

public struct AudioDuckingRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var isEnabled: Bool
    /// Track IDs (0-based) grouped as a single ducked music bed (e.g. [3, 4] for A4 + A5).
    public var targetTrackIds: [Int]
    /// Track IDs (0-based) listened to post-VI as speech/sidechain triggers (e.g. [1, 2] for A2 + A3).
    public var sourceTrackIds: [Int]
    /// Gain reduction in dB while speech is active (`-30.0 ... -1.0`).
    public var duckAmountDb: Double
    /// Activity detection threshold in dB RMS (`-55.0 ... -12.0`).
    public var sensitivityDb: Double
    /// Short pause threshold in seconds (`1.0 ... 15.0`): pauses shorter than this stay down or barely breathe.
    public var shortPauseHoldSeconds: Double
    /// Long pause threshold in seconds (`6.0 ... 30.0`): pauses >= this smoothly swell back to 0 dB (100%).
    public var longPauseFullLiftSeconds: Double
    /// Subtle lift fraction (`0.0 ... 0.60`) during intermediate pauses near `shortPauseHoldSeconds`.
    public var partialLiftPercent: Double

    public init(
        id: UUID = UUID(),
        isEnabled: Bool = true,
        targetTrackIds: [Int],
        sourceTrackIds: [Int],
        duckAmountDb: Double = -14.0,
        sensitivityDb: Double = -34.0,
        shortPauseHoldSeconds: Double = 5.5,
        longPauseFullLiftSeconds: Double = 14.0,
        partialLiftPercent: Double = 0.25
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.targetTrackIds = Array(Set(targetTrackIds)).sorted()
        self.sourceTrackIds = Array(Set(sourceTrackIds).subtracting(targetTrackIds)).sorted()
        self.duckAmountDb = max(-30.0, min(-1.0, duckAmountDb))
        self.sensitivityDb = max(-55.0, min(-12.0, sensitivityDb))
        self.shortPauseHoldSeconds = max(1.0, min(15.0, shortPauseHoldSeconds))
        self.longPauseFullLiftSeconds = max(self.shortPauseHoldSeconds + 1.0, min(30.0, max(6.0, longPauseFullLiftSeconds)))
        self.partialLiftPercent = max(0.0, min(0.60, partialLiftPercent))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let targets = try c.decodeIfPresent([Int].self, forKey: .targetTrackIds) ?? []
        let sources = try c.decodeIfPresent([Int].self, forKey: .sourceTrackIds) ?? []
        let duckAmount = try c.decodeIfPresent(Double.self, forKey: .duckAmountDb) ?? -14.0
        let sens = try c.decodeIfPresent(Double.self, forKey: .sensitivityDb) ?? -34.0
        let shortHold = try c.decodeIfPresent(Double.self, forKey: .shortPauseHoldSeconds) ?? 5.5
        let longLift = try c.decodeIfPresent(Double.self, forKey: .longPauseFullLiftSeconds) ?? 14.0
        let partial = try c.decodeIfPresent(Double.self, forKey: .partialLiftPercent) ?? 0.25
        self.init(
            id: id,
            isEnabled: isEnabled,
            targetTrackIds: targets,
            sourceTrackIds: sources,
            duckAmountDb: duckAmount,
            sensitivityDb: sens,
            shortPauseHoldSeconds: shortHold,
            longPauseFullLiftSeconds: longLift,
            partialLiftPercent: partial
        )
    }

    public var clampedDuckAmountDb: Double { max(-30.0, min(-1.0, duckAmountDb)) }
    public var clampedSensitivityDb: Double { max(-55.0, min(-12.0, sensitivityDb)) }
    public var clampedShortPauseHoldSeconds: Double { max(1.0, min(15.0, shortPauseHoldSeconds)) }
    public var clampedLongPauseFullLiftSeconds: Double {
        max(clampedShortPauseHoldSeconds + 1.0, min(30.0, max(6.0, longPauseFullLiftSeconds)))
    }
    public var clampedPartialLiftPercent: Double { max(0.0, min(0.60, partialLiftPercent)) }
}

public struct TimelineTrack: Identifiable, Hashable {
    public var id: Int
    public var name: String
    public let mediaType: AVMediaType
    public var clips: [TimelineClip]
    public var isEnabled: Bool
    public var isLocked: Bool
    /// `nil` = default (attivo solo per clip audio pure senza video), `true` = forzato attivo, `false` = disattivo su tutta la traccia.
    public var generatesCages: Bool?
    public var channelFormat: AudioTrackChannelFormat
    public var volumeDb: Double
    public var voiceIsolation: ClipVoiceIsolation

    public var linearGain: Float {
        if volumeDb <= -59.5 { return 0.0 }
        return Float(pow(10.0, volumeDb / 20.0))
    }

    public init(
        id: Int,
        name: String,
        mediaType: AVMediaType,
        clips: [TimelineClip] = [],
        isEnabled: Bool = true,
        isLocked: Bool = false,
        generatesCages: Bool? = nil,
        channelFormat: AudioTrackChannelFormat = .stereo,
        volumeDb: Double = 0.0,
        voiceIsolation: ClipVoiceIsolation = ClipVoiceIsolation()
    ) {
        self.id = id
        self.name = name
        self.mediaType = mediaType
        self.clips = clips
        self.isEnabled = isEnabled
        self.isLocked = isLocked
        self.generatesCages = generatesCages
        self.channelFormat = channelFormat
        self.volumeDb = max(-60.0, min(12.0, volumeDb))
        self.voiceIsolation = voiceIsolation
    }
}

public final class TimelineModel {
    public var id: UUID = UUID()
    public var name: String = "Timeline 1"
    public var isSelection: Bool // Special timeline used purely for selecting/trimming highlights before editing
    public var linkedAISelectionId: UUID? = nil // When non-nil, links a "- Scarti" selection back to its parent AI selection
    public var isTemporaryCompare: Bool = false // Timeline temporanea in memoria per Modalità Confronta (mai salvata su DB) = false

    public var isRejectedSelection: Bool {
        isSelection && (linkedAISelectionId != nil || name.hasSuffix(" - Scarti"))
    }

    public func resolveLinkedParentSelection(in timelines: [TimelineModel]) -> TimelineModel? {
        if let parentId = linkedAISelectionId,
           let match = timelines.first(where: { $0.id == parentId && $0.id != self.id }) {
            return match
        }
        let suffix = " - Scarti"
        if name.hasSuffix(suffix) {
            let parentName = String(name.dropLast(suffix.count))
            if let match = timelines.first(where: { $0.id != self.id && $0.isSelection && $0.name == parentName }) {
                return match
            }
        }
        return nil
    }

    public var videoTracks: [TimelineTrack]
    public var audioTracks: [TimelineTrack]
    public var audioDuckingRules: [AudioDuckingRule] = []
    public var selectedAudioTrackId: Int? = nil {
        didSet {
            if oldValue != selectedAudioTrackId {
                NotificationCenter.default.post(name: Self.selectionChangedNotification, object: self)
            }
        }
    }

    // Multi-selection support (Marquee box selection & multi-select)
    public static let selectionChangedNotification = Notification.Name("TimelineModel.selectionChanged")
    public var selectedClipIds: Set<UUID> = [] {
        didSet {
            if !selectedClipIds.isEmpty && selectedAudioTrackId != nil {
                selectedAudioTrackId = nil
            }
            if oldValue != selectedClipIds {
                NotificationCenter.default.post(name: Self.selectionChangedNotification, object: self)
            }
        }
    }
    public var selectedClipId: UUID? {
        get {
            guard !selectedClipIds.isEmpty else { return nil }
            for track in videoTracks {
                if let vClip = track.clips.first(where: { selectedClipIds.contains($0.id) }) {
                    return vClip.id
                }
            }
            for track in audioTracks {
                if let aClip = track.clips.first(where: { selectedClipIds.contains($0.id) }) {
                    return aClip.id
                }
            }
            return selectedClipIds.first
        }
        set {
            if let id = newValue {
                selectedClipIds = [id]
            } else {
                selectedClipIds.removeAll()
            }
        }
    }

    /// Risolve in modo deterministico l'ID della clip video selezionata (o della clip video collegata se è selezionato solo il companion audio).
    public func resolvedVideoClipId(for ids: Set<UUID>? = nil) -> UUID? {
        let targetIds = ids ?? selectedClipIds
        guard !targetIds.isEmpty else { return nil }
        for track in videoTracks {
            if let vClip = track.clips.first(where: { targetIds.contains($0.id) }) {
                return vClip.id
            }
        }
        for track in audioTracks {
            if let aClip = track.clips.first(where: { targetIds.contains($0.id) }) {
                if let lid = aClip.linkGroupId {
                    for vTrack in videoTracks {
                        if let vClip = vTrack.clips.first(where: { $0.linkGroupId == lid }) {
                            return vClip.id
                        }
                    }
                }
                if isSelection {
                    let aStart = CMTimeGetSeconds(aClip.timelineStart)
                    let aEnd = CMTimeGetSeconds(aClip.timelineEnd)
                    for vTrack in videoTracks {
                        if let vClip = vTrack.clips.first(where: {
                            $0.mediaItem.url == aClip.mediaItem.url &&
                            abs(CMTimeGetSeconds($0.timelineStart) - aStart) < 0.025 &&
                            abs(CMTimeGetSeconds($0.timelineEnd) - aEnd) < 0.025
                        }) {
                            return vClip.id
                        }
                    }
                }
            }
        }
        return nil
    }

    public var format: TimelineFormat = .fhdLandscape

    // MARK: - Hybrid Dual-Resolution Timeline
    public var isHybridMode: Bool = false
    public var secondaryFormat: TimelineFormat? = nil
    public var secondaryDefaultScaling: ClipScalingMode = .fill
    public var hybridViewerMode: HybridViewerMode = .primary
    public var activeEditingSlot: TimelineResolutionSlot = .primary

    /// Formato secondario effettivo (con FPS sincronizzato al formato primario `R1`).
    public var effectiveSecondaryFormat: TimelineFormat {
        let baseFps = format.fps > 0 ? format.fps : 25.0
        if let sec = secondaryFormat, sec.size.width >= 64, sec.size.height >= 64 {
            return TimelineFormat(id: sec.id, name: sec.name, size: sec.size, fps: baseFps)
        }
        let isPortraitOrSquare = format.size.height > format.size.width
        let fallback = isPortraitOrSquare ? TimelineFormat.fhdLandscape : TimelineFormat.fhdVertical
        return TimelineFormat(id: fallback.id, name: fallback.name, size: fallback.size, fps: baseFps)
    }

    public func format(for slot: TimelineResolutionSlot) -> TimelineFormat {
        switch slot {
        case .primary:
            return format
        case .secondary:
            return effectiveSecondaryFormat
        }
    }

    public var activeViewerDisplaySize: CGSize {
        guard isHybridMode else { return format.size }
        switch hybridViewerMode {
        case .primary:
            return format.size
        case .secondary:
            return effectiveSecondaryFormat.size
        case .both:
            return DualViewportLayout.compute(
                primarySize: format.size,
                secondarySize: effectiveSecondaryFormat.size
            ).canvasSize
        }
    }

    public func resolvedTransform(for clip: TimelineClip, slot: TimelineResolutionSlot) -> ClipTransform {
        clip.resolvedTransform(for: slot, secondaryDefaultScaling: secondaryDefaultScaling)
    }

    @discardableResult
    public func applyHybridSettings(
        primaryFormat: TimelineFormat,
        isHybridMode: Bool,
        secondaryFormat: TimelineFormat?,
        secondaryDefaultScaling: ClipScalingMode
    ) -> (fpsChanged: Bool, adjustedClips: Int) {
        let conv = applyFormatConversion(to: primaryFormat)
        self.isHybridMode = isHybridMode
        self.secondaryDefaultScaling = secondaryDefaultScaling
        if isHybridMode {
            let baseFps = primaryFormat.fps > 0 ? primaryFormat.fps : 25.0
            if let sec = secondaryFormat, sec.size.width >= 64, sec.size.height >= 64 {
                self.secondaryFormat = TimelineFormat(id: sec.id, name: sec.name, size: sec.size, fps: baseFps)
            } else {
                self.secondaryFormat = self.effectiveSecondaryFormat
            }
        } else {
            self.secondaryFormat = secondaryFormat.map {
                TimelineFormat(id: $0.id, name: $0.name, size: $0.size, fps: primaryFormat.fps > 0 ? primaryFormat.fps : 25.0)
            }
            self.hybridViewerMode = .primary
            self.activeEditingSlot = .primary
        }
        return conv
    }

    // Pro NLE toggles
    public var isLinkActive: Bool = true                  // Link / Unlink A/V
    public var isSnappingActive: Bool = true              // Magnet / Snapping (Resolve style)
    public var isSelectionFollowsPlayhead: Bool = false   // Seleziona clip sotto la testina (Resolve style)
    public var isRippleTrimMode: Bool = true              // T = Trim senza scarto (Ripple), A = Selezione con scarto (Non-Ripple)
    public var isCageLockActive: Bool = true              // Blocco Cage: aggancia inizio/fine clip alle sbarre (OFF = montaggio libero)
    public var isSelectionSourceConstrained: Bool = true  // Sorgente come Selezione (U): ON = rispetta selectionSourceIn/Out, OFF = intera clip originale
    public var isEmptyGapsHighlighted: Bool = true        // Strumento Ghost: attivo all'avvio per evidenziare in rosso i vuoti video

    public func sourceBounds(for clip: TimelineClip) -> (minSec: Double, maxSec: Double) {
        if isSelectionSourceConstrained {
            return clip.effectiveSourceBounds
        }
        return (0.0, max(0.0, CMTimeGetSeconds(clip.mediaItem.duration)))
    }

    public func isUsingSelectionExtractBounds(for clip: TimelineClip) -> Bool {
        isSelectionSourceConstrained && (clip.selectionSourceIn != nil || clip.selectionSourceOut != nil)
    }

    /// Restituisce gli intervalli `[start, end]` privi di qualsiasi clip video (vuoti video) fino alla fine dell'ultima clip video, ignorando le tracce audio.
    public func emptyTimelineGapIntervals() -> [(start: Double, end: Double)] {
        var intervals: [(start: Double, end: Double)] = []
        intervals.reserveCapacity(64)

        for track in videoTracks {
            for (clip, dStart) in displayedClips(isVideo: true, trackIndex: track.id) {
                let s = max(0.0, CMTimeGetSeconds(dStart))
                let d = CMTimeGetSeconds(clip.duration)
                if d > 0.001 {
                    intervals.append((s, s + d))
                }
            }
        }

        guard !intervals.isEmpty else { return [] }
        intervals.sort { $0.start < $1.start }

        var gaps: [(start: Double, end: Double)] = []
        var cursor: Double = 0.0
        let minGapThreshold: Double = 0.005

        for iv in intervals {
            if iv.start - cursor > minGapThreshold {
                gaps.append((cursor, iv.start))
            }
            if iv.end > cursor {
                cursor = iv.end
            }
        }
        return gaps
    }

    // MARK: - Rhythmic Cages & Beat Grid (Montaggio a Gabbie)
    public var rhythmicCages: [RhythmicCage] = []
    public var detectedBPM: Double? = nil
    public var beatIntervalMode: BeatIntervalMode = .dynamicTransients
    public var peakSensitivity: Double = 0.45
    public var isRhythmicGridVisible: Bool = true
    public var isAlbumMode: Bool = false
    public var smartFilter = SelectionSmartFilter()

    public struct AlbumFrameBlock: Equatable {
        public let id: String
        public let clip: TimelineClip
        public let trackIndex: Int
        public let markerSourceSeconds: Double
        public let index: Int

        public init(id: String, clip: TimelineClip, trackIndex: Int, markerSourceSeconds: Double, index: Int) {
            self.id = id
            self.clip = clip
            self.trackIndex = trackIndex
            self.markerSourceSeconds = markerSourceSeconds
            self.index = index
        }
    }

    /// Blocchi ordinati per la Modalità Album: 1 blocco per ogni marcatore manuale (M) su clip video visibili.
    public func albumFrameBlocks() -> [AlbumFrameBlock] {
        var orderedClips: [(trackIndex: Int, clip: TimelineClip, sortTime: Double)] = []
        for track in videoTracks {
            for (clip, dStart) in displayedClips(isVideo: true, trackIndex: track.id) {
                let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
                let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
                let validMarkers = clip.markers.filter { $0 >= sIn - 0.005 && $0 <= sOut + 0.005 }
                guard !validMarkers.isEmpty else { continue }
                orderedClips.append((track.id, clip, CMTimeGetSeconds(dStart)))
            }
        }
        orderedClips.sort {
            if abs($0.sortTime - $1.sortTime) > 0.001 {
                return $0.sortTime < $1.sortTime
            }
            if $0.trackIndex != $1.trackIndex {
                return $0.trackIndex < $1.trackIndex
            }
            return $0.clip.id.uuidString < $1.clip.id.uuidString
        }
        var blocks: [AlbumFrameBlock] = []
        for entry in orderedClips {
            let clip = entry.clip
            let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let sOut = max(sIn, CMTimeGetSeconds(clip.sourceOut))
            let sortedMarkers = clip.markers
                .filter { $0 >= sIn - 0.005 && $0 <= sOut + 0.005 }
                .sorted()
            for mSec in sortedMarkers {
                let msKey = Int((mSec * 1000.0).rounded())
                let blockId = "\(clip.id.uuidString)@\(msKey)"
                blocks.append(AlbumFrameBlock(
                    id: blockId,
                    clip: clip,
                    trackIndex: entry.trackIndex,
                    markerSourceSeconds: mSec,
                    index: blocks.count
                ))
            }
        }
        return blocks
    }
    public var isSmartFilterActive: Bool { isSelection && smartFilter.isActive }
    public var videoTrackHeights: [Int: Double] = [:]
    public var audioTrackHeights: [Int: Double] = [:]
    public var playheadSeconds: Double = 0.0

    public var onModelChanged: (() -> Void)?

    public let maxTracks: Int = 8
    public var maxVideoTracks: Int { isSelection ? 1 : maxTracks }
    public var maxAudioTracks: Int { isSelection ? 1 : maxTracks }

    public init(name: String = "Timeline 1", isSelection: Bool = false) {
        self.name = name
        self.isSelection = isSelection
        self.videoTracks = [
            TimelineTrack(id: 0, name: "V1", mediaType: .video)
        ]
        self.audioTracks = [
            TimelineTrack(id: 0, name: "A1", mediaType: .audio)
        ]
    }

    public var totalDuration: CMTime {
        var maxTime: CMTime = .zero
        for track in videoTracks {
            for clip in track.clips {
                if CMTimeCompare(clip.timelineEnd, maxTime) > 0 {
                    maxTime = clip.timelineEnd
                }
            }
        }
        for track in audioTracks {
            for clip in track.clips {
                if CMTimeCompare(clip.timelineEnd, maxTime) > 0 {
                    maxTime = clip.timelineEnd
                }
            }
        }
        return maxTime
    }

    public func ensureVideoTrack(id: Int) {
        guard id < maxVideoTracks else { return }
        while videoTracks.count <= id && videoTracks.count < maxVideoTracks {
            let nextIndex = videoTracks.count
            videoTracks.append(TimelineTrack(id: nextIndex, name: "V\(nextIndex + 1)", mediaType: .video))
        }
    }

    public func ensureAudioTrack(id: Int) {
        guard id < maxAudioTracks else { return }
        while audioTracks.count <= id && audioTracks.count < maxAudioTracks {
            let nextIndex = audioTracks.count
            audioTracks.append(TimelineTrack(id: nextIndex, name: "A\(nextIndex + 1)", mediaType: .audio))
        }
    }

    // MARK: - Selection Conversion (Max 1 Video + 1 Audio)
    public var canConvertToSelection: (allowed: Bool, reason: String?) {
        if isSelection {
            return (false, "È già una Selezione.")
        }
        let nonEmptyVideoTracks = videoTracks.filter { !$0.clips.isEmpty }
        let nonEmptyAudioTracks = audioTracks.filter { !$0.clips.isEmpty }
        let hasExtraVideo = nonEmptyVideoTracks.count > 1 || (nonEmptyVideoTracks.first?.id ?? 0) > 0
        let hasExtraAudio = nonEmptyAudioTracks.count > 1 || (nonEmptyAudioTracks.first?.id ?? 0) > 0
        if hasExtraVideo || hasExtraAudio || videoTracks.count > 1 || audioTracks.count > 1 {
            // Consentito se le tracce oltre V1/A1 sono vuote (verranno pulite automaticamente)
            if hasExtraVideo || hasExtraAudio {
                return (false, "Una Selezione può avere al massimo una traccia Video (V1) e una traccia Audio (A1).")
            }
        }
        return (true, nil)
    }

    @discardableResult
    public func convertToSelection() -> Bool {
        let check = canConvertToSelection
        guard check.allowed else { return false }
        videoTracks = Array(videoTracks.prefix(1))
        audioTracks = Array(audioTracks.prefix(1))
        if videoTracks.isEmpty {
            videoTracks = [TimelineTrack(id: 0, name: "V1", mediaType: .video)]
        }
        if audioTracks.isEmpty {
            audioTracks = [TimelineTrack(id: 0, name: "A1", mediaType: .audio)]
        }
        isSelection = true
        if isSelection {
            repackSelectionContiguously()
        }
        onModelChanged?()
        return true
    }

    public func convertToTimeline() {
        guard isSelection else { return }
        isSelection = false
        smartFilter = SelectionSmartFilter()
        onModelChanged?()
    }

    // MARK: - Smart Filter (Selezione Compatta V1+A1)
    private struct FilteredSelectionEntry {
        let videoClip: TimelineClip?
        let audioClip: TimelineClip?
        let realStart: CMTime
        let realDuration: CMTime
        let displayStart: CMTime

        var displayEnd: CMTime { CMTimeAdd(displayStart, realDuration) }
        var realEnd: CMTime { CMTimeAdd(realStart, realDuration) }
    }

    private func filteredSelectionEntries() -> [FilteredSelectionEntry] {
        guard isSmartFilterActive else { return [] }
        let vClips = (videoTracks.first?.clips ?? []).sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        let aClips = (audioTracks.first?.clips ?? []).sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        var usedAudioIds: Set<UUID> = []

        func findCompanionAudio(for vClip: TimelineClip) -> TimelineClip? {
            if let lId = vClip.linkGroupId,
               let match = aClips.first(where: { !usedAudioIds.contains($0.id) && $0.linkGroupId == lId }) {
                return match
            }
            let vStart = CMTimeGetSeconds(vClip.timelineStart)
            let vEnd = CMTimeGetSeconds(vClip.timelineEnd)
            return aClips.first { aClip in
                !usedAudioIds.contains(aClip.id)
                    && aClip.mediaItem.url == vClip.mediaItem.url
                    && abs(CMTimeGetSeconds(aClip.timelineStart) - vStart) < 0.025
                    && abs(CMTimeGetSeconds(aClip.timelineEnd) - vEnd) < 0.025
            }
        }

        var rawPairs: [(video: TimelineClip?, audio: TimelineClip?, realStart: CMTime, dur: CMTime)] = []
        for v in vClips {
            let a = findCompanionAudio(for: v)
            if let a = a { usedAudioIds.insert(a.id) }
            let matches = smartFilter.matches(v) || (a.map { smartFilter.matches($0) } ?? false)
            if matches {
                let dur = max(v.duration, a?.duration ?? .zero)
                rawPairs.append((v, a, v.timelineStart, dur))
            }
        }
        for a in aClips where !usedAudioIds.contains(a.id) {
            if smartFilter.matches(a) {
                rawPairs.append((nil, a, a.timelineStart, a.duration))
            }
        }

        rawPairs.sort { CMTimeCompare($0.realStart, $1.realStart) < 0 }

        var cursor: CMTime = .zero
        var result: [FilteredSelectionEntry] = []
        result.reserveCapacity(rawPairs.count)
        for pair in rawPairs {
            result.append(FilteredSelectionEntry(
                videoClip: pair.video,
                audioClip: pair.audio,
                realStart: pair.realStart,
                realDuration: pair.dur,
                displayStart: cursor
            ))
            cursor = CMTimeAdd(cursor, pair.dur)
        }
        return result
    }

    public var displayedTotalDuration: CMTime {
        guard isSmartFilterActive else { return totalDuration }
        return filteredSelectionEntries().last?.displayEnd ?? .zero
    }

    public func displayedClips(isVideo: Bool, trackIndex: Int) -> [(clip: TimelineClip, displayStart: CMTime)] {
        if !isSmartFilterActive {
            let tracks = isVideo ? videoTracks : audioTracks
            guard trackIndex >= 0 && trackIndex < tracks.count else { return [] }
            return tracks[trackIndex].clips.map { ($0, $0.timelineStart) }
        }
        guard trackIndex == 0 else { return [] }
        return filteredSelectionEntries().compactMap { entry in
            if isVideo, let v = entry.videoClip {
                return (v, entry.displayStart)
            } else if !isVideo, let a = entry.audioClip {
                return (a, entry.displayStart)
            }
            return nil
        }
    }

    public func displayedStartTime(for clip: TimelineClip, isVideo: Bool) -> CMTime {
        guard isSmartFilterActive else { return clip.timelineStart }
        for entry in filteredSelectionEntries() {
            if isVideo, entry.videoClip?.id == clip.id { return entry.displayStart }
            if !isVideo, entry.audioClip?.id == clip.id { return entry.displayStart }
        }
        return clip.timelineStart
    }

    public func realTimelineTime(forDisplayedTime displayTime: CMTime) -> CMTime {
        guard isSmartFilterActive else { return displayTime }
        let entries = filteredSelectionEntries()
        guard !entries.isEmpty else { return .zero }
        let sec = CMTimeGetSeconds(displayTime)
        if sec <= 0 { return entries[0].realStart }
        for entry in entries {
            let ds = CMTimeGetSeconds(entry.displayStart)
            let de = CMTimeGetSeconds(entry.displayEnd)
            if sec >= ds && sec < de {
                let offset = CMTimeSubtract(displayTime, entry.displayStart)
                return CMTimeAdd(entry.realStart, offset)
            }
        }
        return entries.last?.realEnd ?? totalDuration
    }

    public func displayedTime(forRealTime realTime: CMTime) -> CMTime {
        guard isSmartFilterActive else { return realTime }
        let entries = filteredSelectionEntries()
        guard !entries.isEmpty else { return .zero }
        let sec = CMTimeGetSeconds(realTime)
        for entry in entries {
            let rs = CMTimeGetSeconds(entry.realStart)
            let re = CMTimeGetSeconds(entry.realEnd)
            if sec >= rs && sec < re {
                let offset = CMTimeSubtract(realTime, entry.realStart)
                return CMTimeAdd(entry.displayStart, offset)
            }
            if sec < rs {
                return entry.displayStart
            }
        }
        return displayedTotalDuration
    }

    public func compactedFilteredModel() -> TimelineModel {
        let copy = TimelineModel(name: name, isSelection: true)
        copy.format = format
        copy.isHybridMode = isHybridMode
        copy.secondaryFormat = secondaryFormat
        copy.secondaryDefaultScaling = secondaryDefaultScaling
        copy.hybridViewerMode = hybridViewerMode
        copy.activeEditingSlot = activeEditingSlot
        copy.isLinkActive = isLinkActive
        let entries = filteredSelectionEntries()
        for entry in entries {
            if var v = entry.videoClip {
                v.timelineStart = entry.displayStart
                copy.videoTracks[0].clips.append(v)
            }
            if var a = entry.audioClip {
                a.timelineStart = entry.displayStart
                copy.audioTracks[0].clips.append(a)
            }
        }
        return copy
    }

    // MARK: - Track Mute & Lock (Lucchetto)
    public func toggleTrackLock(id: Int, isVideo: Bool) {
        guard !isSelection else { return }
        if isVideo {
            guard id < videoTracks.count else { return }
            videoTracks[id].isLocked.toggle()
            DebugLogger.shared.log("Traccia V\(id + 1) \(videoTracks[id].isLocked ? "BLOCCATA 🔒" : "SBLOCCATA 🔓")", level: .info)
        } else {
            guard id < audioTracks.count else { return }
            audioTracks[id].isLocked.toggle()
            DebugLogger.shared.log("Traccia A\(id + 1) \(audioTracks[id].isLocked ? "BLOCCATA 🔒" : "SBLOCCATA 🔓")", level: .info)
        }
        onModelChanged?()
    }

    public func toggleTrackEnabled(id: Int, isVideo: Bool) {
        if isVideo {
            guard id < videoTracks.count else { return }
            videoTracks[id].isEnabled.toggle()
            DebugLogger.shared.log("Traccia V\(id + 1) \(videoTracks[id].isEnabled ? "ATTIVATA 👁️" : "DISATTIVATA 🚫")", level: .info)
        } else {
            guard id < audioTracks.count else { return }
            audioTracks[id].isEnabled.toggle()
            DebugLogger.shared.log("Traccia A\(id + 1) \(audioTracks[id].isEnabled ? "ATTIVATA 🔊" : "DISATTIVATA 🔇")", level: .info)
        }
        onModelChanged?()
    }

    // MARK: - Audio Track Settings, Track-Level Voice Isolation & Auto-Ducker

    public func effectiveVoiceIsolation(for clip: TimelineClip, on track: TimelineTrack) -> ClipVoiceIsolation {
        if clip.voiceIsolation.isActive {
            return clip.voiceIsolation
        }
        if track.voiceIsolation.isActive {
            return track.voiceIsolation
        }
        return ClipVoiceIsolation()
    }

    public func effectiveVoiceIsolation(for clip: TimelineClip) -> ClipVoiceIsolation {
        if clip.voiceIsolation.isActive {
            return clip.voiceIsolation
        }
        if clip.trackIndex >= 0 && clip.trackIndex < audioTracks.count,
           audioTracks[clip.trackIndex].clips.contains(where: { $0.id == clip.id }) {
            return effectiveVoiceIsolation(for: clip, on: audioTracks[clip.trackIndex])
        }
        for track in audioTracks {
            if track.clips.contains(where: { $0.id == clip.id }) {
                return effectiveVoiceIsolation(for: clip, on: track)
            }
        }
        return ClipVoiceIsolation()
    }

    @discardableResult
    public func setAudioTrackChannelFormat(trackId: Int, format: AudioTrackChannelFormat) -> Bool {
        guard let idx = audioTracks.firstIndex(where: { $0.id == trackId }) else { return false }
        guard audioTracks[idx].channelFormat != format else { return false }
        audioTracks[idx].channelFormat = format
        onModelChanged?()
        return true
    }

    @discardableResult
    public func setAudioTrackVolumeDb(trackId: Int, volumeDb: Double) -> Bool {
        guard let idx = audioTracks.firstIndex(where: { $0.id == trackId }) else { return false }
        let clamped = max(-60.0, min(12.0, volumeDb))
        guard abs(audioTracks[idx].volumeDb - clamped) > 0.01 else { return false }
        audioTracks[idx].volumeDb = clamped
        onModelChanged?()
        return true
    }

    @discardableResult
    public func setAudioTrackVoiceIsolation(
        trackId: Int,
        isEnabled: Bool? = nil,
        engine: VoiceIsolationEngineMode? = nil,
        intensity: Double? = nil
    ) -> Bool {
        guard let idx = audioTracks.firstIndex(where: { $0.id == trackId }) else { return false }
        var vi = audioTracks[idx].voiceIsolation
        if let e = isEnabled { vi.isEnabled = e }
        if let eng = engine { vi.engine = eng }
        if let intVal = intensity { vi.intensity = max(0.0, min(1.0, intVal)) }
        guard vi != audioTracks[idx].voiceIsolation else { return false }
        audioTracks[idx].voiceIsolation = vi
        onModelChanged?()
        return true
    }

    public func duckingRule(forTargetTrackId trackId: Int) -> AudioDuckingRule? {
        audioDuckingRules.first { $0.targetTrackIds.contains(trackId) }
    }

    public func activeDuckingRule(forTargetTrackId trackId: Int) -> AudioDuckingRule? {
        audioDuckingRules.first { $0.isEnabled && $0.targetTrackIds.contains(trackId) && !$0.sourceTrackIds.isEmpty }
    }

    public func isSourceTrackInAnyActiveDucker(trackId: Int) -> Bool {
        audioDuckingRules.contains { $0.isEnabled && $0.sourceTrackIds.contains(trackId) }
    }

    public func duckingRulesUsingSourceTrack(_ trackId: Int) -> [AudioDuckingRule] {
        audioDuckingRules.filter { $0.isEnabled && $0.sourceTrackIds.contains(trackId) }
    }

    public func upsertDuckingRule(_ rawRule: AudioDuckingRule) {
        var normTargets = Array(Set(rawRule.targetTrackIds)).sorted()
        // Prevent an inactive/draft rule from stealing target tracks owned by an active rule.
        if !rawRule.isEnabled {
            let activeOtherTargets = Set(
                audioDuckingRules
                    .filter { $0.id != rawRule.id && $0.isEnabled }
                    .flatMap(\.targetTrackIds)
            )
            normTargets = normTargets.filter { !activeOtherTargets.contains($0) }
        }
        let normSources = Array(Set(rawRule.sourceTrackIds).subtracting(normTargets)).sorted()
        guard !normTargets.isEmpty else {
            audioDuckingRules.removeAll { $0.id == rawRule.id }
            onModelChanged?()
            return
        }
        var rule = rawRule
        rule.targetTrackIds = normTargets
        rule.sourceTrackIds = normSources
        rule.duckAmountDb = rawRule.clampedDuckAmountDb
        rule.sensitivityDb = rawRule.clampedSensitivityDb
        rule.shortPauseHoldSeconds = rawRule.clampedShortPauseHoldSeconds
        rule.longPauseFullLiftSeconds = rawRule.clampedLongPauseFullLiftSeconds
        rule.partialLiftPercent = rawRule.clampedPartialLiftPercent

        let targetSet = Set(normTargets)
        // Ensure a target track belongs to at most one ducking rule
        audioDuckingRules = audioDuckingRules.compactMap { existing in
            if existing.id == rule.id { return nil }
            let remainingTargets = existing.targetTrackIds.filter { !targetSet.contains($0) }
            if remainingTargets.isEmpty { return nil }
            var updated = existing
            updated.targetTrackIds = remainingTargets
            return updated
        }
        audioDuckingRules.append(rule)
        onModelChanged?()
    }

    public func removeDuckingRule(id: UUID) {
        let before = audioDuckingRules.count
        audioDuckingRules.removeAll { $0.id == id }
        if audioDuckingRules.count != before {
            onModelChanged?()
        }
    }

    // MARK: - Selection Follows Playhead (Resolve Style)
    public func updateSelectionAtPlayhead(time: CMTime) {
        guard isSelectionFollowsPlayhead else { return }
        let timeSec = CMTimeGetSeconds(time)

        if isSmartFilterActive {
            var foundClip: TimelineClip? = nil
            for (clip, dStart) in displayedClips(isVideo: true, trackIndex: 0) {
                let s = CMTimeGetSeconds(dStart)
                let e = s + CMTimeGetSeconds(clip.duration)
                if timeSec >= s && timeSec < e {
                    foundClip = clip
                    break
                }
            }
            if foundClip == nil {
                for (clip, dStart) in displayedClips(isVideo: false, trackIndex: 0) {
                    let s = CMTimeGetSeconds(dStart)
                    let e = s + CMTimeGetSeconds(clip.duration)
                    if timeSec >= s && timeSec < e {
                        foundClip = clip
                        break
                    }
                }
            }
            if let clip = foundClip {
                let newSelection = isLinkActive || isSelection ? resolveSelectionCompanionClipIds(for: [clip.id]) : [clip.id]
                if selectedClipIds != newSelection {
                    selectedClipIds = newSelection
                    onModelChanged?()
                }
            } else if !selectedClipIds.isEmpty {
                selectedClipIds.removeAll()
                onModelChanged?()
            }
            return
        }

        // Prioritize highest unmuted, unlocked video track
        var foundClip: TimelineClip? = nil
        for track in videoTracks.reversed() where !track.isLocked && track.isEnabled {
            if let clip = track.clips.first(where: {
                let s = CMTimeGetSeconds($0.timelineStart)
                let e = CMTimeGetSeconds($0.timelineEnd)
                return timeSec >= s && timeSec < e
            }) {
                foundClip = clip
                break
            }
        }

        // If no video clip, search audio tracks
        if foundClip == nil {
            for track in audioTracks where !track.isLocked && track.isEnabled {
                if let clip = track.clips.first(where: {
                    let s = CMTimeGetSeconds($0.timelineStart)
                    let e = CMTimeGetSeconds($0.timelineEnd)
                    return timeSec >= s && timeSec < e
                }) {
                    foundClip = clip
                    break
                }
            }
        }

        if let clip = foundClip {
            var newSelection: Set<UUID> = [clip.id]
            if isLinkActive, let linkId = clip.linkGroupId {
                for track in audioTracks where !track.isLocked {
                    for aClip in track.clips where aClip.linkGroupId == linkId {
                        newSelection.insert(aClip.id)
                    }
                }
                for track in videoTracks where !track.isLocked {
                    for vClip in track.clips where vClip.linkGroupId == linkId {
                        newSelection.insert(vClip.id)
                    }
                }
            }
            if selectedClipIds != newSelection {
                selectedClipIds = newSelection
                onModelChanged?()
            }
        } else if !selectedClipIds.isEmpty {
            selectedClipIds.removeAll()
            onModelChanged?()
        }
    }

    // MARK: - Storyboard Grid Reordering
    public func linkedSelectionIds(for initialIds: Set<UUID>) -> Set<UUID> {
        guard !initialIds.isEmpty else { return [] }
        if isSelection {
            return resolveSelectionCompanionClipIds(for: initialIds)
        }
        return expandLinkedClipIds(initialIds)
    }

    /// Selettore clip avanti (+1) o indietro (-1): seleziona la clip successiva o precedente (con audio linkato).
    @discardableResult
    public func selectAdjacentClip(direction: Int, fromPlayhead time: CMTime) -> (clip: TimelineClip, displayStart: CMTime)? {
        guard direction != 0 else { return nil }
        let orderedPairs: [(clip: TimelineClip, displayStart: CMTime)] = {
            if isSmartFilterActive {
                return displayedClips(isVideo: true, trackIndex: 0)
            }
            var allClips: [TimelineClip] = []
            for track in videoTracks where track.isEnabled {
                allClips.append(contentsOf: track.clips)
            }
            if allClips.isEmpty {
                for track in audioTracks where track.isEnabled {
                    allClips.append(contentsOf: track.clips)
                }
            }
            allClips.sort {
                let cmp = CMTimeCompare($0.timelineStart, $1.timelineStart)
                if cmp != 0 { return cmp < 0 }
                return $0.trackIndex < $1.trackIndex
            }
            return allClips.map { ($0, $0.timelineStart) }
        }()
        guard !orderedPairs.isEmpty else { return nil }

        let playheadSec = CMTimeGetSeconds(time)
        let currentRefId = resolvedVideoClipId() ?? selectedClipId

        let targetIdx: Int
        if let refId = currentRefId,
           let curIdx = orderedPairs.firstIndex(where: { $0.clip.id == refId }) {
            targetIdx = max(0, min(orderedPairs.count - 1, curIdx + (direction > 0 ? 1 : -1)))
        } else if direction > 0 {
            if let underIdx = orderedPairs.firstIndex(where: {
                let s = CMTimeGetSeconds($0.displayStart)
                let e = s + CMTimeGetSeconds($0.clip.duration)
                return playheadSec >= s - 0.005 && playheadSec < e - 0.005
            }) {
                targetIdx = min(orderedPairs.count - 1, underIdx + 1)
            } else {
                targetIdx = orderedPairs.firstIndex(where: { CMTimeGetSeconds($0.displayStart) > playheadSec + 0.005 }) ?? 0
            }
        } else {
            if let underIdx = orderedPairs.firstIndex(where: {
                let s = CMTimeGetSeconds($0.displayStart)
                let e = s + CMTimeGetSeconds($0.clip.duration)
                return playheadSec > s + 0.005 && playheadSec <= e + 0.005
            }) {
                targetIdx = max(0, underIdx)
            } else {
                targetIdx = orderedPairs.lastIndex(where: { CMTimeGetSeconds($0.displayStart) < playheadSec - 0.005 }) ?? (orderedPairs.count - 1)
            }
        }

        let target = orderedPairs[targetIdx]
        selectedClipIds = linkedSelectionIds(for: [target.clip.id])
        return target
    }

    /// Punti focali cronologici (secondi): 0, confini gabbie, intersezioni (inizio/fine clip video+audio), marcatori manuali e beat marker.
    public func timelineFocalPoints(excludingClipIds: Set<UUID> = []) -> [Double] {
        var pts: [Double] = [0.0]
        pts.append(contentsOf: activeCageBoundaries())
        for track in videoTracks where track.isEnabled {
            for (clip, dStart) in displayedClips(isVideo: true, trackIndex: track.id) {
                guard !excludingClipIds.contains(clip.id) else { continue }
                let s = max(0.0, CMTimeGetSeconds(dStart))
                let e = s + max(0.0, CMTimeGetSeconds(clip.duration))
                pts.append(s)
                pts.append(e)
                let spd = clip.speed > 0 ? clip.speed : 1.0
                let srcIn = CMTimeGetSeconds(clip.sourceIn)
                let srcOut = CMTimeGetSeconds(clip.sourceOut)
                for m in clip.markers where m >= srcIn - 0.005 && m <= srcOut + 0.005 {
                    pts.append(s + (m - srcIn) / spd)
                }
            }
        }
        for track in audioTracks where track.isEnabled {
            for (clip, dStart) in displayedClips(isVideo: false, trackIndex: track.id) {
                guard !excludingClipIds.contains(clip.id) else { continue }
                let s = max(0.0, CMTimeGetSeconds(dStart))
                let e = s + max(0.0, CMTimeGetSeconds(clip.duration))
                pts.append(s)
                pts.append(e)
                let spd = clip.speed > 0 ? clip.speed : 1.0
                let srcIn = CMTimeGetSeconds(clip.sourceIn)
                let srcOut = CMTimeGetSeconds(clip.sourceOut)
                for m in clip.markers + clip.beatMarkers where m >= srcIn - 0.005 && m <= srcOut + 0.005 {
                    pts.append(s + (m - srcIn) / spd)
                }
            }
        }
        pts.sort()
        var deduped: [Double] = []
        for p in pts where p >= 0.0 {
            if let last = deduped.last {
                if p - last > 0.003 { deduped.append(p) }
            } else {
                deduped.append(p)
            }
        }
        return deduped
    }

    public func adjacentFocalPoint(direction: Int, fromTime time: CMTime) -> CMTime? {
        let pts = timelineFocalPoints()
        guard !pts.isEmpty else { return nil }
        let cur = CMTimeGetSeconds(time)
        if direction < 0 {
            guard let prev = pts.last(where: { $0 < cur - 0.004 }) else { return nil }
            return CMTime(seconds: prev, preferredTimescale: 600)
        } else {
            guard let next = pts.first(where: { $0 > cur + 0.004 }) else { return nil }
            return CMTime(seconds: next, preferredTimescale: 600)
        }
    }

    public func canDropGridReorder(movingClipIds: Set<UUID>, toSlot slot: Int, trackIndex: Int) -> Bool {
        guard trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else { return false }
        let clips = videoTracks[trackIndex].clips
        guard !clips.isEmpty else { return false }

        let moving = clips.filter { movingClipIds.contains($0.id) }
        guard !moving.isEmpty else { return false }
        if moving.contains(where: { $0.isEffectivelyLocked }) {
            return false
        }

        let clampedSlot = max(0, min(clips.count, slot))
        // Non inserire direttamente dentro un blocco di clip bloccate/approvate
        if let firstUnlocked = clips.firstIndex(where: { !$0.isEffectivelyLocked }), clampedSlot < firstUnlocked {
            return false
        }

        let activeCages = activeCageIntervals()
        if isCageLockActive && !isSelection && !activeCages.isEmpty {
            return true
        }

        // In modalità libera, ogni fascia delimitata da clip bloccate/approvate mantiene le clip bloccate ferme nel tempo
        let lockedClips = clips.filter { $0.isEffectivelyLocked }
        if lockedClips.isEmpty { return true }

        // Simula l'inserimento nel array completo lasciando le clip bloccate al loro posto: controlla che le somme prima di ogni lock non sforino
        return simulateFreeGridReorder(movingClipIds: movingClipIds, toSlot: clampedSlot, clips: clips) != nil
    }

    private func simulateFreeGridReorder(movingClipIds: Set<UUID>, toSlot slot: Int, clips: [TimelineClip]) -> [TimelineClip]? {
        // Preserva sempre i vuoti esistenti (incluso un eventuale vuoto iniziale es. per titoli e gli spazi tra le clip).
        let sortedOriginals = clips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        let leadingGap: CMTime = sortedOriginals.first.map { max(.zero, $0.timelineStart) } ?? .zero
        var slotGaps: [CMTime] = []
        if sortedOriginals.count > 1 {
            slotGaps.reserveCapacity(sortedOriginals.count - 1)
            for i in 0..<(sortedOriginals.count - 1) {
                let g = CMTimeSubtract(sortedOriginals[i + 1].timelineStart, sortedOriginals[i].timelineEnd)
                slotGaps.append(CMTimeCompare(g, .zero) > 0 ? g : .zero)
            }
        }

        // Verifica per ogni gruppo di clip bloccate che le clip sbloccate spostate davanti a una clip bloccata ci stiano entro il suo timelineStart
        var movingClips: [TimelineClip] = []
        var baseClips: [TimelineClip] = []
        var removedBefore = 0
        for (idx, c) in clips.enumerated() {
            if movingClipIds.contains(c.id) {
                guard !c.isEffectivelyLocked else { return nil }
                movingClips.append(c)
                if idx < slot { removedBefore += 1 }
            } else {
                baseClips.append(c)
            }
        }
        guard !movingClips.isEmpty else { return nil }
        let insertAt = max(0, min(baseClips.count, slot - removedBefore))
        baseClips.insert(contentsOf: movingClips, at: insertAt)

        // Ricostruisci le posizioni temporali preservando i vuoti originali e lasciando fisse le clip bloccate/approvate.
        var result = baseClips
        let hasLocked = result.contains { $0.isEffectivelyLocked }
        if !hasLocked {
            var cursor = leadingGap
            for i in 0..<result.count {
                result[i].timelineStart = cursor
                cursor = CMTimeAdd(cursor, result[i].duration)
                if i < slotGaps.count {
                    cursor = CMTimeAdd(cursor, slotGaps[i])
                }
            }
            return result
        }

        var idx = 0
        while idx < result.count {
            if result[idx].isEffectivelyLocked {
                idx += 1
                continue
            }

            let spanStart = idx
            var spanEnd = idx
            while spanEnd < result.count && !result[spanEnd].isEffectivelyLocked {
                spanEnd += 1
            }

            let baseCursor: CMTime = (spanStart == 0) ? leadingGap : result[spanStart - 1].timelineEnd
            let entryGap: CMTime = (spanStart > 0 && (spanStart - 1) < slotGaps.count) ? slotGaps[spanStart - 1] : .zero
            let startWithEntryGap = CMTimeAdd(baseCursor, entryGap)

            var sumDurs: CMTime = .zero
            var sumInternalGaps: CMTime = .zero
            for k in spanStart..<spanEnd {
                sumDurs = CMTimeAdd(sumDurs, result[k].duration)
                if k < spanEnd - 1 && k < slotGaps.count {
                    sumInternalGaps = CMTimeAdd(sumInternalGaps, slotGaps[k])
                }
            }

            if spanEnd < result.count {
                let lockedStart = result[spanEnd].timelineStart
                let slack = CMTimeGetSeconds(CMTimeSubtract(lockedStart, baseCursor)) - CMTimeGetSeconds(sumDurs)
                if slack < -0.01 {
                    return nil
                }

                // Scegli quanto dei vuoti originali entra prima della clip bloccata senza causare sovrapposizioni
                var cursor = startWithEntryGap
                let totalWithGaps = CMTimeGetSeconds(CMTimeAdd(CMTimeAdd(startWithEntryGap, sumDurs), sumInternalGaps))
                if totalWithGaps <= CMTimeGetSeconds(lockedStart) + 0.01 {
                    for k in spanStart..<spanEnd {
                        result[k].timelineStart = cursor
                        cursor = CMTimeAdd(cursor, result[k].duration)
                        if k < spanEnd - 1 && k < slotGaps.count {
                            cursor = CMTimeAdd(cursor, slotGaps[k])
                        }
                    }
                } else {
                    let tightWithEntry = CMTimeGetSeconds(CMTimeAdd(startWithEntryGap, sumDurs)) <= CMTimeGetSeconds(lockedStart) + 0.01
                    cursor = tightWithEntry ? startWithEntryGap : baseCursor
                    for k in spanStart..<spanEnd {
                        result[k].timelineStart = cursor
                        cursor = CMTimeAdd(cursor, result[k].duration)
                    }
                }
            } else {
                var cursor = startWithEntryGap
                for k in spanStart..<spanEnd {
                    result[k].timelineStart = cursor
                    cursor = CMTimeAdd(cursor, result[k].duration)
                    if k < slotGaps.count {
                        cursor = CMTimeAdd(cursor, slotGaps[k])
                    }
                }
            }

            idx = spanEnd
        }
        return result
    }

    private func syncCompanionAudioAfterGridReorder(oldClipsById: [UUID: TimelineClip], newClips: [TimelineClip]) {
        for newClip in newClips {
            guard let oldClip = oldClipsById[newClip.id] else { continue }
            let deltaSec = CMTimeGetSeconds(newClip.timelineStart) - CMTimeGetSeconds(oldClip.timelineStart)
            let durChanged = abs(CMTimeGetSeconds(newClip.duration) - CMTimeGetSeconds(oldClip.duration)) > 0.002
            guard abs(deltaSec) > 0.0005 || durChanged || newClip.cageIndex != oldClip.cageIndex || newClip.span != oldClip.span else { continue }

            if isSelection {
                let paired = resolveSelectionCompanionClipIds(for: [newClip.id])
                for aTrackIdx in 0..<audioTracks.count where !audioTracks[aTrackIdx].isLocked {
                    for aIdx in 0..<audioTracks[aTrackIdx].clips.count {
                        let ac = audioTracks[aTrackIdx].clips[aIdx]
                        if paired.contains(ac.id) && ac.id != newClip.id && !ac.isEffectivelyLocked {
                            audioTracks[aTrackIdx].clips[aIdx].timelineStart = newClip.timelineStart
                        }
                    }
                    audioTracks[aTrackIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                }
            } else if isLinkActive, let lId = newClip.linkGroupId {
                for aTrackIdx in 0..<audioTracks.count where !audioTracks[aTrackIdx].isLocked {
                    if let aIdx = audioTracks[aTrackIdx].clips.firstIndex(where: { $0.linkGroupId == lId && !$0.isEffectivelyLocked }) {
                        if durChanged {
                            let spd = audioTracks[aTrackIdx].clips[aIdx].speed > 0 ? audioTracks[aTrackIdx].clips[aIdx].speed : 1.0
                            audioTracks[aTrackIdx].clips[aIdx].timelineStart = newClip.timelineStart
                            audioTracks[aTrackIdx].clips[aIdx].sourceIn = newClip.sourceIn
                            audioTracks[aTrackIdx].clips[aIdx].sourceOut = CMTimeAdd(newClip.sourceIn, CMTime(seconds: CMTimeGetSeconds(newClip.duration) * spd, preferredTimescale: 600))
                            audioTracks[aTrackIdx].clips[aIdx].cageIndex = newClip.cageIndex
                            audioTracks[aTrackIdx].clips[aIdx].span = newClip.span
                        } else {
                            let aOldStart = audioTracks[aTrackIdx].clips[aIdx].timelineStart
                            audioTracks[aTrackIdx].clips[aIdx].timelineStart = max(.zero, CMTime(seconds: CMTimeGetSeconds(aOldStart) + deltaSec, preferredTimescale: 600))
                            audioTracks[aTrackIdx].clips[aIdx].cageIndex = newClip.cageIndex
                            audioTracks[aTrackIdx].clips[aIdx].span = newClip.span
                        }
                        audioTracks[aTrackIdx].clips.sort(by: { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 })
                    }
                }
            }
        }
    }

    private func updateTier4CageMetadata(_ clip: inout TimelineClip, atCageIndex startIdx: Int, in activeCages: [RhythmicCage]) {
        guard startIdx >= 0, startIdx < activeCages.count else { return }
        let startSec = activeCages[startIdx].startSeconds
        let endSec = startSec + max(0.02, CMTimeGetSeconds(clip.duration))
        let lastIdx = activeCages.lastIndex(where: { $0.index >= startIdx && $0.startSeconds < endSec - 0.02 }) ?? startIdx
        clip.cageIndex = startIdx
        clip.span = max(1, lastIdx - startIdx + 1)
        clip.timelineStart = activeCages[startIdx].startTime
    }

    private func applyCageOrderedSequence(unlockedClips: [TimelineClip], trackIndex: Int, activeCages: [RhythmicCage]) -> Bool {
        let lockedClips = videoTracks[trackIndex].clips.filter { $0.isEffectivelyLocked }
        let firstUnlockedCage = unlockedClips.compactMap { resolvedCageIndex(for: $0, in: activeCages) }.min() ?? 0
        let freeCages = activeCages.filter { $0.index >= firstUnlockedCage && !isCageOccupied($0, by: lockedClips) }
        guard !freeCages.isEmpty else { return false }

        var resultUnlocked = unlockedClips
        var freeCursor = 0
        for i in 0..<resultUnlocked.count {
            var clip = resultUnlocked[i]
            let spanCount = max(1, clip.span)
            guard freeCursor < freeCages.count else { break }

            var startFreeIdx = freeCursor
            if spanCount > 1 {
                while startFreeIdx + spanCount <= freeCages.count {
                    let firstRealIdx = freeCages[startFreeIdx].index
                    let lastRealIdx = freeCages[startFreeIdx + spanCount - 1].index
                    if lastRealIdx - firstRealIdx == spanCount - 1 {
                        break
                    }
                    startFreeIdx += 1
                }
            }

            let startCage: RhythmicCage
            let actualSpan: Int
            let combinedDur: Double
            if startFreeIdx + spanCount <= freeCages.count && freeCages[startFreeIdx + spanCount - 1].index - freeCages[startFreeIdx].index == spanCount - 1 {
                startCage = freeCages[startFreeIdx]
                actualSpan = spanCount
                combinedDur = freeCages[startFreeIdx + spanCount - 1].endSeconds - startCage.startSeconds
            } else {
                startFreeIdx = freeCursor
                startCage = freeCages[startFreeIdx]
                actualSpan = 1
                combinedDur = startCage.durationSeconds
            }

            if clip.priority == 4 {
                updateTier4CageMetadata(&clip, atCageIndex: startCage.index, in: activeCages)
                resultUnlocked[i] = clip
                let cSpd = clip.speed > 0 ? clip.speed : 1.0
                syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: cSpd, cageIndex: clip.cageIndex, span: clip.span)
                freeCursor = startFreeIdx + max(1, clip.span)
                continue
            }

            let spd = clip.speed > 0 ? clip.speed : 1.0
            let neededSource = combinedDur * spd
            let bounds = sourceBounds(for: clip)
            var newSrcIn = max(bounds.minSec, min(CMTimeGetSeconds(clip.sourceIn), bounds.maxSec))
            var newSrcOut = newSrcIn + neededSource
            if newSrcOut > bounds.maxSec {
                newSrcOut = bounds.maxSec
                newSrcIn = max(bounds.minSec, newSrcOut - neededSource)
            }

            clip.cageIndex = startCage.index
            clip.span = actualSpan
            clip.timelineStart = startCage.startTime
            clip.sourceIn = CMTime(seconds: newSrcIn, preferredTimescale: 600)
            clip.sourceOut = CMTime(seconds: newSrcOut, preferredTimescale: 600)
            resultUnlocked[i] = clip
            syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: spd, cageIndex: clip.cageIndex, span: actualSpan)
            freeCursor = startFreeIdx + actualSpan
        }

        videoTracks[trackIndex].clips = (lockedClips + resultUnlocked).sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        audioTracks.indices.forEach { aIdx in
            audioTracks[aIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        }
        return true
    }

    public func reorderClips(trackIndex: Int, isVideo: Bool, fromIndex: Int, toIndex: Int) {
        guard trackIndex >= 0 else { return }
        if isVideo {
            guard trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else { return }
            let clips = videoTracks[trackIndex].clips
            guard fromIndex >= 0 && fromIndex < clips.count else { return }
            let clampedTo = max(0, min(clips.count - 1, toIndex))
            guard fromIndex != clampedTo else { return }

            let movingClip = clips[fromIndex]
            guard !movingClip.isEffectivelyLocked else {
                DebugLogger.shared.log("Clip bloccata o approvata 🔒: impossibile spostarla.", level: .warning)
                return
            }

            let targetSlot = clampedTo > fromIndex ? clampedTo + 1 : clampedTo
            let activeCages = activeCageIntervals()
            if isCageLockActive && !isSelection && !activeCages.isEmpty {
                if let targetCage = resolvedCageIndex(for: clips[clampedTo], in: activeCages),
                   reorderClipInCages(clipId: movingClip.id, toCageIndex: targetCage) {
                    return
                }
                // Fallback su sequenza gabbie libere
                var unlocked = clips.filter { !$0.isEffectivelyLocked }
                if let uFrom = unlocked.firstIndex(where: { $0.id == movingClip.id }) {
                    let targetClip = clips[clampedTo]
                    let uTo = unlocked.firstIndex(where: { $0.id == targetClip.id }) ?? (clampedTo > fromIndex ? unlocked.count - 1 : 0)
                    let item = unlocked.remove(at: uFrom)
                    unlocked.insert(item, at: max(0, min(unlocked.count, uTo)))
                    if applyCageOrderedSequence(unlockedClips: unlocked, trackIndex: trackIndex, activeCages: activeCages) {
                        commitTimelineChange()
                        return
                    }
                }
                return
            }

            guard let reordered = simulateFreeGridReorder(movingClipIds: [movingClip.id], toSlot: targetSlot, clips: clips) else {
                DebugLogger.shared.log("Spostamento bloccato: presente una clip bloccata o approvata 🔒 che impedisce il riordino.", level: .warning)
                return
            }
            let oldById = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
            videoTracks[trackIndex].clips = reordered
            syncCompanionAudioAfterGridReorder(oldClipsById: oldById, newClips: reordered)
            if isSelection {
                repackSelectionContiguously()
            }
        } else {
            guard trackIndex < audioTracks.count, !audioTracks[trackIndex].isLocked else { return }
            var clips = audioTracks[trackIndex].clips
            guard fromIndex >= 0 && fromIndex < clips.count else { return }
            let clampedTo = max(0, min(clips.count - 1, toIndex))
            guard fromIndex != clampedTo, !clips[fromIndex].isEffectivelyLocked else { return }

            let leadingGap: CMTime = clips.first.map { max(.zero, $0.timelineStart) } ?? .zero
            var slotGaps: [CMTime] = []
            if clips.count > 1 {
                for i in 0..<(clips.count - 1) {
                    let g = CMTimeSubtract(clips[i + 1].timelineStart, clips[i].timelineEnd)
                    slotGaps.append(CMTimeCompare(g, .zero) > 0 ? g : .zero)
                }
            }

            let moved = clips.remove(at: fromIndex)
            clips.insert(moved, at: clampedTo)

            var currentT: CMTime = isSelection ? .zero : leadingGap
            for i in 0..<clips.count {
                let oldStart = clips[i].timelineStart
                let newStart = currentT
                let deltaSec = CMTimeGetSeconds(newStart) - CMTimeGetSeconds(oldStart)
                clips[i].timelineStart = newStart
                currentT = CMTimeAdd(currentT, clips[i].duration)
                if !isSelection && i < slotGaps.count {
                    currentT = CMTimeAdd(currentT, slotGaps[i])
                }

                if isLinkActive, let lId = clips[i].linkGroupId {
                    for vTrackIdx in 0..<videoTracks.count where !videoTracks[vTrackIdx].isLocked {
                        if let vIdx = videoTracks[vTrackIdx].clips.firstIndex(where: { $0.linkGroupId == lId && !$0.isEffectivelyLocked }) {
                            let vOldStart = videoTracks[vTrackIdx].clips[vIdx].timelineStart
                            let vNewStart = max(.zero, CMTime(seconds: CMTimeGetSeconds(vOldStart) + deltaSec, preferredTimescale: 600))
                            videoTracks[vTrackIdx].clips[vIdx].timelineStart = vNewStart
                            videoTracks[vTrackIdx].clips.sort(by: { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 })
                        }
                    }
                }
            }
            audioTracks[trackIndex].clips = clips
        }

        commitTimelineChange()
        DebugLogger.shared.log("Clip riordinate sulla traccia \(isVideo ? "V\(trackIndex + 1)" : "A\(trackIndex + 1)"): spostata da #\(fromIndex + 1) a #\(toIndex + 1)", level: .info)
    }

    /// Reorders a group of selected clips sequentially on `trackIndex` to insertion `slot` (`0...clips.count`).
    @discardableResult
    public func reorderClipGroup(clipIds: Set<UUID>, trackIndex: Int, isVideo: Bool, toSlot slot: Int) -> Bool {
        guard trackIndex >= 0, !clipIds.isEmpty else { return false }
        if isVideo {
            guard trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else { return false }
            let clips = videoTracks[trackIndex].clips
            guard !clips.isEmpty else { return false }

            let clampedSlot = max(0, min(clips.count, slot))
            let activeCages = activeCageIntervals()
            if isCageLockActive && !isSelection && !activeCages.isEmpty {
                let moving = clips.filter { clipIds.contains($0.id) }
                guard !moving.isEmpty, !moving.contains(where: { $0.isEffectivelyLocked }) else {
                    DebugLogger.shared.log("Gruppo bloccato 🔒: deseleziona le clip bloccate o approvate prima di riordinare.", level: .warning)
                    return false
                }
                if let firstUnlocked = clips.firstIndex(where: { !$0.isEffectivelyLocked }), clampedSlot < firstUnlocked {
                    return false
                }
                var movingUnlocked: [TimelineClip] = []
                var remainingUnlocked: [TimelineClip] = []
                var unlockedBeforeSlot = 0
                for (idx, c) in clips.enumerated() where !c.isEffectivelyLocked {
                    if clipIds.contains(c.id) {
                        movingUnlocked.append(c)
                    } else {
                        remainingUnlocked.append(c)
                        if idx < clampedSlot { unlockedBeforeSlot += 1 }
                    }
                }
                guard !movingUnlocked.isEmpty else { return false }
                let oldUnlockedOrder = clips.filter { !$0.isEffectivelyLocked }.map(\.id)
                let insertIdx = max(0, min(remainingUnlocked.count, unlockedBeforeSlot))
                remainingUnlocked.insert(contentsOf: movingUnlocked, at: insertIdx)
                guard remainingUnlocked.map(\.id) != oldUnlockedOrder else { return false }
                if applyCageOrderedSequence(unlockedClips: remainingUnlocked, trackIndex: trackIndex, activeCages: activeCages) {
                    commitTimelineChange()
                    return true
                }
                return false
            }

            guard let reordered = simulateFreeGridReorder(movingClipIds: clipIds, toSlot: clampedSlot, clips: clips) else {
                DebugLogger.shared.log("Spostamento bloccato: presente una clip bloccata o approvata 🔒.", level: .warning)
                return false
            }
            guard reordered.map(\.id) != clips.map(\.id) else { return false }
            let oldById = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
            videoTracks[trackIndex].clips = reordered
            syncCompanionAudioAfterGridReorder(oldClipsById: oldById, newClips: reordered)
            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            return true
        }
        return false
    }

    /// Inserts media items sequentially at storyboard slot `slot` on `trackIndex`, shifting subsequent clips forward cleanly.
    @discardableResult
    public func insertMediaItemsSequentially(_ items: [MediaItem], atSlot slot: Int, trackIndex: Int = 0) -> Bool {
        guard !items.isEmpty, trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else {
            return false
        }
        var clips = videoTracks[trackIndex].clips
        let clampedSlot = max(0, min(clips.count, slot))
        var insertStart: CMTime = clampedSlot == 0
            ? (clips.isEmpty || isSelection ? .zero : max(.zero, clips[0].timelineStart))
            : CMTimeAdd(clips[clampedSlot - 1].timelineStart, clips[clampedSlot - 1].duration)
        if clampedSlot == clips.count, !isSelection, let lastCageEnd = activeCageIntervals().last?.endSeconds {
            let minTail = CMTime(seconds: lastCageEnd, preferredTimescale: 600)
            if CMTimeCompare(insertStart, minTail) < 0 {
                insertStart = minTail
            }
        }

        var newVideoClips: [TimelineClip] = []
        var newAudioClips: [TimelineClip] = []
        var cursor = insertStart
        var totalAddedDur: CMTime = .zero

        for item in items {
            let linkId = (item.hasVideo && item.hasAudio && isLinkActive) ? UUID() : nil
            if item.hasVideo {
                let vClip = TimelineClip(
                    mediaItem: item,
                    sourceIn: .zero,
                    sourceOut: item.duration,
                    timelineStart: cursor,
                    trackIndex: trackIndex,
                    mediaType: .video,
                    orientation: item.orientation,
                    linkGroupId: linkId
                )
                newVideoClips.append(vClip)
            }
            if item.hasAudio && (isLinkActive || !item.hasVideo) {
                let aTrack = min(trackIndex, max(0, audioTracks.count - 1))
                if aTrack < audioTracks.count && !audioTracks[aTrack].isLocked {
                    let aClip = TimelineClip(
                        mediaItem: item,
                        sourceIn: .zero,
                        sourceOut: item.duration,
                        timelineStart: cursor,
                        trackIndex: aTrack,
                        mediaType: .audio,
                        orientation: .normal,
                        linkGroupId: linkId
                    )
                    newAudioClips.append(aClip)
                }
            }
            cursor = CMTimeAdd(cursor, item.duration)
            totalAddedDur = CMTimeAdd(totalAddedDur, item.duration)
        }

        guard !newVideoClips.isEmpty || !newAudioClips.isEmpty else { return false }

        // Shift subsequent clips forward by totalAddedDur
        if clampedSlot < clips.count && !newVideoClips.isEmpty {
            let shiftDelta = CMTimeGetSeconds(totalAddedDur)
            for i in clampedSlot..<clips.count {
                let oldStart = clips[i].timelineStart
                clips[i].timelineStart = CMTimeAdd(oldStart, totalAddedDur)
                if isLinkActive, let lId = clips[i].linkGroupId {
                    for aTrackIdx in 0..<audioTracks.count where !audioTracks[aTrackIdx].isLocked {
                        if let aIdx = audioTracks[aTrackIdx].clips.firstIndex(where: { $0.linkGroupId == lId }) {
                            audioTracks[aTrackIdx].clips[aIdx].timelineStart = CMTimeAdd(
                                audioTracks[aTrackIdx].clips[aIdx].timelineStart,
                                CMTime(seconds: shiftDelta, preferredTimescale: 600)
                            )
                        }
                    }
                }
            }
        }

        if !newVideoClips.isEmpty {
            clips.insert(contentsOf: newVideoClips, at: clampedSlot)
            videoTracks[trackIndex].clips = clips
        }
        for aClip in newAudioClips {
            overwriteAndInsert(incoming: aClip, trackIndex: aClip.trackIndex, isVideo: false)
        }
        if !newAudioClips.isEmpty && newAudioClips[0].trackIndex < audioTracks.count {
            audioTracks[newAudioClips[0].trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        }
        selectedClipIds = Set(newVideoClips.map(\.id) + newAudioClips.map(\.id))
        commitTimelineChange()
        return true
    }

    // MARK: - Cross-Timeline Segment Transfer & Timeline Grid Cage ("Raccolta Punti")

    private func makeVideoSegmentPayload(for vClip: TimelineClip) -> DraggedTimelineSegmentPayload {
        var linkedAudio: TimelineClip? = nil
        if let lid = vClip.linkGroupId {
            for aTrack in audioTracks {
                if let ac = aTrack.clips.first(where: { $0.linkGroupId == lid }) {
                    linkedAudio = ac
                    break
                }
            }
        } else if isSelection {
            // In Selezione, audio può trovarsi sullo stesso mediaItem allo stesso timelineStart
            let vStart = CMTimeGetSeconds(vClip.timelineStart)
            for aTrack in audioTracks {
                if let ac = aTrack.clips.first(where: {
                    $0.mediaItem.id == vClip.mediaItem.id &&
                    abs(CMTimeGetSeconds($0.timelineStart) - vStart) < 0.05
                }) {
                    linkedAudio = ac
                    break
                }
            }
        }

        return DraggedTimelineSegmentPayload(
            sourceTimelineId: id,
            mediaItemId: vClip.mediaItem.id,
            mediaURLPath: vClip.mediaItem.url.path,
            sourceClipId: vClip.id,
            isVideo: true,
            sourceInSeconds: max(0.0, CMTimeGetSeconds(vClip.sourceIn)),
            sourceOutSeconds: max(0.0, CMTimeGetSeconds(vClip.sourceOut)),
            speed: vClip.speed,
            orientationRaw: vClip.orientation.rawValue,
            markers: vClip.markers,
            priority: vClip.priority,
            colorTagRaw: vClip.colorTag?.rawValue,
            volumeDb: vClip.volumeDb,
            fadeInSeconds: vClip.fadeInSeconds,
            fadeOutSeconds: vClip.fadeOutSeconds,
            voiceIsolation: vClip.voiceIsolation.isEnabled ? vClip.voiceIsolation : nil,
            exposureOffset: vClip.exposureOffset,
            shadows: vClip.shadows,
            highlights: vClip.highlights,
            wbTemp: vClip.wbTemp,
            wbTint: vClip.wbTint,
            contrastLum: vClip.contrastLum,
            contrastNorm: vClip.contrastNorm,
            hsvSaturation: vClip.hsvSaturation,
            linkedAudioSourceInSeconds: linkedAudio.map { max(0.0, CMTimeGetSeconds($0.sourceIn)) },
            linkedAudioSourceOutSeconds: linkedAudio.map { max(0.0, CMTimeGetSeconds($0.sourceOut)) },
            linkedAudioVolumeDb: linkedAudio?.volumeDb,
            linkedAudioFadeIn: linkedAudio?.fadeInSeconds,
            linkedAudioFadeOut: linkedAudio?.fadeOutSeconds,
            linkedAudioVoiceIsolation: linkedAudio.flatMap { $0.voiceIsolation.isEnabled ? $0.voiceIsolation : nil },
            transformPrimary: vClip.transformPrimary.isIdentity ? nil : vClip.transformPrimary,
            transformSecondary: vClip.transformSecondary,
            stabilization: vClip.stabilization.isEnabled ? vClip.stabilization : nil
        )
    }

    public func makeSegmentPayloads(for clipIds: [UUID]) -> [DraggedTimelineSegmentPayload] {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return [] }

        var payloads: [DraggedTimelineSegmentPayload] = []
        var coveredLinkGroups: Set<UUID> = []

        let allVideoOrdered = videoTracks
            .flatMap(\.clips)
            .filter { idSet.contains($0.id) }
            .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        for vClip in allVideoOrdered {
            if let lid = vClip.linkGroupId {
                coveredLinkGroups.insert(lid)
            }
            payloads.append(makeVideoSegmentPayload(for: vClip))
        }

        let remainingAudio = audioTracks
            .flatMap(\.clips)
            .filter { idSet.contains($0.id) && ($0.linkGroupId == nil || !coveredLinkGroups.contains($0.linkGroupId!)) }
            .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        for aClip in remainingAudio {
            payloads.append(DraggedTimelineSegmentPayload(
                sourceTimelineId: id,
                mediaItemId: aClip.mediaItem.id,
                mediaURLPath: aClip.mediaItem.url.path,
                sourceClipId: aClip.id,
                isVideo: false,
                sourceInSeconds: max(0.0, CMTimeGetSeconds(aClip.sourceIn)),
                sourceOutSeconds: max(0.0, CMTimeGetSeconds(aClip.sourceOut)),
                speed: aClip.speed,
                orientationRaw: aClip.orientation.rawValue,
                markers: aClip.markers,
                priority: aClip.priority,
                colorTagRaw: aClip.colorTag?.rawValue,
                volumeDb: aClip.volumeDb,
                fadeInSeconds: aClip.fadeInSeconds,
                fadeOutSeconds: aClip.fadeOutSeconds,
                voiceIsolation: aClip.voiceIsolation.isEnabled ? aClip.voiceIsolation : nil,
                exposureOffset: 0.0,
                shadows: 0.0,
                highlights: 0.0,
                wbTemp: 0.0,
                wbTint: 0.0,
                contrastLum: 1.0,
                contrastNorm: 1.0,
                hsvSaturation: 1.0,
                linkedAudioSourceInSeconds: nil,
                linkedAudioSourceOutSeconds: nil,
                linkedAudioVolumeDb: nil,
                linkedAudioFadeIn: nil,
                linkedAudioFadeOut: nil,
                linkedAudioVoiceIsolation: nil,
                transformPrimary: nil,
                transformSecondary: nil,
                stabilization: nil
            ))
        }

        return payloads
    }

    /// Risolve l'indice traccia audio sicuro per accompagnare una clip video su `videoTrackIdx`:
    /// preferisce `A[videoTrackIdx]` (es. V1 -> A1), ma se A1 è bloccata o occupata da musica/beat-marker non sovrascrivibili passa alla prima traccia libera sotto.
    public func preferredLinkedAudioTrackIndex(forVideoTrack videoTrackIdx: Int, start: CMTime, end: CMTime) -> Int? {
        let baseIdx = min(max(0, videoTrackIdx), maxAudioTracks - 1)
        ensureAudioTrack(id: baseIdx)

        func trackIsClear(_ idx: Int) -> Bool {
            guard idx >= 0 && idx < audioTracks.count, !audioTracks[idx].isLocked else { return false }
            let startSec = CMTimeGetSeconds(start)
            let endSec = CMTimeGetSeconds(end)
            return !audioTracks[idx].clips.contains { c in
                let cs = CMTimeGetSeconds(c.timelineStart)
                let ce = CMTimeGetSeconds(c.timelineEnd)
                return min(ce, endSec) - max(cs, startSec) > 0.02
            }
        }

        if trackIsClear(baseIdx) {
            return baseIdx
        }
        // Se baseIdx ha solo una clip sbloccata senza beatMarkers che può essere sovrascritta? Proteggiamo sempre la musica/clip esistenti su A1 cercando una traccia libera sotto se c'è conflitto con clip beat/bloccata, altrimenti usa la prima traccia libera.
        for candidate in (baseIdx + 1)..<maxAudioTracks {
            ensureAudioTrack(id: candidate)
            if trackIsClear(candidate) {
                return candidate
            }
        }
        if !audioTracks[baseIdx].isLocked && !hasLockedClipOverlap(start: start, end: end, trackIndex: baseIdx, isVideo: false) {
            return baseIdx
        }
        return nil
    }

    private func buildVideoAndLinkedAudioClips(
        payload: DraggedTimelineSegmentPayload,
        mediaItem: MediaItem,
        sourceIn: CMTime,
        sourceOut: CMTime,
        timelineStart: CMTime,
        videoTrackIndex: Int,
        cageIndex: Int? = nil,
        span: Int = 1,
        forceAttachAudio: Bool = false,
        preferA1Audio: Bool = false
    ) -> (video: TimelineClip, audio: TimelineClip?) {
        let spd = payload.speed > 0 ? payload.speed : 1.0
        let shouldAttachAudio = (forceAttachAudio || isLinkActive) && (payload.linkedAudioSourceInSeconds != nil || mediaItem.hasAudio)
        let linkId = shouldAttachAudio ? UUID() : nil
        let orient = ClipOrientation(rawValue: payload.orientationRaw) ?? mediaItem.orientation
        let effInSec = CMTimeGetSeconds(sourceIn)
        let effOutSec = CMTimeGetSeconds(sourceOut)
        let keptMarkers = payload.markers.filter { $0 >= effInSec - 0.01 && $0 <= effOutSec + 0.01 }

        let vClip = TimelineClip(
            mediaItem: mediaItem,
            sourceIn: sourceIn,
            sourceOut: sourceOut,
            timelineStart: timelineStart,
            trackIndex: videoTrackIndex,
            mediaType: .video,
            orientation: orient,
            linkGroupId: linkId,
            speed: spd,
            cageIndex: cageIndex,
            span: span,
            markers: keptMarkers,
            priority: payload.priority,
            colorTag: payload.colorTagRaw.flatMap { ClipColorTag(rawValue: $0) },
            volumeDb: payload.volumeDb,
            fadeInSeconds: payload.fadeInSeconds,
            fadeOutSeconds: payload.fadeOutSeconds,
            voiceIsolation: payload.voiceIsolation ?? .disabled,
            exposureOffset: payload.exposureOffset,
            shadows: payload.shadows,
            highlights: payload.highlights,
            wbTemp: payload.wbTemp,
            wbTint: payload.wbTint,
            contrastLum: payload.contrastLum,
            contrastNorm: payload.contrastNorm,
            hsvSaturation: payload.hsvSaturation,
            transformPrimary: payload.transformPrimary ?? .identity,
            transformSecondary: payload.transformSecondary,
            stabilization: payload.stabilization ?? .disabled
        )

        var aClip: TimelineClip? = nil
        let preferredAudioBase = preferA1Audio ? 0 : videoTrackIndex
        if let linkId = linkId,
           let targetA = preferredLinkedAudioTrackIndex(forVideoTrack: preferredAudioBase, start: timelineStart, end: vClip.timelineEnd) {
            let aIn = sourceIn
            let aOut = sourceOut
            aClip = TimelineClip(
                mediaItem: mediaItem,
                sourceIn: aIn,
                sourceOut: aOut,
                timelineStart: timelineStart,
                trackIndex: targetA,
                mediaType: .audio,
                orientation: .normal,
                linkGroupId: linkId,
                speed: spd,
                cageIndex: cageIndex,
                span: span,
                markers: keptMarkers,
                priority: payload.priority,
                colorTag: payload.colorTagRaw.flatMap { ClipColorTag(rawValue: $0) },
                volumeDb: payload.linkedAudioVolumeDb ?? payload.volumeDb,
                fadeInSeconds: payload.linkedAudioFadeIn ?? payload.fadeInSeconds,
                fadeOutSeconds: payload.linkedAudioFadeOut ?? payload.fadeOutSeconds,
                voiceIsolation: payload.linkedAudioVoiceIsolation ?? payload.voiceIsolation ?? .disabled
            )
        }
        return (vClip, aClip)
    }

    @discardableResult
    public func insertSegmentPayloads(
        _ resolvedPayloads: [(payload: DraggedTimelineSegmentPayload, mediaItem: MediaItem)],
        atTime time: CMTime,
        targetTrackIndex: Int,
        isTargetVideo: Bool
    ) -> Bool {
        guard !resolvedPayloads.isEmpty else { return false }
        var cursor = max(.zero, time)
        var addedIds: Set<UUID> = []

        for (payload, mediaItem) in resolvedPayloads {
            let spd = payload.speed > 0 ? payload.speed : 1.0
            let sIn = CMTime(seconds: max(0.0, payload.sourceInSeconds), preferredTimescale: 600)
            let sOut = CMTime(seconds: max(payload.sourceInSeconds + 0.05, payload.sourceOutSeconds), preferredTimescale: 600)
            let dur = CMTime(seconds: max(0.05, CMTimeGetSeconds(CMTimeSubtract(sOut, sIn)) / spd), preferredTimescale: 600)

            if payload.isVideo && (isTargetVideo || !mediaItem.hasAudio) {
                let safeV = min(max(0, targetTrackIndex), maxVideoTracks - 1)
                ensureVideoTrack(id: safeV)
                guard !videoTracks[safeV].isLocked else { continue }
                guard !hasLockedClipOverlap(start: cursor, end: CMTimeAdd(cursor, dur), trackIndex: safeV, isVideo: true) else { continue }

                let built = buildVideoAndLinkedAudioClips(
                    payload: payload,
                    mediaItem: mediaItem,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: cursor,
                    videoTrackIndex: safeV
                )
                overwriteAndInsert(incoming: built.video, trackIndex: safeV, isVideo: true)
                addedIds.insert(built.video.id)
                if let aClip = built.audio {
                    overwriteAndInsert(incoming: aClip, trackIndex: aClip.trackIndex, isVideo: false)
                    addedIds.insert(aClip.id)
                }
                cursor = CMTimeAdd(cursor, built.video.duration)
            } else if mediaItem.hasAudio {
                let safeA = min(max(0, targetTrackIndex), maxAudioTracks - 1)
                ensureAudioTrack(id: safeA)
                guard !audioTracks[safeA].isLocked else { continue }
                guard !hasLockedClipOverlap(start: cursor, end: CMTimeAdd(cursor, dur), trackIndex: safeA, isVideo: false) else { continue }

                let aClip = TimelineClip(
                    mediaItem: mediaItem,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: cursor,
                    trackIndex: safeA,
                    mediaType: .audio,
                    orientation: .normal,
                    speed: spd,
                    markers: payload.markers,
                    priority: payload.priority,
                    colorTag: payload.colorTagRaw.flatMap { ClipColorTag(rawValue: $0) },
                    volumeDb: payload.volumeDb,
                    fadeInSeconds: payload.fadeInSeconds,
                    fadeOutSeconds: payload.fadeOutSeconds,
                    voiceIsolation: payload.voiceIsolation ?? .disabled
                )
                overwriteAndInsert(incoming: aClip, trackIndex: safeA, isVideo: false)
                addedIds.insert(aClip.id)
                cursor = CMTimeAdd(cursor, aClip.duration)
            }
        }

        guard !addedIds.isEmpty else { return false }
        selectedClipIds = addedIds
        commitTimelineChange()
        return true
    }

    @discardableResult
    public func insertSegmentPayloadsSequentially(
        _ resolvedPayloads: [(payload: DraggedTimelineSegmentPayload, mediaItem: MediaItem)],
        atSlot slot: Int,
        trackIndex: Int = 0
    ) -> Bool {
        guard !resolvedPayloads.isEmpty, trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else {
            return false
        }
        var clips = videoTracks[trackIndex].clips
        let clampedSlot = max(0, min(clips.count, slot))
        var insertStart: CMTime = clampedSlot == 0
            ? (clips.isEmpty || isSelection ? .zero : max(.zero, clips[0].timelineStart))
            : CMTimeAdd(clips[clampedSlot - 1].timelineStart, clips[clampedSlot - 1].duration)
        if clampedSlot == clips.count, !isSelection, let lastCageEnd = activeCageIntervals().last?.endSeconds {
            let minTail = CMTime(seconds: lastCageEnd, preferredTimescale: 600)
            if CMTimeCompare(insertStart, minTail) < 0 {
                insertStart = minTail
            }
        }

        var newVideoClips: [TimelineClip] = []
        var newAudioClips: [TimelineClip] = []
        var cursor = insertStart
        var totalAddedDur: CMTime = .zero

        for (payload, mediaItem) in resolvedPayloads {
            let sIn = CMTime(seconds: max(0.0, payload.sourceInSeconds), preferredTimescale: 600)
            let sOut = CMTime(seconds: max(payload.sourceInSeconds + 0.05, payload.sourceOutSeconds), preferredTimescale: 600)
            let built = buildVideoAndLinkedAudioClips(
                payload: payload,
                mediaItem: mediaItem,
                sourceIn: sIn,
                sourceOut: sOut,
                timelineStart: cursor,
                videoTrackIndex: trackIndex
            )
            newVideoClips.append(built.video)
            if let aClip = built.audio {
                newAudioClips.append(aClip)
            }
            cursor = CMTimeAdd(cursor, built.video.duration)
            totalAddedDur = CMTimeAdd(totalAddedDur, built.video.duration)
        }

        guard !newVideoClips.isEmpty else { return false }
        if clampedSlot < clips.count {
            let shiftDelta = CMTimeGetSeconds(totalAddedDur)
            for i in clampedSlot..<clips.count {
                clips[i].timelineStart = CMTimeAdd(clips[i].timelineStart, totalAddedDur)
                if isLinkActive, let lId = clips[i].linkGroupId {
                    for aTrackIdx in 0..<audioTracks.count where !audioTracks[aTrackIdx].isLocked {
                        if let aIdx = audioTracks[aTrackIdx].clips.firstIndex(where: { $0.linkGroupId == lId }) {
                            audioTracks[aTrackIdx].clips[aIdx].timelineStart = CMTimeAdd(
                                audioTracks[aTrackIdx].clips[aIdx].timelineStart,
                                CMTime(seconds: shiftDelta, preferredTimescale: 600)
                            )
                        }
                    }
                }
            }
        }

        clips.insert(contentsOf: newVideoClips, at: clampedSlot)
        videoTracks[trackIndex].clips = clips
        for aClip in newAudioClips {
            overwriteAndInsert(incoming: aClip, trackIndex: aClip.trackIndex, isVideo: false)
        }
        selectedClipIds = Set(newVideoClips.map(\.id) + newAudioClips.map(\.id))
        commitTimelineChange()
        return true
    }

    public func gridCageSlots(forTrackIndex trackIndex: Int, overrideCages: [RhythmicCage]? = nil) -> [GridCageSlot] {
        let cages = overrideCages ?? activeCageIntervals()
        guard !cages.isEmpty, trackIndex >= 0, trackIndex < videoTracks.count else { return [] }
        let trackClips = videoTracks[trackIndex].clips
        var slots = cages.map { cage -> GridCageSlot in
            let match = trackClips.first { clip in
                let cs = CMTimeGetSeconds(clip.timelineStart)
                let ce = CMTimeGetSeconds(clip.timelineEnd)
                return min(ce, cage.endSeconds) - max(cs, cage.startSeconds) > 0.02
            }
            let isCont = match.map { CMTimeGetSeconds($0.timelineStart) < cage.startSeconds - 0.02 } ?? false
            return GridCageSlot(cage: cage, clip: match, isContinuation: isCont, isAppendedTail: false)
        }
        // Include any clips placed after the last rhythmic cage as extra appended grid cards.
        if let lastCageEnd = cages.last?.endSeconds {
            let tailClips = trackClips.filter { CMTimeGetSeconds($0.timelineStart) >= lastCageEnd - 0.02 }
                .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            for (offset, clip) in tailClips.enumerated() {
                let s = CMTimeGetSeconds(clip.timelineStart)
                let e = CMTimeGetSeconds(clip.timelineEnd)
                let tailCage = RhythmicCage(index: cages.count + offset, startSeconds: s, durationSeconds: max(0.05, e - s))
                slots.append(GridCageSlot(cage: tailCage, clip: clip, isContinuation: false, isAppendedTail: true))
            }
        }
        return slots
    }

    public func canDropIntoGridCages(
        count: Int,
        startingAtCageIndex startCageIdx: Int,
        trackIndex: Int,
        excludingClipIds: Set<UUID> = [],
        overrideCages: [RhythmicCage]? = nil
    ) -> Bool {
        let cages = overrideCages ?? activeCageIntervals()
        guard count > 0,
              trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked,
              startCageIdx >= 0, startCageIdx + count <= cages.count else {
            return false
        }
        let trackClips = videoTracks[trackIndex].clips.filter { !excludingClipIds.contains($0.id) }
        for offset in 0..<count {
            let cage = cages[startCageIdx + offset]
            let occupied = trackClips.contains { c in
                let cs = CMTimeGetSeconds(c.timelineStart)
                let ce = CMTimeGetSeconds(c.timelineEnd)
                return min(ce, cage.endSeconds) - max(cs, cage.startSeconds) > 0.02
            }
            if occupied {
                return false
            }
        }
        return true
    }

    private static func sliceSourceRangeAroundAnchor(
        origIn: Double,
        origOut: Double,
        anchor: Double,
        targetTimelineDuration: Double,
        speed: Double
    ) -> (inSec: Double, outSec: Double) {
        let spd = speed > 0 ? speed : 1.0
        let segSourceSpan = origOut - origIn
        let neededSourceSpan = max(0.05, targetTimelineDuration * spd)
        if segSourceSpan <= neededSourceSpan + 0.005 {
            return (origIn, origOut)
        }
        let desiredIn = anchor - neededSourceSpan * 0.5
        let effIn = min(origOut - neededSourceSpan, max(origIn, desiredIn))
        return (effIn, effIn + neededSourceSpan)
    }

    public func collectOrderedQuickFillMarkerSegments() -> [QuickFillMarkerSegment] {
        var result: [QuickFillMarkerSegment] = []
        let orderedClips = videoTracks
            .filter { !$0.isLocked }
            .flatMap(\.clips)
            .filter { !$0.isEffectivelyLocked }
            .sorted {
                let cmp = CMTimeCompare($0.timelineStart, $1.timelineStart)
                return cmp != 0 ? (cmp < 0) : ($0.trackIndex < $1.trackIndex)
            }

        for clip in orderedClips {
            let inSec = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let outSec = max(inSec + 0.05, CMTimeGetSeconds(clip.sourceOut))
            let sortedMarkers = clip.markers
                .filter { $0 >= inSec - 0.01 && $0 <= outSec + 0.01 }
                .sorted()
            var dedupedMarkers: [Double] = []
            for m in sortedMarkers {
                if let last = dedupedMarkers.last, abs(m - last) < 0.02 { continue }
                dedupedMarkers.append(m)
            }
            guard !dedupedMarkers.isEmpty else { continue }
            let basePayload = makeVideoSegmentPayload(for: clip)
            for m in dedupedMarkers {
                result.append(QuickFillMarkerSegment(
                    payload: basePayload,
                    mediaItem: clip.mediaItem,
                    anchorMarkerSeconds: m
                ))
            }
        }
        return result
    }

    public func quickFillMarkerCount() -> Int {
        collectOrderedQuickFillMarkerSegments().count
    }

    @discardableResult
    public func quickFillFromMarkerSegments(
        _ segments: [QuickFillMarkerSegment],
        trackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil
    ) -> QuickFillResult? {
        let cages = overrideCages ?? activeCageIntervals()
        guard !segments.isEmpty,
              !cages.isEmpty,
              trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked else {
            return nil
        }

        let slots = gridCageSlots(forTrackIndex: trackIndex, overrideCages: cages)
        let emptyCages = slots.filter { $0.clip == nil }.map(\.cage)

        var segIdx = 0
        var filledCount = 0
        var appendedCount = 0
        var addedIds: Set<UUID> = []

        func placeSegment(_ seg: QuickFillMarkerSegment, durationSec: Double, timelineStart: CMTime, cageIndex: Int?) -> CMTime {
            let origIn = max(0.0, seg.payload.sourceInSeconds)
            let origOut = max(origIn + 0.05, seg.payload.sourceOutSeconds)
            let sliced = Self.sliceSourceRangeAroundAnchor(
                origIn: origIn,
                origOut: origOut,
                anchor: seg.anchorMarkerSeconds,
                targetTimelineDuration: durationSec,
                speed: seg.payload.speed
            )
            let built = buildVideoAndLinkedAudioClips(
                payload: seg.payload,
                mediaItem: seg.mediaItem,
                sourceIn: CMTime(seconds: sliced.inSec, preferredTimescale: 600),
                sourceOut: CMTime(seconds: sliced.outSec, preferredTimescale: 600),
                timelineStart: timelineStart,
                videoTrackIndex: trackIndex,
                cageIndex: cageIndex,
                span: 1,
                forceAttachAudio: true,
                preferA1Audio: true
            )
            videoTracks[trackIndex].clips.append(built.video)
            addedIds.insert(built.video.id)
            if let aClip = built.audio {
                audioTracks[aClip.trackIndex].clips.append(aClip)
                audioTracks[aClip.trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                addedIds.insert(aClip.id)
            }
            return built.video.duration
        }

        for cage in emptyCages {
            guard segIdx < segments.count else { break }
            _ = placeSegment(
                segments[segIdx],
                durationSec: cage.durationSeconds,
                timelineStart: cage.startTime,
                cageIndex: cage.index
            )
            segIdx += 1
            filledCount += 1
        }

        if segIdx < segments.count {
            let avgCageDur = max(0.15, cages.map(\.durationSeconds).reduce(0.0, +) / Double(cages.count))
            let lastCageEnd = cages.last?.endSeconds ?? 0.0
            let lastVideoEnd = videoTracks[trackIndex].clips.map { CMTimeGetSeconds($0.timelineEnd) }.max() ?? 0.0
            var appendCursorSec = max(lastCageEnd, lastVideoEnd)

            while segIdx < segments.count {
                let dur = placeSegment(
                    segments[segIdx],
                    durationSec: avgCageDur,
                    timelineStart: CMTime(seconds: appendCursorSec, preferredTimescale: 600),
                    cageIndex: nil
                )
                appendCursorSec += max(0.05, CMTimeGetSeconds(dur))
                segIdx += 1
                appendedCount += 1
            }
        }

        guard !addedIds.isEmpty else { return nil }
        videoTracks[trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        selectedClipIds = addedIds
        commitTimelineChange()
        return QuickFillResult(
            filledCagesCount: filledCount,
            appendedCount: appendedCount,
            totalMarkersUsed: filledCount + appendedCount,
            emptyCagesRemaining: max(0, emptyCages.count - filledCount),
            markerCount: segments.count,
            totalCagesCount: cages.count
        )
    }

    /// Inserisce spezzoni (o clip intere da Media Pool) direttamente in gabbie vuote consecutive a partire da `startCageIdx`:
    /// - Mai sostituzione su gabbia già occupata
    /// - Se lo spezzone è più lungo della gabbia, centra sul primo marcatore M (o al centro se assente)
    /// - Se è più corto della gabbia, lo posiziona dall'inizio lasciando vuoto fino alla gabbia successiva.
    @discardableResult
    public func insertSegmentPayloadsIntoCages(
        _ resolvedPayloads: [(payload: DraggedTimelineSegmentPayload, mediaItem: MediaItem)],
        startingAtCageIndex startCageIdx: Int,
        trackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil
    ) -> Bool {
        let cages = overrideCages ?? activeCageIntervals()
        guard !resolvedPayloads.isEmpty,
              canDropIntoGridCages(count: resolvedPayloads.count, startingAtCageIndex: startCageIdx, trackIndex: trackIndex, overrideCages: cages) else {
            return false
        }

        var addedIds: Set<UUID> = []
        for (offset, item) in resolvedPayloads.enumerated() {
            let cage = cages[startCageIdx + offset]
            let payload = item.payload
            let mediaItem = item.mediaItem
            let origIn = max(0.0, payload.sourceInSeconds)
            let origOut = max(origIn + 0.05, payload.sourceOutSeconds)
            let firstMarker = payload.markers
                .filter { $0 >= origIn - 0.01 && $0 <= origOut + 0.01 }
                .sorted()
                .first
            let anchor = firstMarker ?? ((origIn + origOut) * 0.5)
            let sliced = Self.sliceSourceRangeAroundAnchor(
                origIn: origIn,
                origOut: origOut,
                anchor: anchor,
                targetTimelineDuration: cage.durationSeconds,
                speed: payload.speed
            )

            let built = buildVideoAndLinkedAudioClips(
                payload: payload,
                mediaItem: mediaItem,
                sourceIn: CMTime(seconds: sliced.inSec, preferredTimescale: 600),
                sourceOut: CMTime(seconds: sliced.outSec, preferredTimescale: 600),
                timelineStart: cage.startTime,
                videoTrackIndex: trackIndex,
                cageIndex: cage.index,
                span: 1
            )
            videoTracks[trackIndex].clips.append(built.video)
            addedIds.insert(built.video.id)
            if let aClip = built.audio {
                audioTracks[aClip.trackIndex].clips.append(aClip)
                audioTracks[aClip.trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                addedIds.insert(aClip.id)
            }
        }

        videoTracks[trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        selectedClipIds = addedIds
        commitTimelineChange()
        return true
    }

    @discardableResult
    public func insertMediaItemsIntoCages(
        _ items: [MediaItem],
        startingAtCageIndex startCageIdx: Int,
        trackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil
    ) -> Bool {
        let payloads: [(payload: DraggedTimelineSegmentPayload, mediaItem: MediaItem)] = items.map { item in
            let p = DraggedTimelineSegmentPayload(
                sourceTimelineId: id,
                mediaItemId: item.id,
                mediaURLPath: item.url.path,
                sourceClipId: UUID(),
                isVideo: true,
                sourceInSeconds: 0.0,
                sourceOutSeconds: max(0.05, CMTimeGetSeconds(item.duration)),
                speed: 1.0,
                orientationRaw: item.orientation.rawValue,
                markers: [],
                priority: nil,
                colorTagRaw: nil,
                volumeDb: 0.0,
                fadeInSeconds: 0.0,
                fadeOutSeconds: 0.0,
                voiceIsolation: nil,
                exposureOffset: 0.0,
                shadows: 0.0,
                highlights: 0.0,
                wbTemp: 0.0,
                wbTint: 0.0,
                contrastLum: 1.0,
                contrastNorm: 1.0,
                hsvSaturation: 1.0,
                linkedAudioSourceInSeconds: item.hasAudio ? 0.0 : nil,
                linkedAudioSourceOutSeconds: item.hasAudio ? max(0.05, CMTimeGetSeconds(item.duration)) : nil,
                linkedAudioVolumeDb: item.hasAudio ? 0.0 : nil,
                linkedAudioFadeIn: 0.0,
                linkedAudioFadeOut: 0.0,
                linkedAudioVoiceIsolation: nil,
                transformPrimary: nil,
                transformSecondary: nil,
                stabilization: nil
            )
            return (p, item)
        }
        return insertSegmentPayloadsIntoCages(payloads, startingAtCageIndex: startCageIdx, trackIndex: trackIndex, overrideCages: overrideCages)
    }

    @discardableResult
    public func moveClipToEmptyGridCage(
        clipId: UUID,
        toCageIndex targetCageIdx: Int,
        trackIndex: Int,
        overrideCages: [RhythmicCage]? = nil
    ) -> Bool {
        let cages = overrideCages ?? activeCageIntervals()
        guard trackIndex >= 0, trackIndex < videoTracks.count, !videoTracks[trackIndex].isLocked,
              let srcIdx = videoTracks[trackIndex].clips.firstIndex(where: { $0.id == clipId }),
              targetCageIdx >= 0, targetCageIdx < cages.count else {
            return false
        }
        let clip = videoTracks[trackIndex].clips[srcIdx]
        guard !clip.isEffectivelyLocked else { return false }
        guard canDropIntoGridCages(count: 1, startingAtCageIndex: targetCageIdx, trackIndex: trackIndex, excludingClipIds: [clipId], overrideCages: cages) else {
            return false
        }

        let targetCage = cages[targetCageIdx]
        let oldStartSec = CMTimeGetSeconds(clip.timelineStart)
        let spd = clip.speed > 0 ? clip.speed : 1.0
        let curIn = CMTimeGetSeconds(clip.sourceIn)
        let curOut = CMTimeGetSeconds(clip.sourceOut)
        let curSourceSpan = max(0.05, curOut - curIn)
        let neededSourceSpan = max(0.05, targetCage.durationSeconds * spd)

        let newIn: Double
        let newOut: Double
        if curSourceSpan <= neededSourceSpan + 0.005 {
            newIn = curIn
            newOut = curOut
        } else {
            let firstMarker = clip.markers.filter { $0 >= curIn - 0.01 && $0 <= curOut + 0.01 }.sorted().first
            let anchor = firstMarker ?? ((curIn + curOut) * 0.5)
            let desiredIn = anchor - neededSourceSpan * 0.5
            newIn = min(curOut - neededSourceSpan, max(curIn, desiredIn))
            newOut = newIn + neededSourceSpan
        }

        videoTracks[trackIndex].clips[srcIdx].timelineStart = targetCage.startTime
        videoTracks[trackIndex].clips[srcIdx].sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
        videoTracks[trackIndex].clips[srcIdx].sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
        videoTracks[trackIndex].clips[srcIdx].cageIndex = targetCage.index
        videoTracks[trackIndex].clips[srcIdx].span = 1

        if isLinkActive, let lid = clip.linkGroupId {
            for aTrackIdx in 0..<audioTracks.count where !audioTracks[aTrackIdx].isLocked {
                if let aIdx = audioTracks[aTrackIdx].clips.firstIndex(where: { $0.linkGroupId == lid && !$0.isEffectivelyLocked }) {
                    audioTracks[aTrackIdx].clips[aIdx].timelineStart = targetCage.startTime
                    audioTracks[aTrackIdx].clips[aIdx].sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
                    audioTracks[aTrackIdx].clips[aIdx].sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
                    audioTracks[aTrackIdx].clips[aIdx].cageIndex = targetCage.index
                    audioTracks[aTrackIdx].clips[aIdx].span = 1
                    audioTracks[aTrackIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                }
            }
        }
        _ = oldStartSec
        videoTracks[trackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        selectedClipIds = [clipId]
        commitTimelineChange()
        return true
    }

    // MARK: - Copy / Cut / Paste across Timelines & Selezioni

    @discardableResult
    public func copySelectedClips(atPlayhead playhead: CMTime) -> Int {
        var collected: [TimelineClip] = []
        var seenIds: Set<UUID> = []

        func collect(_ clip: TimelineClip) {
            if seenIds.insert(clip.id).inserted {
                collected.append(clip)
            }
        }

        if !selectedClipIds.isEmpty {
            for track in videoTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    collect(clip)
                }
            }
            for track in audioTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    collect(clip)
                }
            }
        } else {
            // Fallback to clip(s) under playhead
            for track in videoTracks {
                for clip in track.clips where CMTimeCompare(playhead, clip.timelineStart) >= 0 && CMTimeCompare(playhead, clip.timelineEnd) < 0 {
                    collect(clip)
                }
            }
            if collected.isEmpty {
                for track in audioTracks {
                    for clip in track.clips where CMTimeCompare(playhead, clip.timelineStart) >= 0 && CMTimeCompare(playhead, clip.timelineEnd) < 0 {
                        collect(clip)
                    }
                }
            }
        }

        // Also pull linked audio/video partners when in Selezione or Link mode
        if isSelection || isLinkActive {
            let linkIds = Set(collected.compactMap(\.linkGroupId))
            if !linkIds.isEmpty {
                for track in videoTracks {
                    for clip in track.clips where clip.linkGroupId != nil && linkIds.contains(clip.linkGroupId!) {
                        collect(clip)
                    }
                }
                for track in audioTracks {
                    for clip in track.clips where clip.linkGroupId != nil && linkIds.contains(clip.linkGroupId!) {
                        collect(clip)
                    }
                }
            }
        }

        guard !collected.isEmpty else { return 0 }
        let minStart = collected.map(\.timelineStart).min(by: { CMTimeCompare($0, $1) < 0 }) ?? .zero

        VisionTimelineClipboard.shared.entries = collected.map { clip in
            let effSelIn = clip.selectionSourceIn ?? (isSelection ? CMTimeGetSeconds(clip.sourceIn) : nil)
            let effSelOut = clip.selectionSourceOut ?? (isSelection ? CMTimeGetSeconds(clip.sourceOut) : nil)
            return ClipboardClipEntry(
                mediaItem: clip.mediaItem,
                sourceIn: clip.sourceIn,
                sourceOut: clip.sourceOut,
                relativeStart: max(.zero, CMTimeSubtract(clip.timelineStart, minStart)),
                trackIndex: clip.trackIndex,
                isVideo: clip.mediaType == .video,
                orientation: clip.orientation,
                linkGroupId: clip.linkGroupId,
                speed: clip.speed,
                span: clip.span,
                beatMarkers: clip.beatMarkers,
                beatBPM: clip.beatBPM,
                markers: clip.markers,
                priority: clip.priority,
                selectionSourceIn: effSelIn,
                selectionSourceOut: effSelOut,
                colorTag: clip.colorTag,
                volumeDb: clip.volumeDb,
                fadeInSeconds: clip.fadeInSeconds,
                fadeOutSeconds: clip.fadeOutSeconds,
                voiceIsolation: clip.voiceIsolation,
                exposureOffset: clip.exposureOffset,
                shadows: clip.shadows,
                highlights: clip.highlights,
                wbTemp: clip.wbTemp,
                wbTint: clip.wbTint,
                contrastLum: clip.contrastLum,
                contrastNorm: clip.contrastNorm,
                hsvSaturation: clip.hsvSaturation,
                transformPrimary: clip.transformPrimary,
                transformSecondary: clip.transformSecondary,
                stabilization: clip.stabilization
            )
        }
        return collected.count
    }

    @discardableResult
    public func pasteClipboardClips(at targetTime: CMTime) -> (pastedCount: Int, endTime: CMTime) {
        let entries = VisionTimelineClipboard.shared.entries
        guard !entries.isEmpty else { return (0, targetTime) }

        var baseTime = max(.zero, targetTime)
        if isSelection {
            let vEnd = videoTracks.first?.clips.map(\.timelineEnd).max(by: { CMTimeCompare($0, $1) < 0 }) ?? .zero
            let aEnd = audioTracks.first?.clips.map(\.timelineEnd).max(by: { CMTimeCompare($0, $1) < 0 }) ?? .zero
            let currentEnd = max(vEnd, aEnd)
            if CMTimeCompare(baseTime, currentEnd) > 0 {
                baseTime = currentEnd
            }
        }
        var linkMap: [UUID: UUID] = [:]
        var pastedIds: Set<UUID> = []
        var maxEnd = baseTime

        for entry in entries {
            let newLinkId: UUID? = entry.linkGroupId.map { oldId in
                if let mapped = linkMap[oldId] { return mapped }
                let fresh = UUID()
                linkMap[oldId] = fresh
                return fresh
            }

            let destTrackIdx = isSelection ? 0 : min(entry.trackIndex, (entry.isVideo ? maxVideoTracks : maxAudioTracks) - 1)
            if entry.isVideo {
                ensureVideoTrack(id: destTrackIdx)
                guard !videoTracks[destTrackIdx].isLocked else { continue }
            } else {
                ensureAudioTrack(id: destTrackIdx)
                guard !audioTracks[destTrackIdx].isLocked else { continue }
            }

            let destStart = CMTimeAdd(baseTime, entry.relativeStart)
            let dur = CMTime(seconds: CMTimeGetSeconds(CMTimeSubtract(entry.sourceOut, entry.sourceIn)) / max(0.05, entry.speed), preferredTimescale: 600)
            let destEnd = CMTimeAdd(destStart, dur)
            guard !hasLockedClipOverlap(start: destStart, end: destEnd, trackIndex: destTrackIdx, isVideo: entry.isVideo) else {
                continue
            }

            let newClip = TimelineClip(
                id: UUID(),
                mediaItem: entry.mediaItem,
                sourceIn: entry.sourceIn,
                sourceOut: entry.sourceOut,
                timelineStart: destStart,
                trackIndex: destTrackIdx,
                mediaType: entry.isVideo ? .video : .audio,
                orientation: entry.orientation,
                linkGroupId: newLinkId,
                speed: entry.speed,
                span: entry.span,
                beatMarkers: entry.beatMarkers,
                beatBPM: entry.beatBPM,
                markers: entry.markers,
                priority: entry.priority,
                selectionSourceIn: entry.selectionSourceIn,
                selectionSourceOut: entry.selectionSourceOut,
                colorTag: entry.colorTag,
                volumeDb: entry.volumeDb,
                fadeInSeconds: entry.fadeInSeconds,
                fadeOutSeconds: entry.fadeOutSeconds,
                voiceIsolation: entry.voiceIsolation,
                exposureOffset: entry.exposureOffset,
                shadows: entry.shadows,
                highlights: entry.highlights,
                wbTemp: entry.wbTemp,
                wbTint: entry.wbTint,
                contrastLum: entry.contrastLum,
                contrastNorm: entry.contrastNorm,
                hsvSaturation: entry.hsvSaturation,
                transformPrimary: entry.transformPrimary,
                transformSecondary: entry.transformSecondary,
                stabilization: entry.stabilization
            )
            overwriteAndInsert(incoming: newClip, trackIndex: destTrackIdx, isVideo: entry.isVideo)
            pastedIds.insert(newClip.id)
            if CMTimeCompare(destEnd, maxEnd) > 0 {
                maxEnd = destEnd
            }
        }

        if !pastedIds.isEmpty {
            selectedClipIds = pastedIds
            commitTimelineChange()
        }
        return (pastedIds.count, maxEnd)
    }

    // MARK: - Overwrite Editing Core Engine
    /// Returns true if placing `[start, end)` on the specified track would hit a locked track or overlap any locked clip (excluding `excludingClipIds`).
    public func hasLockedClipOverlap(
        start: CMTime,
        end: CMTime,
        trackIndex: Int,
        isVideo: Bool,
        excludingClipIds: Set<UUID> = []
    ) -> Bool {
        let s = CMTimeGetSeconds(start)
        let e = CMTimeGetSeconds(end)
        guard e > s + 0.001 else { return false }

        let tracks = isVideo ? videoTracks : audioTracks
        guard trackIndex >= 0 && trackIndex < tracks.count else { return false }
        let track = tracks[trackIndex]
        if track.isLocked { return true }

        return track.clips.contains { clip in
            guard clip.isEffectivelyLocked && !excludingClipIds.contains(clip.id) else { return false }
            let cs = CMTimeGetSeconds(clip.timelineStart)
            let ce = CMTimeGetSeconds(clip.timelineEnd)
            return max(cs, s) < min(ce, e) - 0.001
        }
    }

    /// Resolves a start time near `proposedStart` on `trackIndex` that avoids overlapping any locked clips.
    /// Returns `nil` if the track is locked or no nearby non-overlapping position is valid.
    public func resolveNonLockedStartTime(
        proposedStart: CMTime,
        duration: CMTime,
        trackIndex: Int,
        isVideo: Bool,
        excludingClipIds: Set<UUID> = []
    ) -> CMTime? {
        let dur = CMTimeGetSeconds(duration)
        let baseStart = max(0.0, CMTimeGetSeconds(proposedStart))
        let baseCM = CMTime(seconds: baseStart, preferredTimescale: 600)
        let baseEndCM = CMTimeAdd(baseCM, duration)

        if !hasLockedClipOverlap(start: baseCM, end: baseEndCM, trackIndex: trackIndex, isVideo: isVideo, excludingClipIds: excludingClipIds) {
            return baseCM
        }

        let tracks = isVideo ? videoTracks : audioTracks
        guard trackIndex >= 0 && trackIndex < tracks.count else { return baseCM }
        let track = tracks[trackIndex]
        if track.isLocked { return nil }

        let lockedClips = track.clips
            .filter { $0.isEffectivelyLocked && !excludingClipIds.contains($0.id) }
            .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        var candidates: [Double] = []
        for lc in lockedClips {
            let cs = CMTimeGetSeconds(lc.timelineStart)
            let ce = CMTimeGetSeconds(lc.timelineEnd)
            if max(cs, baseStart) < min(ce, baseStart + dur) - 0.001 {
                let leftCandidate = cs - dur
                if leftCandidate >= 0.0 {
                    candidates.append(leftCandidate)
                }
                candidates.append(ce)
            }
        }

        let validCandidates = candidates.compactMap { candSec -> CMTime? in
            let candCM = CMTime(seconds: candSec, preferredTimescale: 600)
            let candEndCM = CMTimeAdd(candCM, duration)
            guard !hasLockedClipOverlap(start: candCM, end: candEndCM, trackIndex: trackIndex, isVideo: isVideo, excludingClipIds: excludingClipIds) else {
                return nil
            }
            return candCM
        }

        return validCandidates.min { abs(CMTimeGetSeconds($0) - baseStart) < abs(CMTimeGetSeconds($1) - baseStart) }
    }

    public func overwriteAndInsert(incoming: TimelineClip, trackIndex: Int, isVideo: Bool) {
        var normalized = incoming
        normalized.trackIndex = trackIndex
        if isVideo {
            ensureVideoTrack(id: trackIndex)
            guard !videoTracks[trackIndex].isLocked else { return }
            var currentClips = videoTracks[trackIndex].clips
            currentClips = performOverwriteAlgorithm(existing: currentClips, incoming: normalized)
            videoTracks[trackIndex].clips = currentClips
        } else {
            ensureAudioTrack(id: trackIndex)
            guard !audioTracks[trackIndex].isLocked else { return }
            var currentClips = audioTracks[trackIndex].clips
            currentClips = performOverwriteAlgorithm(existing: currentClips, incoming: normalized)
            audioTracks[trackIndex].clips = currentClips
        }
    }

    private func performOverwriteAlgorithm(existing: [TimelineClip], incoming: TimelineClip) -> [TimelineClip] {
        var result: [TimelineClip] = []
        let S = CMTimeGetSeconds(incoming.timelineStart)
        let E = CMTimeGetSeconds(incoming.timelineEnd)

        guard E > S + 0.001 else { return existing }

        // Locked clips cannot be overwritten, split, or overlapped by incoming clips
        let hitsLockedClip = existing.contains { clip in
            guard clip.id != incoming.id && clip.isEffectivelyLocked else { return false }
            let CS = CMTimeGetSeconds(clip.timelineStart)
            let CE = CMTimeGetSeconds(clip.timelineEnd)
            return max(CS, S) < min(CE, E) - 0.001
        }
        if hitsLockedClip {
            return existing
        }

        for clip in existing {
            if clip.id == incoming.id {
                continue
            }

            let CS = CMTimeGetSeconds(clip.timelineStart)
            let CE = CMTimeGetSeconds(clip.timelineEnd)

            if max(CS, S) >= min(CE, E) - 0.001 {
                result.append(clip)
                continue
            }

            if S <= CS + 0.001 && E >= CE - 0.001 {
                continue
            }

            let spd = clip.speed > 0 ? clip.speed : 1.0
            let origEnd = clip.timelineEnd

            if CS < S - 0.001 && E < CE - 0.001 {
                let leftDur = S - CS
                if leftDur > 0.004 {
                    let leftIn = clip.sourceIn
                    let leftOut = CMTimeAdd(clip.sourceIn, CMTimeMultiplyByFloat64(CMTimeSubtract(incoming.timelineStart, clip.timelineStart), multiplier: spd))
                    var leftClip = clip
                    leftClip.sourceIn = leftIn
                    leftClip.sourceOut = leftOut
                    result.append(leftClip)
                }

                let rightDur = CE - E
                if rightDur > 0.004 {
                    let rightOffset = E - CS
                    let rightIn = CMTimeAdd(clip.sourceIn, CMTime(seconds: rightOffset * spd, preferredTimescale: 600))
                    let newStart = incoming.timelineEnd
                    let remDur = CMTimeSubtract(origEnd, newStart)
                    let maxBounds = sourceBounds(for: clip).maxSec
                    let rightOut = CMTime(
                        seconds: min(max(CMTimeGetSeconds(clip.sourceOut), maxBounds), CMTimeGetSeconds(rightIn) + max(0.004, CMTimeGetSeconds(remDur)) * spd),
                        preferredTimescale: 600
                    )
                    let rightClip = TimelineClip(
                        id: UUID(),
                        mediaItem: clip.mediaItem,
                        sourceIn: rightIn,
                        sourceOut: rightOut,
                        timelineStart: newStart,
                        trackIndex: clip.trackIndex,
                        mediaType: clip.mediaType,
                        orientation: clip.orientation,
                        linkGroupId: clip.linkGroupId != nil ? UUID() : nil,
                        isOrphan: clip.isOrphan,
                        speed: clip.speed,
                        cageIndex: clip.cageIndex,
                        span: clip.span,
                        beatMarkers: clip.beatMarkers,
                        beatBPM: clip.beatBPM,
                        markers: clip.markers,
                        priority: clip.priority,
                        isLocked: clip.isLocked,
                        isApproved: clip.isApproved,
                        isEnabled: clip.isEnabled,
                        selectionSourceIn: clip.selectionSourceIn,
                        selectionSourceOut: clip.selectionSourceOut,
                        colorTag: clip.colorTag,
                        volumeDb: clip.volumeDb,
                        fadeInSeconds: 0.0,
                        fadeOutSeconds: min(clip.fadeOutSeconds, CMTimeGetSeconds(CMTimeSubtract(origEnd, newStart))),
                        voiceIsolation: clip.voiceIsolation,
                        exposureOffset: clip.exposureOffset,
                        shadows: clip.shadows,
                        highlights: clip.highlights,
                        wbTemp: clip.wbTemp,
                        wbTint: clip.wbTint,
                        contrastLum: clip.contrastLum,
                        contrastNorm: clip.contrastNorm,
                        hsvSaturation: clip.hsvSaturation,
                        transformPrimary: clip.transformPrimary,
                        transformSecondary: clip.transformSecondary,
                        stabilization: clip.stabilization
                    )
                    result.append(rightClip)
                }
                continue
            }

            if S <= CS + 0.001 && E < CE - 0.001 {
                let remDur = CE - E
                if remDur > 0.004 {
                    let newStart = incoming.timelineEnd
                    let cutDelta = E - CS
                    let newSourceIn = CMTimeAdd(clip.sourceIn, CMTime(seconds: cutDelta * spd, preferredTimescale: 600))
                    let exactRemDur = CMTimeSubtract(origEnd, newStart)
                    let maxBounds = sourceBounds(for: clip).maxSec
                    let adjustedOut = CMTime(
                        seconds: min(max(CMTimeGetSeconds(clip.sourceOut), maxBounds), CMTimeGetSeconds(newSourceIn) + max(0.004, CMTimeGetSeconds(exactRemDur)) * spd),
                        preferredTimescale: 600
                    )
                    var trimmed = clip
                    trimmed.timelineStart = newStart
                    trimmed.sourceIn = newSourceIn
                    trimmed.sourceOut = adjustedOut
                    result.append(trimmed)
                }
                continue
            }

            if CS < S - 0.001 && E >= CE - 0.001 {
                let remDur = S - CS
                if remDur > 0.004 {
                    let newSourceOut = CMTimeAdd(clip.sourceIn, CMTimeMultiplyByFloat64(CMTimeSubtract(incoming.timelineStart, clip.timelineStart), multiplier: spd))
                    var trimmed = clip
                    trimmed.sourceOut = newSourceOut
                    result.append(trimmed)
                }
                continue
            }
        }

        result.append(incoming)
        result.sort(by: { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 })
        return result
    }

    public func appendClip(mediaItem: MediaItem, atTime targetTime: CMTime? = nil) {
        appendClipInternal(mediaItem: mediaItem, atTime: targetTime)
    }

    // MARK: - Framerate Compatibility & Slow-Mo Rules

    public static func formatFPSLabel(_ fps: Float) -> String {
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.05 {
            return "\(Int(rounded))"
        }
        return String(format: "%.3f", fps)
    }

    public static func isFrameRateCompatible(_ clipFPS: Double, withTimelineFPS timelineFPS: Double) -> Bool {
        guard clipFPS > 1.0, timelineFPS > 1.0 else { return true }
        let ratio = clipFPS / timelineFPS
        guard ratio >= 0.96 else { return false }
        let k = Int(ratio.rounded())
        guard k >= 1 else { return false }
        let expected = Double(k) * timelineFPS
        return abs(clipFPS - expected) / expected <= 0.015
    }

    public static func canSlowMo(clipFPS: Double, timelineFPS: Double) -> Bool {
        guard clipFPS > 1.0, timelineFPS > 1.0 else { return false }
        return clipFPS >= timelineFPS * 2.0 * 0.985
    }

    public func isClipFrameRateCompatible(_ clip: TimelineClip) -> Bool {
        guard clip.mediaItem.hasVideo, clip.mediaItem.frameRate > 1.0 else { return true }
        return Self.isFrameRateCompatible(Double(clip.mediaItem.frameRate), withTimelineFPS: Double(format.fps))
    }

    public func canSlowMoClip(_ clip: TimelineClip) -> Bool {
        guard clip.mediaItem.hasVideo else { return true }
        return Self.canSlowMo(clipFPS: Double(clip.mediaItem.frameRate), timelineFPS: Double(format.fps))
    }

    public func nonConformantFrameRateClips() -> [TimelineClip] {
        var result: [TimelineClip] = []
        for track in videoTracks {
            for clip in track.clips where !isClipFrameRateCompatible(clip) {
                result.append(clip)
            }
        }
        return result
    }

    private func logFrameRateWarningIfNeeded(for mediaItem: MediaItem) {
        guard mediaItem.hasVideo, mediaItem.frameRate > 1.0 else { return }
        if !Self.isFrameRateCompatible(Double(mediaItem.frameRate), withTimelineFPS: Double(format.fps)) {
            DebugLogger.shared.log(
                "⚠ Clip '\(mediaItem.name)' a \(Self.formatFPSLabel(mediaItem.frameRate))fps non conforme alla timeline (\(Self.formatFPSLabel(format.fps))fps).",
                level: .warning
            )
        }
    }

    private func appendClipInternal(mediaItem: MediaItem, atTime targetTime: CMTime? = nil) {
        logFrameRateWarningIfNeeded(for: mediaItem)
        let startTime: CMTime
        if let targetTime = targetTime {
            startTime = targetTime
        } else {
            let v1End = videoTracks[0].clips.map(\.timelineEnd).max(by: { CMTimeCompare($0, $1) < 0 }) ?? .zero
            let a1End = audioTracks[0].clips.map(\.timelineEnd).max(by: { CMTimeCompare($0, $1) < 0 }) ?? .zero
            startTime = max(v1End, a1End)
        }

        let linkId = (mediaItem.hasVideo && mediaItem.hasAudio && isLinkActive) ? UUID() : nil

        if mediaItem.hasVideo && !videoTracks[0].isLocked {
            let vClip = TimelineClip(
                mediaItem: mediaItem,
                sourceIn: .zero,
                sourceOut: mediaItem.duration,
                timelineStart: startTime,
                trackIndex: 0,
                mediaType: .video,
                orientation: mediaItem.orientation,
                linkGroupId: linkId
            )
            overwriteAndInsert(incoming: vClip, trackIndex: 0, isVideo: true)
        }

        if mediaItem.hasAudio && !audioTracks[0].isLocked && (isLinkActive || !mediaItem.hasVideo) {
            let aClip = TimelineClip(
                mediaItem: mediaItem,
                sourceIn: .zero,
                sourceOut: mediaItem.duration,
                timelineStart: startTime,
                trackIndex: 0,
                mediaType: .audio,
                orientation: .normal,
                linkGroupId: linkId
            )
            overwriteAndInsert(incoming: aClip, trackIndex: 0, isVideo: false)
        }
        commitTimelineChange()
    }

    public func insertClip(mediaItem: MediaItem, atTime time: CMTime, targetTrackIndex: Int, isTargetVideo: Bool) {
        logFrameRateWarningIfNeeded(for: mediaItem)
        let linkId = (mediaItem.hasVideo && mediaItem.hasAudio && isLinkActive) ? UUID() : nil
        let validTime = max(.zero, time)

        let effectiveVideoTarget = mediaItem.hasVideo && (isTargetVideo || !mediaItem.hasAudio)
        if effectiveVideoTarget {
            let safeVideoTrack = min(targetTrackIndex, maxVideoTracks - 1)
            ensureVideoTrack(id: safeVideoTrack)
            guard !videoTracks[safeVideoTrack].isLocked else { return }

            var effectiveStart = validTime
            var effectiveOut = mediaItem.duration
            var assignedCageIndex: Int? = nil

            if isCageLockActive, let targetCage = nearestCageStart(to: CMTimeGetSeconds(validTime)) {
                effectiveStart = targetCage.startTime
                assignedCageIndex = targetCage.index
                let mediaDurSec = CMTimeGetSeconds(mediaItem.duration)
                if mediaDurSec >= targetCage.durationSeconds {
                    effectiveOut = targetCage.durationTime
                }
            }

            let vClip = TimelineClip(
                mediaItem: mediaItem,
                sourceIn: .zero,
                sourceOut: effectiveOut,
                timelineStart: effectiveStart,
                trackIndex: safeVideoTrack,
                mediaType: .video,
                orientation: mediaItem.orientation,
                linkGroupId: linkId,
                cageIndex: assignedCageIndex
            )
            guard !hasLockedClipOverlap(start: vClip.timelineStart, end: vClip.timelineEnd, trackIndex: safeVideoTrack, isVideo: true) else { return }
            overwriteAndInsert(incoming: vClip, trackIndex: safeVideoTrack, isVideo: true)

            if mediaItem.hasAudio && isLinkActive {
                let audioTrackIdx = min(safeVideoTrack, maxAudioTracks - 1)
                ensureAudioTrack(id: audioTrackIdx)
                if !hasLockedClipOverlap(start: effectiveStart, end: CMTimeAdd(effectiveStart, effectiveOut), trackIndex: audioTrackIdx, isVideo: false) {
                    let aClip = TimelineClip(
                        mediaItem: mediaItem,
                        sourceIn: .zero,
                        sourceOut: effectiveOut,
                        timelineStart: effectiveStart,
                        trackIndex: audioTrackIdx,
                        mediaType: .audio,
                        linkGroupId: linkId,
                        cageIndex: assignedCageIndex
                    )
                    overwriteAndInsert(incoming: aClip, trackIndex: audioTrackIdx, isVideo: false)
                }
            }
        } else if mediaItem.hasAudio {
            let requestedAudioTrack = isTargetVideo ? 0 : targetTrackIndex
            let safeAudioTrack = min(requestedAudioTrack, maxAudioTracks - 1)
            ensureAudioTrack(id: safeAudioTrack)
            guard !audioTracks[safeAudioTrack].isLocked else { return }

            let aClip = TimelineClip(
                mediaItem: mediaItem,
                sourceIn: .zero,
                sourceOut: mediaItem.duration,
                timelineStart: validTime,
                trackIndex: safeAudioTrack,
                mediaType: .audio,
                linkGroupId: linkId
            )
            guard !hasLockedClipOverlap(start: aClip.timelineStart, end: aClip.timelineEnd, trackIndex: safeAudioTrack, isVideo: false) else { return }
            overwriteAndInsert(incoming: aClip, trackIndex: safeAudioTrack, isVideo: false)

            if mediaItem.hasVideo && isLinkActive {
                let videoTrackIdx = min(safeAudioTrack, maxVideoTracks - 1)
                ensureVideoTrack(id: videoTrackIdx)
                if !hasLockedClipOverlap(start: validTime, end: CMTimeAdd(validTime, mediaItem.duration), trackIndex: videoTrackIdx, isVideo: true) {
                    let vClip = TimelineClip(
                        mediaItem: mediaItem,
                        sourceIn: .zero,
                        sourceOut: mediaItem.duration,
                        timelineStart: validTime,
                        trackIndex: videoTrackIdx,
                        mediaType: .video,
                        orientation: mediaItem.orientation,
                        linkGroupId: linkId
                    )
                    overwriteAndInsert(incoming: vClip, trackIndex: videoTrackIdx, isVideo: true)
                }
            }
        }
        commitTimelineChange()
    }

    public func previewMoveClip(id: UUID, toTrack targetTrack: Int, isVideo: Bool, newStartTime: CMTime) {
        let clampedStart = max(.zero, newStartTime)
        if isVideo {
            guard targetTrack < videoTracks.count, !videoTracks[targetTrack].isLocked else { return }
            for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
                if let clipIdx = videoTracks[trackIdx].clips.firstIndex(where: { $0.id == id && !$0.isEffectivelyLocked }) {
                    let dur = videoTracks[trackIdx].clips[clipIdx].duration
                    guard !hasLockedClipOverlap(start: clampedStart, end: CMTimeAdd(clampedStart, dur), trackIndex: targetTrack, isVideo: true, excludingClipIds: [id]) else {
                        return
                    }
                    if trackIdx == targetTrack {
                        videoTracks[trackIdx].clips[clipIdx].timelineStart = clampedStart
                        videoTracks[trackIdx].clips[clipIdx].trackIndex = targetTrack
                    } else {
                        var moved = videoTracks[trackIdx].clips.remove(at: clipIdx)
                        moved.timelineStart = clampedStart
                        moved.trackIndex = targetTrack
                        videoTracks[targetTrack].clips.append(moved)
                    }
                    return
                }
            }
        } else {
            guard targetTrack < audioTracks.count, !audioTracks[targetTrack].isLocked else { return }
            for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
                if let clipIdx = audioTracks[trackIdx].clips.firstIndex(where: { $0.id == id && !$0.isEffectivelyLocked }) {
                    let dur = audioTracks[trackIdx].clips[clipIdx].duration
                    guard !hasLockedClipOverlap(start: clampedStart, end: CMTimeAdd(clampedStart, dur), trackIndex: targetTrack, isVideo: false, excludingClipIds: [id]) else {
                        return
                    }
                    if trackIdx == targetTrack {
                        audioTracks[trackIdx].clips[clipIdx].timelineStart = clampedStart
                        audioTracks[trackIdx].clips[clipIdx].trackIndex = targetTrack
                    } else {
                        var moved = audioTracks[trackIdx].clips.remove(at: clipIdx)
                        moved.timelineStart = clampedStart
                        moved.trackIndex = targetTrack
                        audioTracks[targetTrack].clips.append(moved)
                    }
                    return
                }
            }
        }
    }

    public func commitMoveClip(
        id: UUID,
        toTrack targetTrack: Int,
        isVideo: Bool,
        newStartTime: CMTime? = nil,
        companionId: UUID? = nil
    ) {
        var movedClip: TimelineClip? = nil
        var originalTrackIndex: Int = 0

        if isVideo {
            for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
                if let clipIdx = videoTracks[trackIdx].clips.firstIndex(where: { $0.id == id && !$0.isEffectivelyLocked }) {
                    originalTrackIndex = trackIdx
                    movedClip = videoTracks[trackIdx].clips.remove(at: clipIdx)
                    break
                }
            }
            var finalClipStart: CMTime? = nil
            var finalClipSourceOut: CMTime? = nil
            var didRevertPrimary = false

            if let originalClip = movedClip {
                var clip = originalClip
                ensureVideoTrack(id: targetTrack)
                clip.trackIndex = targetTrack
                if let newStart = newStartTime {
                    clip.timelineStart = max(.zero, newStart)
                }

                if isCageLockActive, !activeCageBoundaries().isEmpty {
                    let startSec = CMTimeGetSeconds(clip.timelineStart)
                    if let targetCage = nearestCageStart(to: startSec) {
                        clip.timelineStart = targetCage.startTime
                        clip.cageIndex = targetCage.index
                    }
                    let cages = activeCageIntervals()
                    if clip.priority == 4 {
                        if let sIdx = clip.cageIndex ?? nearestCageStart(to: startSec)?.index {
                            updateTier4CageMetadata(&clip, atCageIndex: sIdx, in: cages)
                        }
                    } else {
                        let alignedStartSec = CMTimeGetSeconds(clip.timelineStart)
                        let curEndSec = alignedStartSec + CMTimeGetSeconds(clip.duration)
                        let boundaries = activeCageBoundaries()
                        let alreadyOnBar = boundaries.contains(where: { abs($0 - curEndSec) < 0.015 })
                        if !alreadyOnBar {
                            let availSource = max(0.1, CMTimeGetSeconds(clip.mediaItem.duration) - CMTimeGetSeconds(clip.sourceIn))
                            let speedFactor = clip.speed > 0 ? clip.speed : 1.0
                            let maxTimelineDur = availSource / speedFactor
                            if let snappedEnd = snappedCageEnd(forStart: alignedStartSec, desiredEndSeconds: curEndSec, maxAvailableTimelineDuration: maxTimelineDur) {
                                let newTimelineDur = max(0.1, snappedEnd - alignedStartSec)
                                let newSourceOut = min(CMTimeGetSeconds(clip.mediaItem.duration), CMTimeGetSeconds(clip.sourceIn) + newTimelineDur * speedFactor)
                                clip.sourceOut = CMTime(seconds: newSourceOut, preferredTimescale: 600)
                            }
                        }
                    }
                    finalClipStart = clip.timelineStart
                    finalClipSourceOut = clip.sourceOut
                }

                if hasLockedClipOverlap(start: clip.timelineStart, end: clip.timelineEnd, trackIndex: targetTrack, isVideo: true, excludingClipIds: [clip.id]) {
                    var restored = originalClip
                    restored.trackIndex = originalTrackIndex
                    overwriteAndInsert(incoming: restored, trackIndex: originalTrackIndex, isVideo: true)
                    didRevertPrimary = true
                } else {
                    overwriteAndInsert(incoming: clip, trackIndex: targetTrack, isVideo: true)
                }
            }

            if isLinkActive, let cId = companionId ?? findCompanionId(for: movedClip?.linkGroupId, isVideo: true) {
                for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
                    if let clipIdx = audioTracks[trackIdx].clips.firstIndex(where: { $0.id == cId && !$0.isEffectivelyLocked }) {
                        let originalAClip = audioTracks[trackIdx].clips.remove(at: clipIdx)
                        if didRevertPrimary {
                            overwriteAndInsert(incoming: originalAClip, trackIndex: trackIdx, isVideo: false)
                            break
                        }
                        var aClip = originalAClip
                        if let fStart = finalClipStart {
                            aClip.timelineStart = fStart
                        }
                        if let fOut = finalClipSourceOut {
                            let maxA = CMTimeGetSeconds(aClip.mediaItem.duration)
                            aClip.sourceOut = CMTime(seconds: min(maxA, CMTimeGetSeconds(fOut)), preferredTimescale: 600)
                        }
                        if hasLockedClipOverlap(start: aClip.timelineStart, end: aClip.timelineEnd, trackIndex: aClip.trackIndex, isVideo: false, excludingClipIds: [aClip.id]) {
                            overwriteAndInsert(incoming: originalAClip, trackIndex: trackIdx, isVideo: false)
                        } else {
                            overwriteAndInsert(incoming: aClip, trackIndex: aClip.trackIndex, isVideo: false)
                        }
                        break
                    }
                }
            }
        } else {
            for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
                if let clipIdx = audioTracks[trackIdx].clips.firstIndex(where: { $0.id == id && !$0.isEffectivelyLocked }) {
                    originalTrackIndex = trackIdx
                    movedClip = audioTracks[trackIdx].clips.remove(at: clipIdx)
                    break
                }
            }
            var didRevertPrimary = false
            var movedDelta: CMTime? = nil
            var movedATargetTrack = targetTrack
            if let originalClip = movedClip {
                var clip = originalClip
                ensureAudioTrack(id: targetTrack)
                clip.trackIndex = targetTrack
                if let newStart = newStartTime {
                    clip.timelineStart = max(.zero, newStart)
                }
                movedDelta = CMTimeSubtract(clip.timelineStart, originalClip.timelineStart)
                if hasLockedClipOverlap(start: clip.timelineStart, end: clip.timelineEnd, trackIndex: targetTrack, isVideo: false, excludingClipIds: [clip.id]) {
                    var restored = originalClip
                    restored.trackIndex = originalTrackIndex
                    movedATargetTrack = originalTrackIndex
                    overwriteAndInsert(incoming: restored, trackIndex: originalTrackIndex, isVideo: false)
                    didRevertPrimary = true
                } else {
                    overwriteAndInsert(incoming: clip, trackIndex: targetTrack, isVideo: false)
                }
            }

            if isLinkActive, let cId = companionId ?? findCompanionId(for: movedClip?.linkGroupId, isVideo: false) {
                for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
                    if let clipIdx = videoTracks[trackIdx].clips.firstIndex(where: { $0.id == cId && !$0.isEffectivelyLocked }) {
                        let originalVClip = videoTracks[trackIdx].clips.remove(at: clipIdx)
                        var vClip = originalVClip
                        if let delta = movedDelta {
                            vClip.timelineStart = max(.zero, CMTimeAdd(originalVClip.timelineStart, delta))
                        }
                        if didRevertPrimary || hasLockedClipOverlap(start: vClip.timelineStart, end: vClip.timelineEnd, trackIndex: vClip.trackIndex, isVideo: true, excludingClipIds: [vClip.id]) {
                            overwriteAndInsert(incoming: originalVClip, trackIndex: trackIdx, isVideo: true)
                            if !didRevertPrimary, let origA = movedClip {
                                // Revert primary audio clip too so linked V+A remain in sync
                                audioTracks[movedATargetTrack].clips.removeAll { $0.id == origA.id }
                                var restoredA = origA
                                restoredA.trackIndex = originalTrackIndex
                                overwriteAndInsert(incoming: restoredA, trackIndex: originalTrackIndex, isVideo: false)
                            }
                        } else {
                            overwriteAndInsert(incoming: vClip, trackIndex: vClip.trackIndex, isVideo: true)
                        }
                        break
                    }
                }
            }
        }
        commitTimelineChange()
    }

    /// Moves a batch of clips atomically (used for multi-selection drag / ⌘A drag),
    /// removing all moved clips before re-inserting so contiguous clips do not overwrite each other.
    public func commitMoveClips(_ moves: [(id: UUID, toTrack: Int, isVideo: Bool, newStartTime: CMTime)]) {
        guard !moves.isEmpty else { return }

        var extracted: [(originalTrack: Int, clip: TimelineClip, targetTrack: Int, isVideo: Bool, newStartTime: CMTime)] = []
        var seenIds: Set<UUID> = []

        for move in moves {
            guard seenIds.insert(move.id).inserted else { continue }
            if move.isVideo {
                for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
                    if let clipIdx = videoTracks[trackIdx].clips.firstIndex(where: { $0.id == move.id && !$0.isEffectivelyLocked }) {
                        let clip = videoTracks[trackIdx].clips.remove(at: clipIdx)
                        extracted.append((originalTrack: trackIdx, clip: clip, targetTrack: move.toTrack, isVideo: true, newStartTime: move.newStartTime))
                        break
                    }
                }
            } else {
                for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
                    if let clipIdx = audioTracks[trackIdx].clips.firstIndex(where: { $0.id == move.id && !$0.isEffectivelyLocked }) {
                        let clip = audioTracks[trackIdx].clips.remove(at: clipIdx)
                        extracted.append((originalTrack: trackIdx, clip: clip, targetTrack: move.toTrack, isVideo: false, newStartTime: move.newStartTime))
                        break
                    }
                }
            }
        }

        guard !extracted.isEmpty else { return }

        // Apply video clips first so cage locks can compute consistent audio companion adjustments if needed
        let ordered = extracted.sorted { a, b in
            if a.isVideo != b.isVideo { return a.isVideo && !b.isVideo }
            return CMTimeCompare(a.newStartTime, b.newStartTime) < 0
        }

        var videoAdjustmentsByLink: [UUID: (start: CMTime, sourceOut: CMTime)] = [:]
        var plannedPlacements: [(clip: TimelineClip, targetTrack: Int, isVideo: Bool)] = []
        var anyLockedConflict = false

        for entry in ordered {
            var candidate = entry.clip
            if entry.isVideo {
                ensureVideoTrack(id: entry.targetTrack)
                guard entry.targetTrack < videoTracks.count, !videoTracks[entry.targetTrack].isLocked else {
                    anyLockedConflict = true
                    break
                }
                candidate.trackIndex = entry.targetTrack
                candidate.timelineStart = max(.zero, entry.newStartTime)

                if isCageLockActive, !activeCageBoundaries().isEmpty {
                    let startSec = CMTimeGetSeconds(candidate.timelineStart)
                    if let targetCage = nearestCageStart(to: startSec) {
                        candidate.timelineStart = targetCage.startTime
                        candidate.cageIndex = targetCage.index
                    }
                    let cages = activeCageIntervals()
                    if candidate.priority == 4 {
                        if let sIdx = candidate.cageIndex ?? nearestCageStart(to: startSec)?.index {
                            updateTier4CageMetadata(&candidate, atCageIndex: sIdx, in: cages)
                        }
                    } else {
                        let alignedStartSec = CMTimeGetSeconds(candidate.timelineStart)
                        let curEndSec = alignedStartSec + CMTimeGetSeconds(candidate.duration)
                        let boundaries = activeCageBoundaries()
                        let alreadyOnBar = boundaries.contains(where: { abs($0 - curEndSec) < 0.015 })
                        if !alreadyOnBar {
                            let availSource = max(0.1, CMTimeGetSeconds(candidate.mediaItem.duration) - CMTimeGetSeconds(candidate.sourceIn))
                            let speedFactor = candidate.speed > 0 ? candidate.speed : 1.0
                            let maxTimelineDur = availSource / speedFactor
                            if let snappedEnd = snappedCageEnd(forStart: alignedStartSec, desiredEndSeconds: curEndSec, maxAvailableTimelineDuration: maxTimelineDur) {
                                let newTimelineDur = max(0.1, snappedEnd - alignedStartSec)
                                let newSourceOut = min(CMTimeGetSeconds(candidate.mediaItem.duration), CMTimeGetSeconds(candidate.sourceIn) + newTimelineDur * speedFactor)
                                candidate.sourceOut = CMTime(seconds: newSourceOut, preferredTimescale: 600)
                            }
                        }
                    }
                    if isLinkActive, let lId = candidate.linkGroupId {
                        videoAdjustmentsByLink[lId] = (candidate.timelineStart, candidate.sourceOut)
                    }
                }
                if hasLockedClipOverlap(start: candidate.timelineStart, end: candidate.timelineEnd, trackIndex: entry.targetTrack, isVideo: true, excludingClipIds: [candidate.id]) {
                    anyLockedConflict = true
                    break
                }
                plannedPlacements.append((clip: candidate, targetTrack: entry.targetTrack, isVideo: true))
            } else {
                ensureAudioTrack(id: entry.targetTrack)
                guard entry.targetTrack < audioTracks.count, !audioTracks[entry.targetTrack].isLocked else {
                    anyLockedConflict = true
                    break
                }
                candidate.trackIndex = entry.targetTrack
                candidate.timelineStart = max(.zero, entry.newStartTime)
                if let lId = candidate.linkGroupId, let adj = videoAdjustmentsByLink[lId] {
                    candidate.timelineStart = adj.start
                    let maxA = CMTimeGetSeconds(candidate.mediaItem.duration)
                    candidate.sourceOut = CMTime(seconds: min(maxA, CMTimeGetSeconds(adj.sourceOut)), preferredTimescale: 600)
                }
                if hasLockedClipOverlap(start: candidate.timelineStart, end: candidate.timelineEnd, trackIndex: entry.targetTrack, isVideo: false, excludingClipIds: [candidate.id]) {
                    anyLockedConflict = true
                    break
                }
                plannedPlacements.append((clip: candidate, targetTrack: entry.targetTrack, isVideo: false))
            }
        }

        if anyLockedConflict {
            for entry in ordered {
                var restored = entry.clip
                restored.trackIndex = entry.originalTrack
                overwriteAndInsert(incoming: restored, trackIndex: entry.originalTrack, isVideo: entry.isVideo)
            }
        } else {
            for item in plannedPlacements {
                overwriteAndInsert(incoming: item.clip, trackIndex: item.targetTrack, isVideo: item.isVideo)
            }
        }

        commitTimelineChange()
    }

    private func findCompanionId(for linkId: UUID?, isVideo: Bool) -> UUID? {
        guard let lId = linkId else { return nil }
        if isVideo {
            for track in audioTracks where !track.isLocked {
                if let clip = track.clips.first(where: { $0.linkGroupId == lId }) {
                    return clip.id
                }
            }
        } else {
            for track in videoTracks where !track.isLocked {
                if let clip = track.clips.first(where: { $0.linkGroupId == lId }) {
                    return clip.id
                }
            }
        }
        return nil
    }

    public func snap(
        startTime: CMTime,
        duration: CMTime,
        playhead: CMTime,
        thresholdSeconds: Double,
        draggedClip: TimelineClip? = nil,
        targetTrackIndex: Int? = nil,
        isVideo: Bool? = nil,
        excludingClipIds: Set<UUID> = []
    ) -> (snappedTime: CMTime, didSnap: Bool, snapPoint: CMTime?) {
        guard isSnappingActive else { return (startTime, false, nil) }

        var excludedIds = selectedClipIds.union(excludingClipIds)
        if let dId = draggedClip?.id {
            excludedIds.insert(dId)
        }

        let targetStartSec = CMTimeGetSeconds(startTime)
        let durSec = CMTimeGetSeconds(duration)
        let targetEndSec = targetStartSec + durSec

        var bestNewStart = targetStartSec
        var minDiff = thresholdSeconds
        var snappedRefPoint: Double? = nil

        var snapPoints: [Double] = [0.0]
        let playheadSec = CMTimeGetSeconds(playhead)
        if playheadSec >= 0 {
            snapPoints.append(playheadSec)
        }

        for track in videoTracks {
            for clip in track.clips where !excludedIds.contains(clip.id) {
                snapPoints.append(CMTimeGetSeconds(clip.timelineStart))
                snapPoints.append(CMTimeGetSeconds(clip.timelineEnd))
            }
        }
        for track in audioTracks {
            for clip in track.clips where !excludedIds.contains(clip.id) {
                snapPoints.append(CMTimeGetSeconds(clip.timelineStart))
                snapPoints.append(CMTimeGetSeconds(clip.timelineEnd))
            }
        }

        if isRhythmicGridVisible || isCageLockActive {
            for cage in activeCageIntervals() {
                snapPoints.append(cage.startSeconds)
                snapPoints.append(cage.endSeconds)
            }
        }

        for track in videoTracks {
            for clip in track.clips where !clip.markers.isEmpty && !excludedIds.contains(clip.id) {
                snapPoints.append(contentsOf: clip.visibleMarkersTimelineTimes())
            }
        }
        for track in audioTracks {
            for clip in track.clips where !clip.markers.isEmpty && !excludedIds.contains(clip.id) {
                snapPoints.append(contentsOf: clip.visibleMarkersTimelineTimes())
            }
        }

        for pt in snapPoints {
            let diffStart = abs(targetStartSec - pt)
            if diffStart < minDiff {
                minDiff = diffStart
                bestNewStart = pt
                snappedRefPoint = pt
            }

            let diffEnd = abs(targetEndSec - pt)
            if diffEnd < minDiff {
                minDiff = diffEnd
                bestNewStart = max(0.0, pt - durSec)
                snappedRefPoint = pt
            }
        }

        // Magnet beat-to-beat tra frammenti della stessa clip audio su tracce diverse (es. A2 vs A4)
        if isVideo == false,
           let dClip = draggedClip,
           let tTrack = targetTrackIndex,
           !dClip.beatMarkers.isEmpty {
            let dIn = CMTimeGetSeconds(dClip.sourceIn)
            let dOut = CMTimeGetSeconds(dClip.sourceOut)
            let dSpd = dClip.speed > 0 ? dClip.speed : 1.0
            let dragBeatOffsets = dClip.beatMarkers
                .filter { $0 >= dIn - 0.001 && $0 <= dOut + 0.001 }
                .map { ($0 - dIn) / dSpd }

            if !dragBeatOffsets.isEmpty {
                let dUrl = dClip.mediaItem.url.standardizedFileURL
                for track in audioTracks where track.id != tTrack {
                    for otherClip in track.clips {
                        guard otherClip.id != dClip.id,
                              !selectedClipIds.contains(otherClip.id),
                              !otherClip.beatMarkers.isEmpty else { continue }
                        let sameAudio = otherClip.mediaItem.id == dClip.mediaItem.id
                            || otherClip.mediaItem.url.standardizedFileURL == dUrl
                        guard sameAudio else { continue }

                        for otherBeatSec in otherClip.visibleBeatTimelineTimes() {
                            for offset in dragBeatOffsets {
                                let dragBeatSec = targetStartSec + offset
                                let diff = abs(dragBeatSec - otherBeatSec)
                                if diff < minDiff {
                                    minDiff = diff
                                    bestNewStart = max(0.0, otherBeatSec - offset)
                                    snappedRefPoint = otherBeatSec
                                }
                            }
                        }
                    }
                }
            }
        }

        if minDiff < thresholdSeconds, let refPt = snappedRefPoint {
            let snappedCM = CMTime(seconds: max(0.0, bestNewStart), preferredTimescale: 600)
            let refCM = CMTime(seconds: refPt, preferredTimescale: 600)
            return (snappedCM, true, refCM)
        }

        return (startTime, false, nil)
    }

    public func cleanEmptyTracks() {
        var newVideo: [TimelineTrack] = []
        var newVideoHeights: [Int: Double] = [:]
        for track in videoTracks where !track.clips.isEmpty {
            let oldId = track.id
            let newId = newVideo.count
            var t = track
            t.id = newId
            t.name = "V\(newId + 1)"
            for i in 0..<t.clips.count {
                t.clips[i].trackIndex = newId
            }
            if let h = videoTrackHeights[oldId] {
                newVideoHeights[newId] = h
            }
            newVideo.append(t)
        }
        if newVideo.isEmpty {
            newVideo = [TimelineTrack(id: 0, name: "V1", mediaType: .video)]
        }
        self.videoTracks = newVideo
        self.videoTrackHeights = newVideoHeights

        var newAudio: [TimelineTrack] = []
        var newAudioHeights: [Int: Double] = [:]
        for track in audioTracks where !track.clips.isEmpty {
            let oldId = track.id
            let newId = newAudio.count
            var t = track
            t.id = newId
            t.name = "A\(newId + 1)"
            for i in 0..<t.clips.count {
                t.clips[i].trackIndex = newId
            }
            if let h = audioTrackHeights[oldId] {
                newAudioHeights[newId] = h
            }
            newAudio.append(t)
        }
        if newAudio.isEmpty {
            newAudio = [TimelineTrack(id: 0, name: "A1", mediaType: .audio)]
        }
        self.audioTracks = newAudio
        self.audioTrackHeights = newAudioHeights

        onModelChanged?()
        DebugLogger.shared.log("Pulizia completata: rimaste \(videoTracks.count) tracce video e \(audioTracks.count) tracce audio.", level: .info)
    }

    /// Removes trailing temporary empty tracks created above the baseline counts during a drag gesture.
    public func trimEmptyTracksCreatedSince(videoCount: Int, audioCount: Int) {
        let minV = max(1, videoCount)
        while videoTracks.count > minV, let last = videoTracks.last, last.clips.isEmpty {
            videoTracks.removeLast()
        }
        let minA = max(1, audioCount)
        while audioTracks.count > minA, let last = audioTracks.last, last.clips.isEmpty {
            audioTracks.removeLast()
        }
    }

    public func setClipOrientation(id: UUID, orientation: ClipOrientation) {
        setClipOrientation(ids: [id], orientation: orientation)
    }

    @discardableResult
    public func setClipOrientation(ids: Set<UUID>, orientation: ClipOrientation) -> Int {
        guard !ids.isEmpty else { return 0 }
        let expanded = expandLinkedClipIds(ids)
        var updatedCount = 0
        for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
            for clipIdx in 0..<videoTracks[trackIdx].clips.count where expanded.contains(videoTracks[trackIdx].clips[clipIdx].id) {
                videoTracks[trackIdx].clips[clipIdx].orientation = orientation
                updatedCount += 1
            }
        }
        if updatedCount > 0 {
            onModelChanged?()
        }
        return updatedCount
    }

    @discardableResult
    public func duplicateClipsForOptionDrag(
        _ moves: [(id: UUID, toTrack: Int, isVideo: Bool, newStartTime: CMTime)]
    ) -> Bool {
        guard !moves.isEmpty else { return false }

        var sourceLookup: [UUID: TimelineClip] = [:]
        for t in videoTracks {
            for c in t.clips { sourceLookup[c.id] = c }
        }
        for t in audioTracks {
            for c in t.clips { sourceLookup[c.id] = c }
        }

        var remappedLinks: [UUID: UUID] = [:]
        var placements: [(clip: TimelineClip, toTrack: Int, isVideo: Bool)] = []
        var addedIds: Set<UUID> = []

        for move in moves {
            guard let src = sourceLookup[move.id] else { continue }
            if move.isVideo {
                ensureVideoTrack(id: move.toTrack)
                guard move.toTrack >= 0 && move.toTrack < videoTracks.count, !videoTracks[move.toTrack].isLocked else { continue }
            } else {
                ensureAudioTrack(id: move.toTrack)
                guard move.toTrack >= 0 && move.toTrack < audioTracks.count, !audioTracks[move.toTrack].isLocked else { continue }
            }

            let newLinkId: UUID? = src.linkGroupId.map { oldId in
                if let existing = remappedLinks[oldId] { return existing }
                let fresh = UUID()
                remappedLinks[oldId] = fresh
                return fresh
            }
            var dup = src.duplicated(withNewId: UUID(), linkGroupId: newLinkId)
            dup.timelineStart = max(.zero, move.newStartTime)
            dup.trackIndex = move.toTrack
            dup.isLocked = false
            dup.isApproved = false

            if hasLockedClipOverlap(start: dup.timelineStart, end: dup.timelineEnd, trackIndex: move.toTrack, isVideo: move.isVideo) {
                continue
            }
            placements.append((clip: dup, toTrack: move.toTrack, isVideo: move.isVideo))
        }

        guard !placements.isEmpty else { return false }
        for item in placements {
            overwriteAndInsert(incoming: item.clip, trackIndex: item.toTrack, isVideo: item.isVideo)
            addedIds.insert(item.clip.id)
        }
        selectedClipIds = addedIds
        commitTimelineChange()
        return true
    }

    @discardableResult
    public func duplicateClipsSequentiallyFromGrid(
        clipIds: [UUID],
        atSlot slot: Int,
        trackIndex: Int = 0
    ) -> Bool {
        let payloads = makeSegmentPayloads(for: clipIds)
        guard !payloads.isEmpty else { return false }
        let itemsById = Dictionary(
            videoTracks.flatMap(\.clips).map { ($0.id, $0.mediaItem) },
            uniquingKeysWith: { first, _ in first }
        )
        let resolved: [(payload: DraggedTimelineSegmentPayload, mediaItem: MediaItem)] = payloads.compactMap { p in
            guard let item = itemsById[p.sourceClipId] else { return nil }
            return (p, item)
        }
        return insertSegmentPayloadsSequentially(resolved, atSlot: slot, trackIndex: trackIndex)
    }

    @discardableResult
    public func duplicateClipIntoEmptyGridCage(
        clipId: UUID,
        toCageIndex targetCageIdx: Int,
        trackIndex: Int = 0
    ) -> Bool {
        let payloads = makeSegmentPayloads(for: [clipId])
        guard let p = payloads.first,
              let clip = videoTracks.flatMap(\.clips).first(where: { $0.id == clipId }) else { return false }
        return insertSegmentPayloadsIntoCages([(p, clip.mediaItem)], startingAtCageIndex: targetCageIdx, trackIndex: trackIndex)
    }

    // MARK: - Audio Volume & Fades (Inspector + Timeline Fade Handles)

    public func resolvedInspectorAudioClips(playhead: CMTime? = nil) -> [TimelineClip] {
        var result: [TimelineClip] = []
        var seen: Set<UUID> = []

        if !selectedClipIds.isEmpty {
            var linkedGroupIds: Set<UUID> = []
            for track in audioTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if seen.insert(clip.id).inserted {
                        result.append(clip)
                    }
                }
            }
            for track in videoTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if let lid = clip.linkGroupId {
                        linkedGroupIds.insert(lid)
                    }
                }
            }
            if !linkedGroupIds.isEmpty {
                for track in audioTracks {
                    for clip in track.clips where clip.linkGroupId != nil && linkedGroupIds.contains(clip.linkGroupId!) {
                        if seen.insert(clip.id).inserted {
                            result.append(clip)
                        }
                    }
                }
            }
            return result
        }

        if let ph = playhead {
            for track in audioTracks {
                for clip in track.clips where CMTimeCompare(ph, clip.timelineStart) >= 0 && CMTimeCompare(ph, clip.timelineEnd) < 0 {
                    if seen.insert(clip.id).inserted {
                        result.append(clip)
                    }
                }
            }
        }
        return result
    }

    @discardableResult
    public func setAudioProperties(
        clipIds: [UUID],
        volumeDb: Double? = nil,
        fadeInSeconds: Double? = nil,
        fadeOutSeconds: Double? = nil,
        notify: Bool = true
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count where idSet.contains(audioTracks[tIdx].clips[cIdx].id) {
                let dur = max(0.02, CMTimeGetSeconds(audioTracks[tIdx].clips[cIdx].duration))
                if let vol = volumeDb {
                    let clampedVol = max(-100.0, min(12.0, vol))
                    if abs(audioTracks[tIdx].clips[cIdx].volumeDb - clampedVol) > 0.001 {
                        audioTracks[tIdx].clips[cIdx].volumeDb = clampedVol
                        changed = true
                    }
                }
                if let fIn = fadeInSeconds {
                    let maxIn = max(0.0, dur - audioTracks[tIdx].clips[cIdx].fadeOutSeconds)
                    let clampedIn = max(0.0, min(maxIn, fIn))
                    if abs(audioTracks[tIdx].clips[cIdx].fadeInSeconds - clampedIn) > 0.001 {
                        audioTracks[tIdx].clips[cIdx].fadeInSeconds = clampedIn
                        changed = true
                    }
                }
                if let fOut = fadeOutSeconds {
                    let maxOut = max(0.0, dur - audioTracks[tIdx].clips[cIdx].fadeInSeconds)
                    let clampedOut = max(0.0, min(maxOut, fOut))
                    if abs(audioTracks[tIdx].clips[cIdx].fadeOutSeconds - clampedOut) > 0.001 {
                        audioTracks[tIdx].clips[cIdx].fadeOutSeconds = clampedOut
                        changed = true
                    }
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func setVideoFadeProperties(
        clipIds: [UUID],
        fadeInSeconds: Double? = nil,
        fadeOutSeconds: Double? = nil,
        notify: Bool = true
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                let dur = max(0.02, CMTimeGetSeconds(videoTracks[tIdx].clips[cIdx].duration))
                if let fIn = fadeInSeconds {
                    let maxIn = max(0.0, dur - videoTracks[tIdx].clips[cIdx].fadeOutSeconds)
                    let clampedIn = max(0.0, min(maxIn, fIn))
                    if abs(videoTracks[tIdx].clips[cIdx].fadeInSeconds - clampedIn) > 0.001 {
                        videoTracks[tIdx].clips[cIdx].fadeInSeconds = clampedIn
                        changed = true
                    }
                }
                if let fOut = fadeOutSeconds {
                    let maxOut = max(0.0, dur - videoTracks[tIdx].clips[cIdx].fadeInSeconds)
                    let clampedOut = max(0.0, min(maxOut, fOut))
                    if abs(videoTracks[tIdx].clips[cIdx].fadeOutSeconds - clampedOut) > 0.001 {
                        videoTracks[tIdx].clips[cIdx].fadeOutSeconds = clampedOut
                        changed = true
                    }
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func setVoiceIsolation(
        clipIds: [UUID],
        isEnabled: Bool? = nil,
        engine: VoiceIsolationEngineMode? = nil,
        intensity: Double? = nil,
        resetToDisabled: Bool = false,
        notify: Bool = true
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count where idSet.contains(audioTracks[tIdx].clips[cIdx].id) {
                let current = audioTracks[tIdx].clips[cIdx].voiceIsolation
                var next = resetToDisabled ? ClipVoiceIsolation.disabled : current
                if !resetToDisabled {
                    if let en = isEnabled {
                        next.isEnabled = en
                    }
                    if let eng = engine {
                        next.engine = eng
                    }
                    if let val = intensity {
                        next.intensity = val
                    }
                    next = next.clamped()
                }
                if next != current {
                    audioTracks[tIdx].clips[cIdx].voiceIsolation = next
                    changed = true
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    public func resolvedInspectorVideoClips(playhead: CMTime?) -> [TimelineClip] {
        var result: [TimelineClip] = []
        var seen: Set<UUID> = []

        if !selectedClipIds.isEmpty {
            var linkedGroupIds: Set<UUID> = []
            for track in videoTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if seen.insert(clip.id).inserted {
                        result.append(clip)
                    }
                }
            }
            for track in audioTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if let lid = clip.linkGroupId {
                        linkedGroupIds.insert(lid)
                    }
                }
            }
            if !linkedGroupIds.isEmpty {
                for track in videoTracks {
                    for clip in track.clips where clip.linkGroupId != nil && linkedGroupIds.contains(clip.linkGroupId!) {
                        if seen.insert(clip.id).inserted {
                            result.append(clip)
                        }
                    }
                }
            }
            return result
        }

        if let ph = playhead {
            for track in videoTracks.reversed() where track.isEnabled {
                for clip in track.clips where CMTimeCompare(ph, clip.timelineStart) >= 0 && CMTimeCompare(ph, clip.timelineEnd) < 0 {
                    if seen.insert(clip.id).inserted {
                        result.append(clip)
                    }
                }
            }
        }
        return result
    }

    @discardableResult
    public func setVideoColorProperties(
        clipIds: [UUID],
        exposureOffset: Double? = nil,
        shadows: Double? = nil,
        highlights: Double? = nil,
        wbTemp: Double? = nil,
        wbTint: Double? = nil,
        contrastLum: Double? = nil,
        contrastNorm: Double? = nil,
        hsvSaturation: Double? = nil,
        notify: Bool = true
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                if let exp = exposureOffset {
                    let clamped = max(-0.25, min(0.25, exp))
                    if abs(videoTracks[tIdx].clips[cIdx].exposureOffset - clamped) > 0.0001 {
                        videoTracks[tIdx].clips[cIdx].exposureOffset = clamped
                        changed = true
                    }
                }
                if let sh = shadows {
                    let clamped = max(-100.0, min(100.0, sh))
                    if abs(videoTracks[tIdx].clips[cIdx].shadows - clamped) > 0.05 {
                        videoTracks[tIdx].clips[cIdx].shadows = clamped
                        changed = true
                    }
                }
                if let hi = highlights {
                    let clamped = max(-100.0, min(100.0, hi))
                    if abs(videoTracks[tIdx].clips[cIdx].highlights - clamped) > 0.05 {
                        videoTracks[tIdx].clips[cIdx].highlights = clamped
                        changed = true
                    }
                }
                if let temp = wbTemp {
                    let clamped = max(-250.0, min(250.0, temp))
                    if abs(videoTracks[tIdx].clips[cIdx].wbTemp - clamped) > 0.05 {
                        videoTracks[tIdx].clips[cIdx].wbTemp = clamped
                        changed = true
                    }
                }
                if let tint = wbTint {
                    let clamped = max(-250.0, min(250.0, tint))
                    if abs(videoTracks[tIdx].clips[cIdx].wbTint - clamped) > 0.05 {
                        videoTracks[tIdx].clips[cIdx].wbTint = clamped
                        changed = true
                    }
                }
                if let conL = contrastLum {
                    let clamped = max(0.40, min(2.00, conL))
                    if abs(videoTracks[tIdx].clips[cIdx].contrastLum - clamped) > 0.0005 {
                        videoTracks[tIdx].clips[cIdx].contrastLum = clamped
                        changed = true
                    }
                }
                if let conN = contrastNorm {
                    let clamped = max(0.40, min(2.00, conN))
                    if abs(videoTracks[tIdx].clips[cIdx].contrastNorm - clamped) > 0.0005 {
                        videoTracks[tIdx].clips[cIdx].contrastNorm = clamped
                        changed = true
                    }
                }
                if let sat = hsvSaturation {
                    let clamped = max(0.0, min(5.0, sat))
                    if abs(videoTracks[tIdx].clips[cIdx].hsvSaturation - clamped) > 0.001 {
                        videoTracks[tIdx].clips[cIdx].hsvSaturation = clamped
                        changed = true
                    }
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func applyColorGradeClipboard(_ entry: ColorGradeClipboard.Entry, to clipIds: [UUID], notify: Bool = true) -> Bool {
        setVideoColorProperties(
            clipIds: clipIds,
            exposureOffset: entry.exposureOffset,
            shadows: entry.shadows,
            highlights: entry.highlights,
            wbTemp: entry.wbTemp,
            wbTint: entry.wbTint,
            contrastLum: entry.contrastLum,
            contrastNorm: entry.contrastNorm,
            hsvSaturation: entry.hsvSaturation,
            notify: notify
        )
    }

    /// Applica uno shift relativo (`delta`) sopra il grade di partenza (`baseGrades`) di ciascuna clip,
    /// preservando il bilanciamento relativo tra clip diverse (es. `0 / +1 / -1` + `Δ +1` → `+1 / +2 / 0`).
    @discardableResult
    public func applyColorGradeDelta(
        baseGrades: [UUID: ClipColorGrade],
        exposureDelta: Double = 0.0,
        shadowsDelta: Double = 0.0,
        highlightsDelta: Double = 0.0,
        wbTempDelta: Double = 0.0,
        wbTintDelta: Double = 0.0,
        contrastLumDelta: Double = 0.0,
        contrastNormDelta: Double = 0.0,
        hsvSatDelta: Double = 0.0,
        notify: Bool = true
    ) -> Bool {
        guard !baseGrades.isEmpty else { return false }
        var changed = false
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count {
                let id = videoTracks[tIdx].clips[cIdx].id
                guard let base = baseGrades[id] else { continue }
                let nextExp = max(-0.25, min(0.25, base.exposureOffset + exposureDelta))
                let nextSh = max(-100.0, min(100.0, base.shadows + shadowsDelta))
                let nextHi = max(-100.0, min(100.0, base.highlights + highlightsDelta))
                let nextTemp = max(-250.0, min(250.0, base.wbTemp + wbTempDelta))
                let nextTint = max(-250.0, min(250.0, base.wbTint + wbTintDelta))
                let nextConL = max(0.40, min(2.00, base.contrastLum + contrastLumDelta))
                let nextConN = max(0.40, min(2.00, base.contrastNorm + contrastNormDelta))
                let nextSat = max(0.0, min(5.0, base.hsvSaturation + hsvSatDelta))

                if abs(videoTracks[tIdx].clips[cIdx].exposureOffset - nextExp) > 0.0001 {
                    videoTracks[tIdx].clips[cIdx].exposureOffset = nextExp
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].shadows - nextSh) > 0.05 {
                    videoTracks[tIdx].clips[cIdx].shadows = nextSh
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].highlights - nextHi) > 0.05 {
                    videoTracks[tIdx].clips[cIdx].highlights = nextHi
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].wbTemp - nextTemp) > 0.05 {
                    videoTracks[tIdx].clips[cIdx].wbTemp = nextTemp
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].wbTint - nextTint) > 0.05 {
                    videoTracks[tIdx].clips[cIdx].wbTint = nextTint
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].contrastLum - nextConL) > 0.0005 {
                    videoTracks[tIdx].clips[cIdx].contrastLum = nextConL
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].contrastNorm - nextConN) > 0.0005 {
                    videoTracks[tIdx].clips[cIdx].contrastNorm = nextConN
                    changed = true
                }
                if abs(videoTracks[tIdx].clips[cIdx].hsvSaturation - nextSat) > 0.001 {
                    videoTracks[tIdx].clips[cIdx].hsvSaturation = nextSat
                    changed = true
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func setVideoTransform(
        clipIds: [UUID],
        slot: TimelineResolutionSlot,
        notify: Bool = true,
        _ mutate: (inout ClipTransform) -> Void
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                let current = resolvedTransform(for: videoTracks[tIdx].clips[cIdx], slot: slot)
                var updated = current
                mutate(&updated)
                updated.clampValues()
                if updated != current {
                    videoTracks[tIdx].clips[cIdx].setTransform(updated, for: slot)
                    changed = true
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func setVideoStabilization(
        clipIds: [UUID],
        notify: Bool = true,
        _ mutate: (inout ClipStabilization) -> Void
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                let current = videoTracks[tIdx].clips[cIdx].stabilization
                var updated = current
                mutate(&updated)
                updated = updated.clamped()
                if updated != current {
                    videoTracks[tIdx].clips[cIdx].stabilization = updated
                    changed = true
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func applyVideoTransform(
        _ transform: ClipTransform,
        to clipIds: [UUID],
        slot: TimelineResolutionSlot,
        notify: Bool = true
    ) -> Bool {
        var clamped = transform
        clamped.clampValues()
        return setVideoTransform(clipIds: clipIds, slot: slot, notify: notify) { t in
            t = clamped
        }
    }

    @discardableResult
    public func resetVideoTransform(
        clipIds: [UUID],
        slot: TimelineResolutionSlot,
        notify: Bool = true
    ) -> Bool {
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                switch slot {
                case .primary:
                    if !videoTracks[tIdx].clips[cIdx].transformPrimary.isIdentity {
                        videoTracks[tIdx].clips[cIdx].transformPrimary = .identity
                        changed = true
                    }
                case .secondary:
                    if videoTracks[tIdx].clips[cIdx].transformSecondary != nil {
                        videoTracks[tIdx].clips[cIdx].transformSecondary = nil
                        changed = true
                    }
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    @discardableResult
    public func copyVideoTransformBetweenSlots(
        clipIds: [UUID],
        from sourceSlot: TimelineResolutionSlot,
        to targetSlot: TimelineResolutionSlot,
        notify: Bool = true
    ) -> Bool {
        guard sourceSlot != targetSlot else { return false }
        let idSet = Set(clipIds)
        guard !idSet.isEmpty else { return false }
        var changed = false

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where idSet.contains(videoTracks[tIdx].clips[cIdx].id) {
                let src = resolvedTransform(for: videoTracks[tIdx].clips[cIdx], slot: sourceSlot)
                let dst = resolvedTransform(for: videoTracks[tIdx].clips[cIdx], slot: targetSlot)
                if src != dst {
                    videoTracks[tIdx].clips[cIdx].setTransform(src, for: targetSlot)
                    changed = true
                }
            }
        }
        if changed && notify {
            onModelChanged?()
        }
        return changed
    }

    // MARK: - Orphan Clips (File eliminati dal Media Pool)
    public func markOrphans(forMediaId id: UUID, url: URL? = nil) {
        var didMark = false
        for tIdx in 0..<videoTracks.count {
            for cIdx in 0..<videoTracks[tIdx].clips.count {
                if videoTracks[tIdx].clips[cIdx].mediaItem.id == id || (url != nil && videoTracks[tIdx].clips[cIdx].mediaItem.url == url) {
                    videoTracks[tIdx].clips[cIdx].isOrphan = true
                    videoTracks[tIdx].clips[cIdx].mediaItem.beatAnalysis = nil
                    didMark = true
                }
            }
        }
        for tIdx in 0..<audioTracks.count {
            for cIdx in 0..<audioTracks[tIdx].clips.count {
                if audioTracks[tIdx].clips[cIdx].mediaItem.id == id || (url != nil && audioTracks[tIdx].clips[cIdx].mediaItem.url == url) {
                    audioTracks[tIdx].clips[cIdx].isOrphan = true
                    audioTracks[tIdx].clips[cIdx].mediaItem.beatAnalysis = nil
                    didMark = true
                }
            }
        }
        if didMark {
            onModelChanged?()
            DebugLogger.shared.log("Clip orfane rilevate e contrassegnate in rosso ⚠️", level: .warning)
        }
    }

    // MARK: - Ripple & Normal Delete Engine (Eliminazione Clip)
    private func collectRemovalCandidatesAndIds(from ids: [UUID]) -> (candidates: [TimelineClip], expandedIds: Set<UUID>) {
        var candidateClips: [TimelineClip] = []
        for track in videoTracks where !track.isLocked {
            for clip in track.clips where ids.contains(clip.id) && !clip.isEffectivelyLocked {
                candidateClips.append(clip)
            }
        }
        for track in audioTracks where !track.isLocked {
            for clip in track.clips where ids.contains(clip.id) && !clip.isEffectivelyLocked {
                candidateClips.append(clip)
            }
        }
        var expandedIds = Set(candidateClips.map { $0.id })
        if isSelection {
            expandedIds = resolveSelectionCompanionClipIds(for: expandedIds)
        } else if isLinkActive {
            for targetClip in candidateClips {
                if let lId = targetClip.linkGroupId {
                    for track in videoTracks where !track.isLocked {
                        for c in track.clips where c.linkGroupId == lId && !c.isEffectivelyLocked { expandedIds.insert(c.id) }
                    }
                    for track in audioTracks where !track.isLocked {
                        for c in track.clips where c.linkGroupId == lId && !c.isEffectivelyLocked { expandedIds.insert(c.id) }
                    }
                }
            }
        }
        return (candidateClips, expandedIds)
    }

    public func removeClipsWithoutRipple(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let collected = collectRemovalCandidatesAndIds(from: ids)
        guard !collected.candidates.isEmpty else {
            DebugLogger.shared.log("Nessuna clip eliminabile: le clip o tracce selezionate sono bloccate 🔒", level: .warning)
            return
        }

        let idsToRemove = collected.expandedIds
        var removedCount = 0
        for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
            let before = videoTracks[trackIdx].clips.count
            videoTracks[trackIdx].clips.removeAll(where: { idsToRemove.contains($0.id) })
            removedCount += (before - videoTracks[trackIdx].clips.count)
        }
        for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
            let before = audioTracks[trackIdx].clips.count
            audioTracks[trackIdx].clips.removeAll(where: { idsToRemove.contains($0.id) })
            removedCount += (before - audioTracks[trackIdx].clips.count)
        }
        selectedClipIds.subtract(idsToRemove)

        if removedCount > 0 {
            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            DebugLogger.shared.log("Clip rimossa lasciando lo spazio (modalità con scarto).", level: .info)
        }
    }

    private func safeBackwardRippleDelta(
        after thresholdSec: Double,
        requestedDelta: Double,
        excludingClipIds: Set<UUID> = [],
        videoTrackIndices: [Int],
        audioTrackIndices: [Int]
    ) -> Double {
        var safeDelta = max(0.0, requestedDelta)
        guard safeDelta > 0.0005 else { return 0.0 }

        func inspectTrack(_ clips: [TimelineClip]) {
            let sorted = clips
                .filter { !excludingClipIds.contains($0.id) }
                .sorted { CMTimeGetSeconds($0.timelineStart) < CMTimeGetSeconds($1.timelineStart) }
            let downstream = sorted.filter { CMTimeGetSeconds($0.timelineStart) >= thresholdSec - 0.015 }
            guard !downstream.isEmpty else { return }
            if downstream.contains(where: { $0.isEffectivelyLocked }) {
                safeDelta = 0.0
                return
            }
            let upstream = sorted.filter { CMTimeGetSeconds($0.timelineStart) < thresholdSec - 0.015 }
            let barrierEnd = upstream.map { CMTimeGetSeconds($0.timelineEnd) }.max() ?? 0.0
            let firstDownStart = CMTimeGetSeconds(downstream[0].timelineStart)
            let maxTrackBack = max(0.0, firstDownStart - barrierEnd)
            safeDelta = min(safeDelta, maxTrackBack)
        }

        for idx in videoTrackIndices where idx >= 0 && idx < videoTracks.count && !videoTracks[idx].isLocked {
            inspectTrack(videoTracks[idx].clips)
        }
        for idx in audioTrackIndices where idx >= 0 && idx < audioTracks.count && !audioTracks[idx].isLocked {
            inspectTrack(audioTracks[idx].clips)
        }
        return safeDelta
    }

    public func removeClipsWithRipple(ids: [UUID]) {
        guard !ids.isEmpty else { return }

        var candidateClips = collectRemovalCandidatesAndIds(from: ids).candidates

        guard !candidateClips.isEmpty else {
            DebugLogger.shared.log("Nessuna clip eliminabile: le tracce selezionate sono bloccate 🔒", level: .warning)
            return
        }

        // Sort descending by timelineStart so we ripple from right to left
        candidateClips.sort(by: { CMTimeCompare($0.timelineStart, $1.timelineStart) > 0 })

        var didRipple = false

        for targetClip in candidateClips {
            let endSec = CMTimeGetSeconds(targetClip.timelineEnd)
            let durSec = CMTimeGetSeconds(targetClip.duration)
            guard durSec > 0.001 else { continue }

            var idsToRemove: Set<UUID> = [targetClip.id]
            if isSelection {
                idsToRemove = resolveSelectionCompanionClipIds(for: [targetClip.id])
            } else if isLinkActive, let lId = targetClip.linkGroupId {
                for track in videoTracks where !track.isLocked {
                    for c in track.clips where c.linkGroupId == lId && !c.isEffectivelyLocked { idsToRemove.insert(c.id) }
                }
                for track in audioTracks where !track.isLocked {
                    for c in track.clips where c.linkGroupId == lId && !c.isEffectivelyLocked { idsToRemove.insert(c.id) }
                }
            }

            var removedCount = 0
            var removedVideoTracks: Set<Int> = []
            var removedAudioTracks: Set<Int> = []
            for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
                let before = videoTracks[trackIdx].clips.count
                videoTracks[trackIdx].clips.removeAll(where: { idsToRemove.contains($0.id) })
                let delta = before - videoTracks[trackIdx].clips.count
                if delta > 0 {
                    removedCount += delta
                    removedVideoTracks.insert(trackIdx)
                }
            }
            for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
                let before = audioTracks[trackIdx].clips.count
                audioTracks[trackIdx].clips.removeAll(where: { idsToRemove.contains($0.id) })
                let delta = before - audioTracks[trackIdx].clips.count
                if delta > 0 {
                    removedCount += delta
                    removedAudioTracks.insert(trackIdx)
                }
            }
            selectedClipIds.subtract(idsToRemove)
            guard removedCount > 0 else { continue }

            if !isSelection {
                let touchesPrimarySpine = removedVideoTracks.contains(0) || removedAudioTracks.contains(0)
                let vIndices = touchesPrimarySpine
                    ? videoTracks.indices.filter { !videoTracks[$0].isLocked }
                    : Array(removedVideoTracks)
                let aIndices = touchesPrimarySpine
                    ? audioTracks.indices.filter { !audioTracks[$0].isLocked }
                    : Array(removedAudioTracks)

                let safeDelta = safeBackwardRippleDelta(
                    after: endSec,
                    requestedDelta: durSec,
                    excludingClipIds: [],
                    videoTrackIndices: vIndices,
                    audioTrackIndices: aIndices
                )
                if safeDelta > 0.0005 {
                    let threshold = endSec - 0.015
                    for trackIdx in vIndices where !videoTracks[trackIdx].isLocked {
                        for cIdx in 0..<videoTracks[trackIdx].clips.count {
                            let clip = videoTracks[trackIdx].clips[cIdx]
                            let clipStart = CMTimeGetSeconds(clip.timelineStart)
                            if !clip.isEffectivelyLocked && clipStart >= threshold {
                                videoTracks[trackIdx].clips[cIdx].timelineStart = CMTime(seconds: max(0.0, clipStart - safeDelta), preferredTimescale: 600)
                            }
                        }
                    }
                    for trackIdx in aIndices where !audioTracks[trackIdx].isLocked {
                        for cIdx in 0..<audioTracks[trackIdx].clips.count {
                            let clip = audioTracks[trackIdx].clips[cIdx]
                            let clipStart = CMTimeGetSeconds(clip.timelineStart)
                            if !clip.isEffectivelyLocked && clipStart >= threshold {
                                audioTracks[trackIdx].clips[cIdx].timelineStart = CMTime(seconds: max(0.0, clipStart - safeDelta), preferredTimescale: 600)
                            }
                        }
                    }
                }
            }

            didRipple = true
        }

        if didRipple {
            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            DebugLogger.shared.log("Eliminazione con scarto (Ripple Delete) completata: rimosso spazio vuoto.", level: .info)
        }
    }

    /// Garantisce che in Selezione tutte le clip su V1 e A1 restino sempre perfettamente contigue
    /// dalla posizione 0 senza buchi vuoti né sovrapposizioni dopo split, trim o ripple delete.
    public func repackSelectionContiguously() {
        guard isSelection else { return }

        if !videoTracks.isEmpty {
            let originalVideo = videoTracks[0].clips.sorted {
                let c = CMTimeCompare($0.timelineStart, $1.timelineStart)
                if c != 0 { return c < 0 }
                return CMTimeCompare($0.sourceIn, $1.sourceIn) < 0
            }

            var newStartByLink: [UUID: CMTime] = [:]
            var matchedAudioIndices: Set<Int> = []
            var newAudioStartByAudioIdx: [Int: CMTime] = [:]

            var cursor: CMTime = .zero
            var repackedVideo: [TimelineClip] = []
            repackedVideo.reserveCapacity(originalVideo.count)

            let existingAudio = audioTracks.first?.clips ?? []

            for var vClip in originalVideo {
                let oldStart = CMTimeGetSeconds(vClip.timelineStart)
                let oldEnd = CMTimeGetSeconds(vClip.timelineEnd)
                vClip.timelineStart = cursor
                vClip.trackIndex = 0
                repackedVideo.append(vClip)

                if let lid = vClip.linkGroupId {
                    newStartByLink[lid] = cursor
                }
                for (aIdx, aClip) in existingAudio.enumerated() where !matchedAudioIndices.contains(aIdx) {
                    if let lid = vClip.linkGroupId, aClip.linkGroupId == lid {
                        matchedAudioIndices.insert(aIdx)
                        newAudioStartByAudioIdx[aIdx] = cursor
                        break
                    }
                    let asSec = CMTimeGetSeconds(aClip.timelineStart)
                    let aeSec = CMTimeGetSeconds(aClip.timelineEnd)
                    if aClip.mediaItem.url == vClip.mediaItem.url && abs(asSec - oldStart) < 0.05 && abs(aeSec - oldEnd) < 0.05 {
                        matchedAudioIndices.insert(aIdx)
                        newAudioStartByAudioIdx[aIdx] = cursor
                        break
                    }
                }
                cursor = CMTimeAdd(cursor, vClip.duration)
            }
            videoTracks[0].clips = repackedVideo

            if !audioTracks.isEmpty {
                var repackedAudio: [TimelineClip] = []
                var tailCursor = cursor
                for (aIdx, var aClip) in existingAudio.enumerated() {
                    if let mappedStart = newAudioStartByAudioIdx[aIdx] {
                        aClip.timelineStart = mappedStart
                    } else if let lid = aClip.linkGroupId, let mappedStart = newStartByLink[lid] {
                        aClip.timelineStart = mappedStart
                    } else {
                        aClip.timelineStart = tailCursor
                        tailCursor = CMTimeAdd(tailCursor, aClip.duration)
                    }
                    aClip.trackIndex = 0
                    repackedAudio.append(aClip)
                }
                repackedAudio.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                audioTracks[0].clips = repackedAudio
            }
        }
    }

    public func removeClip(id: UUID) {
        removeClipsWithRipple(ids: [id])
    }

    public func removeSelectedClips() {
        removeClipsWithRipple(ids: Array(selectedClipIds))
    }

    public func removeSelectedClipsWithoutRipple() {
        removeClipsWithoutRipple(ids: Array(selectedClipIds))
    }

    // MARK: - Ripple Trim Engine (Modalità Senza Scarto + Link A/V)
    @discardableResult
    public func trimClipStart(at time: CMTime) -> CMTime? {
        var didTrim = false
        var targetVideoClipIds: Set<UUID> = []
        var targetAudioClipIds: Set<UUID> = []
        var targetTimelineStart: CMTime? = nil

        // 1. Identify clips spanning cut time
        // 1. Identify all clips spanning the cut time
        for track in videoTracks where !track.isLocked {
            for clip in track.clips where !clip.isEffectivelyLocked {
                let matches = selectedClipIds.contains(clip.id) || (selectedClipIds.isEmpty && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0)
                if matches && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0 {
                    targetVideoClipIds.insert(clip.id)
                    if targetTimelineStart == nil {
                        targetTimelineStart = clip.timelineStart
                    }
                    if isLinkActive, let lId = clip.linkGroupId {
                        for aTrack in audioTracks where !aTrack.isLocked {
                            for aClip in aTrack.clips where aClip.linkGroupId == lId && !aClip.isEffectivelyLocked {
                                targetAudioClipIds.insert(aClip.id)
                            }
                        }
                    }
                }
            }
        }

        for track in audioTracks where !track.isLocked {
            for clip in track.clips where !clip.isEffectivelyLocked {
                let matches = selectedClipIds.contains(clip.id) || (selectedClipIds.isEmpty && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0)
                if matches && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0 {
                    targetAudioClipIds.insert(clip.id)
                    if targetTimelineStart == nil {
                        targetTimelineStart = clip.timelineStart
                    }
                    if isLinkActive, let lId = clip.linkGroupId {
                        for vTrack in videoTracks where !vTrack.isLocked {
                            for vClip in vTrack.clips where vClip.linkGroupId == lId && !vClip.isEffectivelyLocked {
                                targetVideoClipIds.insert(vClip.id)
                            }
                        }
                    }
                }
            }
        }

        let useRipple = isRippleTrimMode || isSelection

        // 2. Perform Trim Start on Video
        var totalDeltaSec: Double = 0
        var minOrigEndSec: Double = .infinity
        for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
            for clipIdx in 0..<videoTracks[trackIdx].clips.count {
                let clip = videoTracks[trackIdx].clips[clipIdx]
                if targetVideoClipIds.contains(clip.id) {
                    minOrigEndSec = min(minOrigEndSec, CMTimeGetSeconds(clip.timelineEnd))
                    let delta = CMTimeSubtract(time, clip.timelineStart)
                    let deltaSec = CMTimeGetSeconds(delta)
                    totalDeltaSec = max(totalDeltaSec, deltaSec)
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let srcDelta = CMTime(seconds: deltaSec * spd, preferredTimescale: 600)
                    videoTracks[trackIdx].clips[clipIdx].sourceIn = CMTimeAdd(clip.sourceIn, srcDelta)
                    if !useRipple {
                        videoTracks[trackIdx].clips[clipIdx].timelineStart = time
                    }
                    didTrim = true
                }
            }
        }

        // 3. Perform Trim Start on Audio
        for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
            for clipIdx in 0..<audioTracks[trackIdx].clips.count {
                let clip = audioTracks[trackIdx].clips[clipIdx]
                if targetAudioClipIds.contains(clip.id) {
                    minOrigEndSec = min(minOrigEndSec, CMTimeGetSeconds(clip.timelineEnd))
                    let delta = CMTimeSubtract(time, clip.timelineStart)
                    let deltaSec = CMTimeGetSeconds(delta)
                    totalDeltaSec = max(totalDeltaSec, deltaSec)
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let srcDelta = CMTime(seconds: deltaSec * spd, preferredTimescale: 600)
                    audioTracks[trackIdx].clips[clipIdx].sourceIn = CMTimeAdd(clip.sourceIn, srcDelta)
                    if !useRipple {
                        audioTracks[trackIdx].clips[clipIdx].timelineStart = time
                    }
                    didTrim = true
                }
            }
        }

        // 4. Modalità senza scarto (T): Ripple downstream clips backward safely
        if useRipple && !isSelection && didTrim && totalDeltaSec > 0.001 {
            let rippleThreshold = minOrigEndSec.isFinite ? minOrigEndSec : CMTimeGetSeconds(time)
            let excluded = targetVideoClipIds.union(targetAudioClipIds)
            let safeDelta = safeBackwardRippleDelta(
                after: rippleThreshold,
                requestedDelta: totalDeltaSec,
                excludingClipIds: excluded,
                videoTrackIndices: videoTracks.indices.filter { !videoTracks[$0].isLocked },
                audioTrackIndices: audioTracks.indices.filter { !audioTracks[$0].isLocked }
            )
            if safeDelta > 0.0005 {
                let checkThreshold = rippleThreshold - 0.015
                func rippleTracks(_ tracks: inout [TimelineTrack]) {
                    for trackIdx in 0..<tracks.count where !tracks[trackIdx].isLocked {
                        for clipIdx in 0..<tracks[trackIdx].clips.count {
                            let clip = tracks[trackIdx].clips[clipIdx]
                            let startSec = CMTimeGetSeconds(clip.timelineStart)
                            if !clip.isEffectivelyLocked && startSec >= checkThreshold && !excluded.contains(clip.id) {
                                tracks[trackIdx].clips[clipIdx].timelineStart = CMTime(seconds: max(0.0, startSec - safeDelta), preferredTimescale: 600)
                            }
                        }
                    }
                }
                rippleTracks(&videoTracks)
                rippleTracks(&audioTracks)
            }
        }

        if didTrim {
            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            if useRipple {
                DebugLogger.shared.log("Trim Inizio Senza Scarto (Q) eseguito a \(String(format: "%.2f", CMTimeGetSeconds(time)))s (Ripple: \(String(format: "%.2f", totalDeltaSec))s)", level: .info)
                return targetTimelineStart
            } else {
                DebugLogger.shared.log("Trim Inizio Con Scarto (Q, modalità A) eseguito a \(String(format: "%.2f", CMTimeGetSeconds(time)))s", level: .info)
                return time
            }
        }
        return nil
    }

    @discardableResult
    public func trimClipEnd(at time: CMTime) -> Bool {
        var didTrim = false
        var targetVideoClipIds: Set<UUID> = []
        var targetAudioClipIds: Set<UUID> = []

        // 1. Identify clips spanning cut time
        for track in videoTracks where !track.isLocked {
            for clip in track.clips where !clip.isEffectivelyLocked {
                let matches = selectedClipIds.contains(clip.id) || (selectedClipIds.isEmpty && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0)
                if matches && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0 {
                    targetVideoClipIds.insert(clip.id)
                    if isLinkActive, let lId = clip.linkGroupId {
                        for aTrack in audioTracks where !aTrack.isLocked {
                            for aClip in aTrack.clips where aClip.linkGroupId == lId && !aClip.isEffectivelyLocked {
                                targetAudioClipIds.insert(aClip.id)
                            }
                        }
                    }
                }
            }
        }

        for track in audioTracks where !track.isLocked {
            for clip in track.clips where !clip.isEffectivelyLocked {
                let matches = selectedClipIds.contains(clip.id) || (selectedClipIds.isEmpty && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0)
                if matches && CMTimeCompare(time, clip.timelineStart) > 0 && CMTimeCompare(time, clip.timelineEnd) < 0 {
                    targetAudioClipIds.insert(clip.id)
                    if isLinkActive, let lId = clip.linkGroupId {
                        for vTrack in videoTracks where !vTrack.isLocked {
                            for vClip in vTrack.clips where vClip.linkGroupId == lId && !vClip.isEffectivelyLocked {
                                targetVideoClipIds.insert(vClip.id)
                            }
                        }
                    }
                }
            }
        }

        let useRipple = isRippleTrimMode || isSelection

        // 2. Perform Trim End and calculate cut amount (delta)
        var totalDeltaSec: Double = 0
        var minOrigEndSec: Double = .infinity
        for trackIdx in 0..<videoTracks.count where !videoTracks[trackIdx].isLocked {
            for clipIdx in 0..<videoTracks[trackIdx].clips.count {
                let clip = videoTracks[trackIdx].clips[clipIdx]
                if targetVideoClipIds.contains(clip.id) {
                    minOrigEndSec = min(minOrigEndSec, CMTimeGetSeconds(clip.timelineEnd))
                    let delta = CMTimeSubtract(clip.timelineEnd, time)
                    let deltaSec = CMTimeGetSeconds(delta)
                    totalDeltaSec = max(totalDeltaSec, deltaSec)
                    let remainingDur = CMTimeGetSeconds(CMTimeSubtract(time, clip.timelineStart))
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let srcDur = CMTime(seconds: max(0.05, remainingDur * spd), preferredTimescale: 600)
                    videoTracks[trackIdx].clips[clipIdx].sourceOut = CMTimeAdd(clip.sourceIn, srcDur)
                    didTrim = true
                }
            }
        }

        for trackIdx in 0..<audioTracks.count where !audioTracks[trackIdx].isLocked {
            for clipIdx in 0..<audioTracks[trackIdx].clips.count {
                let clip = audioTracks[trackIdx].clips[clipIdx]
                if targetAudioClipIds.contains(clip.id) {
                    minOrigEndSec = min(minOrigEndSec, CMTimeGetSeconds(clip.timelineEnd))
                    let delta = CMTimeSubtract(clip.timelineEnd, time)
                    let deltaSec = CMTimeGetSeconds(delta)
                    totalDeltaSec = max(totalDeltaSec, deltaSec)
                    let remainingDur = CMTimeGetSeconds(CMTimeSubtract(time, clip.timelineStart))
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let srcDur = CMTime(seconds: max(0.05, remainingDur * spd), preferredTimescale: 600)
                    audioTracks[trackIdx].clips[clipIdx].sourceOut = CMTimeAdd(clip.sourceIn, srcDur)
                    didTrim = true
                }
            }
        }

        // 3. Modalità senza scarto (T): Shift downstream timeline backward safely
        if useRipple && !isSelection && didTrim && totalDeltaSec > 0.001 {
            let rippleThreshold = minOrigEndSec.isFinite ? minOrigEndSec : CMTimeGetSeconds(time)
            let excluded = targetVideoClipIds.union(targetAudioClipIds)
            let safeDelta = safeBackwardRippleDelta(
                after: rippleThreshold,
                requestedDelta: totalDeltaSec,
                excludingClipIds: excluded,
                videoTrackIndices: videoTracks.indices.filter { !videoTracks[$0].isLocked },
                audioTrackIndices: audioTracks.indices.filter { !audioTracks[$0].isLocked }
            )
            if safeDelta > 0.0005 {
                let checkThreshold = rippleThreshold - 0.015
                func rippleTracks(_ tracks: inout [TimelineTrack]) {
                    for trackIdx in 0..<tracks.count where !tracks[trackIdx].isLocked {
                        for clipIdx in 0..<tracks[trackIdx].clips.count {
                            let clip = tracks[trackIdx].clips[clipIdx]
                            let startSec = CMTimeGetSeconds(clip.timelineStart)
                            if !clip.isEffectivelyLocked && startSec >= checkThreshold && !excluded.contains(clip.id) {
                                tracks[trackIdx].clips[clipIdx].timelineStart = CMTime(seconds: max(0.0, startSec - safeDelta), preferredTimescale: 600)
                            }
                        }
                    }
                }
                rippleTracks(&videoTracks)
                rippleTracks(&audioTracks)
            }
        }

        if didTrim {
            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            if useRipple {
                DebugLogger.shared.log("Trim Fine Senza Scarto (W) eseguito a \(String(format: "%.2f", CMTimeGetSeconds(time)))s (Ripple: \(String(format: "%.2f", totalDeltaSec))s)", level: .info)
            } else {
                DebugLogger.shared.log("Trim Fine Con Scarto (W, modalità A) eseguito a \(String(format: "%.2f", CMTimeGetSeconds(time)))s", level: .info)
            }
        }
        return didTrim
    }

    @discardableResult
    public func splitClip(at time: CMTime) -> Bool {
        var didSplit = false
        var selectedLinkGroupIds: Set<UUID> = []
        if isLinkActive && !selectedClipIds.isEmpty {
            for track in videoTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if let lid = clip.linkGroupId { selectedLinkGroupIds.insert(lid) }
                }
            }
            for track in audioTracks {
                for clip in track.clips where selectedClipIds.contains(clip.id) {
                    if let lid = clip.linkGroupId { selectedLinkGroupIds.insert(lid) }
                }
            }
        }

        var splitRightLinkMap: [UUID: UUID] = [:]
        let linkActive = isLinkActive
        let selectedIds = selectedClipIds

        func split(in tracks: inout [TimelineTrack]) {
            for trackIdx in 0..<tracks.count where !tracks[trackIdx].isLocked {
                var newClips: [TimelineClip] = []
                for clip in tracks[trackIdx].clips {
                    let shouldSplit: Bool
                    if selectedIds.isEmpty {
                        shouldSplit = true
                    } else if selectedIds.contains(clip.id) {
                        shouldSplit = true
                    } else if linkActive, let lId = clip.linkGroupId {
                        shouldSplit = selectedLinkGroupIds.contains(lId)
                    } else {
                        shouldSplit = false
                    }

                    if shouldSplit && !clip.isEffectivelyLocked && CMTimeCompare(clip.timelineStart, time) < 0 && CMTimeCompare(clip.timelineEnd, time) > 0 {
                        didSplit = true
                        let spd = clip.speed > 0 ? clip.speed : 1.0
                        let offsetSec = CMTimeGetSeconds(CMTimeSubtract(time, clip.timelineStart)) * spd
                        let sourceCutPoint = CMTimeAdd(clip.sourceIn, CMTime(seconds: offsetSec, preferredTimescale: 600))
                        let leftDurSec = max(0.0, CMTimeGetSeconds(CMTimeSubtract(time, clip.timelineStart)))
                        let rightDurSec = max(0.0, CMTimeGetSeconds(CMTimeSubtract(clip.timelineEnd, time)))
                        let newLinkId: UUID? = clip.linkGroupId.map { lId in
                            if let existing = splitRightLinkMap[lId] { return existing }
                            let created = UUID()
                            splitRightLinkMap[lId] = created
                            return created
                        }

                        let leftClip = TimelineClip(
                            id: UUID(),
                            mediaItem: clip.mediaItem,
                            sourceIn: clip.sourceIn,
                            sourceOut: sourceCutPoint,
                            timelineStart: clip.timelineStart,
                            trackIndex: clip.trackIndex,
                            mediaType: clip.mediaType,
                            orientation: clip.orientation,
                            linkGroupId: clip.linkGroupId,
                            isOrphan: clip.isOrphan,
                            speed: clip.speed,
                            beatMarkers: clip.beatMarkers,
                            beatBPM: clip.beatBPM,
                            markers: clip.markers,
                            priority: clip.priority,
                            isLocked: clip.isLocked,
                            isApproved: clip.isApproved,
                            isEnabled: clip.isEnabled,
                            selectionSourceIn: clip.selectionSourceIn,
                            selectionSourceOut: clip.selectionSourceOut,
                            colorTag: clip.colorTag,
                            volumeDb: clip.volumeDb,
                            fadeInSeconds: min(clip.fadeInSeconds, leftDurSec),
                            fadeOutSeconds: 0.0,
                            voiceIsolation: clip.voiceIsolation,
                            exposureOffset: clip.exposureOffset,
                            shadows: clip.shadows,
                            highlights: clip.highlights,
                            wbTemp: clip.wbTemp,
                            wbTint: clip.wbTint,
                            contrastLum: clip.contrastLum,
                            contrastNorm: clip.contrastNorm,
                            hsvSaturation: clip.hsvSaturation,
                            transformPrimary: clip.transformPrimary,
                            transformSecondary: clip.transformSecondary,
                            stabilization: clip.stabilization
                        )

                        let rightClip = TimelineClip(
                            id: UUID(),
                            mediaItem: clip.mediaItem,
                            sourceIn: sourceCutPoint,
                            sourceOut: clip.sourceOut,
                            timelineStart: time,
                            trackIndex: clip.trackIndex,
                            mediaType: clip.mediaType,
                            orientation: clip.orientation,
                            linkGroupId: newLinkId,
                            isOrphan: clip.isOrphan,
                            speed: clip.speed,
                            beatMarkers: clip.beatMarkers,
                            beatBPM: clip.beatBPM,
                            markers: clip.markers,
                            priority: clip.priority,
                            isLocked: clip.isLocked,
                            isApproved: clip.isApproved,
                            isEnabled: clip.isEnabled,
                            selectionSourceIn: clip.selectionSourceIn,
                            selectionSourceOut: clip.selectionSourceOut,
                            colorTag: clip.colorTag,
                            volumeDb: clip.volumeDb,
                            fadeInSeconds: 0.0,
                            fadeOutSeconds: min(clip.fadeOutSeconds, rightDurSec),
                            voiceIsolation: clip.voiceIsolation,
                            exposureOffset: clip.exposureOffset,
                            shadows: clip.shadows,
                            highlights: clip.highlights,
                            wbTemp: clip.wbTemp,
                            wbTint: clip.wbTint,
                            contrastLum: clip.contrastLum,
                            contrastNorm: clip.contrastNorm,
                            hsvSaturation: clip.hsvSaturation,
                            transformPrimary: clip.transformPrimary,
                            transformSecondary: clip.transformSecondary,
                            stabilization: clip.stabilization
                        )

                        newClips.append(leftClip)
                        newClips.append(rightClip)
                    } else {
                        newClips.append(clip)
                    }
                }
                tracks[trackIdx].clips = newClips
            }
        }

        split(in: &videoTracks)
        split(in: &audioTracks)
        if didSplit {
            commitTimelineChange()
            DebugLogger.shared.log("Spezza (S) eseguito a \(String(format: "%.2f", CMTimeGetSeconds(time)))s", level: .info)
        }
        return didSplit
    }

    // MARK: - Close Gaps Between Selected Clips (Cmd + Option + W)
    @discardableResult
    public func closeGapsBetweenSelectedClips() -> Bool {
        guard !selectedClipIds.isEmpty else { return false }

        var didClose = false
        var shiftedIds: Set<UUID> = []

        func closeGaps(in tracks: inout [TimelineTrack], isVideo: Bool) {
            for trackIdx in 0..<tracks.count where !tracks[trackIdx].isLocked {
                tracks[trackIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                var clips = tracks[trackIdx].clips
                guard clips.count > 1 else { continue }

                let selectedIndices = clips.indices.filter { selectedClipIds.contains(clips[$0].id) }.sorted()
                guard selectedIndices.count >= 2 else { continue }

                for i in 1..<selectedIndices.count {
                    let prevIdx = selectedIndices[i - 1]
                    let currIdx = selectedIndices[i]

                    let prevEndSec = CMTimeGetSeconds(clips[prevIdx].timelineEnd)
                    let currStartSec = CMTimeGetSeconds(clips[currIdx].timelineStart)
                    let interveningMaxEnd = clips[(prevIdx + 1)..<currIdx]
                        .map { CMTimeGetSeconds($0.timelineEnd) }
                        .max() ?? prevEndSec
                    let barrierEnd = max(prevEndSec, interveningMaxEnd)

                    if currStartSec > barrierEnd + 0.005 {
                        let gapSec = currStartSec - barrierEnd
                        var hitLocked = false
                        for k in currIdx..<clips.count where clips[k].isEffectivelyLocked {
                            hitLocked = true
                            break
                        }
                        guard !hitLocked else { continue }

                        didClose = true
                        for k in currIdx..<clips.count {
                            guard shiftedIds.insert(clips[k].id).inserted else { continue }
                            let oldStart = CMTimeGetSeconds(clips[k].timelineStart)
                            let newStart = max(barrierEnd, oldStart - gapSec)
                            clips[k].timelineStart = CMTime(seconds: newStart, preferredTimescale: 600)

                            if isLinkActive, let lId = clips[k].linkGroupId {
                                if isVideo {
                                    shiftLinkedAudioClips(linkGroupId: lId, bySeconds: gapSec, shiftedIds: &shiftedIds)
                                } else {
                                    shiftLinkedVideoClips(linkGroupId: lId, bySeconds: gapSec, shiftedIds: &shiftedIds)
                                }
                            }
                        }
                    }
                }
                tracks[trackIdx].clips = clips
            }
        }

        closeGaps(in: &videoTracks, isVideo: true)
        closeGaps(in: &audioTracks, isVideo: false)

        if didClose {
            commitTimelineChange()
            DebugLogger.shared.log("Svuotamento spazi tra le clip completato (⌥⌘W)", level: .info)
        }
        return didClose
    }

    private func shiftLinkedAudioClips(linkGroupId: UUID, bySeconds deltaSec: Double, shiftedIds: inout Set<UUID>) {
        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count {
                let c = audioTracks[tIdx].clips[cIdx]
                if c.linkGroupId == linkGroupId && !c.isEffectivelyLocked && shiftedIds.insert(c.id).inserted {
                    let oldStart = CMTimeGetSeconds(c.timelineStart)
                    let newStart = max(0, oldStart - deltaSec)
                    audioTracks[tIdx].clips[cIdx].timelineStart = CMTime(seconds: newStart, preferredTimescale: 600)
                }
            }
        }
    }

    private func shiftLinkedVideoClips(linkGroupId: UUID, bySeconds deltaSec: Double, shiftedIds: inout Set<UUID>) {
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count {
                let c = videoTracks[tIdx].clips[cIdx]
                if c.linkGroupId == linkGroupId && !c.isEffectivelyLocked && shiftedIds.insert(c.id).inserted {
                    let oldStart = CMTimeGetSeconds(c.timelineStart)
                    let newStart = max(0, oldStart - deltaSec)
                    videoTracks[tIdx].clips[cIdx].timelineStart = CMTime(seconds: newStart, preferredTimescale: 600)
                }
            }
        }
    }

    public func markOrphans(forMediaId mediaId: UUID) {
        var changed = false
        for t in 0..<videoTracks.count {
            for c in 0..<videoTracks[t].clips.count {
                if videoTracks[t].clips[c].mediaItem.id == mediaId {
                    videoTracks[t].clips[c].isOrphan = true
                    videoTracks[t].clips[c].mediaItem.beatAnalysis = nil
                    changed = true
                }
            }
        }
        for t in 0..<audioTracks.count {
            for c in 0..<audioTracks[t].clips.count {
                if audioTracks[t].clips[c].mediaItem.id == mediaId {
                    audioTracks[t].clips[c].isOrphan = true
                    audioTracks[t].clips[c].mediaItem.beatAnalysis = nil
                    changed = true
                }
            }
        }
        if changed {
            onModelChanged?()
        }
    }

    // MARK: - Edge Trim Gesture (In-Place / Ripple)
    @discardableResult
    public func trimClipEdge(
        clipId: UUID,
        isStart: Bool,
        deltaSeconds: Double,
        isVideo: Bool
    ) -> Bool {
        var targetClip: TimelineClip?
        var linkId: UUID?
        let pairedIds: Set<UUID> = isSelection ? resolveSelectionCompanionClipIds(for: [clipId]) : [clipId]

        if isVideo {
            for track in videoTracks {
                if let c = track.clips.first(where: { $0.id == clipId }) {
                    targetClip = c
                    linkId = isLinkActive ? c.linkGroupId : nil
                    break
                }
            }
        } else {
            for track in audioTracks {
                if let c = track.clips.first(where: { $0.id == clipId }) {
                    targetClip = c
                    linkId = isLinkActive ? c.linkGroupId : nil
                    break
                }
            }
        }

        guard let clip = targetClip, !clip.isEffectivelyLocked else { return false }

        let targetBounds = sourceBounds(for: clip)
        let curInSec = CMTimeGetSeconds(clip.sourceIn)
        let curOutSec = CMTimeGetSeconds(clip.sourceOut)
        let curStartSec = CMTimeGetSeconds(clip.timelineStart)
        let curEndSec = CMTimeGetSeconds(clip.timelineEnd)
        let useRipple = isRippleTrimMode || isSelection

        if !useRipple {
            // Modalità A (Con Scarto / Non-Ripple): sposta solo il bordo della clip arrestandosi contro qualsiasi clip adiacente senza mai sovrascriverla
            let spd = clip.speed > 0 ? clip.speed : 1.0
            func isMatched(_ c: TimelineClip) -> Bool {
                pairedIds.contains(c.id) || (linkId != nil && c.linkGroupId == linkId!)
            }

            if isStart {
                let minTargetIn = min(curInSec, targetBounds.minSec)
                var minTimelineDelta = -min(curStartSec, max(0.0, curInSec - minTargetIn) / spd)
                var maxTimelineDelta = max(0.0, (curOutSec - curInSec) / spd - 0.1)

                func constrainLeft(tracks: [TimelineTrack]) {
                    for tr in tracks where !tr.isLocked {
                        for c in tr.clips where isMatched(c) {
                            let cs = CMTimeGetSeconds(c.timelineStart)
                            let cSpd = c.speed > 0 ? c.speed : 1.0
                            let cb = sourceBounds(for: c)
                            let cMinIn = min(CMTimeGetSeconds(c.sourceIn), cb.minSec)
                            let prevNeighborEnd = tr.clips
                                .filter { !isMatched($0) && CMTimeGetSeconds($0.timelineEnd) <= cs + 0.005 }
                                .map { CMTimeGetSeconds($0.timelineEnd) }
                                .max() ?? 0.0
                            minTimelineDelta = max(minTimelineDelta, -(cs - prevNeighborEnd))
                            minTimelineDelta = max(minTimelineDelta, -max(0.0, (CMTimeGetSeconds(c.sourceIn) - cMinIn) / cSpd))
                            maxTimelineDelta = min(maxTimelineDelta, max(0.0, (CMTimeGetSeconds(c.sourceOut) - CMTimeGetSeconds(c.sourceIn)) / cSpd - 0.1))
                        }
                    }
                }
                constrainLeft(tracks: videoTracks)
                constrainLeft(tracks: audioTracks)

                let appliedDelta = max(minTimelineDelta, min(maxTimelineDelta, deltaSeconds))
                guard abs(appliedDelta) > 0.001 else { return false }

                func applyNonRippleStart(to trackList: inout [TimelineTrack]) {
                    for tIdx in 0..<trackList.count where !trackList[tIdx].isLocked {
                        for cIdx in 0..<trackList[tIdx].clips.count {
                            let c = trackList[tIdx].clips[cIdx]
                            if isMatched(c) {
                                let cSpd = c.speed > 0 ? c.speed : 1.0
                                let cb = sourceBounds(for: c)
                                let cMinIn = min(CMTimeGetSeconds(c.sourceIn), cb.minSec)
                                let newStart = max(0.0, CMTimeGetSeconds(c.timelineStart) + appliedDelta)
                                let newIn = max(cMinIn, min(CMTimeGetSeconds(c.sourceOut) - 0.1, CMTimeGetSeconds(c.sourceIn) + appliedDelta * cSpd))
                                trackList[tIdx].clips[cIdx].timelineStart = CMTime(seconds: newStart, preferredTimescale: 600)
                                trackList[tIdx].clips[cIdx].sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
                            }
                        }
                    }
                }
                applyNonRippleStart(to: &videoTracks)
                applyNonRippleStart(to: &audioTracks)
            } else {
                let maxTargetOut = max(curOutSec, targetBounds.maxSec)
                var minTimelineDelta = -max(0.0, (curOutSec - curInSec) / spd - 0.1)
                var maxTimelineDelta = max(0.0, (maxTargetOut - curOutSec) / spd)

                func constrainRight(tracks: [TimelineTrack]) {
                    for tr in tracks where !tr.isLocked {
                        for c in tr.clips where isMatched(c) {
                            let ce = CMTimeGetSeconds(c.timelineEnd)
                            let cSpd = c.speed > 0 ? c.speed : 1.0
                            let cb = sourceBounds(for: c)
                            let cMaxOut = max(CMTimeGetSeconds(c.sourceOut), cb.maxSec)
                            let nextNeighborStart = tr.clips
                                .filter { !isMatched($0) && CMTimeGetSeconds($0.timelineStart) >= ce - 0.005 }
                                .map { CMTimeGetSeconds($0.timelineStart) }
                                .min()
                            if let ns = nextNeighborStart {
                                maxTimelineDelta = min(maxTimelineDelta, max(0.0, ns - ce))
                            }
                            let cMaxMedia = max(0.0, (cMaxOut - CMTimeGetSeconds(c.sourceOut)) / cSpd)
                            maxTimelineDelta = min(maxTimelineDelta, cMaxMedia)
                            minTimelineDelta = max(minTimelineDelta, -max(0.0, (CMTimeGetSeconds(c.sourceOut) - CMTimeGetSeconds(c.sourceIn)) / cSpd - 0.1))
                        }
                    }
                }
                constrainRight(tracks: videoTracks)
                constrainRight(tracks: audioTracks)

                let appliedDelta = max(minTimelineDelta, min(maxTimelineDelta, deltaSeconds))
                guard abs(appliedDelta) > 0.001 else { return false }

                func applyNonRippleEnd(to trackList: inout [TimelineTrack]) {
                    for tIdx in 0..<trackList.count where !trackList[tIdx].isLocked {
                        for cIdx in 0..<trackList[tIdx].clips.count {
                            let c = trackList[tIdx].clips[cIdx]
                            if isMatched(c) {
                                let cSpd = c.speed > 0 ? c.speed : 1.0
                                let cb = sourceBounds(for: c)
                                let cMaxOut = max(CMTimeGetSeconds(c.sourceOut), cb.maxSec)
                                let newOut = min(cMaxOut, max(CMTimeGetSeconds(c.sourceIn) + 0.1, CMTimeGetSeconds(c.sourceOut) + appliedDelta * cSpd))
                                trackList[tIdx].clips[cIdx].sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
                            }
                        }
                    }
                }
                applyNonRippleEnd(to: &videoTracks)
                applyNonRippleEnd(to: &audioTracks)
            }

            commitTimelineChange()
            return true
        }

        func resolveMatchedAllIds() -> Set<UUID> {
            var set = pairedIds
            if let lId = linkId {
                for tr in videoTracks {
                    for c in tr.clips where c.linkGroupId == lId { set.insert(c.id) }
                }
                for tr in audioTracks {
                    for c in tr.clips where c.linkGroupId == lId { set.insert(c.id) }
                }
            }
            return set
        }
        let matchedAllIds = resolveMatchedAllIds()

        func rippleBlockedByLockedDownstream(durationDelta: Double) -> Bool {
            func trackHasBlockingLock(tracks: [TimelineTrack]) -> Bool {
                for tr in tracks where !tr.isLocked {
                    let sortedDownstream = tr.clips
                        .filter { !matchedAllIds.contains($0.id) && CMTimeGetSeconds($0.timelineStart) >= curEndSec - 0.01 }
                        .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                    guard let firstLocked = sortedDownstream.first(where: { $0.isEffectivelyLocked }) else { continue }
                    if durationDelta > 0 {
                        let lockedStart = CMTimeGetSeconds(firstLocked.timelineStart)
                        let unlockedDur = sortedDownstream
                            .prefix(while: { !$0.isEffectivelyLocked })
                            .reduce(0.0) { $0 + CMTimeGetSeconds($1.duration) }
                        if curEndSec + durationDelta + unlockedDur > lockedStart + 0.005 {
                            return true
                        }
                    } else {
                        return true
                    }
                }
                return false
            }
            if trackHasBlockingLock(tracks: videoTracks) || trackHasBlockingLock(tracks: audioTracks) {
                return true
            }
            if durationDelta < 0 && !isSelection {
                let maxSafeBack = safeBackwardRippleDelta(
                    after: curEndSec,
                    requestedDelta: -durationDelta,
                    excludingClipIds: matchedAllIds,
                    videoTrackIndices: videoTracks.indices.filter { !videoTracks[$0].isLocked },
                    audioTrackIndices: audioTracks.indices.filter { !audioTracks[$0].isLocked }
                )
                if -durationDelta > maxSafeBack + 0.001 {
                    return true
                }
            }
            return false
        }

        if isStart {
            // Clamp uniforme tra clip primaria e tutte le clip collegate/paired per evitare derive A/V o mini-vuoti
            var minTimelineDelta = -max(0.0, (curInSec - min(curInSec, targetBounds.minSec)) / (clip.speed > 0 ? clip.speed : 1.0))
            var maxTimelineDelta = max(0.0, (curOutSec - curInSec) / (clip.speed > 0 ? clip.speed : 1.0) - 0.1)

            func clampStartMatched(tracks: [TimelineTrack]) {
                for tr in tracks where !tr.isLocked {
                    for c in tr.clips where pairedIds.contains(c.id) || (linkId != nil && c.linkGroupId == linkId!) {
                        let cSpd = c.speed > 0 ? c.speed : 1.0
                        let cb = sourceBounds(for: c)
                        let cMinIn = min(CMTimeGetSeconds(c.sourceIn), cb.minSec)
                        minTimelineDelta = max(minTimelineDelta, -max(0.0, (CMTimeGetSeconds(c.sourceIn) - cMinIn) / cSpd))
                        maxTimelineDelta = min(maxTimelineDelta, max(0.0, (CMTimeGetSeconds(c.sourceOut) - CMTimeGetSeconds(c.sourceIn)) / cSpd - 0.1))
                    }
                }
            }
            clampStartMatched(tracks: videoTracks)
            clampStartMatched(tracks: audioTracks)

            let appliedDelta = max(minTimelineDelta, min(maxTimelineDelta, deltaSeconds))
            let spd = clip.speed > 0 ? clip.speed : 1.0
            let minIn: Double = min(curInSec, targetBounds.minSec)
            let maxIn: Double = max(minIn, curOutSec - 0.1 * spd)
            let proposedIn = max(minIn, min(maxIn, curInSec + appliedDelta * spd))
            let proposedInTime = CMTime(seconds: proposedIn, preferredTimescale: 600)
            guard CMTimeCompare(proposedInTime, clip.sourceIn) != 0 else { return false }

            var previewClip = clip
            previewClip.sourceIn = proposedInTime
            let exactDelta = CMTimeSubtract(previewClip.timelineEnd, clip.timelineEnd)
            let durationDelta = CMTimeGetSeconds(exactDelta)
            guard abs(durationDelta) > 0.0001 else { return false }
            if rippleBlockedByLockedDownstream(durationDelta: durationDelta) { return false }

            func applyStartTrim(to trackList: inout [TimelineTrack], matchIds: Set<UUID>, matchLinkId: UUID?) {
                for tIdx in 0..<trackList.count where !trackList[tIdx].isLocked {
                    for cIdx in 0..<trackList[tIdx].clips.count {
                        let c = trackList[tIdx].clips[cIdx]
                        let isThisClip = matchIds.contains(c.id) || (matchLinkId != nil && c.linkGroupId == matchLinkId!)
                        if isThisClip {
                            if c.id == clip.id {
                                trackList[tIdx].clips[cIdx].sourceIn = proposedInTime
                            } else {
                                let cSpd = c.speed > 0 ? c.speed : 1.0
                                let cb = sourceBounds(for: c)
                                let cMinIn = min(CMTimeGetSeconds(c.sourceIn), cb.minSec)
                                let cNewIn = max(cMinIn, min(CMTimeGetSeconds(c.sourceOut) - 0.1 * cSpd, CMTimeGetSeconds(c.sourceIn) - durationDelta * cSpd))
                                trackList[tIdx].clips[cIdx].sourceIn = CMTime(seconds: cNewIn, preferredTimescale: 600)
                            }
                        } else if !c.isEffectivelyLocked && CMTimeGetSeconds(c.timelineStart) >= curEndSec - 0.005 {
                            trackList[tIdx].clips[cIdx].timelineStart = max(.zero, CMTimeAdd(c.timelineStart, exactDelta))
                        }
                    }
                }
            }

            applyStartTrim(to: &videoTracks, matchIds: pairedIds, matchLinkId: linkId)
            applyStartTrim(to: &audioTracks, matchIds: pairedIds, matchLinkId: linkId)

        } else {
            let spd = clip.speed > 0 ? clip.speed : 1.0
            let minDur: Double = 0.1
            let maxTargetOut = max(curOutSec, targetBounds.maxSec)
            let maxDur: Double = max(minDur, (maxTargetOut - curInSec) / spd)
            let curDur = (curOutSec - curInSec) / spd

            var minTimelineDelta = -max(0.0, curDur - minDur)
            var maxTimelineDelta = max(0.0, maxDur - curDur)

            func clampEndMatched(tracks: [TimelineTrack]) {
                for tr in tracks where !tr.isLocked {
                    for c in tr.clips where pairedIds.contains(c.id) || (linkId != nil && c.linkGroupId == linkId!) {
                        let cSpd = c.speed > 0 ? c.speed : 1.0
                        let cb = sourceBounds(for: c)
                        let cMaxOut = max(CMTimeGetSeconds(c.sourceOut), cb.maxSec)
                        minTimelineDelta = max(minTimelineDelta, -max(0.0, (CMTimeGetSeconds(c.sourceOut) - CMTimeGetSeconds(c.sourceIn)) / cSpd - minDur))
                        maxTimelineDelta = min(maxTimelineDelta, max(0.0, (cMaxOut - CMTimeGetSeconds(c.sourceOut)) / cSpd))
                    }
                }
            }
            clampEndMatched(tracks: videoTracks)
            clampEndMatched(tracks: audioTracks)

            let appliedDelta = max(minTimelineDelta, min(maxTimelineDelta, deltaSeconds))
            let proposedDur = max(minDur, min(maxDur, curDur + appliedDelta))
            let proposedOutSec = min(maxTargetOut, max(curInSec + minDur * spd, curInSec + proposedDur * spd))
            let proposedOutTime = CMTime(seconds: proposedOutSec, preferredTimescale: 600)
            guard CMTimeCompare(proposedOutTime, clip.sourceOut) != 0 else { return false }

            var previewClip = clip
            previewClip.sourceOut = proposedOutTime
            let exactDelta = CMTimeSubtract(previewClip.timelineEnd, clip.timelineEnd)
            let durationDelta = CMTimeGetSeconds(exactDelta)
            guard abs(durationDelta) > 0.0001 else { return false }
            if rippleBlockedByLockedDownstream(durationDelta: durationDelta) { return false }

            func applyEndTrim(to trackList: inout [TimelineTrack], matchIds: Set<UUID>, matchLinkId: UUID?) {
                for tIdx in 0..<trackList.count where !trackList[tIdx].isLocked {
                    for cIdx in 0..<trackList[tIdx].clips.count {
                        let c = trackList[tIdx].clips[cIdx]
                        let isThisClip = matchIds.contains(c.id) || (matchLinkId != nil && c.linkGroupId == matchLinkId!)
                        if isThisClip {
                            if c.id == clip.id {
                                trackList[tIdx].clips[cIdx].sourceOut = proposedOutTime
                            } else {
                                let cSpd = c.speed > 0 ? c.speed : 1.0
                                let cIn = CMTimeGetSeconds(c.sourceIn)
                                let cb = sourceBounds(for: c)
                                let cMaxOut = max(CMTimeGetSeconds(c.sourceOut), cb.maxSec)
                                let targetDur = (CMTimeGetSeconds(c.sourceOut) - cIn) / cSpd + durationDelta
                                let cNewOut = min(cMaxOut, max(cIn + 0.1 * cSpd, cIn + targetDur * cSpd))
                                trackList[tIdx].clips[cIdx].sourceOut = CMTime(seconds: cNewOut, preferredTimescale: 600)
                            }
                        } else if !c.isEffectivelyLocked && CMTimeGetSeconds(c.timelineStart) >= curEndSec - 0.005 {
                            trackList[tIdx].clips[cIdx].timelineStart = max(.zero, CMTimeAdd(c.timelineStart, exactDelta))
                        }
                    }
                }
            }

            applyEndTrim(to: &videoTracks, matchIds: pairedIds, matchLinkId: linkId)
            applyEndTrim(to: &audioTracks, matchIds: pairedIds, matchLinkId: linkId)
        }

        if isSelection {
            repackSelectionContiguously()
        }
        commitTimelineChange()
        return true
    }

    /// Roll Edit simultaneo sul taglio adiacente tra `leftClipId` (bordo destro) e `rightClipId` (bordo sinistro).
    /// Non crea vuoti e non sposta alcuna clip successiva a `rightClipId`.
    @discardableResult
    public func rollTrimCut(
        leftClipId: UUID,
        rightClipId: UUID,
        deltaSeconds: Double,
        isVideo: Bool,
        snapToCageBoundaries: Bool = false
    ) -> Bool {
        func findClip(_ id: UUID, in tracks: [TimelineTrack]) -> (trackIdx: Int, clipIdx: Int, clip: TimelineClip)? {
            for (tIdx, tr) in tracks.enumerated() where !tr.isLocked {
                if let cIdx = tr.clips.firstIndex(where: { $0.id == id && !$0.isEffectivelyLocked }) {
                    return (tIdx, cIdx, tr.clips[cIdx])
                }
            }
            return nil
        }

        let primaryTracks = isVideo ? videoTracks : audioTracks
        guard let leftFound = findClip(leftClipId, in: primaryTracks),
              let rightFound = findClip(rightClipId, in: primaryTracks),
              leftFound.trackIdx == rightFound.trackIdx else {
            return false
        }

        let leftPrimary = leftFound.clip
        let rightPrimary = rightFound.clip
        let cutTime = rightPrimary.timelineStart
        let curCutSec = CMTimeGetSeconds(cutTime)

        var matchedPairs: [(trackIdx: Int, isVideo: Bool, leftId: UUID, rightId: UUID)] = [
            (leftFound.trackIdx, isVideo, leftClipId, rightClipId)
        ]

        if isLinkActive {
            let companionTracks = isVideo ? audioTracks : videoTracks
            if let lLink = leftPrimary.linkGroupId, let rLink = rightPrimary.linkGroupId {
                for (tIdx, tr) in companionTracks.enumerated() where !tr.isLocked {
                    if let lc = tr.clips.first(where: { $0.linkGroupId == lLink && !$0.isEffectivelyLocked }),
                       let rc = tr.clips.first(where: { $0.linkGroupId == rLink && !$0.isEffectivelyLocked }),
                       abs(CMTimeGetSeconds(lc.timelineEnd) - curCutSec) <= 0.02,
                       abs(CMTimeGetSeconds(rc.timelineStart) - curCutSec) <= 0.02 {
                        matchedPairs.append((tIdx, !isVideo, lc.id, rc.id))
                        break
                    }
                }
            }
        }

        var minDelta = -Double.infinity
        var maxDelta = Double.infinity
        let minRollDur = max(0.08, 2.0 / max(1.0, Double(format.fps)))

        for pair in matchedPairs {
            let trList = pair.isVideo ? videoTracks : audioTracks
            guard let lc = trList[pair.trackIdx].clips.first(where: { $0.id == pair.leftId }),
                  let rc = trList[pair.trackIdx].clips.first(where: { $0.id == pair.rightId }) else {
                continue
            }
            let lSpd = lc.speed > 0 ? lc.speed : 1.0
            let rSpd = rc.speed > 0 ? rc.speed : 1.0
            let lBounds = sourceBounds(for: lc)
            let rBounds = sourceBounds(for: rc)

            let lCurDur = (CMTimeGetSeconds(lc.sourceOut) - CMTimeGetSeconds(lc.sourceIn)) / lSpd
            let lMaxExtend = max(0.0, (max(CMTimeGetSeconds(lc.sourceOut), lBounds.maxSec) - CMTimeGetSeconds(lc.sourceOut)) / lSpd)
            let rCurDur = (CMTimeGetSeconds(rc.sourceOut) - CMTimeGetSeconds(rc.sourceIn)) / rSpd
            let rMinIn = min(CMTimeGetSeconds(rc.sourceIn), rBounds.minSec)
            let rMaxExtendHead = min(CMTimeGetSeconds(rc.timelineStart), max(0.0, (CMTimeGetSeconds(rc.sourceIn) - rMinIn) / rSpd))

            minDelta = max(minDelta, -max(0.0, lCurDur - minRollDur))
            minDelta = max(minDelta, -rMaxExtendHead)
            maxDelta = min(maxDelta, lMaxExtend)
            maxDelta = min(maxDelta, max(0.0, rCurDur - minRollDur))
        }

        guard minDelta <= maxDelta else { return false }

        var appliedDelta = max(minDelta, min(maxDelta, deltaSeconds))
        if snapToCageBoundaries && isVideo {
            // Soft snap solo se vicino a una sbarra, mai bloccare il roll alle sole gabbie
            let validCuts = activeCageBoundaries().filter { bd in
                let d = bd - curCutSec
                return d >= minDelta - 0.002 && d <= maxDelta + 0.002
            }
            if let nearest = validCuts.min(by: { abs($0 - (curCutSec + appliedDelta)) < abs($1 - (curCutSec + appliedDelta)) }),
               abs(nearest - (curCutSec + appliedDelta)) <= 0.12 {
                appliedDelta = max(minDelta, min(maxDelta, nearest - curCutSec))
            }
        }

        guard abs(appliedDelta) > 0.0005 else { return false }

        let origLeftStartSec = CMTimeGetSeconds(leftPrimary.timelineStart)
        let origRightEndSec = CMTimeGetSeconds(rightPrimary.timelineEnd)
        let newCutSec = max(origLeftStartSec, min(origRightEndSec, curCutSec + appliedDelta))
        let newCutTime = CMTime(seconds: newCutSec, preferredTimescale: 600)
        let activeCages = activeCageIntervals()

        for pair in matchedPairs {
            if pair.isVideo {
                guard let lIdx = videoTracks[pair.trackIdx].clips.firstIndex(where: { $0.id == pair.leftId }),
                      let rIdx = videoTracks[pair.trackIdx].clips.firstIndex(where: { $0.id == pair.rightId }) else {
                    continue
                }
                var lc = videoTracks[pair.trackIdx].clips[lIdx]
                var rc = videoTracks[pair.trackIdx].clips[rIdx]
                let lSpd = lc.speed > 0 ? lc.speed : 1.0
                let rSpd = rc.speed > 0 ? rc.speed : 1.0

                let newLeftDur = CMTimeSubtract(newCutTime, lc.timelineStart)
                lc.sourceOut = CMTimeAdd(lc.sourceIn, CMTimeMultiplyByFloat64(newLeftDur, multiplier: lSpd))

                let origRightEnd = rc.timelineEnd
                let rShiftFromOldStart = CMTimeGetSeconds(CMTimeSubtract(newCutTime, rc.timelineStart))
                let newRightIn = CMTime(seconds: max(0.0, CMTimeGetSeconds(rc.sourceIn) + rShiftFromOldStart * rSpd), preferredTimescale: 600)
                let newRightDur = CMTimeSubtract(origRightEnd, newCutTime)
                let rBounds = sourceBounds(for: rc)
                let maxRightOut = max(CMTimeGetSeconds(rc.sourceOut), rBounds.maxSec)
                let exactRightOut = CMTime(seconds: min(maxRightOut, CMTimeGetSeconds(newRightIn) + max(0.02, CMTimeGetSeconds(newRightDur)) * rSpd), preferredTimescale: 600)
                rc.timelineStart = newCutTime
                rc.sourceIn = newRightIn
                rc.sourceOut = exactRightOut

                if !activeCages.isEmpty {
                    let lStartSec = CMTimeGetSeconds(lc.timelineStart)
                    if let ls = activeCages.firstIndex(where: { abs($0.startSeconds - lStartSec) <= 0.012 }),
                       let le = activeCages.lastIndex(where: { abs($0.endSeconds - newCutSec) <= 0.012 }), le >= ls {
                        lc.cageIndex = ls
                        lc.span = le - ls + 1
                    }
                    let rEndSec = CMTimeGetSeconds(rc.timelineEnd)
                    if let rs = activeCages.firstIndex(where: { abs($0.startSeconds - newCutSec) <= 0.012 }),
                       let re = activeCages.lastIndex(where: { abs($0.endSeconds - rEndSec) <= 0.012 }), re >= rs {
                        rc.cageIndex = rs
                        rc.span = re - rs + 1
                    }
                }

                videoTracks[pair.trackIdx].clips[lIdx] = lc
                videoTracks[pair.trackIdx].clips[rIdx] = rc
            } else {
                guard let lIdx = audioTracks[pair.trackIdx].clips.firstIndex(where: { $0.id == pair.leftId }),
                      let rIdx = audioTracks[pair.trackIdx].clips.firstIndex(where: { $0.id == pair.rightId }) else {
                    continue
                }
                var lc = audioTracks[pair.trackIdx].clips[lIdx]
                var rc = audioTracks[pair.trackIdx].clips[rIdx]
                let lSpd = lc.speed > 0 ? lc.speed : 1.0
                let rSpd = rc.speed > 0 ? rc.speed : 1.0

                let newLeftDur = CMTimeSubtract(newCutTime, lc.timelineStart)
                lc.sourceOut = CMTimeAdd(lc.sourceIn, CMTimeMultiplyByFloat64(newLeftDur, multiplier: lSpd))

                let origRightEnd = rc.timelineEnd
                let rShiftFromOldStart = CMTimeGetSeconds(CMTimeSubtract(newCutTime, rc.timelineStart))
                let newRightIn = CMTime(seconds: max(0.0, CMTimeGetSeconds(rc.sourceIn) + rShiftFromOldStart * rSpd), preferredTimescale: 600)
                let newRightDur = CMTimeSubtract(origRightEnd, newCutTime)
                let rBounds = sourceBounds(for: rc)
                let maxRightOut = max(CMTimeGetSeconds(rc.sourceOut), rBounds.maxSec)
                let exactRightOut = CMTime(seconds: min(maxRightOut, CMTimeGetSeconds(newRightIn) + max(0.02, CMTimeGetSeconds(newRightDur)) * rSpd), preferredTimescale: 600)
                rc.timelineStart = newCutTime
                rc.sourceIn = newRightIn
                rc.sourceOut = exactRightOut

                audioTracks[pair.trackIdx].clips[lIdx] = lc
                audioTracks[pair.trackIdx].clips[rIdx] = rc
            }
        }

        if isSelection {
            repackSelectionContiguously()
        }
        commitTimelineChange()
        return true
    }

    // MARK: - Rhythmic Cage & Beat Grid Operations (Montaggio a Gabbie Ritmate)

    public func audioClip(withId clipId: UUID) -> TimelineClip? {
        for track in audioTracks {
            if let clip = track.clips.first(where: { $0.id == clipId }) {
                return clip
            }
        }
        return nil
    }

    public func setAudioClipBeatMarkers(clipId: UUID, markers: [Double], bpm: Double?) {
        for tIdx in 0..<audioTracks.count {
            if let cIdx = audioTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) {
                audioTracks[tIdx].clips[cIdx].beatMarkers = markers.sorted()
                audioTracks[tIdx].clips[cIdx].beatBPM = bpm
                onModelChanged?()
                return
            }
        }
    }

    // MARK: - Manual Clip Markers (M) on Audio & Video Clips

    public func resolveSelectionCompanionClipIds(for seedIds: Set<UUID>) -> Set<UUID> {
        guard isSelection, !seedIds.isEmpty else { return seedIds }
        var result = seedIds
        var linkGroups: Set<UUID> = []
        var windows: [(url: URL, start: Double, end: Double)] = []

        for track in videoTracks {
            for c in track.clips where seedIds.contains(c.id) {
                if let lid = c.linkGroupId { linkGroups.insert(lid) }
                windows.append((c.mediaItem.url, CMTimeGetSeconds(c.timelineStart), CMTimeGetSeconds(c.timelineEnd)))
            }
        }
        for track in audioTracks {
            for c in track.clips where seedIds.contains(c.id) {
                if let lid = c.linkGroupId { linkGroups.insert(lid) }
                windows.append((c.mediaItem.url, CMTimeGetSeconds(c.timelineStart), CMTimeGetSeconds(c.timelineEnd)))
            }
        }

        func matches(_ c: TimelineClip) -> Bool {
            if let lid = c.linkGroupId, linkGroups.contains(lid) { return true }
            let cs = CMTimeGetSeconds(c.timelineStart)
            let ce = CMTimeGetSeconds(c.timelineEnd)
            return windows.contains { w in
                w.url == c.mediaItem.url && abs(w.start - cs) < 0.025 && abs(w.end - ce) < 0.025
            }
        }

        for track in videoTracks {
            for c in track.clips where matches(c) { result.insert(c.id) }
        }
        for track in audioTracks {
            for c in track.clips where matches(c) { result.insert(c.id) }
        }
        return result
    }

    /// Aggiunge o rimuove (se entro ±0.08s) un marcatore sulle clip audio/video sotto la testina.
    /// In Selezione (`isSelection`), Video e Audio vengono sempre gestiti insieme in modo sincronizzato.
    @discardableResult
    public func toggleClipMarker(at time: CMTime) -> (added: Int, removed: Int, summary: [String]) {
        let effectiveTime = isSmartFilterActive ? realTimelineTime(forDisplayedTime: time) : time
        let timeSec = CMTimeGetSeconds(effectiveTime)
        let selectedIds = isSelection ? resolveSelectionCompanionClipIds(for: selectedClipIds) : selectedClipIds

        // Se almeno una clip selezionata si trova sotto la testina, agisci solo su quelle selezionate (e companion in Selezione)
        var hasSelectedUnderPlayhead = false
        if !selectedIds.isEmpty {
            for track in videoTracks where !track.isLocked {
                if track.clips.contains(where: { selectedIds.contains($0.id) && timeSec >= CMTimeGetSeconds($0.timelineStart) - 0.001 && timeSec <= CMTimeGetSeconds($0.timelineEnd) + 0.001 }) {
                    hasSelectedUnderPlayhead = true
                    break
                }
            }
            if !hasSelectedUnderPlayhead {
                for track in audioTracks where !track.isLocked {
                    if track.clips.contains(where: { selectedIds.contains($0.id) && timeSec >= CMTimeGetSeconds($0.timelineStart) - 0.001 && timeSec <= CMTimeGetSeconds($0.timelineEnd) + 0.001 }) {
                        hasSelectedUnderPlayhead = true
                        break
                    }
                }
            }
        }

        // In Selezione, se almeno uno tra V e A ha già un marcatore in quel punto, rimuovi su entrambi; altrimenti aggiungi su entrambi
        var forceSelectionRemove: Bool? = nil
        if isSelection {
            var anyExisting = false
            for track in (videoTracks + audioTracks) where !track.isLocked {
                for clip in track.clips {
                    if hasSelectedUnderPlayhead && !selectedIds.contains(clip.id) { continue }
                    let cStart = CMTimeGetSeconds(clip.timelineStart)
                    let cEnd = CMTimeGetSeconds(clip.timelineEnd)
                    guard timeSec >= cStart - 0.001 && timeSec <= cEnd + 0.001 else { continue }
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let sourceSec = max(CMTimeGetSeconds(clip.sourceIn), min(CMTimeGetSeconds(clip.sourceOut), CMTimeGetSeconds(clip.sourceIn) + (timeSec - cStart) * spd))
                    if clip.markers.contains(where: { abs($0 - sourceSec) <= 0.08 * spd }) {
                        anyExisting = true
                        break
                    }
                }
                if anyExisting { break }
            }
            forceSelectionRemove = anyExisting
        }

        var added = 0
        var removed = 0
        var summary: [String] = []

        func process(_ tracks: inout [TimelineTrack]) {
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count {
                    var clip = tracks[tIdx].clips[cIdx]
                    if hasSelectedUnderPlayhead && !selectedIds.contains(clip.id) { continue }
                    let cStart = CMTimeGetSeconds(clip.timelineStart)
                    let cEnd = CMTimeGetSeconds(clip.timelineEnd)
                    guard timeSec >= cStart - 0.001 && timeSec <= cEnd + 0.001 else { continue }

                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let sourceSec = max(CMTimeGetSeconds(clip.sourceIn), min(CMTimeGetSeconds(clip.sourceOut), CMTimeGetSeconds(clip.sourceIn) + (timeSec - cStart) * spd))
                    let tolSource = 0.08 * spd
                    let existingIdx = clip.markers.firstIndex(where: { abs($0 - sourceSec) <= tolSource })

                    if let forceRemove = forceSelectionRemove {
                        if forceRemove {
                            if let idx = existingIdx {
                                clip.markers.remove(at: idx)
                                removed += 1
                                summary.append("\(clip.mediaItem.name): rimosso a \(formatMarkerTime(timeSec))")
                            }
                        } else if existingIdx == nil {
                            clip.markers.append(sourceSec)
                            clip.markers.sort()
                            added += 1
                            summary.append("\(clip.mediaItem.name): segnato a \(formatMarkerTime(timeSec)) (\(clip.markers.count))")
                        }
                    } else if let idx = existingIdx {
                        clip.markers.remove(at: idx)
                        removed += 1
                        summary.append("\(clip.mediaItem.name): rimosso a \(formatMarkerTime(timeSec))")
                    } else {
                        clip.markers.append(sourceSec)
                        clip.markers.sort()
                        added += 1
                        summary.append("\(clip.mediaItem.name): segnato a \(formatMarkerTime(timeSec)) (\(clip.markers.count))")
                    }
                    tracks[tIdx].clips[cIdx] = clip
                }
            }
        }

        process(&videoTracks)
        process(&audioTracks)

        if added > 0 || removed > 0 {
            onModelChanged?()
        }
        return (added, removed, summary)
    }

    @discardableResult
    public func toggleMarker(clipId: UUID, at timelineSec: Double) -> Bool {
        let targetIds = isSelection ? resolveSelectionCompanionClipIds(for: [clipId]) : [clipId]

        // Determina se il marker va rimosso (in base alla clip cliccata) per mantenerne sincronia su V+A in Selezione
        var shouldRemove: Bool? = nil
        if isSelection {
            for track in (videoTracks + audioTracks) where !track.isLocked {
                if let clip = track.clips.first(where: { $0.id == clipId }) {
                    let cStart = CMTimeGetSeconds(clip.timelineStart)
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let sourceSec = max(CMTimeGetSeconds(clip.sourceIn), min(CMTimeGetSeconds(clip.sourceOut), CMTimeGetSeconds(clip.sourceIn) + (timelineSec - cStart) * spd))
                    shouldRemove = clip.markers.contains(where: { abs($0 - sourceSec) <= 0.12 * spd })
                    break
                }
            }
        }

        func apply(_ tracks: inout [TimelineTrack]) -> Bool {
            var changed = false
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count where targetIds.contains(tracks[tIdx].clips[cIdx].id) {
                    var clip = tracks[tIdx].clips[cIdx]
                    let cStart = CMTimeGetSeconds(clip.timelineStart)
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let sourceSec = max(CMTimeGetSeconds(clip.sourceIn), min(CMTimeGetSeconds(clip.sourceOut), CMTimeGetSeconds(clip.sourceIn) + (timelineSec - cStart) * spd))
                    let tolSource = 0.12 * spd
                    let existingIdx = clip.markers.firstIndex(where: { abs($0 - sourceSec) <= tolSource })

                    if let removeAction = shouldRemove {
                        if removeAction {
                            if let idx = existingIdx {
                                clip.markers.remove(at: idx)
                                changed = true
                            }
                        } else if existingIdx == nil {
                            clip.markers.append(sourceSec)
                            clip.markers.sort()
                            changed = true
                        }
                    } else if let idx = existingIdx {
                        clip.markers.remove(at: idx)
                        changed = true
                    } else {
                        clip.markers.append(sourceSec)
                        clip.markers.sort()
                        changed = true
                    }
                    tracks[tIdx].clips[cIdx] = clip
                }
            }
            return changed
        }

        let didV = apply(&videoTracks)
        let didA = apply(&audioTracks)
        if didV || didA {
            onModelChanged?()
            return true
        }
        return false
    }

    @discardableResult
    public func clearMarkers(clipId: UUID) -> Bool {
        let targetIds = isSelection ? resolveSelectionCompanionClipIds(for: [clipId]) : [clipId]
        func clear(_ tracks: inout [TimelineTrack]) -> Bool {
            var changed = false
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count where targetIds.contains(tracks[tIdx].clips[cIdx].id) {
                    if !tracks[tIdx].clips[cIdx].markers.isEmpty {
                        tracks[tIdx].clips[cIdx].markers.removeAll()
                        changed = true
                    }
                }
            }
            return changed
        }
        let didV = clear(&videoTracks)
        let didA = clear(&audioTracks)
        if didV || didA {
            onModelChanged?()
            return true
        }
        return false
    }

    @discardableResult
    public func clearAllClipMarkers(at time: CMTime?) -> Int {
        let selectedIds = isSelection ? resolveSelectionCompanionClipIds(for: selectedClipIds) : selectedClipIds
        let timeSec = time.map { CMTimeGetSeconds($0) }
        var clearedCount = 0

        func clearMatching(_ tracks: inout [TimelineTrack]) {
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count {
                    let clip = tracks[tIdx].clips[cIdx]
                    guard !clip.markers.isEmpty else { continue }
                    let matchesSelected = !selectedIds.isEmpty && selectedIds.contains(clip.id)
                    let matchesPlayhead = selectedIds.isEmpty && (timeSec.map { $0 >= CMTimeGetSeconds(clip.timelineStart) - 0.001 && $0 <= CMTimeGetSeconds(clip.timelineEnd) + 0.001 } ?? false)
                    if matchesSelected || matchesPlayhead {
                        clearedCount += clip.markers.count
                        tracks[tIdx].clips[cIdx].markers.removeAll()
                    }
                }
            }
        }

        clearMatching(&videoTracks)
        clearMatching(&audioTracks)
        if clearedCount > 0 {
            onModelChanged?()
        }
        return clearedCount
    }

    /// Sposta un marcatore manuale (`M`) o automatico (`beatMarkers`) su qualsiasi clip video/audio non bloccata dalla traccia.
    @discardableResult
    public func moveClipMarker(
        clipId: UUID,
        isBeatMarker: Bool,
        fromSourceSec: Double,
        toSourceSec: Double
    ) -> Double? {
        let targetIds: Set<UUID> = (isSelection && !isBeatMarker)
            ? resolveSelectionCompanionClipIds(for: [clipId])
            : [clipId]

        func update(in tracks: inout [TimelineTrack], matchingIds: Set<UUID>) -> Double? {
            var firstUpdated: Double? = nil
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count where matchingIds.contains(tracks[tIdx].clips[cIdx].id) {
                    var clip = tracks[tIdx].clips[cIdx]
                    let sIn = CMTimeGetSeconds(clip.sourceIn)
                    let sOut = CMTimeGetSeconds(clip.sourceOut)
                    let clamped = max(sIn, min(sOut, toSourceSec))

                    var arr = isBeatMarker ? clip.beatMarkers : clip.markers
                    guard let matchIdx = arr.enumerated().min(by: { abs($0.element - fromSourceSec) < abs($1.element - fromSourceSec) })?.offset,
                          abs(arr[matchIdx] - fromSourceSec) <= 0.25 else {
                        continue
                    }

                    arr[matchIdx] = clamped
                    arr.sort()
                    if isBeatMarker {
                        clip.beatMarkers = arr
                    } else {
                        clip.markers = arr
                    }
                    tracks[tIdx].clips[cIdx] = clip
                    if firstUpdated == nil { firstUpdated = clamped }
                }
            }
            return firstUpdated
        }

        let resV = update(in: &videoTracks, matchingIds: targetIds)
        let resA = update(in: &audioTracks, matchingIds: targetIds)
        if let newSec = resV ?? resA {
            onModelChanged?()
            return newSec
        }
        return nil
    }

    /// Elimina un singolo marcatore manuale (`M`) o automatico (`beatMarkers`) da una clip video/audio.
    @discardableResult
    public func removeClipMarker(
        clipId: UUID,
        isBeatMarker: Bool,
        nearSourceSec: Double
    ) -> Bool {
        let targetIds: Set<UUID> = (isSelection && !isBeatMarker)
            ? resolveSelectionCompanionClipIds(for: [clipId])
            : [clipId]

        func remove(in tracks: inout [TimelineTrack], matchingIds: Set<UUID>) -> Bool {
            var didRemove = false
            for tIdx in 0..<tracks.count where !tracks[tIdx].isLocked {
                for cIdx in 0..<tracks[tIdx].clips.count where matchingIds.contains(tracks[tIdx].clips[cIdx].id) {
                    var clip = tracks[tIdx].clips[cIdx]
                    var arr = isBeatMarker ? clip.beatMarkers : clip.markers
                    guard let matchIdx = arr.enumerated().min(by: { abs($0.element - nearSourceSec) < abs($1.element - nearSourceSec) })?.offset,
                          abs(arr[matchIdx] - nearSourceSec) <= 0.25 else {
                        continue
                    }
                    arr.remove(at: matchIdx)
                    if isBeatMarker {
                        clip.beatMarkers = arr
                    } else {
                        clip.markers = arr
                    }
                    tracks[tIdx].clips[cIdx] = clip
                    didRemove = true
                }
            }
            return didRemove
        }

        let didV = remove(in: &videoTracks, matchingIds: targetIds)
        let didA = remove(in: &audioTracks, matchingIds: targetIds)
        if didV || didA {
            onModelChanged?()
            return true
        }
        return false
    }

    /// Sposta una sbarra statica di `rhythmicCages` ("Timeline Globale") rispettando un intervallo minimo di 0.12s.
    @discardableResult
    public func moveTimelineCageBoundary(from oldSeconds: Double, to newSeconds: Double) -> Double? {
        guard !rhythmicCages.isEmpty else { return nil }
        var boundaries: [Double] = []
        for c in rhythmicCages {
            boundaries.append(c.startSeconds)
            boundaries.append(c.endSeconds)
        }
        boundaries.sort()
        var unique: [Double] = []
        for b in boundaries {
            if let last = unique.last, abs(b - last) < 0.015 { continue }
            unique.append(b)
        }
        guard let idx = unique.enumerated().min(by: { abs($0.element - oldSeconds) < abs($1.element - oldSeconds) })?.offset,
              abs(unique[idx] - oldSeconds) <= 0.25 else { return nil }

        let minBound = idx > 0 ? (unique[idx - 1] + 0.15) : 0.0
        let maxBound = (idx + 1 < unique.count) ? (unique[idx + 1] - 0.15) : Double.greatestFiniteMagnitude
        let clamped = max(minBound, min(maxBound, newSeconds))
        unique[idx] = clamped

        var rebuilt: [RhythmicCage] = []
        for i in 0..<(unique.count - 1) {
            let dur = unique[i + 1] - unique[i]
            if dur >= 0.12 {
                rebuilt.append(RhythmicCage(index: rebuilt.count, startSeconds: unique[i], durationSeconds: dur))
            }
        }
        guard !rebuilt.isEmpty else { return nil }
        rhythmicCages = rebuilt
        onModelChanged?()
        return clamped
    }

    /// Elimina una sbarra statica da `rhythmicCages` unendo le due gabbie adiacenti.
    @discardableResult
    public func removeTimelineCageBoundary(near seconds: Double) -> Bool {
        guard !rhythmicCages.isEmpty else { return false }
        var boundaries: [Double] = []
        for c in rhythmicCages {
            boundaries.append(c.startSeconds)
            boundaries.append(c.endSeconds)
        }
        boundaries.sort()
        var unique: [Double] = []
        for b in boundaries {
            if let last = unique.last, abs(b - last) < 0.015 { continue }
            unique.append(b)
        }
        guard let idx = unique.enumerated().min(by: { abs($0.element - seconds) < abs($1.element - seconds) })?.offset,
              abs(unique[idx] - seconds) <= 0.25 else { return false }

        unique.remove(at: idx)
        if unique.count < 2 {
            rhythmicCages = []
            onModelChanged?()
            return true
        }
        var rebuilt: [RhythmicCage] = []
        for i in 0..<(unique.count - 1) {
            let dur = unique[i + 1] - unique[i]
            if dur >= 0.12 {
                rebuilt.append(RhythmicCage(index: rebuilt.count, startSeconds: unique[i], durationSeconds: dur))
            }
        }
        rhythmicCages = rebuilt
        if isSelection {
            repackSelectionContiguously()
        }
        onModelChanged?()
        return true
    }

    // MARK: - Selection Priority Tagging & Per-Clip Lock
    private func resolveTargetClipIds(at time: CMTime) -> Set<UUID> {
        let selectedIds = selectedClipIds
        if !selectedIds.isEmpty {
            return selectedIds
        }

        let effectiveTime = isSmartFilterActive ? realTimelineTime(forDisplayedTime: time) : time
        let timeSec = CMTimeGetSeconds(effectiveTime)

        var targetIds: Set<UUID> = []
        for track in videoTracks.reversed() where !track.isLocked {
            if let c = track.clips.first(where: { timeSec >= CMTimeGetSeconds($0.timelineStart) - 0.001 && timeSec <= CMTimeGetSeconds($0.timelineEnd) + 0.001 }) {
                targetIds.insert(c.id)
                break
            }
        }
        if targetIds.isEmpty {
            for track in audioTracks where !track.isLocked {
                if let c = track.clips.first(where: { timeSec >= CMTimeGetSeconds($0.timelineStart) - 0.001 && timeSec <= CMTimeGetSeconds($0.timelineEnd) + 0.001 }) {
                    targetIds.insert(c.id)
                    break
                }
            }
        }
        return targetIds
    }

    public func expandLinkedClipIds(_ initialIds: Set<UUID>) -> Set<UUID> {
        var allTargetIds = initialIds
        guard isLinkActive else { return allTargetIds }

        var linkGroups: Set<UUID> = []
        for track in videoTracks {
            for c in track.clips where initialIds.contains(c.id) {
                if let lId = c.linkGroupId { linkGroups.insert(lId) }
            }
        }
        for track in audioTracks {
            for c in track.clips where initialIds.contains(c.id) {
                if let lId = c.linkGroupId { linkGroups.insert(lId) }
            }
        }
        if !linkGroups.isEmpty {
            for track in videoTracks {
                for c in track.clips where c.linkGroupId.map({ linkGroups.contains($0) }) == true {
                    allTargetIds.insert(c.id)
                }
            }
            for track in audioTracks {
                for c in track.clips where c.linkGroupId.map({ linkGroups.contains($0) }) == true {
                    allTargetIds.insert(c.id)
                }
            }
        }
        return allTargetIds
    }

    @discardableResult
    public func toggleClipLock(clipId: UUID) -> (toggledCount: Int, isNowLocked: Bool) {
        return toggleLock(for: [clipId])
    }

    @discardableResult
    public func toggleSelectedClipsLock(at time: CMTime) -> (toggledCount: Int, isNowLocked: Bool) {
        let targets = resolveTargetClipIds(at: time)
        return toggleLock(for: targets)
    }

    private func toggleLock(for initialIds: Set<UUID>) -> (toggledCount: Int, isNowLocked: Bool) {
        guard !initialIds.isEmpty else { return (0, false) }
        let allTargetIds = expandLinkedClipIds(initialIds)

        // Determina target state: esclude clip approvate con '\' (sbloccabili solo con '\').
        var anyUnlocked = false
        for track in videoTracks where !track.isLocked {
            if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isApproved && !$0.isLocked }) {
                anyUnlocked = true
                break
            }
        }
        if !anyUnlocked {
            for track in audioTracks where !track.isLocked {
                if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isApproved && !$0.isLocked }) {
                    anyUnlocked = true
                    break
                }
            }
        }

        let targetLockedState = anyUnlocked
        var count = 0
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where allTargetIds.contains(videoTracks[tIdx].clips[cIdx].id) && !videoTracks[tIdx].clips[cIdx].isApproved {
                videoTracks[tIdx].clips[cIdx].isLocked = targetLockedState
                count += 1
            }
        }
        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count where allTargetIds.contains(audioTracks[tIdx].clips[cIdx].id) && !audioTracks[tIdx].clips[cIdx].isApproved {
                audioTracks[tIdx].clips[cIdx].isLocked = targetLockedState
                if count == 0 { count += 1 }
            }
        }

        if count > 0 {
            onModelChanged?()
        }
        return (count, targetLockedState)
    }

    @discardableResult
    public func toggleClipEnabled(clipId: UUID) -> (toggledCount: Int, isNowEnabled: Bool) {
        return toggleEnabled(for: [clipId])
    }

    @discardableResult
    public func toggleClipEnabled(ids: Set<UUID>) -> (toggledCount: Int, isNowEnabled: Bool) {
        return toggleEnabled(for: ids)
    }

    @discardableResult
    public func toggleSelectedClipsEnabled(at time: CMTime) -> (toggledCount: Int, isNowEnabled: Bool) {
        let targets = resolveTargetClipIds(at: time)
        return toggleEnabled(for: targets)
    }

    private func toggleEnabled(for initialIds: Set<UUID>) -> (toggledCount: Int, isNowEnabled: Bool) {
        guard !initialIds.isEmpty else { return (0, true) }
        let allTargetIds = expandLinkedClipIds(initialIds)

        var anyEnabled = false
        for track in videoTracks where !track.isLocked {
            if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isEffectivelyLocked && $0.isEnabled }) {
                anyEnabled = true
                break
            }
        }
        if !anyEnabled {
            for track in audioTracks where !track.isLocked {
                if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isEffectivelyLocked && $0.isEnabled }) {
                    anyEnabled = true
                    break
                }
            }
        }

        let targetEnabled = !anyEnabled
        var count = 0
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where allTargetIds.contains(videoTracks[tIdx].clips[cIdx].id) && !videoTracks[tIdx].clips[cIdx].isEffectivelyLocked {
                videoTracks[tIdx].clips[cIdx].isEnabled = targetEnabled
                count += 1
            }
        }
        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count where allTargetIds.contains(audioTracks[tIdx].clips[cIdx].id) && !audioTracks[tIdx].clips[cIdx].isEffectivelyLocked {
                audioTracks[tIdx].clips[cIdx].isEnabled = targetEnabled
                count += 1
            }
        }

        if count > 0 {
            onModelChanged?()
        }
        return (count, targetEnabled)
    }

    @discardableResult
    public func toggleClipApproved(clipId: UUID) -> (toggledCount: Int, isNowApproved: Bool) {
        return toggleApproval(for: [clipId])
    }

    @discardableResult
    public func toggleSelectedClipsApproved(at time: CMTime) -> (toggledCount: Int, isNowApproved: Bool) {
        let targets = resolveTargetClipIds(at: time)
        return toggleApproval(for: targets)
    }

    private func toggleApproval(for initialIds: Set<UUID>) -> (toggledCount: Int, isNowApproved: Bool) {
        guard !initialIds.isEmpty else { return (0, false) }
        let allTargetIds = expandLinkedClipIds(initialIds)

        var anyUnapproved = false
        for track in videoTracks where !track.isLocked {
            if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isApproved }) {
                anyUnapproved = true
                break
            }
        }
        if !anyUnapproved {
            for track in audioTracks where !track.isLocked {
                if track.clips.contains(where: { allTargetIds.contains($0.id) && !$0.isApproved }) {
                    anyUnapproved = true
                    break
                }
            }
        }

        let targetApproved = anyUnapproved
        var count = 0
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count where allTargetIds.contains(videoTracks[tIdx].clips[cIdx].id) {
                videoTracks[tIdx].clips[cIdx].isApproved = targetApproved
                count += 1
            }
        }
        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count where allTargetIds.contains(audioTracks[tIdx].clips[cIdx].id) {
                audioTracks[tIdx].clips[cIdx].isApproved = targetApproved
                if count == 0 { count += 1 }
            }
        }

        if count > 0 {
            onModelChanged?()
        }
        return (count, targetApproved)
    }

    @discardableResult
    public func setClipPriority(_ priority: Int?, at time: CMTime) -> (updatedCount: Int, summary: String) {
        let targetIds = resolveTargetClipIds(at: time)
        return applyPriority(priority, to: targetIds)
    }

    @discardableResult
    public func setClipPriority(clipId: UUID, priority: Int?) -> (updatedCount: Int, summary: String) {
        return applyPriority(priority, to: [clipId])
    }

    private func applyPriority(_ priority: Int?, to initialIds: Set<UUID>) -> (updatedCount: Int, summary: String) {
        guard !initialIds.isEmpty else { return (0, "") }
        let allTargetIds = expandLinkedClipIds(initialIds)

        var updatedNames: [String] = []
        var updatedCount = 0

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for cIdx in 0..<videoTracks[tIdx].clips.count {
                if allTargetIds.contains(videoTracks[tIdx].clips[cIdx].id) {
                    videoTracks[tIdx].clips[cIdx].priority = priority
                    updatedCount += 1
                    updatedNames.append(videoTracks[tIdx].clips[cIdx].mediaItem.name)
                }
            }
        }
        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            for cIdx in 0..<audioTracks[tIdx].clips.count {
                if allTargetIds.contains(audioTracks[tIdx].clips[cIdx].id) {
                    audioTracks[tIdx].clips[cIdx].priority = priority
                    if updatedCount == 0 {
                        updatedNames.append(audioTracks[tIdx].clips[cIdx].mediaItem.name)
                    }
                }
            }
        }

        if updatedCount > 0 || !updatedNames.isEmpty {
            onModelChanged?()
        }
        let label: String
        switch priority {
        case 4?: label = "Priorità 4 — Da mantenere totale"
        case 3?: label = "Priorità 3 — Clip Eccellente"
        case 2?: label = "Priorità 2 — Clip Buona"
        case 1?: label = "Priorità 1 — Clip OK"
        case let p?: label = "Priorità \(p)"
        case nil: label = "Priorità rimossa"
        }
        let first = updatedNames.first ?? "Clip"
        let countSuffix = updatedNames.count > 1 ? " (+\(updatedNames.count - 1))" : ""
        return (max(updatedCount, updatedNames.count), "\(first)\(countSuffix) -> \(label)")
    }

    @discardableResult
    public func setClipColor(_ color: ClipColorTag?, at time: CMTime) -> (updatedCount: Int, summary: String) {
        let targetIds = resolveTargetClipIds(at: time)
        return setClipColor(color, forClipIds: targetIds)
    }

    @discardableResult
    public func setClipColor(_ color: ClipColorTag?, forClipIds initialIds: Set<UUID>) -> (updatedCount: Int, summary: String) {
        guard !initialIds.isEmpty else { return (0, "") }
        let allTargetIds = expandLinkedClipIds(initialIds)

        var updatedNames: [String] = []
        var updatedCount = 0

        for tIdx in 0..<videoTracks.count {
            for cIdx in 0..<videoTracks[tIdx].clips.count {
                if allTargetIds.contains(videoTracks[tIdx].clips[cIdx].id) {
                    videoTracks[tIdx].clips[cIdx].colorTag = color
                    updatedCount += 1
                    updatedNames.append(videoTracks[tIdx].clips[cIdx].mediaItem.name)
                }
            }
        }
        for tIdx in 0..<audioTracks.count {
            for cIdx in 0..<audioTracks[tIdx].clips.count {
                if allTargetIds.contains(audioTracks[tIdx].clips[cIdx].id) {
                    audioTracks[tIdx].clips[cIdx].colorTag = color
                    if !videoTracks.contains(where: { $0.clips.contains(where: { $0.linkGroupId != nil && $0.linkGroupId == audioTracks[tIdx].clips[cIdx].linkGroupId && allTargetIds.contains($0.id) }) }) {
                        updatedCount += 1
                        updatedNames.append(audioTracks[tIdx].clips[cIdx].mediaItem.name)
                    }
                }
            }
        }

        if updatedCount > 0 {
            onModelChanged?()
        }
        let label = color?.displayName ?? "Default (Neutro)"
        let first = updatedNames.first ?? "Clip"
        let countSuffix = updatedNames.count > 1 ? " (+\(updatedNames.count - 1))" : ""
        return (updatedCount, "\(first)\(countSuffix) -> \(label)")
    }

    private func formatMarkerTime(_ sec: Double) -> String {
        let m = Int(sec) / 60
        let s = sec - Double(m * 60)
        return String(format: "%d:%05.2f", m, s)
    }

    public func clearTimelineCages() {
        rhythmicCages = []
        detectedBPM = nil
        onModelChanged?()
    }

    public func cagesFromAudioClip(_ clip: TimelineClip) -> [RhythmicCage] {
        let beats = clip.visibleBeatTimelineTimes()
        let customBars = clip.visibleMarkersTimelineTimes()
        let rawBars = (beats + customBars).sorted()
        guard !rawBars.isEmpty else { return [] }

        let cStart = CMTimeGetSeconds(clip.timelineStart)
        let cEnd = CMTimeGetSeconds(clip.timelineEnd)
        var points: [Double] = [cStart] + rawBars + [cEnd]
        points.sort()

        // Deduplica sbarre troppo ravvicinate (< 0.12s) preservando sempre i tagli interni espliciti
        var cleaned: [Double] = []
        for t in points where t >= cStart - 0.005 && t <= cEnd + 0.005 {
            if let last = cleaned.last, (t - last) < 0.12 {
                continue
            }
            cleaned.append(t)
        }
        // Assicura che il bordo finale della clip non venga tagliato via se l'ultimo intervallo è valido
        if let last = cleaned.last, (cEnd - last) >= 0.18 {
            cleaned.append(cEnd)
        }
        guard cleaned.count >= 2 else { return [] }

        var cages: [RhythmicCage] = []
        cages.reserveCapacity(cleaned.count - 1)
        for i in 0..<(cleaned.count - 1) {
            let dur = cleaned[i + 1] - cleaned[i]
            if dur >= 0.12 {
                cages.append(RhythmicCage(index: cages.count, startSeconds: cleaned[i], durationSeconds: dur))
            }
        }
        return cages
    }

    /// Determina se una clip su una data traccia contribuisce a generare gabbie ritmiche dai suoi beat/marcatori.
    /// Di default (`generatesCages == nil`) è attivo SOLO per tracce audio su clip puramente audio (`!hasVideo`),
    /// mentre è disattivo su tracce video e sugli audio appartenenti a file video.
    public func clipGeneratesCages(_ clip: TimelineClip, onTrack track: TimelineTrack) -> Bool {
        guard track.isEnabled else { return false }
        if let explicit = track.generatesCages {
            return explicit
        }
        return track.mediaType == .audio && !clip.mediaItem.hasVideo
    }

    public func setTrackGeneratesCages(isVideo: Bool, trackId: Int, value: Bool?) {
        if isVideo {
            guard let idx = videoTracks.firstIndex(where: { $0.id == trackId }) else { return }
            videoTracks[idx].generatesCages = value
        } else {
            guard let idx = audioTracks.firstIndex(where: { $0.id == trackId }) else { return }
            audioTracks[idx].generatesCages = value
        }
        onModelChanged?()
    }

    /// Costruisce dinamicamente tutte le gabbie unificando le tracce abilitate a generare gabbie:
    /// ogni beat/marcatore M concorre alle sbarre, eventuali sovrapposizioni sotto 3 frame si fondono,
    /// e i tagli interni coperti da un'altra clip abilitata non generano buchi.
    public func cagesFromAllAudioClips() -> [RhythmicCage] {
        let candidateClips = (audioTracks + videoTracks)
            .flatMap { track in
                track.clips.filter { clipGeneratesCages($0, onTrack: track) }
            }
            .filter { !$0.visibleBeatTimelineTimes().isEmpty || !$0.visibleMarkersTimelineTimes().isEmpty }
            .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        guard !candidateClips.isEmpty else { return [] }

        // 1. Unione degli intervalli audio coperti per rispettare i bordi esterni ma ignorare tagli interni coperti
        let rawSpans: [(start: Double, end: Double)] = candidateClips.compactMap { clip in
            let s = max(0.0, CMTimeGetSeconds(clip.timelineStart))
            let e = max(s, CMTimeGetSeconds(clip.timelineEnd))
            return (e - s) > 0.05 ? (s, e) : nil
        }.sorted { $0.start < $1.start }

        var coveredSpans: [(start: Double, end: Double)] = []
        for span in rawSpans {
            if let last = coveredSpans.last, span.start <= last.end + 0.02 {
                coveredSpans[coveredSpans.count - 1].end = max(last.end, span.end)
            } else {
                coveredSpans.append(span)
            }
        }

        let fps = Double(max(1.0, format.fps))
        // Sovrapposizioni sotto 3 frame vengono fuse in un'unica sbarra
        let frameMergeThreshold = max(0.02, (3.0 - 0.05) / fps)
        let minCageDur: Double = 0.08

        var result: [RhythmicCage] = []
        for span in coveredSpans {
            var points: [Double] = [span.start, span.end]
            for clip in candidateClips {
                let cStart = CMTimeGetSeconds(clip.timelineStart)
                let cEnd = CMTimeGetSeconds(clip.timelineEnd)
                guard cEnd >= span.start - 0.01 && cStart <= span.end + 0.01 else { continue }
                for t in clip.visibleBeatTimelineTimes() + clip.visibleMarkersTimelineTimes() {
                    if t >= span.start - 0.005 && t <= span.end + 0.005 {
                        points.append(min(span.end, max(span.start, t)))
                    }
                }
            }
            points.sort()

            var cleaned: [Double] = []
            for t in points {
                if let last = cleaned.last, (t - last) < frameMergeThreshold {
                    continue
                }
                cleaned.append(t)
            }
            if let last = cleaned.last {
                if (span.end - last) >= max(minCageDur, frameMergeThreshold) {
                    cleaned.append(span.end)
                } else if cleaned.count >= 2 && (span.end - cleaned[cleaned.count - 2]) >= minCageDur {
                    cleaned[cleaned.count - 1] = span.end
                }
            }

            guard cleaned.count >= 2 else { continue }
            for i in 0..<(cleaned.count - 1) {
                let dur = cleaned[i + 1] - cleaned[i]
                if dur >= minCageDur {
                    result.append(RhythmicCage(
                        index: result.count,
                        startSeconds: cleaned[i],
                        durationSeconds: dur
                    ))
                }
            }
        }
        return result
    }

    public var effectiveDetectedBPM: Double? {
        if let bpm = detectedBPM { return bpm }
        for track in audioTracks {
            for clip in track.clips {
                if let bpm = clip.beatBPM { return bpm }
            }
        }
        return nil
    }

    /// Restituisce le gabbie attive in questo momento guardando la timeline e le tracce abilitate a creare gabbie (beat + marcatori M).
    /// Le timeline di Selezione non usano gabbie né sbarre ritmiche.
    public func activeCageIntervals() -> [RhythmicCage] {
        guard !isSelection else { return [] }
        let eligibleCageClips = (audioTracks + videoTracks)
            .flatMap { track in
                track.clips.filter { clipGeneratesCages($0, onTrack: track) }
            }
        let clipsWithBeats = eligibleCageClips
            .filter { !$0.visibleBeatTimelineTimes().isEmpty }

        if !clipsWithBeats.isEmpty {
            return cagesFromAllAudioClips()
        }

        if !rhythmicCages.isEmpty {
            let enabledAudioClips = audioTracks.filter { $0.isEnabled }.flatMap(\.clips)
            let baseCages: [RhythmicCage]
            if enabledAudioClips.isEmpty {
                baseCages = rhythmicCages
            } else {
                // Filtra le gabbie affinché seguano l'effettiva estensione delle tracce audio correnti
                let overlapping = rhythmicCages.filter { cage in
                    enabledAudioClips.contains { clip in
                        let cS = CMTimeGetSeconds(clip.timelineStart)
                        let cE = CMTimeGetSeconds(clip.timelineEnd)
                        return min(cE, cage.endSeconds) - max(cS, cage.startSeconds) > 0.05
                    }
                }
                baseCages = overlapping.enumerated().map { idx, c in
                    RhythmicCage(id: c.id, index: idx, startSeconds: c.startSeconds, durationSeconds: c.durationSeconds, assignedClipId: c.assignedClipId, span: c.span)
                }
            }

            // Integra eventuali sbarre personalizzate (M) solo dalle tracce abilitate a generare gabbie
            let customMarkers = eligibleCageClips.flatMap { $0.visibleMarkersTimelineTimes() }
            if customMarkers.isEmpty || baseCages.isEmpty {
                return baseCages
            }
            var points: [Double] = []
            for c in baseCages {
                points.append(c.startSeconds)
                points.append(c.endSeconds)
            }
            points.append(contentsOf: customMarkers)
            points.sort()
            var merged: [Double] = []
            for p in points {
                if let last = merged.last, (p - last) < 0.08 { continue }
                merged.append(p)
            }
            guard merged.count >= 2 else { return baseCages }
            var splitCages: [RhythmicCage] = []
            for i in 0..<(merged.count - 1) {
                let dur = merged[i + 1] - merged[i]
                if dur >= 0.12 {
                    splitCages.append(RhythmicCage(index: splitCages.count, startSeconds: merged[i], durationSeconds: dur))
                }
            }
            return splitCages
        }

        return cagesFromAllAudioClips()
    }

    /// Restituisce tutti i timestamp (in secondi timeline) delle sbarre attive, ordinati e deduplicati.
    public func activeCageBoundaries() -> [Double] {
        let cages = activeCageIntervals()
        guard !cages.isEmpty else { return [] }
        var raw: [Double] = []
        raw.reserveCapacity(cages.count * 2)
        for cage in cages {
            raw.append(cage.startSeconds)
            raw.append(cage.endSeconds)
        }
        raw.sort()
        var unique: [Double] = []
        for t in raw {
            if let last = unique.last, abs(t - last) < 0.015 {
                continue
            }
            unique.append(t)
        }
        return unique
    }

    public func nearestCageBoundary(to seconds: Double) -> Double? {
        let boundaries = activeCageBoundaries()
        return boundaries.min(by: { abs($0 - seconds) < abs($1 - seconds) })
    }

    public func nearestCageStart(to seconds: Double) -> RhythmicCage? {
        let cages = activeCageIntervals()
        return cages.min(by: { abs($0.startSeconds - seconds) < abs($1.startSeconds - seconds) })
    }

    public func snappedCageEnd(
        forStart startSeconds: Double,
        desiredEndSeconds: Double,
        maxAvailableTimelineDuration: Double
    ) -> Double? {
        let maxEnd = startSeconds + maxAvailableTimelineDuration
        let candidates = activeCageBoundaries().filter { $0 > startSeconds + 0.08 && $0 <= maxEnd + 0.002 }
        return candidates.min(by: { abs($0 - desiredEndSeconds) < abs($1 - desiredEndSeconds) })
    }

    public func cage(at time: CMTime) -> RhythmicCage? {
        let sec = CMTimeGetSeconds(time)
        return activeCageIntervals().first { sec >= $0.startSeconds && sec < $0.endSeconds }
    }

    public func cageIndex(at time: CMTime) -> Int? {
        cage(at: time)?.index
    }

    public func cage(for clipId: UUID) -> RhythmicCage? {
        let cages = activeCageIntervals()
        for track in videoTracks {
            if let clip = track.clips.first(where: { $0.id == clipId }) {
                if let cIdx = clip.cageIndex, cIdx < cages.count {
                    return cages[cIdx]
                }
                return cage(at: clip.timelineStart)
            }
        }
        return nil
    }

    /// Riempie le gabbie ritmate correnti usando una Selezione (Timeline speciale) con regole v2:
    /// - Priorità 1 -> 2 -> 3 (clip senza tag valgono 1)
    /// - Pass 1: nessuna ripetizione (1 spezzone per clip), rispettando Cronologia Elastica o Random e centrando i marcatori
    /// - Pass 2: solo se restano gabbie vuote, preleva sottospezzoni non sovrapposti dagli spezzoni residui delle clip
    /// - Rispetta clip bloccate (`isLocked`) su V1 e sposta eventuale musica da A1 ad A2 mettendo su A1 l'audio dei video.
    @discardableResult
    public func autoFillCages(
        withSelectionTimeline selTimeline: TimelineModel,
        targetTrackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil,
        orderMode: AutoFillOrderMode = .chronological
    ) -> Int {
        return autoFillCagesDetailed(
            withSelectionTimeline: selTimeline,
            targetTrackIndex: targetTrackIndex,
            overrideCages: overrideCages,
            orderMode: orderMode
        ).filledCount
    }

    @discardableResult
    public func autoFillCages(
        withSelectionTimeline selTimeline: TimelineModel,
        targetTrackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil,
        orderMode: AutoFillOrderMode = .chronological,
        startFromPlayhead: Double? = nil
    ) -> Int {
        return autoFillCagesDetailed(
            withSelectionTimeline: selTimeline,
            targetTrackIndex: targetTrackIndex,
            overrideCages: overrideCages,
            orderMode: orderMode,
            startFromPlayhead: startFromPlayhead
        ).filledCount
    }

    @discardableResult
    public func autoFillCagesDetailed(
        withSelectionTimeline selTimeline: TimelineModel,
        targetTrackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil,
        orderMode: AutoFillOrderMode = .chronological,
        startFromPlayhead: Double? = nil,
        fillScope: AutoFillTargetScope = .emptyCagesOnly,
        overflowMode: AutoFillOverflowMode = .excludeRemaining
    ) -> AutoFillResult {
        let clips = (selTimeline.videoTracks.first?.clips ?? []).sorted {
            CMTimeCompare($0.timelineStart, $1.timelineStart) < 0
        }
        let selAudioClips = selTimeline.audioTracks.first?.clips ?? []
        return autoFillCagesCore(
            withTimelineClips: clips,
            selectionAudioClips: selAudioClips,
            targetTrackIndex: targetTrackIndex,
            overrideCages: overrideCages,
            orderMode: orderMode,
            startFromPlayhead: startFromPlayhead,
            fillScope: fillScope,
            overflowMode: overflowMode
        )
    }

    /// Pre-calcolo leggero (senza modificare la timeline) per mostrare conteggio gabbie vs clip prima di eseguire Auto-Fill.
    public func previewAutoFill(
        withSelectionTimeline selTimeline: TimelineModel,
        targetTrackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil,
        orderMode: AutoFillOrderMode = .chronological,
        startFromPlayhead: Double? = nil,
        fillScope: AutoFillTargetScope = .emptyCagesOnly
    ) -> AutoFillForecast {
        let selectionClips = (selTimeline.videoTracks.first?.clips ?? []).sorted {
            CMTimeCompare($0.timelineStart, $1.timelineStart) < 0
        }
        let selAudioClips = selTimeline.audioTracks.first?.clips ?? []
        let allCages = overrideCages ?? activeCageIntervals()
        let plan = planAutoFill(
            allCages: allCages,
            selectionClips: selectionClips,
            selectionAudioClips: selAudioClips,
            targetTrackIndex: targetTrackIndex,
            orderMode: orderMode,
            startFromPlayhead: startFromPlayhead,
            fillScope: fillScope,
            deterministicPreview: true
        )
        let p4 = selectionClips.filter { $0.priority == 4 }.count
        let p1 = selectionClips.filter { ($0.priority ?? 1) == 1 }.count
        let p2 = selectionClips.filter { $0.priority == 2 }.count
        let p3 = selectionClips.filter { $0.priority == 3 }.count
        return AutoFillForecast(
            totalTargetCages: plan.targetCages.count,
            lockedCagesCount: plan.lockedCagesCount,
            unlockedCagesCount: plan.unlockedCages.count,
            selectionClipCount: selectionClips.count,
            p4Count: p4,
            p1Count: p1,
            p2Count: p2,
            p3Count: p3,
            predictedUniqueCount: plan.primaryUniqueCount,
            predictedSubsegmentCount: plan.subsegmentCount,
            predictedFilledCount: plan.filledCagesCount,
            predictedEmptyCount: max(0, plan.unlockedCages.count - plan.filledCagesCount),
            startingCageNumber: (plan.targetCages.first?.index ?? 0) + 1,
            averageCageDurationSeconds: plan.averageCageDurationSeconds,
            availableCagesDurationSeconds: plan.availableCagesDurationSeconds,
            singleSliceEstimatedSeconds: plan.singleSliceEstimatedSeconds,
            singleSliceEstimatedCount: plan.singleSliceEstimatedCount,
            multiSliceEstimatedSeconds: plan.multiSliceEstimatedSeconds,
            multiSliceEstimatedCount: plan.multiSliceEstimatedCount
        )
    }

    @discardableResult
    public func autoFillCages(
        withTimelineClips selectionClips: [TimelineClip],
        targetTrackIndex: Int = 0,
        overrideCages: [RhythmicCage]? = nil,
        orderMode: AutoFillOrderMode = .chronological,
        startFromPlayhead: Double? = nil
    ) -> Int {
        return autoFillCagesCore(
            withTimelineClips: selectionClips,
            selectionAudioClips: [],
            targetTrackIndex: targetTrackIndex,
            overrideCages: overrideCages,
            orderMode: orderMode,
            startFromPlayhead: startFromPlayhead,
            fillScope: .emptyCagesOnly
        ).filledCount
    }

    private struct AutoFillPoolEntry {
        let clip: TimelineClip
        let effectivePriority: Int
        let hasAudio: Bool
        let selectionOriginIn: Double
        let selectionOriginOut: Double
        var freeRanges: [(start: Double, end: Double)]
        var pass1Used: Bool = false
        var slicesTaken: Int = 0
    }

    private struct AutoFillPlan {
        let targetCages: [RhythmicCage]
        let unlockedCages: [RhythmicCage]
        let lockedCagesCount: Int
        let startAnchorSec: Double
        let preservedClips: [TimelineClip]
        let replacedClips: [TimelineClip]
        let pool: [AutoFillPoolEntry]
        let assignments: [(cage: RhythmicCage, entryIdx: Int, effIn: Double, effOut: Double, span: Int)]
        let overflowAssignments: [(entryIdx: Int, effIn: Double, effOut: Double, startSec: Double)]
        let filledCagesCount: Int
        let primaryUniqueCount: Int
        let subsegmentCount: Int
        let averageCageDurationSeconds: Double
        let availableCagesDurationSeconds: Double
        let singleSliceEstimatedSeconds: Double
        let singleSliceEstimatedCount: Int
        let multiSliceEstimatedSeconds: Double
        let multiSliceEstimatedCount: Int
    }

    private func estimateSelectionPacing(
        pool: [AutoFillPoolEntry],
        allCages: [RhythmicCage],
        unlockedCages: [RhythmicCage]
    ) -> (avgCage: Double, availDur: Double, singleSec: Double, singleCount: Int, multiSec: Double, multiCount: Int) {
        let avgCage = allCages.isEmpty
            ? 0.0
            : allCages.reduce(0.0) { $0 + max(0.0, $1.endSeconds - $1.startSeconds) } / Double(allCages.count)
        let availDur = unlockedCages.reduce(0.0) { $0 + max(0.0, $1.endSeconds - $1.startSeconds) }
        guard avgCage > 0.02 else {
            return (avgCage, availDur, 0.0, 0, 0.0, 0)
        }

        let pacingDur = max(0.04, avgCage)
        var singleSec = 0.0
        var singleCount = 0
        var multiSec = 0.0
        var multiCount = 0

        for entry in pool {
            if entry.effectivePriority == 4 {
                // Le clip P4 (dialogo/intera) vanno mantenute intere as they are.
                let fullDur = entry.freeRanges.reduce(0.0) { $0 + max(0.0, $1.end - $1.start) }
                guard fullDur >= 0.04 else { continue }
                if !entry.pass1Used {
                    singleSec += fullDur
                    singleCount += 1
                }
                multiSec += fullDur
                multiCount += 1
            } else {
                // 1) Stima a singolo spezzone per clip (rispettando eventuali clip più corte della gabbia media)
                if !entry.pass1Used {
                    let bestRangeDur = entry.freeRanges.map { max(0.0, $0.end - $0.start) }.max() ?? 0.0
                    if bestRangeDur >= 0.04 {
                        singleSec += min(bestRangeDur, pacingDur)
                        singleCount += 1
                    }
                }

                // 2) Stima multi-spezzone su tutti i segmenti disponibili dove la durata lo consente
                for range in entry.freeRanges {
                    var rem = max(0.0, range.end - range.start)
                    guard rem >= 0.04 else { continue }
                    var slicesInRange = 0
                    while rem >= pacingDur - 0.02 {
                        let step = min(pacingDur, rem)
                        multiSec += step
                        multiCount += 1
                        slicesInRange += 1
                        rem -= step
                        if rem < 0.10 {
                            rem = 0.0
                            break
                        }
                    }
                    if rem >= (slicesInRange == 0 ? 0.04 : 0.10) {
                        multiSec += rem
                        multiCount += 1
                    }
                }
            }
        }

        return (avgCage, availDur, singleSec, singleCount, multiSec, multiCount)
    }

    private func subtractUsedRange(
        _ used: (start: Double, end: Double),
        from ranges: [(start: Double, end: Double)]
    ) -> [(start: Double, end: Double)] {
        var next: [(start: Double, end: Double)] = []
        for r in ranges {
            if used.end <= r.start + 0.02 || used.start >= r.end - 0.02 {
                next.append(r)
                continue
            }
            if used.start - r.start >= 0.10 {
                next.append((r.start, used.start))
            }
            if r.end - used.end >= 0.10 {
                next.append((used.end, r.end))
            }
        }
        return next
    }

    private func consumeBestSlice(
        in entry: inout AutoFillPoolEntry,
        neededDur: Double,
        allowShortSlices: Bool = false
    ) -> (effIn: Double, effOut: Double)? {
        guard neededDur > 0.02 else { return nil }
        let markers = entry.clip.markers

        var bestRangeIdx: Int? = nil
        var bestChosenIn: Double = 0
        var bestChosenOut: Double = 0
        var foundWithMarker = false

        for (idx, r) in entry.freeRanges.enumerated() {
            let rDur = r.end - r.start
            guard rDur >= neededDur - 0.02 else { continue }
            let actualDur = min(neededDur, rDur)

            let markersInRange = markers.filter { $0 >= r.start - 0.01 && $0 <= r.end + 0.01 }
            if !markersInRange.isEmpty {
                let rMid = (r.start + r.end) * 0.5
                let chosenMarker = markersInRange.min(by: { abs($0 - rMid) < abs($1 - rMid) }) ?? markersInRange[0]
                let desiredIn = chosenMarker - actualDur * 0.5
                let effIn = min(r.end - actualDur, max(r.start, desiredIn))
                bestRangeIdx = idx
                bestChosenIn = effIn
                bestChosenOut = effIn + actualDur
                foundWithMarker = true
                break
            } else if !foundWithMarker && bestRangeIdx == nil {
                bestRangeIdx = idx
                bestChosenIn = r.start
                bestChosenOut = r.start + actualDur
            }
        }

        // Modalità inclusiva: se nessun range copre l'intera gabbia, usa comunque lo spezzone disponibile lasciando il resto della gabbia vuoto
        if bestRangeIdx == nil && allowShortSlices {
            var bestShortScore = -1.0
            for (idx, r) in entry.freeRanges.enumerated() {
                let rDur = r.end - r.start
                guard rDur >= 0.04 else { continue }
                let hasMarker = markers.contains { $0 >= r.start - 0.01 && $0 <= r.end + 0.01 }
                let score = rDur + (hasMarker ? 1000.0 : 0.0)
                if score > bestShortScore {
                    bestShortScore = score
                    bestRangeIdx = idx
                    bestChosenIn = r.start
                    bestChosenOut = min(r.end, r.start + neededDur)
                }
            }
        }

        guard bestRangeIdx != nil else { return nil }
        entry.freeRanges = subtractUsedRange((bestChosenIn, bestChosenOut), from: entry.freeRanges)
        return (bestChosenIn, bestChosenOut)
    }

    private func planAutoFill(
        allCages: [RhythmicCage],
        selectionClips: [TimelineClip],
        selectionAudioClips: [TimelineClip],
        targetTrackIndex: Int,
        orderMode: AutoFillOrderMode,
        startFromPlayhead: Double?,
        fillScope: AutoFillTargetScope,
        overflowMode: AutoFillOverflowMode = .excludeRemaining,
        deterministicPreview: Bool
    ) -> AutoFillPlan {
        // Scegli gabbie bersaglio (dalla prima oppure dalla gabbia sotto la testina inclusa)
        let targetCages: [RhythmicCage]
        if let ph = startFromPlayhead {
            targetCages = allCages.filter { $0.endSeconds > ph + 0.02 }
        } else {
            targetCages = allCages
        }

        let startAnchorSec = targetCages.first?.startSeconds ?? 0.0
        let existingClips = targetTrackIndex < videoTracks.count ? videoTracks[targetTrackIndex].clips : []

        var preservedClips: [TimelineClip] = []
        var replacedClips: [TimelineClip] = []
        for clip in existingClips {
            let cEnd = CMTimeGetSeconds(clip.timelineEnd)
            let isBeforeWindow = (startFromPlayhead != nil) && (cEnd <= startAnchorSec + 0.02)
            let keepClip = (fillScope == .emptyCagesOnly) || clip.isEffectivelyLocked || isBeforeWindow
            if keepClip {
                preservedClips.append(clip)
            } else {
                replacedClips.append(clip)
            }
        }

        // Classifica gabbie occupate da clip preservate (bloccate o prima della testina) vs libere
        var unlockedCages: [RhythmicCage] = []
        var lockedCagesCount = 0
        for cage in targetCages {
            let isOccupied = preservedClips.contains { preserved in
                let pStart = CMTimeGetSeconds(preserved.timelineStart)
                let pEnd = CMTimeGetSeconds(preserved.timelineEnd)
                return min(pEnd, cage.endSeconds) - max(pStart, cage.startSeconds) > 0.02
            }
            if isOccupied {
                lockedCagesCount += 1
            } else {
                unlockedCages.append(cage)
            }
        }

        // Considera anche tutte le clip presenti sulle altre tracce video: nessuno spezzone già in timeline deve essere riutilizzato
        var otherTrackClips: [TimelineClip] = []
        for (tIdx, track) in videoTracks.enumerated() where tIdx != targetTrackIndex {
            otherTrackClips.append(contentsOf: track.clips)
        }
        let allExistingTimelineClips = preservedClips + otherTrackClips

        // Costruisci pool dalle clip della Selezione, sottraendo gli spezzoni già presenti su qualsiasi traccia video
        var pool: [AutoFillPoolEntry] = []
        for sClip in selectionClips {
            let maxDur = CMTimeGetSeconds(sClip.mediaItem.duration)
            let origIn = max(0.0, CMTimeGetSeconds(sClip.sourceIn))
            let rawOut = CMTimeGetSeconds(sClip.sourceOut)
            let origOut = min(maxDur, max(origIn, rawOut))
            guard origOut - origIn > 0.05 else { continue }

            var freeRanges: [(start: Double, end: Double)] = [(origIn, origOut)]
            var usedBeforeOrLockedCount = 0
            for existing in allExistingTimelineClips where existing.mediaItem.id == sClip.mediaItem.id {
                let pIn = CMTimeGetSeconds(existing.sourceIn)
                let pOut = CMTimeGetSeconds(existing.sourceOut)
                if min(pOut, origOut) - max(pIn, origIn) > 0.02 {
                    usedBeforeOrLockedCount += 1
                }
                freeRanges = subtractUsedRange((pIn, pOut), from: freeRanges)
            }
            guard !freeRanges.isEmpty else { continue }

            let prio = (1...4).contains(sClip.priority ?? 1) ? (sClip.priority ?? 1) : 1
            let hasAudioInSel: Bool
            if !selectionAudioClips.isEmpty {
                hasAudioInSel = sClip.mediaItem.hasAudio && selectionAudioClips.contains { a in
                    if let lId = sClip.linkGroupId, a.linkGroupId == lId { return true }
                    return a.mediaItem.id == sClip.mediaItem.id &&
                           abs(CMTimeGetSeconds(a.timelineStart) - CMTimeGetSeconds(sClip.timelineStart)) < 0.05
                }
            } else {
                hasAudioInSel = sClip.mediaItem.hasAudio
            }

            pool.append(AutoFillPoolEntry(
                clip: sClip,
                effectivePriority: prio,
                hasAudio: hasAudioInSel,
                selectionOriginIn: origIn,
                selectionOriginOut: origOut,
                freeRanges: freeRanges,
                pass1Used: usedBeforeOrLockedCount > 0,
                slicesTaken: usedBeforeOrLockedCount
            ))
        }

        let pacingStats = estimateSelectionPacing(pool: pool, allCages: allCages, unlockedCages: unlockedCages)

        guard !unlockedCages.isEmpty && !pool.isEmpty else {
            return AutoFillPlan(
                targetCages: targetCages,
                unlockedCages: unlockedCages,
                lockedCagesCount: lockedCagesCount,
                startAnchorSec: startAnchorSec,
                preservedClips: preservedClips,
                replacedClips: replacedClips,
                pool: pool,
                assignments: [],
                overflowAssignments: [],
                filledCagesCount: 0,
                primaryUniqueCount: 0,
                subsegmentCount: 0,
                averageCageDurationSeconds: pacingStats.avgCage,
                availableCagesDurationSeconds: pacingStats.availDur,
                singleSliceEstimatedSeconds: pacingStats.singleSec,
                singleSliceEstimatedCount: pacingStats.singleCount,
                multiSliceEstimatedSeconds: pacingStats.multiSec,
                multiSliceEstimatedCount: pacingStats.multiCount
            )
        }

        let allowShortSlices = (orderMode == .inclusive)
        let workingOrder: [Int]
        switch (orderMode, deterministicPreview) {
        case (.chronological, _), (.random, true), (.chronologicalRandom, _), (.inclusive, _):
            workingOrder = Array(0..<pool.count)
        case (.random, false):
            let p4 = (0..<pool.count).filter { pool[$0].effectivePriority == 4 }.shuffled()
            let p3 = (0..<pool.count).filter { pool[$0].effectivePriority == 3 }.shuffled()
            let p2 = (0..<pool.count).filter { pool[$0].effectivePriority == 2 }.shuffled()
            let p1 = (0..<pool.count).filter { pool[$0].effectivePriority == 1 }.shuffled()
            workingOrder = p4 + p3 + p2 + p1
        }

        var assignedPerCage: [Int: (entryIdx: Int, effIn: Double, effOut: Double, span: Int)] = [:]
        var occupiedSlots: Set<Int> = []
        var unfilledSlotIndices: [Int] = []
        var primaryUniqueCount = 0
        var subsegmentCount = 0

        func hasFittingMarker(in entry: AutoFillPoolEntry, neededDur: Double) -> Bool {
            guard !entry.clip.markers.isEmpty else { return false }
            let minReq = allowShortSlices ? 0.04 : (neededDur - 0.02)
            return entry.freeRanges.contains { r in
                guard (r.end - r.start) >= minReq else { return false }
                return entry.clip.markers.contains { $0 >= r.start - 0.01 && $0 <= r.end + 0.01 }
            }
        }

        func maxAvailableDuration(in entry: AutoFillPoolEntry) -> Double {
            entry.freeRanges.map { $0.end - $0.start }.max() ?? 0.0
        }

        // PASS 0 (Priorità 4 — Da mantenere totale): inserita intera dall'inizio della prima gabbia libera che la contiene senza tagli e senza colpire clip bloccate; eventuale coda dell'ultima gabbia resta vuota.
        // In modalità cronologiche (.chronological / .chronologicalRandom), rispetta la posizione proporzionale della clip nella Selezione invece di spostarla in testa.
        let lastTargetEndSec = targetCages.last?.endSeconds ?? 0.0
        var placedTier4Anchors: [(poolIdx: Int, startSlot: Int, endSlot: Int)] = []

        func validTier4CoveredSlots(at slotIdx: Int, fullDur: Double) -> [Int]? {
            guard slotIdx >= 0, slotIdx < unlockedCages.count, !occupiedSlots.contains(slotIdx) else { return nil }
            let startSec = unlockedCages[slotIdx].startSeconds
            let endSec = startSec + fullDur
            guard endSec <= lastTargetEndSec + 0.05 else { return nil }

            let hitsPreserved = preservedClips.contains { preserved in
                let pStart = CMTimeGetSeconds(preserved.timelineStart)
                let pEnd = CMTimeGetSeconds(preserved.timelineEnd)
                return min(pEnd, endSec) - max(pStart, startSec) > 0.02
            }
            guard !hitsPreserved else { return nil }

            let coveredSlots = unlockedCages.indices.filter { uIdx in
                let uCage = unlockedCages[uIdx]
                return min(uCage.endSeconds, endSec) - max(uCage.startSeconds, startSec) > 0.02
            }
            guard coveredSlots.contains(slotIdx), coveredSlots.allSatisfy({ !occupiedSlots.contains($0) }) else {
                return nil
            }
            return coveredSlots
        }

        if orderMode == .chronologicalRandom || orderMode == .chronological {
            let nonP4Eligible = (0..<pool.count).filter {
                pool[$0].effectivePriority != 4 && !pool[$0].pass1Used && maxAvailableDuration(in: pool[$0]) >= 0.05
            }
            let totalNonP4 = max(1, nonP4Eligible.count)
            let avgCageDur = max(0.15, unlockedCages.map(\.durationSeconds).reduce(0.0, +) / Double(max(1, unlockedCages.count)))
            var minAllowedStartSlot = 0

            for idx in workingOrder where pool[idx].effectivePriority == 4 && !pool[idx].pass1Used {
                let entry = pool[idx]
                let fullDur = entry.selectionOriginOut - entry.selectionOriginIn
                guard fullDur > 0.05 else { continue }
                let intactSource = entry.freeRanges.contains {
                    $0.start <= entry.selectionOriginIn + 0.02 && $0.end >= entry.selectionOriginOut - 0.02
                }
                guard intactSource else { continue }

                let beforeCount = nonP4Eligible.filter { $0 < idx }.count
                let afterCount = totalNonP4 - beforeCount
                let approxSpan = max(1, Int((fullDur / avgCageDur).rounded()))
                let availableStartSpan = max(0, unlockedCages.count - approxSpan)
                var idealSlot = Int(((Double(beforeCount) / Double(totalNonP4)) * Double(availableStartSpan)).rounded())
                if nonP4Eligible.count >= unlockedCages.count {
                    idealSlot = min(idealSlot, beforeCount)
                    idealSlot = max(idealSlot, availableStartSpan - afterCount)
                }
                idealSlot = max(minAllowedStartSlot, min(unlockedCages.count - 1, idealSlot))

                var bestCandidate: (slot: Int, covered: [Int], dist: Int)? = nil
                for slotIdx in minAllowedStartSlot..<unlockedCages.count {
                    if let covered = validTier4CoveredSlots(at: slotIdx, fullDur: fullDur) {
                        let dist = abs(slotIdx - idealSlot)
                        if bestCandidate == nil || dist < bestCandidate!.dist {
                            bestCandidate = (slotIdx, covered, dist)
                        }
                    }
                }

                if let chosen = bestCandidate {
                    occupiedSlots.formUnion(chosen.covered)
                    assignedPerCage[chosen.slot] = (idx, entry.selectionOriginIn, entry.selectionOriginOut, max(1, chosen.covered.count))
                    pool[idx].pass1Used = true
                    pool[idx].slicesTaken += 1
                    pool[idx].freeRanges = []
                    primaryUniqueCount += 1
                    let maxEndSlot = chosen.covered.max() ?? chosen.slot
                    placedTier4Anchors.append((poolIdx: idx, startSlot: chosen.slot, endSlot: maxEndSlot))
                    minAllowedStartSlot = maxEndSlot + 1
                }
            }
        } else if orderMode != .inclusive {
            for idx in workingOrder where pool[idx].effectivePriority == 4 && !pool[idx].pass1Used {
                let entry = pool[idx]
                let fullDur = entry.selectionOriginOut - entry.selectionOriginIn
                guard fullDur > 0.05 else { continue }
                let intactSource = entry.freeRanges.contains {
                    $0.start <= entry.selectionOriginIn + 0.02 && $0.end >= entry.selectionOriginOut - 0.02
                }
                guard intactSource else { continue }

                for (slotIdx, _) in unlockedCages.enumerated() where !occupiedSlots.contains(slotIdx) {
                    if let coveredSlots = validTier4CoveredSlots(at: slotIdx, fullDur: fullDur) {
                        occupiedSlots.formUnion(coveredSlots)
                        assignedPerCage[slotIdx] = (idx, entry.selectionOriginIn, entry.selectionOriginOut, max(1, coveredSlots.count))
                        pool[idx].pass1Used = true
                        pool[idx].slicesTaken += 1
                        pool[idx].freeRanges = []
                        primaryUniqueCount += 1
                        break
                    }
                }
            }
        }

        // PASS 1: 1 spezzone per clip (nessuna ripetizione), priorità 1 -> 2 -> 3 + marcatori
        if orderMode == .inclusive {
            // In "Tutte le Clip", posiziona ogni clip sequenzialmente nell'ordine esatto della Selezione:
            // le clip di 4ª priorità restano integre (senza tagli), le altre riempiono la gabbia corrente.
            var nextSlot = 0
            for idx in workingOrder {
                while nextSlot < unlockedCages.count && occupiedSlots.contains(nextSlot) {
                    nextSlot += 1
                }
                guard nextSlot < unlockedCages.count else { break }
                guard !pool[idx].pass1Used else { continue }

                if pool[idx].effectivePriority == 4 {
                    let entry = pool[idx]
                    let fullDur = entry.selectionOriginOut - entry.selectionOriginIn
                    guard fullDur > 0.05 else { continue }
                    let intactSource = entry.freeRanges.contains {
                        $0.start <= entry.selectionOriginIn + 0.02 && $0.end >= entry.selectionOriginOut - 0.02
                    }
                    guard intactSource else { continue }

                    var placedP4 = false
                    for slotIdx in nextSlot..<unlockedCages.count where !occupiedSlots.contains(slotIdx) {
                        if let covered = validTier4CoveredSlots(at: slotIdx, fullDur: fullDur) {
                            occupiedSlots.formUnion(covered)
                            assignedPerCage[slotIdx] = (idx, entry.selectionOriginIn, entry.selectionOriginOut, max(1, covered.count))
                            pool[idx].pass1Used = true
                            pool[idx].slicesTaken += 1
                            pool[idx].freeRanges = []
                            primaryUniqueCount += 1
                            nextSlot = (covered.max() ?? slotIdx) + 1
                            placedP4 = true
                            break
                        }
                    }
                    if !placedP4 && overflowMode == .appendRemaining && (unlockedCages[nextSlot].startSeconds + fullDur > lastTargetEndSec + 0.05) {
                        break
                    }
                } else {
                    let neededDur = unlockedCages[nextSlot].durationSeconds
                    if let slice = consumeBestSlice(in: &pool[idx], neededDur: neededDur, allowShortSlices: true) {
                        pool[idx].pass1Used = true
                        pool[idx].slicesTaken += 1
                        occupiedSlots.insert(nextSlot)
                        assignedPerCage[nextSlot] = (idx, slice.effIn, slice.effOut, 1)
                        primaryUniqueCount += 1
                        nextSlot += 1
                    }
                }
            }
            for slotIdx in unlockedCages.indices where !occupiedSlots.contains(slotIdx) {
                unfilledSlotIndices.append(slotIdx)
            }
        } else if orderMode == .chronologicalRandom {
            let sortedAnchors = placedTier4Anchors.sorted { $0.startSlot < $1.startSlot }
            struct ChronSegment {
                let slots: [Int]
                let poolStartIdx: Int
                let poolEndIdx: Int
                let anchorFirst: Bool
                let anchorLast: Bool
            }

            var segments: [ChronSegment] = []
            if sortedAnchors.isEmpty {
                let rem = unlockedCages.indices.filter { !occupiedSlots.contains($0) }
                if !rem.isEmpty {
                    segments.append(ChronSegment(slots: rem, poolStartIdx: 0, poolEndIdx: pool.count, anchorFirst: true, anchorLast: true))
                }
            } else {
                var prevSlotBound = 0
                var prevPoolBound = 0
                for (aIdx, anchor) in sortedAnchors.enumerated() {
                    let segSlots = (prevSlotBound..<anchor.startSlot).filter { !occupiedSlots.contains($0) }
                    segments.append(ChronSegment(
                        slots: segSlots,
                        poolStartIdx: prevPoolBound,
                        poolEndIdx: anchor.poolIdx,
                        anchorFirst: (aIdx == 0),
                        anchorLast: false
                    ))
                    prevSlotBound = anchor.endSlot + 1
                    prevPoolBound = anchor.poolIdx + 1
                }
                let tailSlots = (prevSlotBound..<unlockedCages.count).filter { !occupiedSlots.contains($0) }
                segments.append(ChronSegment(
                    slots: tailSlots,
                    poolStartIdx: prevPoolBound,
                    poolEndIdx: pool.count,
                    anchorFirst: false,
                    anchorLast: true
                ))
            }

            func sampleSegment(eligible: [Int], seg: ChronSegment) -> [Int] {
                let remainingCount = seg.slots.count
                guard remainingCount > 0, !eligible.isEmpty else { return [] }
                if eligible.count <= remainingCount {
                    return eligible
                }

                let firstCageDur = unlockedCages[seg.slots.first!].durationSeconds
                let lastCageDur = unlockedCages[seg.slots.last!].durationSeconds
                let minCageDur = seg.slots.map { unlockedCages[$0].durationSeconds }.min() ?? 0.1

                var chosenSet: Set<Int> = []
                if seg.anchorFirst, remainingCount >= 1 {
                    if let f = eligible.first(where: { maxAvailableDuration(in: pool[$0]) >= firstCageDur - 0.02 }) ?? eligible.first {
                        chosenSet.insert(f)
                    }
                }
                if seg.anchorLast, remainingCount >= (seg.anchorFirst ? 2 : 1) {
                    if let l = eligible.last(where: { !chosenSet.contains($0) && maxAvailableDuration(in: pool[$0]) >= lastCageDur - 0.02 })
                        ?? eligible.last(where: { !chosenSet.contains($0) }) {
                        chosenSet.insert(l)
                    }
                }

                var needed = remainingCount - chosenSet.count
                for tier in [3, 2, 1] where needed > 0 {
                    for requireMarker in [true, false] where needed > 0 {
                        let bucket = eligible.filter { idx in
                            guard !chosenSet.contains(idx), pool[idx].effectivePriority == tier else { return false }
                            return hasFittingMarker(in: pool[idx], neededDur: minCageDur) == requireMarker
                        }
                        guard !bucket.isEmpty else { continue }
                        if bucket.count <= needed {
                            chosenSet.formUnion(bucket)
                            needed -= bucket.count
                        } else {
                            for i in 0..<needed {
                                let lo = (i * bucket.count) / needed
                                let hi = max(lo + 1, ((i + 1) * bucket.count) / needed)
                                let pickPos = deterministicPreview ? (lo + (hi - 1 - lo) / 2) : Int.random(in: lo..<hi)
                                chosenSet.insert(bucket[pickPos])
                            }
                            needed = 0
                        }
                    }
                }
                return chosenSet.sorted()
            }

            for seg in segments where !seg.slots.isEmpty {
                var segEligible = (seg.poolStartIdx..<seg.poolEndIdx).filter { idx in
                    pool[idx].effectivePriority != 4 &&
                    !pool[idx].pass1Used &&
                    maxAvailableDuration(in: pool[idx]) >= 0.05
                }
                if segEligible.isEmpty {
                    segEligible = (0..<pool.count).filter { idx in
                        pool[idx].effectivePriority != 4 &&
                        !pool[idx].pass1Used &&
                        maxAvailableDuration(in: pool[idx]) >= 0.05
                    }
                }

                let sampledOrder = sampleSegment(eligible: segEligible, seg: seg)
                var sampleCursor = 0
                var deferredSampleIndices: [Int] = []

                for slotIdx in seg.slots {
                    let cage = unlockedCages[slotIdx]
                    let neededDur = cage.durationSeconds
                    var matched = false

                    while sampleCursor < sampledOrder.count {
                        let candidateIdx = sampledOrder[sampleCursor]
                        sampleCursor += 1
                        if !pool[candidateIdx].pass1Used,
                           let slice = consumeBestSlice(in: &pool[candidateIdx], neededDur: neededDur) {
                            pool[candidateIdx].pass1Used = true
                            pool[candidateIdx].slicesTaken += 1
                            occupiedSlots.insert(slotIdx)
                            assignedPerCage[slotIdx] = (candidateIdx, slice.effIn, slice.effOut, 1)
                            primaryUniqueCount += 1
                            matched = true
                            break
                        } else if !pool[candidateIdx].pass1Used {
                            deferredSampleIndices.append(candidateIdx)
                        }
                    }

                    if !matched {
                        for candidateIdx in deferredSampleIndices where !pool[candidateIdx].pass1Used {
                            if let slice = consumeBestSlice(in: &pool[candidateIdx], neededDur: neededDur) {
                                pool[candidateIdx].pass1Used = true
                                pool[candidateIdx].slicesTaken += 1
                                occupiedSlots.insert(slotIdx)
                                assignedPerCage[slotIdx] = (candidateIdx, slice.effIn, slice.effOut, 1)
                                primaryUniqueCount += 1
                                matched = true
                                break
                            }
                        }
                    }

                    if !matched {
                        unfilledSlotIndices.append(slotIdx)
                    }
                }
            }
        } else {
            // Se `.chronological` o `.inclusive` ha ancore Priorità 4 posizionate nella timeline, preferisci prima le clip nella finestra cronologica corrispondente
            let sortedAnchors = (orderMode == .chronological || orderMode == .inclusive) ? placedTier4Anchors.sorted { $0.startSlot < $1.startSlot } : []
            func preferredOrder(forSlot slotIdx: Int) -> [Int] {
                guard !sortedAnchors.isEmpty else { return workingOrder }
                let anchorBefore = sortedAnchors.last(where: { $0.endSlot < slotIdx })
                let anchorAfter = sortedAnchors.first(where: { $0.startSlot > slotIdx })
                let lo = (anchorBefore?.poolIdx ?? -1) + 1
                let hi = anchorAfter?.poolIdx ?? pool.count
                let inWindow = workingOrder.filter { $0 >= lo && $0 < hi }
                let outsideWindow = workingOrder.filter { $0 < lo || $0 >= hi }
                return inWindow + outsideWindow
            }

            for (slotIdx, cage) in unlockedCages.enumerated() where !occupiedSlots.contains(slotIdx) {
                let neededDur = cage.durationSeconds
                var matched = false
                let orderedForSlot = preferredOrder(forSlot: slotIdx)

                if orderMode == .inclusive {
                    for idx in orderedForSlot {
                        guard pool[idx].effectivePriority != 4, !pool[idx].pass1Used else { continue }
                        if let slice = consumeBestSlice(in: &pool[idx], neededDur: neededDur, allowShortSlices: allowShortSlices) {
                            pool[idx].pass1Used = true
                            pool[idx].slicesTaken += 1
                            occupiedSlots.insert(slotIdx)
                            assignedPerCage[slotIdx] = (idx, slice.effIn, slice.effOut, 1)
                            primaryUniqueCount += 1
                            matched = true
                            break
                        }
                    }
                } else {
                    for tier in [3, 2, 1] {
                        for requireMarker in [true, false] {
                            for idx in orderedForSlot {
                                guard pool[idx].effectivePriority == tier, !pool[idx].pass1Used else { continue }
                                if requireMarker && !hasFittingMarker(in: pool[idx], neededDur: neededDur) { continue }
                                if let slice = consumeBestSlice(in: &pool[idx], neededDur: neededDur, allowShortSlices: allowShortSlices) {
                                    pool[idx].pass1Used = true
                                    pool[idx].slicesTaken += 1
                                    occupiedSlots.insert(slotIdx)
                                    assignedPerCage[slotIdx] = (idx, slice.effIn, slice.effOut, 1)
                                    primaryUniqueCount += 1
                                    matched = true
                                    break
                                }
                            }
                            if matched { break }
                        }
                        if matched { break }
                    }
                }

                if !matched {
                    unfilledSlotIndices.append(slotIdx)
                }
            }
        }

        // PASS 2: Sottospezzoni non sovrapposti se restano gabbie vuote (mai Priorità 4)
        let skipRepeatSubsegmentsForOverflow = (orderMode == .inclusive && overflowMode == .appendRemaining && workingOrder.contains(where: { !pool[$0].pass1Used }))
        if !unfilledSlotIndices.isEmpty && !skipRepeatSubsegmentsForOverflow {
            for slotIdx in unfilledSlotIndices {
                let cage = unlockedCages[slotIdx]
                let neededDur = cage.durationSeconds
                var matched = false

                let tierBatches: [Int] = (orderMode == .inclusive) ? [0] : [3, 2, 1]
                for tier in tierBatches {
                    let candidates = workingOrder
                        .filter { idx in
                            orderMode == .inclusive
                                ? pool[idx].effectivePriority != 4
                                : pool[idx].effectivePriority == tier
                        }
                        .sorted { lhs, rhs in
                            let lhsUnused = !pool[lhs].pass1Used
                            let rhsUnused = !pool[rhs].pass1Used
                            if lhsUnused != rhsUnused {
                                return lhsUnused && !rhsUnused
                            }
                            if orderMode != .inclusive {
                                let lhsHasMarker = hasFittingMarker(in: pool[lhs], neededDur: neededDur)
                                let rhsHasMarker = hasFittingMarker(in: pool[rhs], neededDur: neededDur)
                                if lhsHasMarker != rhsHasMarker {
                                    return lhsHasMarker && !rhsHasMarker
                                }
                            }
                            return pool[lhs].slicesTaken < pool[rhs].slicesTaken
                        }

                    for idx in candidates {
                        if let slice = consumeBestSlice(in: &pool[idx], neededDur: neededDur, allowShortSlices: allowShortSlices) {
                            pool[idx].slicesTaken += 1
                            occupiedSlots.insert(slotIdx)
                            assignedPerCage[slotIdx] = (idx, slice.effIn, slice.effOut, 1)
                            subsegmentCount += 1
                            matched = true
                            break
                        }
                    }
                    if matched { break }
                }
            }
        }

        var assignments: [(cage: RhythmicCage, entryIdx: Int, effIn: Double, effOut: Double, span: Int)] = []
        for (slotIdx, cage) in unlockedCages.enumerated() {
            if let match = assignedPerCage[slotIdx] {
                assignments.append((cage, match.entryIdx, match.effIn, match.effOut, match.span))
            }
        }

        var overflowAssignments: [(entryIdx: Int, effIn: Double, effOut: Double, startSec: Double)] = []
        if overflowMode == .appendRemaining && orderMode == .inclusive {
            let maxPreservedEnd = preservedClips.map { CMTimeGetSeconds($0.timelineEnd) }.max() ?? 0.0
            let maxAssignedEnd = assignments.map { $0.cage.startSeconds + ($0.effOut - $0.effIn) }.max() ?? 0.0
            var appendCursorSec = max(lastTargetEndSec, max(maxPreservedEnd, maxAssignedEnd))

            for idx in workingOrder where !pool[idx].pass1Used {
                let entry = pool[idx]
                if entry.effectivePriority == 4 {
                    let dur = entry.selectionOriginOut - entry.selectionOriginIn
                    guard dur > 0.04 else { continue }
                    overflowAssignments.append((idx, entry.selectionOriginIn, entry.selectionOriginOut, appendCursorSec))
                    appendCursorSec += dur
                    pool[idx].pass1Used = true
                    primaryUniqueCount += 1
                } else if let firstRange = entry.freeRanges.first, (firstRange.end - firstRange.start) > 0.04 {
                    overflowAssignments.append((idx, firstRange.start, firstRange.end, appendCursorSec))
                    appendCursorSec += (firstRange.end - firstRange.start)
                    pool[idx].pass1Used = true
                    primaryUniqueCount += 1
                }
            }
        }

        return AutoFillPlan(
            targetCages: targetCages,
            unlockedCages: unlockedCages,
            lockedCagesCount: lockedCagesCount,
            startAnchorSec: startAnchorSec,
            preservedClips: preservedClips,
            replacedClips: replacedClips,
            pool: pool,
            assignments: assignments,
            overflowAssignments: overflowAssignments,
            filledCagesCount: occupiedSlots.count,
            primaryUniqueCount: primaryUniqueCount,
            subsegmentCount: subsegmentCount,
            averageCageDurationSeconds: pacingStats.avgCage,
            availableCagesDurationSeconds: pacingStats.availDur,
            singleSliceEstimatedSeconds: pacingStats.singleSec,
            singleSliceEstimatedCount: pacingStats.singleCount,
            multiSliceEstimatedSeconds: pacingStats.multiSec,
            multiSliceEstimatedCount: pacingStats.multiCount
        )
    }

    private func autoFillCagesCore(
        withTimelineClips selectionClips: [TimelineClip],
        selectionAudioClips: [TimelineClip],
        targetTrackIndex: Int,
        overrideCages: [RhythmicCage]?,
        orderMode: AutoFillOrderMode,
        startFromPlayhead: Double?,
        fillScope: AutoFillTargetScope,
        overflowMode: AutoFillOverflowMode = .excludeRemaining
    ) -> AutoFillResult {
        let allCages = overrideCages ?? activeCageIntervals()
        guard !allCages.isEmpty else {
            DebugLogger.shared.log("Nessuna gabbia ritmata presente. Esegui prima Beat Finder su una traccia audio.", level: .warning)
            return AutoFillResult(filledCount: 0, totalUnlockedCages: 0, lockedCagesCount: 0, primaryUniqueCount: 0, subsegmentCount: 0, remainingEmptyCages: 0, movedAudioToA2: false)
        }
        guard !selectionClips.isEmpty else {
            DebugLogger.shared.log("La selezione è vuota: aggiungi prima delle clip alla Selezione.", level: .warning)
            return AutoFillResult(filledCount: 0, totalUnlockedCages: allCages.count, lockedCagesCount: 0, primaryUniqueCount: 0, subsegmentCount: 0, remainingEmptyCages: allCages.count, movedAudioToA2: false)
        }

        ensureVideoTrack(id: targetTrackIndex)
        ensureAudioTrack(id: 0)

        let plan = planAutoFill(
            allCages: allCages,
            selectionClips: selectionClips,
            selectionAudioClips: selectionAudioClips,
            targetTrackIndex: targetTrackIndex,
            orderMode: orderMode,
            startFromPlayhead: startFromPlayhead,
            fillScope: fillScope,
            overflowMode: overflowMode,
            deterministicPreview: false
        )

        // Preserva clip bloccate o precedenti alla gabbia di partenza (o tutte se `emptyCagesOnly`); rimuovi solo le sostituite
        let replacedLinkIds = Set(plan.replacedClips.compactMap { $0.linkGroupId })
        let preservedLinkIds = Set(plan.preservedClips.compactMap { $0.linkGroupId })

        videoTracks[targetTrackIndex].clips = plan.preservedClips

        if !replacedLinkIds.isEmpty {
            audioTracks[0].clips.removeAll { aClip in
                guard !aClip.isEffectivelyLocked else { return false }
                if let lId = aClip.linkGroupId, replacedLinkIds.contains(lId) {
                    return true
                }
                return false
            }
        }

        // Sposta tutte le tracce audio esistenti di 1 gradino verso il basso (A2->A3, A3->A4...) e poi sposta A1 -> A2
        var movedAudioToA2 = false
        let incomingHasAudio = plan.assignments.contains { targetTrackIndex == 0 && plan.pool[$0.entryIdx].hasAudio }
        if targetTrackIndex == 0 && (fillScope == .replaceUnlocked || incomingHasAudio) {
            var remainingA1: [TimelineClip] = []
            var toMoveToA2: [TimelineClip] = []
            for clip in audioTracks[0].clips {
                let linkedToPreservedV = clip.linkGroupId.map { preservedLinkIds.contains($0) } ?? false
                if clip.isEffectivelyLocked || linkedToPreservedV {
                    remainingA1.append(clip)
                } else {
                    toMoveToA2.append(clip)
                }
            }
            if !toMoveToA2.isEmpty {
                let highestExisting = max(0, audioTracks.count - 1)
                if highestExisting >= 1 {
                    for srcIdx in stride(from: highestExisting, through: 1, by: -1) {
                        guard !audioTracks[srcIdx].clips.isEmpty else { continue }
                        let destIdx = srcIdx + 1
                        guard destIdx < maxAudioTracks else { continue }
                        ensureAudioTrack(id: destIdx)
                        let movingDown = audioTracks[srcIdx].clips.map { c -> TimelineClip in
                            var updated = c
                            updated.trackIndex = destIdx
                            return updated
                        }
                        if audioTracks[destIdx].clips.isEmpty {
                            audioTracks[destIdx].clips = movingDown
                        } else {
                            for m in movingDown {
                                overwriteAndInsert(incoming: m, trackIndex: destIdx, isVideo: false)
                            }
                        }
                        audioTracks[destIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                        audioTracks[destIdx].isLocked = audioTracks[srcIdx].isLocked
                        audioTracks[destIdx].isEnabled = audioTracks[srcIdx].isEnabled
                        if let h = audioTrackHeights[srcIdx] {
                            audioTrackHeights[destIdx] = h
                        }
                        audioTracks[srcIdx].clips = []
                        audioTracks[srcIdx].isLocked = false
                        audioTracks[srcIdx].isEnabled = true
                    }
                }
                ensureAudioTrack(id: 1)
                audioTracks[0].clips = remainingA1
                let movedA2Clips = toMoveToA2.map { c -> TimelineClip in
                    var updated = c
                    updated.trackIndex = 1
                    return updated
                }
                if audioTracks[1].clips.isEmpty {
                    audioTracks[1].clips = movedA2Clips
                } else {
                    for moved in movedA2Clips {
                        overwriteAndInsert(incoming: moved, trackIndex: 1, isVideo: false)
                    }
                }
                audioTracks[1].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                movedAudioToA2 = true
            }
        }

        guard !plan.assignments.isEmpty || !plan.overflowAssignments.isEmpty else {
            onModelChanged?()
            return AutoFillResult(
                filledCount: 0,
                totalUnlockedCages: plan.unlockedCages.count,
                lockedCagesCount: plan.lockedCagesCount,
                primaryUniqueCount: 0,
                subsegmentCount: 0,
                remainingEmptyCages: plan.unlockedCages.count,
                movedAudioToA2: movedAudioToA2
            )
        }

        for item in plan.assignments {
            let entry = plan.pool[item.entryIdx]
            let sClip = entry.clip
            let effIn = CMTime(seconds: item.effIn, preferredTimescale: 600)
            let effOut = CMTime(seconds: item.effOut, preferredTimescale: 600)
            let linkId = (targetTrackIndex == 0 && entry.hasAudio) ? UUID() : nil

            let vClip = TimelineClip(
                mediaItem: sClip.mediaItem,
                sourceIn: effIn,
                sourceOut: effOut,
                timelineStart: item.cage.startTime,
                trackIndex: targetTrackIndex,
                mediaType: .video,
                orientation: sClip.orientation,
                linkGroupId: linkId,
                speed: 1.0,
                cageIndex: item.cage.index,
                span: item.span,
                markers: sClip.markers,
                priority: sClip.priority,
                isLocked: false,
                isApproved: false,
                selectionSourceIn: entry.selectionOriginIn,
                selectionSourceOut: entry.selectionOriginOut,
                colorTag: sClip.colorTag,
                volumeDb: sClip.volumeDb,
                fadeInSeconds: sClip.fadeInSeconds,
                fadeOutSeconds: sClip.fadeOutSeconds,
                voiceIsolation: sClip.voiceIsolation,
                exposureOffset: sClip.exposureOffset,
                shadows: sClip.shadows,
                highlights: sClip.highlights,
                wbTemp: sClip.wbTemp,
                wbTint: sClip.wbTint,
                contrastLum: sClip.contrastLum,
                contrastNorm: sClip.contrastNorm,
                hsvSaturation: sClip.hsvSaturation,
                transformPrimary: sClip.transformPrimary,
                transformSecondary: sClip.transformSecondary,
                stabilization: sClip.stabilization
            )
            videoTracks[targetTrackIndex].clips.append(vClip)

            if targetTrackIndex == 0, entry.hasAudio {
                let aClip = TimelineClip(
                    mediaItem: sClip.mediaItem,
                    sourceIn: effIn,
                    sourceOut: effOut,
                    timelineStart: item.cage.startTime,
                    trackIndex: 0,
                    mediaType: .audio,
                    orientation: .normal,
                    linkGroupId: linkId,
                    speed: 1.0,
                    cageIndex: item.cage.index,
                    span: item.span,
                    markers: sClip.markers,
                    priority: sClip.priority,
                    isLocked: false,
                    isApproved: false,
                    selectionSourceIn: entry.selectionOriginIn,
                    selectionSourceOut: entry.selectionOriginOut,
                    colorTag: sClip.colorTag,
                    volumeDb: sClip.volumeDb,
                    fadeInSeconds: sClip.fadeInSeconds,
                    fadeOutSeconds: sClip.fadeOutSeconds,
                    voiceIsolation: sClip.voiceIsolation
                )
                audioTracks[0].clips.append(aClip)
            }
        }

        for item in plan.overflowAssignments {
            let entry = plan.pool[item.entryIdx]
            let sClip = entry.clip
            let effIn = CMTime(seconds: item.effIn, preferredTimescale: 600)
            let effOut = CMTime(seconds: item.effOut, preferredTimescale: 600)
            let startTime = CMTime(seconds: item.startSec, preferredTimescale: 600)
            let linkId = (targetTrackIndex == 0 && entry.hasAudio) ? UUID() : nil

            let vClip = TimelineClip(
                mediaItem: sClip.mediaItem,
                sourceIn: effIn,
                sourceOut: effOut,
                timelineStart: startTime,
                trackIndex: targetTrackIndex,
                mediaType: .video,
                orientation: sClip.orientation,
                linkGroupId: linkId,
                speed: 1.0,
                cageIndex: nil,
                span: 1,
                markers: sClip.markers,
                priority: sClip.priority,
                isLocked: false,
                isApproved: false,
                selectionSourceIn: entry.selectionOriginIn,
                selectionSourceOut: entry.selectionOriginOut,
                colorTag: sClip.colorTag,
                volumeDb: sClip.volumeDb,
                fadeInSeconds: sClip.fadeInSeconds,
                fadeOutSeconds: sClip.fadeOutSeconds,
                voiceIsolation: sClip.voiceIsolation,
                exposureOffset: sClip.exposureOffset,
                shadows: sClip.shadows,
                highlights: sClip.highlights,
                wbTemp: sClip.wbTemp,
                wbTint: sClip.wbTint,
                contrastLum: sClip.contrastLum,
                contrastNorm: sClip.contrastNorm,
                hsvSaturation: sClip.hsvSaturation,
                transformPrimary: sClip.transformPrimary,
                transformSecondary: sClip.transformSecondary,
                stabilization: sClip.stabilization
            )
            videoTracks[targetTrackIndex].clips.append(vClip)

            if targetTrackIndex == 0, entry.hasAudio {
                let aClip = TimelineClip(
                    mediaItem: sClip.mediaItem,
                    sourceIn: effIn,
                    sourceOut: effOut,
                    timelineStart: startTime,
                    trackIndex: 0,
                    mediaType: .audio,
                    orientation: .normal,
                    linkGroupId: linkId,
                    speed: 1.0,
                    cageIndex: nil,
                    span: 1,
                    markers: sClip.markers,
                    priority: sClip.priority,
                    isLocked: false,
                    isApproved: false,
                    selectionSourceIn: entry.selectionOriginIn,
                    selectionSourceOut: entry.selectionOriginOut,
                    colorTag: sClip.colorTag,
                    volumeDb: sClip.volumeDb,
                    fadeInSeconds: sClip.fadeInSeconds,
                    fadeOutSeconds: sClip.fadeOutSeconds,
                    voiceIsolation: sClip.voiceIsolation
                )
                audioTracks[0].clips.append(aClip)
            }
        }

        videoTracks[targetTrackIndex].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        audioTracks[0].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        // Attiva automaticamente Modalità Montaggio a Gabbie dopo Auto-Fill
        isCageLockActive = true

        let filledCount = plan.filledCagesCount
        let remainingEmpty = max(0, plan.unlockedCages.count - filledCount)
        let modeLabel: String
        switch orderMode {
        case .chronological: modeLabel = "Cronologia"
        case .random: modeLabel = "Random"
        case .chronologicalRandom: modeLabel = "Random Cronologico"
        case .inclusive: modeLabel = "Tutte le Clip"
        }
        let scopeLabel = (fillScope == .emptyCagesOnly) ? "solo vuote" : "rigenera non spuntate"
        DebugLogger.shared.log(
            "Auto-Fill (\(modeLabel), \(scopeLabel)): \(filledCount)/\(plan.unlockedCages.count) gabbie riempite (\(plan.primaryUniqueCount) uniche, \(plan.subsegmentCount) sottospezzoni, \(plan.lockedCagesCount) preservate\(movedAudioToA2 ? ", tracce audio scalate di 1 gradino" : "")). Modalità Gabbie ATTIVA.",
            level: .info
        )
        commitTimelineChange()

        return AutoFillResult(
            filledCount: filledCount,
            totalUnlockedCages: plan.unlockedCages.count,
            lockedCagesCount: plan.lockedCagesCount,
            primaryUniqueCount: plan.primaryUniqueCount,
            subsegmentCount: plan.subsegmentCount,
            remainingEmptyCages: remainingEmpty,
            movedAudioToA2: movedAudioToA2,
            appendedCount: plan.overflowAssignments.count
        )
    }

    // MARK: - Modalità Montaggio Gabbie (Reordering, Slip, Slow-Mo 1x/2x Cage, Ripple & Roll)

    private func isCageOccupied(_ cage: RhythmicCage, by clips: [TimelineClip]) -> Bool {
        clips.contains { c in
            let s = CMTimeGetSeconds(c.timelineStart)
            let e = CMTimeGetSeconds(c.timelineEnd)
            return min(e, cage.endSeconds) - max(s, cage.startSeconds) > 0.02
        }
    }

    private func syncLinkedAudioClip(for vClip: TimelineClip, startTime: CMTime, sourceIn: CMTime, sourceOut: CMTime, speed: Double, cageIndex: Int?, span: Int) {
        guard isLinkActive, let lId = vClip.linkGroupId else { return }
        for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
            if let acIdx = audioTracks[aIdx].clips.firstIndex(where: { $0.linkGroupId == lId && !$0.isEffectivelyLocked }) {
                audioTracks[aIdx].clips[acIdx].timelineStart = startTime
                audioTracks[aIdx].clips[acIdx].sourceIn = sourceIn
                audioTracks[aIdx].clips[acIdx].sourceOut = sourceOut
                audioTracks[aIdx].clips[acIdx].speed = speed
                audioTracks[aIdx].clips[acIdx].cageIndex = cageIndex
                audioTracks[aIdx].clips[acIdx].span = span
            }
        }
    }

    /// Riordina le clip dentro le gabbie senza mai sovrascrivere: `(C1)(C2)(C3)` con `C3` -> `C2` diventa `(C1)(C3)(C2)`.
    /// Le clip `isLocked` restano inchiodate; quelle sbloccate le scavalcano.
    @discardableResult
    public func reorderClipInCages(clipId: UUID, toCageIndex targetCageIndex: Int) -> Bool {
        let activeCages = activeCageIntervals()
        guard !activeCages.isEmpty, targetCageIndex >= 0 && targetCageIndex < activeCages.count else { return false }

        guard let tIdx = videoTracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipId }) }),
              !videoTracks[tIdx].isLocked else { return false }

        videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        guard let draggedArrIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else { return false }
        let draggedClip = videoTracks[tIdx].clips[draggedArrIdx]
        guard !draggedClip.isEffectivelyLocked else { return false }

        let targetCage = activeCages[targetCageIndex]
        let lockedClips = videoTracks[tIdx].clips.filter { $0.isEffectivelyLocked }
        if isCageOccupied(targetCage, by: lockedClips) {
            DebugLogger.shared.log("Impossibile spostare nella gabbia \(targetCageIndex + 1): gabbia bloccata 🔒.", level: .warning)
            return false
        }

        var unlockedClips = videoTracks[tIdx].clips.filter { !$0.isEffectivelyLocked }
        guard let draggedUnlockedIdx = unlockedClips.firstIndex(where: { $0.id == clipId }) else { return false }

        // Preserva eventuali gabbie vuote iniziali prima della prima clip sbloccata (a meno che l'utente non stia spostando proprio lì)
        let firstUnlockedCage = unlockedClips.compactMap { resolvedCageIndex(for: $0, in: activeCages) }.min() ?? 0
        let minAllowedCage = min(firstUnlockedCage, targetCageIndex)
        let freeCages = activeCages.filter { $0.index >= minAllowedCage && !isCageOccupied($0, by: lockedClips) }
        guard !freeCages.isEmpty else { return false }

        // Trova lo slot nella sequenza di clip sbloccate corrispondente a `targetCageIndex`
        let targetSlotInUnlocked: Int
        if let freeIdx = freeCages.firstIndex(where: { $0.index == targetCageIndex }) {
            // Se esiste una clip sbloccata che occupa targetCage, prendi il suo indice ordinale
            if let occIdx = unlockedClips.firstIndex(where: { c in
                let s = CMTimeGetSeconds(c.timelineStart)
                let e = CMTimeGetSeconds(c.timelineEnd)
                return min(e, targetCage.endSeconds) - max(s, targetCage.startSeconds) > 0.02
            }) {
                targetSlotInUnlocked = occIdx
            } else {
                targetSlotInUnlocked = min(freeIdx, max(0, unlockedClips.count - 1))
            }
        } else {
            return false
        }

        if targetSlotInUnlocked == draggedUnlockedIdx {
            return false
        }

        let moved = unlockedClips.remove(at: draggedUnlockedIdx)
        unlockedClips.insert(moved, at: min(targetSlotInUnlocked, unlockedClips.count))

        // Riposiziona le clip sbloccate sequenzialmente sulle gabbie libere, saltando eventuali gabbie Lock
        var freeCursor = 0
        for i in 0..<unlockedClips.count {
            var clip = unlockedClips[i]
            let spanCount = max(1, clip.span)
            guard freeCursor < freeCages.count else { break }

            // Per multi-span assicuriamo gabbie fisicamente contigue se disponibili
            var startFreeIdx = freeCursor
            if spanCount > 1 {
                while startFreeIdx + spanCount <= freeCages.count {
                    let firstRealIdx = freeCages[startFreeIdx].index
                    let lastRealIdx = freeCages[startFreeIdx + spanCount - 1].index
                    if lastRealIdx - firstRealIdx == spanCount - 1 {
                        break
                    }
                    startFreeIdx += 1
                }
            }
            guard startFreeIdx < freeCages.count else { break }

            let startCage = freeCages[startFreeIdx]
            let endFreeIdx = min(freeCages.count - 1, startFreeIdx + spanCount - 1)
            let actualSpan: Int
            let combinedDur: Double
            if spanCount > 1 && freeCages[endFreeIdx].index - startCage.index == endFreeIdx - startFreeIdx {
                actualSpan = endFreeIdx - startFreeIdx + 1
                combinedDur = freeCages[endFreeIdx].endSeconds - startCage.startSeconds
            } else {
                actualSpan = 1
                combinedDur = startCage.durationSeconds
            }

            if clip.priority == 4 {
                updateTier4CageMetadata(&clip, atCageIndex: startCage.index, in: activeCages)
                unlockedClips[i] = clip
                let cSpd = clip.speed > 0 ? clip.speed : 1.0
                syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: cSpd, cageIndex: clip.cageIndex, span: clip.span)
                freeCursor = startFreeIdx + max(1, clip.span)
                continue
            }

            let spd = clip.speed > 0 ? clip.speed : 1.0
            let neededSource = combinedDur * spd
            let bounds = sourceBounds(for: clip)
            var newSrcIn = max(bounds.minSec, min(CMTimeGetSeconds(clip.sourceIn), bounds.maxSec))
            var newSrcOut = newSrcIn + neededSource
            if newSrcOut > bounds.maxSec {
                newSrcOut = bounds.maxSec
                newSrcIn = max(bounds.minSec, newSrcOut - neededSource)
            }

            clip.cageIndex = startCage.index
            clip.span = actualSpan
            clip.timelineStart = startCage.startTime
            clip.sourceIn = CMTime(seconds: newSrcIn, preferredTimescale: 600)
            clip.sourceOut = CMTime(seconds: newSrcOut, preferredTimescale: 600)
            unlockedClips[i] = clip
            syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: spd, cageIndex: clip.cageIndex, span: actualSpan)
            freeCursor = startFreeIdx + actualSpan
        }

        videoTracks[tIdx].clips = (lockedClips + unlockedClips).sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        audioTracks.indices.forEach { aIdx in
            audioTracks[aIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        }
        commitTimelineChange()
        DebugLogger.shared.log("Clip '\(draggedClip.mediaItem.name)' riordinata nella gabbia #\(targetCageIndex + 1).", level: .info)
        return true
    }

    /// Cancellazione di una clip con adattamento a cascata delle gabbie sbloccate (Slot Ripple)
    @discardableResult
    public func slotRippleDelete(clipId: UUID) -> Bool {
        guard let tIdx = videoTracks.firstIndex(where: { $0.clips.contains(where: { $0.id == clipId }) }),
              !videoTracks[tIdx].isLocked else {
            return false
        }
        videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        guard let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else {
            return false
        }
        guard !videoTracks[tIdx].clips[cIdx].isEffectivelyLocked else {
            DebugLogger.shared.log("Clip bloccata o approvata: sblocca prima di eliminarla.", level: .warning)
            return false
        }

        let removedClip = videoTracks[tIdx].clips.remove(at: cIdx)
        if let lId = removedClip.linkGroupId, isLinkActive {
            for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                audioTracks[aIdx].clips.removeAll { $0.linkGroupId == lId && !$0.isEffectivelyLocked }
            }
        }

        let activeCages = activeCageIntervals()
        if !activeCages.isEmpty {
            let deletedStartCage = removedClip.cageIndex ?? cageIndex(at: removedClip.timelineStart) ?? cIdx
            let lockedClips = videoTracks[tIdx].clips.filter { $0.isEffectivelyLocked }
            let freeCagesAfter = activeCages.filter { $0.index >= deletedStartCage && !isCageOccupied($0, by: lockedClips) }

            var freeCursor = 0
            for i in 0..<videoTracks[tIdx].clips.count {
                var vClip = videoTracks[tIdx].clips[i]
                guard !vClip.isEffectivelyLocked else { continue }
                let oldCageIdx = vClip.cageIndex ?? cageIndex(at: vClip.timelineStart) ?? i
                guard oldCageIdx > deletedStartCage, freeCursor < freeCagesAfter.count else { continue }

                let spanCount = max(1, vClip.span)
                let startCage = freeCagesAfter[freeCursor]
                let endIdx = min(freeCagesAfter.count - 1, freeCursor + spanCount - 1)
                let actualSpan: Int
                let combinedDur: Double
                if spanCount > 1 && freeCagesAfter[endIdx].index - startCage.index == endIdx - freeCursor {
                    actualSpan = endIdx - freeCursor + 1
                    combinedDur = freeCagesAfter[endIdx].endSeconds - startCage.startSeconds
                } else {
                    actualSpan = 1
                    combinedDur = startCage.durationSeconds
                }

                if vClip.priority == 4 {
                    updateTier4CageMetadata(&vClip, atCageIndex: startCage.index, in: activeCages)
                    videoTracks[tIdx].clips[i] = vClip
                    let cSpd = vClip.speed > 0 ? vClip.speed : 1.0
                    syncLinkedAudioClip(for: vClip, startTime: vClip.timelineStart, sourceIn: vClip.sourceIn, sourceOut: vClip.sourceOut, speed: cSpd, cageIndex: vClip.cageIndex, span: vClip.span)
                    freeCursor += max(1, vClip.span)
                    continue
                }

                let spd = vClip.speed > 0 ? vClip.speed : 1.0
                let scaledSec = combinedDur * spd
                let bounds = sourceBounds(for: vClip)
                let sIn = max(bounds.minSec, min(CMTimeGetSeconds(vClip.sourceIn), bounds.maxSec))
                let sOut = min(bounds.maxSec, sIn + scaledSec)

                vClip.cageIndex = startCage.index
                vClip.span = actualSpan
                vClip.timelineStart = startCage.startTime
                vClip.sourceIn = CMTime(seconds: sIn, preferredTimescale: 600)
                vClip.sourceOut = CMTime(seconds: sOut, preferredTimescale: 600)
                videoTracks[tIdx].clips[i] = vClip

                syncLinkedAudioClip(for: vClip, startTime: vClip.timelineStart, sourceIn: vClip.sourceIn, sourceOut: vClip.sourceOut, speed: spd, cageIndex: vClip.cageIndex, span: actualSpan)
                freeCursor += actualSpan
            }
        }

        selectedClipIds.remove(clipId)
        DebugLogger.shared.log("Clip rimossa con Slot Ripple: le clip successive sbloccate hanno preso il posto lasciando nessuno spazio.", level: .info)
        if isSelection {
            repackSelectionContiguously()
        }
        commitTimelineChange()
        return true
    }

    /// Restituisce bounds e finestre correnti per la barra flottante Slip (`Tab+Drag`) su qualsiasi clip video o audio.
    public func slipClipSelectionBounds(clipId: UUID) -> (sourceIn: Double, sourceOut: Double, sourceDur: Double, boundsMin: Double, boundsMax: Double, markers: [Double], isExtract: Bool)? {
        for track in videoTracks {
            if let clip = track.clips.first(where: { $0.id == clipId }) {
                let b = sourceBounds(for: clip)
                let sIn = max(b.minSec, min(b.maxSec, CMTimeGetSeconds(clip.sourceIn)))
                let sDur = max(0.05, min(b.maxSec - b.minSec, CMTimeGetSeconds(clip.sourceDuration)))
                let markersInRange = clip.markers.filter { $0 >= b.minSec - 0.01 && $0 <= b.maxSec + 0.01 }
                let isExtract = isUsingSelectionExtractBounds(for: clip)
                return (sIn, sIn + sDur, sDur, b.minSec, b.maxSec, markersInRange, isExtract)
            }
        }
        for track in audioTracks {
            if let clip = track.clips.first(where: { $0.id == clipId }) {
                let b = sourceBounds(for: clip)
                let sIn = max(b.minSec, min(b.maxSec, CMTimeGetSeconds(clip.sourceIn)))
                let sDur = max(0.05, min(b.maxSec - b.minSec, CMTimeGetSeconds(clip.sourceDuration)))
                let markersInRange = clip.markers.filter { $0 >= b.minSec - 0.01 && $0 <= b.maxSec + 0.01 }
                let isExtract = isUsingSelectionExtractBounds(for: clip)
                return (sIn, sIn + sDur, sDur, b.minSec, b.maxSec, markersInRange, isExtract)
            }
        }
        return nil
    }

    /// Scorre il frammento interno (`Tab+Drag`) dentro i bounds sorgente della clip mantenendo invariati durata e bordi su timeline.
    @discardableResult
    public func slipClipWithinSelection(clipId: UUID, newSourceIn: Double) -> (newIn: Double, newOut: Double)? {
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            if let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) {
                var clip = videoTracks[tIdx].clips[cIdx]
                guard !clip.isEffectivelyLocked else { return nil }
                let b = sourceBounds(for: clip)
                let exactSourceDur = clip.sourceDuration
                let sourceDurSec = max(0.0, CMTimeGetSeconds(exactSourceDur))
                guard sourceDurSec > 0.001, (b.maxSec - b.minSec) >= sourceDurSec - 0.001 else { return nil }

                let oldSourceIn = clip.sourceIn
                let maxAllowedIn = max(b.minSec, b.maxSec - sourceDurSec)
                let clampedIn = min(maxAllowedIn, max(b.minSec, newSourceIn))
                let newInTime = CMTime(seconds: clampedIn, preferredTimescale: 600)
                let newOutTime = CMTimeAdd(newInTime, exactSourceDur)
                let deltaCM = CMTimeSubtract(newInTime, oldSourceIn)

                clip.sourceIn = newInTime
                clip.sourceOut = newOutTime
                videoTracks[tIdx].clips[cIdx] = clip

                if isLinkActive || isSelection {
                    let paired = isSelection ? resolveSelectionCompanionClipIds(for: [clip.id]) : []
                    for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                        for acIdx in 0..<audioTracks[aIdx].clips.count {
                            let ac = audioTracks[aIdx].clips[acIdx]
                            let matchesLink = isLinkActive && clip.linkGroupId != nil && ac.linkGroupId == clip.linkGroupId
                            if (matchesLink || paired.contains(ac.id)) && !ac.isEffectivelyLocked {
                                shiftAudioOrVideoCompanionSlip(in: &audioTracks, trackIdx: aIdx, clipIdx: acIdx, delta: deltaCM)
                            }
                        }
                    }
                }
                onModelChanged?()
                return (CMTimeGetSeconds(clip.sourceIn), CMTimeGetSeconds(clip.sourceOut))
            }
        }

        for tIdx in 0..<audioTracks.count where !audioTracks[tIdx].isLocked {
            if let cIdx = audioTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) {
                var clip = audioTracks[tIdx].clips[cIdx]
                guard !clip.isEffectivelyLocked else { return nil }
                let b = sourceBounds(for: clip)
                let exactSourceDur = clip.sourceDuration
                let sourceDurSec = max(0.0, CMTimeGetSeconds(exactSourceDur))
                guard sourceDurSec > 0.001, (b.maxSec - b.minSec) >= sourceDurSec - 0.001 else { return nil }

                let oldSourceIn = clip.sourceIn
                let maxAllowedIn = max(b.minSec, b.maxSec - sourceDurSec)
                let clampedIn = min(maxAllowedIn, max(b.minSec, newSourceIn))
                let newInTime = CMTime(seconds: clampedIn, preferredTimescale: 600)
                let newOutTime = CMTimeAdd(newInTime, exactSourceDur)
                let deltaCM = CMTimeSubtract(newInTime, oldSourceIn)

                clip.sourceIn = newInTime
                clip.sourceOut = newOutTime
                audioTracks[tIdx].clips[cIdx] = clip

                if isLinkActive || isSelection {
                    let paired = isSelection ? resolveSelectionCompanionClipIds(for: [clip.id]) : []
                    for vIdx in 0..<videoTracks.count where !videoTracks[vIdx].isLocked {
                        for vcIdx in 0..<videoTracks[vIdx].clips.count {
                            let vc = videoTracks[vIdx].clips[vcIdx]
                            let matchesLink = isLinkActive && clip.linkGroupId != nil && vc.linkGroupId == clip.linkGroupId
                            if (matchesLink || paired.contains(vc.id)) && !vc.isEffectivelyLocked {
                                shiftAudioOrVideoCompanionSlip(in: &videoTracks, trackIdx: vIdx, clipIdx: vcIdx, delta: deltaCM)
                            }
                        }
                    }
                }
                onModelChanged?()
                return (CMTimeGetSeconds(clip.sourceIn), CMTimeGetSeconds(clip.sourceOut))
            }
        }
        return nil
    }

    private func shiftAudioOrVideoCompanionSlip(in tracks: inout [TimelineTrack], trackIdx: Int, clipIdx: Int, delta: CMTime) {
        var comp = tracks[trackIdx].clips[clipIdx]
        let exactDur = comp.sourceDuration
        let durSec = max(0.0, CMTimeGetSeconds(exactDur))
        let b = sourceBounds(for: comp)
        let maxIn = max(b.minSec, b.maxSec - durSec)
        let targetInSec = min(maxIn, max(b.minSec, CMTimeGetSeconds(comp.sourceIn) + CMTimeGetSeconds(delta)))
        let newIn = CMTime(seconds: targetInSec, preferredTimescale: 600)
        comp.sourceIn = newIn
        comp.sourceOut = CMTimeAdd(newIn, exactDur)
        tracks[trackIdx].clips[clipIdx] = comp
    }

    /// Slip Tool: fa scorrere il contenuto interno (`sourceIn`/`Out`) senza modificare i tagli sulla timeline (rispettando eventuali bounds Selezione).
    @discardableResult
    public func slipClip(clipId: UUID, deltaSeconds: Double) -> Bool {
        guard let info = slipClipSelectionBounds(clipId: clipId) else { return false }
        return slipClipWithinSelection(clipId: clipId, newSourceIn: info.sourceIn + deltaSeconds) != nil
    }

    private func resolvedCageIndex(for clip: TimelineClip, in activeCages: [RhythmicCage]) -> Int? {
        guard !activeCages.isEmpty else { return nil }
        let startSec = CMTimeGetSeconds(clip.timelineStart)
        if let explicit = clip.cageIndex,
           explicit >= 0, explicit < activeCages.count,
           abs(activeCages[explicit].startSeconds - startSec) <= 0.35 {
            return explicit
        }
        if let contained = activeCages.firstIndex(where: { startSec >= $0.startSeconds - 0.04 && startSec < $0.endSeconds - 0.04 }) {
            return contained
        }
        return activeCages.enumerated().min(by: {
            abs($0.element.startSeconds - startSec) < abs($1.element.startSeconds - startSec)
        })?.offset
    }

    private func resolvedEndCageIndex(for clip: TimelineClip, startCageIdx: Int, in activeCages: [RhythmicCage]) -> Int {
        guard startCageIdx >= 0, startCageIdx < activeCages.count else { return max(0, activeCages.count - 1) }
        let endSec = CMTimeGetSeconds(clip.timelineEnd)
        let bySpan = min(activeCages.count - 1, startCageIdx + max(1, clip.span) - 1)
        if abs(activeCages[bySpan].endSeconds - endSec) <= 0.15 {
            return bySpan
        }
        var best = startCageIdx
        var bestDist = abs(activeCages[startCageIdx].endSeconds - endSec)
        for e in startCageIdx..<activeCages.count {
            let d = abs(activeCages[e].endSeconds - endSec)
            if d < bestDist {
                bestDist = d
                best = e
            }
        }
        return best
    }

    private func rippleDownstreamClipsInCages(tIdx: Int, afterClipIndex cIdx: Int, startingAtCage startCursor: Int, activeCages: [RhythmicCage]) {
        var cursorCage = startCursor
        var overflowStart = activeCages.last?.endSeconds ?? 0.0
        for i in (cIdx + 1)..<videoTracks[tIdx].clips.count {
            var nextClip = videoTracks[tIdx].clips[i]
            if nextClip.isEffectivelyLocked { break }
            let nSpan = max(1, nextClip.span)
            let nSpd = nextClip.speed > 0 ? nextClip.speed : 1.0
            let nb = sourceBounds(for: nextClip)
            let nIn = max(nb.minSec, min(nb.maxSec, CMTimeGetSeconds(nextClip.sourceIn)))

            if cursorCage < activeCages.count {
                if nextClip.priority == 4 {
                    updateTier4CageMetadata(&nextClip, atCageIndex: cursorCage, in: activeCages)
                    videoTracks[tIdx].clips[i] = nextClip
                    syncLinkedAudioClip(for: nextClip, startTime: nextClip.timelineStart, sourceIn: nextClip.sourceIn, sourceOut: nextClip.sourceOut, speed: nSpd, cageIndex: nextClip.cageIndex, span: nextClip.span)
                    cursorCage = (nextClip.cageIndex ?? cursorCage) + max(1, nextClip.span)
                    let endIdx = min(activeCages.count - 1, max(0, cursorCage - 1))
                    overflowStart = max(CMTimeGetSeconds(nextClip.timelineEnd), activeCages[endIdx].endSeconds)
                    continue
                }

                let endCage = min(activeCages.count - 1, cursorCage + nSpan - 1)
                let actualSpan = endCage - cursorCage + 1
                let cDur = activeCages[endCage].endSeconds - activeCages[cursorCage].startSeconds
                let nOut = min(nb.maxSec, nIn + cDur * nSpd)

                nextClip.cageIndex = cursorCage
                nextClip.span = actualSpan
                nextClip.timelineStart = activeCages[cursorCage].startTime
                nextClip.sourceIn = CMTime(seconds: nIn, preferredTimescale: 600)
                nextClip.sourceOut = CMTime(seconds: nOut, preferredTimescale: 600)
                videoTracks[tIdx].clips[i] = nextClip
                syncLinkedAudioClip(for: nextClip, startTime: nextClip.timelineStart, sourceIn: nextClip.sourceIn, sourceOut: nextClip.sourceOut, speed: nSpd, cageIndex: cursorCage, span: actualSpan)

                cursorCage = endCage + 1
                overflowStart = activeCages[endCage].endSeconds
            } else {
                nextClip.cageIndex = nil
                nextClip.timelineStart = CMTime(seconds: overflowStart, preferredTimescale: 600)
                videoTracks[tIdx].clips[i] = nextClip
                syncLinkedAudioClip(for: nextClip, startTime: nextClip.timelineStart, sourceIn: nextClip.sourceIn, sourceOut: nextClip.sourceOut, speed: nSpd, cageIndex: nil, span: nSpan)
                overflowStart += CMTimeGetSeconds(nextClip.duration)
            }
        }
    }

    /// Estende o riduce la copertura di una clip su 1, 2 o più gabbie consecutive, rispettando la durata disponibile e il verso dei tagli.
    @discardableResult
    public func setClipSpan(clipId: UUID, newSpan: Int) -> Bool {
        setClipSpanDetailed(clipId: clipId, newSpan: newSpan).didChange
    }

    @discardableResult
    public func setClipSpanDetailed(clipId: UUID, newSpan: Int, keepSourceInPinned: Bool = false) -> (didChange: Bool, errorMessage: String?) {
        guard newSpan >= 1 else { return (false, nil) }
        let activeCages = activeCageIntervals()
        guard !activeCages.isEmpty else {
            return (false, "Nessuna gabbia ritmata attiva.")
        }

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            guard let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else { continue }
            var clip = videoTracks[tIdx].clips[cIdx]
            guard !clip.isEffectivelyLocked else {
                return (false, "Clip bloccata 🔒.")
            }
            guard let startCageIdx = resolvedCageIndex(for: clip, in: activeCages),
                  startCageIdx >= 0, startCageIdx < activeCages.count else {
                return (false, "Clip fuori dalle gabbie.")
            }

            let endCageIdx = startCageIdx + newSpan - 1
            guard endCageIdx < activeCages.count else {
                return (false, "Limite gabbie raggiunto: nessuna gabbia successiva disponibile.")
            }

            let combinedDur = activeCages[endCageIdx].endSeconds - activeCages[startCageIdx].startSeconds
            guard combinedDur > 0 else { return (false, nil) }

            let spd = clip.speed > 0 ? clip.speed : 1.0
            let neededSource = combinedDur * spd
            let b = sourceBounds(for: clip)
            var sIn = max(b.minSec, min(b.maxSec, CMTimeGetSeconds(clip.sourceIn)))
            let availFromIn = max(0.0, b.maxSec - sIn)

            if availFromIn < neededSource - 0.005 {
                if !keepSourceInPinned && isUsingSelectionExtractBounds(for: clip) && (b.maxSec - b.minSec) >= neededSource - 0.005 {
                    sIn = max(b.minSec, b.maxSec - neededSource)
                } else {
                    let msg = String(
                        format: "Materiale clip insufficiente per %d gabbie (servono %.1fs originali, disponibili %.1fs).",
                        newSpan, neededSource, availFromIn
                    )
                    DebugLogger.shared.log(msg, level: .warning)
                    return (false, msg)
                }
            }

            let newEndSec = activeCages[endCageIdx].endSeconds
            let clipStartSec = activeCages[startCageIdx].startSeconds
            if !isRippleTrimMode {
                // Con scarto (A) in Modalità Gabbia: sovrascrive clip sbloccate nelle gabbie coperte; blocca se incontra una clip L o OK.
                if (cIdx + 1) < videoTracks[tIdx].clips.count,
                   videoTracks[tIdx].clips[(cIdx + 1)...].contains(where: {
                       $0.isEffectivelyLocked && CMTimeGetSeconds($0.timelineStart) < newEndSec - 0.01
                   }) {
                    let msg = "Espansione bloccata: presente una clip bloccata o approvata 🔒 nelle gabbie coperte."
                    DebugLogger.shared.log(msg, level: .warning)
                    return (false, msg)
                }
                if isLinkActive, let lId = clip.linkGroupId, tIdx == 0, !audioTracks.isEmpty {
                    let hitsLockedAudio = audioTracks[0].clips.contains { aClip in
                        guard aClip.isEffectivelyLocked && aClip.linkGroupId != lId else { return false }
                        let aStart = CMTimeGetSeconds(aClip.timelineStart)
                        let aEnd = CMTimeGetSeconds(aClip.timelineEnd)
                        return max(aStart, clipStartSec) < min(aEnd, newEndSec) - 0.01
                    }
                    if hitsLockedAudio {
                        let msg = "Espansione bloccata: clip audio bloccata o approvata 🔒 su A1."
                        DebugLogger.shared.log(msg, level: .warning)
                        return (false, msg)
                    }
                }
            } else if (cIdx + 1) < videoTracks[tIdx].clips.count {
                let firstLockedAfter = videoTracks[tIdx].clips[(cIdx + 1)...].first(where: { $0.isEffectivelyLocked })
                if let lockedClip = firstLockedAfter {
                    let lockedStart = CMTimeGetSeconds(lockedClip.timelineStart)
                    if newEndSec > lockedStart + 0.02 {
                        let msg = "Espansione bloccata: presente una clip bloccata 🔒 successivamente."
                        DebugLogger.shared.log(msg, level: .warning)
                        return (false, msg)
                    }
                    // Verifica anche che le clip sbloccate intermedie abbiano spazio fino alla clip bloccata
                    let unlockedBetween = videoTracks[tIdx].clips[(cIdx + 1)...].prefix(while: { !$0.isEffectivelyLocked }).reduce(0) { $0 + max(1, $1.span) }
                    if let lockedCageIdx = resolvedCageIndex(for: lockedClip, in: activeCages),
                       endCageIdx + 1 + unlockedBetween > lockedCageIdx {
                        let msg = "Espansione bloccata: spazio insufficiente prima della clip bloccata 🔒."
                        DebugLogger.shared.log(msg, level: .warning)
                        return (false, msg)
                    }
                }
            }

            clip.cageIndex = startCageIdx
            clip.span = newSpan
            clip.timelineStart = activeCages[startCageIdx].startTime
            clip.sourceIn = CMTime(seconds: sIn, preferredTimescale: 600)
            clip.sourceOut = CMTime(seconds: min(b.maxSec, sIn + neededSource), preferredTimescale: 600)
            videoTracks[tIdx].clips[cIdx] = clip
            syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: spd, cageIndex: startCageIdx, span: newSpan)

            if isRippleTrimMode {
                rippleDownstreamClipsInCages(tIdx: tIdx, afterClipIndex: cIdx, startingAtCage: endCageIdx + 1, activeCages: activeCages)
            } else {
                // Sovrascrivi eventuali clip sbloccate coperte dalla nuova estensione in gabbia
                var removedLinkIds: Set<UUID> = []
                var nextClips: [TimelineClip] = []
                for (i, other) in videoTracks[tIdx].clips.enumerated() {
                    if i == cIdx || other.isEffectivelyLocked {
                        nextClips.append(other)
                        continue
                    }
                    let cs = CMTimeGetSeconds(other.timelineStart)
                    let ce = CMTimeGetSeconds(other.timelineEnd)
                    if cs >= newEndSec - 0.01 || ce <= clipStartSec + 0.01 {
                        nextClips.append(other)
                    } else if ce <= newEndSec + 0.01 {
                        if let lId = other.linkGroupId { removedLinkIds.insert(lId) }
                    } else {
                        // Clip multi-gabbia che continua oltre endCageIdx: taglia la testa alla gabbia successiva
                        var trimmed = other
                        let cutDur = newEndSec - cs
                        let oSpd = other.speed > 0 ? other.speed : 1.0
                        let nextCage = endCageIdx + 1
                        let oldEndCage = resolvedEndCageIndex(for: other, startCageIdx: resolvedCageIndex(for: other, in: activeCages) ?? nextCage, in: activeCages)
                        trimmed.timelineStart = CMTime(seconds: newEndSec, preferredTimescale: 600)
                        trimmed.sourceIn = CMTimeAdd(other.sourceIn, CMTime(seconds: cutDur * oSpd, preferredTimescale: 600))
                        if nextCage < activeCages.count {
                            trimmed.cageIndex = nextCage
                            trimmed.span = max(1, oldEndCage - nextCage + 1)
                        }
                        nextClips.append(trimmed)
                        syncLinkedAudioClip(for: trimmed, startTime: trimmed.timelineStart, sourceIn: trimmed.sourceIn, sourceOut: trimmed.sourceOut, speed: oSpd, cageIndex: trimmed.cageIndex, span: trimmed.span)
                    }
                }
                videoTracks[tIdx].clips = nextClips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                if !removedLinkIds.isEmpty, isLinkActive {
                    for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                        audioTracks[aIdx].clips.removeAll { aClip in
                            guard !aClip.isEffectivelyLocked, let lId = aClip.linkGroupId else { return false }
                            return removedLinkIds.contains(lId)
                        }
                    }
                }
            }

            DebugLogger.shared.log("Clip '\(clip.mediaItem.name)' estesa su \(newSpan) gabbie ritmate (\(String(format: "%.2f", combinedDur))s).", level: .info)
            commitTimelineChange()
            return (true, nil)
        }
        return (false, nil)
    }

    /// Allinea inizio/fine delle clip selezionate (o sotto la testina) alle sbarre gabbia vicine entro `maxFrameThreshold` frame.
    @discardableResult
    public func alignSelectedClipsToCages(at time: CMTime, maxFrameThreshold: Int = 6) -> (alignedCount: Int, skippedCount: Int) {
        let activeCages = activeCageIntervals()
        guard !activeCages.isEmpty, !isSelection else { return (0, 0) }
        let boundaries = activeCageBoundaries()
        guard !boundaries.isEmpty else { return (0, 0) }

        let targetIds = resolveTargetClipIds(at: time)
        guard !targetIds.isEmpty else { return (0, 0) }

        let fps = max(1.0, Double(format.fps))
        let thresholdSec = max(0.08, Double(maxFrameThreshold) / fps)
        let minDur = 0.05

        var alignedCount = 0
        var skippedCount = 0

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            let count = videoTracks[tIdx].clips.count
            guard count > 0 else { continue }

            var desiredStarts: [Double] = videoTracks[tIdx].clips.map { CMTimeGetSeconds($0.timelineStart) }
            var desiredEnds: [Double] = videoTracks[tIdx].clips.map { CMTimeGetSeconds($0.timelineEnd) }
            var wantsStartAlign = Array(repeating: false, count: count)
            var wantsEndAlign = Array(repeating: false, count: count)

            for i in 0..<count {
                let c = videoTracks[tIdx].clips[i]
                guard targetIds.contains(c.id) else { continue }
                guard !c.isEffectivelyLocked else {
                    skippedCount += 1
                    continue
                }
                let s = desiredStarts[i]
                let e = desiredEnds[i]
                if let ns = boundaries.min(by: { abs($0 - s) < abs($1 - s) }),
                   abs(ns - s) <= thresholdSec && abs(ns - s) > 0.0005 {
                    desiredStarts[i] = ns
                    wantsStartAlign[i] = true
                }
                if let ne = boundaries.min(by: { abs($0 - e) < abs($1 - e) }),
                   abs(ne - e) <= thresholdSec && abs(ne - e) > 0.0005 {
                    desiredEnds[i] = ne
                    wantsEndAlign[i] = true
                }
            }

            for i in 0..<count {
                var c = videoTracks[tIdx].clips[i]
                guard wantsStartAlign[i] || wantsEndAlign[i] else { continue }
                let oldStart = CMTimeGetSeconds(c.timelineStart)
                let oldEnd = CMTimeGetSeconds(c.timelineEnd)
                let spd = c.speed > 0 ? c.speed : 1.0
                let b = sourceBounds(for: c)
                let oldIn = CMTimeGetSeconds(c.sourceIn)
                let oldOut = CMTimeGetSeconds(c.sourceOut)

                let prevLimit = i > 0 ? desiredEnds[i - 1] : 0.0
                let nextLimit = (i + 1) < count ? desiredStarts[i + 1] : Double.infinity

                var newStart = oldStart
                var newIn = oldIn
                if wantsStartAlign[i] {
                    let candStart = max(0.0, desiredStarts[i])
                    let neededIn = oldIn + (candStart - oldStart) * spd
                    let canPrev = candStart >= prevLimit - 0.002
                    let canSrc = neededIn >= b.minSec - 0.001 && neededIn <= oldOut - minDur * spd
                    if canPrev && canSrc {
                        newStart = candStart
                        newIn = max(b.minSec, min(oldOut - minDur * spd, neededIn))
                    } else {
                        desiredStarts[i] = oldStart
                    }
                }

                var newEnd = oldEnd
                var newOut = oldOut
                if wantsEndAlign[i] {
                    let candEnd = desiredEnds[i]
                    let neededOut = oldOut + (candEnd - oldEnd) * spd
                    let canNext = candEnd <= nextLimit + 0.002
                    let canSrc = neededOut <= b.maxSec + 0.001 && neededOut >= newIn + minDur * spd
                    if canNext && canSrc {
                        newEnd = candEnd
                        newOut = min(b.maxSec, max(newIn + minDur * spd, neededOut))
                    } else {
                        desiredEnds[i] = oldEnd
                    }
                }

                if newEnd - newStart < minDur {
                    desiredStarts[i] = oldStart
                    desiredEnds[i] = oldEnd
                    skippedCount += 1
                    continue
                }

                if abs(newStart - oldStart) > 0.0005 || abs(newEnd - oldEnd) > 0.0005 {
                    c.timelineStart = CMTime(seconds: newStart, preferredTimescale: 600)
                    c.sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
                    c.sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
                    if let sCage = activeCages.firstIndex(where: { abs($0.startSeconds - newStart) <= 0.008 }),
                       let eCage = activeCages.lastIndex(where: { abs($0.endSeconds - newEnd) <= 0.008 }),
                       eCage >= sCage {
                        c.cageIndex = sCage
                        c.span = eCage - sCage + 1
                    }
                    videoTracks[tIdx].clips[i] = c
                    syncLinkedAudioClip(for: c, startTime: c.timelineStart, sourceIn: c.sourceIn, sourceOut: c.sourceOut, speed: spd, cageIndex: c.cageIndex, span: c.span)
                    alignedCount += 1
                } else {
                    skippedCount += 1
                }
            }
        }

        if alignedCount > 0 {
            commitTimelineChange()
        }
        return (alignedCount, skippedCount)
    }

    /// Trascinamento bordo sinistro/destro in Modalità Gabbie + Magnete: concilia micro-vuoti (anche di 1 frame) agganciandosi alla prima
    /// sbarra disponibile e supporta l'espansione multi-gabbia, rispettando Con scarto (sovrascrive) / Senza scarto (sposta) e clip bloccate.
    @discardableResult
    public func trimClipEdgeInCages(
        clipId: UUID,
        isStart: Bool,
        targetTimeSeconds: Double,
        snapThresholdSeconds: Double? = nil,
        extraSnapPoints: [Double] = []
    ) -> Bool {
        let activeCages = activeCageIntervals()
        let boundaries = activeCageBoundaries()
        guard !activeCages.isEmpty, !boundaries.isEmpty else { return false }

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            guard let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else { continue }
            var clip = videoTracks[tIdx].clips[cIdx]
            guard !clip.isEffectivelyLocked else { return false }

            let spd = clip.speed > 0 ? clip.speed : 1.0
            let b = sourceBounds(for: clip)
            let curStartSec = CMTimeGetSeconds(clip.timelineStart)
            let curEndSec = CMTimeGetSeconds(clip.timelineEnd)
            let curInSec = CMTimeGetSeconds(clip.sourceIn)
            let curOutSec = CMTimeGetSeconds(clip.sourceOut)

            if !isStart {
                let maxOutSec = max(curOutSec, b.maxSec)
                let maxEndBySource = curStartSec + max(0.05, (maxOutSec - curInSec) / spd)
                let nextClipStart: Double = (cIdx + 1) < videoTracks[tIdx].clips.count
                    ? CMTimeGetSeconds(videoTracks[tIdx].clips[cIdx + 1].timelineStart)
                    : Double.infinity

                var maxAllowedEndSec = Double.infinity
                if !isRippleTrimMode {
                    // Con scarto (A): sovrascrive sbloccate ma si ferma davanti alla prima clip bloccata/OK
                    if let locked = videoTracks[tIdx].clips[(cIdx + 1)...].first(where: { $0.isEffectivelyLocked }) {
                        maxAllowedEndSec = min(maxAllowedEndSec, CMTimeGetSeconds(locked.timelineStart))
                    }
                    if isLinkActive, let lId = clip.linkGroupId, tIdx == 0, !audioTracks.isEmpty {
                        if let lockedA = audioTracks[0].clips
                            .filter({ $0.isEffectivelyLocked && $0.linkGroupId != lId && CMTimeGetSeconds($0.timelineEnd) > curStartSec + 0.01 })
                            .min(by: { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }) {
                            maxAllowedEndSec = min(maxAllowedEndSec, CMTimeGetSeconds(lockedA.timelineStart))
                        }
                    }
                } else {
                    // Senza scarto (T): chiude liberamente eventuali vuoti fino a `nextClipStart`; oltre spinge solo finché c'è spazio prima di `lockedClip`
                    if let lockedIdx = videoTracks[tIdx].clips[(cIdx + 1)...].firstIndex(where: { $0.isEffectivelyLocked }) {
                        let lockedStart = CMTimeGetSeconds(videoTracks[tIdx].clips[lockedIdx].timelineStart)
                        let unlockedDurBetween = videoTracks[tIdx].clips[(cIdx + 1)..<lockedIdx].reduce(0.0) { $0 + CMTimeGetSeconds($1.duration) }
                        maxAllowedEndSec = max(nextClipStart, lockedStart - unlockedDurBetween)
                    }
                    if isLinkActive, let lId = clip.linkGroupId, tIdx == 0, !audioTracks.isEmpty {
                        let sortedAudio = audioTracks[0].clips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                        if let myAIdx = sortedAudio.firstIndex(where: { $0.linkGroupId == lId }),
                           let lockedAIdx = sortedAudio[(myAIdx + 1)...].firstIndex(where: { $0.isEffectivelyLocked }) {
                            let lockedAStart = CMTimeGetSeconds(sortedAudio[lockedAIdx].timelineStart)
                            let unlockedADur = sortedAudio[(myAIdx + 1)..<lockedAIdx].reduce(0.0) { $0 + CMTimeGetSeconds($1.duration) }
                            maxAllowedEndSec = min(maxAllowedEndSec, max(nextClipStart, lockedAStart - unlockedADur))
                        }
                    }
                }

                let maxSelectableEndSec = min(maxEndBySource, maxAllowedEndSec)
                let minSelectableEndSec = curStartSec + 0.05
                guard maxSelectableEndSec >= minSelectableEndSec - 0.002 else { return false }

                let validEnds = boundaries.filter { bd in
                    bd >= minSelectableEndSec - 0.002 &&
                    bd <= maxSelectableEndSec + 0.004
                }
                let bestEndSec: Double
                if let snapThresh = snapThresholdSeconds {
                    var clampedTarget = max(minSelectableEndSec, min(maxSelectableEndSec, targetTimeSeconds))
                    let extraValid = extraSnapPoints.filter {
                        $0 >= minSelectableEndSec - 0.002 && $0 <= maxSelectableEndSec + 0.004
                    }
                    let candidates = validEnds + extraValid
                    if let nearestSnap = candidates.min(by: { abs($0 - clampedTarget) < abs($1 - clampedTarget) }),
                       abs(nearestSnap - clampedTarget) <= snapThresh {
                        clampedTarget = max(minSelectableEndSec, min(maxSelectableEndSec, nearestSnap))
                    }
                    bestEndSec = clampedTarget
                } else {
                    guard let snappedOnly = validEnds.min(by: { abs($0 - targetTimeSeconds) < abs($1 - targetTimeSeconds) }) else {
                        return false
                    }
                    bestEndSec = snappedOnly
                }
                guard abs(bestEndSec - curEndSec) >= 0.002 else { return false }

                let delta = bestEndSec - curEndSec
                let oldClipEnd = clip.timelineEnd
                let newOutSec = min(maxOutSec, max(curInSec + 0.05 * spd, curOutSec + delta * spd))
                clip.sourceOut = CMTime(seconds: newOutSec, preferredTimescale: 600)
                let newClipEnd = clip.timelineEnd
                let actualEndSec = CMTimeGetSeconds(newClipEnd)
                if let sCage = activeCages.firstIndex(where: { abs($0.startSeconds - curStartSec) <= 0.008 }),
                   let eCage = activeCages.lastIndex(where: { abs($0.endSeconds - actualEndSec) <= 0.008 }),
                   eCage >= sCage {
                    clip.cageIndex = sCage
                    clip.span = eCage - sCage + 1
                } else if let eCage = activeCages.lastIndex(where: { abs($0.endSeconds - actualEndSec) <= 0.015 }),
                          let sCage = resolvedCageIndex(for: clip, in: activeCages), eCage >= sCage {
                    clip.cageIndex = sCage
                    clip.span = eCage - sCage + 1
                }
                videoTracks[tIdx].clips[cIdx] = clip
                syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: spd, cageIndex: clip.cageIndex, span: clip.span)

                if isRippleTrimMode {
                    // Chiude un vuoto senza toccare il successivo se non lo raggiunge/supera; se accorcia o supera `nextClipStart`, shifta le sbloccate successive con delta CMTime esatto
                    let exactShift: CMTime
                    if actualEndSec < curEndSec - 0.0005 {
                        exactShift = CMTimeSubtract(newClipEnd, oldClipEnd)
                    } else if actualEndSec > nextClipStart + 0.0005 {
                        let nextStartTime = (cIdx + 1) < videoTracks[tIdx].clips.count
                            ? videoTracks[tIdx].clips[cIdx + 1].timelineStart
                            : CMTime(seconds: nextClipStart, preferredTimescale: 600)
                        exactShift = CMTimeSubtract(newClipEnd, nextStartTime)
                    } else {
                        exactShift = .zero
                    }
                    let shiftDelta = CMTimeGetSeconds(exactShift)

                    if abs(shiftDelta) > 0.001 {
                        var stopTime = Double.infinity
                        for i in (cIdx + 1)..<videoTracks[tIdx].clips.count {
                            if videoTracks[tIdx].clips[i].isEffectivelyLocked {
                                stopTime = CMTimeGetSeconds(videoTracks[tIdx].clips[i].timelineStart)
                                break
                            }
                            let shifted = CMTimeAdd(videoTracks[tIdx].clips[i].timelineStart, exactShift)
                            let nextTime = max(newClipEnd, shifted)
                            let nextStart = CMTimeGetSeconds(nextTime)
                            videoTracks[tIdx].clips[i].timelineStart = nextTime
                            if let sC = activeCages.firstIndex(where: { abs($0.startSeconds - nextStart) <= 0.015 }) {
                                videoTracks[tIdx].clips[i].cageIndex = sC
                            }
                            if isLinkActive, let lId = videoTracks[tIdx].clips[i].linkGroupId, tIdx == 0 {
                                for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                                    for acIdx in 0..<audioTracks[aIdx].clips.count where audioTracks[aIdx].clips[acIdx].linkGroupId == lId && !audioTracks[aIdx].clips[acIdx].isEffectivelyLocked {
                                        audioTracks[aIdx].clips[acIdx].timelineStart = nextTime
                                    }
                                }
                            }
                        }
                        if isLinkActive, tIdx == 0 {
                            let myLinkId = clip.linkGroupId
                            let linkedIdsMoved = Set(videoTracks[tIdx].clips[(cIdx + 1)...].prefix(while: { !$0.isEffectivelyLocked }).compactMap(\.linkGroupId))
                            for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                                for acIdx in 0..<audioTracks[aIdx].clips.count {
                                    let ac = audioTracks[aIdx].clips[acIdx]
                                    if !ac.isEffectivelyLocked,
                                       ac.linkGroupId != myLinkId,
                                       ac.linkGroupId.map({ !linkedIdsMoved.contains($0) }) ?? true,
                                       CMTimeGetSeconds(ac.timelineStart) >= curEndSec - 0.01,
                                       CMTimeGetSeconds(ac.timelineStart) < stopTime - 0.01 {
                                        audioTracks[aIdx].clips[acIdx].timelineStart = max(.zero, CMTimeAdd(ac.timelineStart, exactShift))
                                    }
                                }
                            }
                        }
                    }
                } else if actualEndSec > nextClipStart + 0.0005 {
                    // Modalità Con Scarto (A): sovrascrivi clip sbloccate coperte fino a `newClipEnd` mantenendo fisso il fine-clip della sopravvissuta
                    var removedLinkIds: Set<UUID> = []
                    var nextClips: [TimelineClip] = []
                    for (i, other) in videoTracks[tIdx].clips.enumerated() {
                        if i == cIdx || other.isEffectivelyLocked {
                            nextClips.append(other)
                            continue
                        }
                        let cs = CMTimeGetSeconds(other.timelineStart)
                        let ce = CMTimeGetSeconds(other.timelineEnd)
                        if cs >= actualEndSec - 0.001 || ce <= curStartSec + 0.001 {
                            nextClips.append(other)
                        } else if ce <= actualEndSec + 0.004 {
                            if let lId = other.linkGroupId { removedLinkIds.insert(lId) }
                        } else {
                            var trimmed = other
                            let origEnd = other.timelineEnd
                            let cutDur = actualEndSec - cs
                            let oSpd = other.speed > 0 ? other.speed : 1.0
                            let newIn = CMTimeAdd(other.sourceIn, CMTime(seconds: cutDur * oSpd, preferredTimescale: 600))
                            let remDur = CMTimeSubtract(origEnd, newClipEnd)
                            let ob = sourceBounds(for: other)
                            let maxOut = max(CMTimeGetSeconds(other.sourceOut), ob.maxSec)
                            let exactOutSec = min(maxOut, CMTimeGetSeconds(newIn) + max(0.004, CMTimeGetSeconds(remDur)) * oSpd)
                            trimmed.timelineStart = newClipEnd
                            trimmed.sourceIn = newIn
                            trimmed.sourceOut = CMTime(seconds: exactOutSec, preferredTimescale: 600)
                            if let sC = activeCages.firstIndex(where: { abs($0.startSeconds - actualEndSec) <= 0.015 }),
                               let eC = activeCages.lastIndex(where: { abs($0.endSeconds - ce) <= 0.015 }), eC >= sC {
                                trimmed.cageIndex = sC
                                trimmed.span = eC - sC + 1
                            }
                            nextClips.append(trimmed)
                            syncLinkedAudioClip(for: trimmed, startTime: trimmed.timelineStart, sourceIn: trimmed.sourceIn, sourceOut: trimmed.sourceOut, speed: oSpd, cageIndex: trimmed.cageIndex, span: trimmed.span)
                        }
                    }
                    videoTracks[tIdx].clips = nextClips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                    if !removedLinkIds.isEmpty, isLinkActive {
                        for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                            audioTracks[aIdx].clips.removeAll { aClip in
                                guard !aClip.isEffectivelyLocked, let lId = aClip.linkGroupId else { return false }
                                return removedLinkIds.contains(lId)
                            }
                        }
                    }
                }

                commitTimelineChange()
                return true
            } else {
                // Bordo sinistro: aggancia alla sbarra più vicina valida (chiude micro-vuoti a sinistra o espande su gabbie precedenti)
                let minInSec = min(curInSec, b.minSec)
                let minStartBySource = curEndSec - max(0.05, (curOutSec - minInSec) / spd)
                let prevClipEnd: Double = cIdx > 0 ? CMTimeGetSeconds(videoTracks[tIdx].clips[cIdx - 1].timelineEnd) : 0.0

                var minAllowedStartSec: Double = 0.0
                if isRippleTrimMode {
                    minAllowedStartSec = prevClipEnd
                } else {
                    if let lockedPrev = videoTracks[tIdx].clips[..<cIdx].last(where: { $0.isEffectivelyLocked }) {
                        minAllowedStartSec = max(minAllowedStartSec, CMTimeGetSeconds(lockedPrev.timelineEnd))
                    }
                    if isLinkActive, let lId = clip.linkGroupId, tIdx == 0, !audioTracks.isEmpty {
                        if let lockedA = audioTracks[0].clips
                            .filter({ $0.isEffectivelyLocked && $0.linkGroupId != lId && CMTimeGetSeconds($0.timelineStart) < curEndSec - 0.01 })
                            .max(by: { CMTimeCompare($0.timelineEnd, $1.timelineEnd) < 0 }) {
                            minAllowedStartSec = max(minAllowedStartSec, CMTimeGetSeconds(lockedA.timelineEnd))
                        }
                    }
                }

                let minSelectableStartSec = max(0.0, max(minStartBySource, minAllowedStartSec))
                let maxSelectableStartSec = curEndSec - 0.05
                guard maxSelectableStartSec >= minSelectableStartSec - 0.002 else { return false }

                let validStarts = boundaries.filter { bd in
                    bd <= maxSelectableStartSec + 0.002 &&
                    bd >= minSelectableStartSec - 0.004
                }
                let bestStartSec: Double
                if let snapThresh = snapThresholdSeconds {
                    var clampedTarget = max(minSelectableStartSec, min(maxSelectableStartSec, targetTimeSeconds))
                    let extraValid = extraSnapPoints.filter {
                        $0 <= maxSelectableStartSec + 0.002 && $0 >= minSelectableStartSec - 0.004
                    }
                    let candidates = validStarts + extraValid
                    if let nearestSnap = candidates.min(by: { abs($0 - clampedTarget) < abs($1 - clampedTarget) }),
                       abs(nearestSnap - clampedTarget) <= snapThresh {
                        clampedTarget = max(minSelectableStartSec, min(maxSelectableStartSec, nearestSnap))
                    }
                    bestStartSec = clampedTarget
                } else {
                    guard let snappedOnly = validStarts.min(by: { abs($0 - targetTimeSeconds) < abs($1 - targetTimeSeconds) }) else {
                        return false
                    }
                    bestStartSec = snappedOnly
                }
                guard abs(bestStartSec - curStartSec) >= 0.002 else { return false }

                let delta = bestStartSec - curStartSec
                let newInSec = max(minInSec, min(curOutSec - 0.05 * spd, curInSec + delta * spd))
                clip.timelineStart = CMTime(seconds: bestStartSec, preferredTimescale: 600)
                clip.sourceIn = CMTime(seconds: newInSec, preferredTimescale: 600)
                if let sCage = activeCages.firstIndex(where: { abs($0.startSeconds - bestStartSec) <= 0.008 }),
                   let eCage = activeCages.lastIndex(where: { abs($0.endSeconds - curEndSec) <= 0.008 }),
                   eCage >= sCage {
                    clip.cageIndex = sCage
                    clip.span = eCage - sCage + 1
                } else if let sCage = activeCages.firstIndex(where: { abs($0.startSeconds - bestStartSec) <= 0.015 }) {
                    let eCage = resolvedEndCageIndex(for: clip, startCageIdx: sCage, in: activeCages)
                    clip.cageIndex = sCage
                    clip.span = max(1, eCage - sCage + 1)
                }
                videoTracks[tIdx].clips[cIdx] = clip
                syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: spd, cageIndex: clip.cageIndex, span: clip.span)

                if !isRippleTrimMode && bestStartSec < prevClipEnd - 0.002 {
                    var removedLinkIds: Set<UUID> = []
                    var nextClips: [TimelineClip] = []
                    for (i, other) in videoTracks[tIdx].clips.enumerated() {
                        if i == cIdx || other.isEffectivelyLocked {
                            nextClips.append(other)
                            continue
                        }
                        let cs = CMTimeGetSeconds(other.timelineStart)
                        let ce = CMTimeGetSeconds(other.timelineEnd)
                        if ce <= bestStartSec + 0.002 || cs >= curEndSec - 0.002 {
                            nextClips.append(other)
                        } else if cs >= bestStartSec - 0.002 {
                            if let lId = other.linkGroupId { removedLinkIds.insert(lId) }
                        } else {
                            var trimmed = other
                            let newDur = max(0.05, bestStartSec - cs)
                            let oSpd = other.speed > 0 ? other.speed : 1.0
                            trimmed.sourceOut = CMTimeAdd(other.sourceIn, CMTime(seconds: newDur * oSpd, preferredTimescale: 600))
                            if let sC = activeCages.firstIndex(where: { abs($0.startSeconds - cs) <= 0.015 }),
                               let eC = activeCages.lastIndex(where: { abs($0.endSeconds - bestStartSec) <= 0.015 }), eC >= sC {
                                trimmed.cageIndex = sC
                                trimmed.span = eC - sC + 1
                            }
                            nextClips.append(trimmed)
                            syncLinkedAudioClip(for: trimmed, startTime: trimmed.timelineStart, sourceIn: trimmed.sourceIn, sourceOut: trimmed.sourceOut, speed: oSpd, cageIndex: trimmed.cageIndex, span: trimmed.span)
                        }
                    }
                    videoTracks[tIdx].clips = nextClips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
                    if !removedLinkIds.isEmpty, isLinkActive {
                        for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                            audioTracks[aIdx].clips.removeAll { aClip in
                                guard !aClip.isEffectivelyLocked, let lId = aClip.linkGroupId else { return false }
                                return removedLinkIds.contains(lId)
                            }
                        }
                    }
                }

                commitTimelineChange()
                return true
            }
        }
        return false
    }

    /// Alterna la velocità della clip (`100% <-> 50%`) restando **dentro la gabbia attuale** (`R` / `⌥S`).
    @discardableResult
    public func toggleClipSpeed(clipId: UUID) -> Double? {
        toggleClipSpeedDetailed(clipId: clipId).newSpeed
    }

    @discardableResult
    public func toggleClipSpeedDetailed(clipId: UUID) -> (newSpeed: Double?, errorMessage: String?) {
        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            if let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) {
                var clip = videoTracks[tIdx].clips[cIdx]
                guard !clip.isEffectivelyLocked else { return (nil, "Clip bloccata 🔒.") }
                let newSpeed: Double = (abs(clip.speed - 1.0) < 0.01) ? 0.5 : 1.0

                if newSpeed < 1.0 && !canSlowMoClip(clip) {
                    let reqFPS = Self.formatFPSLabel(format.fps * 2.0)
                    let clipFPS = Self.formatFPSLabel(clip.mediaItem.frameRate)
                    let msg = "Slow-Mo bloccato: '\(clip.mediaItem.name)' è a \(clipFPS)fps (servono almeno \(reqFPS)fps per timeline a \(Self.formatFPSLabel(format.fps))fps)."
                    DebugLogger.shared.log(msg, level: .warning)
                    return (nil, msg)
                }

                let timelineDur = CMTimeGetSeconds(clip.duration)
                let newSourceDur = timelineDur * newSpeed
                let b = sourceBounds(for: clip)
                var newIn = max(b.minSec, min(b.maxSec, CMTimeGetSeconds(clip.sourceIn)))
                var newOut = newIn + newSourceDur

                if newOut > b.maxSec {
                    let maxShift = max(b.minSec, b.maxSec - newSourceDur)
                    if newSourceDur <= (b.maxSec - b.minSec) + 0.01 {
                        newIn = maxShift
                        newOut = min(b.maxSec, newIn + newSourceDur)
                    } else {
                        let msg = "Clip troppo corta per velocità \(Int(newSpeed * 100))% in questa gabbia."
                        DebugLogger.shared.log(msg, level: .warning)
                        return (nil, msg)
                    }
                }

                clip.speed = newSpeed
                clip.sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
                clip.sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
                videoTracks[tIdx].clips[cIdx] = clip

                syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: newSpeed, cageIndex: clip.cageIndex, span: clip.span)
                DebugLogger.shared.log("Velocità clip '\(clip.mediaItem.name)' in gabbia impostata a \(Int(newSpeed * 100))%.", level: .info)
                commitTimelineChange()
                return (newSpeed, nil)
            }
        }
        return (nil, nil)
    }

    /// Alterna Slow-Mo 50% <-> 100% con scarto (Ripple) (`⌘R`):
    /// - Non sposta MAI l'inizio della clip (`timelineStart` e `sourceIn` restano ancorati).
    /// - Con Modalità Gabbie ON: termina alla prima sbarra disponibile (rispettando `sourceBounds`).
    /// - Con Modalità Gabbie OFF (o nessuna gabbia): termina alla durata naturale risultante dal cambio velocità.
    /// - Shifta avanti/indietro le clip successive sbloccate (bloccandosi se una clip successiva `isLocked`/`OK` non ha spazio).
    @discardableResult
    public func toggleSlowMoMultiCage(clipId: UUID) -> (didChange: Bool, newSpeed: Double, newSpan: Int, errorMessage: String?) {
        let activeCages = activeCageIntervals()
        let boundaries = activeCageBoundaries()

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            guard let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else { continue }
            var clip = videoTracks[tIdx].clips[cIdx]
            guard !clip.isEffectivelyLocked else {
                return (false, clip.speed, clip.span, "Clip bloccata 🔒.")
            }

            let oldSpeed = clip.speed > 0 ? clip.speed : 1.0
            let isSlowingDown = oldSpeed >= 0.99
            let newSpeed: Double = isSlowingDown ? 0.5 : 1.0

            if isSlowingDown && !canSlowMoClip(clip) {
                let reqFPS = Self.formatFPSLabel(format.fps * 2.0)
                let clipFPS = Self.formatFPSLabel(clip.mediaItem.frameRate)
                let msg = "Slow-Mo bloccato: '\(clip.mediaItem.name)' è a \(clipFPS)fps (servono almeno \(reqFPS)fps per timeline a \(Self.formatFPSLabel(format.fps))fps)."
                DebugLogger.shared.log(msg, level: .warning)
                return (false, clip.speed, clip.span, msg)
            }

            // Il punto di inizio sulla timeline e nella sorgente non va MAI mosso
            let curStartSec = CMTimeGetSeconds(clip.timelineStart)
            let sIn = CMTimeGetSeconds(clip.sourceIn)
            let curOutSec = CMTimeGetSeconds(clip.sourceOut)
            let oldDurSec = max(0.05, CMTimeGetSeconds(clip.duration))
            let oldEndSec = curStartSec + oldDurSec

            let b = sourceBounds(for: clip)
            let maxOutSec = max(curOutSec, b.maxSec)
            let naturalSourceDur = max(0.05, curOutSec - sIn)
            let naturalEndSec = curStartSec + naturalSourceDur / newSpeed
            let maxEndBySource = curStartSec + max(0.05, (maxOutSec - sIn) / newSpeed)

            let targetEndSec: Double
            if isCageLockActive && !boundaries.isEmpty {
                let validBars = boundaries.filter { $0 >= curStartSec + 0.05 && $0 <= maxEndBySource + 0.004 }
                if isSlowingDown {
                    // Prima barra disponibile >= fine naturale; se il materiale non basta, ultima barra valida prima del limite
                    targetEndSec = validBars.first(where: { $0 >= naturalEndSec - 0.02 })
                        ?? validBars.last
                        ?? min(naturalEndSec, maxEndBySource)
                } else {
                    targetEndSec = validBars.min(by: { abs($0 - naturalEndSec) < abs($1 - naturalEndSec) })
                        ?? min(naturalEndSec, maxEndBySource)
                }
            } else {
                targetEndSec = min(naturalEndSec, maxEndBySource)
            }

            let newTimelineDur = max(0.05, targetEndSec - curStartSec)
            let newSourceOutSec = min(maxOutSec, sIn + newTimelineDur * newSpeed)
            clip.speed = newSpeed
            clip.sourceOut = CMTime(seconds: newSourceOutSec, preferredTimescale: 600)

            let actualEndSec = CMTimeGetSeconds(clip.timelineEnd)
            let rippleDelta = actualEndSec - oldEndSec

            // Controllo collisione con eventuale clip bloccata/OK successiva prima di mutare la traccia
            if rippleDelta > 0.001, (cIdx + 1) < videoTracks[tIdx].clips.count {
                let downstream = videoTracks[tIdx].clips[(cIdx + 1)...]
                if let firstLocked = downstream.first(where: { $0.isEffectivelyLocked }) {
                    let lockedStart = CMTimeGetSeconds(firstLocked.timelineStart)
                    let unlockedDur = downstream.prefix(while: { !$0.isEffectivelyLocked }).reduce(0.0) { $0 + CMTimeGetSeconds($1.duration) }
                    if actualEndSec + unlockedDur > lockedStart + 0.005 {
                        let msg = "Operazione bloccata: spazio insufficiente prima della clip bloccata 🔒 successiva."
                        DebugLogger.shared.log(msg, level: .warning)
                        return (false, oldSpeed, clip.span, msg)
                    }
                }
            }

            if isCageLockActive && !activeCages.isEmpty,
               let sCage = activeCages.firstIndex(where: { abs($0.startSeconds - curStartSec) <= 0.015 }),
               let eCage = activeCages.lastIndex(where: { abs($0.endSeconds - actualEndSec) <= 0.015 }),
               eCage >= sCage {
                clip.cageIndex = sCage
                clip.span = eCage - sCage + 1
            } else if !isCageLockActive {
                clip.cageIndex = nil
                clip.span = 1
            }

            videoTracks[tIdx].clips[cIdx] = clip
            syncLinkedAudioClip(for: clip, startTime: clip.timelineStart, sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, speed: newSpeed, cageIndex: clip.cageIndex, span: clip.span)

            if abs(rippleDelta) > 0.0001 {
                var stopTime = Double.infinity
                var prevEdge = actualEndSec
                for i in (cIdx + 1)..<videoTracks[tIdx].clips.count {
                    if videoTracks[tIdx].clips[i].isEffectivelyLocked {
                        stopTime = CMTimeGetSeconds(videoTracks[tIdx].clips[i].timelineStart)
                        break
                    }
                    let oldNextStart = CMTimeGetSeconds(videoTracks[tIdx].clips[i].timelineStart)
                    let shiftedStart = max(0.0, oldNextStart + rippleDelta)
                    let newNextStart = rippleDelta > 0 ? max(prevEdge, shiftedStart) : shiftedStart
                    videoTracks[tIdx].clips[i].timelineStart = CMTime(seconds: newNextStart, preferredTimescale: 600)
                    prevEdge = newNextStart + CMTimeGetSeconds(videoTracks[tIdx].clips[i].duration)

                    if isCageLockActive && !activeCages.isEmpty,
                       let sC = activeCages.firstIndex(where: { abs($0.startSeconds - newNextStart) <= 0.015 }) {
                        videoTracks[tIdx].clips[i].cageIndex = sC
                    } else if !isCageLockActive {
                        videoTracks[tIdx].clips[i].cageIndex = nil
                    }

                    if isLinkActive, let lId = videoTracks[tIdx].clips[i].linkGroupId, tIdx == 0 {
                        for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                            for acIdx in 0..<audioTracks[aIdx].clips.count where audioTracks[aIdx].clips[acIdx].linkGroupId == lId && !audioTracks[aIdx].clips[acIdx].isEffectivelyLocked {
                                audioTracks[aIdx].clips[acIdx].timelineStart = CMTime(seconds: newNextStart, preferredTimescale: 600)
                            }
                        }
                    }
                }

                if isLinkActive && tIdx == 0 {
                    let myLinkId = clip.linkGroupId
                    let linkedIdsMoved = Set(videoTracks[tIdx].clips[(cIdx + 1)...].prefix(while: { !$0.isEffectivelyLocked }).compactMap(\.linkGroupId))
                    for aIdx in 0..<audioTracks.count where !audioTracks[aIdx].isLocked {
                        for acIdx in 0..<audioTracks[aIdx].clips.count {
                            let ac = audioTracks[aIdx].clips[acIdx]
                            if !ac.isEffectivelyLocked,
                               ac.linkGroupId != myLinkId,
                               ac.linkGroupId.map({ !linkedIdsMoved.contains($0) }) ?? true,
                               CMTimeGetSeconds(ac.timelineStart) >= oldEndSec - 0.01,
                               CMTimeGetSeconds(ac.timelineStart) < stopTime - 0.01 {
                                let nS = max(0.0, CMTimeGetSeconds(ac.timelineStart) + rippleDelta)
                                audioTracks[aIdx].clips[acIdx].timelineStart = CMTime(seconds: nS, preferredTimescale: 600)
                            }
                        }
                    }
                }
            }

            if isSelection {
                repackSelectionContiguously()
            }
            commitTimelineChange()
            DebugLogger.shared.log("Velocità clip '\(clip.mediaItem.name)' impostata a \(Int(newSpeed * 100))% con scarto (inizio fisso).", level: .info)
            return (true, newSpeed, clip.span, nil)
        }
        return (false, 1.0, 1, nil)
    }

    /// Spostamento sbarra in Modalità Gabbie (Rolling Edit): sposta il marcatore/sbarra della gabbia e riadatta insieme
    /// la fine della clip sinistra (`leftClip`) e l'inizio della clip destra (`rightClip`) con il loro audio linkato (mai la musica).
    @discardableResult
    public func rollCageBoundaryWithAdjacentClips(
        oldSeconds: Double,
        newSeconds: Double,
        audioClipId: UUID?,
        isBeatMarker: Bool,
        markerSourceSec: Double?
    ) -> (newTimelineSec: Double, newMarkerSourceSec: Double?)? {
        var minAllowed = 0.0
        var maxAllowed = Double.greatestFiniteMagnitude
        let minClipDur = 0.15

        // Limite dalle sbarre adiacenti così nessuna sbarra scavalca un'altra
        let boundaries = activeCageBoundaries()
        if let bIdx = boundaries.enumerated().min(by: { abs($0.element - oldSeconds) < abs($1.element - oldSeconds) })?.offset {
            if bIdx > 0 { minAllowed = max(minAllowed, boundaries[bIdx - 1] + minClipDur) }
            if bIdx + 1 < boundaries.count { maxAllowed = min(maxAllowed, boundaries[bIdx + 1] - minClipDur) }
        }

        // Trova le clip video adiacenti su V1 (o altre tracce non bloccate) attorno a `oldSeconds`
        ensureVideoTrack(id: 0)
        var leftMatch: (tIdx: Int, cIdx: Int, clip: TimelineClip)? = nil
        var rightMatch: (tIdx: Int, cIdx: Int, clip: TimelineClip)? = nil

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            for (cIdx, clip) in videoTracks[tIdx].clips.enumerated() {
                let cStart = CMTimeGetSeconds(clip.timelineStart)
                let cEnd = CMTimeGetSeconds(clip.timelineEnd)
                if leftMatch == nil && abs(cEnd - oldSeconds) <= 0.12 {
                    leftMatch = (tIdx, cIdx, clip)
                }
                if rightMatch == nil && abs(cStart - oldSeconds) <= 0.12 {
                    rightMatch = (tIdx, cIdx, clip)
                }
            }
        }

        // Se una delle due clip adiacenti è bloccata (Lock / Approvata), la sbarra non si muove!
        if let l = leftMatch, l.clip.isEffectivelyLocked { return nil }
        if let r = rightMatch, r.clip.isEffectivelyLocked { return nil }

        // Clamp ai limiti fisici/Selezione delle due clip adiacenti
        if let l = leftMatch {
            let lStart = CMTimeGetSeconds(l.clip.timelineStart)
            let lSrcIn = CMTimeGetSeconds(l.clip.sourceIn)
            let lSpd = l.clip.speed > 0 ? l.clip.speed : 1.0
            let lBounds = sourceBounds(for: l.clip)
            minAllowed = max(minAllowed, lStart + minClipDur)
            let maxTimelineEndFromSource = lStart + max(minClipDur, (lBounds.maxSec - lSrcIn) / lSpd)
            maxAllowed = min(maxAllowed, maxTimelineEndFromSource)
        }
        if let r = rightMatch {
            let rEnd = CMTimeGetSeconds(r.clip.timelineEnd)
            let rSrcOut = CMTimeGetSeconds(r.clip.sourceOut)
            let rSpd = r.clip.speed > 0 ? r.clip.speed : 1.0
            let rBounds = sourceBounds(for: r.clip)
            maxAllowed = min(maxAllowed, rEnd - minClipDur)
            let minTimelineStartFromSource = rEnd - max(minClipDur, (rSrcOut - rBounds.minSec) / rSpd)
            minAllowed = max(minAllowed, minTimelineStartFromSource)
        }

        guard minAllowed <= maxAllowed + 0.001 else { return nil }
        let clampedTimelineSec = max(minAllowed, min(maxAllowed, newSeconds))
        if abs(clampedTimelineSec - oldSeconds) < 0.0005 {
            return nil
        }

        // 1. Sposta la sbarra ritmica sottostante
        var updatedMarkerSource: Double? = nil
        var finalTimelineSec = clampedTimelineSec
        if let aId = audioClipId, let oldSrc = markerSourceSec,
           let aClip = audioTracks.flatMap(\.clips).first(where: { $0.id == aId }) {
            let aStart = CMTimeGetSeconds(aClip.timelineStart)
            let aSpd = aClip.speed > 0 ? aClip.speed : 1.0
            let targetSrc = CMTimeGetSeconds(aClip.sourceIn) + (clampedTimelineSec - aStart) * aSpd
            guard let movedSrc = moveClipMarker(clipId: aId, isBeatMarker: isBeatMarker, fromSourceSec: oldSrc, toSourceSec: targetSrc) else {
                return nil
            }
            updatedMarkerSource = movedSrc
            finalTimelineSec = aStart + (movedSrc - CMTimeGetSeconds(aClip.sourceIn)) / aSpd
        } else {
            guard let movedStatic = moveTimelineCageBoundary(from: oldSeconds, to: clampedTimelineSec) else {
                return nil
            }
            finalTimelineSec = movedStatic
        }

        // 2. Aggiorna i bordi delle clip video (e relativo audio linkato dello stesso file)
        if let l = leftMatch {
            var updatedLeft = l.clip
            let lStart = CMTimeGetSeconds(updatedLeft.timelineStart)
            let lSpd = updatedLeft.speed > 0 ? updatedLeft.speed : 1.0
            let newDur = max(minClipDur, finalTimelineSec - lStart)
            let newOutSec = min(sourceBounds(for: updatedLeft).maxSec, CMTimeGetSeconds(updatedLeft.sourceIn) + newDur * lSpd)
            updatedLeft.sourceOut = CMTime(seconds: newOutSec, preferredTimescale: 600)
            videoTracks[l.tIdx].clips[l.cIdx] = updatedLeft
            syncLinkedAudioClip(for: updatedLeft, startTime: updatedLeft.timelineStart, sourceIn: updatedLeft.sourceIn, sourceOut: updatedLeft.sourceOut, speed: updatedLeft.speed, cageIndex: updatedLeft.cageIndex, span: updatedLeft.span)
        }

        if let r = rightMatch {
            var updatedRight = r.clip
            let rStart = CMTimeGetSeconds(updatedRight.timelineStart)
            let rSpd = updatedRight.speed > 0 ? updatedRight.speed : 1.0
            let deltaTL = finalTimelineSec - rStart
            let newSrcIn = max(sourceBounds(for: updatedRight).minSec, CMTimeGetSeconds(updatedRight.sourceIn) + deltaTL * rSpd)
            updatedRight.timelineStart = CMTime(seconds: finalTimelineSec, preferredTimescale: 600)
            updatedRight.sourceIn = CMTime(seconds: newSrcIn, preferredTimescale: 600)
            videoTracks[r.tIdx].clips[r.cIdx] = updatedRight
            syncLinkedAudioClip(for: updatedRight, startTime: updatedRight.timelineStart, sourceIn: updatedRight.sourceIn, sourceOut: updatedRight.sourceOut, speed: updatedRight.speed, cageIndex: updatedRight.cageIndex, span: updatedRight.span)
        }

        commitTimelineChange()
        return (finalTimelineSec, updatedMarkerSource)
    }

    private func fitClip(_ clip: inout TimelineClip, intoCageStart sIdx: Int, desiredSpan: Int, in activeCages: [RhythmicCage]) {
        guard sIdx >= 0, sIdx < activeCages.count else { return }
        if clip.priority == 4 {
            updateTier4CageMetadata(&clip, atCageIndex: sIdx, in: activeCages)
            return
        }
        let endIdx = min(activeCages.count - 1, sIdx + max(1, desiredSpan) - 1)
        let actualSpan = endIdx - sIdx + 1
        let combinedDur = activeCages[endIdx].endSeconds - activeCages[sIdx].startSeconds
        let spd = clip.speed > 0 ? clip.speed : 1.0
        let neededSource = combinedDur * spd
        let b = sourceBounds(for: clip)
        var newIn = max(b.minSec, min(b.maxSec, CMTimeGetSeconds(clip.sourceIn)))
        var newOut = newIn + neededSource
        if newOut > b.maxSec {
            newOut = b.maxSec
            newIn = max(b.minSec, newOut - neededSource)
        }
        clip.cageIndex = sIdx
        clip.span = actualSpan
        clip.timelineStart = activeCages[sIdx].startTime
        clip.sourceIn = CMTime(seconds: newIn, preferredTimescale: 600)
        clip.sourceOut = CMTime(seconds: newOut, preferredTimescale: 600)
    }

    /// Scambia di posto SOLO la clip selezionata con quella nella gabbia adiacente (sinistra -1, destra +1),
    /// oppure scorre nella gabbia vuota adiacente, senza spostare le altre clip o riempire gabbie vuote all'inizio.
    @discardableResult
    public func swapAdjacentCages(clipId: UUID, direction: Int) -> Bool {
        guard direction == -1 || direction == 1 else { return false }
        let activeCages = activeCageIntervals()
        guard !activeCages.isEmpty else { return false }

        for tIdx in 0..<videoTracks.count where !videoTracks[tIdx].isLocked {
            videoTracks[tIdx].clips.sort { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            guard let cIdx = videoTracks[tIdx].clips.firstIndex(where: { $0.id == clipId }) else { continue }
            var clipA = videoTracks[tIdx].clips[cIdx]
            guard !clipA.isEffectivelyLocked else { return false }
            guard let startA = resolvedCageIndex(for: clipA, in: activeCages) else { continue }
            let endA = resolvedEndCageIndex(for: clipA, startCageIdx: startA, in: activeCages)
            let spanA = max(1, endA - startA + 1)

            if direction < 0 {
                guard startA > 0 else { return false }
                if cIdx > 0 {
                    var clipB = videoTracks[tIdx].clips[cIdx - 1]
                    guard let startB = resolvedCageIndex(for: clipB, in: activeCages) else { return false }
                    let endB = resolvedEndCageIndex(for: clipB, startCageIdx: startB, in: activeCages)
                    let spanB = max(1, endB - startB + 1)

                    if endB < startA - 1 {
                        // Gabbia adiacente vuota a sinistra: sposta solo clipA di 1 gabbia a sinistra
                        fitClip(&clipA, intoCageStart: startA - 1, desiredSpan: spanA, in: activeCages)
                        videoTracks[tIdx].clips[cIdx] = clipA
                        syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                        commitTimelineChange()
                        return true
                    }

                    // Scambia solo clipA e clipB lasciando intatte tutte le altre clip e gabbie vuote
                    guard !clipB.isEffectivelyLocked else { return false }
                    fitClip(&clipA, intoCageStart: startB, desiredSpan: spanA, in: activeCages)
                    fitClip(&clipB, intoCageStart: startB + clipA.span, desiredSpan: spanB, in: activeCages)
                    videoTracks[tIdx].clips[cIdx - 1] = clipA
                    videoTracks[tIdx].clips[cIdx] = clipB
                    syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                    syncLinkedAudioClip(for: clipB, startTime: clipB.timelineStart, sourceIn: clipB.sourceIn, sourceOut: clipB.sourceOut, speed: clipB.speed, cageIndex: clipB.cageIndex, span: clipB.span)
                    commitTimelineChange()
                    return true
                } else {
                    // Prima clip della traccia con gabbie vuote prima: sposta di 1 gabbia a sinistra
                    fitClip(&clipA, intoCageStart: startA - 1, desiredSpan: spanA, in: activeCages)
                    videoTracks[tIdx].clips[cIdx] = clipA
                    syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                    commitTimelineChange()
                    return true
                }
            } else {
                guard endA + 1 < activeCages.count else { return false }
                if (cIdx + 1) < videoTracks[tIdx].clips.count {
                    var clipB = videoTracks[tIdx].clips[cIdx + 1]
                    guard let startB = resolvedCageIndex(for: clipB, in: activeCages) else { return false }
                    let endB = resolvedEndCageIndex(for: clipB, startCageIdx: startB, in: activeCages)
                    let spanB = max(1, endB - startB + 1)

                    if startB > endA + 1 {
                        // Gabbia adiacente vuota a destra: sposta solo clipA di 1 gabbia a destra
                        fitClip(&clipA, intoCageStart: startA + 1, desiredSpan: spanA, in: activeCages)
                        videoTracks[tIdx].clips[cIdx] = clipA
                        syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                        commitTimelineChange()
                        return true
                    }

                    // Scambia solo clipA e clipB lasciando intatte tutte le altre clip
                    guard !clipB.isEffectivelyLocked else { return false }
                    fitClip(&clipB, intoCageStart: startA, desiredSpan: spanB, in: activeCages)
                    fitClip(&clipA, intoCageStart: startA + clipB.span, desiredSpan: spanA, in: activeCages)
                    videoTracks[tIdx].clips[cIdx] = clipB
                    videoTracks[tIdx].clips[cIdx + 1] = clipA
                    syncLinkedAudioClip(for: clipB, startTime: clipB.timelineStart, sourceIn: clipB.sourceIn, sourceOut: clipB.sourceOut, speed: clipB.speed, cageIndex: clipB.cageIndex, span: clipB.span)
                    syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                    commitTimelineChange()
                    return true
                } else {
                    // Ultima clip della traccia con gabbie vuote dopo: sposta di 1 gabbia a destra
                    fitClip(&clipA, intoCageStart: startA + 1, desiredSpan: spanA, in: activeCages)
                    videoTracks[tIdx].clips[cIdx] = clipA
                    syncLinkedAudioClip(for: clipA, startTime: clipA.timelineStart, sourceIn: clipA.sourceIn, sourceOut: clipA.sourceOut, speed: clipA.speed, cageIndex: clipA.cageIndex, span: clipA.span)
                    commitTimelineChange()
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Modalità Confronta (Differenze temporanee in memoria)

    /// Costruisce una timeline temporanea (non salvata su DB) contenente tutto il girato presente in `source`
    /// che NON è incluso in `reference` (sottrazione esatta degli intervalli sorgente per ciascun media).
    public static func buildDifferenceCompareTimeline(
        source: TimelineModel,
        excludingReference reference: TimelineModel
    ) -> (timeline: TimelineModel, segmentCount: Int, totalSeconds: Double) {
        // 1. Raccogli e fondi tutti gli intervalli sorgente già utilizzati in `reference` per URL media
        var rawUsedByURL: [URL: [(start: Double, end: Double)]] = [:]
        for track in reference.videoTracks {
            for c in track.clips {
                let s = CMTimeGetSeconds(c.sourceIn)
                let e = CMTimeGetSeconds(c.sourceOut)
                if e - s > 0.02 {
                    rawUsedByURL[c.mediaItem.url, default: []].append((s, e))
                }
            }
        }
        for track in reference.audioTracks {
            for c in track.clips where c.beatMarkers.isEmpty && !c.mediaItem.hasVideo {
                let s = CMTimeGetSeconds(c.sourceIn)
                let e = CMTimeGetSeconds(c.sourceOut)
                if e - s > 0.02 {
                    rawUsedByURL[c.mediaItem.url, default: []].append((s, e))
                }
            }
        }

        var mergedUsedByURL: [URL: [(start: Double, end: Double)]] = [:]
        for (url, intervals) in rawUsedByURL {
            let sorted = intervals.sorted { $0.start < $1.start }
            var merged: [(start: Double, end: Double)] = []
            for iv in sorted {
                if let last = merged.last, iv.start <= last.end + 0.08 {
                    merged[merged.count - 1].end = max(last.end, iv.end)
                } else {
                    merged.append(iv)
                }
            }
            mergedUsedByURL[url] = merged
        }

        func subtractUsed(_ base: (start: Double, end: Double), used: [(start: Double, end: Double)]) -> [(start: Double, end: Double)] {
            var remaining: [(start: Double, end: Double)] = [base]
            for u in used {
                var next: [(start: Double, end: Double)] = []
                for r in remaining {
                    if u.end <= r.start + 0.02 || u.start >= r.end - 0.02 {
                        next.append(r)
                    } else {
                        if u.start > r.start + 0.02 {
                            next.append((r.start, min(r.end, u.start)))
                        }
                        if u.end < r.end - 0.02 {
                            next.append((max(r.start, u.end), r.end))
                        }
                    }
                }
                remaining = next
            }
            return remaining.filter { ($0.end - $0.start) >= 0.25 }
        }

        let compareTL = TimelineModel(
            name: "Confronto: \(source.name) − \(reference.name)",
            isSelection: false
        )
        compareTL.format = source.format
        compareTL.isTemporaryCompare = true
        compareTL.isRippleTrimMode = source.isRippleTrimMode
        compareTL.isLinkActive = true

        // Indicizza le clip audio di `source` per abbinarle alle clip video estratte
        let allSourceAudio = source.audioTracks.flatMap(\.clips)
        var cursorSec: Double = 0.0
        var totalDurSec: Double = 0.0
        var count = 0

        let sortedSourceVideos = source.videoTracks
            .flatMap(\.clips)
            .sorted {
                let c = CMTimeCompare($0.timelineStart, $1.timelineStart)
                if c != 0 { return c < 0 }
                return CMTimeCompare($0.sourceIn, $1.sourceIn) < 0
            }

        for vClip in sortedSourceVideos {
            let sIn = CMTimeGetSeconds(vClip.sourceIn)
            let sOut = CMTimeGetSeconds(vClip.sourceOut)
            guard sOut - sIn >= 0.25 else { continue }
            let diffs = subtractUsed((sIn, sOut), used: mergedUsedByURL[vClip.mediaItem.url] ?? [])
            guard !diffs.isEmpty else { continue }

            let hasLinkedAudio = vClip.mediaItem.hasAudio || (vClip.linkGroupId != nil && allSourceAudio.contains(where: { $0.linkGroupId == vClip.linkGroupId }))

            for diff in diffs {
                let dur = diff.end - diff.start
                let linkId: UUID? = hasLinkedAudio ? UUID() : nil
                let filteredMarkers = vClip.markers.filter { $0 >= diff.start - 0.01 && $0 <= diff.end + 0.01 }
                let tStart = CMTime(seconds: cursorSec, preferredTimescale: 600)
                let srcInT = CMTime(seconds: diff.start, preferredTimescale: 600)
                let srcOutT = CMTime(seconds: diff.end, preferredTimescale: 600)

                let newV = TimelineClip(
                    mediaItem: vClip.mediaItem,
                    sourceIn: srcInT,
                    sourceOut: srcOutT,
                    timelineStart: tStart,
                    trackIndex: 0,
                    mediaType: .video,
                    orientation: vClip.orientation,
                    linkGroupId: linkId,
                    speed: 1.0,
                    markers: filteredMarkers,
                    priority: vClip.priority,
                    isLocked: false,
                    selectionSourceIn: vClip.selectionSourceIn,
                    selectionSourceOut: vClip.selectionSourceOut,
                    colorTag: vClip.colorTag,
                    volumeDb: vClip.volumeDb,
                    fadeInSeconds: vClip.fadeInSeconds,
                    fadeOutSeconds: vClip.fadeOutSeconds,
                    voiceIsolation: vClip.voiceIsolation,
                    exposureOffset: vClip.exposureOffset,
                    shadows: vClip.shadows,
                    highlights: vClip.highlights,
                    wbTemp: vClip.wbTemp,
                    wbTint: vClip.wbTint,
                    contrastLum: vClip.contrastLum,
                    contrastNorm: vClip.contrastNorm,
                    hsvSaturation: vClip.hsvSaturation,
                    transformPrimary: vClip.transformPrimary,
                    transformSecondary: vClip.transformSecondary,
                    stabilization: vClip.stabilization
                )
                compareTL.videoTracks[0].clips.append(newV)

                if let lid = linkId {
                    let newA = TimelineClip(
                        mediaItem: vClip.mediaItem,
                        sourceIn: srcInT,
                        sourceOut: srcOutT,
                        timelineStart: tStart,
                        trackIndex: 0,
                        mediaType: .audio,
                        orientation: .normal,
                        linkGroupId: lid,
                        speed: 1.0,
                        markers: filteredMarkers,
                        priority: vClip.priority,
                        isLocked: false,
                        selectionSourceIn: vClip.selectionSourceIn,
                        selectionSourceOut: vClip.selectionSourceOut,
                        colorTag: vClip.colorTag,
                        volumeDb: vClip.volumeDb,
                        fadeInSeconds: vClip.fadeInSeconds,
                        fadeOutSeconds: vClip.fadeOutSeconds,
                        voiceIsolation: vClip.voiceIsolation
                    )
                    compareTL.audioTracks[0].clips.append(newA)
                }

                cursorSec += dur
                totalDurSec += dur
                count += 1
            }
        }

        // Includi eventuali clip solo-audio di `source` (non musicali) assenti in `reference`
        let sortedSourceAudioOnly = allSourceAudio
            .filter { !$0.mediaItem.hasVideo && $0.beatMarkers.isEmpty }
            .sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }

        for aClip in sortedSourceAudioOnly {
            let sIn = CMTimeGetSeconds(aClip.sourceIn)
            let sOut = CMTimeGetSeconds(aClip.sourceOut)
            guard sOut - sIn >= 0.25 else { continue }
            let diffs = subtractUsed((sIn, sOut), used: mergedUsedByURL[aClip.mediaItem.url] ?? [])
            for diff in diffs {
                let dur = diff.end - diff.start
                let newA = TimelineClip(
                    mediaItem: aClip.mediaItem,
                    sourceIn: CMTime(seconds: diff.start, preferredTimescale: 600),
                    sourceOut: CMTime(seconds: diff.end, preferredTimescale: 600),
                    timelineStart: CMTime(seconds: cursorSec, preferredTimescale: 600),
                    trackIndex: 0,
                    mediaType: .audio,
                    orientation: .normal,
                    linkGroupId: nil,
                    speed: 1.0,
                    markers: aClip.markers.filter { $0 >= diff.start - 0.01 && $0 <= diff.end + 0.01 },
                    priority: aClip.priority,
                    isLocked: false,
                    selectionSourceIn: diff.start,
                    selectionSourceOut: diff.end,
                    colorTag: aClip.colorTag,
                    volumeDb: aClip.volumeDb,
                    fadeInSeconds: aClip.fadeInSeconds,
                    fadeOutSeconds: aClip.fadeOutSeconds,
                    voiceIsolation: aClip.voiceIsolation
                )
                compareTL.audioTracks[0].clips.append(newA)
                cursorSec += dur
                totalDurSec += dur
                count += 1
            }
        }

        return (compareTL, count, totalDurSec)
    }

    /// Sposta una singola clip o un gruppo di clip selezionate a sinistra (`-1`) o a destra (`+1`) in una Selezione (`V1+A1`),
    /// mantenendo tutte le clip contigue da 00:00 e sincronizzando video e audio collegati.
    @discardableResult
    public func moveSelectedClipsInSelection(clipIds: Set<UUID>, direction: Int) -> Bool {
        guard isSelection, direction == -1 || direction == 1, !clipIds.isEmpty else { return false }

        let expandedIds = resolveSelectionCompanionClipIds(for: clipIds)
        let vClips = (videoTracks.first?.clips ?? []).sorted {
            let c = CMTimeCompare($0.timelineStart, $1.timelineStart)
            if c != 0 { return c < 0 }
            return CMTimeCompare($0.sourceIn, $1.sourceIn) < 0
        }
        let aClips = (audioTracks.first?.clips ?? []).sorted {
            let c = CMTimeCompare($0.timelineStart, $1.timelineStart)
            if c != 0 { return c < 0 }
            return CMTimeCompare($0.sourceIn, $1.sourceIn) < 0
        }

        struct SelectionSlot {
            var video: TimelineClip?
            var audio: TimelineClip?
            let isSelected: Bool
            let isLocked: Bool
            let isVisible: Bool
        }

        var usedAudioIds: Set<UUID> = []
        var slots: [SelectionSlot] = []
        slots.reserveCapacity(vClips.count + aClips.count)

        for v in vClips {
            var matchedAudio: TimelineClip? = nil
            if let lId = v.linkGroupId,
               let match = aClips.first(where: { !usedAudioIds.contains($0.id) && $0.linkGroupId == lId }) {
                matchedAudio = match
            } else {
                let vStart = CMTimeGetSeconds(v.timelineStart)
                let vEnd = CMTimeGetSeconds(v.timelineEnd)
                matchedAudio = aClips.first { a in
                    !usedAudioIds.contains(a.id)
                        && a.mediaItem.url == v.mediaItem.url
                        && abs(CMTimeGetSeconds(a.timelineStart) - vStart) < 0.05
                        && abs(CMTimeGetSeconds(a.timelineEnd) - vEnd) < 0.05
                }
            }
            if let a = matchedAudio {
                usedAudioIds.insert(a.id)
            }
            let sel = expandedIds.contains(v.id) || (matchedAudio.map { expandedIds.contains($0.id) } ?? false)
            let locked = v.isEffectivelyLocked || (matchedAudio?.isEffectivelyLocked ?? false)
            let visible = !isSmartFilterActive || smartFilter.matches(v) || (matchedAudio.map { smartFilter.matches($0) } ?? false)
            slots.append(SelectionSlot(video: v, audio: matchedAudio, isSelected: sel, isLocked: locked, isVisible: visible))
        }

        for a in aClips where !usedAudioIds.contains(a.id) {
            let sel = expandedIds.contains(a.id)
            let visible = !isSmartFilterActive || smartFilter.matches(a)
            slots.append(SelectionSlot(video: nil, audio: a, isSelected: sel, isLocked: a.isEffectivelyLocked, isVisible: visible))
        }

        guard slots.count >= 2 else { return false }

        let targetIndices = isSmartFilterActive ? slots.indices.filter { slots[$0].isVisible } : Array(slots.indices)
        guard targetIndices.count >= 2 else { return false }

        var didMove = false
        if direction < 0 {
            for k in 1..<targetIndices.count {
                let curIdx = targetIndices[k]
                let prevIdx = targetIndices[k - 1]
                if slots[curIdx].isSelected && !slots[curIdx].isLocked && !slots[prevIdx].isSelected && !slots[prevIdx].isLocked {
                    slots.swapAt(curIdx, prevIdx)
                    didMove = true
                }
            }
        } else {
            for k in stride(from: targetIndices.count - 2, through: 0, by: -1) {
                let curIdx = targetIndices[k]
                let nextIdx = targetIndices[k + 1]
                if slots[curIdx].isSelected && !slots[curIdx].isLocked && !slots[nextIdx].isSelected && !slots[nextIdx].isLocked {
                    slots.swapAt(curIdx, nextIdx)
                    didMove = true
                }
            }
        }

        guard didMove else { return false }

        var newVideo: [TimelineClip] = []
        var newAudio: [TimelineClip] = []
        var cursor: CMTime = .zero
        for slot in slots {
            let dur = max(slot.video?.duration ?? .zero, slot.audio?.duration ?? .zero)
            if var v = slot.video {
                v.timelineStart = cursor
                v.trackIndex = 0
                newVideo.append(v)
            }
            if var a = slot.audio {
                a.timelineStart = cursor
                a.trackIndex = 0
                newAudio.append(a)
            }
            cursor = CMTimeAdd(cursor, dur)
        }

        if !videoTracks.isEmpty {
            videoTracks[0].clips = newVideo
        }
        if !audioTracks.isEmpty {
            audioTracks[0].clips = newAudio
        }
        selectedClipIds = resolveSelectionCompanionClipIds(for: expandedIds)
        commitTimelineChange()
        return true
    }

    /// Restituisce uno snapshot coerente con ciò che è attualmente visibile in Vision
    /// (vista Album: clip da 1 frame per ciascun marcatore visibile; Selezione filtrata: solo clip filtrate compattate; altrimenti la timeline così com'è).
    public func materializedForExport() -> TimelineModel {
        if isAlbumMode {
            let exportTL = TimelineModel(name: "\(name) (Album)", isSelection: false)
            exportTL.format = format
            let seqFps = max(1.0, Double(format.fps > 0 ? format.fps : 25.0))
            let timescale = CMTimeScale(60000)
            let frameDur = CMTime(value: Int64((Double(timescale) / seqFps).rounded()), timescale: timescale)

            var clips: [TimelineClip] = []
            for (idx, block) in albumFrameBlocks().enumerated() {
                let itemDurSec = max(0.04, CMTimeGetSeconds(block.clip.mediaItem.duration))
                let maxInSec = max(0.0, itemDurSec - (1.0 / seqFps))
                let sInSec = min(maxInSec, max(0.0, block.markerSourceSeconds))
                let sIn = CMTime(seconds: sInSec, preferredTimescale: timescale)
                let sOut = CMTimeAdd(sIn, frameDur)
                let tlStart = CMTimeMultiply(frameDur, multiplier: Int32(idx))

                let singleFrameClip = TimelineClip(
                    mediaItem: block.clip.mediaItem,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: tlStart,
                    trackIndex: 0,
                    mediaType: .video,
                    orientation: block.clip.orientation,
                    speed: 1.0,
                    priority: block.clip.priority,
                    isLocked: block.clip.isLocked,
                    isApproved: block.clip.isApproved,
                    colorTag: block.clip.colorTag,
                    exposureOffset: block.clip.exposureOffset,
                    shadows: block.clip.shadows,
                    highlights: block.clip.highlights,
                    wbTemp: block.clip.wbTemp,
                    wbTint: block.clip.wbTint,
                    contrastLum: block.clip.contrastLum,
                    contrastNorm: block.clip.contrastNorm,
                    hsvSaturation: block.clip.hsvSaturation,
                    transformPrimary: block.clip.transformPrimary,
                    transformSecondary: block.clip.transformSecondary,
                    stabilization: block.clip.stabilization
                )
                clips.append(singleFrameClip)
            }
            exportTL.isHybridMode = isHybridMode
            exportTL.secondaryFormat = secondaryFormat
            exportTL.secondaryDefaultScaling = secondaryDefaultScaling
            exportTL.hybridViewerMode = hybridViewerMode
            exportTL.activeEditingSlot = activeEditingSlot
            exportTL.videoTracks = [TimelineTrack(id: 0, name: "V1", mediaType: .video, clips: clips)]
            exportTL.audioTracks = []
            return exportTL
        }

        if isSmartFilterActive {
            return compactedFilteredModel()
        }

        return self
    }

    /// Restituisce una copia esportabile risolta su uno specifico slot (`R1` o `R2`) con formato e trasformazioni finali.
    public func materializedForExport(resolvingSlot slot: TimelineResolutionSlot) -> TimelineModel {
        let base = materializedForExport()
        let slotFormat = format(for: slot)
        let copy = TimelineModel(name: base.name, isSelection: base.isSelection)
        copy.id = base.id
        copy.format = slotFormat
        copy.isHybridMode = false
        copy.secondaryFormat = nil
        copy.secondaryDefaultScaling = secondaryDefaultScaling
        copy.hybridViewerMode = .primary
        copy.activeEditingSlot = .primary
        copy.isLinkActive = base.isLinkActive
        copy.isSnappingActive = base.isSnappingActive
        copy.isSelectionFollowsPlayhead = base.isSelectionFollowsPlayhead
        copy.isRippleTrimMode = base.isRippleTrimMode
        copy.isCageLockActive = base.isCageLockActive
        copy.isSelectionSourceConstrained = base.isSelectionSourceConstrained
        copy.isEmptyGapsHighlighted = base.isEmptyGapsHighlighted
        copy.rhythmicCages = base.rhythmicCages
        copy.detectedBPM = base.detectedBPM
        copy.beatIntervalMode = base.beatIntervalMode
        copy.peakSensitivity = base.peakSensitivity
        copy.isRhythmicGridVisible = base.isRhythmicGridVisible
        copy.isAlbumMode = base.isAlbumMode
        copy.playheadSeconds = base.playheadSeconds
        copy.videoTracks = base.videoTracks.map { track in
            var t = track
            t.clips = track.clips.map { clip in
                var c = clip
                c.transformPrimary = resolvedTransform(for: clip, slot: slot)
                c.transformSecondary = nil
                return c
            }
            return t
        }
        copy.audioTracks = base.audioTracks
        copy.audioDuckingRules = base.audioDuckingRules
        return copy
    }

    private func exactFrameCMTime(for fps: Double) -> CMTime {
        let standards: [(fps: Double, num: CMTimeValue, den: CMTimeScale)] = [
            (23.976, 1001, 24000),
            (24.0, 1, 24),
            (25.0, 1, 25),
            (29.97, 1001, 30000),
            (30.0, 1, 30),
            (48.0, 1, 48),
            (50.0, 1, 50),
            (59.94, 1001, 60000),
            (60.0, 1, 60),
            (120.0, 1, 120)
        ]
        if let best = standards.min(by: { abs($0.fps - fps) < abs($1.fps - fps) }), abs(best.fps - fps) < 0.05 {
            return CMTime(value: best.num, timescale: best.den)
        }
        return CMTime(value: 1, timescale: CMTimeScale(max(1, Int32(fps.rounded()))))
    }

    /// Converte formato e frame rate della timeline o selezione preservando continuità dei tagli, gabbie e sincronia A/V.
    @discardableResult
    public func applyFormatConversion(to updatedFormat: TimelineFormat) -> (fpsChanged: Bool, adjustedClips: Int) {
        let oldFps = Double(format.fps > 1 ? format.fps : 25.0)
        let newFps = Double(updatedFormat.fps > 1 ? updatedFormat.fps : 25.0)
        self.format = updatedFormat

        guard abs(oldFps - newFps) >= 0.01 else {
            return (false, 0)
        }

        let frameDur = exactFrameCMTime(for: newFps)
        let frameSec = CMTimeGetSeconds(frameDur)
        let oldFrameSec = 1.0 / oldFps
        let seamTolerance = max(frameSec, oldFrameSec) * 1.5
        var adjustedCount = 0

        if playheadSeconds.isFinite && playheadSeconds > 0 {
            let pf = Int64((playheadSeconds / frameSec).rounded())
            playheadSeconds = Double(pf) * frameSec
        }

        if !rhythmicCages.isEmpty {
            var updatedCages: [RhythmicCage] = []
            updatedCages.reserveCapacity(rhythmicCages.count)
            var minStartFrame: Int64 = 0
            for (idx, cage) in rhythmicCages.enumerated() {
                let sFrame = max(minStartFrame, Int64((cage.startSeconds / frameSec).rounded()))
                let eFrame = max(sFrame + 1, Int64((cage.endSeconds / frameSec).rounded()))
                minStartFrame = eFrame
                updatedCages.append(RhythmicCage(
                    id: cage.id,
                    index: idx,
                    startSeconds: Double(sFrame) * frameSec,
                    durationSeconds: Double(eFrame - sFrame) * frameSec,
                    assignedClipId: cage.assignedClipId,
                    span: cage.span
                ))
            }
            rhythmicCages = updatedCages
        }

        if isSelection {
            var matchedAudioByLink: [UUID: CMTime] = [:]
            if !videoTracks.isEmpty {
                for cIdx in 0..<videoTracks[0].clips.count {
                    var clip = videoTracks[0].clips[cIdx]
                    let durSec = max(frameSec, CMTimeGetSeconds(clip.duration))
                    let frames = max(1, Int64((durSec / frameSec).rounded()))
                    let spd = clip.speed > 0 ? clip.speed : 1.0
                    let targetDur = CMTimeMultiply(frameDur, multiplier: Int32(frames))
                    let bounds = sourceBounds(for: clip)
                    let maxOut = max(CMTimeGetSeconds(clip.sourceOut), bounds.maxSec)
                    let targetOutSec = min(maxOut, CMTimeGetSeconds(clip.sourceIn) + CMTimeGetSeconds(targetDur) * spd)
                    let targetOut = CMTime(seconds: max(CMTimeGetSeconds(clip.sourceIn) + frameSec * spd, targetOutSec), preferredTimescale: 600)
                    if CMTimeCompare(targetOut, clip.sourceOut) != 0 {
                        clip.sourceOut = targetOut
                        videoTracks[0].clips[cIdx] = clip
                        adjustedCount += 1
                    }
                    if let lId = clip.linkGroupId {
                        matchedAudioByLink[lId] = clip.sourceOut
                    }
                }
            }
            if !audioTracks.isEmpty {
                for cIdx in 0..<audioTracks[0].clips.count {
                    var aClip = audioTracks[0].clips[cIdx]
                    if let lId = aClip.linkGroupId, let vOut = matchedAudioByLink[lId] {
                        let maxA = max(CMTimeGetSeconds(aClip.sourceOut), CMTimeGetSeconds(aClip.mediaItem.duration))
                        aClip.sourceOut = CMTime(seconds: min(maxA, CMTimeGetSeconds(vOut)), preferredTimescale: 600)
                        audioTracks[0].clips[cIdx] = aClip
                    } else {
                        let durSec = max(frameSec, CMTimeGetSeconds(aClip.duration))
                        let frames = max(1, Int64((durSec / frameSec).rounded()))
                        let spd = aClip.speed > 0 ? aClip.speed : 1.0
                        let targetDur = CMTimeMultiply(frameDur, multiplier: Int32(frames))
                        let maxOut = max(CMTimeGetSeconds(aClip.sourceOut), CMTimeGetSeconds(aClip.mediaItem.duration))
                        let targetOutSec = min(maxOut, CMTimeGetSeconds(aClip.sourceIn) + CMTimeGetSeconds(targetDur) * spd)
                        aClip.sourceOut = CMTime(seconds: max(CMTimeGetSeconds(aClip.sourceIn) + frameSec * spd, targetOutSec), preferredTimescale: 600)
                        audioTracks[0].clips[cIdx] = aClip
                    }
                }
            }
            repackSelectionContiguously()
            commitTimelineChange()
            return (true, adjustedCount)
        }

        var syncedAudioByLink: [UUID: (start: CMTime, sourceOut: CMTime)] = [:]
        for tIdx in 0..<videoTracks.count {
            var sorted = videoTracks[tIdx].clips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            var minAllowedFrame: Int64 = 0
            for i in 0..<sorted.count {
                var clip = sorted[i]
                let rawStart = max(0.0, CMTimeGetSeconds(clip.timelineStart))
                let rawDur = max(frameSec, CMTimeGetSeconds(clip.duration))
                let rawEnd = rawStart + rawDur
                let startFrame = max(minAllowedFrame, Int64((rawStart / frameSec).rounded()))

                let endFrame: Int64
                if i + 1 < sorted.count {
                    let nextRawStart = max(0.0, CMTimeGetSeconds(sorted[i + 1].timelineStart))
                    let nextStartFrame = max(startFrame + 1, Int64((nextRawStart / frameSec).rounded()))
                    if abs(nextRawStart - rawEnd) <= seamTolerance {
                        endFrame = nextStartFrame
                    } else {
                        endFrame = startFrame + max(1, Int64((rawDur / frameSec).rounded()))
                    }
                } else {
                    endFrame = startFrame + max(1, Int64((rawDur / frameSec).rounded()))
                }
                minAllowedFrame = endFrame

                let newStart = CMTimeMultiply(frameDur, multiplier: Int32(startFrame))
                let targetDur = CMTimeMultiply(frameDur, multiplier: Int32(max(1, endFrame - startFrame)))
                let spd = clip.speed > 0 ? clip.speed : 1.0
                let bounds = sourceBounds(for: clip)
                let maxOut = max(CMTimeGetSeconds(clip.sourceOut), bounds.maxSec)
                let newOutSec = min(maxOut, CMTimeGetSeconds(clip.sourceIn) + CMTimeGetSeconds(targetDur) * spd)
                let newOut = CMTime(seconds: max(CMTimeGetSeconds(clip.sourceIn) + frameSec * spd, newOutSec), preferredTimescale: 600)

                if CMTimeCompare(newStart, clip.timelineStart) != 0 || CMTimeCompare(newOut, clip.sourceOut) != 0 {
                    adjustedCount += 1
                }
                clip.timelineStart = newStart
                clip.sourceOut = newOut
                sorted[i] = clip
                if isLinkActive, let lId = clip.linkGroupId {
                    syncedAudioByLink[lId] = (newStart, newOut)
                }
            }
            videoTracks[tIdx].clips = sorted
        }

        for tIdx in 0..<audioTracks.count {
            var sorted = audioTracks[tIdx].clips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
            for i in 0..<sorted.count {
                var aClip = sorted[i]
                if let lId = aClip.linkGroupId, let vSync = syncedAudioByLink[lId] {
                    aClip.timelineStart = vSync.start
                    let maxA = max(CMTimeGetSeconds(aClip.sourceOut), CMTimeGetSeconds(aClip.mediaItem.duration))
                    aClip.sourceOut = CMTime(seconds: min(maxA, CMTimeGetSeconds(vSync.sourceOut)), preferredTimescale: 600)
                    sorted[i] = aClip
                } else {
                    let rawStart = max(0.0, CMTimeGetSeconds(aClip.timelineStart))
                    let alignedFrame = max(0, Int64((rawStart / frameSec).rounded()))
                    aClip.timelineStart = CMTimeMultiply(frameDur, multiplier: Int32(alignedFrame))
                    sorted[i] = aClip
                }
            }
            audioTracks[tIdx].clips = sorted
        }

        commitTimelineChange()
        return (true, adjustedCount)
    }

    private func commitTimelineChange() {
        _ = sanitizeTrackOverlaps()
        onModelChanged?()
    }

    /// Garantisce l'assenza di sovrapposizioni tra clip adiacenti sulla stessa traccia (video o audio).
    /// Se due clip si sovrappongono oltre `tolerance` secondi, taglia la coda della clip precedente al punto di inizio della successiva
    /// (o avanza la testa della successiva se la precedente è bloccata), spostando su una traccia libera solo duplicati con inizio identico.
    @discardableResult
    public func sanitizeTrackOverlaps(tolerance: Double = 0.0005, respectingLocks: Bool = true) -> Bool {
        let minClipDur = 0.04
        var didModify = false

        func sortClips(_ clips: [TimelineClip]) -> [TimelineClip] {
            clips.sorted { a, b in
                let asSec = CMTimeGetSeconds(a.timelineStart)
                let bsSec = CMTimeGetSeconds(b.timelineStart)
                if abs(asSec - bsSec) > 0.0005 { return asSec < bsSec }
                if a.isEffectivelyLocked != b.isEffectivelyLocked { return a.isEffectivelyLocked }
                return CMTimeGetSeconds(a.timelineEnd) > CMTimeGetSeconds(b.timelineEnd)
            }
        }

        func canPlace(_ candidate: TimelineClip, on clips: [TimelineClip]) -> Bool {
            let cs = CMTimeGetSeconds(candidate.timelineStart)
            let ce = CMTimeGetSeconds(candidate.timelineEnd)
            for other in clips {
                let os = CMTimeGetSeconds(other.timelineStart)
                let oe = CMTimeGetSeconds(other.timelineEnd)
                if max(cs, os) < min(ce, oe) - tolerance {
                    return false
                }
            }
            return true
        }

        func resolveTrackList(_ tracks: inout [TimelineTrack], isVideo: Bool) {
            var spilloverByOrigin: [(originTrackIdx: Int, clip: TimelineClip)] = []

            for tIdx in 0..<tracks.count {
                if respectingLocks && tracks[tIdx].isLocked { continue }
                guard tracks[tIdx].clips.count > 1 else { continue }

                var clips = sortClips(tracks[tIdx].clips)
                var i = 0
                while i + 1 < clips.count {
                    var left = clips[i]
                    var right = clips[i + 1]
                    let lStart = CMTimeGetSeconds(left.timelineStart)
                    let lEnd = CMTimeGetSeconds(left.timelineEnd)
                    let rStart = CMTimeGetSeconds(right.timelineStart)
                    let rEnd = CMTimeGetSeconds(right.timelineEnd)

                    if lEnd <= rStart + tolerance {
                        i += 1
                        continue
                    }

                    didModify = true
                    let leftLocked = respectingLocks && left.isEffectivelyLocked
                    let rightLocked = respectingLocks && right.isEffectivelyLocked

                    if (rStart - lStart >= minClipDur) && !(leftLocked && !rightLocked) {
                        let lSpd = left.speed > 0 ? left.speed : 1.0
                        let clampedDur = max(minClipDur, rStart - lStart)
                        if abs(lSpd - 1.0) < 0.0001 {
                            left.sourceOut = CMTimeAdd(left.sourceIn, CMTimeSubtract(right.timelineStart, left.timelineStart))
                        } else {
                            let targetOutTicks = Int64(floor((CMTimeGetSeconds(left.sourceIn) + clampedDur * lSpd) * 600.0))
                            let minOutTicks = Int64(ceil((CMTimeGetSeconds(left.sourceIn) + 0.004 * lSpd) * 600.0))
                            left.sourceOut = CMTime(value: max(minOutTicks, targetOutTicks), timescale: 600)
                        }
                        if CMTimeGetSeconds(left.timelineEnd) > rStart + 0.0001 {
                            let fallbackTicks = Int64(floor((CMTimeGetSeconds(left.sourceIn) + max(0.004, rStart - lStart) * lSpd) * 600.0))
                            if fallbackTicks > left.sourceIn.value && fallbackTicks < left.sourceOut.value {
                                left.sourceOut = CMTime(value: fallbackTicks, timescale: 600)
                            }
                        }
                        let updatedDur = max(0.0, CMTimeGetSeconds(left.duration))
                        left.fadeInSeconds = min(left.fadeInSeconds, updatedDur)
                        left.fadeOutSeconds = min(left.fadeOutSeconds, updatedDur)
                        clips[i] = left
                        i += 1
                    } else if !rightLocked && (rEnd - lEnd >= minClipDur) {
                        let rSpd = right.speed > 0 ? right.speed : 1.0
                        let shiftSec = max(0.0, lEnd - rStart)
                        let maxOut = CMTimeGetSeconds(right.sourceOut)
                        let newInSec = min(maxOut - 0.004 * rSpd, CMTimeGetSeconds(right.sourceIn) + shiftSec * rSpd)
                        right.timelineStart = left.timelineEnd
                        right.sourceIn = CMTime(seconds: max(0.0, newInSec), preferredTimescale: 600)
                        let updatedDur = max(0.0, CMTimeGetSeconds(right.duration))
                        right.fadeInSeconds = min(right.fadeInSeconds, updatedDur)
                        right.fadeOutSeconds = min(right.fadeOutSeconds, updatedDur)
                        clips[i + 1] = right
                        let tail = sortClips(Array(clips[(i + 1)...]))
                        clips.replaceSubrange((i + 1)..., with: tail)
                    } else {
                        let displaced = clips.remove(at: i + 1)
                        spilloverByOrigin.append((originTrackIdx: tIdx, clip: displaced))
                    }
                }
                tracks[tIdx].clips = clips
            }

            for entry in spilloverByOrigin {
                var moved = entry.clip
                var placedIdx: Int? = nil
                for candIdx in (entry.originTrackIdx + 1)..<tracks.count {
                    if respectingLocks && tracks[candIdx].isLocked { continue }
                    if canPlace(moved, on: tracks[candIdx].clips) {
                        placedIdx = candIdx
                        break
                    }
                }
                if let dest = placedIdx {
                    moved.trackIndex = dest
                    tracks[dest].clips.append(moved)
                    tracks[dest].clips = sortClips(tracks[dest].clips)
                } else {
                    let newId = tracks.count
                    let prefix = isVideo ? "V" : "A"
                    moved.trackIndex = newId
                    tracks.append(TimelineTrack(id: newId, name: "\(prefix)\(newId + 1)", mediaType: isVideo ? .video : .audio, clips: [moved]))
                }
            }
        }

        resolveTrackList(&videoTracks, isVideo: true)
        resolveTrackList(&audioTracks, isVideo: false)
        return didModify
    }

    // MARK: - Smart Restore & Merge (Selezione Scarti -> Selezione AI Sorgente)

    public struct SmartRestoreResult {
        public let restoredCount: Int
        public let mergedCount: Int
        public let insertedCount: Int
        public let summary: String
    }

    /// Ripristina clip da una Selezione Scarti (`rejectedTL`) nella Selezione AI collegata (`targetTL`).
    /// Se uno spezzone è adiacente o sovrapposto (`<= 0.45s`) a una o più clip dello stesso file già presenti
    /// in `targetTL`, **fonde ed estende in modo continuo** la clip esistente (sia video che audio collegato)
    /// invece di creare un taglio adiacente. Rimuove quindi le clip ripristinate da `rejectedTL` e compatta entrambe.
    public static func smartRestoreClips(
        clipIds: Set<UUID>,
        from rejectedTL: TimelineModel,
        into targetTL: TimelineModel
    ) -> SmartRestoreResult {
        guard !clipIds.isEmpty,
              !rejectedTL.videoTracks.isEmpty,
              !targetTL.videoTracks.isEmpty else {
            return SmartRestoreResult(restoredCount: 0, mergedCount: 0, insertedCount: 0, summary: "Nessuna clip da ripristinare")
        }

        // Resolve linked video clip IDs even if the user only selected the audio companion
        var targetVideoIds = Set<UUID>()
        var linkGroupIdsFromSelection = Set<UUID>()
        for aClip in rejectedTL.audioTracks.flatMap(\.clips) where clipIds.contains(aClip.id) {
            if let lg = aClip.linkGroupId { linkGroupIdsFromSelection.insert(lg) }
        }
        for vClip in rejectedTL.videoTracks[0].clips {
            if clipIds.contains(vClip.id) || (vClip.linkGroupId != nil && linkGroupIdsFromSelection.contains(vClip.linkGroupId!)) {
                targetVideoIds.insert(vClip.id)
            }
        }

        let toRestore = rejectedTL.videoTracks[0].clips
            .filter { targetVideoIds.contains($0.id) }
            .sorted { CMTimeGetSeconds($0.timelineStart) < CMTimeGetSeconds($1.timelineStart) }
        guard !toRestore.isEmpty else {
            return SmartRestoreResult(restoredCount: 0, mergedCount: 0, insertedCount: 0, summary: "Nessuna clip video selezionata negli scarti")
        }

        if targetTL.audioTracks.isEmpty {
            targetTL.audioTracks.append(TimelineTrack(id: 0, name: "A1", mediaType: .audio))
        }

        let mergeTolerance = 0.45
        var mergedCount = 0
        var insertedCount = 0
        var lastDetail = ""
        var removedRejectedLinkIds = Set<UUID>()
        let firstRemovedIndex = rejectedTL.videoTracks[0].clips.firstIndex(where: { targetVideoIds.contains($0.id) }) ?? 0

        for rClip in toRestore {
            if let lg = rClip.linkGroupId { removedRejectedLinkIds.insert(lg) }
            let rIn = CMTimeGetSeconds(rClip.sourceIn)
            let rOut = CMTimeGetSeconds(rClip.sourceOut)
            let mediaId = rClip.mediaItem.id

            // Find all clips in targetTL of the same media touching/overlapping [rIn, rOut] within tolerance
            let touchedIndices = targetTL.videoTracks[0].clips.indices.filter { idx in
                let c = targetTL.videoTracks[0].clips[idx]
                guard c.mediaItem.id == mediaId else { return false }
                let cIn = CMTimeGetSeconds(c.sourceIn)
                let cOut = CMTimeGetSeconds(c.sourceOut)
                return cOut >= rIn - mergeTolerance && cIn <= rOut + mergeTolerance
            }.sorted {
                CMTimeGetSeconds(targetTL.videoTracks[0].clips[$0].sourceIn) < CMTimeGetSeconds(targetTL.videoTracks[0].clips[$1].sourceIn)
            }

            if !touchedIndices.isEmpty {
                // SMART MERGE / CONTINUATION
                let primaryIdx = touchedIndices[0]
                var primary = targetTL.videoTracks[0].clips[primaryIdx]
                var newIn = rIn
                var newOut = rOut
                var combinedMarkers = primary.markers
                var bestPriority = primary.priority

                func mergePriority(_ a: Int?, _ b: Int?) -> Int? {
                    switch (a, b) {
                    case (nil, let x): return x
                    case (let x, nil): return x
                    case (4?, _), (_, 4?): return 4
                    case (let x?, let y?): return max(x, y)
                    }
                }
                func appendUniqueMarkers(_ dst: inout [Double], _ src: [Double]) {
                    for m in src {
                        if !dst.contains(where: { abs($0 - m) < 0.1 }) {
                            dst.append(m)
                        }
                    }
                }

                for idx in touchedIndices {
                    let c = targetTL.videoTracks[0].clips[idx]
                    newIn = min(newIn, CMTimeGetSeconds(c.sourceIn))
                    newOut = max(newOut, CMTimeGetSeconds(c.sourceOut))
                    if idx != primaryIdx {
                        appendUniqueMarkers(&combinedMarkers, c.markers)
                        bestPriority = mergePriority(bestPriority, c.priority)
                    }
                }
                appendUniqueMarkers(&combinedMarkers, rClip.markers)
                combinedMarkers.sort()
                bestPriority = mergePriority(bestPriority, rClip.priority)

                let newInCM = CMTime(seconds: max(0.0, newIn), preferredTimescale: 600)
                let newOutCM = CMTime(seconds: max(newIn + 0.1, newOut), preferredTimescale: 600)

                primary.sourceIn = newInCM
                primary.sourceOut = newOutCM
                primary.selectionSourceIn = max(0.0, newIn)
                primary.selectionSourceOut = max(newIn + 0.1, newOut)
                primary.markers = combinedMarkers
                primary.priority = bestPriority
                targetTL.videoTracks[0].clips[primaryIdx] = primary

                // Extend matching linked audio companion
                if let pLink = primary.linkGroupId,
                   let aIdx = targetTL.audioTracks[0].clips.firstIndex(where: { $0.linkGroupId == pLink }) {
                    var aClip = targetTL.audioTracks[0].clips[aIdx]
                    aClip.sourceIn = newInCM
                    aClip.sourceOut = newOutCM
                    aClip.selectionSourceIn = max(0.0, newIn)
                    aClip.selectionSourceOut = max(newIn + 0.1, newOut)
                    aClip.markers = combinedMarkers
                    aClip.priority = bestPriority
                    targetTL.audioTracks[0].clips[aIdx] = aClip
                }

                // If bridging >= 2 existing clips, remove the extra merged video + audio clips
                if touchedIndices.count >= 2 {
                    var extraLinkIds = Set<UUID>()
                    for extraIdx in touchedIndices.dropFirst().reversed() {
                        if let lg = targetTL.videoTracks[0].clips[extraIdx].linkGroupId {
                            extraLinkIds.insert(lg)
                        }
                        targetTL.videoTracks[0].clips.remove(at: extraIdx)
                    }
                    if !extraLinkIds.isEmpty {
                        targetTL.audioTracks[0].clips.removeAll { c in
                            c.linkGroupId.map { extraLinkIds.contains($0) } ?? false
                        }
                    }
                }

                mergedCount += 1
                lastDetail = String(format: "unito: %.1fs → %.1fs", newIn, newOut)
            } else {
                // SMART CHRONOLOGICAL INSERT
                let sameMediaIndices = targetTL.videoTracks[0].clips.indices.filter {
                    targetTL.videoTracks[0].clips[$0].mediaItem.id == mediaId
                }
                let insertIdx: Int
                if !sameMediaIndices.isEmpty {
                    if let afterTarget = sameMediaIndices.first(where: { CMTimeGetSeconds(targetTL.videoTracks[0].clips[$0].sourceIn) > rIn }) {
                        insertIdx = afterTarget
                    } else {
                        insertIdx = sameMediaIndices.last! + 1
                    }
                } else if let namePos = targetTL.videoTracks[0].clips.firstIndex(where: {
                    $0.mediaItem.name.localizedStandardCompare(rClip.mediaItem.name) == .orderedDescending
                }) {
                    insertIdx = namePos
                } else {
                    insertIdx = targetTL.videoTracks[0].clips.count
                }

                let rejectedHadAudio = rClip.linkGroupId.map { lg in
                    rejectedTL.audioTracks.first?.clips.contains(where: { $0.linkGroupId == lg }) ?? false
                } ?? false
                let shouldAddAudio = rClip.mediaItem.hasAudio && (rejectedHadAudio || !(targetTL.audioTracks[0].clips.isEmpty))
                let newLinkId: UUID? = shouldAddAudio ? UUID() : nil
                let restoredPriority = rClip.priority ?? 2

                let newV = TimelineClip(
                    mediaItem: rClip.mediaItem,
                    sourceIn: rClip.sourceIn,
                    sourceOut: rClip.sourceOut,
                    timelineStart: .zero,
                    trackIndex: 0,
                    mediaType: .video,
                    orientation: rClip.orientation,
                    linkGroupId: newLinkId,
                    markers: rClip.markers,
                    priority: restoredPriority,
                    selectionSourceIn: rIn,
                    selectionSourceOut: rOut,
                    exposureOffset: rClip.exposureOffset,
                    shadows: rClip.shadows,
                    highlights: rClip.highlights,
                    wbTemp: rClip.wbTemp,
                    wbTint: rClip.wbTint,
                    contrastLum: rClip.contrastLum,
                    contrastNorm: rClip.contrastNorm,
                    hsvSaturation: rClip.hsvSaturation,
                    transformPrimary: rClip.transformPrimary,
                    transformSecondary: rClip.transformSecondary,
                    stabilization: rClip.stabilization
                )
                targetTL.videoTracks[0].clips.insert(newV, at: insertIdx)

                if shouldAddAudio {
                    let newA = TimelineClip(
                        mediaItem: rClip.mediaItem,
                        sourceIn: rClip.sourceIn,
                        sourceOut: rClip.sourceOut,
                        timelineStart: .zero,
                        trackIndex: 0,
                        mediaType: .audio,
                        orientation: .normal,
                        linkGroupId: newLinkId,
                        markers: rClip.markers,
                        priority: restoredPriority,
                        selectionSourceIn: rIn,
                        selectionSourceOut: rOut
                    )
                    targetTL.audioTracks[0].clips.append(newA)
                }

                insertedCount += 1
                lastDetail = String(format: "inserito: %.1fs → %.1fs", rIn, rOut)
            }
        }

        // Compact targetTL contiguously and keep linked audio aligned with video
        func compactSelection(_ tl: TimelineModel) {
            guard !tl.videoTracks.isEmpty else { return }
            var cursor = CMTime.zero
            var startByLinkId: [UUID: CMTime] = [:]
            for idx in 0..<tl.videoTracks[0].clips.count {
                tl.videoTracks[0].clips[idx].timelineStart = cursor
                let c = tl.videoTracks[0].clips[idx]
                if let lg = c.linkGroupId {
                    startByLinkId[lg] = cursor
                }
                cursor = CMTimeAdd(cursor, max(.zero, c.duration))
            }
            if !tl.audioTracks.isEmpty {
                for idx in 0..<tl.audioTracks[0].clips.count {
                    if let lg = tl.audioTracks[0].clips[idx].linkGroupId, let vStart = startByLinkId[lg] {
                        tl.audioTracks[0].clips[idx].timelineStart = vStart
                    }
                }
                tl.audioTracks[0].clips.sort {
                    CMTimeGetSeconds($0.timelineStart) < CMTimeGetSeconds($1.timelineStart)
                }
            }
        }

        compactSelection(targetTL)

        // Remove restored clips from rejectedTL and compact
        rejectedTL.videoTracks[0].clips.removeAll { targetVideoIds.contains($0.id) }
        if !rejectedTL.audioTracks.isEmpty && !removedRejectedLinkIds.isEmpty {
            rejectedTL.audioTracks[0].clips.removeAll { c in
                c.linkGroupId.map { removedRejectedLinkIds.contains($0) } ?? false
            }
        }
        compactSelection(rejectedTL)

        // Auto-select next clip in rejectedTL for rapid sequential ⇧R reviewing
        if !rejectedTL.videoTracks[0].clips.isEmpty {
            let nextIdx = min(firstRemovedIndex, rejectedTL.videoTracks[0].clips.count - 1)
            let nextClip = rejectedTL.videoTracks[0].clips[nextIdx]
            var nextSel: Set<UUID> = [nextClip.id]
            if let lg = nextClip.linkGroupId,
               let aComp = rejectedTL.audioTracks.first?.clips.first(where: { $0.linkGroupId == lg }) {
                nextSel.insert(aComp.id)
            }
            rejectedTL.selectedClipIds = nextSel
        } else {
            rejectedTL.selectedClipIds = []
        }

        let total = mergedCount + insertedCount
        let summary: String
        if total == 1 {
            summary = "Ripristinato in '\(targetTL.name)' (\(lastDetail))"
        } else {
            summary = "Ripristinati \(total) spezzoni in '\(targetTL.name)' (\(mergedCount) uniti, \(insertedCount) inseriti)"
        }
        return SmartRestoreResult(
            restoredCount: total,
            mergedCount: mergedCount,
            insertedCount: insertedCount,
            summary: summary
        )
    }
}
