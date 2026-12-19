import Foundation
import AVFoundation
import CoreMedia
import VideoToolbox

public enum VideoExportPreset: String, CaseIterable, Codable, Sendable {
    case youtube4KHEVC = "youtube_4k_hevc"
    case social1080pH264 = "social_1080p_h264"
    case masterProRes422HQ = "master_prores_422_hq"
    case masterProRes422 = "master_prores_422"
    case masterProRes4444 = "master_prores_4444"
    case archiveHEVC10Bit422 = "archive_hevc_10bit_422"
    case audioOnlyWAV24 = "audio_only_wav_24"
    case audioOnlyM4A = "audio_only_m4a"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .youtube4KHEVC: return "Web / YouTube 4K — H.265 10-bit (.mp4)"
        case .social1080pH264: return "Social / Reels / Web 1080p — H.264 (.mp4)"
        case .masterProRes422HQ: return "Master — Apple ProRes 422 HQ (.mov)"
        case .masterProRes422: return "Master — Apple ProRes 422 (.mov)"
        case .masterProRes4444: return "Master — Apple ProRes 4444 (.mov)"
        case .archiveHEVC10Bit422: return "Archivio Studio — H.265 10-bit 4:2:2 (.mov)"
        case .audioOnlyWAV24: return "Solo Audio — WAV 24-bit PCM (.wav)"
        case .audioOnlyM4A: return "Solo Audio — AAC 320 kbps (.m4a)"
        case .custom: return "Personalizzato"
        }
    }

    public func apply(to settings: inout VideoExportSettings) {
        settings.preset = self
        switch self {
        case .youtube4KHEVC:
            settings.container = .mp4
            settings.videoCodec = .hevc10Bit
            settings.resolution = .uhd4K
            settings.fps = .matchTimeline
            settings.qualityTier = .high
            settings.audioFormat = .aac
            settings.aacBitrate = .kbps320
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = true
        case .social1080pH264:
            settings.container = .mp4
            settings.videoCodec = .h264
            settings.resolution = .fhd1080p
            settings.fps = .matchTimeline
            settings.qualityTier = .balanced
            settings.audioFormat = .aac
            settings.aacBitrate = .kbps256
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = true
        case .masterProRes422HQ:
            settings.container = .mov
            settings.videoCodec = .proRes422HQ
            settings.resolution = .native
            settings.fps = .matchTimeline
            settings.qualityTier = .high
            settings.audioFormat = .pcm24Bit
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = false
        case .masterProRes422:
            settings.container = .mov
            settings.videoCodec = .proRes422
            settings.resolution = .native
            settings.fps = .matchTimeline
            settings.qualityTier = .high
            settings.audioFormat = .pcm24Bit
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = false
        case .masterProRes4444:
            settings.container = .mov
            settings.videoCodec = .proRes4444
            settings.resolution = .native
            settings.fps = .matchTimeline
            settings.qualityTier = .high
            settings.audioFormat = .pcm24Bit
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = false
        case .archiveHEVC10Bit422:
            settings.container = .mov
            settings.videoCodec = .hevc10Bit422
            settings.resolution = .native
            settings.fps = .matchTimeline
            settings.qualityTier = .high
            settings.audioFormat = .pcm24Bit
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = false
        case .audioOnlyWAV24:
            settings.container = .wav
            settings.audioFormat = .pcm24Bit
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = false
        case .audioOnlyM4A:
            settings.container = .m4a
            settings.audioFormat = .aac
            settings.aacBitrate = .kbps320
            settings.audioSampleRate = .hz48000
            settings.optimizeForNetworkUse = true
        case .custom:
            break
        }
        settings = settings.normalized()
    }
}

public enum VideoExportContainer: String, CaseIterable, Codable, Sendable {
    case mp4 = "mp4"
    case mov = "mov"
    case m4v = "m4v"
    case wav = "wav"
    case m4a = "m4a"

    public var displayName: String {
        switch self {
        case .mp4: return "MP4 (.mp4) — Web & Universale"
        case .mov: return "QuickTime (.mov) — ProRes & Studio"
        case .m4v: return "Apple Video (.m4v)"
        case .wav: return "Solo Audio WAV (.wav) — PCM non compresso"
        case .m4a: return "Solo Audio M4A (.m4a) — AAC / ALAC"
        }
    }

    public var fileExtension: String {
        rawValue
    }

