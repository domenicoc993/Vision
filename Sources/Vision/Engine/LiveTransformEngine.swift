import Foundation

/// Motore thread-safe per l'aggiornamento live a 60fps dei parametri di trasformazione geometrica
/// dentro `VisionLUTCompositor` senza dover ricostruire l'`AVComposition`.
public final class LiveTransformEngine: @unchecked Sendable {
    public static let shared = LiveTransformEngine()

    private let lock = NSLock()
    private var transforms: [UUID: (primary: ClipTransform, secondary: ClipTransform)] = [:]
    private var secondaryDefaultScaling: ClipScalingMode = .fill

    private init() {}

    /// Sincronizza in blocco le trasformazioni correnti di tutte le clip video della timeline attiva.
    public func sync(from model: TimelineModel) {
        let defaultSecScaling = model.secondaryDefaultScaling
        var next: [UUID: (primary: ClipTransform, secondary: ClipTransform)] = [:]
        for track in model.videoTracks {
            for clip in track.clips {
                let p = model.resolvedTransform(for: clip, slot: .primary)
                let s = model.resolvedTransform(for: clip, slot: .secondary)
                next[clip.id] = (primary: p, secondary: s)
            }
        }
        lock.lock()
        self.secondaryDefaultScaling = defaultSecScaling
        self.transforms = next
        lock.unlock()
    }

    /// Aggiorna live la trasformazione di una singola clip per lo slot indicato (`R1` o `R2`).
    public func update(_ transform: ClipTransform, for clipID: UUID, slot: TimelineResolutionSlot) {
        var clamped = transform
        clamped.clampValues()
        lock.lock()
        var entry = transforms[clipID] ?? (
            primary: .identity,
            secondary: ClipTransform.defaultForSecondary(scaling: secondaryDefaultScaling)
        )
        switch slot {
        case .primary:
            entry.primary = clamped
        case .secondary:
            entry.secondary = clamped
        }
        transforms[clipID] = entry
        lock.unlock()
    }

    /// Recupera la trasformazione live per `clipID` e `slot`, con fallback sicuro al valore congelato nell'istruzione.
    public func resolvedTransform(
        for clipID: UUID,
        slot: TimelineResolutionSlot,
        fallback: ClipTransform
    ) -> ClipTransform {
        lock.lock()
        let entry = transforms[clipID]
        lock.unlock()
        guard let entry = entry else { return fallback }
        switch slot {
        case .primary:
            return entry.primary
        case .secondary:
            return entry.secondary
        }
    }
}

/// Appunti condivisi per copia/incolla rapido della trasformazione video nell'Inspector.
public final class VideoTransformClipboard: @unchecked Sendable {
    public static let shared = VideoTransformClipboard()
    public static let changedNotification = Notification.Name("VideoTransformClipboard.changed")

    private let lock = NSLock()
    private var _storedTransform: ClipTransform? = nil

    private init() {}

    public var storedTransform: ClipTransform? {
        lock.lock()
        defer { lock.unlock() }
        return _storedTransform
    }

    public func copy(_ transform: ClipTransform) {
        var clamped = transform
        clamped.clampValues()
        lock.lock()
        _storedTransform = clamped
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    public func clear() {
        lock.lock()
        _storedTransform = nil
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }
}
