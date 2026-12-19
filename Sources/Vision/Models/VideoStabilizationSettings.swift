import Foundation

/// Modalità di stabilizzazione video disponibili in Vision (stile DaVinci Resolve 21 + MeshFlow Pro).
public enum VideoStabilizationMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Omografia completa 8-DoF (ottima su grandangoli e micro-vibrazioni a mano libera).
    case perspective = "perspective"
    /// Trasformazione rigida 4-DoF: X, Y, Rotazione, Zoom (zero distorsione prospettica sui tele/medio-tele).
    case similarity = "similarity"
    /// Solo traslazione 2-DoF X/Y (ideale per rifinire riprese su gimbal).
    case translation = "translation"
    /// Griglia elastica 16×9 regolarizzata ASAP + filtro anti Rolling Shutter CMOS.
    case meshFlowPro = "meshflow_pro"

    public var displayName: String {
        switch self {
        case .perspective: return "Perspective (8-DoF)"
        case .similarity: return "Similarity (4-DoF)"
        case .translation: return "Translation (2-DoF)"
        case .meshFlowPro: return "MeshFlow Pro (Anti-Jello)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .perspective: return "Perspective"
        case .similarity: return "Similarity"
        case .translation: return "Translation"
        case .meshFlowPro: return "MeshFlow Pro"
        }
    }
}

/// Parametri non distruttivi di stabilizzazione video associati a ciascuna `TimelineClip` video.
public struct ClipStabilization: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var mode: VideoStabilizationMode
    public var cameraLock: Bool
    public var zoomEnabled: Bool
    /// Rapporto minimo di immagine preservata (`0.50...0.98`; `0.85` limita lo zoom massimo a ~`1.18×`).
    public var croppingRatio: Double
    /// Morbidezza della traiettoria cinematografica L1 (`0.0...1.0`).
    public var smooth: Double
    /// Intensità dell'intervento di stabilizzazione (`0.0...1.0`).
    public var strength: Double
    /// Forza di compensazione locale Rolling Shutter / parallasse in modalità `MeshFlow Pro` (`0.0...1.0`).
    public var rollingShutter: Double

    public static let disabled = ClipStabilization()

    public init(
        isEnabled: Bool = false,
        mode: VideoStabilizationMode = .perspective,
        cameraLock: Bool = false,
        zoomEnabled: Bool = true,
        croppingRatio: Double = 0.85,
        smooth: Double = 0.50,
        strength: Double = 0.85,
        rollingShutter: Double = 0.50
    ) {
        self.isEnabled = isEnabled
        self.mode = mode
        self.cameraLock = cameraLock
        self.zoomEnabled = zoomEnabled
        self.croppingRatio = Self.clamp(croppingRatio, min: 0.50, max: 0.98, fallback: 0.85)
        self.smooth = Self.clamp(smooth, min: 0.0, max: 1.0, fallback: 0.50)
        self.strength = Self.clamp(strength, min: 0.0, max: 1.0, fallback: 0.85)
        self.rollingShutter = Self.clamp(rollingShutter, min: 0.0, max: 1.0, fallback: 0.50)
    }

    private static func clamp(_ v: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
        let safe = v.isFinite ? v : fallback
        return Swift.max(lo, Swift.min(hi, safe))
    }

    public var clampedCroppingRatio: Double {
        Self.clamp(croppingRatio, min: 0.50, max: 0.98, fallback: 0.85)
    }

    public var clampedSmooth: Double {
        Self.clamp(smooth, min: 0.0, max: 1.0, fallback: 0.50)
    }

    public var clampedStrength: Double {
        Self.clamp(strength, min: 0.0, max: 1.0, fallback: 0.85)
    }

    public var clampedRollingShutter: Double {
        Self.clamp(rollingShutter, min: 0.0, max: 1.0, fallback: 0.50)
    }

    /// Zoom massimo consentito dal `croppingRatio` corrente.
    public var maxAllowedZoom: Double {
        1.0 / clampedCroppingRatio
    }

    public var isActive: Bool {
        isEnabled && (cameraLock || clampedStrength > 0.005)
    }

    public func clamped() -> ClipStabilization {
        ClipStabilization(
            isEnabled: isEnabled,
            mode: mode,
            cameraLock: cameraLock,
            zoomEnabled: zoomEnabled,
            croppingRatio: clampedCroppingRatio,
            smooth: clampedSmooth,
            strength: clampedStrength,
            rollingShutter: clampedRollingShutter
        )
    }
}

/// Stato di analisi/cache della stabilizzazione video per UI e badge timeline.
public enum StabilizationClipState: Equatable, Sendable {
    case idle
    case analyzing(progress: Double)
    case ready(frameCount: Int, appliedZoom: Double)
    case failed(message: String)
}

public extension Notification.Name {
    static let visionVideoStabilizationStateDidChange = Notification.Name("VisionVideoStabilizationStateDidChange")
}
