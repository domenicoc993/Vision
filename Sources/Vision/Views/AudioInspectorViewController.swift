import AppKit
import CoreMedia

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class CenteredNumberFieldCell: NSTextFieldCell {
    private func verticallyCenteredRect(for rect: NSRect) -> NSRect {
        let contentSize = cellSize(forBounds: rect)
        let dy = max(0, (rect.height - contentSize.height) * 0.5)
        return NSRect(x: rect.origin.x, y: rect.origin.y + dy, width: rect.width, height: contentSize.height)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        verticallyCenteredRect(for: super.drawingRect(forBounds: rect))
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: verticallyCenteredRect(for: rect), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: verticallyCenteredRect(for: rect), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}

/// Campo numerico compatto stile Resolve: trascinamento orizzontale (scrub), clic per digitare, doppio clic per ripristinare.
private final class InspectorNumberField: NSTextField, NSTextFieldDelegate {
    var value: Double = 0.0 {
        didSet { updateFormattedText() }
    }
    var minValue: Double = -.greatestFiniteMagnitude
    var maxValue: Double = .greatestFiniteMagnitude
    var defaultValue: Double = 0.0
    var stepPerPixel: Double = 0.01
    var formatString: String = "%.2f"
    var suffix: String = ""
    var isAccentWhenModified: Bool = true
    var epsilon: Double = 0.005

    var onValueChanged: ((Double) -> Void)?
    var onEditEnded: ((Double) -> Void)?

    private var dragStartX: CGFloat = 0
    private var dragStartValue: Double = 0
    private var isDragging = false
    private var didMoveDuringDrag = false

    convenience init(
        value: Double,
        min: Double,
        max: Double,
        defaultValue: Double,
        stepPerPixel: Double,
        format: String,
        suffix: String = ""
    ) {
        self.init(frame: .zero)
        self.value = value
        self.minValue = min
        self.maxValue = max
        self.defaultValue = defaultValue
        self.stepPerPixel = stepPerPixel
        self.formatString = format
        self.suffix = suffix

        self.cell = CenteredNumberFieldCell()
        self.isEditable = false
        self.isSelectable = false
        self.isBezeled = false
        self.drawsBackground = true
        self.backgroundColor = NSColor(calibratedWhite: 0.16, alpha: 1.0)
        self.wantsLayer = true
        self.layer?.cornerRadius = 4
        self.layer?.borderWidth = 0.75
        self.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        self.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        self.alignment = .center
        self.focusRingType = .none
        self.delegate = self
        updateFormattedText()
    }

    var isScrubbing: Bool { isDragging }

    func updateFormattedText() {
        guard currentEditor() == nil else { return }
        stringValue = String(format: formatString, value) + suffix
        if isAccentWhenModified && abs(value - defaultValue) > epsilon {
            textColor = .systemCyan
        } else {
            textColor = NSColor(calibratedWhite: 0.90, alpha: 1.0)
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 62, height: 20)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.clickCount == 2 {
            value = min(maxValue, max(minValue, defaultValue))
            onValueChanged?(value)
            onEditEnded?(value)
            return
        }
        dragStartX = event.locationInWindow.x
        dragStartValue = value
        isDragging = true
        didMoveDuringDrag = false

        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseDragged {
                let dx = next.locationInWindow.x - dragStartX
                if abs(dx) > 1.5 { didMoveDuringDrag = true }
                if didMoveDuringDrag {
                    let fineScale: Double = next.modifierFlags.contains(.option) ? 0.2 : (next.modifierFlags.contains(.shift) ? 4.0 : 1.0)
                    let nextVal = min(maxValue, max(minValue, dragStartValue + Double(dx) * stepPerPixel * fineScale))
                    if abs(nextVal - value) > 0.0001 {
                        value = nextVal
                        onValueChanged?(value)
                    }
                }
            } else {
                break
            }
        }
        isDragging = false
        if didMoveDuringDrag {
            onEditEnded?(value)
        } else {
            // Single click enters direct keyboard edit mode
            isEditable = true
            isSelectable = true
            stringValue = String(format: formatString, value)
            window?.makeFirstResponder(self)
            currentEditor()?.selectAll(nil)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        let cleaned = stringValue
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "×", with: "")
            .replacingOccurrences(of: "px", with: "")
            .replacingOccurrences(of: "°", with: "")
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(cleaned), parsed.isFinite {
            let clamped = min(maxValue, max(minValue, parsed))
            value = clamped
            onValueChanged?(clamped)
            onEditEnded?(clamped)
        } else {
            updateFormattedText()
        }
        isEditable = false
        isSelectable = false
    }
}

/// Pannello laterale stile DaVinci Resolve Inspector per Colore (ACEScct Exposure / WB Linear + Resolve .drx) e Audio (Volume / Fade).
public final class AudioInspectorViewController: NSViewController, NSTextFieldDelegate {
    public enum WorkspaceMode {
        case montaggio
        case colore
    }

    private enum InspectorTab {
        case video
        case color
        case audio
    }

    public private(set) var workspaceMode: WorkspaceMode = .montaggio

    public var timelineModel: TimelineModel? {
        didSet { refreshFromModel() }
    }
    public var currentPlayheadProvider: (() -> CMTime)?
    public var onLivePreviewChanged: (() -> Void)?
    public var onLiveColorPreviewChanged: (([UUID]) -> Void)?
    public var onLiveTransformPreviewChanged: (([UUID], TimelineResolutionSlot) -> Void)?
    public var onCommittedEdit: ((String) -> Void)?
    public var onCommittedColorEdit: ((String) -> Void)?
    public var onCommittedTransformEdit: ((String) -> Void)?
    public var onLiveStabilizationPreviewChanged: (([UUID]) -> Void)?
    public var onCommittedStabilizationEdit: ((String) -> Void)?
    public var onHybridEditingSlotChanged: ((TimelineResolutionSlot) -> Void)?
    public var onVoiceIsolationChanged: (([UUID], Bool) -> Void)?
    public var onCloseRequested: (() -> Void)?

    private var activeTab: InspectorTab = .video
    private var lastAutoTabSelectionKey: String = ""
    private let videoTabBtn = FlatButton(title: "Video")
    private let colorTabBtn = FlatButton(title: "Colore")
    private let audioTabBtn = FlatButton(title: "Audio")
    private let clipNameLabel = NSTextField(labelWithString: "Nessuna clip selezionata")
    private let clipInfoLabel = NSTextField(labelWithString: "")

    // Audio controls
    private let volumeValueLabel = NSTextField(labelWithString: "0.0 dB")
    private let volumeSlider = VisionSlider(value: 0.0, minValue: -60.0, maxValue: 12.0, defaultValue: 0.0)
    private let muteButton = FlatButton(title: "Muta")
    private let resetVolumeButton = FlatButton(title: "")

    // Voice Isolation (AI) controls
    private let viToggleButton = FlatButton(title: "OFF")
    private let viResetButton = FlatButton(title: "")
    private let viEngineDropdown = VisionDropdownButton()
    private let viIntensityValueLabel = NSTextField(labelWithString: "85%")
    private let viIntensitySlider = VisionSlider(value: 85.0, minValue: 0.0, maxValue: 100.0, defaultValue: 85.0)
    private let viStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let viProgressBar = NSProgressIndicator()
    private let viActionButton = FlatButton(title: "Scarica AI Studio (2.3 MB)")

    private let fadeInValueLabel = NSTextField(labelWithString: "0.00 s")
    private let fadeInSlider = VisionSlider(value: 0.0, minValue: 0.0, maxValue: 5.0, defaultValue: 0.0)
    private let resetFadeInButton = FlatButton(title: "")

    private let fadeOutValueLabel = NSTextField(labelWithString: "0.00 s")
    private let fadeOutSlider = VisionSlider(value: 0.0, minValue: 0.0, maxValue: 5.0, defaultValue: 0.0)
    private let resetFadeOutButton = FlatButton(title: "")

    private let preset02Btn = FlatButton(title: "Fade 0.2s")
    private let preset05Btn = FlatButton(title: "Fade 0.5s")
    private let preset10Btn = FlatButton(title: "Fade 1.0s")
    private let resetAllBtn = FlatButton(title: "Reset Audio")

    // Video Color controls (ACEScct Offset + soft Shadows/Highlights CDL + Linear AP1 WB)
    private var isColorShiftMode: Bool = false
    private var shiftBaseGrades: [UUID: ClipColorGrade] = [:]
    private let colorModeAbsBtn = FlatButton(title: "Assoluto")
    private let colorModeShiftBtn = FlatButton(title: "Δ Shift")
    private let exposureValueLabel = NSTextField(labelWithString: "+0.00 EV (+0.000)")
    private let exposureSlider = VisionSlider(value: 0.0, minValue: -0.20, maxValue: 0.20, defaultValue: 0.0)
    private let resetExposureButton = FlatButton(title: "")
    private let shadowsValueLabel = NSTextField(labelWithString: "0")
    private let shadowsSlider = VisionSlider(value: 0.0, minValue: -100.0, maxValue: 100.0, defaultValue: 0.0)
    private let highlightsValueLabel = NSTextField(labelWithString: "0")
    private let highlightsSlider = VisionSlider(value: 0.0, minValue: -100.0, maxValue: 100.0, defaultValue: 0.0)

    // Compact Auto-Color & Reference Room Match controls
    private let autoColorBtn = FlatButton(title: "Auto-Color")
    private let setMatchRefBtn = FlatButton(title: "Rif.")
    private let applyMatchBtn = FlatButton(title: "Match")
    private let autoColorIntensitySlider = VisionSlider(value: 0.60, minValue: 0.10, maxValue: 1.0, defaultValue: 0.60)
    private let autoColorIntensityLabel = NSTextField(labelWithString: "60%")
    private let autoColorStatusLabel = NSTextField(labelWithString: "")
    private var matchReferenceClip: TimelineClip? = nil
    private var autoColorTask: Task<Void, Never>? = nil

    private let wbTempValueLabel = NSTextField(labelWithString: "0")
    private let wbTempSlider = VisionSlider(value: 0.0, minValue: -250.0, maxValue: 250.0, defaultValue: 0.0)
    private let wbTintValueLabel = NSTextField(labelWithString: "0")
    private let wbTintSlider = VisionSlider(value: 0.0, minValue: -250.0, maxValue: 250.0, defaultValue: 0.0)
    private let resetWBAllButton = FlatButton(title: "")
    private let wbSlopeReadoutLabel = NSTextField(labelWithString: "Linear AP1 Slope: 1.00 • 1.00 • 1.00")
    private let autoWBSatBoostBtn = FlatButton(title: "")

    private let hsvSatValueLabel = NSTextField(labelWithString: "1.00×")
    private let hsvSatSlider = VisionSlider(value: 1.0, minValue: 0.0, maxValue: 3.5, defaultValue: 1.0)
    private let resetHSVSatButton = FlatButton(title: "")

    private let conLumValueLabel = NSTextField(labelWithString: "1.00×")
    private let conLumSlider = VisionSlider(value: 1.0, minValue: 0.50, maxValue: 1.75, defaultValue: 1.0)
    private let resetConLumButton = FlatButton(title: "")

    private let conNormValueLabel = NSTextField(labelWithString: "1.00×")
    private let conNormSlider = VisionSlider(value: 1.0, minValue: 0.50, maxValue: 1.75, defaultValue: 1.0)
    private let resetConNormButton = FlatButton(title: "")

    // Propagation Copy / Paste controls & Color Memories (Opt+1..6 save, Cmd+1..6 paste)
    private let copyAllColorBtn = FlatButton(title: "Copia Tutto")
    private let copySubsetColorBtn = FlatButton(title: "Copia ▾")
    private let pasteColorBtn = FlatButton(title: "Incolla")
    private let memoryButtons: [FlatButton] = (1...6).map { FlatButton(title: "\($0)") }
    private let resetColorBtn = FlatButton(title: "Reset Colore")

    // Vectorscope Card (fixed at bottom in Colore workspace)
    private let vectorscopeCard = NSView()
    private let vectorscopeView = VectorscopeView()
    private let vectorscopeToggleBtn = FlatButton(title: "Nascondi")
    private let vectorscopeZoomBtn = FlatButton(title: "2×")
    private var vectorscopeHeightConstraint: NSLayoutConstraint?
    private var vectorscopeCardHeightConstraint: NSLayoutConstraint?
    private var contentBottomToScopeConstraint: NSLayoutConstraint?
    private var contentBottomToRootConstraint: NSLayoutConstraint?

    // Resolve Automation controls & DRX Validator
    private let resolveColorEnableCheck = NSButton(checkboxWithTitle: "Applica Gruppo + .drx in Resolve", target: nil, action: nil)
    private let resolveGroupField = NSTextField(string: "Lumix - VLog")
    private let resolveDRXLabel = NSTextField(labelWithString: "Nessun .drx selezionato")
    private let resolveDRXValidationBadge = NSTextField(labelWithString: "")
    private let resolveDRXValidationDetails = NSTextField(wrappingLabelWithString: "")
    private let resolveChooseDRXBtn = FlatButton(title: "Scegli .drx...")
    private let resolveClearDRXBtn = FlatButton(title: "✕")

    // Video Transform & Scaling controls (Minimal Resolve style + Hybrid R1/R2)
    private let videoControlsStack = NSStackView()
    private let hybridSlotCard = NSView()
    private let videoSlotR1Btn = FlatButton(title: "R1")
    private let videoSlotR2Btn = FlatButton(title: "R2")
    private let videoCopyCrossSlotBtn = FlatButton(title: "Copia R1 → R2")

    // Segment-wise Orientation (shared across R1 and R2, decoupled from fine Rotation & Media Pool orientation)
    private let orientTitleLabel = NSTextField(labelWithString: "ORIENTAMENTO (R1 + R2)")
    private let orientationBtns: [FlatButton] = [
        FlatButton(title: "0°"),
        FlatButton(title: "90°"),
        FlatButton(title: "180°"),
        FlatButton(title: "270°")
    ]
    private let scalingDropdown = VisionDropdownButton()
    private let resetScalingBtn = FlatButton(title: "")

    private var isTransformSectionExpanded: Bool = true
    private var transformBodyView: NSView?
    private let transformToggleBtn = FlatButton(title: "")
    private let resetTransformAllBtn = FlatButton(title: "")

    private let zoomXField = InspectorNumberField(value: 1.0, min: 0.10, max: 5.0, defaultValue: 1.0, stepPerPixel: 0.01, format: "%.2f", suffix: "×")
    private let zoomYField = InspectorNumberField(value: 1.0, min: 0.10, max: 5.0, defaultValue: 1.0, stepPerPixel: 0.01, format: "%.2f", suffix: "×")
    private let zoomLinkBtn = FlatButton(title: "")

    private let posXField = InspectorNumberField(value: 0.0, min: -2000.0, max: 2000.0, defaultValue: 0.0, stepPerPixel: 2.0, format: "%.0f", suffix: " px")
    private let posYField = InspectorNumberField(value: 0.0, min: -2000.0, max: 2000.0, defaultValue: 0.0, stepPerPixel: 2.0, format: "%.0f", suffix: " px")

    private let rotField = InspectorNumberField(value: 0.0, min: -180.0, max: 180.0, defaultValue: 0.0, stepPerPixel: 0.5, format: "%.1f", suffix: "°")

    private let anchorXField = InspectorNumberField(value: 0.0, min: -1000.0, max: 1000.0, defaultValue: 0.0, stepPerPixel: 1.5, format: "%.0f", suffix: " px")
    private let anchorYField = InspectorNumberField(value: 0.0, min: -1000.0, max: 1000.0, defaultValue: 0.0, stepPerPixel: 1.5, format: "%.0f", suffix: " px")

    private let flipHBtn = FlatButton(title: "Flip H")
    private let flipVBtn = FlatButton(title: "Flip V")

    private var isCropSectionExpanded: Bool = true
    private var cropBodyView: NSView?
    private let cropToggleBtn = FlatButton(title: "")
    private let resetCropAllBtn = FlatButton(title: "")

    private let cropLeftField = InspectorNumberField(value: 0.0, min: 0.0, max: 49.5, defaultValue: 0.0, stepPerPixel: 0.25, format: "%.1f", suffix: "%")
    private let cropRightField = InspectorNumberField(value: 0.0, min: 0.0, max: 49.5, defaultValue: 0.0, stepPerPixel: 0.25, format: "%.1f", suffix: "%")
    private let cropTopField = InspectorNumberField(value: 0.0, min: 0.0, max: 49.5, defaultValue: 0.0, stepPerPixel: 0.25, format: "%.1f", suffix: "%")
    private let cropBottomField = InspectorNumberField(value: 0.0, min: 0.0, max: 49.5, defaultValue: 0.0, stepPerPixel: 0.25, format: "%.1f", suffix: "%")

    private let copyTransformBtn = FlatButton(title: "Copia")
    private let pasteTransformBtn = FlatButton(title: "Incolla")
    private let resetVideoTransformBtn = FlatButton(title: "Reset Video")

    // Video Stabilization controls (4 Lucide icon mode blocks)
    private let stabToggleBtn = FlatButton(title: "OFF")
    private let stabResetBtn = FlatButton(title: "")
    private var stabModeButtons: [VideoStabilizationMode: FlatButton] = [:]
    private let stabCameraLockBtn = FlatButton(title: "Camera Lock")
    private let stabZoomBtn = FlatButton(title: "Zoom Auto-Crop")

    private let stabCropRatioValueLabel = NSTextField(labelWithString: "0.85")
    private let stabCropRatioSlider = VisionSlider(value: 0.85, minValue: 0.50, maxValue: 0.98, defaultValue: 0.85)
    private let stabResetCropRatioBtn = FlatButton(title: "")

    private let stabSmoothValueLabel = NSTextField(labelWithString: "0.50")
    private let stabSmoothSlider = VisionSlider(value: 0.50, minValue: 0.0, maxValue: 1.0, defaultValue: 0.50)
    private let stabResetSmoothBtn = FlatButton(title: "")

    private let stabStrengthValueLabel = NSTextField(labelWithString: "0.85")
    private let stabStrengthSlider = VisionSlider(value: 0.85, minValue: 0.0, maxValue: 1.0, defaultValue: 0.85)
    private let stabResetStrengthBtn = FlatButton(title: "")

    private let stabRollingShutterValueLabel = NSTextField(labelWithString: "50%")
    private let stabRollingShutterSlider = VisionSlider(value: 0.50, minValue: 0.0, maxValue: 1.0, defaultValue: 0.50)
    private let stabResetRollingShutterBtn = FlatButton(title: "")
    private var stabRollingShutterRow: NSView?

    private let stabAnalyzeBtn = FlatButton(title: "Analizza Stabilizzazione")
    private let stabPreAnalyzeBtn = FlatButton(title: "Pre-Analizza (OFF)")
    private let stabProgressBar = NSProgressIndicator()
    private let stabStatusLabel = NSTextField(wrappingLabelWithString: "")

    // Perspective & Auto-Level controls (batch-capable)
    private let perspectivePitchSlider = VisionSlider(value: 0.0, minValue: -15.0, maxValue: 15.0, defaultValue: 0.0)
    private let perspectivePitchLabel = NSTextField(labelWithString: "0.0°")
    private let perspectiveYawSlider = VisionSlider(value: 0.0, minValue: -15.0, maxValue: 15.0, defaultValue: 0.0)
    private let perspectiveYawLabel = NSTextField(labelWithString: "0.0°")
    private let perspectiveAutoZoomCheck = NSButton(checkboxWithTitle: "Auto-Zoom bordi", target: nil, action: nil)
    private let perspectiveAutoBtn = FlatButton(title: "Auto")
    private let perspectiveResetBtn = FlatButton(title: "")
    private let perspectiveStatusLabel = NSTextField(labelWithString: "")
    private var perspectiveAutoTask: Task<Void, Never>? = nil

    // Dynamic Zoom controls (batch-capable)
    private let dynamicZoomToggleBtn = FlatButton(title: "OFF")
    private let dynamicZoomScaleSlider = VisionSlider(value: 1.08, minValue: 0.75, maxValue: 1.45, defaultValue: 1.08)
    private let dynamicZoomScaleLabel = NSTextField(labelWithString: "+8%")
    private let dynamicZoomSpeedSlider = VisionSlider(value: 1.0, minValue: 0.25, maxValue: 2.0, defaultValue: 1.0)
    private let dynamicZoomSpeedLabel = NSTextField(labelWithString: "1.00×")
    private let dynamicZoomEasePopUp = VisionDropdownButton()
    private let dynamicZoomResetBtn = FlatButton(title: "")

    private let contentScroll = NSScrollView()
    private let controlsStack = NSStackView()
    private let colorControlsStack = NSStackView()
    private let resolveConfigCard = NSView()
    private let emptyHintLabel = NSTextField(wrappingLabelWithString: "")

    private var activeTargetClipIds: [UUID] = []
    private var activeTargetVideoClipIds: [UUID] = []
    private var isRefreshingUI = false
    private var colorClipboardObserver: Any?
    private var colorMemoryObserver: Any?
    private var scopeVisibilityObserver: Any?
    private var transformClipboardObserver: Any?
    private var voiceIsolationObserver: Any?
    private var videoStabilizationObserver: Any?

    deinit {
        if let obs = colorClipboardObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = colorMemoryObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = scopeVisibilityObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = transformClipboardObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = voiceIsolationObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = videoStabilizationObserver { NotificationCenter.default.removeObserver(obs) }
        LUTEngine.shared.endTemporaryWBSatBoost()
    }

