import AppKit

/// Interactive Rec.709 Vectorscope view with 75% targets, Skin Tone I-line (123 deg), center white crosshair, and 2x zoom.
public final class VectorscopeView: NSView {
    private var observer: Any?

    private struct ColorTarget {
        let label: String
        let r: Double
        let g: Double
        let b: Double
    }

    private static let targets: [ColorTarget] = [
        ColorTarget(label: "R",  r: 0.75, g: 0.0,  b: 0.0),
        ColorTarget(label: "Yl", r: 0.75, g: 0.75, b: 0.0),
        ColorTarget(label: "G",  r: 0.0,  g: 0.75, b: 0.0),
        ColorTarget(label: "Cy", r: 0.0,  g: 0.75, b: 0.75),
        ColorTarget(label: "B",  r: 0.0,  g: 0.0,  b: 0.75),
        ColorTarget(label: "Mg", r: 0.75, g: 0.0,  b: 0.75),
    ]

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        observer = NotificationCenter.default.addObserver(
            forName: VectorscopeEngine.frameUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let obs = observer {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let side = min(bounds.width, bounds.height) - 8
        guard side > 40 else { return }

        let cx = bounds.midX
        let cy = bounds.midY
        let radius = side * 0.45
        let scopeRect = CGRect(x: cx - side * 0.5, y: cy - side * 0.5, width: side, height: side)
        let circleRect = CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)

        // Outer disc background
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedWhite: 0.055, alpha: 1.0).cgColor)
        ctx.fillEllipse(in: circleRect)

        // Clip trace & graticule inside outer scope circle
        ctx.addEllipse(in: circleRect)
        ctx.clip()

        // Concentric rings (25%, 50%, 75%, 100%)
        let zoom = VectorscopeEngine.shared.zoom2x ? 2.0 : 1.0
        ctx.setLineWidth(0.75)
        for frac in [0.25, 0.50, 0.75, 1.0] {
            let r = radius * CGFloat(frac)
            ctx.setStrokeColor(NSColor(calibratedWhite: frac == 0.75 ? 0.26 : 0.16, alpha: 1.0).cgColor)
            ctx.strokeEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        }

        // Crosshairs (0,0 = pure white/neutral)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.22, alpha: 1.0).cgColor)
        ctx.move(to: CGPoint(x: cx - radius, y: cy))
        ctx.addLine(to: CGPoint(x: cx + radius, y: cy))
        ctx.move(to: CGPoint(x: cx, y: cy - radius))
        ctx.addLine(to: CGPoint(x: cx, y: cy + radius))
        ctx.strokePath()

        // Skin Tone I-Line (123 degrees in Cb/Cr plane)
        let skinAngle = 123.0 * .pi / 180.0
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(calibratedRed: 0.92, green: 0.62, blue: 0.36, alpha: 0.55).cgColor)
        ctx.setLineWidth(1.0)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.move(to: CGPoint(x: cx, y: cy))
        ctx.addLine(to: CGPoint(
            x: cx + cos(skinAngle) * radius,
            y: cy + sin(skinAngle) * radius
        ))
        ctx.strokePath()
        ctx.restoreGState()

        // Trace image
        if let scopeImg = VectorscopeEngine.shared.latestImage {
            ctx.interpolationQuality = .medium
            ctx.draw(scopeImg, in: scopeRect)
        }

        // 75% Rec.709 target boxes
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .bold),
            .foregroundColor: NSColor(calibratedWhite: 0.78, alpha: 0.85)
        ]
        for tgt in Self.targets {
            let cb = (-0.1145721 * tgt.r - 0.3854279 * tgt.g + 0.5000000 * tgt.b)
            let cr = ( 0.5000000 * tgt.r - 0.4541529 * tgt.g - 0.0458471 * tgt.b)
            let px = cx + CGFloat(cb * 2.0 * zoom) * radius
            let py = cy + CGFloat(cr * 2.0 * zoom) * radius
            let box = CGRect(x: px - 4, y: py - 4, width: 8, height: 8)
            ctx.setStrokeColor(NSColor(calibratedRed: tgt.r + 0.25, green: tgt.g + 0.25, blue: tgt.b + 0.25, alpha: 0.65).cgColor)
            ctx.setLineWidth(1.0)
            ctx.stroke(box)
            let s = NSAttributedString(string: tgt.label, attributes: attrs)
            s.draw(at: CGPoint(x: px + 6, y: py - 5))
        }

        // Crisp center dot mark for neutral white point
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(CGRect(x: cx - 3, y: cy - 3, width: 6, height: 6))

        ctx.restoreGState()

        // Outer ring border
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.25, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: circleRect)
    }
}
