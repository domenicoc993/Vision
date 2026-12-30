import Foundation
import SQLite3
import CoreMedia
import AVFoundation

// MARK: - Codable DTO Models for Complete Project Storage
public struct MediaItemData: Codable {
    public var id: UUID
    public var urlPath: String
    public var name: String
    public var originalFileName: String?
    public var fileSizeBytes: Int64?
    public var durationSeconds: Double
    public var width: Double
    public var height: Double
    public var frameRate: Float
    public var hasVideo: Bool
    public var hasAudio: Bool
    public var videoCodec: String
    public var audioTrackCount: Int
    public var orientation: String
    public var proxyURLPath: String?
    public var beatAnalysis: SavedBeatAnalysis?

    public init(item: MediaItem) {
        self.id = item.id
        self.urlPath = item.url.path
        self.name = item.name
        self.originalFileName = item.matchFileName
        self.fileSizeBytes = item.fileSizeBytes ?? MediaItem.measureFileSizeBytes(at: item.url)
        self.durationSeconds = CMTimeGetSeconds(item.duration)
        self.width = Double(item.resolution.width)
        self.height = Double(item.resolution.height)
        self.frameRate = item.frameRate
        self.hasVideo = item.hasVideo
        self.hasAudio = item.hasAudio
        self.videoCodec = item.videoCodec
        self.audioTrackCount = item.audioTrackCount
        self.orientation = item.orientation.rawValue
        self.proxyURLPath = item.proxyURL?.path
        self.beatAnalysis = item.beatAnalysis
    }

    public func toMediaItem() -> MediaItem {
        var url = URL(fileURLWithPath: urlPath)
        if !FileManager.default.fileExists(atPath: url.path) {
            // Se il file non esiste, prova a verificare se il volume è stato rinominato (es. Lavoro Apple -> Lavoro A)
            if let volumes = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil) {
                let components = url.pathComponents
                if components.count > 3 && components[1] == "Volumes" {
                    let subPath = components.dropFirst(3).joined(separator: "/")
                    for vol in volumes {
                        let candidate = vol.appendingPathComponent(subPath)
                        if FileManager.default.fileExists(atPath: candidate.path) {
                            url = candidate
                            break
                        }
                    }
                }
            }
        }

        let resolvedOriginalName = (originalFileName?.isEmpty == false) ? originalFileName! : url.lastPathComponent
        let resolvedByteSize = fileSizeBytes ?? MediaItem.measureFileSizeBytes(at: url)
        let proxy = proxyURLPath.map { URL(fileURLWithPath: $0) }
        let orient = ClipOrientation(rawValue: orientation) ?? .normal
        return MediaItem(
            id: id,
            url: url,
            name: name,
            originalFileName: resolvedOriginalName,
            fileSizeBytes: resolvedByteSize,
            duration: CMTime(seconds: durationSeconds, preferredTimescale: 600),
            resolution: CGSize(width: width, height: height),
            frameRate: frameRate,
            hasVideo: hasVideo,
            hasAudio: hasAudio,
            videoCodec: videoCodec,
            audioTrackCount: audioTrackCount,
            orientation: orient,
            proxyURL: proxy,
            beatAnalysis: beatAnalysis
        )
    }
}

public struct TimelineClipData: Codable {
    public var id: UUID
    public var mediaItemId: UUID
    public var sourceInSeconds: Double
    public var sourceOutSeconds: Double
    public var timelineStartSeconds: Double
    public var trackIndex: Int
    public var mediaType: String
    public var orientation: String
    public var linkGroupId: UUID?
    public var isOrphan: Bool
    public var speed: Double?
    public var cageIndex: Int?
    public var span: Int?
    public var beatMarkers: [Double]?
    public var beatBPM: Double?
    public var markers: [Double]?
    public var priority: Int?
    public var isLocked: Bool?
    public var isApproved: Bool?
    public var isDisabled: Bool?
    public var selectionSourceIn: Double?
    public var selectionSourceOut: Double?
    public var colorTag: String?
    public var volumeDb: Double?
    public var fadeInSeconds: Double?
    public var fadeOutSeconds: Double?
    public var voiceIsolationEnabled: Bool?
    public var voiceIsolationEngine: String?
    public var voiceIsolationIntensity: Double?
    public var exposureOffset: Double?
    public var shadows: Double?
    public var highlights: Double?
    public var wbTemp: Double?
    public var wbTint: Double?
    public var contrastLum: Double?
    public var contrastNorm: Double?
    public var hsvSaturation: Double?
    public var transformPrimary: ClipTransform?
    public var transformSecondary: ClipTransform?
    public var stabilizationEnabled: Bool?
    public var stabilizationMode: String?
    public var stabilizationCameraLock: Bool?
    public var stabilizationZoom: Bool?
    public var stabilizationCroppingRatio: Double?
    public var stabilizationSmooth: Double?
    public var stabilizationStrength: Double?
    public var stabilizationRollingShutter: Double?

