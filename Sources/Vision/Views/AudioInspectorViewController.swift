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
        self.backgroundColor = NSColor(calibratedWhite: 0.108, alpha: 1.0)
        self.wantsLayer = true
        self.layer?.cornerRadius = 4
        self.layer?.borderWidth = 0.75
        self.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        self.font = VisionFont.tabular(size: 10.5, weight: .semibold)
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
    public var onAudioTrackChanged: ((Int, Bool) -> Void)?
    public var onAudioDuckerChanged: ((Bool) -> Void)?
    public var onCloseRequested: (() -> Void)?

    private var activeTab: InspectorTab = .video
    private var isTrackAudioMode: Bool = false
    private var lastAutoTabSelectionKey: String = ""
    private let videoTabBtn = FlatButton(title: "Video")
    private let colorTabBtn = FlatButton(title: "Colore")
    private let audioTabBtn = FlatButton(title: "Audio")
    private let audioClipModeBtn = FlatButton(title: "Clip")
    private let audioTrackModeBtn = FlatButton(title: "Traccia")
    private let audioSubModeRow = NSStackView()
    private let trackAudioControlsStack = NSStackView()

    // Track-level audio controls
    private let trFormatButtons: [FlatButton] = AudioTrackChannelFormat.allCases.map { FlatButton(title: $0.shortButtonTitle) }
    private let trVolumeValueLabel = NSTextField(labelWithString: "0.0 dB")
    private let trVolumeSlider = VisionSlider(value: 0.0, minValue: -60.0, maxValue: 12.0, defaultValue: 0.0)
    private let trMuteButton = FlatButton(title: "Muta")
    private let trResetVolumeButton = FlatButton(title: "")

    private let trVIToggleButton = FlatButton(title: "")
    private let trVIResetButton = FlatButton(title: "")
    private let trVIEngineDropdown = VisionDropdownButton()
    private let trVIIntensityLabel = NSTextField(labelWithString: "85%")
    private let trVIIntensitySlider = VisionSlider(value: 85.0, minValue: 0.0, maxValue: 100.0, defaultValue: 85.0)
    private let trVIStatusLabel = NSTextField(wrappingLabelWithString: "")

    private let duckToggleButton = FlatButton(title: "")
    private let duckResetButton = FlatButton(title: "")
    private let duckTargetsRow = NSStackView()
    private let duckSourcesRow = NSStackView()
    private let duckAmountSlider = VisionSlider(value: -14.0, minValue: -30.0, maxValue: -1.0, defaultValue: -14.0)
    private let duckAmountLabel = NSTextField(labelWithString: "-14 dB")
    private let duckSensSlider = VisionSlider(value: -34.0, minValue: -55.0, maxValue: -12.0, defaultValue: -34.0)
    private let duckSensLabel = NSTextField(labelWithString: "-34 dB")
    private let duckShortSlider = VisionSlider(value: 5.5, minValue: 1.0, maxValue: 12.0, defaultValue: 5.5)
    private let duckShortLabel = NSTextField(labelWithString: "5.5 s")
    private let duckLongSlider = VisionSlider(value: 14.0, minValue: 8.0, maxValue: 30.0, defaultValue: 14.0)
    private let duckLongLabel = NSTextField(labelWithString: "14.0 s")
    private let duckPartialSlider = VisionSlider(value: 25.0, minValue: 0.0, maxValue: 60.0, defaultValue: 25.0)
    private let duckPartialLabel = NSTextField(labelWithString: "25%")
    private let duckStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let duckRecomputeBtn = FlatButton(title: "Ricalcola")
    private var activeTrackIdForInspector: Int? = nil
    private var editingDuckRuleTrackId: Int? = nil
    private var editingDuckRule: AudioDuckingRule? = nil
    private var duckTargetBtns: [Int: FlatButton] = [:]
    private var duckSourceBtns: [Int: FlatButton] = [:]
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
    private let orientTitleLabel = NSTextField(labelWithString: "Orientamento")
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
    private let autoRotateBtn = FlatButton(title: "Auto")
    private var autoRotateTask: Task<Void, Never>? = nil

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
    private let stabZoomBtn = FlatButton(title: "Auto-Crop (Cumul.)")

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
    private let perspectiveAutoZoomCheck = FlatButton(title: "Auto-Crop (Cumulativo)")
    private let perspectiveAutoBtn = FlatButton(title: "Auto")
    private let perspectiveResetBtn = FlatButton(title: "")
    private let perspectiveStatusLabel = NSTextField(labelWithString: "")
    private var perspectiveAutoTask: Task<Void, Never>? = nil

    // Dynamic Zoom controls (batch-capable)
    private var isDynamicZoomSectionExpanded: Bool = true
    private var dynamicZoomBodyView: NSView?
    private let dynamicZoomToggleBtn = FlatButton(title: "OFF")
    private var isStabSectionExpanded: Bool = true
    private var stabBodyView: NSView?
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
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.058, alpha: 1.0).cgColor

        let leftDivider = NSView()
        leftDivider.translatesAutoresizingMaskIntoConstraints = false
        leftDivider.wantsLayer = true
        leftDivider.layer?.backgroundColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        root.addSubview(leftDivider)

        clipNameLabel.translatesAutoresizingMaskIntoConstraints = false
        clipNameLabel.font = VisionFont.ui(size: 11.5, weight: .semibold)
        clipNameLabel.textColor = .systemCyan
        clipNameLabel.lineBreakMode = .byTruncatingMiddle
        root.addSubview(clipNameLabel)

        clipInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        clipInfoLabel.font = VisionFont.tabular(size: 10, weight: .regular)
        clipInfoLabel.textColor = NSColor(calibratedWhite: 0.60, alpha: 1.0)
        clipInfoLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(clipInfoLabel)

        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.orientation = .vertical
        controlsStack.alignment = .leading
        controlsStack.spacing = 10

        trackAudioControlsStack.translatesAutoresizingMaskIntoConstraints = false
        trackAudioControlsStack.orientation = .vertical
        trackAudioControlsStack.alignment = .leading
        trackAudioControlsStack.spacing = 8
        trackAudioControlsStack.isHidden = true

        audioSubModeRow.translatesAutoresizingMaskIntoConstraints = false
        audioSubModeRow.orientation = .horizontal
        audioSubModeRow.distribution = .fillEqually
        audioSubModeRow.spacing = 6
        audioClipModeBtn.font = VisionFont.ui(size: 10, weight: .semibold)
        audioTrackModeBtn.font = VisionFont.ui(size: 10, weight: .semibold)
        audioClipModeBtn.target = self
        audioClipModeBtn.action = #selector(onAudioClipModeClicked)
        audioTrackModeBtn.target = self
        audioTrackModeBtn.action = #selector(onAudioTrackModeClicked)
        audioSubModeRow.addArrangedSubview(audioClipModeBtn)
        audioSubModeRow.addArrangedSubview(audioTrackModeBtn)
        audioSubModeRow.isHidden = true
        root.addSubview(audioSubModeRow)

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
        resolveConfigCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderWidth = 1.0
        resolveConfigCard.layer?.cornerRadius = 6

        // Tab switcher pill (filtered by workspaceMode: Montaggio = Video|Audio, Colore = Video|Colore)
        let tabBar = NSStackView(views: [videoTabBtn, colorTabBtn, audioTabBtn])
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.orientation = .horizontal
        tabBar.distribution = .fillEqually
        tabBar.spacing = 6
        videoTabBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        colorTabBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        audioTabBtn.font = VisionFont.ui(size: 11, weight: .semibold)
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
        vectorscopeCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.064, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderWidth = 1.0
        vectorscopeCard.layer?.cornerRadius = 6
        root.addSubview(vectorscopeCard)

        docView.addSubview(controlsStack)
        docView.addSubview(trackAudioControlsStack)
        docView.addSubview(colorControlsStack)
        docView.addSubview(videoControlsStack)
        docView.addSubview(emptyHintLabel)
        docView.addSubview(resolveConfigCard)

        setupVectorscopeCard()
        setupControls()
        setupTrackAudioControls()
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
        emptyHintLabel.font = VisionFont.ui(size: 11, weight: .regular)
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

            audioSubModeRow.topAnchor.constraint(equalTo: clipInfoLabel.bottomAnchor, constant: 6),
            audioSubModeRow.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 10),
            audioSubModeRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            audioSubModeRow.heightAnchor.constraint(equalToConstant: 20),

            contentScroll.topAnchor.constraint(equalTo: audioSubModeRow.bottomAnchor, constant: 6),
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

            trackAudioControlsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            trackAudioControlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 10),
            trackAudioControlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -10),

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
            docView.bottomAnchor.constraint(greaterThanOrEqualTo: trackAudioControlsStack.bottomAnchor, constant: 12),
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
        muteButton.font = VisionFont.ui(size: 10, weight: .semibold)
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
            btn.font = VisionFont.ui(size: 10.5, weight: .medium)
            btn.tag = Int((dur * 100).rounded())
            btn.target = self
            btn.action = #selector(onSymmetricFadePresetClicked(_:))
        }

        resetAllBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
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
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: "ISOLAMENTO VOCALE CLIP")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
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
        engineLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        engineLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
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
        intLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        intLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        card.addSubview(intLbl)

        viIntensityValueLabel.translatesAutoresizingMaskIntoConstraints = false
        viIntensityValueLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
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
        viStatusLabel.font = VisionFont.ui(size: 9.5, weight: .regular)
        viStatusLabel.textColor = NSColor(calibratedWhite: 0.60, alpha: 1.0)
        viStatusLabel.maximumNumberOfLines = 2

        viProgressBar.translatesAutoresizingMaskIntoConstraints = false
        viProgressBar.style = .bar
        viProgressBar.isIndeterminate = false
        viProgressBar.minValue = 0.0
        viProgressBar.maxValue = 1.0
        viProgressBar.controlSize = .small
        viProgressBar.isHidden = true

        viActionButton.translatesAutoresizingMaskIntoConstraints = false
        viActionButton.font = VisionFont.ui(size: 10, weight: .semibold)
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
            titleLbl.leadingAnchor.constraint(greaterThanOrEqualTo: viToggleButton.trailingAnchor, constant: 4),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: viResetButton.leadingAnchor, constant: -4),

            viToggleButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            viToggleButton.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            viToggleButton.widthAnchor.constraint(equalToConstant: 20),
            viToggleButton.heightAnchor.constraint(equalToConstant: 18),

            viResetButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            viResetButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            viResetButton.widthAnchor.constraint(equalToConstant: 20),
            viResetButton.heightAnchor.constraint(equalToConstant: 18),

            engineLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 10),
            engineLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            engineLbl.widthAnchor.constraint(equalToConstant: 48),

            viEngineDropdown.centerYAnchor.constraint(equalTo: engineLbl.centerYAnchor),
            viEngineDropdown.leadingAnchor.constraint(equalTo: engineLbl.trailingAnchor, constant: 4),
            viEngineDropdown.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            viEngineDropdown.heightAnchor.constraint(equalToConstant: 20),

            intLbl.topAnchor.constraint(equalTo: engineLbl.bottomAnchor, constant: 10),
            intLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            intLbl.widthAnchor.constraint(equalToConstant: 48),

            viIntensitySlider.centerYAnchor.constraint(equalTo: intLbl.centerYAnchor),
            viIntensitySlider.leadingAnchor.constraint(equalTo: intLbl.trailingAnchor, constant: 4),
            viIntensitySlider.trailingAnchor.constraint(equalTo: viIntensityValueLabel.leadingAnchor, constant: -4),
            viIntensitySlider.heightAnchor.constraint(equalToConstant: 16),

            viIntensityValueLabel.centerYAnchor.constraint(equalTo: intLbl.centerYAnchor),
            viIntensityValueLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            viIntensityValueLabel.widthAnchor.constraint(equalToConstant: 34),

            footerStack.topAnchor.constraint(equalTo: intLbl.bottomAnchor, constant: 8),
            footerStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            footerStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            footerStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),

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
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        card.addSubview(titleLbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = VisionFont.tabular(size: 11, weight: .semibold)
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
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center

        vectorscopeZoomBtn.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeZoomBtn.font = VisionFont.tabular(size: 10, weight: .bold)
        vectorscopeZoomBtn.toolTip = "Zoom 2× al centro (punto bianco e incarnato)"
        vectorscopeZoomBtn.target = self
        vectorscopeZoomBtn.action = #selector(onVectorscopeZoomClicked)

        vectorscopeToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeToggleBtn.font = VisionFont.ui(size: 10, weight: .medium)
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
        expCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        expCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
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
        exposureValueLabel.font = VisionFont.tabular(size: 10.5, weight: .medium)
        exposureValueLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 1.0)
        exposureValueLabel.alignment = .center
        expCard.addSubview(exposureValueLabel)

        let shTitle = NSTextField(labelWithString: "Ombre")
        shTitle.translatesAutoresizingMaskIntoConstraints = false
        shTitle.font = VisionFont.ui(size: 9.5, weight: .medium)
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
        shadowsValueLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
        shadowsValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        shadowsValueLabel.alignment = .right
        expCard.addSubview(shadowsValueLabel)

        let hiTitle = NSTextField(labelWithString: "Luci")
        hiTitle.translatesAutoresizingMaskIntoConstraints = false
        hiTitle.font = VisionFont.ui(size: 9.5, weight: .medium)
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
        highlightsValueLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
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
        wbCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        wbCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        wbCard.layer?.borderWidth = 1.0
        wbCard.layer?.cornerRadius = 6

        let wbTitle = NSTextField(labelWithString: "WB")
        wbTitle.translatesAutoresizingMaskIntoConstraints = false
        wbTitle.font = VisionFont.ui(size: 9.5, weight: .bold)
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
        wbTempValueLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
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
        wbTintValueLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
        wbTintValueLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        wbTintValueLabel.alignment = .right
        wbCard.addSubview(wbTintValueLabel)

        wbSlopeReadoutLabel.translatesAutoresizingMaskIntoConstraints = false
        wbSlopeReadoutLabel.font = VisionFont.tabular(size: 9.5, weight: .regular)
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
        propCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        propCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        propCard.layer?.borderWidth = 1.0
        propCard.layer?.cornerRadius = 6

        let propTitle = NSTextField(labelWithString: "PROPAGAZIONE & MEMORIE")
        propTitle.translatesAutoresizingMaskIntoConstraints = false
        propTitle.font = VisionFont.ui(size: 9.5, weight: .bold)
        propTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        propCard.addSubview(propTitle)

        copyAllColorBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        copyAllColorBtn.target = self
        copyAllColorBtn.action = #selector(onCopyAllColorClicked)
        copySubsetColorBtn.font = VisionFont.ui(size: 10.5, weight: .medium)
        copySubsetColorBtn.target = self
        copySubsetColorBtn.action = #selector(onCopySubsetColorClicked(_:))
        pasteColorBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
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
        memTitle.font = VisionFont.ui(size: 9, weight: .bold)
        memTitle.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        propCard.addSubview(memTitle)

        for (idx, btn) in memoryButtons.enumerated() {
            btn.tag = idx + 1
            btn.font = VisionFont.tabular(size: 10.5, weight: .bold)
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
        autoCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        autoCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        autoCard.layer?.borderWidth = 1.0
        autoCard.layer?.cornerRadius = 6

        let autoTitle = NSTextField(labelWithString: "AUTO & MATCH")
        autoTitle.translatesAutoresizingMaskIntoConstraints = false
        autoTitle.font = VisionFont.ui(size: 9.5, weight: .bold)
        autoTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        autoCard.addSubview(autoTitle)

        autoColorIntensityLabel.translatesAutoresizingMaskIntoConstraints = false
        autoColorIntensityLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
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

        autoColorBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        autoColorBtn.toolTip = "Bilancia in modo organico EXP, WB/Tinta e lieve SH/HI sulle clip selezionate (protezione volti e alte luci)"
        autoColorBtn.target = self
        autoColorBtn.action = #selector(onRunAutoColorClicked)

        setMatchRefBtn.font = VisionFont.ui(size: 10.5, weight: .medium)
        setMatchRefBtn.toolTip = "Memorizza la clip corrente (con il suo grade) come riferimento per la stanza"
        setMatchRefBtn.target = self
        setMatchRefBtn.action = #selector(onSetMatchReferenceClicked)

        applyMatchBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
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
        autoColorStatusLabel.font = VisionFont.ui(size: 9.0, weight: .regular)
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

        resetColorBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        resetColorBtn.target = self
        resetColorBtn.action = #selector(onResetColorClicked)
        resetColorBtn.translatesAutoresizingMaskIntoConstraints = false

        // Compact Mode Toggle: Assoluto vs Δ Shift (relative multi-clip nudge)
        let modeBar = NSView()
        modeBar.translatesAutoresizingMaskIntoConstraints = false
        modeBar.wantsLayer = true
        modeBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        modeBar.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        modeBar.layer?.borderWidth = 1.0
        modeBar.layer?.cornerRadius = 6

        colorModeAbsBtn.font = VisionFont.ui(size: 10.0, weight: .semibold)
        colorModeAbsBtn.activeTintColor = .systemCyan
        colorModeAbsBtn.isAccentActive = true
        colorModeAbsBtn.toolTip = "Modalità Assoluto: imposta lo stesso valore su tutte le clip selezionate"
        colorModeAbsBtn.target = self
        colorModeAbsBtn.action = #selector(onColorModeAbsClicked)

        colorModeShiftBtn.font = VisionFont.ui(size: 10.0, weight: .semibold)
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
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center

        resolveColorEnableCheck.translatesAutoresizingMaskIntoConstraints = false
        resolveColorEnableCheck.font = VisionFont.ui(size: 10.5, weight: .medium)
        resolveColorEnableCheck.target = self
        resolveColorEnableCheck.action = #selector(onResolveColorConfigChanged)

        let grpLbl = NSTextField(labelWithString: "ColorGroup:")
        grpLbl.translatesAutoresizingMaskIntoConstraints = false
        grpLbl.font = VisionFont.ui(size: 10.5, weight: .regular)
        grpLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)

        resolveGroupField.translatesAutoresizingMaskIntoConstraints = false
        resolveGroupField.font = VisionFont.ui(size: 11, weight: .medium)
        resolveGroupField.placeholderString = "Lumix - VLog"
        resolveGroupField.delegate = self
        resolveGroupField.target = self
        resolveGroupField.action = #selector(onResolveColorConfigChanged)

        let drxTitleLbl = NSTextField(labelWithString: "PowerGrade (.drx):")
        drxTitleLbl.translatesAutoresizingMaskIntoConstraints = false
        drxTitleLbl.font = VisionFont.ui(size: 10.5, weight: .regular)
        drxTitleLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)

        resolveDRXLabel.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXLabel.font = VisionFont.tabular(size: 10, weight: .regular)
        resolveDRXLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        resolveDRXLabel.lineBreakMode = .byTruncatingMiddle

        resolveDRXValidationBadge.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXValidationBadge.font = VisionFont.ui(size: 10, weight: .bold)

        resolveDRXValidationDetails.translatesAutoresizingMaskIntoConstraints = false
        resolveDRXValidationDetails.font = VisionFont.ui(size: 9.5, weight: .regular)
        resolveDRXValidationDetails.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)

        resolveChooseDRXBtn.translatesAutoresizingMaskIntoConstraints = false
        resolveChooseDRXBtn.font = VisionFont.ui(size: 10.5, weight: .medium)
        resolveChooseDRXBtn.target = self
        resolveChooseDRXBtn.action = #selector(onChooseDRXClicked)

        resolveClearDRXBtn.translatesAutoresizingMaskIntoConstraints = false
        resolveClearDRXBtn.font = VisionFont.ui(size: 10, weight: .bold)
        resolveClearDRXBtn.toolTip = "Rimuovi file .drx"
        resolveClearDRXBtn.target = self
        resolveClearDRXBtn.action = #selector(onClearDRXClicked)

        let infoLbl = NSTextField(wrappingLabelWithString: "All'invio: assegna ColorGroup, applica il .drx e scrive EXP+SH/HI (1), WB (2), CON Lum (3), CON (4) e SAT HSV (6).")
        infoLbl.translatesAutoresizingMaskIntoConstraints = false
        infoLbl.font = VisionFont.ui(size: 9.5, weight: .regular)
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

        // Auto-select tab based on selection type (track header OR clips):
        if isColoreMode {
            activeTab = .color
        } else {
            let trackSel = model.selectedAudioTrackId.map { "TRK:\($0)" } ?? ""
            let clipSel = model.selectedClipIds.map(\.uuidString).sorted().joined(separator: ",")
            let selKey = "\(trackSel)|\(clipSel)"
            if selKey != lastAutoTabSelectionKey {
                lastAutoTabSelectionKey = selKey
                if model.selectedAudioTrackId != nil && model.selectedClipIds.isEmpty {
                    activeTab = .audio
                    isTrackAudioMode = true
                } else {
                    if !model.selectedClipIds.isEmpty {
                        isTrackAudioMode = false
                    }
                    let hasVid = !videoClips.isEmpty
                    let hasAud = !audioClips.isEmpty
                    if hasVid && !hasAud {
                        activeTab = .video
                    } else if hasAud && !hasVid {
                        activeTab = .audio
                    }
                }
            }
        }
        updateTabButtonsUI()
        audioSubModeRow.isHidden = (activeTab != .audio)
        vectorscopeCard.isHidden = !isColoreMode

        if activeTab == .video {
            trackAudioControlsStack.isHidden = true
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

            if videoClips.count == 1 {
                clipNameLabel.stringValue = first.mediaItem.name
                clipInfoLabel.stringValue = Self.formatInspectorClipMeta(for: first)
            } else {
                clipNameLabel.stringValue = "\(videoClips.count) clip video selezionate"
                clipInfoLabel.stringValue = "Modifica simultanea"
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
            orientTitleLabel.stringValue = "Orientamento"
            orientTitleLabel.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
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
                clipInfoLabel.stringValue = Self.formatInspectorClipMeta(for: first)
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

        let resolvedTrackId: Int? = model.selectedAudioTrackId
            ?? audioClips.first?.trackIndex
            ?? model.audioTracks.first?.id
        activeTrackIdForInspector = resolvedTrackId
        audioClipModeBtn.isAccentActive = !isTrackAudioMode
        audioTrackModeBtn.isAccentActive = isTrackAudioMode
        if let tid = resolvedTrackId, let tr = model.audioTracks.first(where: { $0.id == tid }) {
            audioTrackModeBtn.title = "Traccia \(tr.name)"
        } else {
            audioTrackModeBtn.title = "Traccia"
        }

        if isTrackAudioMode {
            controlsStack.isHidden = true
            guard let tid = resolvedTrackId,
                  let track = model.audioTracks.first(where: { $0.id == tid }) else {
                trackAudioControlsStack.isHidden = true
                emptyHintLabel.stringValue = "Seleziona l'intestazione di una traccia audio (es. A1, A2, A4) per regolare formato canali, volume, isolamento vocale AI e Auto-Ducker."
                emptyHintLabel.isHidden = false
                clipNameLabel.stringValue = "Nessuna traccia audio"
                clipInfoLabel.stringValue = ""
                return
            }
            emptyHintLabel.isHidden = true
            trackAudioControlsStack.isHidden = false
            refreshTrackAudioUI(track: track, model: model)
            return
        }

        trackAudioControlsStack.isHidden = true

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
            clipInfoLabel.stringValue = Self.formatInspectorClipMeta(for: first)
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

    @objc private func onAudioClipModeClicked() {
        isTrackAudioMode = false
        refreshFromModel()
    }

    @objc private func onAudioTrackModeClicked() {
        isTrackAudioMode = true
        refreshFromModel()
    }

    // MARK: - Track Audio & Organic Auto-Ducker Inspector

    private func setupTrackAudioControls() {
        // 1) Channel Format card
        let fmtCard = NSView()
        fmtCard.translatesAutoresizingMaskIntoConstraints = false
        fmtCard.wantsLayer = true
        fmtCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        fmtCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        fmtCard.layer?.borderWidth = 1.0
        fmtCard.layer?.cornerRadius = 6

        let fmtTitle = NSTextField(labelWithString: "FORMATO CANALI TRACCIA")
        fmtTitle.translatesAutoresizingMaskIntoConstraints = false
        fmtTitle.font = VisionFont.ui(size: 9.5, weight: .bold)
        fmtTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        fmtTitle.alignment = .center
        fmtCard.addSubview(fmtTitle)

        for (idx, btn) in trFormatButtons.enumerated() {
            btn.tag = idx
            btn.font = VisionFont.ui(size: 10, weight: .semibold)
            btn.activeTintColor = .systemCyan
            btn.target = self
            btn.action = #selector(onTrackFormatClicked(_:))
        }
        let fmtRow = NSStackView(views: trFormatButtons)
        fmtRow.translatesAutoresizingMaskIntoConstraints = false
        fmtRow.orientation = .horizontal
        fmtRow.distribution = .fillEqually
        fmtRow.spacing = 4
        fmtCard.addSubview(fmtRow)

        NSLayoutConstraint.activate([
            fmtTitle.topAnchor.constraint(equalTo: fmtCard.topAnchor, constant: 8),
            fmtTitle.leadingAnchor.constraint(equalTo: fmtCard.leadingAnchor, constant: 10),
            fmtTitle.trailingAnchor.constraint(equalTo: fmtCard.trailingAnchor, constant: -10),
            fmtRow.topAnchor.constraint(equalTo: fmtTitle.bottomAnchor, constant: 6),
            fmtRow.leadingAnchor.constraint(equalTo: fmtCard.leadingAnchor, constant: 10),
            fmtRow.trailingAnchor.constraint(equalTo: fmtCard.trailingAnchor, constant: -10),
            fmtRow.bottomAnchor.constraint(equalTo: fmtCard.bottomAnchor, constant: -8),
            fmtRow.heightAnchor.constraint(equalToConstant: 22)
        ])

        // 2) Track Volume card
        let volCard = makeSectionCard(
            title: "VOLUME TRACCIA",
            valueLabel: trVolumeValueLabel,
            slider: trVolumeSlider,
            resetButton: trResetVolumeButton,
            extraButton: trMuteButton
        )
        trVolumeSlider.isContinuous = true
        trVolumeSlider.target = self
        trVolumeSlider.action = #selector(onTrackVolumeSliderChanged(_:))
        trResetVolumeButton.toolTip = "Ripristina 0.0 dB sulla traccia"
        trResetVolumeButton.target = self
        trResetVolumeButton.action = #selector(onTrackVolumeResetClicked)
        trMuteButton.font = VisionFont.ui(size: 10, weight: .semibold)
        trMuteButton.target = self
        trMuteButton.action = #selector(onTrackMuteClicked)

        // 3) Track Voice Isolation card
        let viCard = NSView()
        viCard.translatesAutoresizingMaskIntoConstraints = false
        viCard.wantsLayer = true
        viCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        viCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        viCard.layer?.borderWidth = 1.0
        viCard.layer?.cornerRadius = 6

        trVIToggleButton.translatesAutoresizingMaskIntoConstraints = false
        trVIToggleButton.title = ""
        trVIToggleButton.image = Lucide.template(.power, size: 12)
        trVIToggleButton.imagePosition = .imageOnly
        trVIToggleButton.isBoxless = true
        trVIToggleButton.activeTintColor = .systemRed
        trVIToggleButton.toolTip = "Attiva/Disattiva isolamento vocale su TUTTE le clip della traccia"
        trVIToggleButton.target = self
        trVIToggleButton.action = #selector(onTrackVIToggleClicked)
        viCard.addSubview(trVIToggleButton)

        let trVITitle = NSTextField(labelWithString: "ISOLAMENTO VOCALE TRACCIA")
        trVITitle.translatesAutoresizingMaskIntoConstraints = false
        trVITitle.font = VisionFont.ui(size: 9.5, weight: .bold)
        trVITitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        trVITitle.alignment = .center
        viCard.addSubview(trVITitle)

        trVIResetButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(trVIResetButton, toolTip: "Ripristina isolamento vocale traccia")
        trVIResetButton.target = self
        trVIResetButton.action = #selector(onTrackVIResetClicked)
        viCard.addSubview(trVIResetButton)

        let trEngLbl = NSTextField(labelWithString: "Motore")
        trEngLbl.translatesAutoresizingMaskIntoConstraints = false
        trEngLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        trEngLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        viCard.addSubview(trEngLbl)

        trVIEngineDropdown.translatesAutoresizingMaskIntoConstraints = false
        for mode in VoiceIsolationEngineMode.allCases {
            trVIEngineDropdown.addItem(withTitle: mode.displayName)
        }
        trVIEngineDropdown.onSelectionChanged = { [weak self] idx, _ in
            self?.onTrackVIEngineSelected(index: idx)
        }
        viCard.addSubview(trVIEngineDropdown)

        let trIntLbl = NSTextField(labelWithString: "Intensità")
        trIntLbl.translatesAutoresizingMaskIntoConstraints = false
        trIntLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        trIntLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        viCard.addSubview(trIntLbl)

        trVIIntensitySlider.translatesAutoresizingMaskIntoConstraints = false
        trVIIntensitySlider.controlSize = .small
        trVIIntensitySlider.isContinuous = true
        trVIIntensitySlider.target = self
        trVIIntensitySlider.action = #selector(onTrackVIIntensityChanged(_:))
        viCard.addSubview(trVIIntensitySlider)

        trVIIntensityLabel.translatesAutoresizingMaskIntoConstraints = false
        trVIIntensityLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
        trVIIntensityLabel.alignment = .right
        viCard.addSubview(trVIIntensityLabel)

        trVIStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        trVIStatusLabel.font = VisionFont.ui(size: 9.5, weight: .regular)
        trVIStatusLabel.textColor = NSColor(calibratedWhite: 0.60, alpha: 1.0)
        viCard.addSubview(trVIStatusLabel)

        NSLayoutConstraint.activate([
            trVITitle.topAnchor.constraint(equalTo: viCard.topAnchor, constant: 8),
            trVITitle.centerXAnchor.constraint(equalTo: viCard.centerXAnchor),
            trVITitle.leadingAnchor.constraint(greaterThanOrEqualTo: trVIToggleButton.trailingAnchor, constant: 4),
            trVITitle.trailingAnchor.constraint(lessThanOrEqualTo: trVIResetButton.leadingAnchor, constant: -4),

            trVIToggleButton.centerYAnchor.constraint(equalTo: trVITitle.centerYAnchor),
            trVIToggleButton.leadingAnchor.constraint(equalTo: viCard.leadingAnchor, constant: 6),
            trVIToggleButton.widthAnchor.constraint(equalToConstant: 20),
            trVIToggleButton.heightAnchor.constraint(equalToConstant: 18),

            trVIResetButton.centerYAnchor.constraint(equalTo: trVITitle.centerYAnchor),
            trVIResetButton.trailingAnchor.constraint(equalTo: viCard.trailingAnchor, constant: -6),
            trVIResetButton.widthAnchor.constraint(equalToConstant: 20),
            trVIResetButton.heightAnchor.constraint(equalToConstant: 18),

            trEngLbl.topAnchor.constraint(equalTo: trVITitle.bottomAnchor, constant: 10),
            trEngLbl.leadingAnchor.constraint(equalTo: viCard.leadingAnchor, constant: 10),
            trEngLbl.widthAnchor.constraint(equalToConstant: 48),

            trVIEngineDropdown.centerYAnchor.constraint(equalTo: trEngLbl.centerYAnchor),
            trVIEngineDropdown.leadingAnchor.constraint(equalTo: trEngLbl.trailingAnchor, constant: 4),
            trVIEngineDropdown.trailingAnchor.constraint(equalTo: viCard.trailingAnchor, constant: -10),
            trVIEngineDropdown.heightAnchor.constraint(equalToConstant: 20),

            trIntLbl.topAnchor.constraint(equalTo: trEngLbl.bottomAnchor, constant: 10),
            trIntLbl.leadingAnchor.constraint(equalTo: viCard.leadingAnchor, constant: 10),
            trIntLbl.widthAnchor.constraint(equalToConstant: 48),

            trVIIntensitySlider.centerYAnchor.constraint(equalTo: trIntLbl.centerYAnchor),
            trVIIntensitySlider.leadingAnchor.constraint(equalTo: trIntLbl.trailingAnchor, constant: 4),
            trVIIntensitySlider.trailingAnchor.constraint(equalTo: trVIIntensityLabel.leadingAnchor, constant: -4),
            trVIIntensitySlider.heightAnchor.constraint(equalToConstant: 16),

            trVIIntensityLabel.centerYAnchor.constraint(equalTo: trIntLbl.centerYAnchor),
            trVIIntensityLabel.trailingAnchor.constraint(equalTo: viCard.trailingAnchor, constant: -10),
            trVIIntensityLabel.widthAnchor.constraint(equalToConstant: 34),

            trVIStatusLabel.topAnchor.constraint(equalTo: trIntLbl.bottomAnchor, constant: 8),
            trVIStatusLabel.leadingAnchor.constraint(equalTo: viCard.leadingAnchor, constant: 10),
            trVIStatusLabel.trailingAnchor.constraint(equalTo: viCard.trailingAnchor, constant: -10),
            trVIStatusLabel.bottomAnchor.constraint(equalTo: viCard.bottomAnchor, constant: -8)
        ])

        // 4) Organic Post-VI Auto-Ducker card
        let duckCard = NSView()
        duckCard.translatesAutoresizingMaskIntoConstraints = false
        duckCard.wantsLayer = true
        duckCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        duckCard.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        duckCard.layer?.borderWidth = 1.0
        duckCard.layer?.cornerRadius = 6

        duckToggleButton.translatesAutoresizingMaskIntoConstraints = false
        duckToggleButton.title = ""
        duckToggleButton.image = Lucide.template(.power, size: 12)
        duckToggleButton.imagePosition = .imageOnly
        duckToggleButton.isBoxless = true
        duckToggleButton.activeTintColor = .systemRed
        duckToggleButton.toolTip = "Attiva/Disattiva Auto-Ducker organico su questo gruppo tracce"
        duckToggleButton.target = self
        duckToggleButton.action = #selector(onDuckToggleClicked)
        duckCard.addSubview(duckToggleButton)

        let duckTitle = NSTextField(labelWithString: "AUTO-DUCKER ORGANICO")
        duckTitle.translatesAutoresizingMaskIntoConstraints = false
        duckTitle.font = VisionFont.ui(size: 9.5, weight: .bold)
        duckTitle.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        duckTitle.alignment = .center
        duckCard.addSubview(duckTitle)

        duckResetButton.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(duckResetButton, toolTip: "Ripristina parametri Auto-Ducker")
        duckResetButton.target = self
        duckResetButton.action = #selector(onDuckResetClicked)
        duckCard.addSubview(duckResetButton)

        let targetsTitle = NSTextField(labelWithString: "Applica a (Bus Musica)")
        targetsTitle.translatesAutoresizingMaskIntoConstraints = false
        targetsTitle.font = VisionFont.ui(size: 9.5, weight: .semibold)
        targetsTitle.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        duckCard.addSubview(targetsTitle)

        duckTargetsRow.translatesAutoresizingMaskIntoConstraints = false
        duckTargetsRow.orientation = .horizontal
        duckTargetsRow.distribution = .fillEqually
        duckTargetsRow.spacing = 4
        duckCard.addSubview(duckTargetsRow)

        let sourcesTitle = NSTextField(labelWithString: "Ascolta (Sorgenti Post-VI)")
        sourcesTitle.translatesAutoresizingMaskIntoConstraints = false
        sourcesTitle.font = VisionFont.ui(size: 9.5, weight: .semibold)
        sourcesTitle.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        duckCard.addSubview(sourcesTitle)

        duckSourcesRow.translatesAutoresizingMaskIntoConstraints = false
        duckSourcesRow.orientation = .horizontal
        duckSourcesRow.distribution = .fillEqually
        duckSourcesRow.spacing = 4
        duckCard.addSubview(duckSourcesRow)

        let makeDuckSliderRow = { (label: String, slider: VisionSlider, valueLbl: NSTextField, action: Selector) -> NSView in
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let lbl = NSTextField(labelWithString: label)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.font = VisionFont.ui(size: 9.5, weight: .medium)
            lbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
            row.addSubview(lbl)
            slider.translatesAutoresizingMaskIntoConstraints = false
            slider.controlSize = .small
            slider.isContinuous = true
            slider.target = self
            slider.action = action
            slider.onDragEnded = { [weak self] in self?.commitDuckRuleChange(recompute: true) }
            row.addSubview(slider)
            valueLbl.translatesAutoresizingMaskIntoConstraints = false
            valueLbl.font = VisionFont.tabular(size: 9.5, weight: .semibold)
            valueLbl.alignment = .right
            row.addSubview(valueLbl)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 18),
                lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                lbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                lbl.widthAnchor.constraint(equalToConstant: 72),
                slider.leadingAnchor.constraint(equalTo: lbl.trailingAnchor, constant: 4),
                slider.trailingAnchor.constraint(equalTo: valueLbl.leadingAnchor, constant: -4),
                slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                slider.heightAnchor.constraint(equalToConstant: 16),
                valueLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                valueLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                valueLbl.widthAnchor.constraint(equalToConstant: 42)
            ])
            return row
        }

        let rAmount = makeDuckSliderRow("Riduzione", duckAmountSlider, duckAmountLabel, #selector(onDuckAmountChanged))
        let rSens = makeDuckSliderRow("Sensibilità", duckSensSlider, duckSensLabel, #selector(onDuckSensChanged))
        let rShort = makeDuckSliderRow("Pausa Breve", duckShortSlider, duckShortLabel, #selector(onDuckShortChanged))
        let rLong = makeDuckSliderRow("Pausa Lunga", duckLongSlider, duckLongLabel, #selector(onDuckLongChanged))
        let rPartial = makeDuckSliderRow("Respiro Medie", duckPartialSlider, duckPartialLabel, #selector(onDuckPartialChanged))

        let slidersStack = NSStackView(views: [rAmount, rSens, rShort, rLong, rPartial])
        slidersStack.translatesAutoresizingMaskIntoConstraints = false
        slidersStack.orientation = .vertical
        slidersStack.alignment = .leading
        slidersStack.spacing = 6
        duckCard.addSubview(slidersStack)
        for v in [rAmount, rSens, rShort, rLong, rPartial] {
            v.widthAnchor.constraint(equalTo: slidersStack.widthAnchor).isActive = true
        }

        duckStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        duckStatusLabel.font = VisionFont.ui(size: 9.5, weight: .regular)
        duckStatusLabel.textColor = NSColor(calibratedWhite: 0.60, alpha: 1.0)
        duckCard.addSubview(duckStatusLabel)

        duckRecomputeBtn.translatesAutoresizingMaskIntoConstraints = false
        duckRecomputeBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        duckRecomputeBtn.target = self
        duckRecomputeBtn.action = #selector(onDuckRecomputeClicked)
        duckCard.addSubview(duckRecomputeBtn)

        NSLayoutConstraint.activate([
            duckTitle.topAnchor.constraint(equalTo: duckCard.topAnchor, constant: 8),
            duckTitle.centerXAnchor.constraint(equalTo: duckCard.centerXAnchor),
            duckTitle.leadingAnchor.constraint(greaterThanOrEqualTo: duckToggleButton.trailingAnchor, constant: 4),
            duckTitle.trailingAnchor.constraint(lessThanOrEqualTo: duckResetButton.leadingAnchor, constant: -4),

            duckToggleButton.centerYAnchor.constraint(equalTo: duckTitle.centerYAnchor),
            duckToggleButton.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 6),
            duckToggleButton.widthAnchor.constraint(equalToConstant: 20),
            duckToggleButton.heightAnchor.constraint(equalToConstant: 18),

            duckResetButton.centerYAnchor.constraint(equalTo: duckTitle.centerYAnchor),
            duckResetButton.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -6),
            duckResetButton.widthAnchor.constraint(equalToConstant: 20),
            duckResetButton.heightAnchor.constraint(equalToConstant: 18),

            targetsTitle.topAnchor.constraint(equalTo: duckTitle.bottomAnchor, constant: 10),
            targetsTitle.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            targetsTitle.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),

            duckTargetsRow.topAnchor.constraint(equalTo: targetsTitle.bottomAnchor, constant: 4),
            duckTargetsRow.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            duckTargetsRow.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),
            duckTargetsRow.heightAnchor.constraint(equalToConstant: 22),

            sourcesTitle.topAnchor.constraint(equalTo: duckTargetsRow.bottomAnchor, constant: 8),
            sourcesTitle.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            sourcesTitle.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),

            duckSourcesRow.topAnchor.constraint(equalTo: sourcesTitle.bottomAnchor, constant: 4),
            duckSourcesRow.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            duckSourcesRow.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),
            duckSourcesRow.heightAnchor.constraint(equalToConstant: 22),

            slidersStack.topAnchor.constraint(equalTo: duckSourcesRow.bottomAnchor, constant: 10),
            slidersStack.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            slidersStack.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),

            duckStatusLabel.topAnchor.constraint(equalTo: slidersStack.bottomAnchor, constant: 8),
            duckStatusLabel.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            duckStatusLabel.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),

            duckRecomputeBtn.topAnchor.constraint(equalTo: duckStatusLabel.bottomAnchor, constant: 6),
            duckRecomputeBtn.leadingAnchor.constraint(equalTo: duckCard.leadingAnchor, constant: 10),
            duckRecomputeBtn.trailingAnchor.constraint(equalTo: duckCard.trailingAnchor, constant: -10),
            duckRecomputeBtn.heightAnchor.constraint(equalToConstant: 22),
            duckRecomputeBtn.bottomAnchor.constraint(equalTo: duckCard.bottomAnchor, constant: -8)
        ])

        for v in [fmtCard, volCard, viCard, duckCard] {
            trackAudioControlsStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: trackAudioControlsStack.widthAnchor).isActive = true
        }
    }

    private func refreshTrackAudioUI(track: TimelineTrack, model: TimelineModel) {
        isRefreshingUI = true
        defer { isRefreshingUI = false }

        clipNameLabel.stringValue = "Traccia Audio \(track.name)"
        let clipCount = track.clips.count
        let stateTag = track.isEnabled ? "" : " • MUTA"
        clipInfoLabel.stringValue = "\(track.channelFormat.displayName) • \(clipCount) clip\(stateTag)"

        for (idx, fmt) in AudioTrackChannelFormat.allCases.enumerated() where idx < trFormatButtons.count {
            trFormatButtons[idx].isAccentActive = (track.channelFormat == fmt)
        }

        trVolumeSlider.doubleValue = max(-60.0, min(12.0, track.volumeDb))
        if track.volumeDb <= -59.5 {
            trVolumeValueLabel.stringValue = "−∞ dB"
            trVolumeValueLabel.textColor = .systemRed
            trMuteButton.isAccentActive = true
        } else {
            trVolumeValueLabel.stringValue = String(format: "%+.1f dB", track.volumeDb)
            trVolumeValueLabel.textColor = abs(track.volumeDb) > 0.05 ? .systemCyan : .white
            trMuteButton.isAccentActive = false
        }

        let vi = track.voiceIsolation
        trVIToggleButton.image = Lucide.template(.power, size: 12)
        trVIToggleButton.isAccentActive = vi.isEnabled
        if let engIdx = VoiceIsolationEngineMode.allCases.firstIndex(of: vi.engine) {
            trVIEngineDropdown.selectItem(at: engIdx)
        }
        let pct = vi.clampedIntensity * 100.0
        trVIIntensitySlider.doubleValue = pct
        trVIIntensityLabel.stringValue = String(format: "%.0f%%", pct)
        trVIIntensityLabel.textColor = vi.isActive ? .systemCyan : .white

        if vi.isActive {
            let validClips = track.clips.filter { $0.isEnabled && !$0.isOrphan }
            let cachedCount = validClips.filter {
                let eff = model.effectiveVoiceIsolation(for: $0, on: track)
                return VoiceIsolationEngine.shared.cachedStem(for: $0, effectiveVI: eff) != nil
            }.count
            if validClips.isEmpty {
                trVIStatusLabel.stringValue = "Attivo sulla traccia (nessuna clip audio)."
            } else if cachedCount == validClips.count {
                trVIStatusLabel.stringValue = "Cache pronta: \(cachedCount)/\(validClips.count) clip."
            } else {
                trVIStatusLabel.stringValue = "Elaborazione cache: \(cachedCount)/\(validClips.count) clip pronte..."
            }
        } else {
            trVIStatusLabel.stringValue = "Applica l'isolamento vocale a tutte le clip della traccia."
        }

        // Auto-Ducker rule bound strictly to this track (never reuse a stale draft from another track).
        let persistedRule = model.duckingRule(forTargetTrackId: track.id)
        let rule = persistedRule ?? AudioDuckingRule(isEnabled: false, targetTrackIds: [track.id], sourceTrackIds: [])
        editingDuckRule = rule
        editingDuckRuleTrackId = track.id

        duckToggleButton.image = Lucide.template(.power, size: 12)
        duckToggleButton.isAccentActive = rule.isEnabled

        // Rebuild dynamic track pill buttons
        for v in duckTargetsRow.arrangedSubviews { duckTargetsRow.removeArrangedSubview(v); v.removeFromSuperview() }
        for v in duckSourcesRow.arrangedSubviews { duckSourcesRow.removeArrangedSubview(v); v.removeFromSuperview() }
        duckTargetBtns.removeAll()
        duckSourceBtns.removeAll()

        let tracks = model.audioTracks
        let isRuleConfigured = (persistedRule != nil)
        for tr in tracks {
            let ownedByOtherRule = model.audioDuckingRules.contains {
                $0.id != rule.id &&
                $0.targetTrackIds.contains(tr.id) &&
                ($0.isEnabled || !$0.sourceTrackIds.isEmpty || $0.targetTrackIds.count > 1)
            }
            let tBtn = FlatButton(title: tr.name)
            tBtn.tag = tr.id
            tBtn.font = VisionFont.ui(size: 9.5, weight: .semibold)
            tBtn.activeTintColor = .systemOrange
            tBtn.isAccentActive = rule.targetTrackIds.contains(tr.id) && (rule.isEnabled || isRuleConfigured)
            tBtn.isEnabled = !ownedByOtherRule
            tBtn.toolTip = ownedByOtherRule
                ? "\(tr.name) appartiene già a un altro gruppo Auto-Ducker"
                : "Raggruppa \(tr.name) nel bus musica duckato"
            tBtn.target = self
            tBtn.action = #selector(onDuckTargetPillClicked(_:))
            duckTargetBtns[tr.id] = tBtn
            duckTargetsRow.addArrangedSubview(tBtn)

            let hasVI = tr.voiceIsolation.isActive || tr.clips.contains { $0.voiceIsolation.isActive }
            let sTitle = hasVI ? "\(tr.name)•" : tr.name
            let sBtn = FlatButton(title: sTitle)
            sBtn.tag = tr.id
            sBtn.font = VisionFont.ui(size: 9.5, weight: .semibold)
            sBtn.activeTintColor = .systemTeal
            sBtn.isAccentActive = rule.sourceTrackIds.contains(tr.id)
            sBtn.isEnabled = !rule.targetTrackIds.contains(tr.id)
            sBtn.toolTip = hasVI
                ? "Ascolta \(tr.name) (post-Voice Isolation attivo)"
                : "Ascolta \(tr.name) come sorgente parlato"
            sBtn.target = self
            sBtn.action = #selector(onDuckSourcePillClicked(_:))
            duckSourceBtns[tr.id] = sBtn
            duckSourcesRow.addArrangedSubview(sBtn)
        }

        duckAmountSlider.doubleValue = rule.clampedDuckAmountDb
        duckAmountLabel.stringValue = String(format: "%.0f dB", rule.clampedDuckAmountDb)
        duckSensSlider.doubleValue = rule.clampedSensitivityDb
        duckSensLabel.stringValue = String(format: "%.0f dB", rule.clampedSensitivityDb)
        duckShortSlider.doubleValue = rule.clampedShortPauseHoldSeconds
        duckShortLabel.stringValue = String(format: "%.1f s", rule.clampedShortPauseHoldSeconds)
        duckLongSlider.doubleValue = rule.clampedLongPauseFullLiftSeconds
        duckLongLabel.stringValue = String(format: "%.1f s", rule.clampedLongPauseFullLiftSeconds)
        duckPartialSlider.doubleValue = rule.clampedPartialLiftPercent * 100.0
        duckPartialLabel.stringValue = String(format: "%.0f%%", rule.clampedPartialLiftPercent * 100.0)

        if !rule.isEnabled {
            let fedRules = model.duckingRulesUsingSourceTrack(track.id)
            if !fedRules.isEmpty {
                let busNames = fedRules
                    .map { $0.targetTrackIds.map { "A\($0 + 1)" }.joined(separator: "+") }
                    .joined(separator: ", ")
                duckStatusLabel.stringValue = "Sorgente parlato attiva per il bus \(busNames)."
            } else {
                duckStatusLabel.stringValue = "Disattivo — raggruppa le tracce musica e scegli le sorgenti parlato."
            }
        } else if rule.sourceTrackIds.isEmpty {
            duckStatusLabel.stringValue = "Seleziona almeno una traccia sorgente (es. A2, A3)."
        } else if BackgroundJobsManager.shared.isTrackCaching(track.id) {
            duckStatusLabel.stringValue = "Analisi post-VI in corso..."
        } else if let env = AudioDuckerEngine.shared.cachedEnvelope(for: rule, in: model) {
            let tg = rule.targetTrackIds.map { "A\($0 + 1)" }.joined(separator: "+")
            duckStatusLabel.stringValue = "Pronto (\(tg)): \(env.speechIntervalCount) segmenti parlato."
        } else {
            duckStatusLabel.stringValue = "In attesa di calcolo envelope..."
        }
    }

    private func commitDuckRuleChange(recompute: Bool) {
        guard !isRefreshingUI,
              let model = timelineModel,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        model.upsertDuckingRule(rule)
        rule = model.duckingRule(forTargetTrackId: tid) ?? rule
        editingDuckRule = rule
        onAudioDuckerChanged?(recompute && rule.isEnabled)
        refreshFromModel()
    }

    @objc private func onTrackFormatClicked(_ sender: NSButton) {
        guard let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        let cases = AudioTrackChannelFormat.allCases
        guard sender.tag >= 0 && sender.tag < cases.count else { return }
        if model.setAudioTrackChannelFormat(trackId: tid, format: cases[sender.tag]) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    @objc private func onTrackVolumeSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        if model.setAudioTrackVolumeDb(trackId: tid, volumeDb: sender.doubleValue) {
            onAudioTrackChanged?(tid, true)
            if sender.doubleValue <= -59.5 {
                trVolumeValueLabel.stringValue = "−∞ dB"
                trVolumeValueLabel.textColor = .systemRed
            } else {
                trVolumeValueLabel.stringValue = String(format: "%+.1f dB", sender.doubleValue)
                trVolumeValueLabel.textColor = abs(sender.doubleValue) > 0.05 ? .systemCyan : .white
            }
        }
    }

    @objc private func onTrackVolumeResetClicked() {
        guard let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        if model.setAudioTrackVolumeDb(trackId: tid, volumeDb: 0.0) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    @objc private func onTrackMuteClicked() {
        guard let model = timelineModel, let tid = activeTrackIdForInspector,
              let tr = model.audioTracks.first(where: { $0.id == tid }) else { return }
        let nextDb = tr.volumeDb <= -59.5 ? 0.0 : -60.0
        if model.setAudioTrackVolumeDb(trackId: tid, volumeDb: nextDb) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    @objc private func onTrackVIToggleClicked() {
        guard let model = timelineModel, let tid = activeTrackIdForInspector,
              let tr = model.audioTracks.first(where: { $0.id == tid }) else { return }
        if model.setAudioTrackVoiceIsolation(trackId: tid, isEnabled: !tr.voiceIsolation.isEnabled) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    @objc private func onTrackVIResetClicked() {
        guard let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        if model.setAudioTrackVoiceIsolation(trackId: tid, isEnabled: false, engine: .appleNeural, intensity: 0.85) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    private func onTrackVIEngineSelected(index: Int) {
        guard !isRefreshingUI, let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        let modes = VoiceIsolationEngineMode.allCases
        guard index >= 0 && index < modes.count else { return }
        if model.setAudioTrackVoiceIsolation(trackId: tid, engine: modes[index]) {
            onAudioTrackChanged?(tid, true)
            refreshFromModel()
        }
    }

    @objc private func onTrackVIIntensityChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        let pct = max(0.0, min(100.0, sender.doubleValue))
        trVIIntensityLabel.stringValue = String(format: "%.0f%%", pct)
        if model.setAudioTrackVoiceIsolation(trackId: tid, intensity: pct / 100.0) {
            onAudioTrackChanged?(tid, false)
        }
    }

    @objc private func onDuckToggleClicked() {
        guard let model = timelineModel,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.isEnabled.toggle()
        editingDuckRule = rule
        model.upsertDuckingRule(rule)
        onAudioDuckerChanged?(rule.isEnabled)
        refreshFromModel()
    }

    @objc private func onDuckResetClicked() {
        guard let model = timelineModel, let tid = activeTrackIdForInspector else { return }
        if let existing = model.duckingRule(forTargetTrackId: tid) {
            model.removeDuckingRule(id: existing.id)
        }
        editingDuckRule = AudioDuckingRule(isEnabled: false, targetTrackIds: [tid], sourceTrackIds: [])
        editingDuckRuleTrackId = tid
        onAudioDuckerChanged?(false)
        refreshFromModel()
    }

    @objc private func onDuckTargetPillClicked(_ sender: NSButton) {
        guard let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        let clicked = sender.tag
        if rule.targetTrackIds.contains(clicked) {
            if rule.targetTrackIds.count > 1 {
                rule.targetTrackIds.removeAll { $0 == clicked }
            } else {
                // Keep at least the currently inspected track in target group
                rule.targetTrackIds = [tid]
            }
        } else {
            rule.targetTrackIds.append(clicked)
            rule.targetTrackIds = Array(Set(rule.targetTrackIds)).sorted()
            rule.sourceTrackIds.removeAll { $0 == clicked }
        }
        editingDuckRule = rule
        commitDuckRuleChange(recompute: true)
    }

    @objc private func onDuckSourcePillClicked(_ sender: NSButton) {
        guard let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        let clicked = sender.tag
        guard !rule.targetTrackIds.contains(clicked) else { return }
        if rule.sourceTrackIds.contains(clicked) {
            rule.sourceTrackIds.removeAll { $0 == clicked }
        } else {
            rule.sourceTrackIds.append(clicked)
            rule.sourceTrackIds = Array(Set(rule.sourceTrackIds)).sorted()
        }
        editingDuckRule = rule
        commitDuckRuleChange(recompute: true)
    }

    @objc private func onDuckAmountChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.duckAmountDb = sender.doubleValue
        editingDuckRule = rule
        duckAmountLabel.stringValue = String(format: "%.0f dB", rule.clampedDuckAmountDb)
    }

    @objc private func onDuckSensChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.sensitivityDb = sender.doubleValue
        editingDuckRule = rule
        duckSensLabel.stringValue = String(format: "%.0f dB", rule.clampedSensitivityDb)
    }

    @objc private func onDuckShortChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.shortPauseHoldSeconds = sender.doubleValue
        if rule.longPauseFullLiftSeconds < rule.shortPauseHoldSeconds + 1.0 {
            rule.longPauseFullLiftSeconds = min(30.0, rule.shortPauseHoldSeconds + 1.0)
            duckLongSlider.doubleValue = rule.longPauseFullLiftSeconds
            duckLongLabel.stringValue = String(format: "%.1f s", rule.longPauseFullLiftSeconds)
        }
        editingDuckRule = rule
        duckShortLabel.stringValue = String(format: "%.1f s", rule.clampedShortPauseHoldSeconds)
    }

    @objc private func onDuckLongChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.longPauseFullLiftSeconds = max(rule.shortPauseHoldSeconds + 1.0, sender.doubleValue)
        editingDuckRule = rule
        duckLongLabel.stringValue = String(format: "%.1f s", rule.clampedLongPauseFullLiftSeconds)
    }

    @objc private func onDuckPartialChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI,
              let tid = activeTrackIdForInspector,
              editingDuckRuleTrackId == tid,
              var rule = editingDuckRule else { return }
        rule.partialLiftPercent = sender.doubleValue / 100.0
        editingDuckRule = rule
        duckPartialLabel.stringValue = String(format: "%.0f%%", rule.clampedPartialLiftPercent * 100.0)
    }

    @objc private func onDuckRecomputeClicked() {
        commitDuckRuleChange(recompute: true)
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
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.140, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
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
        lbl.font = VisionFont.ui(size: 10.5, weight: .medium)
        lbl.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        row.addSubview(lbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = VisionFont.tabular(size: 10.5, weight: .semibold)
        valueLabel.textColor = .white
        valueLabel.alignment = .right
        row.addSubview(valueLabel)

        resetButton.translatesAutoresizingMaskIntoConstraints = false
        resetButton.font = VisionFont.ui(size: 10, weight: .bold)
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
            extra.font = VisionFont.ui(size: 10, weight: .semibold)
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
        hybridSlotCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.078, alpha: 1.0).cgColor
        hybridSlotCard.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.35).cgColor
        hybridSlotCard.layer?.borderWidth = 1.0
        hybridSlotCard.layer?.cornerRadius = 6

        videoSlotR1Btn.translatesAutoresizingMaskIntoConstraints = false
        videoSlotR1Btn.font = VisionFont.tabular(size: 10.5, weight: .semibold)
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

        // Helper: collapsible card where clicking the centered title toggles expand/collapse (no chevron!).
        // Optionally places a left action icon (e.g. .power) where the chevron used to be.
        func makeCollapsibleVideoCard(
            title: String,
            leftIconBtn: FlatButton? = nil,
            resetBtn: FlatButton,
            isExpanded: Bool,
            toggleAction: Selector,
            resetAction: Selector,
            resetToolTip: String
        ) -> (card: NSView, body: NSStackView) {
            let card = NSView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.wantsLayer = true
            card.layer?.backgroundColor = NSColor(calibratedWhite: 0.062, alpha: 1.0).cgColor
            card.layer?.borderColor = NSColor(calibratedWhite: 0.120, alpha: 1.0).cgColor
            card.layer?.borderWidth = 1.0
            card.layer?.cornerRadius = 6

            let header = NSView()
            header.translatesAutoresizingMaskIntoConstraints = false

            let titleBtn = FlatButton(title: title)
            titleBtn.translatesAutoresizingMaskIntoConstraints = false
            titleBtn.isBoxless = true
            titleBtn.font = VisionFont.ui(size: 9.5, weight: .bold)
            titleBtn.toolTip = "Clicca per espandere/comprimere \(title)"
            titleBtn.target = self
            titleBtn.action = toggleAction
            header.addSubview(titleBtn)

            resetBtn.translatesAutoresizingMaskIntoConstraints = false
            styleResetIconButton(resetBtn, toolTip: resetToolTip)
            resetBtn.target = self
            resetBtn.action = resetAction
            header.addSubview(resetBtn)

            var hCons: [NSLayoutConstraint] = [
                header.heightAnchor.constraint(equalToConstant: 24),
                titleBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                titleBtn.centerXAnchor.constraint(equalTo: header.centerXAnchor),
                titleBtn.heightAnchor.constraint(equalToConstant: 20),
                titleBtn.trailingAnchor.constraint(lessThanOrEqualTo: resetBtn.leadingAnchor, constant: -4),

                resetBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                resetBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
                resetBtn.widthAnchor.constraint(equalToConstant: 20),
                resetBtn.heightAnchor.constraint(equalToConstant: 18)
            ]

            if let leftBtn = leftIconBtn {
                leftBtn.translatesAutoresizingMaskIntoConstraints = false
                header.addSubview(leftBtn)
                hCons.append(contentsOf: [
                    leftBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                    leftBtn.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 6),
                    leftBtn.widthAnchor.constraint(equalToConstant: 20),
                    leftBtn.heightAnchor.constraint(equalToConstant: 18),
                    titleBtn.leadingAnchor.constraint(greaterThanOrEqualTo: leftBtn.trailingAnchor, constant: 4)
                ])
            } else {
                hCons.append(titleBtn.leadingAnchor.constraint(greaterThanOrEqualTo: header.leadingAnchor, constant: 26))
            }
            NSLayoutConstraint.activate(hCons)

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
            lLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
            lLbl.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
            row.addSubview(lLbl)

            leftField.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(leftField)

            let rLbl = NSTextField(labelWithString: rightLabel)
            rLbl.translatesAutoresizingMaskIntoConstraints = false
            rLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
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

        // 1b) Inline Segment-wise Orientation (no container box, no discrepancy warning)
        let orientationSection = NSView()
        orientationSection.translatesAutoresizingMaskIntoConstraints = false

        let orientLbl = orientTitleLabel
        orientLbl.translatesAutoresizingMaskIntoConstraints = false
        orientLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        orientLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        orientLbl.alignment = .left
        orientationSection.addSubview(orientLbl)

        let orientRow = NSStackView(views: orientationBtns)
        orientRow.translatesAutoresizingMaskIntoConstraints = false
        orientRow.orientation = .horizontal
        orientRow.distribution = .fillEqually
        orientRow.spacing = 4
        for (idx, btn) in orientationBtns.enumerated() {
            btn.tag = idx
            btn.font = VisionFont.tabular(size: 10.5, weight: .semibold)
            btn.activeTintColor = .systemCyan
            btn.toolTip = "Orientamento dello spezzone (0°/90°/180°/270°)"
            btn.target = self
            btn.action = #selector(onSegmentOrientationClicked(_:))
        }
        orientationSection.addSubview(orientRow)

        NSLayoutConstraint.activate([
            orientLbl.topAnchor.constraint(equalTo: orientationSection.topAnchor, constant: 2),
            orientLbl.leadingAnchor.constraint(equalTo: orientationSection.leadingAnchor),
            orientLbl.trailingAnchor.constraint(equalTo: orientationSection.trailingAnchor),

            orientRow.topAnchor.constraint(equalTo: orientLbl.bottomAnchor, constant: 4),
            orientRow.leadingAnchor.constraint(equalTo: orientationSection.leadingAnchor),
            orientRow.trailingAnchor.constraint(equalTo: orientationSection.trailingAnchor),
            orientRow.bottomAnchor.constraint(equalTo: orientationSection.bottomAnchor, constant: -2),
            orientRow.heightAnchor.constraint(equalToConstant: 22)
        ])

        // 2) Inline Scaling Row (no container box)
        let scalingRow = NSView()
        scalingRow.translatesAutoresizingMaskIntoConstraints = false

        let scalingLbl = NSTextField(labelWithString: "Scaling")
        scalingLbl.translatesAutoresizingMaskIntoConstraints = false
        scalingLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        scalingLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        scalingRow.addSubview(scalingLbl)

        scalingDropdown.translatesAutoresizingMaskIntoConstraints = false
        for mode in ClipScalingMode.allCases {
            scalingDropdown.addItem(withTitle: mode.displayName)
        }
        scalingDropdown.onSelectionChanged = { [weak self] idx, _ in
            self?.onScalingModeSelected(index: idx)
        }
        scalingRow.addSubview(scalingDropdown)

        resetScalingBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(resetScalingBtn, toolTip: "Ripristina scaling predefinito")
        resetScalingBtn.target = self
        resetScalingBtn.action = #selector(onResetScalingClicked)
        scalingRow.addSubview(resetScalingBtn)

        NSLayoutConstraint.activate([
            scalingRow.heightAnchor.constraint(equalToConstant: 24),
            scalingLbl.leadingAnchor.constraint(equalTo: scalingRow.leadingAnchor),
            scalingLbl.centerYAnchor.constraint(equalTo: scalingRow.centerYAnchor),
            scalingLbl.widthAnchor.constraint(equalToConstant: 44),

            scalingDropdown.leadingAnchor.constraint(equalTo: scalingLbl.trailingAnchor, constant: 4),
            scalingDropdown.trailingAnchor.constraint(equalTo: resetScalingBtn.leadingAnchor, constant: -4),
            scalingDropdown.centerYAnchor.constraint(equalTo: scalingRow.centerYAnchor),
            scalingDropdown.heightAnchor.constraint(equalToConstant: 22),

            resetScalingBtn.trailingAnchor.constraint(equalTo: scalingRow.trailingAnchor),
            resetScalingBtn.centerYAnchor.constraint(equalTo: scalingRow.centerYAnchor),
            resetScalingBtn.widthAnchor.constraint(equalToConstant: 20),
            resetScalingBtn.heightAnchor.constraint(equalToConstant: 18)
        ])

        // 3) Collapsible Transform Card (click title to toggle; no chevron)
        let (transformCard, transformBody) = makeCollapsibleVideoCard(
            title: "TRASFORMAZIONE",
            leftIconBtn: nil,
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
        rotLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        rotLbl.textColor = NSColor(calibratedWhite: 0.66, alpha: 1.0)
        autoRotateBtn.translatesAutoresizingMaskIntoConstraints = false
        autoRotateBtn.image = Lucide.template(.wandSparkles, size: 11)
        autoRotateBtn.imagePosition = .imageLeading
        autoRotateBtn.font = VisionFont.ui(size: 9.5, weight: .semibold)
        autoRotateBtn.activeTintColor = .systemCyan
        autoRotateBtn.toolTip = "Auto-Rotazione sul frame visibile: rileva orizzonte o linee e allinea (toggle OFF azzera)"
        autoRotateBtn.target = self
        autoRotateBtn.action = #selector(onAutoRotateToggled)
        rotField.translatesAutoresizingMaskIntoConstraints = false
        rotRow.addSubview(rotLbl)
        rotRow.addSubview(autoRotateBtn)
        rotRow.addSubview(rotField)
        NSLayoutConstraint.activate([
            rotRow.heightAnchor.constraint(equalToConstant: 21),
            rotLbl.leadingAnchor.constraint(equalTo: rotRow.leadingAnchor),
            rotLbl.centerYAnchor.constraint(equalTo: rotRow.centerYAnchor),
            autoRotateBtn.trailingAnchor.constraint(equalTo: rotField.leadingAnchor, constant: -6),
            autoRotateBtn.centerYAnchor.constraint(equalTo: rotRow.centerYAnchor),
            autoRotateBtn.widthAnchor.constraint(equalToConstant: 56),
            autoRotateBtn.heightAnchor.constraint(equalToConstant: 20),
            rotField.trailingAnchor.constraint(equalTo: rotRow.trailingAnchor),
            rotField.centerYAnchor.constraint(equalTo: rotRow.centerYAnchor),
            rotField.heightAnchor.constraint(equalToConstant: 20),
            rotField.widthAnchor.constraint(equalToConstant: 72)
        ])

        perspectiveAutoZoomCheck.translatesAutoresizingMaskIntoConstraints = false
        perspectiveAutoZoomCheck.font = VisionFont.ui(size: 10, weight: .semibold)
        perspectiveAutoZoomCheck.activeTintColor = .systemCyan
        perspectiveAutoZoomCheck.toolTip = "Auto-Crop cumulativo per Rotazione, Prospettiva e Zoom: croppa solo il minimo necessario senza sovrapporre crop già presenti"
        perspectiveAutoZoomCheck.target = self
        perspectiveAutoZoomCheck.action = #selector(onPerspectiveAutoZoomToggled)

        let anchorPairRow = makePairedFieldRow(leftLabel: "Anchor X", leftField: anchorXField, rightLabel: "Y", rightField: anchorYField)

        flipHBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        flipVBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        flipHBtn.target = self
        flipHBtn.action = #selector(onFlipHClicked)
        flipVBtn.target = self
        flipVBtn.action = #selector(onFlipVClicked)
        let flipRow = NSStackView(views: [flipHBtn, flipVBtn])
        flipRow.translatesAutoresizingMaskIntoConstraints = false
        flipRow.orientation = .horizontal
        flipRow.distribution = .fillEqually
        flipRow.spacing = 6

        // Exact requested order inside TRASFORMAZIONE:
        // Scaling, Zoom, Pos, Anchor, Rotazione (+ Auto-Rotate), Auto-Crop (Cumulativo), Orientamento, Prospettiva, Flip H/V
        let makeSep = { () -> NSView in
            let s = NSView()
            s.translatesAutoresizingMaskIntoConstraints = false
            s.wantsLayer = true
            s.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
            s.heightAnchor.constraint(equalToConstant: 1).isActive = true
            return s
        }
        for view in [scalingRow, makeSep(), zoomPairRow, posPairRow, anchorPairRow, rotRow, perspectiveAutoZoomCheck, makeSep(), orientationSection, makeSep(), makePerspectiveCard(), makeSep(), flipRow] {
            transformBody.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: transformBody.widthAnchor, constant: -20).isActive = true
        }
        perspectiveAutoZoomCheck.heightAnchor.constraint(equalToConstant: 22).isActive = true
        flipRow.heightAnchor.constraint(equalToConstant: 22).isActive = true

        // 4) Collapsible Crop Card (title "RITAGLIO", click title to toggle; no chevron)
        let (cropCard, cropBody) = makeCollapsibleVideoCard(
            title: "RITAGLIO",
            leftIconBtn: nil,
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

        // 5) Collapsible Dynamic Zoom Card (power icon on left, click title to toggle)
        dynamicZoomToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomToggleBtn.title = ""
        dynamicZoomToggleBtn.image = Lucide.template(.power, size: 12)
        dynamicZoomToggleBtn.imagePosition = .imageOnly
        dynamicZoomToggleBtn.isBoxless = true
        dynamicZoomToggleBtn.activeTintColor = .systemRed
        dynamicZoomToggleBtn.toolTip = "Attiva/Disattiva Dynamic Zoom"
        dynamicZoomToggleBtn.target = self
        dynamicZoomToggleBtn.action = #selector(onDynamicZoomToggleClicked)

        let (dynamicZoomCard, dynamicZoomBody) = makeCollapsibleVideoCard(
            title: "DYNAMIC ZOOM",
            leftIconBtn: dynamicZoomToggleBtn,
            resetBtn: dynamicZoomResetBtn,
            isExpanded: isDynamicZoomSectionExpanded,
            toggleAction: #selector(onToggleDynamicZoomSectionClicked),
            resetAction: #selector(onDynamicZoomResetClicked),
            resetToolTip: "Ripristina Dynamic Zoom"
        )
        self.dynamicZoomBodyView = dynamicZoomBody
        populateDynamicZoomBody(dynamicZoomBody)

        // 6) Collapsible Stabilization Card (power icon on left, click title to toggle)
        stabToggleBtn.translatesAutoresizingMaskIntoConstraints = false
        stabToggleBtn.title = ""
        stabToggleBtn.image = Lucide.template(.power, size: 12)
        stabToggleBtn.imagePosition = .imageOnly
        stabToggleBtn.isBoxless = true
        stabToggleBtn.activeTintColor = .systemRed
        stabToggleBtn.toolTip = "Attiva/disattiva stabilizzazione video non distruttiva"
        stabToggleBtn.target = self
        stabToggleBtn.action = #selector(onStabToggleClicked)

        let (stabCard, stabBody) = makeCollapsibleVideoCard(
            title: "STABILIZZAZIONE",
            leftIconBtn: stabToggleBtn,
            resetBtn: stabResetBtn,
            isExpanded: isStabSectionExpanded,
            toggleAction: #selector(onToggleStabSectionClicked),
            resetAction: #selector(onStabResetClicked),
            resetToolTip: "Ripristina e disattiva stabilizzazione"
        )
        self.stabBodyView = stabBody
        populateStabilizationBody(stabBody)

        // 7) Modifiche Card (single row of 3 icon-only buttons: Copy, Paste, Reset)
        let (propCard, propBody) = makeVideoCard(title: "MODIFICHE")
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
        // Inline perspective controls (no container box; wand icon on LEFT, reset on RIGHT, Auto-Zoom as FlatButton)
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false

        perspectiveAutoBtn.translatesAutoresizingMaskIntoConstraints = false
        perspectiveAutoBtn.title = ""
        perspectiveAutoBtn.image = Lucide.template(.wandSparkles, size: 12)
        perspectiveAutoBtn.imagePosition = .imageOnly
        perspectiveAutoBtn.isBoxless = true
        perspectiveAutoBtn.toolTip = "Auto-livellamento su primo frame (linee verticali/orizzontali + rotazione) su tutte le clip selezionate"
        perspectiveAutoBtn.target = self
        perspectiveAutoBtn.action = #selector(onPerspectiveAutoClicked)
        card.addSubview(perspectiveAutoBtn)

        let titleLbl = NSTextField(labelWithString: "PROSPETTIVA")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = VisionFont.ui(size: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        titleLbl.alignment = .center
        card.addSubview(titleLbl)

        perspectiveResetBtn.translatesAutoresizingMaskIntoConstraints = false
        styleResetIconButton(perspectiveResetBtn, toolTip: "Ripristina Pitch/Yaw")
        perspectiveResetBtn.target = self
        perspectiveResetBtn.action = #selector(onPerspectiveResetClicked)
        card.addSubview(perspectiveResetBtn)

        let pLbl = NSTextField(labelWithString: "Pitch")
        pLbl.translatesAutoresizingMaskIntoConstraints = false
        pLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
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
        perspectivePitchLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
        perspectivePitchLabel.alignment = .right
        card.addSubview(perspectivePitchLabel)

        let yLbl = NSTextField(labelWithString: "Yaw")
        yLbl.translatesAutoresizingMaskIntoConstraints = false
        yLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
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
        perspectiveYawLabel.font = VisionFont.tabular(size: 9.5, weight: .semibold)
        perspectiveYawLabel.alignment = .right
        card.addSubview(perspectiveYawLabel)

        perspectiveStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        perspectiveStatusLabel.font = VisionFont.ui(size: 9.0, weight: .regular)
        perspectiveStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        perspectiveStatusLabel.lineBreakMode = .byTruncatingMiddle
        perspectiveStatusLabel.alignment = .center
        card.addSubview(perspectiveStatusLabel)

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 2),
            titleLbl.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            perspectiveAutoBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            perspectiveAutoBtn.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            perspectiveAutoBtn.widthAnchor.constraint(equalToConstant: 20),
            perspectiveAutoBtn.heightAnchor.constraint(equalToConstant: 18),

            perspectiveResetBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            perspectiveResetBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            perspectiveResetBtn.widthAnchor.constraint(equalToConstant: 20),
            perspectiveResetBtn.heightAnchor.constraint(equalToConstant: 18),

            pLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pLbl.centerYAnchor.constraint(equalTo: perspectivePitchSlider.centerYAnchor),
            pLbl.widthAnchor.constraint(equalToConstant: 32),

            perspectivePitchSlider.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 6),
            perspectivePitchSlider.leadingAnchor.constraint(equalTo: pLbl.trailingAnchor, constant: 4),
            perspectivePitchSlider.trailingAnchor.constraint(equalTo: perspectivePitchLabel.leadingAnchor, constant: -4),
            perspectivePitchSlider.heightAnchor.constraint(equalToConstant: 16),

            perspectivePitchLabel.centerYAnchor.constraint(equalTo: perspectivePitchSlider.centerYAnchor),
            perspectivePitchLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            perspectivePitchLabel.widthAnchor.constraint(equalToConstant: 36),

            yLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            yLbl.centerYAnchor.constraint(equalTo: perspectiveYawSlider.centerYAnchor),
            yLbl.widthAnchor.constraint(equalToConstant: 32),

            perspectiveYawSlider.topAnchor.constraint(equalTo: perspectivePitchSlider.bottomAnchor, constant: 6),
            perspectiveYawSlider.leadingAnchor.constraint(equalTo: yLbl.trailingAnchor, constant: 4),
            perspectiveYawSlider.trailingAnchor.constraint(equalTo: perspectiveYawLabel.leadingAnchor, constant: -4),
            perspectiveYawSlider.heightAnchor.constraint(equalToConstant: 16),

            perspectiveYawLabel.centerYAnchor.constraint(equalTo: perspectiveYawSlider.centerYAnchor),
            perspectiveYawLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            perspectiveYawLabel.widthAnchor.constraint(equalToConstant: 36),

            perspectiveStatusLabel.topAnchor.constraint(equalTo: perspectiveYawSlider.bottomAnchor, constant: 6),
            perspectiveStatusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            perspectiveStatusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            perspectiveStatusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -2)
        ])

        return card
    }

    private func populateDynamicZoomBody(_ body: NSStackView) {
        let makeRow = { (label: String, slider: VisionSlider, valueLbl: NSTextField) -> NSView in
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let lbl = NSTextField(labelWithString: label)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.font = VisionFont.ui(size: 9.5, weight: .medium)
            lbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
            row.addSubview(lbl)
            slider.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(slider)
            valueLbl.translatesAutoresizingMaskIntoConstraints = false
            valueLbl.font = VisionFont.tabular(size: 9.5, weight: .semibold)
            valueLbl.alignment = .right
            row.addSubview(valueLbl)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 18),
                lbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                lbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                lbl.widthAnchor.constraint(equalToConstant: 36),
                slider.leadingAnchor.constraint(equalTo: lbl.trailingAnchor, constant: 4),
                slider.trailingAnchor.constraint(equalTo: valueLbl.leadingAnchor, constant: -4),
                slider.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                slider.heightAnchor.constraint(equalToConstant: 16),
                valueLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                valueLbl.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                valueLbl.widthAnchor.constraint(equalToConstant: 36)
            ])
            return row
        }

        dynamicZoomScaleSlider.isContinuous = true
        dynamicZoomScaleSlider.isBipolar = false
        dynamicZoomScaleSlider.toolTip = "Zoom finale (>1.00 = Zoom In, <1.00 = Zoom Out)"
        dynamicZoomScaleSlider.target = self
        dynamicZoomScaleSlider.action = #selector(onDynamicZoomScaleChanged(_:))
        dynamicZoomScaleSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Dynamic Zoom")
        }

        dynamicZoomSpeedSlider.isContinuous = true
        dynamicZoomSpeedSlider.toolTip = "Velocità/progressione del Dynamic Zoom sulla durata della clip"
        dynamicZoomSpeedSlider.target = self
        dynamicZoomSpeedSlider.action = #selector(onDynamicZoomSpeedChanged(_:))
        dynamicZoomSpeedSlider.onDragEnded = { [weak self] in
            self?.commitPerspectiveSliderEnd("Velocità Dynamic Zoom")
        }

        let zRow = makeRow("Zoom", dynamicZoomScaleSlider, dynamicZoomScaleLabel)
        let sRow = makeRow("Vel.", dynamicZoomSpeedSlider, dynamicZoomSpeedLabel)

        let easeRow = NSView()
        easeRow.translatesAutoresizingMaskIntoConstraints = false
        let eLbl = NSTextField(labelWithString: "Curva")
        eLbl.translatesAutoresizingMaskIntoConstraints = false
        eLbl.font = VisionFont.ui(size: 9.5, weight: .medium)
        eLbl.textColor = NSColor(calibratedWhite: 0.68, alpha: 1.0)
        easeRow.addSubview(eLbl)

        dynamicZoomEasePopUp.translatesAutoresizingMaskIntoConstraints = false
        dynamicZoomEasePopUp.setItems(["Lineare", "Morbida (Ease)"])
        dynamicZoomEasePopUp.target = self
        dynamicZoomEasePopUp.action = #selector(onDynamicZoomEaseChanged)
        easeRow.addSubview(dynamicZoomEasePopUp)

        NSLayoutConstraint.activate([
            easeRow.heightAnchor.constraint(equalToConstant: 22),
            eLbl.leadingAnchor.constraint(equalTo: easeRow.leadingAnchor),
            eLbl.centerYAnchor.constraint(equalTo: easeRow.centerYAnchor),
            eLbl.widthAnchor.constraint(equalToConstant: 36),
            dynamicZoomEasePopUp.leadingAnchor.constraint(equalTo: eLbl.trailingAnchor, constant: 4),
            dynamicZoomEasePopUp.trailingAnchor.constraint(equalTo: easeRow.trailingAnchor),
            dynamicZoomEasePopUp.centerYAnchor.constraint(equalTo: easeRow.centerYAnchor),
            dynamicZoomEasePopUp.heightAnchor.constraint(equalToConstant: 20)
        ])

        for v in [zRow, sRow, easeRow] {
            body.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -20).isActive = true
        }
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
        let on = !perspectiveAutoZoomCheck.isAccentActive
        perspectiveAutoZoomCheck.isAccentActive = on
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

    private func visibleSourceTimesMap(for clips: [TimelineClip], playhead: CMTime?) -> [UUID: Double] {
        guard let playhead = playhead, playhead.isValid, playhead.isNumeric else { return [:] }
        let playheadSec = CMTimeGetSeconds(playhead)
        var map: [UUID: Double] = [:]
        for clip in clips {
            let srcIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let srcOut = max(srcIn, CMTimeGetSeconds(clip.sourceOut))
            let speed = max(0.05, clip.speed.isFinite ? clip.speed : 1.0)
            let tlStart = CMTimeGetSeconds(clip.timelineStart)
            let tlDur = (srcOut - srcIn) / speed
            if playheadSec >= tlStart && playheadSec <= tlStart + tlDur {
                let srcTime = srcIn + (playheadSec - tlStart) * speed
                map[clip.id] = max(srcIn, min(srcOut, srcTime))
            }
        }
        return map
    }

    @objc private func onAutoRotateToggled() {
        guard let model = timelineModel else { return }
        if autoRotateBtn.isAccentActive {
            mutateAndCommitVideoTransform(title: "Disattiva Auto-Rotazione") {
                $0.rotationDegrees = 0.0
            }
            perspectiveStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
            perspectiveStatusLabel.stringValue = "Rotazione azzerata"
            return
        }

        guard autoRotateTask == nil else { return }
        let playhead = currentPlayheadProvider?()
        let clips = model.resolvedInspectorVideoClips(playhead: playhead)
        guard !clips.isEmpty else { return }
        let timeMap = visibleSourceTimesMap(for: clips, playhead: playhead)
        let slot = currentVideoSlot
        autoRotateBtn.isEnabled = false
        perspectiveStatusLabel.stringValue = clips.count == 1 ? "Orizzonte…" : "Orizzonte 0/\(clips.count)…"
        perspectiveStatusLabel.textColor = .systemCyan

        autoRotateTask = Task.detached(priority: .userInitiated) { [weak self] in
            let suggestions = await PerspectiveAutoLevelEngine.analyzeBatch(
                clips: clips,
                sourceTimesByClipId: timeMap
            ) { cur, total, _ in
                if total > 1 {
                    DispatchQueue.main.async {
                        self?.perspectiveStatusLabel.stringValue = "Orizzonte \(cur)/\(total)…"
                    }
                }
            }
            await MainActor.run {
                guard let self = self else { return }
                self.autoRotateTask = nil
                self.autoRotateBtn.isEnabled = true
                var changedIds: [UUID] = []
                var lastDeg: Double = 0.0
                for s in suggestions where s.confidence >= 0.12 && abs(s.rotationDegrees) >= 0.25 {
                    let changed = model.setVideoTransform(clipIds: [s.clipId], slot: slot, notify: false) {
                        $0.rotationDegrees = s.rotationDegrees
                    }
                    if changed {
                        changedIds.append(s.clipId)
                        lastDeg = s.rotationDegrees
                    }
                }
                if !changedIds.isEmpty {
                    model.onModelChanged?()
                    self.onLiveTransformPreviewChanged?(changedIds, slot)
                    self.refreshFromModel()
                    (self.onCommittedTransformEdit ?? self.onCommittedEdit)?(
                        changedIds.count == 1 ? "Auto-Rotazione" : "Auto-Rotazione (\(changedIds.count) clip)"
                    )
                }
                if changedIds.isEmpty {
                    self.perspectiveStatusLabel.textColor = .systemOrange
                    self.perspectiveStatusLabel.stringValue = "Già allineato"
                } else if changedIds.count == 1 {
                    self.perspectiveStatusLabel.textColor = .systemGreen
                    self.perspectiveStatusLabel.stringValue = String(format: "Orizzonte %+.1f°", lastDeg)
                } else {
                    self.perspectiveStatusLabel.textColor = .systemGreen
                    self.perspectiveStatusLabel.stringValue = "Orizzonte OK (\(changedIds.count))"
                }
            }
        }
    }

    @objc private func onPerspectiveAutoClicked() {
        guard perspectiveAutoTask == nil, let model = timelineModel else { return }
        let playhead = currentPlayheadProvider?()
        let clips = model.resolvedInspectorVideoClips(playhead: playhead)
        guard !clips.isEmpty else { return }
        let timeMap = visibleSourceTimesMap(for: clips, playhead: playhead)
        let slot = currentVideoSlot
        perspectiveAutoBtn.isEnabled = false
        perspectiveStatusLabel.stringValue = "Analisi 0/\(clips.count)..."
        perspectiveStatusLabel.textColor = .systemCyan

        perspectiveAutoTask = Task.detached(priority: .userInitiated) { [weak self] in
            let suggestions = await PerspectiveAutoLevelEngine.analyzeBatch(
                clips: clips,
                sourceTimesByClipId: timeMap
            ) { cur, total, _ in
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
        autoRotateBtn.isAccentActive = abs(t.rotationDegrees) > 0.05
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
        perspectiveAutoZoomCheck.isAccentActive = t.autoPerspectiveZoom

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
    }

    @objc private func onToggleDynamicZoomSectionClicked() {
        isDynamicZoomSectionExpanded.toggle()
        dynamicZoomBodyView?.isHidden = !isDynamicZoomSectionExpanded
    }

    @objc private func onToggleStabSectionClicked() {
        isStabSectionExpanded.toggle()
        stabBodyView?.isHidden = !isStabSectionExpanded
    }

    private static func formatInspectorClipMeta(for clip: TimelineClip) -> String {
        let durStr = String(format: "%.2fs", CMTimeGetSeconds(clip.duration))
        let item = clip.mediaItem
        guard item.hasVideo else {
            return durStr
        }
        let w = Int(item.resolution.width.rounded())
        let h = Int(item.resolution.height.rounded())
        if item.isStillImage {
            return (w > 0 && h > 0) ? "\(durStr) • \(w)×\(h)" : durStr
        }
        let fpsVal = item.frameRate
        let fpsStr = abs(fpsVal - fpsVal.rounded()) < 0.05
            ? String(format: "%.0f fps", fpsVal)
            : String(format: "%.2f fps", fpsVal)
        if w > 0 && h > 0 {
            return "\(durStr) • \(w)×\(h) • \(fpsStr)"
        }
        return "\(durStr) • \(fpsStr)"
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
        lbl.font = VisionFont.ui(size: 10, weight: .medium)
        lbl.textColor = NSColor(calibratedWhite: 0.76, alpha: 1.0)
        row.addSubview(lbl)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = VisionFont.tabular(size: 10, weight: .semibold)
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

    private func populateStabilizationBody(_ body: NSStackView) {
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

        stabCameraLockBtn.font = VisionFont.ui(size: 10, weight: .semibold)
        stabCameraLockBtn.toolTip = "Blocca la camera su cavalletto virtuale (usa Strength al 100%)"
        stabCameraLockBtn.target = self
        stabCameraLockBtn.action = #selector(onStabCameraLockClicked)

        stabZoomBtn.font = VisionFont.ui(size: 10, weight: .semibold)
        stabZoomBtn.toolTip = "Auto-Crop stabilizzazione cumulativo: riusa il margine di Zoom/Fill/Rotazione già presente per evitare doppio crop"
        stabZoomBtn.target = self
        stabZoomBtn.action = #selector(onStabZoomClicked)

        let flagRow = NSStackView(views: [stabCameraLockBtn, stabZoomBtn])
        flagRow.translatesAutoresizingMaskIntoConstraints = false
        flagRow.orientation = .horizontal
        flagRow.distribution = .fillEqually
        flagRow.spacing = 6

        stabAnalyzeBtn.translatesAutoresizingMaskIntoConstraints = false
        stabAnalyzeBtn.font = VisionFont.ui(size: 10.5, weight: .semibold)
        stabAnalyzeBtn.target = self
        stabAnalyzeBtn.action = #selector(onStabAnalyzeClicked)

        stabPreAnalyzeBtn.translatesAutoresizingMaskIntoConstraints = false
        stabPreAnalyzeBtn.font = VisionFont.ui(size: 10.0, weight: .semibold)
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
        stabStatusLabel.font = VisionFont.ui(size: 9.5, weight: .regular)
        stabStatusLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        stabStatusLabel.maximumNumberOfLines = 2

        for v in [modeRow, cropRatioRow, smoothRow, strengthRow, rsRow, flagRow, stabBtnRow, stabProgressBar, stabStatusLabel] {
            body.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -20).isActive = true
        }
        flagRow.heightAnchor.constraint(equalToConstant: 22).isActive = true
        stabBtnRow.heightAnchor.constraint(equalToConstant: 24).isActive = true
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