    public var avFileType: AVFileType {
        switch self {
        case .mp4: return .mp4
        case .mov: return .mov
        case .m4v: return .m4v
        case .wav: return .wav
        case .m4a: return .m4a
        }
    }

    public var isAudioOnly: Bool {
        switch self {
        case .wav, .m4a: return true
        case .mp4, .mov, .m4v: return false
        }
    }

    public var supportsNetworkOptimization: Bool {
        switch self {
        case .mp4, .m4v, .m4a: return true
        case .mov, .wav: return false
        }
    }

    public var compatibleVideoCodecs: [VideoExportCodec] {
        switch self {
        case .mp4:
            return [.h264, .hevc8Bit, .hevc10Bit, .hevc10Bit422]
        case .m4v:
            return [.h264, .hevc8Bit, .hevc10Bit]
        case .mov:
            return VideoExportCodec.allCases
        case .wav, .m4a:
            return []
        }
    }

    public var compatibleAudioFormats: [VideoExportAudioFormat] {
        switch self {
        case .mp4, .m4v:
            return [.aac, .alac, .none]
        case .mov:
            return [.pcm24Bit, .pcm16Bit, .aac, .alac, .none]
        case .wav:
            return [.pcm24Bit, .pcm16Bit]
        case .m4a:
            return [.aac, .alac]
        }
    }
}

public enum VideoExportCodec: String, CaseIterable, Codable, Sendable {
    case h264 = "h264"
    case hevc8Bit = "hevc_8bit"
    case hevc10Bit = "hevc_10bit"
    case hevc10Bit422 = "hevc_10bit_422"
    case proRes422Proxy = "prores_422_proxy"
    case proRes422LT = "prores_422_lt"
    case proRes422 = "prores_422"
    case proRes422HQ = "prores_422_hq"
    case proRes4444 = "prores_4444"

    public var displayName: String {
        switch self {
        case .h264: return "H.264 (8-bit — Massima compatibilità)"
        case .hevc8Bit: return "H.265 / HEVC (8-bit)"
        case .hevc10Bit: return "H.265 / HEVC (10-bit 4:2:0 — Consigliato)"
        case .hevc10Bit422: return "H.265 / HEVC (10-bit 4:2:2 — Alta fedeltà)"
        case .proRes422Proxy: return "Apple ProRes 422 Proxy"
        case .proRes422LT: return "Apple ProRes 422 LT"
        case .proRes422: return "Apple ProRes 422"
        case .proRes422HQ: return "Apple ProRes 422 HQ"
        case .proRes4444: return "Apple ProRes 4444"
        }
    }

    public var shortLabel: String {
        switch self {
        case .h264: return "H.264"
        case .hevc8Bit: return "H.265 8-bit"
        case .hevc10Bit: return "H.265 10-bit"
        case .hevc10Bit422: return "H.265 10-bit 4:2:2"
        case .proRes422Proxy: return "ProRes Proxy"
        case .proRes422LT: return "ProRes LT"
        case .proRes422: return "ProRes 422"
        case .proRes422HQ: return "ProRes 422 HQ"
        case .proRes4444: return "ProRes 4444"
        }
    }

    public var avCodec: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc8Bit, .hevc10Bit, .hevc10Bit422: return .hevc
        case .proRes422Proxy: return .proRes422Proxy
        case .proRes422LT: return .proRes422LT
        case .proRes422: return .proRes422
        case .proRes422HQ: return .proRes422HQ
        case .proRes4444: return .proRes4444
        }
    }

    public var isProRes: Bool {
        switch self {
        case .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ, .proRes4444:
            return true
        case .h264, .hevc8Bit, .hevc10Bit, .hevc10Bit422:
            return false
        }
    }

    public var isHighBitDepth: Bool {
        switch self {
        case .h264, .hevc8Bit:
            return false
        case .hevc10Bit, .hevc10Bit422, .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ, .proRes4444:
            return true
        }
    }

    public var requiresQuickTimeContainer: Bool {
        isProRes
    }

    public var profileLevel: String? {
        switch self {
        case .h264:
            return AVVideoProfileLevelH264HighAutoLevel
        case .hevc8Bit:
            return kVTProfileLevel_HEVC_Main_AutoLevel as String
        case .hevc10Bit:
            return kVTProfileLevel_HEVC_Main10_AutoLevel as String
        case .hevc10Bit422:
            return kVTProfileLevel_HEVC_Main42210_AutoLevel as String
        case .proRes422Proxy, .proRes422LT, .proRes422, .proRes422HQ, .proRes4444:
            return nil
        }
    }
}