    public init(clip: TimelineClip) {
        self.id = clip.id
        self.mediaItemId = clip.mediaItem.id
        self.sourceInSeconds = CMTimeGetSeconds(clip.sourceIn)
        self.sourceOutSeconds = CMTimeGetSeconds(clip.sourceOut)
        self.timelineStartSeconds = CMTimeGetSeconds(clip.timelineStart)
        self.trackIndex = clip.trackIndex
        self.mediaType = clip.mediaType.rawValue
        self.orientation = clip.orientation.rawValue
        self.linkGroupId = clip.linkGroupId
        self.isOrphan = clip.isOrphan
        self.speed = clip.speed
        self.cageIndex = clip.cageIndex
        self.span = clip.span
        self.beatMarkers = clip.beatMarkers.isEmpty ? nil : clip.beatMarkers
        self.beatBPM = clip.beatBPM
        self.markers = clip.markers.isEmpty ? nil : clip.markers
        self.priority = clip.priority
        self.isLocked = clip.isLocked ? true : nil
        self.isApproved = clip.isApproved ? true : nil
        self.isDisabled = clip.isEnabled ? nil : true
        self.selectionSourceIn = clip.selectionSourceIn
        self.selectionSourceOut = clip.selectionSourceOut
        self.colorTag = clip.colorTag?.rawValue
        self.volumeDb = abs(clip.volumeDb) > 0.01 ? clip.volumeDb : nil
        self.fadeInSeconds = clip.fadeInSeconds > 0.001 ? clip.fadeInSeconds : nil
        self.fadeOutSeconds = clip.fadeOutSeconds > 0.001 ? clip.fadeOutSeconds : nil
        if clip.voiceIsolation.isEnabled {
            self.voiceIsolationEnabled = true
            self.voiceIsolationEngine = clip.voiceIsolation.engine.rawValue
            self.voiceIsolationIntensity = clip.voiceIsolation.clampedIntensity
        } else {
            self.voiceIsolationEnabled = nil
            self.voiceIsolationEngine = nil
            self.voiceIsolationIntensity = nil
        }
        self.exposureOffset = abs(clip.exposureOffset) > 0.0002 ? clip.exposureOffset : nil
        self.shadows = abs(clip.shadows) > 0.1 ? clip.shadows : nil
        self.highlights = abs(clip.highlights) > 0.1 ? clip.highlights : nil
        self.wbTemp = abs(clip.wbTemp) > 0.1 ? clip.wbTemp : nil
        self.wbTint = abs(clip.wbTint) > 0.1 ? clip.wbTint : nil
        self.contrastLum = abs(clip.contrastLum - 1.0) > 0.001 ? clip.contrastLum : nil
        self.contrastNorm = abs(clip.contrastNorm - 1.0) > 0.001 ? clip.contrastNorm : nil
        self.hsvSaturation = abs(clip.hsvSaturation - 1.0) > 0.001 ? clip.hsvSaturation : nil
        self.transformPrimary = clip.transformPrimary.isIdentity ? nil : clip.transformPrimary
        self.transformSecondary = clip.transformSecondary
        if clip.stabilization.isEnabled {
            self.stabilizationEnabled = true
            self.stabilizationMode = clip.stabilization.mode.rawValue
            self.stabilizationCameraLock = clip.stabilization.cameraLock ? true : nil
            self.stabilizationZoom = clip.stabilization.zoomEnabled ? nil : false
            self.stabilizationCroppingRatio = clip.stabilization.clampedCroppingRatio
            self.stabilizationSmooth = clip.stabilization.clampedSmooth
            self.stabilizationStrength = clip.stabilization.clampedStrength
            self.stabilizationRollingShutter = clip.stabilization.clampedRollingShutter
        } else {
            self.stabilizationEnabled = nil
            self.stabilizationMode = nil
            self.stabilizationCameraLock = nil
            self.stabilizationZoom = nil
            self.stabilizationCroppingRatio = nil
            self.stabilizationSmooth = nil
            self.stabilizationStrength = nil
            self.stabilizationRollingShutter = nil
        }
    }

    public func toClip(mediaItems: [UUID: MediaItem]) -> TimelineClip? {
        guard let item = mediaItems[mediaItemId] else { return nil }
        let orient = ClipOrientation(rawValue: orientation) ?? item.orientation
        let mType = AVMediaType(rawValue: mediaType)
        let vi: ClipVoiceIsolation
        if voiceIsolationEnabled == true {
            let eng = voiceIsolationEngine.flatMap { VoiceIsolationEngineMode(rawValue: $0) } ?? .appleNeural
            vi = ClipVoiceIsolation(
                isEnabled: true,
                engine: eng,
                intensity: voiceIsolationIntensity ?? 0.85
            )
        } else {
            vi = .disabled
        }
        let stab: ClipStabilization
        if stabilizationEnabled == true {
            let mode = stabilizationMode.flatMap { VideoStabilizationMode(rawValue: $0) } ?? .perspective
            stab = ClipStabilization(
                isEnabled: true,
                mode: mode,
                cameraLock: stabilizationCameraLock ?? false,
                zoomEnabled: stabilizationZoom ?? true,
                croppingRatio: stabilizationCroppingRatio ?? 0.85,
                smooth: stabilizationSmooth ?? 0.50,
                strength: stabilizationStrength ?? 0.85,
                rollingShutter: stabilizationRollingShutter ?? 0.50
            )
        } else {
            stab = .disabled
        }
        return TimelineClip(
            id: id,
            mediaItem: item,
            sourceIn: CMTime(seconds: sourceInSeconds, preferredTimescale: 600),
            sourceOut: CMTime(seconds: sourceOutSeconds, preferredTimescale: 600),
            timelineStart: CMTime(seconds: timelineStartSeconds, preferredTimescale: 600),
            trackIndex: trackIndex,
            mediaType: mType,
            orientation: orient,
            linkGroupId: linkGroupId,
            isOrphan: isOrphan,
            speed: speed ?? 1.0,
            cageIndex: cageIndex,
            span: span ?? 1,
            beatMarkers: beatMarkers ?? [],
            beatBPM: beatBPM,
            markers: markers ?? [],
            priority: priority,
            isLocked: isLocked ?? false,
            isApproved: isApproved ?? false,
            isEnabled: !(isDisabled ?? false),
            selectionSourceIn: selectionSourceIn,
            selectionSourceOut: selectionSourceOut,
            colorTag: colorTag.flatMap { ClipColorTag(rawValue: $0) },
            volumeDb: volumeDb ?? 0.0,
            fadeInSeconds: fadeInSeconds ?? 0.0,
            fadeOutSeconds: fadeOutSeconds ?? 0.0,
            voiceIsolation: vi,
            exposureOffset: exposureOffset ?? 0.0,
            shadows: shadows ?? 0.0,
            highlights: highlights ?? 0.0,
            wbTemp: wbTemp ?? 0.0,
            wbTint: wbTint ?? 0.0,
            contrastLum: contrastLum ?? 1.0,
            contrastNorm: contrastNorm ?? 1.0,
            hsvSaturation: hsvSaturation ?? 1.0,
            transformPrimary: transformPrimary ?? .identity,
            transformSecondary: transformSecondary,
            stabilization: stab
        )
    }
}

