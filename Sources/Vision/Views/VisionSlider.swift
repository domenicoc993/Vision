import AppKit

private final class VisionSliderCell: NSSliderCell {
    var accentColor: NSColor = .systemCyan
    var gradientColors: [NSColor]? = nil
    var usePentagonThumb: Bool = false
    var isBipolar: Bool = false
    var trackHeight: CGFloat = 3.5

    override var knobThickness: CGFloat { usePentagonThumb ? 12 : 11 }

    private func computeTrackRect(in bounds: NSRect) -> NSRect {
        let h = trackHeight
        let pad: CGFloat = 1.0
        let w = max(1, bounds.width - pad * 2)
        return NSRect(x: bounds.minX + pad, y: floor((bounds.height - h) * 0.5) + 0.5, width: w, height: h)
    }

    override func barRect(flipped: Bool) -> NSRect {
        if let cv = controlView {
            return computeTrackRect(in: cv.bounds)
        }
        let base = super.barRect(flipped: flipped)
        let h = trackHeight
        return NSRect(x: base.minX, y: floor(base.midY - h * 0.5) + 0.5, width: base.width, height: h)
    }

    override func knobRect(flipped: Bool) -> NSRect {
        let track: NSRect
        if let cv = controlView {
            track = computeTrackRect(in: cv.bounds)
        } else {
            track = barRect(flipped: flipped)
        }
        let d: CGFloat = usePentagonThumb ? 12 : 11
        let span = max(0.0001, maxValue - minValue)
        let fraction = max(0.0, min(1.0, CGFloat((doubleValue - minValue) / span)))
        let usableW = max(1, track.width - d)
        let centerX = track.minX + d * 0.5 + usableW * fraction
        let centerY = track.midY
        return NSRect(x: round(centerX - d * 0.5), y: round(centerY - d * 0.5), width: d, height: d)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let trackRect: NSRect
        if let cv = controlView {
            trackRect = computeTrackRect(in: cv.bounds)
        } else {
            trackRect = NSRect(x: rect.minX, y: floor(rect.midY - trackHeight * 0.5) + 0.5, width: rect.width, height: trackHeight)
        }
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackHeight * 0.5, yRadius: trackHeight * 0.5)
        let enabledAlpha: CGFloat = isEnabled ? 1.0 : 0.45

        if let colors = gradientColors, colors.count >= 2,
           let grad = NSGradient(colors: colors.map { $0.withAlphaComponent($0.alphaComponent * enabledAlpha) }) {
            NSGraphicsContext.saveGraphicsState()
            trackPath.addClip()
            grad.draw(in: trackRect, angle: 0)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.white.withAlphaComponent(0.10 * enabledAlpha).setStroke()
            trackPath.lineWidth = 0.75
            trackPath.stroke()
            return
        }

        NSColor(calibratedWhite: 0.20, alpha: enabledAlpha).setFill()
        trackPath.fill()

        NSColor.white.withAlphaComponent(0.10 * enabledAlpha).setStroke()
        trackPath.lineWidth = 0.75
        trackPath.stroke()