public enum VideoExportQualityTier: String, CaseIterable, Codable, Sendable {
    case high = "high"
    case balanced = "balanced"
    case compact = "compact"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .high: return "Alta (Master / Archiviazione)"
        case .balanced: return "Bilanciata (Consigliata)"
        case .compact: return "Compatta (Web / Invio rapido)"
        case .custom: return "Personalizzata (Mbps)"
        }
    }

    /// Restituisce il bitrate video in Mbps (per ProRes rappresenta solo la stima nominale a 1080p30 scalata).
    public static func recommendedVideoBitrateMbps(
        codec: VideoExportCodec,
        width: Int,
        height: Int,
        fps: Float,
        tier: VideoExportQualityTier,
        customMbps: Double
    ) -> Double {
        let pixels = max(1.0, Double(width * height))
        let basePixels = 1920.0 * 1080.0
        let safeFps = max(1.0, Double(fps.isFinite ? fps : 30.0))
        let resFpsScale = (pixels / basePixels) * (safeFps / 30.0)

        if codec.isProRes {
            let nominal1080p30: Double
            switch codec {
            case .proRes422Proxy: nominal1080p30 = 45.0
            case .proRes422LT: nominal1080p30 = 102.0
            case .proRes422: nominal1080p30 = 147.0
            case .proRes422HQ: nominal1080p30 = 220.0
            case .proRes4444: nominal1080p30 = 330.0
            default: nominal1080p30 = 147.0
            }
            return max(5.0, nominal1080p30 * resFpsScale)
        }

        if tier == .custom {
            let safeCustom = customMbps.isFinite ? customMbps : 20.0
            return max(2.0, min(400.0, safeCustom))
        }

        let baseBalanced1080p30: Double
        switch codec {
        case .h264: baseBalanced1080p30 = 16.0
        case .hevc8Bit, .hevc10Bit: baseBalanced1080p30 = 12.0
        case .hevc10Bit422: baseBalanced1080p30 = 22.0
        default: baseBalanced1080p30 = 16.0
        }

        let tierMultiplier: Double
        switch tier {
        case .high: tierMultiplier = 1.6
        case .balanced: tierMultiplier = 1.0
        case .compact: tierMultiplier = 0.55
        case .custom: tierMultiplier = 1.0
        }

        // Scala sub-lineare leggera per 4K (0.85 exponent) o proporzionale sui pixel per mantenere bitrate ottimali.
        let computed = baseBalanced1080p30 * pow(resFpsScale, 0.85) * tierMultiplier
        return max(2.0, min(400.0, computed))
    }
}

public enum VideoExportResolutionOption: String, CaseIterable, Codable, Sendable {
    case native = "native"
    case uhd4K = "uhd_4k"
    case fhd1080p = "fhd_1080p"
    case hd720p = "hd_720p"

    public var displayName: String {
        switch self {
        case .native: return "Nativa della Timeline"
        case .uhd4K: return "4K UHD (lato lungo 3840 px)"
        case .fhd1080p: return "Full HD 1080p (lato lungo 1920 px)"
        case .hd720p: return "HD 720p (lato lungo 1280 px)"
        }
    }

    public func resolveSize(from slotSize: CGSize) -> CGSize {
        let srcW = max(64.0, slotSize.width)
        let srcH = max(64.0, slotSize.height)

        let rawW: CGFloat
        let rawH: CGFloat
        switch self {
        case .native:
            rawW = srcW
            rawH = srcH
        case .uhd4K:
            let longSide: CGFloat = 3840.0
            let scale = longSide / max(srcW, srcH)
            rawW = srcW * scale
            rawH = srcH * scale
        case .fhd1080p:
            let longSide: CGFloat = 1920.0
            let scale = longSide / max(srcW, srcH)
            rawW = srcW * scale
            rawH = srcH * scale
        case .hd720p:
            let longSide: CGFloat = 1280.0
            let scale = longSide / max(srcW, srcH)
            rawW = srcW * scale
            rawH = srcH * scale
        }

        return CGSize(width: Self.evenDimension(rawW), height: Self.evenDimension(rawH))
    }

