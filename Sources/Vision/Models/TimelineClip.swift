import Foundation
import AVFoundation

public enum ClipColorTag: String, CaseIterable, Codable, Hashable {
    case teal
    case sky
    case indigo
    case violet
    case magenta
    case rose
    case coral
    case amber
    case ochre
    case olive
    case emerald
    case slate

    public var displayName: String {
        switch self {
        case .teal: return "Ottanio"
        case .sky: return "Azzurro"
        case .indigo: return "Indaco"
        case .violet: return "Viola"
        case .magenta: return "Magenta"
        case .rose: return "Rosa"
        case .coral: return "Corallo"
        case .amber: return "Ambra"
        case .ochre: return "Ocra"
        case .olive: return "Oliva"
        case .emerald: return "Smeraldo"
        case .slate: return "Ardesia"
        }
    }

    /// Balanced medium-saturation RGB components (neither too light nor too dark for white clip labels).
    public var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .teal: return (0.16, 0.48, 0.52)
        case .sky: return (0.20, 0.46, 0.70)
        case .indigo: return (0.29, 0.34, 0.68)
        case .violet: return (0.46, 0.30, 0.64)
        case .magenta: return (0.60, 0.27, 0.50)
        case .rose: return (0.66, 0.28, 0.38)
        case .coral: return (0.70, 0.33, 0.26)
        case .amber: return (0.66, 0.44, 0.18)
        case .ochre: return (0.58, 0.50, 0.20)
        case .olive: return (0.41, 0.50, 0.24)
        case .emerald: return (0.20, 0.50, 0.33)
        case .slate: return (0.35, 0.40, 0.46)
        }
    }
}

public struct TimelineClip: Identifiable, Hashable {
    public let id: UUID
    public var mediaItem: MediaItem
    public var sourceIn: CMTime
    public var sourceOut: CMTime
    public var timelineStart: CMTime
    public var trackIndex: Int
    public var mediaType: AVMediaType
    public var orientation: ClipOrientation
    public var linkGroupId: UUID?
    public var isOrphan: Bool
    public var speed: Double // 1.0 = normale, 0.5 = slow motion 50%, 2.0 = 200%
    public var cageIndex: Int? // Indice della gabbia ritmata occupata
    public var span: Int // Numero di gabbie occupate (default 1)
    public var beatMarkers: [Double] // Beat / tagli ritmici legati al brano (secondi sorgente)
    public var beatBPM: Double? // BPM rilevato sul brano
    public var markers: [Double] // Marcatori manuali dell'utente (secondi sorgente, audio e video)
    public var priority: Int? // Priorità in Selezione: 1 = Clip OK, 2 = Clip Buona, 3 = Clip Eccellente, 4 = Da mantenere totale, nil = nessuna
    public var isLocked: Bool // Lock manuale della clip in timeline (preservata in Auto-Fill e cancellazione)
    public var isApproved: Bool // Approvata ("OK"): verde, immutabile come locked ma sbloccabile solo con '\'
    public var isEnabled: Bool // Abilitata/Disabilitata in playback ed export (shortcut D)
    public var selectionSourceIn: Double? // Limite sinistro estratto in Selezione (per Slip/Roll in Modalità Gabbie)
    public var selectionSourceOut: Double? // Limite destro estratto in Selezione (per Slip/Roll in Modalità Gabbie)
    public var colorTag: ClipColorTag? // Colore estetico/gestionale opzionale della clip (nil = Default neutro)
    public var volumeDb: Double // Guadagno audio in dB (0.0 = neutro, -100.0...+12.0)
    public var fadeInSeconds: Double // Durata fade-in audio (secondi)
    public var fadeOutSeconds: Double // Durata fade-out audio (secondi)
    public var voiceIsolation: ClipVoiceIsolation // Isolamento vocale AI (Apple Neural / DeepFilterNet3)
    public var exposureOffset: Double // Exposure in ACEScct Offset (-0.25...+0.25, mappato su Nodo 1 EXP in Resolve)
    public var shadows: Double // Ombre morbide ACEScct (-100...+100, mappato in ASC-CDL Nodo 1)
    public var highlights: Double // Luci morbide ACEScct (-100...+100, mappato in ASC-CDL Nodo 1)
    public var wbTemp: Double // Temperatura WB (-100...+100, mappato su Slope Linear AP1 Nodo 2 in Resolve)
    public var wbTint: Double // Tinta WB (-100...+100, mappato su Slope Linear AP1 Nodo 2 in Resolve)
    public var contrastLum: Double // Contrasto Luminosity Pivot 0.435 (0.40...2.00, Nodo 3 CON Luminosity)
    public var contrastNorm: Double // Contrasto Normale Pivot 0.435 (0.40...2.00, Nodo 4 CON)
    public var hsvSaturation: Double // Saturazione HSV Canale 2 Gain (0.0...5.0, Nodo 6 SAT)
    public var transformPrimary: ClipTransform // Trasformazione profilo R1 (default fit / identity)
    public var transformSecondary: ClipTransform? // Trasformazione profilo R2 (nil = usa default ibrido timeline)
    public var stabilization: ClipStabilization // Stabilizzazione video non distruttiva