    public override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1.0).cgColor

        let leftDivider = NSView()
        leftDivider.translatesAutoresizingMaskIntoConstraints = false
        leftDivider.wantsLayer = true
        leftDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        root.addSubview(leftDivider)

        clipNameLabel.translatesAutoresizingMaskIntoConstraints = false
        clipNameLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        clipNameLabel.textColor = .systemCyan
        clipNameLabel.lineBreakMode = .byTruncatingMiddle
        root.addSubview(clipNameLabel)

        clipInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        clipInfoLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        clipInfoLabel.textColor = NSColor(calibratedWhite: 0.60, alpha: 1.0)
        clipInfoLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(clipInfoLabel)

        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.orientation = .vertical
        controlsStack.alignment = .leading
        controlsStack.spacing = 10

        colorControlsStack.translatesAutoresizingMaskIntoConstraints = false
        colorControlsStack.orientation = .vertical
        colorControlsStack.alignment = .leading
        colorControlsStack.spacing = 8

        videoControlsStack.translatesAutoresizingMaskIntoConstraints = false
        videoControlsStack.orientation = .vertical
        videoControlsStack.alignment = .leading
        videoControlsStack.spacing = 8

        resolveConfigCard.translatesAutoresizingMaskIntoConstraints = false
        resolveConfigCard.wantsLayer = true
        resolveConfigCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderWidth = 1.0
        resolveConfigCard.layer?.cornerRadius = 6

        // Tab switcher pill (filtered by workspaceMode: Montaggio = Video|Audio, Colore = Video|Colore)
        let tabBar = NSStackView(views: [videoTabBtn, colorTabBtn, audioTabBtn])
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.orientation = .horizontal
        tabBar.distribution = .fillEqually
        tabBar.spacing = 6
        videoTabBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        colorTabBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        audioTabBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        videoTabBtn.target = self
        videoTabBtn.action = #selector(onVideoTabClicked)
        colorTabBtn.target = self
        colorTabBtn.action = #selector(onColorTabClicked)
        audioTabBtn.target = self
        audioTabBtn.action = #selector(onAudioTabClicked)
        root.addSubview(tabBar)

        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.drawsBackground = false
        contentScroll.hasVerticalScroller = true
        contentScroll.autohidesScrollers = true
        contentScroll.borderType = .noBorder
        root.addSubview(contentScroll)

        let docView = FlippedDocumentView()
        docView.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.documentView = docView

        // Vectorscope pinned fixed at the bottom of the inspector in Colore mode
        vectorscopeCard.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeCard.wantsLayer = true
        vectorscopeCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderWidth = 1.0
        vectorscopeCard.layer?.cornerRadius = 6
        root.addSubview(vectorscopeCard)

        docView.addSubview(controlsStack)
        docView.addSubview(colorControlsStack)
        docView.addSubview(videoControlsStack)
        docView.addSubview(emptyHintLabel)
        docView.addSubview(resolveConfigCard)

        setupVectorscopeCard()
        setupControls()
        setupColorControls()
        setupVideoControls()
        setupResolveConfigCard()

        colorClipboardObserver = NotificationCenter.default.addObserver(
            forName: ColorGradeClipboard.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updatePropagationButtons()
        }
        colorMemoryObserver = NotificationCenter.default.addObserver(
            forName: ColorGradeMemoryBank.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updatePropagationButtons()
        }
        scopeVisibilityObserver = NotificationCenter.default.addObserver(
            forName: VectorscopeEngine.visibilityChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshVectorscopeCardLayout()
        }
        transformClipboardObserver = NotificationCenter.default.addObserver(
            forName: VideoTransformClipboard.changedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateTransformClipboardButtons()
        }
        voiceIsolationObserver = NotificationCenter.default.addObserver(
            forName: .visionVoiceIsolationStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let modelDownloaded = (note.userInfo?["modelDownloaded"] as? Bool) ?? false
            if modelDownloaded, let model = self.timelineModel {
                let audioClips = model.resolvedInspectorAudioClips(playhead: self.currentPlayheadProvider?())
                for clip in audioClips where clip.voiceIsolation.isActive && clip.voiceIsolation.engine == .deepFilterNet3 {
                    VoiceIsolationEngine.shared.ensureProcessed(for: clip)
                }
            }
            self.refreshVoiceIsolationStatusUI()
        }
        videoStabilizationObserver = NotificationCenter.default.addObserver(
            forName: .visionVideoStabilizationStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshStabilizationStatusUI()
        }

        emptyHintLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        emptyHintLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        emptyHintLabel.isHidden = true

        let bottomToScope = contentScroll.bottomAnchor.constraint(equalTo: vectorscopeCard.topAnchor, constant: -8)
        let bottomToRoot = contentScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        self.contentBottomToScopeConstraint = bottomToScope
        self.contentBottomToRootConstraint = bottomToRoot

        let scopeCardH = vectorscopeCard.heightAnchor.constraint(equalToConstant: 236)
        self.vectorscopeCardHeightConstraint = scopeCardH

        NSLayoutConstraint.activate([
            leftDivider.topAnchor.constraint(equalTo: root.topAnchor),
            leftDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            leftDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leftDivider.widthAnchor.constraint(equalToConstant: 1),

            tabBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            tabBar.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 10),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            tabBar.heightAnchor.constraint(equalToConstant: 24),

            clipNameLabel.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 8),
            clipNameLabel.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 10),
            clipNameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

            clipInfoLabel.topAnchor.constraint(equalTo: clipNameLabel.bottomAnchor, constant: 1),
            clipInfoLabel.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 10),
            clipInfoLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),

            contentScroll.topAnchor.constraint(equalTo: clipInfoLabel.bottomAnchor, constant: 8),
            contentScroll.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            vectorscopeCard.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 10),
            vectorscopeCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            vectorscopeCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),

            docView.leadingAnchor.constraint(equalTo: contentScroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: contentScroll.contentView.trailingAnchor),
            docView.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),

            controlsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            controlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            controlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),

            videoControlsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            videoControlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            videoControlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),

            colorControlsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            colorControlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            colorControlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),

            emptyHintLabel.topAnchor.constraint(equalTo: docView.topAnchor, constant: 10),
            emptyHintLabel.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            emptyHintLabel.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),
            docView.bottomAnchor.constraint(greaterThanOrEqualTo: controlsStack.bottomAnchor, constant: 12),
            docView.bottomAnchor.constraint(greaterThanOrEqualTo: videoControlsStack.bottomAnchor, constant: 12),

            resolveConfigCard.topAnchor.constraint(greaterThanOrEqualTo: colorControlsStack.bottomAnchor, constant: 10),
            resolveConfigCard.topAnchor.constraint(greaterThanOrEqualTo: emptyHintLabel.bottomAnchor, constant: 10),
            resolveConfigCard.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            resolveConfigCard.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),
            resolveConfigCard.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -12)
        ])

        applyWorkspaceModeLayout()
        updatePropagationButtons()
        updateTransformClipboardButtons()
        self.view = root
        refreshFromModel()
    }

    public func setWorkspaceMode(_ mode: WorkspaceMode) {
        workspaceMode = mode
        if mode == .colore {
            if !VectorscopeEngine.shared.isVisible {
                VectorscopeEngine.shared.isVisible = true
            }
            if activeTab == .audio { activeTab = .color }
        } else {
            if activeTab == .color { activeTab = .video }
        }
        guard isViewLoaded else { return }
        applyWorkspaceModeLayout()
        refreshFromModel()
    }

    private func applyWorkspaceModeLayout() {
        let isColore = (workspaceMode == .colore)
        colorTabBtn.isHidden = !isColore
        audioTabBtn.isHidden = isColore
        vectorscopeCard.isHidden = !isColore
        if isColore {
            contentBottomToRootConstraint?.isActive = false
            contentBottomToScopeConstraint?.isActive = true
            vectorscopeCardHeightConstraint?.isActive = true
            vectorscopeToggleBtn.isHidden = true
            vectorscopeView.isHidden = false
            vectorscopeHeightConstraint?.constant = 198
            vectorscopeZoomBtn.isHidden = false
            vectorscopeZoomBtn.isAccentActive = VectorscopeEngine.shared.zoom2x
        } else {
            contentBottomToScopeConstraint?.isActive = false
            vectorscopeCardHeightConstraint?.isActive = false
            contentBottomToRootConstraint?.isActive = true
        }
        updateTabButtonsUI()
    }

    private func styleResetIconButton(_ btn: FlatButton, toolTip: String) {
        btn.title = ""
        btn.image = Lucide.template(.rotateCcw, size: 11.5)
        btn.imagePosition = .imageOnly
        btn.isBoxless = true
        btn.activeTintColor = .systemCyan
        btn.toolTip = toolTip
    }

    private func setupControls() {
        // Volume card
        let volCard = makeSectionCard(
            title: "VOLUME CLIP",
            valueLabel: volumeValueLabel,
            slider: volumeSlider,
            resetButton: resetVolumeButton,
            extraButton: muteButton
        )
        volumeSlider.isContinuous = true
        volumeSlider.target = self
        volumeSlider.action = #selector(onVolumeSliderChanged(_:))
        resetVolumeButton.toolTip = "Ripristina 0.0 dB"
        resetVolumeButton.target = self
        resetVolumeButton.action = #selector(onResetVolumeClicked)
        muteButton.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        muteButton.toolTip = "Silenzia clip (−100 dB)"
        muteButton.target = self
        muteButton.action = #selector(onMuteClicked)

        // Fade In card
        let fiCard = makeSectionCard(
            title: "FADE IN (DISSOLVENZA IN ENTRATA)",
            valueLabel: fadeInValueLabel,
            slider: fadeInSlider,
            resetButton: resetFadeInButton
        )
        fadeInSlider.isContinuous = true
        fadeInSlider.target = self
        fadeInSlider.action = #selector(onFadeInSliderChanged(_:))
        resetFadeInButton.toolTip = "Azzera Fade In"
        resetFadeInButton.target = self
        resetFadeInButton.action = #selector(onResetFadeInClicked)

        // Fade Out card
        let foCard = makeSectionCard(
            title: "FADE OUT (DISSOLVENZA IN USCITA)",
            valueLabel: fadeOutValueLabel,
            slider: fadeOutSlider,
            resetButton: resetFadeOutButton
        )
        fadeOutSlider.isContinuous = true
        fadeOutSlider.target = self
        fadeOutSlider.action = #selector(onFadeOutSliderChanged(_:))
        resetFadeOutButton.toolTip = "Azzera Fade Out"
        resetFadeOutButton.target = self
        resetFadeOutButton.action = #selector(onResetFadeOutClicked)

        // Presets row
        let presetsRow = NSStackView(views: [preset02Btn, preset05Btn, preset10Btn])
        presetsRow.orientation = .horizontal
        presetsRow.distribution = .fillEqually
        presetsRow.spacing = 6
        presetsRow.translatesAutoresizingMaskIntoConstraints = false

        for (btn, dur) in [(preset02Btn, 0.2), (preset05Btn, 0.5), (preset10Btn, 1.0)] {
            btn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            btn.tag = Int((dur * 100).rounded())
            btn.target = self
            btn.action = #selector(onSymmetricFadePresetClicked(_:))
        }

        resetAllBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        resetAllBtn.target = self
        resetAllBtn.action = #selector(onResetAllClicked)
        resetAllBtn.translatesAutoresizingMaskIntoConstraints = false

        let viCard = makeVoiceIsolationCard()

        controlsStack.addArrangedSubview(volCard)
        controlsStack.addArrangedSubview(viCard)
        controlsStack.addArrangedSubview(resetAllBtn)

        volCard.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        viCard.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        resetAllBtn.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        resetAllBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func makeVoiceIsolationCard() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: "ISOLAMENTO VOCALE AI")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center
        card.addSubview(titleLbl)

        viToggleButton.translatesAutoresizingMaskIntoConstraints = false
        viToggleButton.title = ""
        viToggleButton.image = Lucide.template(.power, size: 12)
        viToggleButton.imagePosition = .imageOnly
        viToggleButton.isBoxless = true
        viToggleButton.activeTintColor = .systemRed
        viToggleButton.toolTip = "Attiva/Disattiva isolamento vocale AI sulle clip selezionate"
        viToggleButton.target = self
        viToggleButton.action = #selector(onVoiceIsolationToggleClicked)
        card.addSubview(viToggleButton)

        viResetButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(viResetButton, toolTip: "Ripristina e disattiva isolamento vocale")
        viResetButton.target = self
        viResetButton.action = #selector(onVoiceIsolationResetClicked)
        card.addSubview(viResetButton)

        let engineLbl = NSTextField(labelWithString: "Motore")
        engineLbl.translatesAutoresizingMaskIntoConstraints = false
        engineLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        engineLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        card.addSubview(engineLbl)

        viEngineDropdown.translatesAutoresizingMaskIntoConstraints = false
        for mode in VoiceIsolationEngineMode.allCases {
            viEngineDropdown.addItem(withTitle: mode.displayName)
        }
        viEngineDropdown.onSelectionChanged = { [weak self] idx, _ in
            self?.onVoiceIsolationEngineSelected(index: idx)
        }
        card.addSubview(viEngineDropdown)

        let intLbl = NSTextField(labelWithString: "Intensità")
        intLbl.translatesAutoresizingMaskIntoConstraints = false
        intLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        intLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        card.addSubview(intLbl)

        viIntensityValueLabel.translatesAutoresizingMaskIntoConstraints = false
        viIntensityValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        viIntensityValueLabel.textColor = .white
        viIntensityValueLabel.alignment = .right
        card.addSubview(viIntensityValueLabel)

        viIntensitySlider.translatesAutoresizingMaskIntoConstraints = false
        viIntensitySlider.controlSize = .small
        viIntensitySlider.isContinuous = true
        viIntensitySlider.target = self
        viIntensitySlider.action = #selector(onVoiceIsolationIntensityChanged(_:))
        viIntensitySlider.onDoubleClickReset = { [weak self] defaultVal in
            guard let self = self, let model = self.timelineModel, !self.activeTargetClipIds.isEmpty else { return }
            let pct = max(0.0, min(100.0, defaultVal))
            let intensity = pct / 100.0
            if model.setVoiceIsolation(clipIds: self.activeTargetClipIds, intensity: intensity) {
                self.refreshFromModel()
                self.onVoiceIsolationChanged?(self.activeTargetClipIds, false)
                self.onCommittedEdit?("Ripristina Intensità Isolamento Vocale")
            }
        }
        card.addSubview(viIntensitySlider)

        viStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        viStatusLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        viStatusLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        viStatusLabel.maximumNumberOfLines = 2

        viProgressBar.translatesAutoresizingMaskIntoConstraints = false
        viProgressBar.style = .bar
        viProgressBar.isIndeterminate = false
        viProgressBar.minValue = 0.0
        viProgressBar.maxValue = 1.0
        viProgressBar.controlSize = .small
        viProgressBar.isHidden = true

        viActionButton.translatesAutoresizingMaskIntoConstraints = false
        viActionButton.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        viActionButton.target = self
        viActionButton.action = #selector(onVoiceIsolationActionClicked)
        viActionButton.isHidden = true

        let footerStack = NSStackView(views: [viStatusLabel, viProgressBar, viActionButton])
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = 5
        card.addSubview(footerStack)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: viToggleButton.leadingAnchor, constant: -4),

            viResetButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            viResetButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            viResetButton.widthAnchor.constraint(equalToConstant: 22),
            viResetButton.heightAnchor.constraint(equalToConstant: 18),

            viToggleButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            viToggleButton.trailingAnchor.constraint(equalTo: viResetButton.leadingAnchor, constant: -4),
            viToggleButton.widthAnchor.constraint(equalToConstant: 20),
            viToggleButton.heightAnchor.constraint(equalToConstant: 18),

            engineLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 10),
            engineLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            engineLbl.widthAnchor.constraint(equalToConstant: 50),

            viEngineDropdown.centerYAnchor.constraint(equalTo: engineLbl.centerYAnchor),
            viEngineDropdown.leadingAnchor.constraint(equalTo: engineLbl.trailingAnchor, constant: 6),
            viEngineDropdown.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            viEngineDropdown.heightAnchor.constraint(equalToConstant: 22),

            intLbl.topAnchor.constraint(equalTo: engineLbl.bottomAnchor, constant: 10),
            intLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),

            viIntensityValueLabel.centerYAnchor.constraint(equalTo: intLbl.centerYAnchor),
            viIntensityValueLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            viIntensitySlider.topAnchor.constraint(equalTo: intLbl.bottomAnchor, constant: 4),
            viIntensitySlider.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            viIntensitySlider.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            viIntensitySlider.heightAnchor.constraint(equalToConstant: 18),

            footerStack.topAnchor.constraint(equalTo: viIntensitySlider.bottomAnchor, constant: 7),
            footerStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            footerStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            footerStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9),

            viStatusLabel.widthAnchor.constraint(equalTo: footerStack.widthAnchor),
            viProgressBar.widthAnchor.constraint(equalTo: footerStack.widthAnchor),
            viActionButton.widthAnchor.constraint(equalTo: footerStack.widthAnchor),
            viActionButton.heightAnchor.constraint(equalToConstant: 22)
        ])

        return card
    }

    private func makeSectionCard(
        title: String,
        valueLabel: NSTextField,
        slider: VisionSlider,
        resetButton: FlatButton,
        extraButton: FlatButton? = nil
    ) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        card.addSubview(titleLbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.alignment = .right
        card.addSubview(valueLabel)

        resetButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetButton, toolTip: resetButton.toolTip ?? "Ripristina")
        card.addSubview(resetButton)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.controlSize = .small
        card.addSubview(slider)

        var constraints: [NSLayoutConstraint] = [
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),

            resetButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            resetButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            resetButton.widthAnchor.constraint(equalToConstant: 20),
            resetButton.heightAnchor.constraint(equalToConstant: 18),

            valueLabel.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -6),

            slider.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 6),
            slider.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            slider.heightAnchor.constraint(equalToConstant: 18),
            slider.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        ]

        if let extra = extraButton {
            extra.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(extra)
            constraints.append(contentsOf: [
                extra.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
                extra.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
                extra.widthAnchor.constraint(equalToConstant: 48),
                extra.heightAnchor.constraint(equalToConstant: 20),
                slider.trailingAnchor.constraint(equalTo: extra.leadingAnchor, constant: -8)
            ])
        } else {
            constraints.append(slider.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10))
        }

        NSLayoutConstraint.activate(constraints)
        return card
    }

    private func setupVectorscopeCard() {
        let titleLbl = NSTextField(labelWithString: "VETTORSCOPIO REC.709")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center

        vectorscopeZoomBtn.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeZoomBtn.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        vectorscopeZoomBtn.toolTip = "Zoom 2× al centro (punto bianco e incarnato)"
        vectorscopeZoomBtn.target = self
        vectorscopeZoomBtn.action = #selector(onVectorscopeZoomClicked)

        vectorscopeToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeToggleBtn.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        vectorscopeToggleBtn.toolTip = "Mostra/Nascondi Vettorscopio live"
        vectorscopeToggleBtn.target = self
        vectorscopeToggleBtn.action = #selector(onVectorscopeToggleClicked)

        vectorscopeView.translatesAutoresizingMaskIntoConstraints = false

        vectorscopeCard.addSubview(titleLbl)
        vectorscopeCard.addSubview(vectorscopeZoomBtn)
        vectorscopeCard.addSubview(vectorscopeToggleBtn)
        vectorscopeCard.addSubview(vectorscopeView)

        let hCons = vectorscopeView.heightAnchor.constraint(equalToConstant: 198)
        self.vectorscopeHeightConstraint = hCons

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: vectorscopeCard.topAnchor, constant: 7),
            titleLbl.centerXAnchor.constraint(equalTo: vectorscopeCard.centerXAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: vectorscopeZoomBtn.leadingAnchor, constant: -4),

            vectorscopeToggleBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            vectorscopeToggleBtn.trailingAnchor.constraint(equalTo: vectorscopeCard.trailingAnchor, constant: -8),
            vectorscopeToggleBtn.heightAnchor.constraint(equalToConstant: 18),

            vectorscopeZoomBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            vectorscopeZoomBtn.trailingAnchor.constraint(equalTo: vectorscopeCard.trailingAnchor, constant: -8),
            vectorscopeZoomBtn.widthAnchor.constraint(equalToConstant: 28),
            vectorscopeZoomBtn.heightAnchor.constraint(equalToConstant: 18),

            vectorscopeView.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 5),
            vectorscopeView.leadingAnchor.constraint(equalTo: vectorscopeCard.leadingAnchor, constant: 8),
            vectorscopeView.trailingAnchor.constraint(equalTo: vectorscopeCard.trailingAnchor, constant: -8),
            hCons,
            vectorscopeView.bottomAnchor.constraint(equalTo: vectorscopeCard.bottomAnchor, constant: -6)
        ])
    }

    private func refreshVectorscopeCardLayout() {
        if workspaceMode == .colore {
            if !VectorscopeEngine.shared.isVisible {
                VectorscopeEngine.shared.isVisible = true
            }
            vectorscopeView.isHidden = false
            vectorscopeHeightConstraint?.constant = 198
            vectorscopeZoomBtn.isHidden = false
            vectorscopeZoomBtn.isAccentActive = VectorscopeEngine.shared.zoom2x
            vectorscopeToggleBtn.isHidden = true
            return
        }
        let vis = VectorscopeEngine.shared.isVisible
        vectorscopeView.isHidden = !vis
        vectorscopeHeightConstraint?.constant = vis ? 198 : 0
        vectorscopeZoomBtn.isHidden = !vis
        vectorscopeZoomBtn.isAccentActive = VectorscopeEngine.shared.zoom2x
        vectorscopeToggleBtn.title = vis ? "Nascondi" : "Mostra"
        vectorscopeToggleBtn.isAccentActive = vis
    }

    private func setupColorControls() {
        // 1) Compact Exposure Card (Sun icon | bipolar slider | borderless reset, centered EV readout below)
        let expCard = NSView()
        expCard.translatesAutoresizingMaskIntoConstraints = false
        expCard.wantsLayer = true
        expCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        expCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        expCard.layer?.borderWidth = 1.0
        expCard.layer?.cornerRadius = 6

        let sunIcon = NSImageView()
        sunIcon.translatesAutoresizingMaskIntoConstraints = false
        sunIcon.image = Lucide.image(.sun, size: 14, color: NSColor(calibratedWhite: 0.85, alpha: 1.0))
        sunIcon.toolTip = "Esposizione ACEScct"
        expCard.addSubview(sunIcon)

        exposureSlider.translatesAutoresizingMaskIntoConstraints = false
        exposureSlider.controlSize = .small
        exposureSlider.isContinuous = true
        exposureSlider.isBipolar = true
        exposureSlider.target = self
        exposureSlider.action = #selector(onExposureSliderChanged(_:))
        exposureSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Esposizione ACEScct")
        }
        exposureSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Esposizione")
        }
        expCard.addSubview(exposureSlider)

        resetExposureButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetExposureButton, toolTip: "Ripristina 0.00 EV")
        resetExposureButton.target = self
        resetExposureButton.action = #selector(onResetExposureClicked)
        expCard.addSubview(resetExposureButton)

        exposureValueLabel.translatesAutoresizingMaskIntoConstraints = false
        exposureValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        exposureValueLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 1.0)
        exposureValueLabel.alignment = .center
        expCard.addSubview(exposureValueLabel)

        let shTitle = NSTextField(labelWithString: "Ombre")
        shTitle.translatesAutoresizingMaskIntoConstraints = false
        shTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        shTitle.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
        expCard.addSubview(shTitle)

        shadowsSlider.translatesAutoresizingMaskIntoConstraints = false
        shadowsSlider.controlSize = .small
        shadowsSlider.isContinuous = true
        shadowsSlider.isBipolar = true
        shadowsSlider.toolTip = "Ombre morbide ACEScct (Lift/Gamma/Gain ASC-CDL su Nodo 1 in DaVinci Resolve)"
        shadowsSlider.target = self
        shadowsSlider.action = #selector(onShadowsSliderChanged(_:))
        shadowsSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Ombre ACEScct")
        }
        shadowsSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Ombre")
        }
        expCard.addSubview(shadowsSlider)

        shadowsValueLabel.translatesAutoresizingMaskIntoConstraints = false
        shadowsValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        shadowsValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        shadowsValueLabel.alignment = .right
        expCard.addSubview(shadowsValueLabel)

        let hiTitle = NSTextField(labelWithString: "Luci")
        hiTitle.translatesAutoresizingMaskIntoConstraints = false
        hiTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        hiTitle.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
        expCard.addSubview(hiTitle)

        highlightsSlider.translatesAutoresizingMaskIntoConstraints = false
        highlightsSlider.controlSize = .small
        highlightsSlider.isContinuous = true
        highlightsSlider.isBipolar = true
        highlightsSlider.toolTip = "Luci morbide ACEScct (Lift/Gamma/Gain ASC-CDL su Nodo 1 in DaVinci Resolve)"
        highlightsSlider.target = self
        highlightsSlider.action = #selector(onHighlightsSliderChanged(_:))
        highlightsSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Luci ACEScct")
        }
        highlightsSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Luci")
        }
        expCard.addSubview(highlightsSlider)

        highlightsValueLabel.translatesAutoresizingMaskIntoConstraints = false
        highlightsValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        highlightsValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        highlightsValueLabel.alignment = .right
        expCard.addSubview(highlightsValueLabel)

        NSLayoutConstraint.activate([
            sunIcon.leadingAnchor.constraint(equalTo: expCard.leadingAnchor, constant: 10),
            sunIcon.centerYAnchor.constraint(equalTo: exposureSlider.centerYAnchor),
            sunIcon.widthAnchor.constraint(equalToConstant: 15),
            sunIcon.heightAnchor.constraint(equalToConstant: 15),

            exposureSlider.topAnchor.constraint(equalTo: expCard.topAnchor, constant: 10),
            exposureSlider.leadingAnchor.constraint(equalTo: sunIcon.trailingAnchor, constant: 8),
            exposureSlider.trailingAnchor.constraint(equalTo: resetExposureButton.leadingAnchor, constant: -6),
            exposureSlider.heightAnchor.constraint(equalToConstant: 18),

            resetExposureButton.centerYAnchor.constraint(equalTo: exposureSlider.centerYAnchor),
            resetExposureButton.trailingAnchor.constraint(equalTo: expCard.trailingAnchor, constant: -8),
            resetExposureButton.widthAnchor.constraint(equalToConstant: 20),
            resetExposureButton.heightAnchor.constraint(equalToConstant: 18),

            exposureValueLabel.topAnchor.constraint(equalTo: exposureSlider.bottomAnchor, constant: 4),
            exposureValueLabel.centerXAnchor.constraint(equalTo: expCard.centerXAnchor),

            shTitle.leadingAnchor.constraint(equalTo: expCard.leadingAnchor, constant: 10),
            shTitle.centerYAnchor.constraint(equalTo: shadowsSlider.centerYAnchor),
            shTitle.widthAnchor.constraint(equalToConstant: 36),

            shadowsSlider.topAnchor.constraint(equalTo: exposureValueLabel.bottomAnchor, constant: 6),
            shadowsSlider.leadingAnchor.constraint(equalTo: shTitle.trailingAnchor, constant: 4),
            shadowsSlider.trailingAnchor.constraint(equalTo: shadowsValueLabel.leadingAnchor, constant: -4),
            shadowsSlider.heightAnchor.constraint(equalToConstant: 16),

            shadowsValueLabel.centerYAnchor.constraint(equalTo: shadowsSlider.centerYAnchor),
            shadowsValueLabel.trailingAnchor.constraint(equalTo: expCard.trailingAnchor, constant: -10),
            shadowsValueLabel.widthAnchor.constraint(equalToConstant: 28),

            hiTitle.leadingAnchor.constraint(equalTo: expCard.leadingAnchor, constant: 10),
            hiTitle.centerYAnchor.constraint(equalTo: highlightsSlider.centerYAnchor),
            hiTitle.widthAnchor.constraint(equalToConstant: 36),

            highlightsSlider.topAnchor.constraint(equalTo: shadowsSlider.bottomAnchor, constant: 4),
            highlightsSlider.leadingAnchor.constraint(equalTo: hiTitle.trailingAnchor, constant: 4),
            highlightsSlider.trailingAnchor.constraint(equalTo: highlightsValueLabel.leadingAnchor, constant: -4),
            highlightsSlider.heightAnchor.constraint(equalToConstant: 16),

            highlightsValueLabel.centerYAnchor.constraint(equalTo: highlightsSlider.centerYAnchor),
            highlightsValueLabel.trailingAnchor.constraint(equalTo: expCard.trailingAnchor, constant: -10),
            highlightsValueLabel.widthAnchor.constraint(equalToConstant: 28),
            highlightsValueLabel.bottomAnchor.constraint(equalTo: expCard.bottomAnchor, constant: -8)
        ])

        // 2) Compact WB Card (Top: WB title | Rocket AutoSat | borderless reset; Below: Blue↔Orange & Green↔Magenta gradient sliders -250...+250)
        let wbCard = NSView()
        wbCard.translatesAutoresizingMaskIntoConstraints = false
        wbCard.wantsLayer = true
        wbCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        wbCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        wbCard.layer?.borderWidth = 1.0
        wbCard.layer?.cornerRadius = 6

        let wbTitle = NSTextField(labelWithString: "WB")
        wbTitle.translatesAutoresizingMaskIntoConstraints = false
        wbTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        wbTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        wbCard.addSubview(wbTitle)

        autoWBSatBoostBtn.translatesAutoresizingMaskIntoConstraints = false
        autoWBSatBoostBtn.title = ""
        autoWBSatBoostBtn.image = Lucide.template(.rocket, size: 12)
        autoWBSatBoostBtn.imagePosition = .imageOnly
        autoWBSatBoostBtn.isBoxless = true
        autoWBSatBoostBtn.activeTintColor = .systemOrange
        autoWBSatBoostBtn.toolTip = "Autosat durante WB: alza temporaneamente la Saturazione HSV a 5× durante lo sliding per individuare il punto di bianco puro."
        autoWBSatBoostBtn.target = self
        autoWBSatBoostBtn.action = #selector(onToggleAutoWBSatBoostClicked)
        autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB
        wbCard.addSubview(autoWBSatBoostBtn)

        resetWBAllButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetWBAllButton, toolTip: "Ripristina Temperatura e Tinta WB")
        resetWBAllButton.target = self
        resetWBAllButton.action = #selector(onResetWBAllClicked)
        wbCard.addSubview(resetWBAllButton)

        wbTempSlider.translatesAutoresizingMaskIntoConstraints = false
        wbTempSlider.isContinuous = true
        wbTempSlider.trackHeight = 4.5
        wbTempSlider.usePentagonThumb = false
        wbTempSlider.trackGradientColors = [
            NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.96, alpha: 1.0),
            NSColor(calibratedWhite: 0.48, alpha: 1.0),
            NSColor(calibratedRed: 0.98, green: 0.52, blue: 0.04, alpha: 1.0)
        ]
        wbTempSlider.target = self
        wbTempSlider.action = #selector(onWBTempSliderChanged(_:))
        wbTempSlider.onDragEnded = { [weak self] in
            self?.endWBSatBoostAndCommit("WB Temperatura")
        }
        wbTempSlider.onDoubleClickReset = { [weak self] _ in
            self?.endWBSatBoostAndCommit("Ripristina Temperatura WB")
        }
        wbCard.addSubview(wbTempSlider)

        wbTempValueLabel.translatesAutoresizingMaskIntoConstraints = false
        wbTempValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        wbTempValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        wbTempValueLabel.alignment = .right
        wbCard.addSubview(wbTempValueLabel)

        wbTintSlider.translatesAutoresizingMaskIntoConstraints = false
        wbTintSlider.isContinuous = true
        wbTintSlider.trackHeight = 4.5
        wbTintSlider.usePentagonThumb = false
        wbTintSlider.trackGradientColors = [
            NSColor(calibratedRed: 0.14, green: 0.86, blue: 0.04, alpha: 1.0),
            NSColor(calibratedWhite: 0.48, alpha: 1.0),
            NSColor(calibratedRed: 0.95, green: 0.08, blue: 0.92, alpha: 1.0)
        ]
        wbTintSlider.target = self
        wbTintSlider.action = #selector(onWBTintSliderChanged(_:))
        wbTintSlider.onDragEnded = { [weak self] in
            self?.endWBSatBoostAndCommit("WB Tinta")
        }
        wbTintSlider.onDoubleClickReset = { [weak self] _ in
            self?.endWBSatBoostAndCommit("Ripristina Tinta WB")
        }
        wbCard.addSubview(wbTintSlider)

        wbTintValueLabel.translatesAutoresizingMaskIntoConstraints = false
        wbTintValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        wbTintValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        wbTintValueLabel.alignment = .right
        wbCard.addSubview(wbTintValueLabel)

        wbSlopeReadoutLabel.translatesAutoresizingMaskIntoConstraints = false
        wbSlopeReadoutLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        wbSlopeReadoutLabel.textColor = NSColor(calibratedWhite: 0.52, alpha: 1.0)
        wbSlopeReadoutLabel.alignment = .center
        wbCard.addSubview(wbSlopeReadoutLabel)

        NSLayoutConstraint.activate([
            wbTitle.topAnchor.constraint(equalTo: wbCard.topAnchor, constant: 7),
            wbTitle.leadingAnchor.constraint(equalTo: wbCard.leadingAnchor, constant: 10),

            resetWBAllButton.centerYAnchor.constraint(equalTo: wbTitle.centerYAnchor),
            resetWBAllButton.trailingAnchor.constraint(equalTo: wbCard.trailingAnchor, constant: -8),
            resetWBAllButton.widthAnchor.constraint(equalToConstant: 20),
            resetWBAllButton.heightAnchor.constraint(equalToConstant: 18),

            autoWBSatBoostBtn.centerYAnchor.constraint(equalTo: wbTitle.centerYAnchor),
            autoWBSatBoostBtn.trailingAnchor.constraint(equalTo: resetWBAllButton.leadingAnchor, constant: -2),
            autoWBSatBoostBtn.widthAnchor.constraint(equalToConstant: 20),
            autoWBSatBoostBtn.heightAnchor.constraint(equalToConstant: 18),

            wbTempSlider.topAnchor.constraint(equalTo: wbTitle.bottomAnchor, constant: 8),
            wbTempSlider.leadingAnchor.constraint(equalTo: wbCard.leadingAnchor, constant: 10),
            wbTempSlider.trailingAnchor.constraint(equalTo: wbTempValueLabel.leadingAnchor, constant: -6),
            wbTempSlider.heightAnchor.constraint(equalToConstant: 18),

            wbTempValueLabel.centerYAnchor.constraint(equalTo: wbTempSlider.centerYAnchor),
            wbTempValueLabel.trailingAnchor.constraint(equalTo: wbCard.trailingAnchor, constant: -10),
            wbTempValueLabel.widthAnchor.constraint(equalToConstant: 34),

            wbTintSlider.topAnchor.constraint(equalTo: wbTempSlider.bottomAnchor, constant: 8),
            wbTintSlider.leadingAnchor.constraint(equalTo: wbCard.leadingAnchor, constant: 10),
            wbTintSlider.trailingAnchor.constraint(equalTo: wbTintValueLabel.leadingAnchor, constant: -6),
            wbTintSlider.heightAnchor.constraint(equalToConstant: 18),

            wbTintValueLabel.centerYAnchor.constraint(equalTo: wbTintSlider.centerYAnchor),
            wbTintValueLabel.trailingAnchor.constraint(equalTo: wbCard.trailingAnchor, constant: -10),
            wbTintValueLabel.widthAnchor.constraint(equalToConstant: 34),

            wbSlopeReadoutLabel.topAnchor.constraint(equalTo: wbTintSlider.bottomAnchor, constant: 6),
            wbSlopeReadoutLabel.leadingAnchor.constraint(equalTo: wbCard.leadingAnchor, constant: 10),
            wbSlopeReadoutLabel.trailingAnchor.constraint(equalTo: wbCard.trailingAnchor, constant: -10),
            wbSlopeReadoutLabel.bottomAnchor.constraint(equalTo: wbCard.bottomAnchor, constant: -8)
        ])

        // 3) Node 6 SAT (HSV Channel 2 Gain)
        let satCard = makeSectionCard(
            title: "SATURAZIONE HSV (N.6)",
            valueLabel: hsvSatValueLabel,
            slider: hsvSatSlider,
            resetButton: resetHSVSatButton
        )
        hsvSatSlider.isContinuous = true
        hsvSatSlider.target = self
        hsvSatSlider.action = #selector(onHSVSatSliderChanged(_:))
        hsvSatSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Saturazione HSV")
        }
        hsvSatSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Saturazione HSV")
        }
        resetHSVSatButton.toolTip = "Ripristina Saturazione 1.00×"
        resetHSVSatButton.target = self
        resetHSVSatButton.action = #selector(onResetHSVSatClicked)

        // 4) Node 3 CON (Luminosity) & Node 4 CON (Normal)
        let conLumCard = makeSectionCard(
            title: "CONTRASTO LUMINOSITY (N.3)",
            valueLabel: conLumValueLabel,
            slider: conLumSlider,
            resetButton: resetConLumButton
        )
        conLumSlider.isContinuous = true
        conLumSlider.target = self
        conLumSlider.action = #selector(onConLumSliderChanged(_:))
        conLumSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Contrasto Luminosity")
        }
        conLumSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Contrasto Luminosity")
        }
        resetConLumButton.toolTip = "Ripristina Contrasto Luminosity 1.00×"
        resetConLumButton.target = self
        resetConLumButton.action = #selector(onResetConLumClicked)

        let conNormCard = makeSectionCard(
            title: "CONTRASTO NORMALE (N.4)",
            valueLabel: conNormValueLabel,
            slider: conNormSlider,
            resetButton: resetConNormButton
        )
        conNormSlider.isContinuous = true
        conNormSlider.target = self
        conNormSlider.action = #selector(onConNormSliderChanged(_:))
        conNormSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Contrasto Normale")
        }
        conNormSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Contrasto Normale")
        }
        resetConNormButton.toolTip = "Ripristina Contrasto Normale 1.00×"
        resetConNormButton.target = self
        resetConNormButton.action = #selector(onResetConNormClicked)

        // 5) Propagation Card (Copy / Paste Color Attributes & Memories)
        let propCard = NSView()
        propCard.translatesAutoresizingMaskIntoConstraints = false
        propCard.wantsLayer = true
        propCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        propCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        propCard.layer?.borderWidth = 1.0
        propCard.layer?.cornerRadius = 6

        let propTitle = NSTextField(labelWithString: "PROPAGAZIONE & MEMORIE")
        propTitle.translatesAutoresizingMaskIntoConstraints = false
        propTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        propTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        propCard.addSubview(propTitle)

        copyAllColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        copyAllColorBtn.target = self
        copyAllColorBtn.action = #selector(onCopyAllColorClicked)
        copySubsetColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        copySubsetColorBtn.target = self
        copySubsetColorBtn.action = #selector(onCopySubsetColorClicked(_:))
        pasteColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        pasteColorBtn.target = self
        pasteColorBtn.action = #selector(onPasteColorClicked)

        let copyRow = NSStackView(views: [copyAllColorBtn, copySubsetColorBtn])
        copyRow.translatesAutoresizingMaskIntoConstraints = false
        copyRow.orientation = .horizontal
        copyRow.distribution = .fillEqually
        copyRow.spacing = 6

        pasteColorBtn.translatesAutoresizingMaskIntoConstraints = false
        propCard.addSubview(copyRow)
        propCard.addSubview(pasteColorBtn)

        let memTitle = NSTextField(labelWithString: "⌥1-6 Salva • ⌘1-6 Incolla")
        memTitle.translatesAutoresizingMaskIntoConstraints = false
        memTitle.font = NSFont.systemFont(ofSize: 9, weight: .bold)
        memTitle.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        propCard.addSubview(memTitle)

        for (idx, btn) in memoryButtons.enumerated() {
            btn.tag = idx + 1
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
            btn.target = self
            btn.action = #selector(onColorMemoryButtonClicked(_:))
        }
        let memRow = NSStackView(views: memoryButtons)
        memRow.translatesAutoresizingMaskIntoConstraints = false
        memRow.orientation = .horizontal
        memRow.distribution = .fillEqually
        memRow.spacing = 4
        propCard.addSubview(memRow)

        NSLayoutConstraint.activate([
            propTitle.topAnchor.constraint(equalTo: propCard.topAnchor, constant: 7),
            propTitle.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            propTitle.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),

            copyRow.topAnchor.constraint(equalTo: propTitle.bottomAnchor, constant: 6),
            copyRow.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            copyRow.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            copyRow.heightAnchor.constraint(equalToConstant: 22),

            pasteColorBtn.topAnchor.constraint(equalTo: copyRow.bottomAnchor, constant: 5),
            pasteColorBtn.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            pasteColorBtn.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            pasteColorBtn.heightAnchor.constraint(equalToConstant: 22),

            memTitle.topAnchor.constraint(equalTo: pasteColorBtn.bottomAnchor, constant: 6),
            memTitle.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            memTitle.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),

            memRow.topAnchor.constraint(equalTo: memTitle.bottomAnchor, constant: 4),
            memRow.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            memRow.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            memRow.heightAnchor.constraint(equalToConstant: 22),
            memRow.bottomAnchor.constraint(equalTo: propCard.bottomAnchor, constant: -8)
        ])

        // Compact Auto-Color & Reference Room Match Card
        let autoCard = NSView()
        autoCard.translatesAutoresizingMaskIntoConstraints = false
        autoCard.wantsLayer = true
        autoCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        autoCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        autoCard.layer?.borderWidth = 1.0
        autoCard.layer?.cornerRadius = 6

        let autoTitle = NSTextField(labelWithString: "AUTO & MATCH")
        autoTitle.translatesAutoresizingMaskIntoConstraints = false
        autoTitle.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        autoTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        autoCard.addSubview(autoTitle)

        autoColorIntensityLabel.translatesAutoresizingMaskIntoConstraints = false
        autoColorIntensityLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        autoColorIntensityLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        autoColorIntensityLabel.alignment = .right
        autoCard.addSubview(autoColorIntensityLabel)

        autoColorIntensitySlider.translatesAutoresizingMaskIntoConstraints = false
        autoColorIntensitySlider.controlSize = .small
        autoColorIntensitySlider.isContinuous = true
        autoColorIntensitySlider.toolTip = "Intensità morbida per Auto-Color e Match stanza"
        autoColorIntensitySlider.target = self
        autoColorIntensitySlider.action = #selector(onAutoColorIntensityChanged(_:))
        autoCard.addSubview(autoColorIntensitySlider)

        autoColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        autoColorBtn.toolTip = "Bilancia in modo organico EXP, WB/Tinta e lieve SH/HI sulle clip selezionate (protezione volti e alte luci)"
        autoColorBtn.target = self
        autoColorBtn.action = #selector(onRunAutoColorClicked)

        setMatchRefBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        setMatchRefBtn.toolTip = "Memorizza la clip corrente (con il suo grade) come riferimento per la stanza"
        setMatchRefBtn.target = self
        setMatchRefBtn.action = #selector(onSetMatchReferenceClicked)

        applyMatchBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        applyMatchBtn.toolTip = "Allinea morbidamente le clip selezionate all'esposizione e al WB della clip di riferimento"
        applyMatchBtn.target = self
        applyMatchBtn.action = #selector(onApplyRoomMatchClicked)
        applyMatchBtn.isEnabled = false

        let autoBtnRow = NSStackView(views: [autoColorBtn, setMatchRefBtn, applyMatchBtn])
        autoBtnRow.translatesAutoresizingMaskIntoConstraints = false
        autoBtnRow.orientation = .horizontal
        autoBtnRow.distribution = .fillProportionally
        autoBtnRow.spacing = 4
        autoCard.addSubview(autoBtnRow)

        autoColorStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        autoColorStatusLabel.font = NSFont.systemFont(ofSize: 9.0, weight: .regular)
        autoColorStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        autoColorStatusLabel.lineBreakMode = .byTruncatingMiddle
        autoColorStatusLabel.isHidden = true
        autoCard.addSubview(autoColorStatusLabel)

        NSLayoutConstraint.activate([
            autoTitle.topAnchor.constraint(equalTo: autoCard.topAnchor, constant: 7),
            autoTitle.leadingAnchor.constraint(equalTo: autoCard.leadingAnchor, constant: 10),

            autoColorIntensitySlider.centerYAnchor.constraint(equalTo: autoTitle.centerYAnchor),
            autoColorIntensitySlider.leadingAnchor.constraint(equalTo: autoTitle.trailingAnchor, constant: 8),
            autoColorIntensitySlider.trailingAnchor.constraint(equalTo: autoColorIntensityLabel.leadingAnchor, constant: -4),
            autoColorIntensitySlider.heightAnchor.constraint(equalToConstant: 14),

            autoColorIntensityLabel.centerYAnchor.constraint(equalTo: autoTitle.centerYAnchor),
            autoColorIntensityLabel.trailingAnchor.constraint(equalTo: autoCard.trailingAnchor, constant: -10),
            autoColorIntensityLabel.widthAnchor.constraint(equalToConstant: 30),

            autoBtnRow.topAnchor.constraint(equalTo: autoTitle.bottomAnchor, constant: 7),
            autoBtnRow.leadingAnchor.constraint(equalTo: autoCard.leadingAnchor, constant: 10),
            autoBtnRow.trailingAnchor.constraint(equalTo: autoCard.trailingAnchor, constant: -10),
            autoBtnRow.heightAnchor.constraint(equalToConstant: 22),

            setMatchRefBtn.widthAnchor.constraint(equalToConstant: 42),

            autoColorStatusLabel.topAnchor.constraint(equalTo: autoBtnRow.bottomAnchor, constant: 4),
            autoColorStatusLabel.leadingAnchor.constraint(equalTo: autoCard.leadingAnchor, constant: 10),
            autoColorStatusLabel.trailingAnchor.constraint(equalTo: autoCard.trailingAnchor, constant: -10),
            autoColorStatusLabel.bottomAnchor.constraint(equalTo: autoCard.bottomAnchor, constant: -7)
        ])

        resetColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        resetColorBtn.target = self
        resetColorBtn.action = #selector(onResetColorClicked)
        resetColorBtn.translatesAutoresizingMaskIntoConstraints = false

        // Compact Mode Toggle: Assoluto vs Δ Shift (relative multi-clip nudge)
        let modeBar = NSView()
        modeBar.translatesAutoresizingMaskIntoConstraints = false
        modeBar.wantsLayer = true
        modeBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        modeBar.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        modeBar.layer?.borderWidth = 1.0
        modeBar.layer?.cornerRadius = 6

        colorModeAbsBtn.font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        colorModeAbsBtn.activeTintColor = .systemCyan
        colorModeAbsBtn.isAccentActive = true
        colorModeAbsBtn.toolTip = "Modalità Assoluto: imposta lo stesso valore su tutte le clip selezionate"
        colorModeAbsBtn.target = self
        colorModeAbsBtn.action = #selector(onColorModeAbsClicked)

        colorModeShiftBtn.font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        colorModeShiftBtn.activeTintColor = .systemOrange
        colorModeShiftBtn.isAccentActive = false
        colorModeShiftBtn.toolTip = "Modalità Δ Shift: somma/sottrae lo spostamento sopra i valori già esistenti di ogni clip (es. 0/+1/−1 + Δ1 → +1/+2/0)"
        colorModeShiftBtn.target = self
        colorModeShiftBtn.action = #selector(onColorModeShiftClicked)

        let modeStack = NSStackView(views: [colorModeAbsBtn, colorModeShiftBtn])
        modeStack.translatesAutoresizingMaskIntoConstraints = false
        modeStack.orientation = .horizontal
        modeStack.distribution = .fillEqually
        modeStack.spacing = 4
        modeBar.addSubview(modeStack)

        NSLayoutConstraint.activate([
            modeStack.topAnchor.constraint(equalTo: modeBar.topAnchor, constant: 4),
            modeStack.leadingAnchor.constraint(equalTo: modeBar.leadingAnchor, constant: 6),
            modeStack.trailingAnchor.constraint(equalTo: modeBar.trailingAnchor, constant: -6),
            modeStack.bottomAnchor.constraint(equalTo: modeBar.bottomAnchor, constant: -4),
            modeStack.heightAnchor.constraint(equalToConstant: 22)
        ])

        colorControlsStack.addArrangedSubview(modeBar)
        colorControlsStack.addArrangedSubview(expCard)
        colorControlsStack.addArrangedSubview(wbCard)
        colorControlsStack.addArrangedSubview(satCard)
        colorControlsStack.addArrangedSubview(conLumCard)
        colorControlsStack.addArrangedSubview(conNormCard)
        colorControlsStack.addArrangedSubview(autoCard)
        colorControlsStack.addArrangedSubview(propCard)
        colorControlsStack.addArrangedSubview(resetColorBtn)

        modeBar.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true

        expCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        wbCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        satCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        conLumCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        conNormCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        autoCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        propCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        resetColorBtn.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        resetColorBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func setupResolveConfigCard() {
        let titleLbl = NSTextField(labelWithString: "DAVINCI RESOLVE AUTOMATION")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center

        resolveColorEnableCheck.translatesAutoresizingMaskIntoConstraints = false
        resolveColorEnableCheck.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        resolveColorEnableCheck.target = self
        resolveColorEnableCheck.action = #selector(onResolveColorConfigChanged)

        let grpLbl = NSTextField(labelWithString: "ColorGroup:")
        grpLbl.translatesAutoresizingMaskIntoConstraints = false
        grpLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        grpLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)

        resolveGroupField.translatesAutoresizingMaskIntoConstraints = false
        resolveGroupField.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        resolveGroupField.placeholderString = "Lumix - VLog"
        resolveGroupField.delegate = self
        resolveGroupField.target = self
        resolveGroupField.action = #selector(onResolveColorConfigChanged)

        let drxTitleLbl = NSTextField(labelWithString: "PowerGrade (.drx):")
        drxTitleLbl.translatesAutoresizingMaskIntoConstraints = false
        drxTitleLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        drxTitleLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)

        resolveDRXLabel.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        resolveDRXLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        resolveDRXLabel.lineBreakMode = .byTruncatingMiddle

        resolveDRXValidationBadge.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXValidationBadge.font = NSFont.systemFont(ofSize: 10, weight: .bold)

        resolveDRXValidationDetails.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXValidationDetails.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        resolveDRXValidationDetails.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)

        resolveChooseDRXBtn.translatesAutoresizingMaskIntoConstraints = false
        resolveChooseDRXBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        resolveChooseDRXBtn.target = self
        resolveChooseDRXBtn.action = #selector(onChooseDRXClicked)

        resolveClearDRXBtn.translatesAutoresizingMaskIntoConstraints = false
        resolveClearDRXBtn.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        resolveClearDRXBtn.toolTip = "Rimuovi file .drx"
        resolveClearDRXBtn.target = self
        resolveClearDRXBtn.action = #selector(onClearDRXClicked)

        let infoLbl = NSTextField(wrappingLabelWithString: "All'invio: assegna ColorGroup, applica il .drx e scrive EXP+SH/HI (1), WB (2), CON Lum (3), CON (4) e SAT HSV (6).")
        infoLbl.translatesAutoresizingMaskIntoConstraints = false
        infoLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        infoLbl.textColor = NSColor(calibratedWhite: 0.50, alpha: 1.0)

        for v in [titleLbl, resolveColorEnableCheck, grpLbl, resolveGroupField, drxTitleLbl, resolveDRXLabel, resolveDRXValidationBadge, resolveDRXValidationDetails, resolveChooseDRXBtn, resolveClearDRXBtn, infoLbl] {
            resolveConfigCard.addSubview(v)
        }

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: resolveConfigCard.topAnchor, constant: 8),
            titleLbl.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            titleLbl.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            resolveColorEnableCheck.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 6),
            resolveColorEnableCheck.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            resolveColorEnableCheck.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            grpLbl.topAnchor.constraint(equalTo: resolveColorEnableCheck.bottomAnchor, constant: 8),
            grpLbl.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),

            resolveGroupField.centerYAnchor.constraint(equalTo: grpLbl.centerYAnchor),
            resolveGroupField.leadingAnchor.constraint(equalTo: grpLbl.trailingAnchor, constant: 6),
            resolveGroupField.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            drxTitleLbl.topAnchor.constraint(equalTo: resolveGroupField.bottomAnchor, constant: 8),
            drxTitleLbl.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            drxTitleLbl.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            resolveDRXLabel.topAnchor.constraint(equalTo: drxTitleLbl.bottomAnchor, constant: 3),
            resolveDRXLabel.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            resolveDRXLabel.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            resolveDRXValidationBadge.topAnchor.constraint(equalTo: resolveDRXLabel.bottomAnchor, constant: 4),
            resolveDRXValidationBadge.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            resolveDRXValidationBadge.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            resolveDRXValidationDetails.topAnchor.constraint(equalTo: resolveDRXValidationBadge.bottomAnchor, constant: 2),
            resolveDRXValidationDetails.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            resolveDRXValidationDetails.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),

            resolveChooseDRXBtn.topAnchor.constraint(equalTo: resolveDRXValidationDetails.bottomAnchor, constant: 6),
            resolveChooseDRXBtn.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            resolveChooseDRXBtn.heightAnchor.constraint(equalToConstant: 22),

            resolveClearDRXBtn.centerYAnchor.constraint(equalTo: resolveChooseDRXBtn.centerYAnchor),
            resolveClearDRXBtn.leadingAnchor.constraint(equalTo: resolveChooseDRXBtn.trailingAnchor, constant: 6),
            resolveClearDRXBtn.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),
            resolveClearDRXBtn.widthAnchor.constraint(equalToConstant: 24),
            resolveClearDRXBtn.heightAnchor.constraint(equalToConstant: 22),

            infoLbl.topAnchor.constraint(equalTo: resolveChooseDRXBtn.bottomAnchor, constant: 7),
            infoLbl.leadingAnchor.constraint(equalTo: resolveConfigCard.leadingAnchor, constant: 10),
            infoLbl.trailingAnchor.constraint(equalTo: resolveConfigCard.trailingAnchor, constant: -10),
            infoLbl.bottomAnchor.constraint(equalTo: resolveConfigCard.bottomAnchor, constant: -8)
        ])

        refreshResolveConfigCard()
    }

    private func refreshResolveConfigCard() {
        let cfg = DaVinciResolveBridge.colorConfig
        resolveColorEnableCheck.state = cfg.isEnabled ? .on : .off
        if resolveGroupField.currentEditor() == nil {
            resolveGroupField.stringValue = cfg.colorGroupName
        }
        if let customDrx = cfg.drxPath, !customDrx.isEmpty {
            let url = URL(fileURLWithPath: customDrx)
            let exists = FileManager.default.fileExists(atPath: customDrx)
            resolveDRXLabel.stringValue = exists ? url.lastPathComponent : "⚠ \(url.lastPathComponent) (mancante)"
            resolveDRXLabel.textColor = exists ? .systemCyan : .systemOrange
            resolveClearDRXBtn.toolTip = "Ripristina .drx predefinito Vision"
            resolveClearDRXBtn.isHidden = false
        } else if let bundledDrx = cfg.effectiveDRXPath {
            let url = URL(fileURLWithPath: bundledDrx)
            resolveDRXLabel.stringValue = "Integrato: \(url.lastPathComponent)"
            resolveDRXLabel.textColor = .systemCyan
            resolveClearDRXBtn.isHidden = true
        } else {
            resolveDRXLabel.stringValue = "Nessun file .drx impostato (opzionale)"
            resolveDRXLabel.textColor = NSColor(calibratedWhite: 0.54, alpha: 1.0)
            resolveClearDRXBtn.isHidden = true
        }

        let effectivePath = cfg.effectiveDRXPath
        let validation = DRXValidator.validate(atPath: effectivePath)
        resolveDRXValidationBadge.stringValue = validation.shortBadge
        switch validation.status {
        case .valid:
            resolveDRXValidationBadge.textColor = (effectivePath != nil) ? .systemGreen : NSColor(calibratedWhite: 0.56, alpha: 1.0)
        case .warning:
            resolveDRXValidationBadge.textColor = .systemOrange
        case .invalid:
            resolveDRXValidationBadge.textColor = .systemRed
        }
        resolveDRXValidationDetails.stringValue = validation.detailMessage
    }

    public func refreshFromModel() {
        guard isViewLoaded else { return }
        refreshResolveConfigCard()

        // Non sovrascrivere i controlli mentre l'utente sta trascinando uno slider o campo numerico dell'Inspector
        if volumeSlider.isTrackingDrag || fadeInSlider.isTrackingDrag || fadeOutSlider.isTrackingDrag ||
           exposureSlider.isTrackingDrag || shadowsSlider.isTrackingDrag || highlightsSlider.isTrackingDrag ||
           wbTempSlider.isTrackingDrag || wbTintSlider.isTrackingDrag ||
           hsvSatSlider.isTrackingDrag || conLumSlider.isTrackingDrag || conNormSlider.isTrackingDrag ||
           perspectivePitchSlider.isTrackingDrag || perspectiveYawSlider.isTrackingDrag ||
           dynamicZoomScaleSlider.isTrackingDrag || dynamicZoomSpeedSlider.isTrackingDrag ||
           zoomXField.isScrubbing || zoomYField.isScrubbing ||
           posXField.isScrubbing || posYField.isScrubbing ||
           rotField.isScrubbing || anchorXField.isScrubbing || anchorYField.isScrubbing ||
           cropLeftField.isScrubbing || cropRightField.isScrubbing ||
           cropTopField.isScrubbing || cropBottomField.isScrubbing ||
           stabCropRatioSlider.isTrackingDrag || stabSmoothSlider.isTrackingDrag ||
           stabStrengthSlider.isTrackingDrag || stabRollingShutterSlider.isTrackingDrag {
            return
        }

        let isColoreMode = (workspaceMode == .colore)
        if isColoreMode && activeTab == .audio { activeTab = .color }
        if !isColoreMode && activeTab == .color { activeTab = .video }

        guard let model = timelineModel else {
            activeTargetClipIds = []
            activeTargetVideoClipIds = []
            controlsStack.isHidden = true
            colorControlsStack.isHidden = true
            videoControlsStack.isHidden = true
            resolveConfigCard.isHidden = (activeTab != .color)
            vectorscopeCard.isHidden = !isColoreMode
            emptyHintLabel.isHidden = false
            clipNameLabel.stringValue = "Nessuna clip selezionata"
            clipInfoLabel.stringValue = ""
            updateTabButtonsUI()
            return
        }

        let playhead = currentPlayheadProvider?()
        let audioClips = model.resolvedInspectorAudioClips(playhead: playhead)
        let videoClips = model.resolvedInspectorVideoClips(playhead: playhead)
        activeTargetClipIds = audioClips.map(\.id)
        activeTargetVideoClipIds = videoClips.map(\.id)

        // Auto-select tab based on clip selection type:
        // - In Colore workspace: always stay on Colore.
        // - In Montaggio: video-only -> Video, audio-only -> Audio, video+audio -> keep last selected tab.
        if isColoreMode {
            activeTab = .color
        } else {
            let selKey = model.selectedClipIds.map(\.uuidString).sorted().joined(separator: ",")
            if selKey != lastAutoTabSelectionKey {
                lastAutoTabSelectionKey = selKey
                let hasVid = !videoClips.isEmpty
                let hasAud = !audioClips.isEmpty
                if hasVid && !hasAud {
                    activeTab = .video
                } else if hasAud && !hasVid {
                    activeTab = .audio
                }
                // hasVid && hasAud: intentionally keep the last selected tab
            }
        }
        updateTabButtonsUI()
        vectorscopeCard.isHidden = !isColoreMode

        if activeTab == .video {
            colorControlsStack.isHidden = true
            controlsStack.isHidden = true
            resolveConfigCard.isHidden = true

            guard let first = videoClips.first else {
                videoControlsStack.isHidden = true
                emptyHintLabel.stringValue = "Seleziona una clip video (o posiziona la testina su V1) per regolare Scaling, Trasformazione, Ritaglio e Stabilizzazione."
                emptyHintLabel.isHidden = false
                clipNameLabel.stringValue = "Nessuna clip video selezionata"
                clipInfoLabel.stringValue = "Seleziona una clip in timeline"
                updateTransformClipboardButtons()
                return
            }

            videoControlsStack.isHidden = false
            emptyHintLabel.isHidden = true

            let slot: TimelineResolutionSlot = model.isHybridMode ? model.activeEditingSlot : .primary
            let slotFmt = model.format(for: slot)
            let slotLabel = model.isHybridMode
                ? " • \(slot.shortTag) \(Int(slotFmt.size.width))×\(Int(slotFmt.size.height))"
                : ""

            if videoClips.count == 1 {
                clipNameLabel.stringValue = first.mediaItem.name
                let dur = CMTimeGetSeconds(first.duration)
                clipInfoLabel.stringValue = String(format: "Traccia V%d • Durata %.2fs%@", first.trackIndex + 1, dur, slotLabel)
            } else {
                clipNameLabel.stringValue = "\(videoClips.count) clip video selezionate"
                clipInfoLabel.stringValue = "Modifica simultanea\(slotLabel)"
            }

            hybridSlotCard.isHidden = !model.isHybridMode
            if model.isHybridMode {
                let activeFmt = model.format(for: slot)
                videoSlotR1Btn.title = "Riquadro attivo: \(slot.shortTag) \(Int(activeFmt.size.width))×\(Int(activeFmt.size.height))"
                videoSlotR1Btn.isAccentActive = true
            }

            let t = model.resolvedTransform(for: first, slot: slot)
            let orientCases = ClipOrientation.allCases
            for (idx, btn) in orientationBtns.enumerated() where idx < orientCases.count {
                btn.isAccentActive = (first.orientation == orientCases[idx])
            }
            if model.isHybridMode {
                let r1 = model.resolvedTransform(for: first, slot: .primary).rotationDegrees
                let r2 = model.resolvedTransform(for: first, slot: .secondary).rotationDegrees
                if abs(r1 - r2) > 1.0 {
                    orientTitleLabel.stringValue = String(format: "ORIENTAMENTO (⚠ R1 %.0f° ≠ R2 %.0f°)", r1, r2)
                    orientTitleLabel.textColor = .systemOrange
                } else {
                    orientTitleLabel.stringValue = "ORIENTAMENTO (R1 + R2)"
                    orientTitleLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
                }
            } else {
                orientTitleLabel.stringValue = "ORIENTAMENTO"
                orientTitleLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
            }
            isRefreshingUI = true
            if let sIdx = ClipScalingMode.allCases.firstIndex(of: t.scalingMode) {
                scalingDropdown.selectItem(at: sIdx)
            }
            zoomLinkBtn.isAccentActive = t.linkZoom
            flipHBtn.isAccentActive = t.flipHorizontal
            flipVBtn.isAccentActive = t.flipVertical
            updateVideoReadouts(from: t)
            updateTransformClipboardButtons()

            let stab = first.stabilization
            for (mode, btn) in stabModeButtons {
                btn.isAccentActive = (stab.mode == mode)
            }
            stabToggleBtn.title = ""
            stabToggleBtn.image = Lucide.template(.power, size: 12)
            stabToggleBtn.isAccentActive = stab.isEnabled
            stabCameraLockBtn.isAccentActive = stab.cameraLock
            stabZoomBtn.isAccentActive = stab.zoomEnabled
            stabCropRatioSlider.doubleValue = stab.clampedCroppingRatio
            stabSmoothSlider.doubleValue = stab.clampedSmooth
            stabStrengthSlider.doubleValue = stab.clampedStrength
            stabRollingShutterSlider.doubleValue = stab.clampedRollingShutter
            stabRollingShutterRow?.isHidden = (stab.mode != .meshFlowPro)
            updateStabilizationReadouts(from: stab)
            refreshStabilizationStatusUI()

            isRefreshingUI = false
            return
        }

        if activeTab == .color {
            videoControlsStack.isHidden = true
            controlsStack.isHidden = true
            resolveConfigCard.isHidden = false
            guard let first = videoClips.first else {
                colorControlsStack.isHidden = true
                emptyHintLabel.stringValue = "Seleziona una clip video (o posiziona la testina su V1) per regolare Esposizione, WB, Contrasto e Saturazione HSV."
                emptyHintLabel.isHidden = false
                clipNameLabel.stringValue = "Nessuna clip video selezionata"
                clipInfoLabel.stringValue = "Seleziona una clip in timeline"
                updatePropagationButtons()
                return
            }

            colorControlsStack.isHidden = false
            emptyHintLabel.isHidden = true
            if videoClips.count == 1 {
                clipNameLabel.stringValue = first.mediaItem.name
                let dur = CMTimeGetSeconds(first.duration)
                clipInfoLabel.stringValue = String(format: "Traccia V%d • Durata %.2fs", first.trackIndex + 1, dur)
            } else {
                clipNameLabel.stringValue = "\(videoClips.count) clip video selezionate"
                clipInfoLabel.stringValue = "Grading simultaneo su tutte le clip"
            }

            isRefreshingUI = true
            colorModeAbsBtn.isAccentActive = !isColorShiftMode
            colorModeShiftBtn.isAccentActive = isColorShiftMode
            if isColorShiftMode {
                exposureSlider.doubleValue = 0.0
                shadowsSlider.doubleValue = 0.0
                highlightsSlider.doubleValue = 0.0
                wbTempSlider.doubleValue = 0.0
                wbTintSlider.doubleValue = 0.0
                hsvSatSlider.doubleValue = 1.0
                conLumSlider.doubleValue = 1.0
                conNormSlider.doubleValue = 1.0
                autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB
                updateColorReadouts(
                    exposureOffset: 0.0,
                    shadows: 0.0,
                    highlights: 0.0,
                    wbTemp: 0.0,
                    wbTint: 0.0,
                    hsvSat: 1.0,
                    conLum: 1.0,
                    conNorm: 1.0
                )
            } else {
                exposureSlider.doubleValue = max(-0.20, min(0.20, first.exposureOffset))
                shadowsSlider.doubleValue = max(-100.0, min(100.0, first.shadows))
                highlightsSlider.doubleValue = max(-100.0, min(100.0, first.highlights))
                wbTempSlider.doubleValue = max(-250.0, min(250.0, first.wbTemp))
                wbTintSlider.doubleValue = max(-250.0, min(250.0, first.wbTint))
                hsvSatSlider.doubleValue = max(0.0, min(3.5, first.hsvSaturation))
                conLumSlider.doubleValue = max(0.50, min(1.75, first.contrastLum))
                conNormSlider.doubleValue = max(0.50, min(1.75, first.contrastNorm))
                autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB
                updateColorReadouts(
                    exposureOffset: first.exposureOffset,
                    shadows: first.shadows,
                    highlights: first.highlights,
                    wbTemp: first.wbTemp,
                    wbTint: first.wbTint,
                    hsvSat: first.hsvSaturation,
                    conLum: first.contrastLum,
                    conNorm: first.contrastNorm
                )
            }
            updatePropagationButtons()
            updateAutoColorButtons()
            isRefreshingUI = false
            return
        }

        // Audio tab
        videoControlsStack.isHidden = true
        colorControlsStack.isHidden = true
        resolveConfigCard.isHidden = true

        guard let first = audioClips.first else {
            controlsStack.isHidden = true
            emptyHintLabel.stringValue = "Seleziona una o più clip audio in timeline (oppure una clip video con audio collegato) per regolare volume, isolamento vocale AI e dissolvenze.\n\nTutte le regolazioni vengono esportate in DaVinci Resolve Studio (Volume dB, Fade In/Out, Voice Isolation)."
            emptyHintLabel.isHidden = false
            clipNameLabel.stringValue = "Nessuna clip audio selezionata"
            clipInfoLabel.stringValue = "Seleziona una clip in timeline"
            return
        }

        controlsStack.isHidden = false
        emptyHintLabel.isHidden = true

        if audioClips.count == 1 {
            clipNameLabel.stringValue = first.mediaItem.name
            let dur = CMTimeGetSeconds(first.duration)
            clipInfoLabel.stringValue = String(format: "Traccia A%d • Durata %.2fs", first.trackIndex + 1, dur)
        } else {
            clipNameLabel.stringValue = "\(audioClips.count) clip audio selezionate"
            clipInfoLabel.stringValue = "Modifica simultanea su tutte le clip"
        }

        let minDur = max(0.05, audioClips.map { CMTimeGetSeconds($0.duration) }.min() ?? 5.0)
        let sliderMaxFade = min(5.0, minDur)

        isRefreshingUI = true
        volumeSlider.doubleValue = max(-60.0, min(12.0, first.volumeDb))
        fadeInSlider.maxValue = sliderMaxFade
        fadeOutSlider.maxValue = sliderMaxFade
        fadeInSlider.doubleValue = min(sliderMaxFade, first.fadeInSeconds)
        fadeOutSlider.doubleValue = min(sliderMaxFade, first.fadeOutSeconds)
        updateReadouts(volumeDb: first.volumeDb, fadeIn: first.fadeInSeconds, fadeOut: first.fadeOutSeconds)

        let vi = first.voiceIsolation
        viToggleButton.title = ""
        viToggleButton.image = Lucide.template(.power, size: 12)
        viToggleButton.isAccentActive = vi.isEnabled
        if let engIdx = VoiceIsolationEngineMode.allCases.firstIndex(of: vi.engine) {
            viEngineDropdown.selectItem(at: engIdx)
        }
        let pct = vi.clampedIntensity * 100.0
        viIntensitySlider.doubleValue = pct
        viIntensityValueLabel.stringValue = String(format: "%.0f%%", pct)
        viIntensityValueLabel.textColor = vi.isActive ? .systemCyan : .white
        refreshVoiceIsolationStatusUI()
        isRefreshingUI = false
    }

    private func updateTabButtonsUI() {
        videoTabBtn.isAccentActive = (activeTab == .video)
        colorTabBtn.isAccentActive = (activeTab == .color)
        audioTabBtn.isAccentActive = (activeTab == .audio)
    }

    @objc private func onVideoTabClicked() {
        activeTab = .video
        refreshFromModel()
    }

    @objc private func onColorTabClicked() {
        activeTab = .color
        refreshFromModel()
    }

    @objc private func onAudioTabClicked() {
        activeTab = .audio
        refreshFromModel()
    }

    private func updateColorReadouts(
        exposureOffset: Double,
        shadows: Double = 0.0,
        highlights: Double = 0.0,
        wbTemp: Double,
        wbTint: Double,
        hsvSat: Double,
        conLum: Double,
        conNorm: Double
    ) {
        let ev = exposureOffset * 17.52
        if isColorShiftMode {
            exposureValueLabel.stringValue = String(format: "Δ %+.2f EV (%+.3f)", ev, exposureOffset)
            exposureValueLabel.textColor = abs(exposureOffset) > 0.0005 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            shadowsValueLabel.stringValue = String(format: "Δ%+.0f", shadows)
            shadowsValueLabel.textColor = abs(shadows) > 0.5 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            highlightsValueLabel.stringValue = String(format: "Δ%+.0f", highlights)
            highlightsValueLabel.textColor = abs(highlights) > 0.5 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            wbTempValueLabel.stringValue = String(format: "Δ%+.0f", wbTemp)
            wbTempValueLabel.textColor = abs(wbTemp) > 0.5 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            wbTintValueLabel.stringValue = String(format: "Δ%+.0f", wbTint)
            wbTintValueLabel.textColor = abs(wbTint) > 0.5 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            if LUTEngine.shared.isTemporaryWBSatBoostActive {
                hsvSatValueLabel.stringValue = String(format: "Δ%+.2f× (BOOST ×5)", hsvSat - 1.0)
                hsvSatValueLabel.textColor = .systemOrange
            } else {
                hsvSatValueLabel.stringValue = String(format: "Δ%+.2f×", hsvSat - 1.0)
                hsvSatValueLabel.textColor = abs(hsvSat - 1.0) > 0.01 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)
            }

            conLumValueLabel.stringValue = String(format: "Δ%+.2f×", conLum - 1.0)
            conLumValueLabel.textColor = abs(conLum - 1.0) > 0.005 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            conNormValueLabel.stringValue = String(format: "Δ%+.2f×", conNorm - 1.0)
            conNormValueLabel.textColor = abs(conNorm - 1.0) > 0.005 ? .systemOrange : NSColor(calibratedWhite: 0.72, alpha: 1.0)

            wbSlopeReadoutLabel.stringValue = "Modalità Shift attivo • ogni slider somma un delta"
            return
        }
        exposureValueLabel.stringValue = String(format: "%+.2f EV (%+.3f)", ev, exposureOffset)
        exposureValueLabel.textColor = abs(exposureOffset) > 0.0005 ? .systemCyan : .white

        shadowsValueLabel.stringValue = abs(shadows) > 0.5 ? String(format: "%+.0f", shadows) : "0"
        shadowsValueLabel.textColor = abs(shadows) > 0.5 ? .systemCyan : .white

        highlightsValueLabel.stringValue = abs(highlights) > 0.5 ? String(format: "%+.0f", highlights) : "0"
        highlightsValueLabel.textColor = abs(highlights) > 0.5 ? .systemCyan : .white

        wbTempValueLabel.stringValue = String(format: "%+.0f", wbTemp)
        wbTempValueLabel.textColor = abs(wbTemp) > 0.5 ? .systemCyan : .white

        wbTintValueLabel.stringValue = String(format: "%+.0f", wbTint)
        wbTintValueLabel.textColor = abs(wbTint) > 0.5 ? .systemCyan : .white

        if LUTEngine.shared.isTemporaryWBSatBoostActive {
            hsvSatValueLabel.stringValue = String(format: "%.2f× (BOOST ×5)", max(hsvSat, 5.0))
            hsvSatValueLabel.textColor = .systemOrange
        } else {
            hsvSatValueLabel.stringValue = String(format: "%.2f×", hsvSat)
            hsvSatValueLabel.textColor = abs(hsvSat - 1.0) > 0.01 ? .systemCyan : .white
        }

        conLumValueLabel.stringValue = String(format: "%.2f×", conLum)
        conLumValueLabel.textColor = abs(conLum - 1.0) > 0.005 ? .systemCyan : .white

        conNormValueLabel.stringValue = String(format: "%.2f×", conNorm)
        conNormValueLabel.textColor = abs(conNorm - 1.0) > 0.005 ? .systemCyan : .white

        let s = ClipColorGrade(exposureOffset: exposureOffset, wbTemp: wbTemp, wbTint: wbTint).wbLinearSlope
        wbSlopeReadoutLabel.stringValue = String(format: "Linear AP1 Slope: %.2f • %.2f • %.2f", s.r, s.g, s.b)
    }

    private func updatePropagationButtons() {
        let hasTargets = !activeTargetVideoClipIds.isEmpty
        copyAllColorBtn.isEnabled = hasTargets
        copySubsetColorBtn.isEnabled = hasTargets

        if let entry = ColorGradeClipboard.shared.entry, !entry.isEmpty {
            pasteColorBtn.isEnabled = hasTargets
            pasteColorBtn.title = activeTargetVideoClipIds.count > 1
                ? "Incolla (\(entry.summaryLabel)) su \(activeTargetVideoClipIds.count) clip"
                : "Incolla (\(entry.summaryLabel))"
            pasteColorBtn.isAccentActive = hasTargets
        } else {
            pasteColorBtn.isEnabled = false
            pasteColorBtn.title = "Incolla (appunti vuoti)"
            pasteColorBtn.isAccentActive = false
        }

        for btn in memoryButtons {
            let slot = btn.tag
            if let summary = ColorGradeMemoryBank.shared.summaryText(forSlot: slot) {
                btn.isAccentActive = true
                btn.isEnabled = true
                btn.toolTip = "Memoria \(slot) salvata\n\(summary)\n\n• Click o ⌘\(slot): Incolla su clip selezionate\n• ⌥+Click o ⌥\(slot): Sovrascrivi con clip corrente"
            } else {
                btn.isAccentActive = false
                btn.isEnabled = hasTargets
                btn.toolTip = "Memoria \(slot) vuota\n• ⌥\(slot) o ⌥+Click per salvare la color corrente"
            }
        }
    }

    private func updateReadouts(volumeDb: Double, fadeIn: Double, fadeOut: Double) {
        if volumeDb <= -99.0 {
            volumeValueLabel.stringValue = "−∞ dB"
            volumeValueLabel.textColor = .systemRed
            muteButton.isAccentActive = true
        } else {
            volumeValueLabel.stringValue = String(format: "%+.1f dB", volumeDb)
            volumeValueLabel.textColor = abs(volumeDb) > 0.05 ? .systemCyan : .white
            muteButton.isAccentActive = false
        }
        fadeInValueLabel.stringValue = String(format: "%.2f s", fadeIn)
        fadeInValueLabel.textColor = fadeIn > 0.005 ? .systemCyan : .white
        fadeOutValueLabel.stringValue = String(format: "%.2f s", fadeOut)
        fadeOutValueLabel.textColor = fadeOut > 0.005 ? .systemCyan : .white
    }

    @objc private func onCloseClicked() {
        onCloseRequested?()
    }

    @objc private func onVolumeSliderChanged(_ sender: NSSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let db = sender.doubleValue <= -59.8 ? -100.0 : sender.doubleValue
        model.setAudioProperties(clipIds: activeTargetClipIds, volumeDb: db, notify: false)
        updateReadouts(volumeDb: db, fadeIn: fadeInSlider.doubleValue, fadeOut: fadeOutSlider.doubleValue)
        onLivePreviewChanged?()

        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp {
            onCommittedEdit?("Volume Audio")
        }
    }

    @objc private func onFadeInSliderChanged(_ sender: NSSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let val = sender.doubleValue
        model.setAudioProperties(clipIds: activeTargetClipIds, fadeInSeconds: val, notify: false)
        let currentVol = volumeSlider.doubleValue <= -59.8 ? -100.0 : volumeSlider.doubleValue
        updateReadouts(volumeDb: currentVol, fadeIn: val, fadeOut: fadeOutSlider.doubleValue)
        onLivePreviewChanged?()

        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp {
            onCommittedEdit?("Fade In Audio")
        }
    }

    @objc private func onFadeOutSliderChanged(_ sender: NSSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let val = sender.doubleValue
        model.setAudioProperties(clipIds: activeTargetClipIds, fadeOutSeconds: val, notify: false)
        let currentVol = volumeSlider.doubleValue <= -59.8 ? -100.0 : volumeSlider.doubleValue
        updateReadouts(volumeDb: currentVol, fadeIn: fadeInSlider.doubleValue, fadeOut: val)
        onLivePreviewChanged?()

        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp {
            onCommittedEdit?("Fade Out Audio")
        }
    }

    @objc private func onMuteClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let firstVol = model.resolvedInspectorAudioClips(playhead: currentPlayheadProvider?()).first?.volumeDb ?? 0.0
        let nextVol = firstVol <= -99.0 ? 0.0 : -100.0
        if model.setAudioProperties(clipIds: activeTargetClipIds, volumeDb: nextVol) {
            refreshFromModel()
            onCommittedEdit?(nextVol <= -99.0 ? "Muta Clip Audio" : "Riattiva Audio Clip")
        }
    }

    @objc private func onResetVolumeClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        if model.setAudioProperties(clipIds: activeTargetClipIds, volumeDb: 0.0) {
            refreshFromModel()
            onCommittedEdit?("Ripristina Volume Audio")
        }
    }

    @objc private func onResetFadeInClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        if model.setAudioProperties(clipIds: activeTargetClipIds, fadeInSeconds: 0.0) {
            refreshFromModel()
            onCommittedEdit?("Rimuovi Fade In Audio")
        }
    }

    @objc private func onResetFadeOutClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        if model.setAudioProperties(clipIds: activeTargetClipIds, fadeOutSeconds: 0.0) {
            refreshFromModel()
            onCommittedEdit?("Rimuovi Fade Out Audio")
        }
    }

    @objc private func onSymmetricFadePresetClicked(_ sender: NSButton) {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let sec = Double(sender.tag) / 100.0
        if model.setAudioProperties(clipIds: activeTargetClipIds, fadeInSeconds: sec, fadeOutSeconds: sec) {
            refreshFromModel()
            onCommittedEdit?("Fade Audio \(String(format: "%.1fs", sec))")
        }
    }

    @objc private func onResetAllClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let audioChanged = model.setAudioProperties(clipIds: activeTargetClipIds, volumeDb: 0.0, fadeInSeconds: 0.0, fadeOutSeconds: 0.0)
        let viChanged = model.setVoiceIsolation(clipIds: activeTargetClipIds, resetToDisabled: true)
        if audioChanged || viChanged {
            refreshFromModel()
            onCommittedEdit?("Reset Audio Clip")
        }
    }

    // MARK: - Voice Isolation (AI) Actions

    @objc private func onVoiceIsolationToggleClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let first = model.resolvedInspectorAudioClips(playhead: currentPlayheadProvider?()).first
        let nextEnabled = !(first?.voiceIsolation.isEnabled ?? false)
        if model.setVoiceIsolation(clipIds: activeTargetClipIds, isEnabled: nextEnabled) {
            refreshFromModel()
            onVoiceIsolationChanged?(activeTargetClipIds, false)
            onCommittedEdit?(nextEnabled ? "Attiva Isolamento Vocale" : "Disattiva Isolamento Vocale")
        }
    }

    @objc private func onVoiceIsolationResetClicked() {
        guard let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        if model.setVoiceIsolation(clipIds: activeTargetClipIds, resetToDisabled: true) {
            refreshFromModel()
            onVoiceIsolationChanged?(activeTargetClipIds, false)
            onCommittedEdit?("Reset Isolamento Vocale")
        }
    }

    private func onVoiceIsolationEngineSelected(index: Int) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        guard index >= 0, index < VoiceIsolationEngineMode.allCases.count else { return }
        let selectedEngine = VoiceIsolationEngineMode.allCases[index]
        if model.setVoiceIsolation(clipIds: activeTargetClipIds, engine: selectedEngine) {
            refreshFromModel()
            onVoiceIsolationChanged?(activeTargetClipIds, false)
            onCommittedEdit?("Motore Isolamento Vocale: \(selectedEngine.shortLabel)")
        }
    }

    @objc private func onVoiceIsolationIntensityChanged(_ sender: NSSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetClipIds.isEmpty else { return }
        let pct = max(0.0, min(100.0, sender.doubleValue))
        let intensity = pct / 100.0
        model.setVoiceIsolation(clipIds: activeTargetClipIds, intensity: intensity, notify: false)
        viIntensityValueLabel.stringValue = String(format: "%.0f%%", pct)
        let isEnabled = model.resolvedInspectorAudioClips(playhead: currentPlayheadProvider?()).first?.voiceIsolation.isEnabled ?? false
        viIntensityValueLabel.textColor = (isEnabled && pct > 0.5) ? .systemCyan : .white

        if let ev = NSApp.currentEvent, ev.type == .leftMouseUp {
            onVoiceIsolationChanged?(activeTargetClipIds, false)
            onCommittedEdit?("Intensità Isolamento Vocale")
        } else {
            onLivePreviewChanged?()
        }
    }

    @objc private func onVoiceIsolationActionClicked() {
        guard let model = timelineModel else { return }
        let audioClips = model.resolvedInspectorAudioClips(playhead: currentPlayheadProvider?())
        guard let first = audioClips.first else { return }
        let vi = first.voiceIsolation

        if VoiceIsolationEngine.shared.isDownloadingModel {
            VoiceIsolationEngine.shared.cancelModelDownload()
            refreshVoiceIsolationStatusUI()
            return
        }

        let state = VoiceIsolationEngine.shared.clipState(for: first)
        switch state {
        case .modelMissing:
            VoiceIsolationEngine.shared.startModelDownload()
        case .processing:
            for clip in audioClips {
                VoiceIsolationEngine.shared.cancelProcessing(for: clip)
            }
        case .failed:
            if vi.engine == .deepFilterNet3 && !DeepFilterNet3ModelManager.shared.isModelInstalled {
                VoiceIsolationEngine.shared.startModelDownload()
            } else {
                for clip in audioClips where clip.voiceIsolation.isActive {
                    VoiceIsolationEngine.shared.ensureProcessed(for: clip, forceRecompute: true)
                }
            }
        case .ready:
            for clip in audioClips where clip.voiceIsolation.isActive {
                VoiceIsolationEngine.shared.ensureProcessed(for: clip, forceRecompute: true)
            }
        case .idle:
            for clip in audioClips where clip.voiceIsolation.isActive {
                VoiceIsolationEngine.shared.ensureProcessed(for: clip)
            }
        case .engineUnavailable, .downloadingModel:
            break
        }
        refreshVoiceIsolationStatusUI()
    }

    private func refreshVoiceIsolationStatusUI() {
        guard let model = timelineModel else { return }
        let audioClips = model.resolvedInspectorAudioClips(playhead: currentPlayheadProvider?())
        guard let first = audioClips.first else {
            viStatusLabel.stringValue = ""
            viProgressBar.isHidden = true
            viActionButton.isHidden = true
            return
        }

        let vi = first.voiceIsolation
        let engine = vi.engine

        if let dlProg = VoiceIsolationEngine.shared.modelDownloadProgress {
            viStatusLabel.stringValue = String(format: "Download AI Studio 48 kHz… %.0f%%", dlProg * 100.0)
            viStatusLabel.textColor = .systemOrange
            viProgressBar.doubleValue = dlProg
            viProgressBar.isHidden = false
            viActionButton.title = "Annulla download"
            viActionButton.isAccentActive = false
            viActionButton.isHidden = false
            return
        }

        if engine == .deepFilterNet3 && !DeepFilterNet3ModelManager.shared.isModelInstalled {
            if let err = VoiceIsolationEngine.shared.modelDownloadError {
                viStatusLabel.stringValue = "Download fallito: \(err)"
                viStatusLabel.textColor = .systemRed
            } else {
                viStatusLabel.stringValue = "Modello AI Studio non installato (2.3 MB, una sola volta)."
                viStatusLabel.textColor = .systemOrange
            }
            viProgressBar.isHidden = true
            viActionButton.title = "Scarica AI Studio (2.3 MB)"
            viActionButton.isAccentActive = true
            viActionButton.isHidden = false
            return
        }

        if engine == .appleNeural && !AppleSoundIsolationProcessor.isAvailable {
            viStatusLabel.stringValue = "Apple Neural non disponibile su questo Mac. Usa AI Studio 48 kHz."
            viStatusLabel.textColor = .systemOrange
            viProgressBar.isHidden = true
            viActionButton.isHidden = true
            return
        }

        if !vi.isEnabled {
            viStatusLabel.stringValue = engine == .appleNeural
                ? "Pronto • Nativo Apple Silicon (zero download)"
                : "Pronto • DeepFilterNet3 48 kHz installato"
            viStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
            viProgressBar.isHidden = true
            viActionButton.isHidden = true
            return
        }

        if !vi.isActive {
            viStatusLabel.stringValue = "Intensità a 0% (audio originale)."
            viStatusLabel.textColor = NSColor(calibratedWhite: 0.58, alpha: 1.0)
            viProgressBar.isHidden = true
            viActionButton.isHidden = true
            return
        }

        let state = VoiceIsolationEngine.shared.clipState(for: first)
        switch state {
        case .ready:
            viStatusLabel.stringValue = "Pronto • 48 kHz (\(engine.shortLabel))"
            viStatusLabel.textColor = .systemGreen
            viProgressBar.isHidden = true
            viActionButton.title = "Ricalcola"
            viActionButton.isAccentActive = false
            viActionButton.isHidden = false
        case .processing(let p):
            viStatusLabel.stringValue = String(format: "Isolamento vocale in corso… %.0f%%", p * 100.0)
            viStatusLabel.textColor = .systemOrange
            viProgressBar.doubleValue = p
            viProgressBar.isHidden = false
            viActionButton.title = "Annulla"
            viActionButton.isAccentActive = false
            viActionButton.isHidden = false
        case .downloadingModel(let p):
            viStatusLabel.stringValue = String(format: "Download AI Studio… %.0f%%", p * 100.0)
            viStatusLabel.textColor = .systemOrange
            viProgressBar.doubleValue = p
            viProgressBar.isHidden = false
            viActionButton.title = "Annulla download"
            viActionButton.isAccentActive = false
            viActionButton.isHidden = false
        case .modelMissing:
            viStatusLabel.stringValue = "Modello AI Studio non installato (2.3 MB)."
            viStatusLabel.textColor = .systemOrange
            viProgressBar.isHidden = true
            viActionButton.title = "Scarica AI Studio (2.3 MB)"
            viActionButton.isAccentActive = true
            viActionButton.isHidden = false
        case .engineUnavailable(let reason):
            viStatusLabel.stringValue = reason
            viStatusLabel.textColor = .systemOrange
            viProgressBar.isHidden = true
            viActionButton.isHidden = true
        case .failed(let message):
            viStatusLabel.stringValue = "Errore: \(message)"
            viStatusLabel.textColor = .systemRed
            viProgressBar.isHidden = true
            viActionButton.title = "Riprova"
            viActionButton.isAccentActive = true
            viActionButton.isHidden = false
        case .idle:
            viStatusLabel.stringValue = "In coda di analisi… (riproduzione audio originale)"
            viStatusLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
            viProgressBar.isHidden = true
            viActionButton.title = "Analizza ora"
            viActionButton.isAccentActive = false
            viActionButton.isHidden = false
        }
    }

    // MARK: - Video Color Actions

    @objc private func onVectorscopeToggleClicked() {
        VectorscopeEngine.shared.isVisible.toggle()
        refreshVectorscopeCardLayout()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onVectorscopeZoomClicked() {
        VectorscopeEngine.shared.zoom2x.toggle()
        refreshVectorscopeCardLayout()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onToggleAutoWBSatBoostClicked() {
        LUTEngine.shared.autoSatBoostOnWB.toggle()
        autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB
        if !LUTEngine.shared.autoSatBoostOnWB {
            LUTEngine.shared.endTemporaryWBSatBoost()
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
        }
    }

    private func updateColorReadoutsFromSliders() {
        updateColorReadouts(
            exposureOffset: exposureSlider.doubleValue,
            shadows: shadowsSlider.doubleValue,
            highlights: highlightsSlider.doubleValue,
            wbTemp: wbTempSlider.doubleValue,
            wbTint: wbTintSlider.doubleValue,
            hsvSat: hsvSatSlider.doubleValue,
            conLum: conLumSlider.doubleValue,
            conNorm: conNormSlider.doubleValue
        )
    }

    @objc private func onColorModeAbsClicked() {
        isColorShiftMode = false
        shiftBaseGrades.removeAll()
        refreshFromModel()
    }

    @objc private func onColorModeShiftClicked() {
        isColorShiftMode = true
        shiftBaseGrades.removeAll()
        refreshFromModel()
    }

    private func ensureShiftBaseGradesSnapshot() -> [UUID: ClipColorGrade] {
        if !shiftBaseGrades.isEmpty { return shiftBaseGrades }
        guard let model = timelineModel else { return [:] }
        let idSet = Set(activeTargetVideoClipIds)
        var snap: [UUID: ClipColorGrade] = [:]
        for track in model.videoTracks {
            for clip in track.clips where idSet.contains(clip.id) {
                snap[clip.id] = clip.colorGrade
            }
        }
        shiftBaseGrades = snap
        return snap
    }

    @objc private func onShadowsSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, shadowsDelta: sender.doubleValue, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, shadows: sender.doubleValue, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onHighlightsSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, highlightsDelta: sender.doubleValue, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, highlights: sender.doubleValue, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    private func updateAutoColorButtons() {
        let hasTargets = !activeTargetVideoClipIds.isEmpty
        let busy = (autoColorTask != nil)
        autoColorBtn.isEnabled = hasTargets && !busy
        setMatchRefBtn.isEnabled = hasTargets && !busy
        if let ref = matchReferenceClip {
            setMatchRefBtn.isAccentActive = true
            setMatchRefBtn.toolTip = "Riferimento stanza attuale: \(ref.mediaItem.name). Clicca per sostituirlo con la clip corrente."
            applyMatchBtn.isEnabled = hasTargets && !busy
        } else {
            setMatchRefBtn.isAccentActive = false
            setMatchRefBtn.toolTip = "Memorizza la clip corrente (con il suo grade) come riferimento per la stanza"
            applyMatchBtn.isEnabled = false
        }
        autoColorIntensityLabel.stringValue = String(format: "%.0f%%", autoColorIntensitySlider.doubleValue * 100.0)
    }

    @objc private func onAutoColorIntensityChanged(_ sender: VisionSlider) {
        autoColorIntensityLabel.stringValue = String(format: "%.0f%%", sender.doubleValue * 100.0)
    }

    private func resolvedTargetVideoClips() -> [TimelineClip] {
        guard let model = timelineModel else { return [] }
        let idSet = Set(activeTargetVideoClipIds)
        var found: [TimelineClip] = []
        for track in model.videoTracks {
            for clip in track.clips where idSet.contains(clip.id) {
                found.append(clip)
            }
        }
        return found
    }

    @objc private func onSetMatchReferenceClicked() {
        guard let first = resolvedTargetVideoClips().first else { return }
        matchReferenceClip = first
        autoColorStatusLabel.isHidden = false
        autoColorStatusLabel.textColor = .systemCyan
        autoColorStatusLabel.stringValue = "Rif. stanza: \(first.mediaItem.name)"
        updateAutoColorButtons()
        DebugLogger.shared.log("Clip di riferimento stanza impostata: \(first.mediaItem.name)", level: .info)
    }

    @objc private func onRunAutoColorClicked() {
        guard autoColorTask == nil, let model = timelineModel else { return }
        let targets = resolvedTargetVideoClips()
        guard !targets.isEmpty else { return }

        let opts = AutoColorEngine.Options(
            intensity: autoColorIntensitySlider.doubleValue,
            includeExposure: true,
            includeWB: true,
            includeTone: true,
            protectFaces: true
        )

        autoColorStatusLabel.isHidden = false
        autoColorStatusLabel.textColor = .systemCyan
        autoColorStatusLabel.stringValue = "Analisi 0/\(targets.count)..."
        updateAutoColorButtons()

        autoColorTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = await AutoColorEngine.runAutoColor(clips: targets, options: opts) { cur, total, name in
                DispatchQueue.main.async {
                    self?.autoColorStatusLabel.stringValue = "Auto \(cur)/\(total): \(name)"
                }
            }
            await MainActor.run {
                guard let self = self else { return }
                self.autoColorTask = nil
                var changedIds: [UUID] = []
                for rec in result.recommendations where rec.skippedReason == nil {
                    let g = rec.grade
                    if model.setVideoColorProperties(
                        clipIds: [rec.clipId],
                        exposureOffset: g.exposureOffset,
                        shadows: g.shadows,
                        highlights: g.highlights,
                        wbTemp: g.wbTemp,
                        wbTint: g.wbTint,
                        notify: false
                    ) {
                        changedIds.append(rec.clipId)
                    }
                }
                if !changedIds.isEmpty {
                    model.onModelChanged?()
                    self.onLiveColorPreviewChanged?(changedIds)
                    self.refreshFromModel()
                    (self.onCommittedColorEdit ?? self.onCommittedEdit)?("Auto-Color (\(changedIds.count) clip)")
                }
                let faceNote = result.faceAnchoredCount > 0 ? " • \(result.faceAnchoredCount) volti" : ""
                let lowNote = result.lowConfidenceCount > 0 ? " • \(result.lowConfidenceCount) caute" : ""
                self.autoColorStatusLabel.textColor = changedIds.isEmpty ? .systemOrange : .systemGreen
                self.autoColorStatusLabel.stringValue = String(format: "Auto OK: %d clip (%.1fs)%@%@", changedIds.count, result.elapsedSeconds, faceNote, lowNote)
                self.updateAutoColorButtons()
                DebugLogger.shared.log(self.autoColorStatusLabel.stringValue, level: .info)
            }
        }
    }

    @objc private func onApplyRoomMatchClicked() {
        guard autoColorTask == nil, let model = timelineModel, let refClip = matchReferenceClip else { return }
        // Use the live version of the reference clip from the model if still present, so recent tweaks are included
        let liveRef: TimelineClip = model.videoTracks.lazy.flatMap(\.clips).first(where: { $0.id == refClip.id }) ?? refClip
        let targets = resolvedTargetVideoClips().filter { $0.id != liveRef.id }
        guard !targets.isEmpty else {
            autoColorStatusLabel.isHidden = false
            autoColorStatusLabel.textColor = .systemOrange
            autoColorStatusLabel.stringValue = "Seleziona altre clip da allineare al riferimento."
            return
        }

        let opts = AutoColorEngine.Options(
            intensity: autoColorIntensitySlider.doubleValue,
            includeExposure: true,
            includeWB: true,
            includeTone: false,
            protectFaces: true
        )

        autoColorStatusLabel.isHidden = false
        autoColorStatusLabel.textColor = .systemCyan
        autoColorStatusLabel.stringValue = "Match 0/\(targets.count)..."
        updateAutoColorButtons()

        autoColorTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = await AutoColorEngine.runRoomMatch(referenceClip: liveRef, targetClips: targets, options: opts) { cur, total, name in
                DispatchQueue.main.async {
                    self?.autoColorStatusLabel.stringValue = "Match \(cur)/\(total): \(name)"
                }
            }
            await MainActor.run {
                guard let self = self else { return }
                self.autoColorTask = nil
                var changedIds: [UUID] = []
                for rec in result.recommendations where rec.skippedReason == nil {
                    let g = rec.grade
                    if model.setVideoColorProperties(
                        clipIds: [rec.clipId],
                        exposureOffset: g.exposureOffset,
                        wbTemp: g.wbTemp,
                        wbTint: g.wbTint,
                        notify: false
                    ) {
                        changedIds.append(rec.clipId)
                    }
                }
                if !changedIds.isEmpty {
                    model.onModelChanged?()
                    self.onLiveColorPreviewChanged?(changedIds)
                    self.refreshFromModel()
                    (self.onCommittedColorEdit ?? self.onCommittedEdit)?("Match Stanza (\(changedIds.count) clip)")
                }
                let faceNote = result.faceAnchoredCount > 0 ? " • \(result.faceAnchoredCount) volti" : ""
                self.autoColorStatusLabel.textColor = changedIds.isEmpty ? .systemOrange : .systemGreen
                self.autoColorStatusLabel.stringValue = String(format: "Match OK: %d clip → %@ (%.1fs)%@", changedIds.count, liveRef.mediaItem.name, result.elapsedSeconds, faceNote)
                self.updateAutoColorButtons()
                DebugLogger.shared.log(self.autoColorStatusLabel.stringValue, level: .info)
            }
        }
    }

    private func commitColorSliderEnd(_ title: String) {
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        let wasShift = isColorShiftMode
        if wasShift {
            shiftBaseGrades.removeAll()
        }
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
        let label = wasShift ? "Shift \(title) (\(activeTargetVideoClipIds.count) clip)" : title
        (onCommittedColorEdit ?? onCommittedEdit)?(label)
        if wasShift {
            refreshFromModel()
        }
    }

    private func endWBSatBoostAndCommit(_ title: String) {
        let wasBoosted = LUTEngine.shared.isTemporaryWBSatBoostActive
        if wasBoosted {
            LUTEngine.shared.endTemporaryWBSatBoost()
            updateColorReadoutsFromSliders()
        }
        let wasShift = isColorShiftMode
        if wasShift {
            shiftBaseGrades.removeAll()
        }
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
        let label = wasShift ? "Shift \(title) (\(activeTargetVideoClipIds.count) clip)" : title
        (onCommittedColorEdit ?? onCommittedEdit)?(label)
        if wasShift {
            refreshFromModel()
        }
    }

    @objc private func onExposureSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let exp = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, exposureDelta: exp, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, exposureOffset: exp, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onWBTempSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if sender.isTrackingDrag && LUTEngine.shared.autoSatBoostOnWB {
            LUTEngine.shared.beginTemporaryWBSatBoost(for: activeTargetVideoClipIds)
        } else if !sender.isTrackingDrag && LUTEngine.shared.isTemporaryWBSatBoostActive {
            LUTEngine.shared.endTemporaryWBSatBoost()
        }
        let temp = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, wbTempDelta: temp, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTemp: temp, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onWBTintSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if sender.isTrackingDrag && LUTEngine.shared.autoSatBoostOnWB {
            LUTEngine.shared.beginTemporaryWBSatBoost(for: activeTargetVideoClipIds)
        } else if !sender.isTrackingDrag && LUTEngine.shared.isTemporaryWBSatBoostActive {
            LUTEngine.shared.endTemporaryWBSatBoost()
        }
        let tint = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, wbTintDelta: tint, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTint: tint, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onHSVSatSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let sat = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, hsvSatDelta: sat - 1.0, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, hsvSaturation: sat, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onConLumSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let conL = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, contrastLumDelta: conL - 1.0, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastLum: conL, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onConNormSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let conN = sender.doubleValue
        if isColorShiftMode {
            let base = ensureShiftBaseGradesSnapshot()
            model.applyColorGradeDelta(baseGrades: base, contrastNormDelta: conN - 1.0, notify: false)
        } else {
            model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastNorm: conN, notify: false)
        }
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onResetExposureClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, exposureOffset: 0.0, shadows: 0.0, highlights: 0.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Esposizione e Ombre/Luci")
        }
    }

    @objc private func onResetWBAllClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTemp: 0.0, wbTint: 0.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Bilanciamento Bianco")
        }
    }

    @objc private func onResetHSVSatClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, hsvSaturation: 1.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Saturazione HSV")
        }
    }

    @objc private func onResetConLumClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastLum: 1.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Contrasto Luminosity")
        }
    }

    @objc private func onResetConNormClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastNorm: 1.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Contrasto Normale")
        }
    }

    @objc private func onResetColorClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        LUTEngine.shared.endTemporaryWBSatBoost()
        if model.setVideoColorProperties(
            clipIds: activeTargetVideoClipIds,
            exposureOffset: 0.0,
            shadows: 0.0,
            highlights: 0.0,
            wbTemp: 0.0,
            wbTint: 0.0,
            contrastLum: 1.0,
            contrastNorm: 1.0,
            hsvSaturation: 1.0
        ) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Reset Colore Clip")
        }
    }

    // MARK: - Color Propagation Copy / Paste

    private func currentGradeSnapshotForCopy() -> ClipColorGrade {
        ClipColorGrade(
            exposureOffset: exposureSlider.doubleValue,
            shadows: shadowsSlider.doubleValue,
            highlights: highlightsSlider.doubleValue,
            wbTemp: wbTempSlider.doubleValue,
            wbTint: wbTintSlider.doubleValue,
            contrastLum: conLumSlider.doubleValue,
            contrastNorm: conNormSlider.doubleValue,
            hsvSaturation: hsvSatSlider.doubleValue
        )
    }

    @objc private func onCopyAllColorClicked() {
        guard !activeTargetVideoClipIds.isEmpty else { return }
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: true, includeTone: true, includeWB: true, includeContrast: true, includeSaturation: true)
        DebugLogger.shared.log("Copiati tutti gli attributi colore (EXP + SH/HI + WB + CON + SAT).", level: .info)
    }

    @objc private func onCopySubsetColorClicked(_ sender: NSView) {
        guard !activeTargetVideoClipIds.isEmpty else { return }
        let menu = NSMenu()
        let items: [(String, Selector)] = [
            ("Copia solo Esposizione (EXP)", #selector(onCopyOnlyExposure)),
            ("Copia solo Ombre / Luci (SH/HI)", #selector(onCopyOnlyTone)),
            ("Copia solo WB (Temp + Tinta)", #selector(onCopyOnlyWB)),
            ("Copia solo Saturazione (HSV)", #selector(onCopyOnlySaturation)),
            ("Copia solo Contrasto (Lum + Norm)", #selector(onCopyOnlyContrast)),
            ("Copia Tutto", #selector(onCopyAllColorClicked))
        ]
        for (title, sel) in items {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func onCopyOnlyExposure() {
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: true, includeTone: false, includeWB: false, includeContrast: false, includeSaturation: false)
        DebugLogger.shared.log("Copiata Esposizione negli appunti colore.", level: .info)
    }

    @objc private func onCopyOnlyTone() {
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: false, includeTone: true, includeWB: false, includeContrast: false, includeSaturation: false)
        DebugLogger.shared.log("Copiati Ombre e Luci negli appunti colore.", level: .info)
    }

    @objc private func onCopyOnlyWB() {
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: false, includeWB: true, includeContrast: false, includeSaturation: false)
        DebugLogger.shared.log("Copiati WB Temp + Tinta negli appunti colore.", level: .info)
    }

    @objc private func onCopyOnlySaturation() {
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: false, includeWB: false, includeContrast: false, includeSaturation: true)
        DebugLogger.shared.log("Copiata Saturazione HSV negli appunti colore.", level: .info)
    }

    @objc private func onCopyOnlyContrast() {
        let g = currentGradeSnapshotForCopy()
        ColorGradeClipboard.shared.copy(from: g, includeExposure: false, includeWB: false, includeContrast: true, includeSaturation: false)
        DebugLogger.shared.log("Copiato Contrasto (Lum + Norm) negli appunti colore.", level: .info)
    }

    @objc private func onPasteColorClicked() {
        guard let model = timelineModel else { return }
        guard let entry = ColorGradeClipboard.shared.entry, !entry.isEmpty else {
            DebugLogger.shared.log("Appunti colore vuoti: usa prima Copia Tutto o Copia ▾.", level: .warning)
            return
        }
        guard !activeTargetVideoClipIds.isEmpty else {
            DebugLogger.shared.log("Seleziona almeno una clip video in timeline o griglia prima di incollare.", level: .warning)
            return
        }
        let ids = activeTargetVideoClipIds
        if model.applyColorGradeClipboard(entry, to: ids) {
            onLiveColorPreviewChanged?(ids)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Incolla Colore (\(entry.summaryLabel)) su \(ids.count) clip")
            DebugLogger.shared.log("Incollato \(entry.summaryLabel) su \(ids.count) clip video.", level: .info)
        } else {
            DebugLogger.shared.log("Nessuna variazione incollata (valori già identici o traccia bloccata 🔒).", level: .info)
        }
    }

    @objc private func onColorMemoryButtonClicked(_ sender: NSButton) {
        let slot = sender.tag
        guard (1...6).contains(slot) else { return }
        let isOptionHeld = NSEvent.modifierFlags.contains(.option)

        if isOptionHeld {
            guard !activeTargetVideoClipIds.isEmpty else { return }
            let snapshot = currentGradeSnapshotForCopy()
            ColorGradeMemoryBank.shared.save(snapshot, toSlot: slot)
            let summary = ColorGradeMemoryBank.shared.summaryText(forSlot: slot) ?? ""
            DebugLogger.shared.log("Memoria Colore \(slot) salvata: \(summary)", level: .info)
            return
        }

        guard let model = timelineModel, let grade = ColorGradeMemoryBank.shared.grade(forSlot: slot) else {
            DebugLogger.shared.log("Memoria Colore \(slot) vuota: premi ⌥\(slot) o ⌥+Click per salvarla.", level: .warning)
            return
        }
        guard !activeTargetVideoClipIds.isEmpty else {
            DebugLogger.shared.log("Seleziona una o più clip video per applicare Memoria \(slot).", level: .warning)
            return
        }
        let ids = activeTargetVideoClipIds
        let entry = ColorGradeClipboard.Entry(
            exposureOffset: grade.exposureOffset,
            shadows: grade.shadows,
            highlights: grade.highlights,
            wbTemp: grade.wbTemp,
            wbTint: grade.wbTint,
            contrastLum: grade.contrastLum,
            contrastNorm: grade.contrastNorm,
            hsvSaturation: grade.hsvSaturation,
            summaryLabel: "Mem \(slot)"
        )
        if model.applyColorGradeClipboard(entry, to: ids) {
            onLiveColorPreviewChanged?(ids)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Incolla Memoria Colore \(slot) su \(ids.count) clip")
            DebugLogger.shared.log("Incollata Memoria Colore \(slot) su \(ids.count) clip video.", level: .info)
        } else {
            DebugLogger.shared.log("Memoria Colore \(slot) già applicata (nessuna modifica o traccia bloccata 🔒).", level: .info)
        }
    }

    // MARK: - Resolve Automation Actions

    @objc private func onResolveColorConfigChanged() {
        var cfg = DaVinciResolveBridge.colorConfig
        cfg.isEnabled = (resolveColorEnableCheck.state == .on)
        cfg.colorGroupName = resolveGroupField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        DaVinciResolveBridge.colorConfig = cfg
        refreshResolveConfigCard()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        onResolveColorConfigChanged()
    }

    @objc private func onChooseDRXClicked() {
        let panel = NSOpenPanel()
        panel.title = "Seleziona PowerGrade DaVinci Resolve (.drx)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = []
        if let drx = DaVinciResolveBridge.colorConfig.drxPath {
            panel.directoryURL = URL(fileURLWithPath: drx).deletingLastPathComponent()
        }
        let applyChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            guard url.pathExtension.lowercased() == "drx" else {
                DebugLogger.shared.log("Seleziona un file .drx valido esportato da DaVinci Resolve.", level: .warning)
                return
            }
            var cfg = DaVinciResolveBridge.colorConfig
            cfg.drxPath = url.path
            cfg.isEnabled = true
            DaVinciResolveBridge.colorConfig = cfg
            self?.refreshResolveConfigCard()
        }
        if let win = view.window {
            panel.beginSheetModal(for: win, completionHandler: applyChoice)
        } else {
            applyChoice(panel.runModal())
        }
    }

    @objc private func onClearDRXClicked() {
        var cfg = DaVinciResolveBridge.colorConfig
        cfg.drxPath = nil
        DaVinciResolveBridge.colorConfig = cfg
        refreshResolveConfigCard()
    }

    // MARK: - Video Inspector (Transform, Scaling, Crop & Hybrid Slot)

    private var currentVideoSlot: TimelineResolutionSlot {
        guard let model = timelineModel, model.isHybridMode else { return .primary }
        return model.activeEditingSlot
    }

    private func makeVideoCard(title: String) -> (card: NSView, body: NSStackView) {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center
        card.addSubview(titleLbl)

        let body = NSStackView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        card.addSubview(body)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            titleLbl.leadingAnchor.constraint(greaterThanOrEqualTo: card.leadingAnchor, constant: 10),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -10),

            body.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])
        return (card, body)
    }

    private func makeCompactSliderRow(
        label: String,
        valueLabel: NSTextField,
        slider: VisionSlider,
        resetButton: FlatButton,
        extraButton: FlatButton? = nil,
        action: Selector,
        commitTitle: String,
        resetAction: Selector
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: label)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        lbl.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        row.addSubview(lbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.alignment = .right
        row.addSubview(valueLabel)

        resetButton.translatesAutoresizingMaskIntoConstraints = false
        resetButton.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        resetButton.target = self
        resetButton.action = resetAction
        row.addSubview(resetButton)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = action
        slider.onDragEnded = { [weak self] in
            self?.commitVideoTransformEnd(commitTitle)
        }
        slider.onDoubleClickReset = { [weak self] _ in
            guard let self = self else { return }
            self.perform(resetAction)
        }
        row.addSubview(slider)

        var constraints: [NSLayoutConstraint] = [
            lbl.topAnchor.constraint(equalTo: row.topAnchor),
            lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),

            resetButton.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
            resetButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            resetButton.widthAnchor.constraint(equalToConstant: 20),
            resetButton.heightAnchor.constraint(equalToConstant: 18),

            slider.topAnchor.constraint(equalTo: lbl.bottomAnchor, constant: 4),
            slider.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            slider.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ]

        if let extra = extraButton {
            extra.translatesAutoresizingMaskIntoConstraints = false
            extra.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            row.addSubview(extra)
            constraints.append(contentsOf: [
                extra.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
                extra.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -4),
                extra.heightAnchor.constraint(equalToConstant: 18),
                valueLabel.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
                valueLabel.trailingAnchor.constraint(equalTo: extra.leadingAnchor, constant: -6)
            ])
        } else {
            constraints.append(contentsOf: [
                valueLabel.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
                valueLabel.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -6)
            ])
        }

        NSLayoutConstraint.activate(constraints)
        return row
    }

    private func setupVideoControls() {
        // 1) Hybrid Resolution Indicator (read-only badge: follows whichever pane is active in the Viewer)
        hybridSlotCard.translatesAutoresizingMaskIntoConstraints = false
        hybridSlotCard.wantsLayer = true
        hybridSlotCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        hybridSlotCard.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.35).cgColor
        hybridSlotCard.layer?.borderWidth = 1.0
        hybridSlotCard.layer?.cornerRadius = 6

        videoSlotR1Btn.translatesAutoresizingMaskIntoConstraints = false
        videoSlotR1Btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        videoSlotR1Btn.isEnabled = false
        videoSlotR1Btn.isBoxless = true
        videoSlotR1Btn.activeTintColor = .systemCyan
        hybridSlotCard.addSubview(videoSlotR1Btn)

        NSLayoutConstraint.activate([
            videoSlotR1Btn.topAnchor.constraint(equalTo: hybridSlotCard.topAnchor, constant: 6),
            videoSlotR1Btn.leadingAnchor.constraint(equalTo: hybridSlotCard.leadingAnchor, constant: 10),
            videoSlotR1Btn.trailingAnchor.constraint(equalTo: hybridSlotCard.trailingAnchor, constant: -10),
            videoSlotR1Btn.bottomAnchor.constraint(equalTo: hybridSlotCard.bottomAnchor, constant: -6),
            videoSlotR1Btn.heightAnchor.constraint(equalToConstant: 20)
        ])

        // Helper: truly collapsible card using a vertical NSStackView so hiding `body` shrinks the card height cleanly!
        func makeCollapsibleVideoCard(
            title: String,
            toggleBtn: FlatButton,
            resetBtn: FlatButton,
            isExpanded: Bool,
            toggleAction: Selector,
            resetAction: Selector,
            resetToolTip: String
        ) -> (card: NSView, body: NSStackView) {
            let card = NSView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.wantsLayer = true
            card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
            card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
            card.layer?.borderWidth = 1.0
            card.layer?.cornerRadius = 6

            let header = NSView()
            header.translatesAutoresizingMaskIntoConstraints = false

            toggleBtn.translatesAutoresizingMaskIntoConstraints = false
            toggleBtn.title = ""
            toggleBtn.image = Lucide.template(isExpanded ? .chevronDown : .chevronRight, size: 12)
            toggleBtn.imagePosition = .imageOnly
            toggleBtn.isBoxless = true
            toggleBtn.target = self
            toggleBtn.action = toggleAction
            header.addSubview(toggleBtn)

            let titleLbl = NSTextField(labelWithString: title)
            titleLbl.translatesAutoresizingMaskIntoConstraints = false
            titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
            titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
            titleLbl.alignment = .center
            header.addSubview(titleLbl)

            resetBtn.translatesAutoresizingMaskIntoConstraints = false
            styleResetIconButton(resetBtn, toolTip: resetToolTip)
            resetBtn.target = self
            resetBtn.action = resetAction
            header.addSubview(resetBtn)

            NSLayoutConstraint.activate([
                header.heightAnchor.constraint(equalToConstant: 24),
                toggleBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                toggleBtn.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 6),
                toggleBtn.widthAnchor.constraint(equalToConstant: 18),
                toggleBtn.heightAnchor.constraint(equalToConstant: 18),

                titleLbl.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                titleLbl.centerXAnchor.constraint(equalTo: header.centerXAnchor),
                titleLbl.leadingAnchor.constraint(greaterThanOrEqualTo: toggleBtn.trailingAnchor, constant: 4),
                titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: resetBtn.leadingAnchor, constant: -4),

                resetBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                resetBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
                resetBtn.widthAnchor.constraint(equalToConstant: 20),
                resetBtn.heightAnchor.constraint(equalToConstant: 18)
            ])

            let body = NSStackView()
            body.translatesAutoresizingMaskIntoConstraints = false
            body.orientation = .vertical
            body.alignment = .leading
            body.spacing = 6
            body.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 9, right: 10)
            body.isHidden = !isExpanded

            let outerStack = NSStackView(views: [header, body])
            outerStack.translatesAutoresizingMaskIntoConstraints = false
            outerStack.orientation = .vertical
            outerStack.alignment = .leading
            outerStack.spacing = 0
            outerStack.detachesHiddenViews = true
            card.addSubview(outerStack)

            NSLayoutConstraint.activate([
                outerStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 2),
                outerStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                outerStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                outerStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -2),
                header.widthAnchor.constraint(equalTo: outerStack.widthAnchor),
                body.widthAnchor.constraint(equalTo: outerStack.widthAnchor)
            ])
            return (card, body)
        }

        // Helper: labeled compact numeric scrubber pair on one row
        func makePairedFieldRow(
            leftLabel: String,
            leftField: InspectorNumberField,
            middleView: NSView? = nil,
            rightLabel: String,
            rightField: InspectorNumberField
        ) -> NSView {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false

            let lLbl = NSTextField(labelWithString: leftLabel)
            lLbl.translatesAutoresizingMaskIntoConstraints = false
            lLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
            lLbl.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
            row.addSubview(lLbl)

            leftField.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(leftField)

            let rLbl = NSTextField(labelWithString: rightLabel)
            rLbl.translatesAutoresizingMaskIntoConstraints = false
            rLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
            rLbl.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
            row.addSubview(rLbl)

            rightField.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(rightField)

            var c: [NSLayoutConstraint] = [
                row.heightAnchor.constraint(equalToConstant: 22),
                lLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                lLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                lLbl.widthAnchor.constraint(equalToConstant: 44),

                leftField.leadingAnchor.constraint(equalTo: lLbl.trailingAnchor, constant: 4),
                leftField.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                leftField.heightAnchor.constraint(equalToConstant: 20),

                rightField.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                rightField.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                rightField.heightAnchor.constraint(equalToConstant: 20),
                rightField.widthAnchor.constraint(equalTo: leftField.widthAnchor),

                rLbl.trailingAnchor.constraint(equalTo: rightField.leadingAnchor, constant: -4),
                rLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                rLbl.widthAnchor.constraint(equalToConstant: 22)
            ]
            rLbl.alignment = .center

            if let mid = middleView {
                mid.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(mid)
                c.append(contentsOf: [
                    mid.leadingAnchor.constraint(equalTo: leftField.trailingAnchor, constant: 4),
                    mid.trailingAnchor.constraint(equalTo: rLbl.leadingAnchor, constant: -4),
                    mid.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                    mid.widthAnchor.constraint(equalToConstant: 18),
                    mid.heightAnchor.constraint(equalToConstant: 18)
                ])
            } else {
                c.append(rLbl.leadingAnchor.constraint(greaterThanOrEqualTo: leftField.trailingAnchor, constant: 8))
            }
            NSLayoutConstraint.activate(c)
            return row
        }

        // 1b) Segment-wise Orientation Card (shared across R1 & R2, decoupled from Rotation)
        let orientationCard = NSView()
        orientationCard.translatesAutoresizingMaskIntoConstraints = false
        orientationCard.wantsLayer = true
        orientationCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        orientationCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        orientationCard.layer?.borderWidth = 1.0
        orientationCard.layer?.cornerRadius = 6

        let orientLbl = orientTitleLabel
        orientLbl.translatesAutoresizingMaskIntoConstraints = false
        orientLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        orientLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        orientationCard.addSubview(orientLbl)

        let orientRow = NSStackView(views: orientationBtns)
        orientRow.translatesAutoresizingMaskIntoConstraints = false
        orientRow.orientation = .horizontal
        orientRow.distribution = .fillEqually
        orientRow.spacing = 4
        for (idx, btn) in orientationBtns.enumerated() {
            btn.tag = idx
            btn.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            btn.activeTintColor = .systemCyan
            btn.toolTip = "Orientamento dello spezzone (coerente tra R1 e R2, slegato da Rotazione e Media Pool)"
            btn.target = self
            btn.action = #selector(onSegmentOrientationClicked(_:))
        }
        orientationCard.addSubview(orientRow)

        NSLayoutConstraint.activate([
            orientLbl.topAnchor.constraint(equalTo: orientationCard.topAnchor, constant: 7),
            orientLbl.leadingAnchor.constraint(equalTo: orientationCard.leadingAnchor, constant: 10),
            orientLbl.trailingAnchor.constraint(equalTo: orientationCard.trailingAnchor, constant: -10),

            orientRow.topAnchor.constraint(equalTo: orientLbl.bottomAnchor, constant: 6),
            orientRow.leadingAnchor.constraint(equalTo: orientationCard.leadingAnchor, constant: 10),
            orientRow.trailingAnchor.constraint(equalTo: orientationCard.trailingAnchor, constant: -10),
            orientRow.bottomAnchor.constraint(equalTo: orientationCard.bottomAnchor, constant: -8),
            orientRow.heightAnchor.constraint(equalToConstant: 22)
        ])

        // 2) Scaling Card (Single row: "Scaling" | dropdown | borderless reset icon)
        let scalingCard = NSView()
        scalingCard.translatesAutoresizingMaskIntoConstraints = false
        scalingCard.wantsLayer = true
        scalingCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        scalingCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        scalingCard.layer?.borderWidth = 1.0
        scalingCard.layer?.cornerRadius = 6

        let scalingLbl = NSTextField(labelWithString: "Scaling")
        scalingLbl.translatesAutoresizingMaskIntoConstraints = false
        scalingLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        scalingLbl.textColor = NSColor(calibratedWhite: 0.80, alpha: 1.0)
        scalingCard.addSubview(scalingLbl)

        scalingDropdown.translatesAutoresizingMaskIntoConstraints = false
        for mode in ClipScalingMode.allCases {
            scalingDropdown.addItem(withTitle: mode.displayName)
        }
        scalingDropdown.onSelectionChanged = { [weak self] idx, _ in
            self?.onScalingModeSelected(index: idx)
        }
        scalingCard.addSubview(scalingDropdown)

        resetScalingBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetScalingBtn, toolTip: "Ripristina scaling predefinito")
        resetScalingBtn.target = self
        resetScalingBtn.action = #selector(onResetScalingClicked)
        scalingCard.addSubview(resetScalingBtn)

        NSLayoutConstraint.activate([
            scalingLbl.leadingAnchor.constraint(equalTo: scalingCard.leadingAnchor, constant: 10),
            scalingLbl.centerYAnchor.constraint(equalTo: scalingCard.centerYAnchor),
            scalingLbl.widthAnchor.constraint(equalToConstant: 46),

            scalingDropdown.leadingAnchor.constraint(equalTo: scalingLbl.trailingAnchor, constant: 6),
            scalingDropdown.trailingAnchor.constraint(equalTo: resetScalingBtn.leadingAnchor, constant: -4),
            scalingDropdown.topAnchor.constraint(equalTo: scalingCard.topAnchor, constant: 7),
            scalingDropdown.bottomAnchor.constraint(equalTo: scalingCard.bottomAnchor, constant: -7),
            scalingDropdown.heightAnchor.constraint(equalToConstant: 22),

            resetScalingBtn.trailingAnchor.constraint(equalTo: scalingCard.trailingAnchor, constant: -6),
            resetScalingBtn.centerYAnchor.constraint(equalTo: scalingCard.centerYAnchor),
            resetScalingBtn.widthAnchor.constraint(equalToConstant: 20),
            resetScalingBtn.heightAnchor.constraint(equalToConstant: 18)
        ])

        // 3) Collapsible Transform Card (no sliders, paired X/Y, no -90/+90 quick buttons)
        let (transformCard, transformBody) = makeCollapsibleVideoCard(
            title: "TRASFORMAZIONE",
            toggleBtn: transformToggleBtn,
            resetBtn: resetTransformAllBtn,
            isExpanded: isTransformSectionExpanded,
            toggleAction: #selector(onToggleTransformSectionClicked),
            resetAction: #selector(onResetTransformSectionClicked),
            resetToolTip: "Azzera Trasformazione"
        )
        self.transformBodyView = transformBody

        zoomLinkBtn.title = ""
        zoomLinkBtn.image = Lucide.template(.link, size: 11)
        zoomLinkBtn.imagePosition = .imageOnly
        zoomLinkBtn.isBoxless = true
        zoomLinkBtn.activeTintColor = .systemCyan
        zoomLinkBtn.toolTip = "Collega/Scollega Zoom X e Y"
        zoomLinkBtn.target = self
        zoomLinkBtn.action = #selector(onToggleZoomLinkClicked)

        zoomXField.onValueChanged = { [weak self] v in self?.onZoomXChanged(v) }
        zoomXField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Zoom") }
        zoomYField.onValueChanged = { [weak self] v in self?.onZoomYChanged(v) }
        zoomYField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Zoom") }
        posXField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.positionX = v } }
        posXField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Posizione") }
        posYField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.positionY = v } }
        posYField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Posizione") }
        rotField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.rotationDegrees = v } }
        rotField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Rotazione") }
        anchorXField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.anchorX = v } }
        anchorXField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Anchor") }
        anchorYField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.anchorY = v } }
        anchorYField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Anchor") }

        let zoomPairRow = makePairedFieldRow(leftLabel: "Zoom X", leftField: zoomXField, middleView: zoomLinkBtn, rightLabel: "Y", rightField: zoomYField)
        let posPairRow = makePairedFieldRow(leftLabel: "Pos X", leftField: posXField, rightLabel: "Y", rightField: posYField)

        let rotRow = NSView()
        rotRow.translatesAutoresizingMaskIntoConstraints = false
        let rotLbl = NSTextField(labelWithString: "Rotazione")
        rotLbl.translatesAutoresizingMaskIntoConstraints = false
        rotLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        rotLbl.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
        rotField.translatesAutoresizingMaskIntoConstraints = false
        rotRow.addSubview(rotLbl)
        rotRow.addSubview(rotField)
        NSLayoutConstraint.activate([
            rotRow.heightAnchor.constraint(equalToConstant: 21),
            rotLbl.leadingAnchor.constraint(equalTo: rotRow.leadingAnchor),
            rotLbl.centerYAnchor.constraint(equalTo: rotRow.centerYAnchor),
            rotField.trailingAnchor.constraint(equalTo: rotRow.trailingAnchor),
            rotField.centerYAnchor.constraint(equalTo: rotRow.centerYAnchor),
            rotField.heightAnchor.constraint(equalToConstant: 20),
            rotField.widthAnchor.constraint(equalToConstant: 78)
        ])

        let anchorPairRow = makePairedFieldRow(leftLabel: "Anchor X", leftField: anchorXField, rightLabel: "Y", rightField: anchorYField)

        flipHBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        flipVBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        flipHBtn.target = self
        flipHBtn.action = #selector(onFlipHClicked)
        flipVBtn.target = self
        flipVBtn.action = #selector(onFlipVClicked)
        let flipRow = NSStackView(views: [flipHBtn, flipVBtn])
        flipRow.translatesAutoresizingMaskIntoConstraints = false
        flipRow.orientation = .horizontal
        flipRow.distribution = .fillEqually
        flipRow.spacing = 6

        // Embed Orientation, Scaling & Perspective INSIDE TRASFORMAZIONE card
        for view in [orientationCard, scalingCard, zoomPairRow, posPairRow, rotRow, anchorPairRow, flipRow, makePerspectiveCard()] {
            transformBody.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: transformBody.widthAnchor, constant: -20).isActive = true
        }
        flipRow.heightAnchor.constraint(equalToConstant: 22).isActive = true

        // 4) Collapsible Crop Card (title "RITAGLIO", no "CROP %", no sliders)
        let (cropCard, cropBody) = makeCollapsibleVideoCard(
            title: "RITAGLIO",
            toggleBtn: cropToggleBtn,
            resetBtn: resetCropAllBtn,
            isExpanded: isCropSectionExpanded,
            toggleAction: #selector(onToggleCropSectionClicked),
            resetAction: #selector(onResetCropAllClicked),
            resetToolTip: "Azzera Ritaglio"
        )
        self.cropBodyView = cropBody

        cropLeftField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.cropLeft = v } }
        cropLeftField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Ritaglio") }
        cropRightField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.cropRight = v } }
        cropRightField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Ritaglio") }
        cropTopField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.cropTop = v } }
        cropTopField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Ritaglio") }
        cropBottomField.onValueChanged = { [weak self] v in self?.mutateVideoTransformLive { $0.cropBottom = v } }
        cropBottomField.onEditEnded = { [weak self] _ in self?.commitVideoTransformEnd("Modifica Ritaglio") }

        let cropLRRow = makePairedFieldRow(leftLabel: "Sx", leftField: cropLeftField, rightLabel: "Dx", rightField: cropRightField)
        let cropTBRow = makePairedFieldRow(leftLabel: "Alto", leftField: cropTopField, rightLabel: "Basso", rightField: cropBottomField)
        for view in [cropLRRow, cropTBRow] {
            cropBody.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: cropBody.widthAnchor, constant: -20).isActive = true
        }

        // 5) Dynamic Zoom Card
        let dynamicZoomCard = makeDynamicZoomCard()

        // 6) Stabilization Card
        let stabCard = makeStabilizationCard()

        // 7) Propagation Card (single row of 3 icon-only buttons: Copy, Paste, Reset)
        let (propCard, propBody) = makeVideoCard(title: "PROPAGAZIONE TRASFORMAZIONE")
        copyTransformBtn.title = ""
        copyTransformBtn.image = Lucide.template(.copy, size: 13)
        copyTransformBtn.imagePosition = .imageOnly
        copyTransformBtn.toolTip = "Copia trasformazione"
        copyTransformBtn.target = self
        copyTransformBtn.action = #selector(onCopyTransformClicked)

        pasteTransformBtn.title = ""
        pasteTransformBtn.image = Lucide.template(.clipboardPaste, size: 13)
        pasteTransformBtn.imagePosition = .imageOnly
        pasteTransformBtn.toolTip = "Incolla trasformazione"
        pasteTransformBtn.target = self
        pasteTransformBtn.action = #selector(onPasteTransformClicked)

        resetVideoTransformBtn.title = ""
        resetVideoTransformBtn.image = Lucide.template(.rotateCcw, size: 13)
        resetVideoTransformBtn.imagePosition = .imageOnly
        resetVideoTransformBtn.toolTip = "Reset trasformazione video"
        resetVideoTransformBtn.target = self
        resetVideoTransformBtn.action = #selector(onResetVideoTransformClicked)

        let cpRow = NSStackView(views: [copyTransformBtn, pasteTransformBtn, resetVideoTransformBtn])
        cpRow.translatesAutoresizingMaskIntoConstraints = false
        cpRow.orientation = .horizontal
        cpRow.distribution = .fillEqually
        cpRow.spacing = 6

        propBody.addArrangedSubview(cpRow)
        cpRow.widthAnchor.constraint(equalTo: propBody.widthAnchor).isActive = true
        cpRow.heightAnchor.constraint(equalToConstant: 24).isActive = true

        for card in [hybridSlotCard, transformCard, dynamicZoomCard, cropCard, stabCard, propCard] {
            videoControlsStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: videoControlsStack.widthAnchor).isActive = true
        }
    }

    private func makePerspectiveCard() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: "PROSPETTIVA")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        card.addSubview(titleLbl)

        perspectiveAutoBtn.translatesAutoresizingMaskIntoConstraints = false
        perspectiveAutoBtn.title = ""
        perspectiveAutoBtn.image = Lucide.template(.wandSparkles, size: 12)
        perspectiveAutoBtn.imagePosition = .imageOnly
        perspectiveAutoBtn.isBoxless = true
        perspectiveAutoBtn.toolTip = "Auto-livellamento su primo frame (linee verticali/orizzontali + rotazione) su tutte le clip selezionate"
        perspectiveAutoBtn.target = self
        perspectiveAutoBtn.action = #selector(onPerspectiveAutoClicked)
        card.addSubview(perspectiveAutoBtn)

        perspectiveResetBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(perspectiveResetBtn, toolTip: "Ripristina Pitch/Yaw")
        perspectiveResetBtn.target = self
        perspectiveResetBtn.action = #selector(onPerspectiveResetClicked)
        card.addSubview(perspectiveResetBtn)

        let pLbl = NSTextField(labelWithString: "Pitch")
        pLbl.translatesAutoresizingMaskIntoConstraints = false
        pLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        pLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(pLbl)

        perspectivePitchSlider.translatesAutoresizingMaskIntoConstraints = false
        perspectivePitchSlider.isContinuous = true
        perspectivePitchSlider.isBipolar = true
        perspectivePitchSlider.target = self
        perspectivePitchSlider.action = #selector(onPerspectivePitchChanged(_:))
        perspectivePitchSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Prospettiva Pitch")
        }
        perspectivePitchSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitPerspectiveSliderEnd("Ripristina Pitch")
        }
        card.addSubview(perspectivePitchSlider)

        perspectivePitchLabel.translatesAutoresizingMaskIntoConstraints = false
        perspectivePitchLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        perspectivePitchLabel.alignment = .right
        card.addSubview(perspectivePitchLabel)

        let yLbl = NSTextField(labelWithString: "Yaw")
        yLbl.translatesAutoresizingMaskIntoConstraints = false
        yLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        yLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(yLbl)

        perspectiveYawSlider.translatesAutoresizingMaskIntoConstraints = false
        perspectiveYawSlider.isContinuous = true
        perspectiveYawSlider.isBipolar = true
        perspectiveYawSlider.target = self
        perspectiveYawSlider.action = #selector(onPerspectiveYawChanged(_:))
        perspectiveYawSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Prospettiva Yaw")
        }
        perspectiveYawSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitPerspectiveSliderEnd("Ripristina Yaw")
        }
        card.addSubview(perspectiveYawSlider)

        perspectiveYawLabel.translatesAutoresizingMaskIntoConstraints = false
        perspectiveYawLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        perspectiveYawLabel.alignment = .right
        card.addSubview(perspectiveYawLabel)

        perspectiveAutoZoomCheck.translatesAutoresizingMaskIntoConstraints = false
        perspectiveAutoZoomCheck.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        perspectiveAutoZoomCheck.target = self
        perspectiveAutoZoomCheck.action = #selector(onPerspectiveAutoZoomToggled)
        card.addSubview(perspectiveAutoZoomCheck)

        perspectiveStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        perspectiveStatusLabel.font = NSFont.systemFont(ofSize: 9.0, weight: .regular)
        perspectiveStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        perspectiveStatusLabel.lineBreakMode = .byTruncatingMiddle
        card.addSubview(perspectiveStatusLabel)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            perspectiveResetBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            perspectiveResetBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            perspectiveResetBtn.widthAnchor.constraint(equalToConstant: 20),
            perspectiveResetBtn.heightAnchor.constraint(equalToConstant: 18),

            perspectiveAutoBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            perspectiveAutoBtn.trailingAnchor.constraint(equalTo: perspectiveResetBtn.leadingAnchor, constant: -4),
            perspectiveAutoBtn.widthAnchor.constraint(equalToConstant: 20),
            perspectiveAutoBtn.heightAnchor.constraint(equalToConstant: 18),

            pLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            pLbl.centerYAnchor.constraint(equalTo: perspectivePitchSlider.centerYAnchor),
            pLbl.widthAnchor.constraint(equalToConstant: 32),

            perspectivePitchSlider.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
            perspectivePitchSlider.leadingAnchor.constraint(equalTo: pLbl.trailingAnchor, constant: 4),
            perspectivePitchSlider.trailingAnchor.constraint(equalTo: perspectivePitchLabel.leadingAnchor, constant: -4),
            perspectivePitchSlider.heightAnchor.constraint(equalToConstant: 16),

            perspectivePitchLabel.centerYAnchor.constraint(equalTo: perspectivePitchSlider.centerYAnchor),
            perspectivePitchLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            perspectivePitchLabel.widthAnchor.constraint(equalToConstant: 34),

            yLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            yLbl.centerYAnchor.constraint(equalTo: perspectiveYawSlider.centerYAnchor),
            yLbl.widthAnchor.constraint(equalToConstant: 32),

            perspectiveYawSlider.topAnchor.constraint(equalTo: perspectivePitchSlider.bottomAnchor, constant: 6),
            perspectiveYawSlider.leadingAnchor.constraint(equalTo: yLbl.trailingAnchor, constant: 4),
            perspectiveYawSlider.trailingAnchor.constraint(equalTo: perspectiveYawLabel.leadingAnchor, constant: -4),
            perspectiveYawSlider.heightAnchor.constraint(equalToConstant: 16),

            perspectiveYawLabel.centerYAnchor.constraint(equalTo: perspectiveYawSlider.centerYAnchor),
            perspectiveYawLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            perspectiveYawLabel.widthAnchor.constraint(equalToConstant: 34),

            perspectiveAutoZoomCheck.topAnchor.constraint(equalTo: perspectiveYawSlider.bottomAnchor, constant: 6),
            perspectiveAutoZoomCheck.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),

            perspectiveStatusLabel.centerYAnchor.constraint(equalTo: perspectiveAutoZoomCheck.centerYAnchor),
            perspectiveStatusLabel.leadingAnchor.constraint(equalTo: perspectiveAutoZoomCheck.trailingAnchor, constant: 6),
            perspectiveStatusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            perspectiveAutoZoomCheck.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        ])

        return card
    }

    private func makeDynamicZoomCard() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: "DYNAMIC ZOOM")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        card.addSubview(titleLbl)

        dynamicZoomToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomToggleBtn.title = ""
        dynamicZoomToggleBtn.image = Lucide.template(.power, size: 12)
        dynamicZoomToggleBtn.imagePosition = .imageOnly
        dynamicZoomToggleBtn.isBoxless = true
        dynamicZoomToggleBtn.activeTintColor = .systemRed
        dynamicZoomToggleBtn.toolTip = "Attiva/Disattiva Dynamic Zoom"
        dynamicZoomToggleBtn.target = self
        dynamicZoomToggleBtn.action = #selector(onDynamicZoomToggleClicked)
        card.addSubview(dynamicZoomToggleBtn)

        dynamicZoomResetBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(dynamicZoomResetBtn, toolTip: "Ripristina Dynamic Zoom")
        dynamicZoomResetBtn.target = self
        dynamicZoomResetBtn.action = #selector(onDynamicZoomResetClicked)
        card.addSubview(dynamicZoomResetBtn)

        let zLbl = NSTextField(labelWithString: "Zoom")
        zLbl.translatesAutoresizingMaskIntoConstraints = false
        zLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        zLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(zLbl)

        dynamicZoomScaleSlider.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomScaleSlider.isContinuous = true
        dynamicZoomScaleSlider.isBipolar = false
        dynamicZoomScaleSlider.toolTip = "Zoom finale (>1.00 = Zoom In, <1.00 = Zoom Out)"
        dynamicZoomScaleSlider.target = self
        dynamicZoomScaleSlider.action = #selector(onDynamicZoomScaleChanged(_:))
        dynamicZoomScaleSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Dynamic Zoom")
        }
        card.addSubview(dynamicZoomScaleSlider)

        dynamicZoomScaleLabel.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomScaleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        dynamicZoomScaleLabel.alignment = .right
        card.addSubview(dynamicZoomScaleLabel)

        let sLbl = NSTextField(labelWithString: "Vel.")
        sLbl.translatesAutoresizingMaskIntoConstraints = false
        sLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        sLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(sLbl)

        dynamicZoomSpeedSlider.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomSpeedSlider.isContinuous = true
        dynamicZoomSpeedSlider.toolTip = "Velocità/progressione del Dynamic Zoom sulla durata della clip"
        dynamicZoomSpeedSlider.target = self
        dynamicZoomSpeedSlider.action = #selector(onDynamicZoomSpeedChanged(_:))
        dynamicZoomSpeedSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Velocità Dynamic Zoom")
        }
        card.addSubview(dynamicZoomSpeedSlider)

        dynamicZoomSpeedLabel.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomSpeedLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        dynamicZoomSpeedLabel.alignment = .right
        card.addSubview(dynamicZoomSpeedLabel)

        let eLbl = NSTextField(labelWithString: "Curva")
        eLbl.translatesAutoresizingMaskIntoConstraints = false
        eLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .medium)
        eLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(eLbl)

        dynamicZoomEasePopUp.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomEasePopUp.setItems(["Lineare", "Morbida (Ease)"])
        dynamicZoomEasePopUp.target = self
        dynamicZoomEasePopUp.action = #selector(onDynamicZoomEaseChanged)
        card.addSubview(dynamicZoomEasePopUp)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            dynamicZoomResetBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            dynamicZoomResetBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            dynamicZoomResetBtn.widthAnchor.constraint(equalToConstant: 20),
            dynamicZoomResetBtn.heightAnchor.constraint(equalToConstant: 18),

            dynamicZoomToggleBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            dynamicZoomToggleBtn.trailingAnchor.constraint(equalTo: dynamicZoomResetBtn.leadingAnchor, constant: -4),
            dynamicZoomToggleBtn.widthAnchor.constraint(equalToConstant: 20),
            dynamicZoomToggleBtn.heightAnchor.constraint(equalToConstant: 18),

            zLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            zLbl.centerYAnchor.constraint(equalTo: dynamicZoomScaleSlider.centerYAnchor),
            zLbl.widthAnchor.constraint(equalToConstant: 36),

            dynamicZoomScaleSlider.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
            dynamicZoomScaleSlider.leadingAnchor.constraint(equalTo: zLbl.trailingAnchor, constant: 4),
            dynamicZoomScaleSlider.trailingAnchor.constraint(equalTo: dynamicZoomScaleLabel.leadingAnchor, constant: -4),
            dynamicZoomScaleSlider.heightAnchor.constraint(equalToConstant: 16),

            dynamicZoomScaleLabel.centerYAnchor.constraint(equalTo: dynamicZoomScaleSlider.centerYAnchor),
            dynamicZoomScaleLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            dynamicZoomScaleLabel.widthAnchor.constraint(equalToConstant: 34),

            sLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            sLbl.centerYAnchor.constraint(equalTo: dynamicZoomSpeedSlider.centerYAnchor),
            sLbl.widthAnchor.constraint(equalToConstant: 36),

            dynamicZoomSpeedSlider.topAnchor.constraint(equalTo: dynamicZoomScaleSlider.bottomAnchor, constant: 6),
            dynamicZoomSpeedSlider.leadingAnchor.constraint(equalTo: sLbl.trailingAnchor, constant: 4),
            dynamicZoomSpeedSlider.trailingAnchor.constraint(equalTo: dynamicZoomSpeedLabel.leadingAnchor, constant: -4),
            dynamicZoomSpeedSlider.heightAnchor.constraint(equalToConstant: 16),

            dynamicZoomSpeedLabel.centerYAnchor.constraint(equalTo: dynamicZoomSpeedSlider.centerYAnchor),
            dynamicZoomSpeedLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            dynamicZoomSpeedLabel.widthAnchor.constraint(equalToConstant: 34),

            eLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            eLbl.centerYAnchor.constraint(equalTo: dynamicZoomEasePopUp.centerYAnchor),
            eLbl.widthAnchor.constraint(equalToConstant: 36),

            dynamicZoomEasePopUp.topAnchor.constraint(equalTo: dynamicZoomSpeedSlider.bottomAnchor, constant: 6),
            dynamicZoomEasePopUp.leadingAnchor.constraint(equalTo: eLbl.trailingAnchor, constant: 4),
            dynamicZoomEasePopUp.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            dynamicZoomEasePopUp.heightAnchor.constraint(equalToConstant: 20),
            dynamicZoomEasePopUp.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8)
        ])

        return card
    }

    @objc private func onSegmentOrientationClicked(_ sender: NSButton) {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let cases = ClipOrientation.allCases
        let idx = sender.tag
        guard idx >= 0 && idx < cases.count else { return }
        let orient = cases[idx]
        let count = model.setClipOrientation(ids: Set(activeTargetVideoClipIds), orientation: orient)
        if count > 0 {
            refreshFromModel()
            // Rebuild composition so both R1 and R2 update immediately (orientation is baked in gradedSources)
            onCommittedEdit?("Orientamento Spezzone (\(orient.degrees)°)")
        }
    }

    private func commitPerspectiveSliderEnd(_ title: String) {
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveTransformPreviewChanged?(activeTargetVideoClipIds, currentVideoSlot)
        (onCommittedTransformEdit ?? onCommittedEdit)?(title)
    }

    @objc private func onPerspectivePitchChanged(_ sender: VisionSlider) {
        mutateVideoTransformLive { $0.perspectivePitch = sender.doubleValue }
    }

    @objc private func onPerspectiveYawChanged(_ sender: VisionSlider) {
        mutateVideoTransformLive { $0.perspectiveYaw = sender.doubleValue }
    }

    @objc private func onPerspectiveAutoZoomToggled() {
        let on = perspectiveAutoZoomCheck.state == .on
        mutateAndCommitVideoTransform(title: on ? "Attiva Auto-Zoom Prospettiva" : "Disattiva Auto-Zoom Prospettiva") {
            $0.autoPerspectiveZoom = on
        }
    }

    @objc private func onPerspectiveResetClicked() {
        mutateAndCommitVideoTransform(title: "Ripristina Prospettiva") {
            $0.perspectivePitch = 0.0
            $0.perspectiveYaw = 0.0
        }
    }

    @objc private func onPerspectiveAutoClicked() {
        guard perspectiveAutoTask == nil, let model = timelineModel else { return }
        let clips = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?())
        guard !clips.isEmpty else { return }
        let slot = currentVideoSlot
        perspectiveAutoBtn.isEnabled = false
        perspectiveStatusLabel.stringValue = "Analisi 0/\(clips.count)..."
        perspectiveStatusLabel.textColor = .systemCyan

        perspectiveAutoTask = Task.detached(priority: .userInitiated) { [weak self] in
            let suggestions = await PerspectiveAutoLevelEngine.analyzeBatch(clips: clips) { cur, total, _ in
                DispatchQueue.main.async {
                    self?.perspectiveStatusLabel.stringValue = "\(cur)/\(total)..."
                }
            }
            await MainActor.run {
                guard let self = self else { return }
                self.perspectiveAutoTask = nil
                self.perspectiveAutoBtn.isEnabled = true
                var changedIds: [UUID] = []
                for s in suggestions where s.confidence >= 0.12 {
                    let changed = model.setVideoTransform(clipIds: [s.clipId], slot: slot, notify: false) {
                        $0.rotationDegrees = s.rotationDegrees
                        $0.perspectivePitch = s.perspectivePitch
                        $0.perspectiveYaw = s.perspectiveYaw
                        $0.autoPerspectiveZoom = true
                    }
                    if changed { changedIds.append(s.clipId) }
                }
                if !changedIds.isEmpty {
                    model.onModelChanged?()
                    self.onLiveTransformPreviewChanged?(changedIds, slot)
                    self.refreshFromModel()
                    (self.onCommittedTransformEdit ?? self.onCommittedEdit)?("Auto-Prospettiva (\(changedIds.count) clip)")
                }
                self.perspectiveStatusLabel.textColor = changedIds.isEmpty ? .systemOrange : .systemGreen
                self.perspectiveStatusLabel.stringValue = changedIds.isEmpty ? "Già dritte" : "OK (\(changedIds.count))"
            }
        }
    }

    @objc private func onDynamicZoomToggleClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let first = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?()).first
        let cur = first.map { model.resolvedTransform(for: $0, slot: currentVideoSlot).dynamicZoomEnabled } ?? false
        mutateAndCommitVideoTransform(title: !cur ? "Attiva Dynamic Zoom" : "Disattiva Dynamic Zoom") {
            $0.dynamicZoomEnabled = !cur
        }
    }

    @objc private func onDynamicZoomScaleChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoTransformLive {
            $0.dynamicZoomEnabled = true
            $0.dynamicZoomScale = v
        }
    }

    @objc private func onDynamicZoomSpeedChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoTransformLive { $0.dynamicZoomSpeed = v }
    }

    @objc private func onDynamicZoomEaseChanged() {
        let ease = dynamicZoomEasePopUp.selectedIndex == 0 ? 0 : 1
        mutateAndCommitVideoTransform(title: "Curva Dynamic Zoom") {
            $0.dynamicZoomEase = ease
        }
    }

    @objc private func onDynamicZoomResetClicked() {
        mutateAndCommitVideoTransform(title: "Ripristina Dynamic Zoom") {
            $0.dynamicZoomEnabled = false
            $0.dynamicZoomScale = 1.08
            $0.dynamicZoomSpeed = 1.0
            $0.dynamicZoomEase = 1
        }
    }

    private func updateVideoReadouts(from t: ClipTransform) {
        if !zoomXField.isScrubbing { zoomXField.value = t.zoomX }
        if !zoomYField.isScrubbing { zoomYField.value = t.zoomY }
        if !posXField.isScrubbing { posXField.value = t.positionX }
        if !posYField.isScrubbing { posYField.value = t.positionY }
        if !rotField.isScrubbing { rotField.value = t.rotationDegrees }
        if !anchorXField.isScrubbing { anchorXField.value = t.anchorX }
        if !anchorYField.isScrubbing { anchorYField.value = t.anchorY }
        if !cropLeftField.isScrubbing { cropLeftField.value = t.cropLeft }
        if !cropRightField.isScrubbing { cropRightField.value = t.cropRight }
        if !cropTopField.isScrubbing { cropTopField.value = t.cropTop }
        if !cropBottomField.isScrubbing { cropBottomField.value = t.cropBottom }

        if !perspectivePitchSlider.isTrackingDrag { perspectivePitchSlider.doubleValue = t.perspectivePitch }
        perspectivePitchLabel.stringValue = String(format: "%+.1f°", t.perspectivePitch)
        perspectivePitchLabel.textColor = abs(t.perspectivePitch) > 0.05 ? .systemCyan : .white
        if !perspectiveYawSlider.isTrackingDrag { perspectiveYawSlider.doubleValue = t.perspectiveYaw }
        perspectiveYawLabel.stringValue = String(format: "%+.1f°", t.perspectiveYaw)
        perspectiveYawLabel.textColor = abs(t.perspectiveYaw) > 0.05 ? .systemCyan : .white
        perspectiveAutoZoomCheck.state = t.autoPerspectiveZoom ? .on : .off

        dynamicZoomToggleBtn.title = ""
        dynamicZoomToggleBtn.image = Lucide.template(.power, size: 12)
        dynamicZoomToggleBtn.isAccentActive = t.dynamicZoomEnabled
        if !dynamicZoomScaleSlider.isTrackingDrag { dynamicZoomScaleSlider.doubleValue = t.dynamicZoomScale }
        let dzPct = (t.dynamicZoomScale - 1.0) * 100.0
        dynamicZoomScaleLabel.stringValue = String(format: "%+.0f%%", dzPct)
        dynamicZoomScaleLabel.textColor = t.dynamicZoomEnabled ? .systemCyan : .white
        if !dynamicZoomSpeedSlider.isTrackingDrag { dynamicZoomSpeedSlider.doubleValue = t.dynamicZoomSpeed }
        dynamicZoomSpeedLabel.stringValue = String(format: "%.2f×", t.dynamicZoomSpeed)
        dynamicZoomSpeedLabel.textColor = abs(t.dynamicZoomSpeed - 1.0) > 0.02 ? .systemCyan : .white
        dynamicZoomEasePopUp.selectItem(at: t.dynamicZoomEase == 0 ? 0 : 1)
    }

    private func updateTransformClipboardButtons() {
        let hasTarget = !activeTargetVideoClipIds.isEmpty
        let hasClip = VideoTransformClipboard.shared.storedTransform != nil
        copyTransformBtn.isEnabled = hasTarget
        pasteTransformBtn.isEnabled = hasTarget && hasClip
        pasteTransformBtn.isAccentActive = hasTarget && hasClip
    }

    private func mutateVideoTransformLive(_ mutate: (inout ClipTransform) -> Void) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let slot = currentVideoSlot
        model.setVideoTransform(clipIds: activeTargetVideoClipIds, slot: slot, notify: false, mutate)
        if let firstId = activeTargetVideoClipIds.first,
           let first = model.videoTracks.flatMap(\.clips).first(where: { $0.id == firstId }) {
            updateVideoReadouts(from: model.resolvedTransform(for: first, slot: slot))
        }
        onLiveTransformPreviewChanged?(activeTargetVideoClipIds, slot)
    }

    private func mutateAndCommitVideoTransform(title: String, _ mutate: (inout ClipTransform) -> Void) {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let slot = currentVideoSlot
        if model.setVideoTransform(clipIds: activeTargetVideoClipIds, slot: slot, mutate) {
            onLiveTransformPreviewChanged?(activeTargetVideoClipIds, slot)
            refreshFromModel()
            (onCommittedTransformEdit ?? onCommittedEdit)?(title)
        }
    }

    private func commitVideoTransformEnd(_ title: String) {
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveTransformPreviewChanged?(activeTargetVideoClipIds, currentVideoSlot)
        (onCommittedTransformEdit ?? onCommittedEdit)?(title)
    }

    @objc private func onVideoSlotR1Clicked() {
        guard let model = timelineModel, model.isHybridMode, model.activeEditingSlot != .primary else { return }
        model.activeEditingSlot = .primary
        refreshFromModel()
        onHybridEditingSlotChanged?(.primary)
    }

    @objc private func onVideoSlotR2Clicked() {
        guard let model = timelineModel, model.isHybridMode, model.activeEditingSlot != .secondary else { return }
        model.activeEditingSlot = .secondary
        refreshFromModel()
        onHybridEditingSlotChanged?(.secondary)
    }

    @objc private func onCopyCrossSlotClicked() {
        guard let model = timelineModel, model.isHybridMode, !activeTargetVideoClipIds.isEmpty else { return }
        let src = model.activeEditingSlot
        let dst: TimelineResolutionSlot = (src == .primary) ? .secondary : .primary
        if model.copyVideoTransformBetweenSlots(clipIds: activeTargetVideoClipIds, from: src, to: dst) {
            onLiveTransformPreviewChanged?(activeTargetVideoClipIds, dst)
            refreshFromModel()
            (onCommittedTransformEdit ?? onCommittedEdit)?("Copia Trasformazione \(src.shortTag) → \(dst.shortTag)")
        }
    }

    private func onScalingModeSelected(index: Int) {
        guard !isRefreshingUI, index >= 0 && index < ClipScalingMode.allCases.count else { return }
        let chosen = ClipScalingMode.allCases[index]
        mutateAndCommitVideoTransform(title: "Scaling \(chosen.shortLabel)") { $0.scalingMode = chosen }
    }

    @objc private func onResetScalingClicked() {
        guard let model = timelineModel else { return }
        let defScaling: ClipScalingMode = (currentVideoSlot == .primary) ? .fit : model.secondaryDefaultScaling
        mutateAndCommitVideoTransform(title: "Ripristina Scaling") { $0.scalingMode = defScaling }
    }

    @objc private func onToggleTransformSectionClicked() {
        isTransformSectionExpanded.toggle()
        transformBodyView?.isHidden = !isTransformSectionExpanded
        transformToggleBtn.image = Lucide.template(isTransformSectionExpanded ? .chevronDown : .chevronRight, size: 12)
    }

    @objc private func onResetTransformSectionClicked() {
        mutateAndCommitVideoTransform(title: "Azzera Trasformazione") { t in
            t.zoomX = 1.0
            t.zoomY = 1.0
            t.positionX = 0.0
            t.positionY = 0.0
            t.rotationDegrees = 0.0
            t.anchorX = 0.0
            t.anchorY = 0.0
            t.flipHorizontal = false
            t.flipVertical = false
        }
    }

    @objc private func onToggleCropSectionClicked() {
        isCropSectionExpanded.toggle()
        cropBodyView?.isHidden = !isCropSectionExpanded
        cropToggleBtn.image = Lucide.template(isCropSectionExpanded ? .chevronDown : .chevronRight, size: 12)
    }

    @objc private func onToggleZoomLinkClicked() {
        mutateAndCommitVideoTransform(title: "Collega/Scollega Zoom") { t in
            t.linkZoom.toggle()
            if t.linkZoom {
                t.zoomY = t.zoomX
            }
        }
    }

    private func onZoomXChanged(_ v: Double) {
        mutateVideoTransformLive { t in
            t.zoomX = v
            if t.linkZoom { t.zoomY = v }
        }
    }

    private func onZoomYChanged(_ v: Double) {
        mutateVideoTransformLive { t in
            t.zoomY = v
            if t.linkZoom { t.zoomX = v }
        }
    }

    @objc private func onFlipHClicked() {
        mutateAndCommitVideoTransform(title: "Flip Orizzontale") { $0.flipHorizontal.toggle() }
    }

    @objc private func onFlipVClicked() {
        mutateAndCommitVideoTransform(title: "Flip Verticale") { $0.flipVertical.toggle() }
    }

    @objc private func onResetCropAllClicked() {
        mutateAndCommitVideoTransform(title: "Azzera Ritaglio") { t in
            t.cropLeft = 0.0
            t.cropRight = 0.0
            t.cropTop = 0.0
            t.cropBottom = 0.0
        }
    }

    @objc private func onCopyTransformClicked() {
        guard let model = timelineModel, let firstId = activeTargetVideoClipIds.first,
              let clip = model.videoTracks.flatMap(\.clips).first(where: { $0.id == firstId }) else { return }
        VideoTransformClipboard.shared.copy(model.resolvedTransform(for: clip, slot: currentVideoSlot))
        updateTransformClipboardButtons()
        DebugLogger.shared.log("Trasformazione video copiata negli appunti (\(currentVideoSlot.shortTag)).", level: .info)
    }

    @objc private func onPasteTransformClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty,
              let copied = VideoTransformClipboard.shared.storedTransform else { return }
        let slot = currentVideoSlot
        if model.applyVideoTransform(copied, to: activeTargetVideoClipIds, slot: slot) {
            onLiveTransformPreviewChanged?(activeTargetVideoClipIds, slot)
            refreshFromModel()
            (onCommittedTransformEdit ?? onCommittedEdit)?("Incolla Trasformazione Video")
        }
    }

    @objc private func onResetVideoTransformClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let slot = currentVideoSlot
        if model.resetVideoTransform(clipIds: activeTargetVideoClipIds, slot: slot) {
            onLiveTransformPreviewChanged?(activeTargetVideoClipIds, slot)
            refreshFromModel()
            (onCommittedTransformEdit ?? onCommittedEdit)?("Reset Trasformazione Video")
        }
    }

    // MARK: - Video Stabilization (Pro) Card & Actions

    private func makeStabilizationSliderRow(
        label: String,
        valueLabel: NSTextField,
        slider: VisionSlider,
        resetButton: FlatButton,
        action: Selector,
        commitTitle: String,
        resetAction: Selector
    ) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: label)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        lbl.textColor = NSColor(calibratedWhite: 0.76, alpha: 1.0)
        row.addSubview(lbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.alignment = .right
        row.addSubview(valueLabel)

        resetButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetButton, toolTip: "Ripristina \(label)")
        resetButton.target = self
        resetButton.action = resetAction
        row.addSubview(resetButton)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = action
        slider.onDragEnded = { [weak self] in
            self?.commitVideoStabilizationEnd(commitTitle)
        }
        slider.onDoubleClickReset = { [weak self] _ in
            guard let self = self else { return }
            self.perform(resetAction)
        }
        row.addSubview(slider)

        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: row.topAnchor),
            lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),

            resetButton.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
            resetButton.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            resetButton.widthAnchor.constraint(equalToConstant: 20),
            resetButton.heightAnchor.constraint(equalToConstant: 16),

            valueLabel.centerYAnchor.constraint(equalTo: lbl.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -4),

            slider.topAnchor.constraint(equalTo: lbl.bottomAnchor, constant: 3),
            slider.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            slider.heightAnchor.constraint(equalToConstant: 18),
            slider.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        return row
    }

    private func makeStabilizationCard() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        card.layer?.cornerRadius = 6
        card.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1

        let titleLbl = NSTextField(labelWithString: "STABILIZZAZIONE")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center
        card.addSubview(titleLbl)

        stabToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        stabToggleBtn.title = ""
        stabToggleBtn.image = Lucide.template(.power, size: 12)
        stabToggleBtn.imagePosition = .imageOnly
        stabToggleBtn.isBoxless = true
        stabToggleBtn.activeTintColor = .systemRed
        stabToggleBtn.toolTip = "Attiva/disattiva stabilizzazione video non distruttiva"
        stabToggleBtn.target = self
        stabToggleBtn.action = #selector(onStabToggleClicked)
        card.addSubview(stabToggleBtn)

        stabResetBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(stabResetBtn, toolTip: "Ripristina e disattiva stabilizzazione")
        stabResetBtn.target = self
        stabResetBtn.action = #selector(onStabResetClicked)
        card.addSubview(stabResetBtn)

        let body = NSStackView()
        body.translatesAutoresizingMaskIntoConstraints = false
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 6
        card.addSubview(body)

        // Modalità: 4 blocks on the same row with Lucide icons
        stabModeButtons.removeAll()
        let modeSpecs: [(VideoStabilizationMode, LucideIcon, String)] = [
            (.perspective, .move3d, "Perspective (8-DoF)"),
            (.similarity, .angle, "Similarity (4-DoF)"),
            (.translation, .move, "Translation (2-DoF)"),
            (.meshFlowPro, .sparkles, "MeshFlow Pro (Anti-Jello)")
        ]
        var modeBtns: [FlatButton] = []
        for (idx, spec) in modeSpecs.enumerated() {
            let btn = FlatButton(title: "")
            btn.image = Lucide.template(spec.1, size: 13.5)
            btn.imagePosition = .imageOnly
            btn.toolTip = spec.2
            btn.tag = idx
            btn.target = self
            btn.action = #selector(onStabModeBlockClicked(_:))
            btn.activeTintColor = .systemCyan
            btn.heightAnchor.constraint(equalToConstant: 26).isActive = true
            stabModeButtons[spec.0] = btn
            modeBtns.append(btn)
        }
        let modeRow = NSStackView(views: modeBtns)
        modeRow.translatesAutoresizingMaskIntoConstraints = false
        modeRow.orientation = .horizontal
        modeRow.distribution = .fillEqually
        modeRow.spacing = 5

        let cropRatioRow = makeStabilizationSliderRow(
            label: "Cropping Ratio",
            valueLabel: stabCropRatioValueLabel,
            slider: stabCropRatioSlider,
            resetButton: stabResetCropRatioBtn,
            action: #selector(onStabCropRatioSliderChanged(_:)),
            commitTitle: "Modifica Cropping Ratio",
            resetAction: #selector(onStabResetCropRatioClicked)
        )
        let smoothRow = makeStabilizationSliderRow(
            label: "Smooth (L1)",
            valueLabel: stabSmoothValueLabel,
            slider: stabSmoothSlider,
            resetButton: stabResetSmoothBtn,
            action: #selector(onStabSmoothSliderChanged(_:)),
            commitTitle: "Modifica Smooth Stabilizzazione",
            resetAction: #selector(onStabResetSmoothClicked)
        )
        let strengthRow = makeStabilizationSliderRow(
            label: "Strength",
            valueLabel: stabStrengthValueLabel,
            slider: stabStrengthSlider,
            resetButton: stabResetStrengthBtn,
            action: #selector(onStabStrengthSliderChanged(_:)),
            commitTitle: "Modifica Strength Stabilizzazione",
            resetAction: #selector(onStabResetStrengthClicked)
        )
        let rsRow = makeStabilizationSliderRow(
            label: "Anti-Jello (CMOS)",
            valueLabel: stabRollingShutterValueLabel,
            slider: stabRollingShutterSlider,
            resetButton: stabResetRollingShutterBtn,
            action: #selector(onStabRollingShutterSliderChanged(_:)),
            commitTitle: "Modifica Anti-Jello CMOS",
            resetAction: #selector(onStabResetRollingShutterClicked)
        )
        self.stabRollingShutterRow = rsRow

        // Camera Lock + Zoom Auto-Crop BELOW the sliders
        stabCameraLockBtn.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        stabCameraLockBtn.toolTip = "Blocca la camera su cavalletto virtuale (usa Strength al 100%)"
        stabCameraLockBtn.target = self
        stabCameraLockBtn.action = #selector(onStabCameraLockClicked)

        stabZoomBtn.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        stabZoomBtn.toolTip = "Zoom automatico anti-bordi neri (consapevole di R1/R2)"
        stabZoomBtn.target = self
        stabZoomBtn.action = #selector(onStabZoomClicked)

        let flagRow = NSStackView(views: [stabCameraLockBtn, stabZoomBtn])
        flagRow.translatesAutoresizingMaskIntoConstraints = false
        flagRow.orientation = .horizontal
        flagRow.distribution = .fillEqually
        flagRow.spacing = 6

        stabAnalyzeBtn.translatesAutoresizingMaskIntoConstraints = false
        stabAnalyzeBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        stabAnalyzeBtn.target = self
        stabAnalyzeBtn.action = #selector(onStabAnalyzeClicked)

        stabPreAnalyzeBtn.translatesAutoresizingMaskIntoConstraints = false
        stabPreAnalyzeBtn.font = NSFont.systemFont(ofSize: 10.0, weight: .semibold)
        stabPreAnalyzeBtn.toolTip = "Scansiona in batch le clip selezionate lasciando la stabilizzazione DISATTIVATA: potrai attivarla istantaneamente dopo senza riscansionare"
        stabPreAnalyzeBtn.target = self
        stabPreAnalyzeBtn.action = #selector(onStabPreAnalyzeClicked)

        let stabBtnRow = NSStackView(views: [stabAnalyzeBtn, stabPreAnalyzeBtn])
        stabBtnRow.translatesAutoresizingMaskIntoConstraints = false
        stabBtnRow.orientation = .horizontal
        stabBtnRow.distribution = .fillEqually
        stabBtnRow.spacing = 6

        stabProgressBar.translatesAutoresizingMaskIntoConstraints = false
        stabProgressBar.style = .bar
        stabProgressBar.isIndeterminate = false
        stabProgressBar.minValue = 0.0
        stabProgressBar.maxValue = 1.0
        stabProgressBar.controlSize = .small
        stabProgressBar.isHidden = true

        stabStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        stabStatusLabel.font = NSFont.systemFont(ofSize: 9.5, weight: .regular)
        stabStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        stabStatusLabel.maximumNumberOfLines = 2

        for v in [modeRow, cropRatioRow, smoothRow, strengthRow, rsRow, flagRow, stabBtnRow, stabProgressBar, stabStatusLabel] {
            body.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        flagRow.heightAnchor.constraint(equalToConstant: 22).isActive = true
        stabBtnRow.heightAnchor.constraint(equalToConstant: 24).isActive = true

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: stabToggleBtn.leadingAnchor, constant: -4),

            stabResetBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            stabResetBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            stabResetBtn.widthAnchor.constraint(equalToConstant: 20),
            stabResetBtn.heightAnchor.constraint(equalToConstant: 18),

            stabToggleBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            stabToggleBtn.trailingAnchor.constraint(equalTo: stabResetBtn.leadingAnchor, constant: -4),
            stabToggleBtn.widthAnchor.constraint(equalToConstant: 20),
            stabToggleBtn.heightAnchor.constraint(equalToConstant: 18),

            body.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 7),
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            body.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9)
        ])

        return card
    }

    private func updateStabilizationReadouts(from s: ClipStabilization) {
        let cr = s.clampedCroppingRatio
        let sm = s.clampedSmooth
        let st = s.clampedStrength
        let rs = s.clampedRollingShutter

        stabCropRatioValueLabel.stringValue = String(format: "%.2f", cr)
        stabCropRatioValueLabel.textColor = abs(cr - 0.85) > 0.005 ? .systemCyan : .white

        stabSmoothValueLabel.stringValue = String(format: "%.2f", sm)
        stabSmoothValueLabel.textColor = abs(sm - 0.50) > 0.005 ? .systemCyan : .white

        stabStrengthValueLabel.stringValue = String(format: "%.0f%%", st * 100.0)
        stabStrengthValueLabel.textColor = abs(st - 0.85) > 0.005 ? .systemCyan : .white

        stabRollingShutterValueLabel.stringValue = String(format: "%.0f%%", rs * 100.0)
        stabRollingShutterValueLabel.textColor = abs(rs - 0.50) > 0.005 ? .systemCyan : .white

        stabStrengthSlider.isEnabled = !s.cameraLock
    }

    private func refreshStabilizationStatusUI() {
        guard let model = timelineModel else { return }
        let videoClips = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?())
        guard let first = videoClips.first else {
            stabStatusLabel.stringValue = ""
            stabProgressBar.isHidden = true
            stabAnalyzeBtn.isEnabled = false
            return
        }

        stabAnalyzeBtn.isEnabled = true
        let states = videoClips.map { VideoStabilizationEngine.shared.clipState(for: $0) }
        let analyzingStates = states.compactMap { state -> Double? in
            if case .analyzing(let p) = state { return p }
            return nil
        }
        if !analyzingStates.isEmpty {
            let readyCount = states.filter { if case .ready = $0 { return true }; return false }.count
            let activeProg = analyzingStates.max() ?? 0.0
            stabProgressBar.doubleValue = activeProg
            stabProgressBar.isHidden = false
            if videoClips.count > 1 {
                stabStatusLabel.stringValue = String(
                    format: "Analisi coda (%d/%d)… %.0f%%",
                    readyCount + 1,
                    videoClips.count,
                    activeProg * 100.0
                )
            } else {
                stabStatusLabel.stringValue = String(format: "Analisi optical flow & MeshFlow… %.0f%%", activeProg * 100.0)
            }
            stabStatusLabel.textColor = .systemOrange
            stabAnalyzeBtn.title = "Annulla Analisi"
            stabAnalyzeBtn.isAccentActive = false
            return
        }

        stabProgressBar.isHidden = true
        let firstState = states[0]
        if !first.stabilization.isEnabled {
            if case .ready(let count, _) = firstState {
                stabStatusLabel.stringValue = "Cache pronta (\(count) frame) • Disattivata"
                stabAnalyzeBtn.title = "Rianalizza"
            } else {
                stabStatusLabel.stringValue = "Disattivata • KLT FB + Vision OF + Metal 16-bit"
                stabAnalyzeBtn.title = "Analizza Stabilizzazione"
            }
            stabStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
            stabAnalyzeBtn.isAccentActive = false
            return
        }

        switch firstState {
        case .ready(let frameCount, let appliedZoom):
            let zPct = (appliedZoom - 1.0) * 100.0
            stabStatusLabel.stringValue = String(format: "Pronta • %d frame • Zoom auto +%.1f%% (%@)", frameCount, max(0.0, zPct), first.stabilization.mode.shortLabel)
            stabStatusLabel.textColor = .systemGreen
            stabAnalyzeBtn.title = "Rianalizza"
            stabAnalyzeBtn.isAccentActive = false
        case .failed(let msg):
            stabStatusLabel.stringValue = "Errore: \(msg)"
            stabStatusLabel.textColor = .systemRed
            stabAnalyzeBtn.title = "Riprova Analisi"
            stabAnalyzeBtn.isAccentActive = true
        case .idle:
            stabStatusLabel.stringValue = "In attesa di analisi movimento pixel-based."
            stabStatusLabel.textColor = .systemOrange
            stabAnalyzeBtn.title = "Analizza Stabilizzazione"
            stabAnalyzeBtn.isAccentActive = true
        case .analyzing:
            break
        }
    }

    private func mutateVideoStabilizationLive(_ mutate: (inout ClipStabilization) -> Void) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        model.setVideoStabilization(clipIds: activeTargetVideoClipIds, notify: false, mutate)
        if let firstId = activeTargetVideoClipIds.first,
           let first = model.videoTracks.flatMap(\.clips).first(where: { $0.id == firstId }) {
            updateStabilizationReadouts(from: first.stabilization)
        }
        onLiveStabilizationPreviewChanged?(activeTargetVideoClipIds)
    }

    private func mutateAndCommitVideoStabilization(title: String, autoAnalyzeIfEnabled: Bool = false, _ mutate: (inout ClipStabilization) -> Void) {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoStabilization(clipIds: activeTargetVideoClipIds, mutate) {
            onLiveStabilizationPreviewChanged?(activeTargetVideoClipIds)
            if autoAnalyzeIfEnabled {
                let idSet = Set(activeTargetVideoClipIds)
                for track in model.videoTracks {
                    for clip in track.clips where idSet.contains(clip.id) && clip.stabilization.isEnabled {
                        let st = VideoStabilizationEngine.shared.clipState(for: clip)
                        if case .idle = st {
                            VideoStabilizationEngine.shared.analyzeClip(clip)
                        } else if case .failed = st {
                            VideoStabilizationEngine.shared.analyzeClip(clip)
                        }
                    }
                }
            }
            refreshFromModel()
            (onCommittedStabilizationEdit ?? onCommittedEdit)?(title)
        }
    }

    private func commitVideoStabilizationEnd(_ title: String) {
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveStabilizationPreviewChanged?(activeTargetVideoClipIds)
        refreshStabilizationStatusUI()
        (onCommittedStabilizationEdit ?? onCommittedEdit)?(title)
    }

    @objc private func onStabToggleClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let first = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?()).first
        let nextEnabled = !(first?.stabilization.isEnabled ?? false)
        mutateAndCommitVideoStabilization(
            title: nextEnabled ? "Attiva Stabilizzazione" : "Disattiva Stabilizzazione",
            autoAnalyzeIfEnabled: nextEnabled
        ) { $0.isEnabled = nextEnabled }
    }

    @objc private func onStabResetClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let idSet = Set(activeTargetVideoClipIds)
        for track in model.videoTracks {
            for clip in track.clips where idSet.contains(clip.id) {
                VideoStabilizationEngine.shared.cancelAnalysis(for: clip)
            }
        }
        mutateAndCommitVideoStabilization(title: "Reset Stabilizzazione") { $0 = .disabled }
    }

    @objc private func onStabModeBlockClicked(_ sender: NSButton) {
        onStabModeSelected(index: sender.tag)
    }

    private func onStabModeSelected(index: Int) {
        guard !isRefreshingUI, index >= 0 && index < VideoStabilizationMode.allCases.count else { return }
        let chosen = VideoStabilizationMode.allCases[index]
        mutateAndCommitVideoStabilization(title: "Stabilizzazione \(chosen.shortLabel)") { $0.mode = chosen }
    }

    @objc private func onStabCameraLockClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let first = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?()).first
        let nextLock = !(first?.stabilization.cameraLock ?? false)
        mutateAndCommitVideoStabilization(title: nextLock ? "Attiva Camera Lock" : "Disattiva Camera Lock") {
            $0.cameraLock = nextLock
        }
    }

    @objc private func onStabZoomClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let first = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?()).first
        let nextZoom = !(first?.stabilization.zoomEnabled ?? true)
        mutateAndCommitVideoStabilization(title: nextZoom ? "Attiva Zoom Auto-Crop" : "Disattiva Zoom Auto-Crop") {
            $0.zoomEnabled = nextZoom
        }
    }

    @objc private func onStabCropRatioSliderChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoStabilizationLive { $0.croppingRatio = v }
    }

    @objc private func onStabSmoothSliderChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoStabilizationLive { $0.smooth = v }
    }

    @objc private func onStabStrengthSliderChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoStabilizationLive { $0.strength = v }
    }

    @objc private func onStabRollingShutterSliderChanged(_ sender: VisionSlider) {
        let v = sender.doubleValue
        mutateVideoStabilizationLive { $0.rollingShutter = v }
    }

    @objc private func onStabResetCropRatioClicked() {
        mutateAndCommitVideoStabilization(title: "Ripristina Cropping Ratio") { $0.croppingRatio = 0.85 }
    }

    @objc private func onStabResetSmoothClicked() {
        mutateAndCommitVideoStabilization(title: "Ripristina Smooth Stabilizzazione") { $0.smooth = 0.50 }
    }

    @objc private func onStabResetStrengthClicked() {
        mutateAndCommitVideoStabilization(title: "Ripristina Strength Stabilizzazione") { $0.strength = 0.85 }
    }

    @objc private func onStabResetRollingShutterClicked() {
        mutateAndCommitVideoStabilization(title: "Ripristina Anti-Jello CMOS") { $0.rollingShutter = 0.50 }
    }

    @objc private func onStabAnalyzeClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let clips = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?())
        guard !clips.isEmpty else { return }

        let anyAnalyzing = clips.contains {
            if case .analyzing = VideoStabilizationEngine.shared.clipState(for: $0) { return true }
            return false
        }
        if anyAnalyzing {
            for clip in clips {
                VideoStabilizationEngine.shared.cancelAnalysis(for: clip)
            }
            refreshStabilizationStatusUI()
            return
        }

        let allReady = clips.allSatisfy {
            if case .ready = VideoStabilizationEngine.shared.clipState(for: $0) { return true }
            return false
        }
        let changed = model.setVideoStabilization(clipIds: activeTargetVideoClipIds) { $0.isEnabled = true }
        if changed {
            onLiveStabilizationPreviewChanged?(activeTargetVideoClipIds)
            (onCommittedStabilizationEdit ?? onCommittedEdit)?("Attiva Stabilizzazione")
        }
        for clip in clips {
            VideoStabilizationEngine.shared.analyzeClip(clip, forceRecompute: allReady)
        }
        refreshFromModel()
    }

    @objc private func onStabPreAnalyzeClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let clips = model.resolvedInspectorVideoClips(playhead: currentPlayheadProvider?())
        guard !clips.isEmpty else { return }
        let res = VideoStabilizationEngine.shared.preanalyzeClips(clips)
        stabStatusLabel.textColor = .systemCyan
        stabStatusLabel.stringValue = "Pre-analisi: \(res.queued) in coda, \(res.alreadyCached) già pronte (OFF)."
        DebugLogger.shared.log(stabStatusLabel.stringValue, level: .info)
        refreshStabilizationStatusUI()
    }
}