public struct TimelineTrackData: Codable {
    public var id: Int
    public var name: String
    public var mediaType: String
    public var clips: [TimelineClipData]
    public var isEnabled: Bool
    public var isLocked: Bool
    public var generatesCages: Bool?
    public var channelFormat: AudioTrackChannelFormat?
    public var volumeDb: Double?
    public var voiceIsolation: ClipVoiceIsolation?

    public init(track: TimelineTrack) {
        self.id = track.id
        self.name = track.name
        self.mediaType = track.mediaType.rawValue
        self.clips = track.clips.map { TimelineClipData(clip: $0) }
        self.isEnabled = track.isEnabled
        self.isLocked = track.isLocked
        self.generatesCages = track.generatesCages
        self.channelFormat = track.channelFormat == .stereo ? nil : track.channelFormat
        self.volumeDb = abs(track.volumeDb) > 0.01 ? track.volumeDb : nil
        self.voiceIsolation = track.voiceIsolation.isEnabled ? track.voiceIsolation : nil
    }

    public func toTrack(mediaItems: [UUID: MediaItem]) -> TimelineTrack {
        let restoredClips = clips.compactMap { $0.toClip(mediaItems: mediaItems) }
        let mType = AVMediaType(rawValue: mediaType)
        return TimelineTrack(
            id: id,
            name: name,
            mediaType: mType,
            clips: restoredClips,
            isEnabled: isEnabled,
            isLocked: isLocked,
            generatesCages: generatesCages,
            channelFormat: channelFormat ?? .stereo,
            volumeDb: volumeDb ?? 0.0,
            voiceIsolation: voiceIsolation ?? ClipVoiceIsolation()
        )
    }
}

public struct TimelineModelData: Codable {
    public var id: UUID
    public var name: String
    public var isSelection: Bool?
    public var linkedAISelectionId: UUID?
    public var width: Double
    public var height: Double
    public var fps: Double
    public var videoTracks: [TimelineTrackData]
    public var audioTracks: [TimelineTrackData]
    public var isLinkActive: Bool
    public var isSnappingActive: Bool
    public var isSelectionFollowsPlayhead: Bool
    public var isRippleTrimMode: Bool?
    public var isCageLockActive: Bool?
    public var isSelectionSourceConstrained: Bool?
    public var isEmptyGapsHighlighted: Bool?
    public var rhythmicCages: [RhythmicCage]?
    public var detectedBPM: Double?
    public var beatIntervalMode: BeatIntervalMode?
    public var peakSensitivity: Double?
    public var playheadSeconds: Double?
    public var isHybridMode: Bool?
    public var secondaryWidth: Double?
    public var secondaryHeight: Double?
    public var secondaryDefaultScaling: ClipScalingMode?
    public var hybridViewerMode: HybridViewerMode?
    public var activeEditingSlot: TimelineResolutionSlot?
    public var audioDuckingRules: [AudioDuckingRule]?

    public init(model: TimelineModel) {
        self.id = model.id
        self.name = model.name
        self.isSelection = model.isSelection
        self.linkedAISelectionId = model.linkedAISelectionId
        self.width = Double(model.format.size.width)
        self.height = Double(model.format.size.height)
        self.fps = Double(model.format.fps)
        self.videoTracks = model.videoTracks.map { TimelineTrackData(track: $0) }
        self.audioTracks = model.audioTracks.map { TimelineTrackData(track: $0) }
        self.isLinkActive = model.isLinkActive
        self.isSnappingActive = model.isSnappingActive
        self.isSelectionFollowsPlayhead = model.isSelectionFollowsPlayhead
        self.isRippleTrimMode = model.isRippleTrimMode
        self.isCageLockActive = model.isCageLockActive
        self.isSelectionSourceConstrained = model.isSelectionSourceConstrained
        self.isEmptyGapsHighlighted = model.isEmptyGapsHighlighted
        self.rhythmicCages = model.rhythmicCages
        self.detectedBPM = model.detectedBPM
        self.beatIntervalMode = model.beatIntervalMode
        self.peakSensitivity = model.peakSensitivity
        self.playheadSeconds = model.playheadSeconds
        self.isHybridMode = model.isHybridMode ? true : nil
        if let sec = model.secondaryFormat {
            self.secondaryWidth = Double(sec.size.width)
            self.secondaryHeight = Double(sec.size.height)
        } else if model.isHybridMode {
            let eff = model.effectiveSecondaryFormat
            self.secondaryWidth = Double(eff.size.width)
            self.secondaryHeight = Double(eff.size.height)
        } else {
            self.secondaryWidth = nil
            self.secondaryHeight = nil
        }
        self.secondaryDefaultScaling = (model.isHybridMode || model.secondaryDefaultScaling != .fill) ? model.secondaryDefaultScaling : nil
        self.hybridViewerMode = (model.isHybridMode && model.hybridViewerMode != .primary) ? model.hybridViewerMode : nil
        self.activeEditingSlot = (model.isHybridMode && model.activeEditingSlot != .primary) ? model.activeEditingSlot : nil
        self.audioDuckingRules = model.audioDuckingRules.isEmpty ? nil : model.audioDuckingRules
    }

