import AppKit
import CoreMedia

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Pannello laterale stile DaVinci Resolve Inspector per Colore (ACEScct Exposure / WB Linear + Resolve .drx) e Audio (Volume / Fade).
public final class AudioInspectorViewController: NSViewController, NSTextFieldDelegate {
    private enum InspectorTab {
        case color
        case audio
    }

    public var timelineModel: TimelineModel? {
        didSet { refreshFromModel() }
    }
    public var currentPlayheadProvider: (() -> CMTime)?
    public var onLivePreviewChanged: (() -> Void)?
    public var onLiveColorPreviewChanged: (([UUID]) -> Void)?
    public var onCommittedEdit: ((String) -> Void)?
    public var onCommittedColorEdit: ((String) -> Void)?
    public var onCloseRequested: (() -> Void)?

    private var activeTab: InspectorTab = .color
    private let headerTitleLabel = NSTextField(labelWithString: "Inspector")
    private let closeButton = FlatButton(title: "✕")
    private let colorTabBtn = FlatButton(title: "Colore")
    private let audioTabBtn = FlatButton(title: "Audio")
    private let clipNameLabel = NSTextField(labelWithString: "Nessuna clip selezionata")
    private let clipInfoLabel = NSTextField(labelWithString: "")

    // Audio controls
    private let volumeValueLabel = NSTextField(labelWithString: "0.0 dB")
    private let volumeSlider = VisionSlider(value: 0.0, minValue: -60.0, maxValue: 12.0, defaultValue: 0.0)
    private let muteButton = FlatButton(title: "Muta")
    private let resetVolumeButton = FlatButton(title: "↺")

    private let fadeInValueLabel = NSTextField(labelWithString: "0.00 s")
    private let fadeInSlider = VisionSlider(value: 0.0, minValue: 0.0, maxValue: 5.0, defaultValue: 0.0)
    private let resetFadeInButton = FlatButton(title: "↺")

    private let fadeOutValueLabel = NSTextField(labelWithString: "0.00 s")
    private let fadeOutSlider = VisionSlider(value: 0.0, minValue: 0.0, maxValue: 5.0, defaultValue: 0.0)
    private let resetFadeOutButton = FlatButton(title: "↺")

    private let preset02Btn = FlatButton(title: "Fade 0.2s")
    private let preset05Btn = FlatButton(title: "Fade 0.5s")
    private let preset10Btn = FlatButton(title: "Fade 1.0s")
    private let resetAllBtn = FlatButton(title: "Reset Audio")

    // Video Color controls (ACEScct Offset + Linear AP1 WB)
    private let exposureValueLabel = NSTextField(labelWithString: "0.00 EV (+0.000)")
    private let exposureSlider = VisionSlider(value: 0.0, minValue: -0.20, maxValue: 0.20, defaultValue: 0.0)
    private let resetExposureButton = FlatButton(title: "↺")
    private let expMinus05Btn = FlatButton(title: "−0.5 EV")
    private let expPlus05Btn = FlatButton(title: "+0.5 EV")
    private let expPlus10Btn = FlatButton(title: "+1.0 EV")

    private let wbTempValueLabel = NSTextField(labelWithString: "0")
    private let wbTempSlider = VisionSlider(value: 0.0, minValue: -100.0, maxValue: 100.0, defaultValue: 0.0)
    private let resetWBTempButton = FlatButton(title: "↺")

    private let wbTintValueLabel = NSTextField(labelWithString: "0")
    private let wbTintSlider = VisionSlider(value: 0.0, minValue: -100.0, maxValue: 100.0, defaultValue: 0.0)
    private let resetWBTintButton = FlatButton(title: "↺")
    private let wbSlopeReadoutLabel = NSTextField(labelWithString: "Linear AP1 Slope: 1.00 • 1.00 • 1.00")
    private let autoWBSatBoostBtn = FlatButton(title: "Auto-Sat ×5 durante WB")

    private let hsvSatValueLabel = NSTextField(labelWithString: "1.00×")
    private let hsvSatSlider = VisionSlider(value: 1.0, minValue: 0.0, maxValue: 3.5, defaultValue: 1.0)
    private let resetHSVSatButton = FlatButton(title: "↺")