    public static func evenDimension(_ value: CGFloat) -> CGFloat {
        var n = max(64, Int(value.rounded()))
        if n % 2 != 0 { n += 1 }
        return CGFloat(n)
    }
}

public enum VideoExportFPSOption: String, CaseIterable, Codable, Sendable {
    case matchTimeline = "match_timeline"
    case fps23_976 = "23.976"
    case fps24 = "24"
    case fps25 = "25"
    case fps29_97 = "29.97"
    case fps30 = "30"
    case fps50 = "50"
    case fps59_94 = "59.94"
    case fps60 = "60"

    public var displayName: String {
        switch self {
        case .matchTimeline: return "Come Timeline"
        case .fps23_976: return "23.976 fps"
        case .fps24: return "24 fps"
        case .fps25: return "25 fps"
        case .fps29_97: return "29.97 fps"
        case .fps30: return "30 fps"
        case .fps50: return "50 fps"
        case .fps59_94: return "59.94 fps"
        case .fps60: return "60 fps"
        }
    }

    public func resolvedFPS(timelineFPS: Float) -> Float {
        let safeTimelineFPS = (timelineFPS.isFinite && timelineFPS > 0.1) ? timelineFPS : 25.0
        switch self {
        case .matchTimeline: return safeTimelineFPS
        case .fps23_976: return 23.976
        case .fps24: return 24.0
        case .fps25: return 25.0
        case .fps29_97: return 29.97
        case .fps30: return 30.0
        case .fps50: return 50.0
        case .fps59_94: return 59.94
        case .fps60: return 60.0
        }
    }

    public func resolvedFrameDuration(timelineFPS: Float) -> CMTime {
        Self.exactFrameDuration(for: resolvedFPS(timelineFPS: timelineFPS))
    }

    public static func exactFrameDuration(for fps: Float) -> CMTime {
        let f = (fps.isFinite && fps > 0.1) ? fps : 30.0
        if abs(f - 23.976) < 0.05 { return CMTime(value: 1001, timescale: 24000) }
        if abs(f - 24.0) < 0.05 { return CMTime(value: 1, timescale: 24) }
        if abs(f - 25.0) < 0.05 { return CMTime(value: 1, timescale: 25) }
        if abs(f - 29.97) < 0.05 { return CMTime(value: 1001, timescale: 30000) }
        if abs(f - 30.0) < 0.05 { return CMTime(value: 1, timescale: 30) }
        if abs(f - 50.0) < 0.05 { return CMTime(value: 1, timescale: 50) }
        if abs(f - 59.94) < 0.05 { return CMTime(value: 1001, timescale: 60000) }
        if abs(f - 60.0) < 0.05 { return CMTime(value: 1, timescale: 60) }
        let safeFPS = max(1.0, Double(f))
        return CMTime(value: 1000, timescale: CMTimeScale((safeFPS * 1000.0).rounded()))
    }
}

public enum VideoExportAudioFormat: String, CaseIterable, Codable, Sendable {
    case aac = "aac"
    case pcm24Bit = "pcm_24"
    case pcm16Bit = "pcm_16"
    case alac = "alac"
    case none = "none"

    public var displayName: String {
        switch self {
        case .aac: return "AAC (Compresso — Universale)"
        case .pcm24Bit: return "Linear PCM 24-bit (Non compresso)"
        case .pcm16Bit: return "Linear PCM 16-bit (Non compresso)"
        case .alac: return "Apple Lossless (ALAC)"
        case .none: return "Nessun Audio (Solo Video)"
        }
    }

    public func estimatedBitrateBps(sampleRate: VideoExportAudioSampleRate, aacBitrate: VideoExportAACBitrate) -> Double {
        let sr = Double(sampleRate.rawValue)
        switch self {
        case .aac: return Double(aacBitrate.rawValue)
        case .pcm24Bit: return sr * 2.0 * 24.0
        case .pcm16Bit: return sr * 2.0 * 16.0
        case .alac: return sr * 2.0 * 16.0 * 0.65
        case .none: return 0.0
        }
    }
}

public enum VideoExportAudioSampleRate: Int, CaseIterable, Codable, Sendable {
    case hz48000 = 48000
    case hz44100 = 44100

    public var displayName: String {
        switch self {
        case .hz48000: return "48 kHz (Video / Standard)"
        case .hz44100: return "44.1 kHz (Audio / CD)"
        }
    }
}