    public func toModel(mediaItems: [UUID: MediaItem]) -> TimelineModel {
        let isSel = isSelection ?? false
        let model = TimelineModel(name: name, isSelection: isSel)
        let fFps = Float(fps)
        model.format = TimelineFormat(id: "custom", name: "\(Int(width))×\(Int(height))", size: CGSize(width: width, height: height), fps: fFps)
        model.isHybridMode = isHybridMode ?? false
        if let sw = secondaryWidth, let sh = secondaryHeight, sw >= 64, sh >= 64 {
            model.secondaryFormat = TimelineFormat(
                id: "custom_\(Int(sw))x\(Int(sh))",
                name: "\(Int(sw)) × \(Int(sh))",
                size: CGSize(width: sw, height: sh),
                fps: fFps
            )
        }
        model.secondaryDefaultScaling = secondaryDefaultScaling ?? .fill
        if model.isHybridMode {
            model.hybridViewerMode = hybridViewerMode ?? .primary
            model.activeEditingSlot = activeEditingSlot ?? .primary
        } else {
            model.hybridViewerMode = .primary
            model.activeEditingSlot = .primary
        }
        model.id = id
        model.linkedAISelectionId = linkedAISelectionId
        model.videoTracks = videoTracks.map { $0.toTrack(mediaItems: mediaItems) }
        model.audioTracks = audioTracks.map { $0.toTrack(mediaItems: mediaItems) }
        model.audioDuckingRules = audioDuckingRules ?? []
        if isSel {
            model.videoTracks = Array(model.videoTracks.prefix(1))
            model.audioTracks = Array(model.audioTracks.prefix(1))
        }
        model.isLinkActive = isLinkActive
        model.isSnappingActive = isSnappingActive
        model.isSelectionFollowsPlayhead = isSelectionFollowsPlayhead
        model.isRippleTrimMode = isRippleTrimMode ?? true
        model.isCageLockActive = isCageLockActive ?? true
        model.isSelectionSourceConstrained = isSelectionSourceConstrained ?? true
        model.isEmptyGapsHighlighted = isEmptyGapsHighlighted ?? true
        model.rhythmicCages = rhythmicCages ?? []
        model.detectedBPM = detectedBPM
        if let savedMode = beatIntervalMode {
            model.beatIntervalMode = savedMode
        }
        if let savedSens = peakSensitivity {
            model.peakSensitivity = savedSens
        }
        model.playheadSeconds = max(0.0, playheadSeconds ?? 0.0)
        _ = model.sanitizeTrackOverlaps(respectingLocks: false)
        return model
    }
}

public struct LegacySelectionClipData: Codable {
    public var id: UUID
    public var mediaItemId: UUID
    public var sourceInSeconds: Double
    public var durationSeconds: Double
    public var originalName: String
}

public struct LegacySelectionModelData: Codable {
    public var id: UUID
    public var name: String
    public var initialClipIds: [UUID]
    public var rejectedClips: [LegacySelectionClipData]
    public var analysisClips: [LegacySelectionClipData]
    public var selectedClips: [LegacySelectionClipData]
    public var createdAt: Date

    public func toSelectionTimeline(mediaItems: [UUID: MediaItem]) -> TimelineModel {
        let model = TimelineModel(name: name, isSelection: true)
        model.id = id
        let chosen = !selectedClips.isEmpty ? selectedClips : analysisClips
        var cursor: CMTime = .zero
        for itemData in chosen {
            guard let m = mediaItems[itemData.mediaItemId] else { continue }
            let dur = CMTime(seconds: max(0.05, itemData.durationSeconds), preferredTimescale: 600)
            let sIn = CMTime(seconds: max(0, itemData.sourceInSeconds), preferredTimescale: 600)
            let sOut = CMTimeAdd(sIn, dur)
            let linkId = (m.hasVideo && m.hasAudio) ? UUID() : nil
            if m.hasVideo {
                model.videoTracks[0].clips.append(TimelineClip(
                    mediaItem: m,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: cursor,
                    trackIndex: 0,
                    mediaType: .video,
                    orientation: m.orientation,
                    linkGroupId: linkId
                ))
            }
            if m.hasAudio {
                model.audioTracks[0].clips.append(TimelineClip(
                    mediaItem: m,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: cursor,
                    trackIndex: 0,
                    mediaType: .audio,
                    orientation: .normal,
                    linkGroupId: linkId
                ))
            }
            cursor = CMTimeAdd(cursor, dur)
        }
        return model
    }
}

public struct ProjectDocumentData: Codable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var folders: [MediaFolder]
    public var activeFolderId: UUID?
    public var mediaItems: [MediaItemData]
    public var timelines: [TimelineModelData]
    public var activeTimelineIndex: Int
    public var selections: [LegacySelectionModelData]?
    public var activeSelectionIndex: Int?
    public var isProxyPlaybackEnabled: Bool
    public var proxyOutputFolderPath: String?
    public var lutEnabled: Bool?
    public var lutPreset: String?
    public var lutCustomPath: String?

    public init(
        project: EditorProject,
        mediaItems: [MediaItem]
    ) {
        self.id = project.projectId
        self.name = project.projectName
        self.createdAt = project.createdAt
        self.updatedAt = Date()
        self.folders = project.folders
        self.activeFolderId = project.activeFolderId
        self.mediaItems = mediaItems.map { MediaItemData(item: $0) }
        self.timelines = project.timelines.map { TimelineModelData(model: $0) }
        self.activeTimelineIndex = project.activeTimelineIndex
        self.selections = nil
        self.activeSelectionIndex = nil
        self.isProxyPlaybackEnabled = project.isProxyPlaybackEnabled
        self.proxyOutputFolderPath = project.proxyOutputFolderURL?.path
        self.lutEnabled = LUTEngine.shared.isEnabled
        self.lutPreset = LUTEngine.shared.currentPreset.rawValue
        self.lutCustomPath = LUTEngine.shared.activeCustomLUTPath
    }
}

// MARK: - Portable Project Archive (.visionproj)
public struct ProjectArchiveEnvelope: Codable {
    public static let magicIdentifier = "VISION_PROJECT_ARCHIVE"
    public static let currentFormatVersion = 1