    private let conLumValueLabel = NSTextField(labelWithString: "1.00×")
    private let conLumSlider = VisionSlider(value: 1.0, minValue: 0.50, maxValue: 1.75, defaultValue: 1.0)
    private let resetConLumButton = FlatButton(title: "↺")

    private let conNormValueLabel = NSTextField(labelWithString: "1.00×")
    private let conNormSlider = VisionSlider(value: 1.0, minValue: 0.50, maxValue: 1.75, defaultValue: 1.0)
    private let resetConNormButton = FlatButton(title: "↺")

    // Propagation Copy / Paste controls & Color Memories (Opt+1..6 save, Cmd+1..6 paste)
    private let copyAllColorBtn = FlatButton(title: "Copia Tutto")
    private let copySubsetColorBtn = FlatButton(title: "Copia ▾")
    private let pasteColorBtn = FlatButton(title: "Incolla")
    private let memoryButtons: [FlatButton] = (1...6).map { FlatButton(title: "\($0)") }
    private let resetColorBtn = FlatButton(title: "Reset Colore")

    // Vectorscope Card
    private let vectorscopeCard = NSView()
    private let vectorscopeView = VectorscopeView()
    private let vectorscopeToggleBtn = FlatButton(title: "Nascondi")
    private let vectorscopeZoomBtn = FlatButton(title: "2×")
    private var vectorscopeHeightConstraint: NSLayoutConstraint?

    // Resolve Automation controls & DRX Validator
    private let resolveColorEnableCheck = NSButton(checkboxWithTitle: "Applica Gruppo + .drx in Resolve", target: nil, action: nil)
    private let resolveGroupField = NSTextField(string: "Lumix - VLog")
    private let resolveDRXLabel = NSTextField(labelWithString: "Nessun .drx selezionato")
    private let resolveDRXValidationBadge = NSTextField(labelWithString: "")
    private let resolveDRXValidationDetails = NSTextField(wrappingLabelWithString: "")
    private let resolveChooseDRXBtn = FlatButton(title: "Scegli .drx...")
    private let resolveClearDRXBtn = FlatButton(title: "✕")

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
    private var docViewBottomColorConstraint: NSLayoutConstraint?
    private var colorStackTopToScopeConstraint: NSLayoutConstraint?
    private var emptyHintTopToScopeConstraint: NSLayoutConstraint?