public enum VideoExportAACBitrate: Int, CaseIterable, Codable, Sendable {
    case kbps192 = 192_000
    case kbps256 = 256_000
    case kbps320 = 320_000

    public var displayName: String {
        "\(rawValue / 1000) kbps"
    }
}

public enum VideoExportLUTMode: String, CaseIterable, Codable, Sendable {
    case followViewer = "follow_viewer"
    case forceEnabled = "force_enabled"
    case bypass = "bypass"

    public var shortTag: String {
        switch self {
        case .followViewer: return "Come Viewer"
        case .forceEnabled: return "Applica LUT"
        case .bypass: return "Senza LUT"
        }
    }
}

public enum VideoExportRangeMode: String, CaseIterable, Codable, Sendable {
    case entireTimeline = "entire"
    case customRange = "custom"
}

public struct VideoExportJobSpec: Sendable, Equatable {
    public let slot: TimelineResolutionSlot
    public let label: String
    public let outputURL: URL
    public let targetSize: CGSize
    public let fps: Float
    public let frameDuration: CMTime
}

public struct VideoExportProgress: Sendable {
    public let jobIndex: Int
    public let jobCount: Int
    public let jobLabel: String
    public let jobProgress: Double
    public let overallProgress: Double
    public let currentFPS: Double
    public let elapsedSeconds: Double
    public let etaSeconds: Double?
    public let statusText: String

    public init(
        jobIndex: Int,
        jobCount: Int,
        jobLabel: String,
        jobProgress: Double,
        overallProgress: Double,
        currentFPS: Double,
        elapsedSeconds: Double,
        etaSeconds: Double?,
        statusText: String
    ) {
        self.jobIndex = jobIndex
        self.jobCount = jobCount
        self.jobLabel = jobLabel
        self.jobProgress = jobProgress
        self.overallProgress = overallProgress
        self.currentFPS = currentFPS
        self.elapsedSeconds = elapsedSeconds
        self.etaSeconds = etaSeconds
        self.statusText = statusText
    }
}

public struct VideoExportJobResult: Sendable {
    public let slot: TimelineResolutionSlot
    public let label: String
    public let outputURL: URL
    public let durationSeconds: Double
    public let fileSizeBytes: Int64
    public let elapsedSeconds: Double

    public init(
        slot: TimelineResolutionSlot,
        label: String,
        outputURL: URL,
        durationSeconds: Double,
        fileSizeBytes: Int64,
        elapsedSeconds: Double
    ) {
        self.slot = slot
        self.label = label
        self.outputURL = outputURL
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.elapsedSeconds = elapsedSeconds
    }
}

public enum VideoExportError: LocalizedError, Sendable {
    case cancelled
    case emptyTimeline
    case invalidTimeRange
    case noVideoTracks
    case noAudioTracks
    case cannotCreateComposition
    case cannotStartWriting(String)
    case cannotStartReading(String)
    case incompatibleConfiguration(String)
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Esportazione annullata dall'utente."
        case .emptyTimeline:
            return "La timeline è vuota o ha durata nulla."
        case .invalidTimeRange:
            return "L'intervallo temporale specificato non è valido (minimo 1 frame)."
        case .noVideoTracks:
            return "Nessuna traccia video attiva trovata per l'esportazione."
        case .noAudioTracks:
            return "Nessuna traccia audio attiva trovata per l'esportazione solo audio."
        case .cannotCreateComposition:
            return "Impossibile preparare la composizione video/audio per il rendering."
        case .cannotStartWriting(let msg):
            return "Impossibile avviare la scrittura del file: \(msg)"
        case .cannotStartReading(let msg):
            return "Impossibile avviare la lettura della timeline: \(msg)"
        case .incompatibleConfiguration(let msg):
            return "Configurazione export non compatibile: \(msg)"
        case .exportFailed(let msg):
            return "Errore durante l'esportazione: \(msg)"
        }
    }
}

public struct VideoExportSettings: Codable, Equatable, Sendable {
    private static let defaultsKey = "com.vision.videoExportSettings.v1"