    public var magic: String
    public var formatVersion: Int
    public var exportedAt: Date
    public var document: ProjectDocumentData

    public init(document: ProjectDocumentData, exportedAt: Date = Date()) {
        self.magic = Self.magicIdentifier
        self.formatVersion = Self.currentFormatVersion
        self.exportedAt = exportedAt
        self.document = document
    }
}

public enum ProjectArchiveError: LocalizedError {
    case encodingFailed
    case invalidArchiveFile
    case unsupportedFormatVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Impossibile codificare i dati del progetto."
        case .invalidArchiveFile:
            return "Il file selezionato non è un archivio progetto Vision (.visionproj) valido."
        case .unsupportedFormatVersion(let v):
            return "Versione archivio progetto non supportata (\(v)). Aggiorna Vision per aprirlo."
        }
    }
}

public struct ProjectImportResult {
    public let record: ProjectRecord
    public let document: ProjectDocumentData
    public let didRenameDueToConflict: Bool
    public let missingMediaCount: Int
}

// MARK: - Project Record for Listing in Project Manager
public struct ProjectCloudMeta: Codable, Sendable {
    public var projectId: UUID
    public var remoteRevision: Int
    public var syncedHash: String
    public var lastSyncedAt: Date
    public var lastDevice: String

    public init(projectId: UUID, remoteRevision: Int, syncedHash: String, lastSyncedAt: Date, lastDevice: String) {
        self.projectId = projectId
        self.remoteRevision = remoteRevision
        self.syncedHash = syncedHash
        self.lastSyncedAt = lastSyncedAt
        self.lastDevice = lastDevice
    }
}

public struct ProjectRecord: Identifiable {
    public let id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var fps: Double
    public var width: Int
    public var height: Int
    public var timelinesCount: Int
    public var mediaCount: Int
    public var selectionsCount: Int

    public var formattedResolution: String {
        return "\(width) × \(height) (\(Int(fps.rounded())) fps)"
    }

    public var formattedDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "it_IT")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: updatedAt)
    }
}

// MARK: - SQLite Project Database Engine
public final class ProjectDatabase: @unchecked Sendable {
    public static let shared = ProjectDatabase()

    private var db: OpaquePointer?
    private let dbQueue = DispatchQueue(label: "com.vision.projectdb", qos: .userInitiated)
    private var pendingSaveWorkItem: DispatchWorkItem?

    private init() {
        openDatabase()
    }

    deinit {
        if db != nil {
            sqlite3_close(db)
        }
    }

    private func getDatabaseURL() -> URL {
        if let customPath = ProcessInfo.processInfo.environment["VISION_DB_PATH"], !customPath.isEmpty {
            let url = URL(fileURLWithPath: customPath)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return url
        }
        let procName = ProcessInfo.processInfo.processName
        if procName.contains("verify_") || procName.contains("xctest") || procName.hasPrefix("probe_") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("vision_test_projects.db")
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let visionDir = appSupport.appendingPathComponent("Vision", isDirectory: true)
        try? FileManager.default.createDirectory(at: visionDir, withIntermediateDirectories: true)
        return visionDir.appendingPathComponent("projects.db")
    }

    private func openDatabase() {
        let dbURL = getDatabaseURL()
        if sqlite3_open(dbURL.path, &db) != SQLITE_OK {
            DebugLogger.shared.log("Errore apertura database SQLite: \(String(cString: sqlite3_errmsg(db)))", level: .error)
            return
        }

        let createTableSQL = """
        CREATE TABLE IF NOT EXISTS projects (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            fps REAL NOT NULL,
            width INTEGER NOT NULL,
            height INTEGER NOT NULL,
            timelines_count INTEGER NOT NULL,
            media_count INTEGER NOT NULL,
            selections_count INTEGER NOT NULL,
            project_json TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS cloud_sync_meta (
            project_id TEXT PRIMARY KEY,
            remote_revision INTEGER NOT NULL DEFAULT 0,
            synced_hash TEXT NOT NULL DEFAULT '',
            last_synced_at REAL NOT NULL DEFAULT 0,
            last_device TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS local_proxy_paths (
            project_id TEXT NOT NULL,
            media_item_id TEXT NOT NULL,
            proxy_path TEXT NOT NULL,
            PRIMARY KEY (project_id, media_item_id)
        );
        """

        if sqlite3_exec(db, createTableSQL, nil, nil, nil) != SQLITE_OK {
            DebugLogger.shared.log("Errore creazione tabella projects SQLite: \(String(cString: sqlite3_errmsg(db)))", level: .error)
        }
    }