    deinit {
        if let obs = colorClipboardObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = colorMemoryObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = scopeVisibilityObserver { NotificationCenter.default.removeObserver(obs) }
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

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(calibratedWhite: 0.115, alpha: 1.0).cgColor
        root.addSubview(header)

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = Lucide.image(.slidersHorizontal, size: 14, color: .systemCyan)
        header.addSubview(iconView)

        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        headerTitleLabel.textColor = .white
        header.addSubview(headerTitleLabel)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
        closeButton.toolTip = "Chiudi Inspector (⌘I)"
        closeButton.target = self
        closeButton.action = #selector(onCloseClicked)
        header.addSubview(closeButton)

        let headerDivider = NSBox()
        headerDivider.boxType = .separator
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(headerDivider)

        clipNameLabel.translatesAutoresizingMaskIntoConstraints = false
        clipNameLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        clipNameLabel.textColor = .systemCyan
        clipNameLabel.lineBreakMode = .byTruncatingMiddle
        root.addSubview(clipNameLabel)

        clipInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        clipInfoLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        clipInfoLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        clipInfoLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(clipInfoLabel)

        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.orientation = .vertical
        controlsStack.alignment = .leading
        controlsStack.spacing = 12

        colorControlsStack.translatesAutoresizingMaskIntoConstraints = false
        colorControlsStack.orientation = .vertical
        colorControlsStack.alignment = .leading
        colorControlsStack.spacing = 10

        resolveConfigCard.translatesAutoresizingMaskIntoConstraints = false
        resolveConfigCard.wantsLayer = true
        resolveConfigCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        resolveConfigCard.layer?.borderWidth = 1.0
        resolveConfigCard.layer?.cornerRadius = 6

        // Tab switcher pill (Colore | Audio)
        let tabBar = NSStackView(views: [colorTabBtn, audioTabBtn])
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        tabBar.orientation = .horizontal
        tabBar.distribution = .fillEqually
        tabBar.spacing = 6
        colorTabBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        audioTabBtn.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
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

        vectorscopeCard.translatesAutoresizingMaskIntoConstraints = false
        vectorscopeCard.wantsLayer = true
        vectorscopeCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        vectorscopeCard.layer?.borderWidth = 1.0
        vectorscopeCard.layer?.cornerRadius = 6

        docView.addSubview(vectorscopeCard)
        docView.addSubview(controlsStack)
        docView.addSubview(colorControlsStack)
        docView.addSubview(emptyHintLabel)
        docView.addSubview(resolveConfigCard)

        setupVectorscopeCard()
        setupControls()
        setupColorControls()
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

        emptyHintLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        emptyHintLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        emptyHintLabel.isHidden = true

        NSLayoutConstraint.activate([
            leftDivider.topAnchor.constraint(equalTo: root.topAnchor),
            leftDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            leftDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            leftDivider.widthAnchor.constraint(equalToConstant: 1),

            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),

            iconView.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),

            headerTitleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 7),
            headerTitleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 20),

            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            tabBar.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: 8),
            tabBar.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 12),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabBar.heightAnchor.constraint(equalToConstant: 24),

            clipNameLabel.topAnchor.constraint(equalTo: tabBar.bottomAnchor, constant: 10),
            clipNameLabel.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 12),
            clipNameLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            clipInfoLabel.topAnchor.constraint(equalTo: clipNameLabel.bottomAnchor, constant: 2),
            clipInfoLabel.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor, constant: 12),
            clipInfoLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            contentScroll.topAnchor.constraint(equalTo: clipInfoLabel.bottomAnchor, constant: 10),
            contentScroll.leadingAnchor.constraint(equalTo: leftDivider.trailingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            docView.leadingAnchor.constraint(equalTo: contentScroll.contentView.leadingAnchor),
            docView.trailingAnchor.constraint(equalTo: contentScroll.contentView.trailingAnchor),
            docView.widthAnchor.constraint(equalTo: contentScroll.contentView.widthAnchor),

            vectorscopeCard.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            vectorscopeCard.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            vectorscopeCard.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),

            controlsStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 2),
            controlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            controlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),

            colorControlsStack.topAnchor.constraint(equalTo: vectorscopeCard.bottomAnchor, constant: 10),
            colorControlsStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            colorControlsStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),

            emptyHintLabel.topAnchor.constraint(equalTo: vectorscopeCard.bottomAnchor, constant: 10),
            emptyHintLabel.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            emptyHintLabel.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),
            docView.bottomAnchor.constraint(greaterThanOrEqualTo: controlsStack.bottomAnchor, constant: 14),

            resolveConfigCard.topAnchor.constraint(greaterThanOrEqualTo: colorControlsStack.bottomAnchor, constant: 12),
            resolveConfigCard.topAnchor.constraint(greaterThanOrEqualTo: emptyHintLabel.bottomAnchor, constant: 12),
            resolveConfigCard.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 12),
            resolveConfigCard.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -12),
            resolveConfigCard.bottomAnchor.constraint(equalTo: docView.bottomAnchor, constant: -14)
        ])

        refreshVectorscopeCardLayout()
        updatePropagationButtons()
        self.view = root
        refreshFromModel()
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

        controlsStack.addArrangedSubview(volCard)
        controlsStack.addArrangedSubview(fiCard)
        controlsStack.addArrangedSubview(foCard)
        controlsStack.addArrangedSubview(presetsRow)
        controlsStack.addArrangedSubview(resetAllBtn)

        volCard.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        fiCard.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        foCard.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        presetsRow.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        resetAllBtn.widthAnchor.constraint(equalTo: controlsStack.widthAnchor).isActive = true
        resetAllBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
        presetsRow.heightAnchor.constraint(equalToConstant: 24).isActive = true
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
        resetButton.font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
        card.addSubview(resetButton)

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.controlSize = .small
        card.addSubview(slider)

        var constraints: [NSLayoutConstraint] = [
            titleLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            titleLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),

            resetButton.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            resetButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            resetButton.widthAnchor.constraint(equalToConstant: 22),
            resetButton.heightAnchor.constraint(equalToConstant: 18),

            valueLabel.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            valueLabel.trailingAnchor.constraint(equalTo: resetButton.leadingAnchor, constant: -6),

            slider.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 8),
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

        let hCons = vectorscopeView.heightAnchor.constraint(equalToConstant: 210)
        self.vectorscopeHeightConstraint = hCons

        NSLayoutConstraint.activate([
            titleLbl.topAnchor.constraint(equalTo: vectorscopeCard.topAnchor, constant: 8),
            titleLbl.leadingAnchor.constraint(equalTo: vectorscopeCard.leadingAnchor, constant: 10),

            vectorscopeToggleBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            vectorscopeToggleBtn.trailingAnchor.constraint(equalTo: vectorscopeCard.trailingAnchor, constant: -8),
            vectorscopeToggleBtn.heightAnchor.constraint(equalToConstant: 18),

            vectorscopeZoomBtn.centerYAnchor.constraint(equalTo: titleLbl.centerYAnchor),
            vectorscopeZoomBtn.trailingAnchor.constraint(equalTo: vectorscopeToggleBtn.leadingAnchor, constant: -6),
            vectorscopeZoomBtn.widthAnchor.constraint(equalToConstant: 28),
            vectorscopeZoomBtn.heightAnchor.constraint(equalToConstant: 18),

            vectorscopeView.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 6),
            vectorscopeView.leadingAnchor.constraint(equalTo: vectorscopeCard.leadingAnchor, constant: 8),
            vectorscopeView.trailingAnchor.constraint(equalTo: vectorscopeCard.trailingAnchor, constant: -8),
            hCons,
            vectorscopeView.bottomAnchor.constraint(equalTo: vectorscopeCard.bottomAnchor, constant: -6)
        ])
    }

    private func refreshVectorscopeCardLayout() {
        let vis = VectorscopeEngine.shared.isVisible
        vectorscopeView.isHidden = !vis
        vectorscopeHeightConstraint?.constant = vis ? 210 : 0
        vectorscopeZoomBtn.isHidden = !vis
        vectorscopeZoomBtn.isAccentActive = VectorscopeEngine.shared.zoom2x
        vectorscopeToggleBtn.title = vis ? "Nascondi" : "Mostra"
        vectorscopeToggleBtn.isAccentActive = vis
    }

    private func setupColorControls() {
        // 1) Propagation Card (Copy / Paste Color Attributes across Timeline & Timeline Grid)
        let propCard = NSView()
        propCard.translatesAutoresizingMaskIntoConstraints = false
        propCard.wantsLayer = true
        propCard.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 1.0).cgColor
        propCard.layer?.borderColor = NSColor(calibratedWhite: 0.20, alpha: 1.0).cgColor
        propCard.layer?.borderWidth = 1.0
        propCard.layer?.cornerRadius = 6

        let propTitle = NSTextField(labelWithString: "PROPAGAZIONE EDIT COLORE")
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

        let memTitle = NSTextField(labelWithString: "MEMORIE (⌥1-6 Salva • ⌘1-6 Incolla)")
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
            propTitle.topAnchor.constraint(equalTo: propCard.topAnchor, constant: 8),
            propTitle.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            propTitle.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),

            copyRow.topAnchor.constraint(equalTo: propTitle.bottomAnchor, constant: 7),
            copyRow.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            copyRow.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            copyRow.heightAnchor.constraint(equalToConstant: 23),

            pasteColorBtn.topAnchor.constraint(equalTo: copyRow.bottomAnchor, constant: 6),
            pasteColorBtn.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            pasteColorBtn.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            pasteColorBtn.heightAnchor.constraint(equalToConstant: 23),

            memTitle.topAnchor.constraint(equalTo: pasteColorBtn.bottomAnchor, constant: 8),
            memTitle.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            memTitle.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),

            memRow.topAnchor.constraint(equalTo: memTitle.bottomAnchor, constant: 4),
            memRow.leadingAnchor.constraint(equalTo: propCard.leadingAnchor, constant: 10),
            memRow.trailingAnchor.constraint(equalTo: propCard.trailingAnchor, constant: -10),
            memRow.heightAnchor.constraint(equalToConstant: 22),
            memRow.bottomAnchor.constraint(equalTo: propCard.bottomAnchor, constant: -8)
        ])

        // 2) Exposure Card
        let expCard = makeSectionCard(
            title: "ESPOSIZIONE (ACEScct EXP — N.1)",
            valueLabel: exposureValueLabel,
            slider: exposureSlider,
            resetButton: resetExposureButton
        )
        exposureSlider.isContinuous = true
        exposureSlider.target = self
        exposureSlider.action = #selector(onExposureSliderChanged(_:))
        exposureSlider.onDragEnded = { [weak self] in
            self?.commitColorSliderEnd("Esposizione ACEScct")
        }
        exposureSlider.onDoubleClickReset = { [weak self] _ in
            self?.commitColorSliderEnd("Ripristina Esposizione")
        }
        resetExposureButton.toolTip = "Ripristina 0.00 EV"
        resetExposureButton.target = self
        resetExposureButton.action = #selector(onResetExposureClicked)

        let expPresetsRow = NSStackView(views: [expMinus05Btn, expPlus05Btn, expPlus10Btn])
        expPresetsRow.orientation = .horizontal
        expPresetsRow.distribution = .fillEqually
        expPresetsRow.spacing = 6
        expPresetsRow.translatesAutoresizingMaskIntoConstraints = false
        for (btn, ev) in [(expMinus05Btn, -0.5), (expPlus05Btn, 0.5), (expPlus10Btn, 1.0)] {
            btn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            btn.tag = Int((ev * 10.0).rounded())
            btn.target = self
            btn.action = #selector(onExposurePresetClicked(_:))
        }

        // 3) WB Temp & Tint + Auto-Sat x5 Toggle + Linear Readout
        let tempCard = makeSectionCard(
            title: "WB TEMPERATURA (LINEAR — N.2)",
            valueLabel: wbTempValueLabel,
            slider: wbTempSlider,
            resetButton: resetWBTempButton
        )
        wbTempSlider.isContinuous = true
        wbTempSlider.target = self
        wbTempSlider.action = #selector(onWBTempSliderChanged(_:))
        wbTempSlider.onDragEnded = { [weak self] in
            self?.endWBSatBoostAndCommit("WB Temperatura")
        }
        wbTempSlider.onDoubleClickReset = { [weak self] _ in
            self?.endWBSatBoostAndCommit("Ripristina Temperatura WB")
        }
        resetWBTempButton.toolTip = "Ripristina Temperatura 0"
        resetWBTempButton.target = self
        resetWBTempButton.action = #selector(onResetWBTempClicked)

        let tintCard = makeSectionCard(
            title: "WB TINTA (LINEAR — N.2)",
            valueLabel: wbTintValueLabel,
            slider: wbTintSlider,
            resetButton: resetWBTintButton
        )
        wbTintSlider.isContinuous = true
        wbTintSlider.target = self
        wbTintSlider.action = #selector(onWBTintSliderChanged(_:))
        wbTintSlider.onDragEnded = { [weak self] in
            self?.endWBSatBoostAndCommit("WB Tinta")
        }
        wbTintSlider.onDoubleClickReset = { [weak self] _ in
            self?.endWBSatBoostAndCommit("Ripristina Tinta WB")
        }
        resetWBTintButton.toolTip = "Ripristina Tinta 0"
        resetWBTintButton.target = self
        resetWBTintButton.action = #selector(onResetWBTintClicked)

        autoWBSatBoostBtn.translatesAutoresizingMaskIntoConstraints = false
        autoWBSatBoostBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        autoWBSatBoostBtn.toolTip = "Durante lo sliding di Temperatura o Tinta alza temporaneamente la Saturazione HSV (Nodo 6) a 5.0× per evidenziare subito il punto di bianco puro."
        autoWBSatBoostBtn.target = self
        autoWBSatBoostBtn.action = #selector(onToggleAutoWBSatBoostClicked)
        autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB

        wbSlopeReadoutLabel.translatesAutoresizingMaskIntoConstraints = false
        wbSlopeReadoutLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        wbSlopeReadoutLabel.textColor = NSColor(calibratedWhite: 0.58, alpha: 1.0)

        // 4) Node 6 SAT (HSV Channel 2 Gain) RIGHT BELOW Temp & Tint
        let satCard = makeSectionCard(
            title: "SATURAZIONE HSV (GAIN CH.2 — N.6)",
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

        // 5) Node 3 CON (Luminosity) & Node 4 CON (Normal)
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

        resetColorBtn.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        resetColorBtn.target = self
        resetColorBtn.action = #selector(onResetColorClicked)
        resetColorBtn.translatesAutoresizingMaskIntoConstraints = false

        colorControlsStack.addArrangedSubview(propCard)
        colorControlsStack.addArrangedSubview(expCard)
        colorControlsStack.addArrangedSubview(expPresetsRow)
        colorControlsStack.addArrangedSubview(tempCard)
        colorControlsStack.addArrangedSubview(tintCard)
        colorControlsStack.addArrangedSubview(autoWBSatBoostBtn)
        colorControlsStack.addArrangedSubview(wbSlopeReadoutLabel)
        colorControlsStack.addArrangedSubview(satCard)
        colorControlsStack.addArrangedSubview(conLumCard)
        colorControlsStack.addArrangedSubview(conNormCard)
        colorControlsStack.addArrangedSubview(resetColorBtn)

        propCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        expCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        expPresetsRow.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        expPresetsRow.heightAnchor.constraint(equalToConstant: 24).isActive = true
        tempCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        tintCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        autoWBSatBoostBtn.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        autoWBSatBoostBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
        wbSlopeReadoutLabel.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        satCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        conLumCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        conNormCard.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        resetColorBtn.widthAnchor.constraint(equalTo: colorControlsStack.widthAnchor).isActive = true
        resetColorBtn.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func setupResolveConfigCard() {
        let titleLbl = NSTextField(labelWithString: "DAVINCI RESOLVE AUTOMATION")
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = NSFont.systemFont(ofSize: 9.5, weight: .bold)
        titleLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)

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

        let infoLbl = NSTextField(wrappingLabelWithString: "All'invio: assegna ColorGroup, applica il .drx e scrive EXP (1), WB (2), CON Lum (3), CON (4) e SAT HSV (6).")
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

        // Non sovrascrivere i controlli mentre l'utente sta trascinando uno slider dell'Inspector
        if volumeSlider.isTrackingDrag || fadeInSlider.isTrackingDrag || fadeOutSlider.isTrackingDrag ||
           exposureSlider.isTrackingDrag || wbTempSlider.isTrackingDrag || wbTintSlider.isTrackingDrag ||
           hsvSatSlider.isTrackingDrag || conLumSlider.isTrackingDrag || conNormSlider.isTrackingDrag {
            return
        }

        guard let model = timelineModel else {
            activeTargetClipIds = []
            activeTargetVideoClipIds = []
            controlsStack.isHidden = true
            colorControlsStack.isHidden = true
            resolveConfigCard.isHidden = (activeTab != .color)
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

        // Auto-select appropriate tab when only one media type is resolved
        if activeTab == .audio && audioClips.isEmpty && !videoClips.isEmpty {
            activeTab = .color
        } else if activeTab == .color && videoClips.isEmpty && !audioClips.isEmpty {
            activeTab = .audio
        }
        updateTabButtonsUI()

        if activeTab == .color {
            vectorscopeCard.isHidden = false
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
            exposureSlider.doubleValue = max(-0.20, min(0.20, first.exposureOffset))
            wbTempSlider.doubleValue = max(-100.0, min(100.0, first.wbTemp))
            wbTintSlider.doubleValue = max(-100.0, min(100.0, first.wbTint))
            hsvSatSlider.doubleValue = max(0.0, min(3.5, first.hsvSaturation))
            conLumSlider.doubleValue = max(0.50, min(1.75, first.contrastLum))
            conNormSlider.doubleValue = max(0.50, min(1.75, first.contrastNorm))
            autoWBSatBoostBtn.isAccentActive = LUTEngine.shared.autoSatBoostOnWB
            updateColorReadouts(
                exposureOffset: first.exposureOffset,
                wbTemp: first.wbTemp,
                wbTint: first.wbTint,
                hsvSat: first.hsvSaturation,
                conLum: first.contrastLum,
                conNorm: first.contrastNorm
            )
            updatePropagationButtons()
            isRefreshingUI = false
            return
        }

        // Audio tab
        vectorscopeCard.isHidden = true
        colorControlsStack.isHidden = true
        resolveConfigCard.isHidden = true

        guard let first = audioClips.first else {
            controlsStack.isHidden = true
            emptyHintLabel.stringValue = "Seleziona una o più clip audio in timeline (oppure una clip video con audio collegato) per regolare volume e dissolvenze.\n\nTutte le regolazioni vengono esportate in DaVinci Resolve (Volume dB + Fade In/Out)."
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
        isRefreshingUI = false
    }

    private func updateTabButtonsUI() {
        colorTabBtn.isAccentActive = (activeTab == .color)
        audioTabBtn.isAccentActive = (activeTab == .audio)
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
        wbTemp: Double,
        wbTint: Double,
        hsvSat: Double,
        conLum: Double,
        conNorm: Double
    ) {
        let ev = exposureOffset * 17.52
        exposureValueLabel.stringValue = String(format: "%+.2f EV (%+.3f)", ev, exposureOffset)
        exposureValueLabel.textColor = abs(exposureOffset) > 0.0005 ? .systemCyan : .white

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
        if model.setAudioProperties(clipIds: activeTargetClipIds, volumeDb: 0.0, fadeInSeconds: 0.0, fadeOutSeconds: 0.0) {
            refreshFromModel()
            onCommittedEdit?("Reset Audio Clip")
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
            wbTemp: wbTempSlider.doubleValue,
            wbTint: wbTintSlider.doubleValue,
            hsvSat: hsvSatSlider.doubleValue,
            conLum: conLumSlider.doubleValue,
            conNorm: conNormSlider.doubleValue
        )
    }

    private func commitColorSliderEnd(_ title: String) {
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
        (onCommittedColorEdit ?? onCommittedEdit)?(title)
    }

    private func endWBSatBoostAndCommit(_ title: String) {
        let wasBoosted = LUTEngine.shared.isTemporaryWBSatBoostActive
        if wasBoosted {
            LUTEngine.shared.endTemporaryWBSatBoost()
            updateColorReadoutsFromSliders()
        }
        guard !isRefreshingUI, !activeTargetVideoClipIds.isEmpty else { return }
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
        (onCommittedColorEdit ?? onCommittedEdit)?(title)
    }

    @objc private func onExposureSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let exp = sender.doubleValue
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, exposureOffset: exp, notify: false)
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
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTemp: temp, notify: false)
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
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTint: tint, notify: false)
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onHSVSatSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let sat = sender.doubleValue
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, hsvSaturation: sat, notify: false)
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onConLumSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let conL = sender.doubleValue
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastLum: conL, notify: false)
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onConNormSliderChanged(_ sender: VisionSlider) {
        guard !isRefreshingUI, let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let conN = sender.doubleValue
        model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, contrastNorm: conN, notify: false)
        updateColorReadoutsFromSliders()
        onLiveColorPreviewChanged?(activeTargetVideoClipIds)
    }

    @objc private func onResetExposureClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, exposureOffset: 0.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Esposizione")
        }
    }

    @objc private func onExposurePresetClicked(_ sender: NSButton) {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        let stops = Double(sender.tag) / 10.0
        let offset = stops / 17.52
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, exposureOffset: offset) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?(String(format: "Esposizione %+.1f EV", stops))
        }
    }

    @objc private func onResetWBTempClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTemp: 0.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Temperatura WB")
        }
    }

    @objc private func onResetWBTintClicked() {
        guard let model = timelineModel, !activeTargetVideoClipIds.isEmpty else { return }
        if model.setVideoColorProperties(clipIds: activeTargetVideoClipIds, wbTint: 0.0) {
            onLiveColorPreviewChanged?(activeTargetVideoClipIds)
            refreshFromModel()
            (onCommittedColorEdit ?? onCommittedEdit)?("Ripristina Tinta WB")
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
        ColorGradeClipboard.shared.copy(from: g, includeExposure: true, includeWB: true, includeContrast: true, includeSaturation: true)
        DebugLogger.shared.log("Copiati tutti gli attributi colore (EXP + WB + CON + SAT).", level: .info)
    }

    @objc private func onCopySubsetColorClicked(_ sender: NSView) {
        guard !activeTargetVideoClipIds.isEmpty else { return }
        let menu = NSMenu()
        let items: [(String, Selector)] = [
            ("Copia solo Esposizione (EXP)", #selector(onCopyOnlyExposure)),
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
        ColorGradeClipboard.shared.copy(from: g, includeExposure: true, includeWB: false, includeContrast: false, includeSaturation: false)
        DebugLogger.shared.log("Copiata Esposizione negli appunti colore.", level: .info)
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
}