    /// True se la clip è bloccata (manualmente con `L` oppure approvata con `\`).
    public var isEffectivelyLocked: Bool { isLocked || isApproved }

    public var colorGrade: ClipColorGrade {
        ClipColorGrade(
            exposureOffset: exposureOffset,
            shadows: shadows,
            highlights: highlights,
            wbTemp: wbTemp,
            wbTint: wbTint,
            contrastLum: contrastLum,
            contrastNorm: contrastNorm,
            hsvSaturation: hsvSaturation
        )
    }

    public var hasColorAdjustments: Bool {
        !colorGrade.isIdentity
    }

    public func resolvedTransform(
        for slot: TimelineResolutionSlot,
        secondaryDefaultScaling: ClipScalingMode = .fill
    ) -> ClipTransform {
        switch slot {
        case .primary:
            return transformPrimary
        case .secondary:
            return transformSecondary ?? ClipTransform.defaultForSecondary(scaling: secondaryDefaultScaling)
        }
    }

    public mutating func setTransform(_ transform: ClipTransform, for slot: TimelineResolutionSlot) {
        var clamped = transform
        clamped.clampValues()
        switch slot {
        case .primary:
            transformPrimary = clamped
        case .secondary:
            transformSecondary = clamped
        }
    }

    public var hasVideoTransformAdjustments: Bool {
        !transformPrimary.isIdentity || transformSecondary != nil
    }

    /// Guadagno lineare corrispondente a `volumeDb`.
    public var linearGain: Float {
        if volumeDb <= -99.0 { return 0.0 }
        return Float(pow(10.0, max(-100.0, min(30.0, volumeDb)) / 20.0))
    }

    public init(
        id: UUID = UUID(),
        mediaItem: MediaItem,
        sourceIn: CMTime = .zero,
        sourceOut: CMTime? = nil,
        timelineStart: CMTime = .zero,
        trackIndex: Int = 0,
        mediaType: AVMediaType = .video,
        orientation: ClipOrientation? = nil,
        linkGroupId: UUID? = nil,
        isOrphan: Bool = false,
        speed: Double = 1.0,
        cageIndex: Int? = nil,
        span: Int = 1,
        beatMarkers: [Double] = [],
        beatBPM: Double? = nil,
        markers: [Double] = [],
        priority: Int? = nil,
        isLocked: Bool = false,
        isApproved: Bool = false,
        isEnabled: Bool = true,
        selectionSourceIn: Double? = nil,
        selectionSourceOut: Double? = nil,
        colorTag: ClipColorTag? = nil,
        volumeDb: Double = 0.0,
        fadeInSeconds: Double = 0.0,
        fadeOutSeconds: Double = 0.0,
        voiceIsolation: ClipVoiceIsolation = .disabled,
        exposureOffset: Double = 0.0,
        shadows: Double = 0.0,
        highlights: Double = 0.0,
        wbTemp: Double = 0.0,
        wbTint: Double = 0.0,
        contrastLum: Double = 1.0,
        contrastNorm: Double = 1.0,
        hsvSaturation: Double = 1.0,
        transformPrimary: ClipTransform = .identity,
        transformSecondary: ClipTransform? = nil,
        stabilization: ClipStabilization = .disabled
    ) {
        self.id = id
        self.mediaItem = mediaItem
        self.sourceIn = sourceIn
        self.sourceOut = sourceOut ?? mediaItem.duration
        self.timelineStart = timelineStart
        self.trackIndex = trackIndex
        self.mediaType = mediaType
        self.orientation = orientation ?? mediaItem.orientation
        self.linkGroupId = linkGroupId
        self.isOrphan = isOrphan
        self.speed = speed
        self.cageIndex = cageIndex
        self.span = max(1, span)
        self.beatMarkers = beatMarkers
        self.beatBPM = beatBPM
        self.markers = markers
        self.priority = priority
        self.isLocked = isLocked
        self.isApproved = isApproved
        self.isEnabled = isEnabled
        self.selectionSourceIn = selectionSourceIn
        self.selectionSourceOut = selectionSourceOut
        self.colorTag = colorTag
        self.volumeDb = max(-100.0, min(12.0, volumeDb))
        self.fadeInSeconds = max(0.0, fadeInSeconds)
        self.fadeOutSeconds = max(0.0, fadeOutSeconds)
        self.voiceIsolation = voiceIsolation.clamped()
        self.exposureOffset = max(-0.25, min(0.25, exposureOffset))
        self.shadows = max(-100.0, min(100.0, shadows))
        self.highlights = max(-100.0, min(100.0, highlights))
        self.wbTemp = max(-250.0, min(250.0, wbTemp))
        self.wbTint = max(-250.0, min(250.0, wbTint))
        self.contrastLum = max(0.40, min(2.00, contrastLum))
        self.contrastNorm = max(0.40, min(2.00, contrastNorm))
        self.hsvSaturation = max(0.0, min(5.0, hsvSaturation))
        var tp = transformPrimary
        tp.clampValues()
        self.transformPrimary = tp
        if var ts = transformSecondary {
            ts.clampValues()
            self.transformSecondary = ts
        } else {
            self.transformSecondary = nil
        }
        self.stabilization = stabilization.clamped()
    }