    // MARK: - Public Queries
    public func getAllProjects() -> [ProjectRecord] {
        var records: [ProjectRecord] = []
        dbQueue.sync {
            guard db != nil else { return }
            let query = "SELECT id, name, created_at, updated_at, fps, width, height, timelines_count, media_count, selections_count FROM projects ORDER BY updated_at DESC;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let idStr = String(cString: sqlite3_column_text(stmt, 0))
                    let name = String(cString: sqlite3_column_text(stmt, 1))
                    let createdTs = sqlite3_column_double(stmt, 2)
                    let updatedTs = sqlite3_column_double(stmt, 3)
                    let fps = sqlite3_column_double(stmt, 4)
                    let width = Int(sqlite3_column_int(stmt, 5))
                    let height = Int(sqlite3_column_int(stmt, 6))
                    let tCount = Int(sqlite3_column_int(stmt, 7))
                    let mCount = Int(sqlite3_column_int(stmt, 8))
                    let sCount = Int(sqlite3_column_int(stmt, 9))

                    if let uuid = UUID(uuidString: idStr) {
                        records.append(ProjectRecord(
                            id: uuid,
                            name: name,
                            createdAt: Date(timeIntervalSince1970: createdTs),
                            updatedAt: Date(timeIntervalSince1970: updatedTs),
                            fps: fps,
                            width: width,
                            height: height,
                            timelinesCount: tCount,
                            mediaCount: mCount,
                            selectionsCount: sCount
                        ))
                    }
                }
            }
            sqlite3_finalize(stmt)
        }
        return records
    }

    public func saveProjectImmediately(project: EditorProject, mediaItems: [MediaItem]) {
        let doc = ProjectDocumentData(project: project, mediaItems: mediaItems)
        saveDocumentImmediately(doc)
    }

    public func saveDocumentImmediately(_ doc: ProjectDocumentData) {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        dbQueue.sync { [weak self] in
            self?.upsertDocumentLocked(doc)
        }
    }

    public func scheduleRealtimeAutosave(project: EditorProject, mediaItems: [MediaItem]) {
        pendingSaveWorkItem?.cancel()
        let doc = ProjectDocumentData(project: project, mediaItems: mediaItems)
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveDocumentAsync(doc)
        }
        pendingSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    private func saveDocumentAsync(_ doc: ProjectDocumentData) {
        dbQueue.async { [weak self] in
            self?.upsertDocumentLocked(doc)
        }
    }

    private func upsertDocumentLocked(_ doc: ProjectDocumentData, notifyForCloudSync: Bool = true) {
        guard let db = self.db else { return }
        saveLocalProxyPathsLocked(from: doc)
        guard let jsonData = try? JSONEncoder().encode(doc),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }

        let pId = doc.id.uuidString
        let name = doc.name
        let createdTs = doc.createdAt.timeIntervalSince1970
        let updatedTs = doc.updatedAt.timeIntervalSince1970
        let primaryTimeline = doc.timelines.indices.contains(doc.activeTimelineIndex) ? doc.timelines[doc.activeTimelineIndex] : doc.timelines.first
        let fps = primaryTimeline?.fps ?? 25.0
        let width = Int(primaryTimeline?.width ?? 1920)
        let height = Int(primaryTimeline?.height ?? 1080)
        let tCount = doc.timelines.filter { !($0.isSelection ?? false) }.count
        let mCount = doc.mediaItems.count
        let sCount = doc.timelines.filter { $0.isSelection ?? false }.count

        let upsertSQL = """
        INSERT INTO projects (id, name, created_at, updated_at, fps, width, height, timelines_count, media_count, selections_count, project_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            updated_at = excluded.updated_at,
            fps = excluded.fps,
            width = excluded.width,
            height = excluded.height,
            timelines_count = excluded.timelines_count,
            media_count = excluded.media_count,
            selections_count = excluded.selections_count,
            project_json = excluded.project_json;
        """

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, upsertSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (pId as NSString).utf8String, -1, nil)
            sqlite3_bind_text(stmt, 2, (name as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 3, createdTs)
            sqlite3_bind_double(stmt, 4, updatedTs)
            sqlite3_bind_double(stmt, 5, fps)
            sqlite3_bind_int(stmt, 6, Int32(width))
            sqlite3_bind_int(stmt, 7, Int32(height))
            sqlite3_bind_int(stmt, 8, Int32(tCount))
            sqlite3_bind_int(stmt, 9, Int32(mCount))
            sqlite3_bind_int(stmt, 10, Int32(sCount))
            sqlite3_bind_text(stmt, 11, (jsonString as NSString).utf8String, -1, nil)

            if sqlite3_step(stmt) != SQLITE_DONE {
                DebugLogger.shared.log("Errore salvataggio progetto SQLite: \(String(cString: sqlite3_errmsg(db)))", level: .error)
            }
        }
        sqlite3_finalize(stmt)

        let savedProjectId = doc.id
        DispatchQueue.main.async {
            EditorProject.shared.lastSavedAt = Date()
            NotificationCenter.default.post(name: NSNotification.Name("ProjectSavedRealtime"), object: nil)
            if notifyForCloudSync {
                NotificationCenter.default.post(
                    name: NSNotification.Name("ProjectSavedLocallyForSync"),
                    object: nil,
                    userInfo: ["projectId": savedProjectId]
                )
            }
        }
    }

    // MARK: - Cloud Sync Metadata & Per-Machine Proxy Paths

    public func getCloudMeta(for projectId: UUID) -> ProjectCloudMeta? {
        var result: ProjectCloudMeta? = nil
        dbQueue.sync {
            guard db != nil else { return }
            let sql = "SELECT project_id, remote_revision, synced_hash, last_synced_at, last_device FROM cloud_sync_meta WHERE project_id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (projectId.uuidString as NSString).utf8String, -1, nil)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let rev = Int(sqlite3_column_int(stmt, 1))
                    let hash = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                    let ts = sqlite3_column_double(stmt, 3)
                    let dev = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                    result = ProjectCloudMeta(
                        projectId: projectId,
                        remoteRevision: rev,
                        syncedHash: hash,
                        lastSyncedAt: Date(timeIntervalSince1970: ts),
                        lastDevice: dev
                    )
                }
            }
            sqlite3_finalize(stmt)
        }
        return result
    }

    public func saveCloudMeta(_ meta: ProjectCloudMeta) {
        dbQueue.sync {
            saveCloudMetaLocked(meta)
        }
    }

    private func saveCloudMetaLocked(_ meta: ProjectCloudMeta) {
        guard let db = self.db else { return }
        let sql = """
        INSERT INTO cloud_sync_meta (project_id, remote_revision, synced_hash, last_synced_at, last_device)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(project_id) DO UPDATE SET
            remote_revision = excluded.remote_revision,
            synced_hash = excluded.synced_hash,
            last_synced_at = excluded.last_synced_at,
            last_device = excluded.last_device;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (meta.projectId.uuidString as NSString).utf8String, -1, nil)
            sqlite3_bind_int(stmt, 2, Int32(meta.remoteRevision))
            sqlite3_bind_text(stmt, 3, (meta.syncedHash as NSString).utf8String, -1, nil)
            sqlite3_bind_double(stmt, 4, meta.lastSyncedAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 5, (meta.lastDevice as NSString).utf8String, -1, nil)
            _ = sqlite3_step(stmt)
        }
        sqlite3_finalize(stmt)
    }

    public func deleteCloudMeta(for projectId: UUID) {
        dbQueue.sync {
            guard db != nil else { return }
            let sql = "DELETE FROM cloud_sync_meta WHERE project_id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (projectId.uuidString as NSString).utf8String, -1, nil)
                _ = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    public func saveLocalProxyPaths(from doc: ProjectDocumentData) {
        dbQueue.sync {
            saveLocalProxyPathsLocked(from: doc)
        }
    }

    private func saveLocalProxyPathsLocked(from doc: ProjectDocumentData) {
        guard let db = self.db else { return }
        let sql = """
        INSERT INTO local_proxy_paths (project_id, media_item_id, proxy_path)
        VALUES (?, ?, ?)
        ON CONFLICT(project_id, media_item_id) DO UPDATE SET
            proxy_path = excluded.proxy_path;
        """
        for item in doc.mediaItems {
            guard let pPath = item.proxyURLPath, !pPath.isEmpty else { continue }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (doc.id.uuidString as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (item.id.uuidString as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (pPath as NSString).utf8String, -1, nil)
                _ = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    private func applyLocalProxyPathsLocked(to doc: inout ProjectDocumentData) {
        guard let db = self.db else { return }
        let sql = "SELECT media_item_id, proxy_path FROM local_proxy_paths WHERE project_id = ?;"
        var map: [String: String] = [:]
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, (doc.id.uuidString as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let mid = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
                   let pp = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }) {
                    map[mid] = pp
                }
            }
        }
        sqlite3_finalize(stmt)

        for i in 0..<doc.mediaItems.count {
            let mid = doc.mediaItems[i].id.uuidString
            if let localPath = map[mid], FileManager.default.fileExists(atPath: localPath) {
                doc.mediaItems[i].proxyURLPath = localPath
            }
        }
    }

    /// Salva un documento scaricato dal cloud applicando i percorsi proxy locali senza generare loop di upload.
    @discardableResult
    public func saveDocumentFromCloud(
        _ doc: inout ProjectDocumentData,
        remoteRevision: Int,
        contentHash: String,
        lastDevice: String
    ) -> ProjectDocumentData {
        dbQueue.sync {
            applyLocalProxyPathsLocked(to: &doc)
            upsertDocumentLocked(doc, notifyForCloudSync: false)
            saveCloudMetaLocked(ProjectCloudMeta(
                projectId: doc.id,
                remoteRevision: remoteRevision,
                syncedHash: contentHash,
                lastSyncedAt: Date(),
                lastDevice: lastDevice
            ))
        }
        return doc
    }

    public func loadProjectDocument(id: UUID) -> ProjectDocumentData? {
        var result: ProjectDocumentData? = nil
        dbQueue.sync {
            guard db != nil else { return }
            let query = "SELECT project_json FROM projects WHERE id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id.uuidString as NSString).utf8String, -1, nil)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    if let jsonCStr = sqlite3_column_text(stmt, 0) {
                        let jsonStr = String(cString: jsonCStr)
                        if let data = jsonStr.data(using: .utf8) {
                            result = try? JSONDecoder().decode(ProjectDocumentData.self, from: data)
                        }
                    }
                }
            }
            sqlite3_finalize(stmt)
        }
        return result
    }

    public func deleteProject(id: UUID) {
        dbQueue.sync {
            guard db != nil else { return }
            let sql = "DELETE FROM projects WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id.uuidString as NSString).utf8String, -1, nil)
                _ = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    public func duplicateProject(id: UUID) -> ProjectRecord? {
        guard let doc = loadProjectDocument(id: id) else { return nil }
        var newDoc = doc
        newDoc.id = UUID()
        newDoc.name = "\(doc.name) (Copia)"
        newDoc.createdAt = Date()
        newDoc.updatedAt = Date()

        guard let jsonData = try? JSONEncoder().encode(newDoc),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return nil
        }

        let pId = newDoc.id.uuidString
        let name = newDoc.name
        let createdTs = newDoc.createdAt.timeIntervalSince1970
        let updatedTs = newDoc.updatedAt.timeIntervalSince1970
        let fps = newDoc.timelines.first?.fps ?? 25.0
        let width = Int(newDoc.timelines.first?.width ?? 1920)
        let height = Int(newDoc.timelines.first?.height ?? 1080)
        let tCount = newDoc.timelines.filter { !($0.isSelection ?? false) }.count
        let mCount = newDoc.mediaItems.count
        let sCount = newDoc.timelines.filter { $0.isSelection ?? false }.count

        dbQueue.sync {
            guard db != nil else { return }
            let sql = "INSERT INTO projects VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (pId as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (name as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 3, createdTs)
                sqlite3_bind_double(stmt, 4, updatedTs)
                sqlite3_bind_double(stmt, 5, fps)
                sqlite3_bind_int(stmt, 6, Int32(width))
                sqlite3_bind_int(stmt, 7, Int32(height))
                sqlite3_bind_int(stmt, 8, Int32(tCount))
                sqlite3_bind_int(stmt, 9, Int32(mCount))
                sqlite3_bind_int(stmt, 10, Int32(sCount))
                sqlite3_bind_text(stmt, 11, (jsonString as NSString).utf8String, -1, nil)
                _ = sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }

        return ProjectRecord(
            id: newDoc.id,
            name: name,
            createdAt: newDoc.createdAt,
            updatedAt: newDoc.updatedAt,
            fps: fps,
            width: width,
            height: height,
            timelinesCount: tCount,
            mediaCount: mCount,
            selectionsCount: sCount
        )
    }

    public func renameProject(id: UUID, newName: String) {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        let now = Date()
        let nowTs = now.timeIntervalSince1970
        dbQueue.sync {
            guard db != nil else { return }

            var updatedJsonString: String? = nil
            let fetchSQL = "SELECT project_json FROM projects WHERE id = ? LIMIT 1;"
            var fetchStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, fetchSQL, -1, &fetchStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(fetchStmt, 1, (id.uuidString as NSString).utf8String, -1, nil)
                if sqlite3_step(fetchStmt) == SQLITE_ROW,
                   let jsonCStr = sqlite3_column_text(fetchStmt, 0),
                   let data = String(cString: jsonCStr).data(using: .utf8),
                   var doc = try? JSONDecoder().decode(ProjectDocumentData.self, from: data) {
                    doc.name = newName
                    doc.updatedAt = now
                    if let encoded = try? JSONEncoder().encode(doc) {
                        updatedJsonString = String(data: encoded, encoding: .utf8)
                    }
                }
            }
            sqlite3_finalize(fetchStmt)

            if let newJson = updatedJsonString {
                let sql = "UPDATE projects SET name = ?, updated_at = ?, project_json = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt, 1, (newName as NSString).utf8String, -1, nil)
                    sqlite3_bind_double(stmt, 2, nowTs)
                    sqlite3_bind_text(stmt, 3, (newJson as NSString).utf8String, -1, nil)
                    sqlite3_bind_text(stmt, 4, (id.uuidString as NSString).utf8String, -1, nil)
                    _ = sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            } else {
                let sql = "UPDATE projects SET name = ?, updated_at = ? WHERE id = ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt, 1, (newName as NSString).utf8String, -1, nil)
                    sqlite3_bind_double(stmt, 2, nowTs)
                    sqlite3_bind_text(stmt, 3, (id.uuidString as NSString).utf8String, -1, nil)
                    _ = sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: NSNotification.Name("ProjectSavedLocallyForSync"),
                object: nil,
                userInfo: ["projectId": id]
            )
        }
    }

    // MARK: - Portable Project Export & Import (.visionproj)
    public static let projectArchiveExtension = "visionproj"

    public func makeProjectRecord(from doc: ProjectDocumentData) -> ProjectRecord {
        let primaryTimeline = doc.timelines.indices.contains(doc.activeTimelineIndex)
            ? doc.timelines[doc.activeTimelineIndex]
            : doc.timelines.first
        return ProjectRecord(
            id: doc.id,
            name: doc.name,
            createdAt: doc.createdAt,
            updatedAt: doc.updatedAt,
            fps: primaryTimeline?.fps ?? 25.0,
            width: Int(primaryTimeline?.width ?? 1920),
            height: Int(primaryTimeline?.height ?? 1080),
            timelinesCount: doc.timelines.filter { !($0.isSelection ?? false) }.count,
            mediaCount: doc.mediaItems.count,
            selectionsCount: doc.timelines.filter { $0.isSelection ?? false }.count
        )
    }

    public func exportProjectArchiveData(for document: ProjectDocumentData) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let envelope = ProjectArchiveEnvelope(document: document)
        guard let data = try? encoder.encode(envelope) else {
            throw ProjectArchiveError.encodingFailed
        }
        return data
    }

    public func exportProject(document: ProjectDocumentData, to url: URL) throws {
        let data = try exportProjectArchiveData(for: document)
        try data.write(to: url, options: .atomic)
        DebugLogger.shared.log("Progetto '\(document.name)' esportato in '\(url.lastPathComponent)'.", level: .info)
    }

    public func decodeProjectArchive(from url: URL) throws -> ProjectDocumentData {
        let rawData = try Data(contentsOf: url)
        if let decoded = try decodeArchivePayload(rawData) {
            return decoded
        }
        if let decompressed = try? (rawData as NSData).decompressed(using: .lzfse) as Data,
           let decoded = try decodeArchivePayload(decompressed) {
            return decoded
        }
        throw ProjectArchiveError.invalidArchiveFile
    }

    private func decodeArchivePayload(_ data: Data) throws -> ProjectDocumentData? {
        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(ProjectArchiveEnvelope.self, from: data),
           envelope.magic == ProjectArchiveEnvelope.magicIdentifier {
            if envelope.formatVersion > ProjectArchiveEnvelope.currentFormatVersion {
                throw ProjectArchiveError.unsupportedFormatVersion(envelope.formatVersion)
            }
            return envelope.document
        }
        if let legacyDoc = try? decoder.decode(ProjectDocumentData.self, from: data) {
            return legacyDoc
        }
        return nil
    }

    public func importProject(from url: URL) throws -> ProjectImportResult {
        var doc = try decodeProjectArchive(from: url)
        let hasIdConflict = (loadProjectDocument(id: doc.id) != nil)
        let existingNames = getAllProjects().map { $0.name.lowercased() }
        var didRename = false

        if hasIdConflict {
            doc.id = UUID()
            var candidateName = "\(doc.name) (Importato)"
            var suffix = 2
            while existingNames.contains(candidateName.lowercased()) {
                candidateName = "\(doc.name) (Importato \(suffix))"
                suffix += 1
            }
            doc.name = candidateName
            didRename = true
        }

        doc.updatedAt = Date()
        saveDocumentImmediately(doc)

        let missingMediaCount = doc.mediaItems.reduce(0) { count, item in
            count + (FileManager.default.fileExists(atPath: item.urlPath) ? 0 : 1)
        }
        let record = makeProjectRecord(from: doc)
        DebugLogger.shared.log(
            "Progetto '\(doc.name)' importato (\(record.timelinesCount) timeline, \(record.selectionsCount) selezioni, \(record.mediaCount) media, \(missingMediaCount) offline).",
            level: .info
        )
        return ProjectImportResult(
            record: record,
            document: doc,
            didRenameDueToConflict: didRename,
            missingMediaCount: missingMediaCount
        )
    }
}
