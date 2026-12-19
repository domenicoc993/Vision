import Foundation

/// Motore di isolamento vocale AI selezionabile per ciascuna clip audio.
public enum VoiceIsolationEngineMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// Motore nativo Apple Silicon (`AUSoundIsolation`): zero download, elaborazione offline rapida.
    case appleNeural = "apple_neural"
    /// Motore neurale 48 kHz nativo (`DeepFilterNet3-CoreML`): qualità studio su rumori non stazionari.
    case deepFilterNet3 = "deepfilternet3"

    public var displayName: String {
        switch self {
        case .appleNeural: return "Apple Neural (Veloce)"
        case .deepFilterNet3: return "AI Studio 48 kHz (DeepFilterNet3)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .appleNeural: return "Apple Neural"
        case .deepFilterNet3: return "AI Studio 48 kHz"
        }
    }

    public var badgeText: String {
        switch self {
        case .appleNeural: return "VI"
        case .deepFilterNet3: return "AI"
        }
    }
}

/// Configurazione di isolamento vocale associata a una `TimelineClip` audio.
public struct ClipVoiceIsolation: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var engine: VoiceIsolationEngineMode
    /// Intensità Dry/Wet normalizzata in `0.0...1.0` (default `0.85`, ossia 85% voce isolata).
    public var intensity: Double

    public static let disabled = ClipVoiceIsolation(
        isEnabled: false,
        engine: .appleNeural,
        intensity: 0.85
    )

    public init(
        isEnabled: Bool = false,
        engine: VoiceIsolationEngineMode = .appleNeural,
        intensity: Double = 0.85
    ) {
        self.isEnabled = isEnabled
        self.engine = engine
        let safe = intensity.isFinite ? intensity : 0.85
        self.intensity = max(0.0, min(1.0, safe))
    }

    public var clampedIntensity: Double {
        let safe = intensity.isFinite ? intensity : 0.85
        return max(0.0, min(1.0, safe))
    }

    public var isActive: Bool {
        isEnabled && clampedIntensity > 0.005
    }

    public var resolveAmountPercent: Int {
        max(0, min(100, Int((clampedIntensity * 100.0).rounded())))
    }

    public func clamped() -> ClipVoiceIsolation {
        ClipVoiceIsolation(
            isEnabled: isEnabled,
            engine: engine,
            intensity: clampedIntensity
        )
    }
}

/// Stato live di preparazione/cache dello stem isolato per una clip o del modello CoreML.
public enum VoiceIsolationClipState: Equatable, Sendable {
    case idle
    case engineUnavailable(reason: String)
    case modelMissing
    case downloadingModel(progress: Double)
    case processing(progress: Double)
    case ready(cacheURL: URL)
    case failed(message: String)
}

public extension Notification.Name {
    static let visionVoiceIsolationStateDidChange = Notification.Name("VisionVoiceIsolationStateDidChange")
}