    /// Duplica la clip preservando integralmente montaggio, marker, tag, audio, color grading, trasformazioni e stabilizzazione.
    public func duplicated(withNewId newId: UUID = UUID(), linkGroupId mappedLinkGroupId: UUID?) -> TimelineClip {
        TimelineClip(
            id: newId,
            mediaItem: mediaItem,
            sourceIn: sourceIn,
            sourceOut: sourceOut,
            timelineStart: timelineStart,
            trackIndex: trackIndex,
            mediaType: mediaType,
            orientation: orientation,
            linkGroupId: mappedLinkGroupId,
            isOrphan: isOrphan,
            speed: speed,
            cageIndex: cageIndex,
            span: span,
            beatMarkers: beatMarkers,
            beatBPM: beatBPM,
            markers: markers,
            priority: priority,
            isLocked: isLocked,
            isApproved: isApproved,
            isEnabled: isEnabled,
            selectionSourceIn: selectionSourceIn,
            selectionSourceOut: selectionSourceOut,
            colorTag: colorTag,
            volumeDb: volumeDb,
            fadeInSeconds: fadeInSeconds,
            fadeOutSeconds: fadeOutSeconds,
            voiceIsolation: voiceIsolation,
            exposureOffset: exposureOffset,
            shadows: shadows,
            highlights: highlights,
            wbTemp: wbTemp,
            wbTint: wbTint,
            contrastLum: contrastLum,
            contrastNorm: contrastNorm,
            hsvSaturation: hsvSaturation,
            transformPrimary: transformPrimary,
            transformSecondary: transformSecondary,
            stabilization: stabilization
        )
    }

    /// Limiti sorgente disponibili (in Selezione se tracciati, altrimenti intera durata media).
    public var effectiveSourceBounds: (minSec: Double, maxSec: Double) {
        let total = max(0.0, CMTimeGetSeconds(mediaItem.duration))
        let lo = max(0.0, min(total, selectionSourceIn ?? 0.0))
        let hi = max(lo, min(total, selectionSourceOut ?? total))
        return (lo, hi)
    }

    private func mapSourceMarkersToTimeline(_ sourceMarkers: [Double]) -> [Double] {
        guard !sourceMarkers.isEmpty else { return [] }
        let tStart = CMTimeGetSeconds(timelineStart)
        let sIn = CMTimeGetSeconds(sourceIn)
        let sOut = CMTimeGetSeconds(sourceOut)
        let spd = speed > 0 ? speed : 1.0
        return sourceMarkers.compactMap { m in
            guard m >= sIn - 0.001 && m <= sOut + 0.001 else { return nil }
            return tStart + (m - sIn) / spd
        }
    }

    /// Converte i marker ritmici del brano (espressi in secondi sorgente) in secondi sulla timeline visibile.
    public func visibleBeatTimelineTimes() -> [Double] {
        mapSourceMarkersToTimeline(beatMarkers)
    }

    /// Converte i marcatori manuali (espressi in secondi sorgente) in secondi sulla timeline visibile.
    public func visibleMarkersTimelineTimes() -> [Double] {
        mapSourceMarkersToTimeline(markers)
    }

    public var duration: CMTime {
        let raw = CMTimeSubtract(sourceOut, sourceIn)
        if speed > 0 && speed != 1.0 {
            // Durata sulla timeline dilatata o compressa in base alla velocità
            let sec = CMTimeGetSeconds(raw) / speed
            return CMTime(seconds: sec, preferredTimescale: 600)
        }
        return raw
    }

    public var sourceDuration: CMTime {
        CMTimeSubtract(sourceOut, sourceIn)
    }

    public var timelineEnd: CMTime {
        CMTimeAdd(timelineStart, duration)
    }

    public var sourceTimeRange: CMTimeRange {
        CMTimeRange(start: sourceIn, duration: duration)
    }

    public var timelineTimeRange: CMTimeRange {
        CMTimeRange(start: timelineStart, duration: duration)
    }
}