        let span = max(0.0001, maxValue - minValue)
        if isBipolar && minValue < 0 && maxValue > 0 {
            let zeroFrac = CGFloat((0.0 - minValue) / span)
            let valFrac = max(0.0, min(1.0, CGFloat((doubleValue - minValue) / span)))
            let minF = min(zeroFrac, valFrac)
            let maxF = max(zeroFrac, valFrac)
            let fillX = trackRect.minX + trackRect.width * minF
            let fillW = trackRect.width * (maxF - minF)
            if fillW > 0.5 {
                let fillRect = NSRect(x: fillX, y: trackRect.minY, width: fillW, height: trackRect.height)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackHeight * 0.5, yRadius: trackHeight * 0.5)
                accentColor.withAlphaComponent(0.85 * enabledAlpha).setFill()
                fillPath.fill()
            }
        } else {
            let fraction = max(0.0, min(1.0, CGFloat((doubleValue - minValue) / span)))
            let fillW = trackRect.width * fraction
            if fillW > 0.5 {
                let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillW, height: trackRect.height)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: trackHeight * 0.5, yRadius: trackHeight * 0.5)
                accentColor.withAlphaComponent(0.85 * enabledAlpha).setFill()
                fillPath.fill()
            }
        }
    }

    override func drawKnob(_ knobRect: NSRect) {
        let enabledAlpha: CGFloat = isEnabled ? 1.0 : 0.55
        if usePentagonThumb {
            // Centered house/pentagon marker thumb (matching Resolve/sketch WB sliders)
            let w: CGFloat = isHighlighted ? 12 : 11
            let h: CGFloat = isHighlighted ? 13 : 12
            let cx = knobRect.midX
            let cy = knobRect.midY
            let tipY = cy - h * 0.5
            let shoulderY = cy - h * 0.1
            let botY = cy + h * 0.5
            let p = NSBezierPath()
            p.move(to: NSPoint(x: cx, y: tipY))
            p.line(to: NSPoint(x: cx + w * 0.5, y: shoulderY))
            p.line(to: NSPoint(x: cx + w * 0.5, y: botY))
            p.line(to: NSPoint(x: cx - w * 0.5, y: botY))
            p.line(to: NSPoint(x: cx - w * 0.5, y: shoulderY))
            p.close()

            NSColor(calibratedWhite: isHighlighted ? 0.68 : 0.50, alpha: enabledAlpha).setFill()
            p.fill()
            let strokeColor = isHighlighted ? NSColor.white : NSColor(calibratedWhite: 0.16, alpha: 0.9)
            strokeColor.withAlphaComponent(enabledAlpha).setStroke()
            p.lineWidth = isHighlighted ? 1.2 : 1.0
            p.stroke()
            return
        }

        let d: CGFloat = isHighlighted ? 11.5 : 10.5
        let circle = NSRect(x: knobRect.midX - d * 0.5, y: knobRect.midY - d * 0.5, width: d, height: d)
        let path = NSBezierPath(ovalIn: circle)

        NSColor(calibratedWhite: isHighlighted ? 0.98 : 0.90, alpha: enabledAlpha).setFill()
        path.fill()

        let ringColor = isHighlighted
            ? accentColor
            : NSColor(calibratedWhite: 0.10, alpha: 0.85)
        ringColor.withAlphaComponent(enabledAlpha).setStroke()
        path.lineWidth = isHighlighted ? 1.5 : 1.0
        path.stroke()
    }

    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        updateValue(for: startPoint, in: controlView)
        return super.startTracking(at: startPoint, in: controlView)
    }

    override func continueTracking(last lastPoint: NSPoint, current currentPoint: NSPoint, in controlView: NSView) -> Bool {
        updateValue(for: currentPoint, in: controlView)
        return true
    }

    private func updateValue(for point: NSPoint, in controlView: NSView) {
        let track = computeTrackRect(in: controlView.bounds)
        let d: CGFloat = usePentagonThumb ? 12 : 11
        let usableW = max(1, track.width - d)
        let frac = max(0.0, min(1.0, (point.x - (track.minX + d * 0.5)) / usableW))
        let newVal = minValue + Double(frac) * (maxValue - minValue)
        doubleValue = newVal
        controlView.needsDisplay = true
        if isContinuous, let action = action {
            NSApp.sendAction(action, to: target, from: controlView)
        }
    }
}

public final class VisionSlider: NSSlider {
    public override class var cellClass: AnyClass? {
        get { VisionSliderCell.self }
        set {}
    }

    public var defaultDoubleValue: Double?
    public var onDoubleClickReset: ((Double) -> Void)?
    public var onDragEnded: (() -> Void)?
    public private(set) var isTrackingDrag: Bool = false

    public var accentColor: NSColor = .systemCyan {
        didSet {
            (cell as? VisionSliderCell)?.accentColor = accentColor
            needsDisplay = true
        }
    }

    public var trackGradientColors: [NSColor]? {
        didSet {
            (cell as? VisionSliderCell)?.gradientColors = trackGradientColors
            needsDisplay = true
        }
    }

    public var usePentagonThumb: Bool = false {
        didSet {
            (cell as? VisionSliderCell)?.usePentagonThumb = usePentagonThumb
            needsDisplay = true
        }
    }

    public var isBipolar: Bool = false {
        didSet {
            (cell as? VisionSliderCell)?.isBipolar = isBipolar
            needsDisplay = true
        }
    }

    public var trackHeight: CGFloat = 3.5 {
        didSet {
            (cell as? VisionSliderCell)?.trackHeight = trackHeight
            needsDisplay = true
        }
    }

    public convenience init(
        value: Double,
        minValue: Double,
        maxValue: Double,
        defaultValue: Double? = nil,
        target: AnyObject? = nil,
        action: Selector? = nil
    ) {
        self.init(frame: .zero)
        self.minValue = minValue
        self.maxValue = maxValue
        self.doubleValue = value
        self.defaultDoubleValue = defaultValue
        self.target = target
        self.action = action
        self.isContinuous = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupCell()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupCell()
    }

    private func setupCell() {
        if !(cell is VisionSliderCell) {
            let custom = VisionSliderCell()
            custom.minValue = minValue
            custom.maxValue = maxValue
            custom.doubleValue = doubleValue
            custom.isContinuous = isContinuous
            custom.target = target
            custom.action = action
            self.cell = custom
        }
        if let c = cell as? VisionSliderCell {
            c.accentColor = accentColor
            c.gradientColors = trackGradientColors
            c.usePentagonThumb = usePentagonThumb
            c.isBipolar = isBipolar
            c.trackHeight = trackHeight
        }
        focusRingType = .none
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: 18)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.clickCount == 2, let def = defaultDoubleValue {
            let clamped = min(maxValue, max(minValue, def))
            self.doubleValue = clamped
            if let action = self.action {
                NSApp.sendAction(action, to: target, from: self)
            }
            onDoubleClickReset?(clamped)
            needsDisplay = true
            return
        }
        isTrackingDrag = true
        super.mouseDown(with: event)
        isTrackingDrag = false
        onDragEnded?()
    }
}