    public var preset: VideoExportPreset
    public var container: VideoExportContainer
    public var videoCodec: VideoExportCodec
    public var resolution: VideoExportResolutionOption
    public var fps: VideoExportFPSOption
    public var qualityTier: VideoExportQualityTier
    public var customVideoBitrateMbps: Double
    public var audioFormat: VideoExportAudioFormat
    public var audioSampleRate: VideoExportAudioSampleRate
    public var aacBitrate: VideoExportAACBitrate
    public var lutMode: VideoExportLUTMode
    public var useOriginalMedia: Bool
    public var optimizeForNetworkUse: Bool
    public var outputFolderPath: String
    public var baseFileName: String
    public var hybridTargetRaw: String
    public var rangeMode: VideoExportRangeMode
    public var customStartSeconds: Double
    public var customEndSeconds: Double

    public var hybridTarget: HybridExportTarget {
        get { HybridExportTarget(rawValue: hybridTargetRaw) ?? .both }
        set { hybridTargetRaw = newValue.rawValue }
    }

    public var outputFolderURL: URL {
        get { URL(fileURLWithPath: outputFolderPath, isDirectory: true) }
        set { outputFolderPath = newValue.path }
    }

    public static var defaultOutputFolderPath: String {
        let moviesDir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return moviesDir.appendingPathComponent("Vision Exports", isDirectory: true).path
    }

    public init(
        preset: VideoExportPreset = .social1080pH264,
        container: VideoExportContainer = .mp4,
        videoCodec: VideoExportCodec = .h264,
        resolution: VideoExportResolutionOption = .native,
        fps: VideoExportFPSOption = .matchTimeline,
        qualityTier: VideoExportQualityTier = .balanced,
        customVideoBitrateMbps: Double = 20.0,
        audioFormat: VideoExportAudioFormat = .aac,
        audioSampleRate: VideoExportAudioSampleRate = .hz48000,
        aacBitrate: VideoExportAACBitrate = .kbps256,
        lutMode: VideoExportLUTMode = .followViewer,
        useOriginalMedia: Bool = true,
        optimizeForNetworkUse: Bool = true,
        outputFolderPath: String = VideoExportSettings.defaultOutputFolderPath,
        baseFileName: String = "Export",
        hybridTarget: HybridExportTarget = .both,
        rangeMode: VideoExportRangeMode = .entireTimeline,
        customStartSeconds: Double = 0.0,
        customEndSeconds: Double = 0.0
    ) {
        self.preset = preset
        self.container = container
        self.videoCodec = videoCodec
        self.resolution = resolution
        self.fps = fps
        self.qualityTier = qualityTier
        self.customVideoBitrateMbps = customVideoBitrateMbps
        self.audioFormat = audioFormat
        self.audioSampleRate = audioSampleRate
        self.aacBitrate = aacBitrate
        self.lutMode = lutMode
        self.useOriginalMedia = useOriginalMedia
        self.optimizeForNetworkUse = optimizeForNetworkUse
        self.outputFolderPath = outputFolderPath
        self.baseFileName = baseFileName
        self.hybridTargetRaw = hybridTarget.rawValue
        self.rangeMode = rangeMode
        self.customStartSeconds = customStartSeconds
        self.customEndSeconds = customEndSeconds
    }

    public func normalized() -> VideoExportSettings {
        var copy = self
        if copy.outputFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.outputFolderPath = Self.defaultOutputFolderPath
        }
        copy.customVideoBitrateMbps = max(2.0, min(400.0, copy.customVideoBitrateMbps.isFinite ? copy.customVideoBitrateMbps : 20.0))

        if !copy.container.isAudioOnly {
            let compatibleCodecs = copy.container.compatibleVideoCodecs
            if !compatibleCodecs.contains(copy.videoCodec) {
                if copy.videoCodec.requiresQuickTimeContainer {
                    copy.container = .mov
                } else {
                    copy.videoCodec = compatibleCodecs.first ?? .h264
                }
            }
        }

        let compatibleAudio = copy.container.compatibleAudioFormats
        if !compatibleAudio.contains(copy.audioFormat) {
            copy.audioFormat = compatibleAudio.first ?? .none
        }

        if !copy.container.supportsNetworkOptimization {
            copy.optimizeForNetworkUse = false
        }

        if HybridExportTarget(rawValue: copy.hybridTargetRaw) == nil {
            copy.hybridTargetRaw = HybridExportTarget.both.rawValue
        }

        return copy
    }

    public static func sanitizeFileBaseName(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        return trimmed.isEmpty ? "Export" : trimmed
    }

    public func effectiveDurationSeconds(for timeline: TimelineModel) -> Double {
        let totalDur = max(0.0, CMTimeGetSeconds(timeline.materializedForExport().totalDuration))
        guard rangeMode == .customRange else { return totalDur }
        let start = max(0.0, min(totalDur, customStartSeconds.isFinite ? customStartSeconds : 0.0))
        let end = max(start, min(totalDur, customEndSeconds.isFinite ? customEndSeconds : totalDur))
        return max(0.0, end - start)
    }

    public func resolvedExportJobs(for timeline: TimelineModel) -> [VideoExportJobSpec] {
        let norm = normalized()
        let baseName = Self.sanitizeFileBaseName(norm.baseFileName)
        let ext = norm.container.fileExtension
        let folder = norm.outputFolderURL

        let timelineFPS = timeline.format.fps
        let resolvedFPS = norm.fps.resolvedFPS(timelineFPS: timelineFPS)
        let frameDur = norm.fps.resolvedFrameDuration(timelineFPS: timelineFPS)

        func makeSpec(slot: TimelineResolutionSlot, includeSuffix: Bool) -> VideoExportJobSpec {
            let slotFormat = timeline.format(for: slot)
            let targetSize = norm.container.isAudioOnly ? slotFormat.size : norm.resolution.resolveSize(from: slotFormat.size)
            let w = Int(targetSize.width.rounded())
            let h = Int(targetSize.height.rounded())
            let fileName: String
            let label: String
            if includeSuffix {
                fileName = "\(baseName)_\(slot.shortTag)_\(w)x\(h).\(ext)"
                label = "\(slot.shortTag) (\(w)×\(h))"
            } else {
                fileName = "\(baseName).\(ext)"
                label = norm.container.isAudioOnly ? "Audio" : "\(w)×\(h)"
            }
            return VideoExportJobSpec(
                slot: slot,
                label: label,
                outputURL: folder.appendingPathComponent(fileName),
                targetSize: targetSize,
                fps: resolvedFPS,
                frameDuration: frameDur
            )
        }

        if norm.container.isAudioOnly || !timeline.isHybridMode {
            return [makeSpec(slot: .primary, includeSuffix: false)]
        }

        switch norm.hybridTarget {
        case .primary:
            return [makeSpec(slot: .primary, includeSuffix: false)]
        case .secondary:
            return [makeSpec(slot: .secondary, includeSuffix: false)]
        case .both:
            return [
                makeSpec(slot: .primary, includeSuffix: true),
                makeSpec(slot: .secondary, includeSuffix: true)
            ]
        }
    }

    public func estimatedTotalFileSizeBytes(for timeline: TimelineModel) -> Int64 {
        let norm = normalized()
        let durationSec = max(0.0, effectiveDurationSeconds(for: timeline))
        guard durationSec > 0.01 else { return 0 }

        let jobs = resolvedExportJobs(for: timeline)
        var totalBytes: Double = 0.0
        for job in jobs {
            let videoBps: Double
            if norm.container.isAudioOnly {
                videoBps = 0.0
            } else {
                let mbps = VideoExportQualityTier.recommendedVideoBitrateMbps(
                    codec: norm.videoCodec,
                    width: Int(job.targetSize.width.rounded()),
                    height: Int(job.targetSize.height.rounded()),
                    fps: job.fps,
                    tier: norm.qualityTier,
                    customMbps: norm.customVideoBitrateMbps
                )
                videoBps = mbps * 1_000_000.0
            }

            let audioBps = norm.audioFormat.estimatedBitrateBps(
                sampleRate: norm.audioSampleRate,
                aacBitrate: norm.aacBitrate
            )
            // Piccolo overhead container (~1.5%)
            totalBytes += ((videoBps + audioBps) / 8.0) * durationSec * 1.015
        }
        return Int64(totalBytes.rounded())
    }

    public static func loadFromDefaults(for timeline: TimelineModel) -> VideoExportSettings {
        var settings: VideoExportSettings
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(VideoExportSettings.self, from: data) {
            settings = decoded
        } else {
            settings = VideoExportSettings()
        }
        settings.baseFileName = sanitizeFileBaseName(timeline.materializedForExport().name)
        settings.rangeMode = .entireTimeline
        settings.customStartSeconds = 0.0
        settings.customEndSeconds = max(0.0, CMTimeGetSeconds(timeline.materializedForExport().totalDuration))
        return settings.normalized()
    }

    public func saveAsDefaults() {
        let norm = normalized()
        if let data = try? JSONEncoder().encode(norm) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
