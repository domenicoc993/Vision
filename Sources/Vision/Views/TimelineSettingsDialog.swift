import AppKit

/// Risultato della finestra Impostazioni Timeline con supporto opzionale alla modalità Ibrida (R1 + R2).
public struct TimelineSettingsResult {
    public let primaryFormat: TimelineFormat
    public let isHybridMode: Bool
    public let secondaryFormat: TimelineFormat?
    public let secondaryDefaultScaling: ClipScalingMode
}

/// Modal dialog for configuring a TimelineModel's resolution, frame rate (FPS), and optional Hybrid dual-resolution mode.
public final class TimelineSettingsDialog {
    private static let fpsChoices: [(label: String, value: Float)] = [
        ("23.976 fps", 23.976),
        ("24 fps", 24.0),
        ("25 fps", 25.0),
        ("29.97 fps", 29.97),
        ("30 fps", 30.0),
        ("50 fps", 50.0),
        ("59.94 fps", 59.94),
        ("60 fps", 60.0)
    ]

    @discardableResult
    public static func runModal(for timeline: TimelineModel, on parentWindow: NSWindow? = nil) -> TimelineFormat? {
        runModalWithHybrid(for: timeline, on: parentWindow)?.primaryFormat
    }

    @discardableResult
    public static func runModalWithHybrid(for timeline: TimelineModel, on parentWindow: NSWindow? = nil) -> TimelineSettingsResult? {
        let initialHeight: CGFloat = timeline.isHybridMode ? 458 : 326
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: initialHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Impostazioni Timeline — \(timeline.name)"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isFloatingPanel = true
        if let parent = parentWindow {
            let pf = parent.frame
            panel.setFrameOrigin(NSPoint(
                x: pf.midX - panel.frame.width / 2,
                y: pf.midY - panel.frame.height / 2
            ))
        } else {
            panel.center()
        }

        let controller = DialogController(timeline: timeline, panel: panel)
        panel.contentViewController = controller
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return response == .OK ? controller.resultingSettings : nil
    }

    public static func testApplySettings(for timeline: TimelineModel, fpsIndex: Int) -> TimelineFormat? {
        let controller = DialogController(timeline: timeline, panel: nil)
        _ = controller.view
        controller.setFpsIndexForTesting(fpsIndex)
        controller.applyForTesting()
        return controller.resultingSettings?.primaryFormat
    }

    private final class DialogController: NSViewController, NSTextFieldDelegate {
        private let timeline: TimelineModel
        private weak var panel: NSPanel?
        var resultingSettings: TimelineSettingsResult?

        // Primary (R1)
        private let presetPopUp = VisionDropdownButton()
        private let widthField = NSTextField()
        private let heightField = NSTextField()
        private let swapDimsBtn = IconActionButton(toolTip: "Scambia larghezza e altezza (R1)", isToggleMode: false)
        private let fpsPopUp = VisionDropdownButton()
        private let conversionHintLbl = NSTextField(labelWithString: "")

        // Hybrid toggle + Secondary (R2)
        private let hybridCheck = NSButton(checkboxWithTitle: "Modalità Timeline Ibrida (Doppia Risoluzione)", target: nil, action: nil)
        private let secondaryContainer = NSView()
        private let secPresetPopUp = VisionDropdownButton()
        private let secWidthField = NSTextField()
        private let secHeightField = NSTextField()
        private let secSwapDimsBtn = IconActionButton(toolTip: "Scambia larghezza e altezza (R2)", isToggleMode: false)
        private let secScalingPopUp = VisionDropdownButton()

        private var btnTopToHybridConstraint: NSLayoutConstraint?
        private var btnTopToSecondaryConstraint: NSLayoutConstraint?
        private var isUpdatingFields = false

        init(timeline: TimelineModel, panel: NSPanel?) {
            self.timeline = timeline
            self.panel = panel
            super.init(nibName: nil, bundle: nil)
        }

        func setFpsIndexForTesting(_ index: Int) {
            fpsPopUp.selectItem(at: index)
            onFpsChanged()
        }

        func applyForTesting() {
            onSave()
        }

        required init?(coder: NSCoder) { fatalError() }

        override func loadView() {
            let startHybrid = timeline.isHybridMode
            let startH: CGFloat = startHybrid ? 458 : 326
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: startH))
            root.wantsLayer = true
            root.layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1.0).cgColor
            self.view = root

            let titleLbl = NSTextField(labelWithString: "Formato e Frame Rate")
            titleLbl.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            titleLbl.textColor = .white
            titleLbl.translatesAutoresizingMaskIntoConstraints = false

            let subLbl = NSTextField(labelWithString: timeline.name)
            subLbl.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            subLbl.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
            subLbl.translatesAutoresizingMaskIntoConstraints = false

            // Primary Preset row
            let presetLbl = makeFieldLabel("Preset R1")
            for preset in TimelineFormat.presets {
                presetPopUp.addItem(withTitle: preset.name)
            }
            presetPopUp.addItem(withTitle: "Personalizzato")
            presetPopUp.translatesAutoresizingMaskIntoConstraints = false
            presetPopUp.onSelectionChanged = { [weak self] _, _ in
                self?.onPresetChanged()
            }

            // Primary Resolution row
            let resLbl = makeFieldLabel("Risoluzione R1")
            configureNumberField(widthField, value: Int(timeline.format.size.width))
            configureNumberField(heightField, value: Int(timeline.format.size.height))
            widthField.target = self
            widthField.action = #selector(onCustomDimensionEdited)
            widthField.delegate = self
            heightField.target = self
            heightField.action = #selector(onCustomDimensionEdited)
            heightField.delegate = self

            let timesLbl = makeTimesLabel()
            let pxLbl = makePxLabel()

            swapDimsBtn.image = Lucide.template(.arrowLeftRight, size: 13)
            swapDimsBtn.activeTintColor = .white
            swapDimsBtn.inactiveTintColor = NSColor(calibratedWhite: 0.85, alpha: 1.0)
            swapDimsBtn.target = self
            swapDimsBtn.action = #selector(onSwapDimensions)
            swapDimsBtn.translatesAutoresizingMaskIntoConstraints = false

            let resStack = NSStackView(views: [widthField, timesLbl, heightField, pxLbl, swapDimsBtn])
            resStack.orientation = .horizontal
            resStack.spacing = 6
            resStack.translatesAutoresizingMaskIntoConstraints = false

            // FPS row
            let fpsLbl = makeFieldLabel("Frame Rate")
            for item in TimelineSettingsDialog.fpsChoices {
                fpsPopUp.addItem(withTitle: item.label)
            }
            fpsPopUp.translatesAutoresizingMaskIntoConstraints = false
            fpsPopUp.onSelectionChanged = { [weak self] _, _ in
                self?.onFpsChanged()
            }

            conversionHintLbl.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            conversionHintLbl.textColor = NSColor(calibratedRed: 0.36, green: 0.78, blue: 1.0, alpha: 1.0)
            conversionHintLbl.translatesAutoresizingMaskIntoConstraints = false

            // Separator + Hybrid Mode Toggle
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false

            hybridCheck.translatesAutoresizingMaskIntoConstraints = false
            hybridCheck.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            hybridCheck.state = startHybrid ? .on : .off
            hybridCheck.target = self
            hybridCheck.action = #selector(onHybridToggleChanged)

            // Secondary (R2) card container
            secondaryContainer.translatesAutoresizingMaskIntoConstraints = false
            secondaryContainer.wantsLayer = true
            secondaryContainer.layer?.backgroundColor = NSColor(calibratedWhite: 0.115, alpha: 1.0).cgColor
            secondaryContainer.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.32).cgColor
            secondaryContainer.layer?.borderWidth = 1.0
            secondaryContainer.layer?.cornerRadius = 6
            secondaryContainer.isHidden = !startHybrid

            let secPresetLbl = makeFieldLabel("Preset R2")
            for preset in TimelineFormat.presets {
                secPresetPopUp.addItem(withTitle: preset.name)
            }
            secPresetPopUp.addItem(withTitle: "Personalizzato")
            secPresetPopUp.translatesAutoresizingMaskIntoConstraints = false
            secPresetPopUp.onSelectionChanged = { [weak self] _, _ in
                self?.onSecondaryPresetChanged()
            }

            let secResLbl = makeFieldLabel("Risoluzione R2")
            let secFormat = timeline.effectiveSecondaryFormat
            configureNumberField(secWidthField, value: Int(secFormat.size.width))
            configureNumberField(secHeightField, value: Int(secFormat.size.height))
            secWidthField.target = self
            secWidthField.action = #selector(onSecondaryCustomDimensionEdited)
            secWidthField.delegate = self
            secHeightField.target = self
            secHeightField.action = #selector(onSecondaryCustomDimensionEdited)
            secHeightField.delegate = self

            let secTimesLbl = makeTimesLabel()
            let secPxLbl = makePxLabel()

            secSwapDimsBtn.image = Lucide.template(.arrowLeftRight, size: 13)
            secSwapDimsBtn.activeTintColor = .white
            secSwapDimsBtn.inactiveTintColor = NSColor(calibratedWhite: 0.85, alpha: 1.0)
            secSwapDimsBtn.target = self
            secSwapDimsBtn.action = #selector(onSecondarySwapDimensions)
            secSwapDimsBtn.translatesAutoresizingMaskIntoConstraints = false

            let secResStack = NSStackView(views: [secWidthField, secTimesLbl, secHeightField, secPxLbl, secSwapDimsBtn])
            secResStack.orientation = .horizontal
            secResStack.spacing = 6
            secResStack.translatesAutoresizingMaskIntoConstraints = false

            let secScalingLbl = makeFieldLabel("Scaling R2")
            for mode in ClipScalingMode.allCases {
                secScalingPopUp.addItem(withTitle: mode.displayName)
            }
            secScalingPopUp.translatesAutoresizingMaskIntoConstraints = false
            if let sIdx = ClipScalingMode.allCases.firstIndex(of: timeline.secondaryDefaultScaling) {
                secScalingPopUp.selectItem(at: sIdx)
            }

            secondaryContainer.addSubview(secPresetLbl)
            secondaryContainer.addSubview(secPresetPopUp)
            secondaryContainer.addSubview(secResLbl)
            secondaryContainer.addSubview(secResStack)
            secondaryContainer.addSubview(secScalingLbl)
            secondaryContainer.addSubview(secScalingPopUp)

            syncControlsFromFormat(timeline.format)
            syncSecondaryControls(from: secFormat)

            // Action buttons
            let cancelBtn = FlatButton(title: "Annulla", target: self, action: #selector(onCancel))
            cancelBtn.translatesAutoresizingMaskIntoConstraints = false
            let saveBtn = FlatButton(title: "Applica", target: self, action: #selector(onSave))
            saveBtn.isAccentActive = true
            saveBtn.translatesAutoresizingMaskIntoConstraints = false

            let btnStack = NSStackView(views: [cancelBtn, saveBtn])
            btnStack.orientation = .horizontal
            btnStack.spacing = 10
            btnStack.translatesAutoresizingMaskIntoConstraints = false

            root.addSubview(titleLbl)
            root.addSubview(subLbl)
            root.addSubview(presetLbl)
            root.addSubview(presetPopUp)
            root.addSubview(resLbl)
            root.addSubview(resStack)
            root.addSubview(fpsLbl)
            root.addSubview(fpsPopUp)
            root.addSubview(conversionHintLbl)
            root.addSubview(sep)
            root.addSubview(hybridCheck)
            root.addSubview(secondaryContainer)
            root.addSubview(btnStack)

            let topToHybrid = btnStack.topAnchor.constraint(greaterThanOrEqualTo: hybridCheck.bottomAnchor, constant: 18)
            let topToSecondary = btnStack.topAnchor.constraint(greaterThanOrEqualTo: secondaryContainer.bottomAnchor, constant: 16)
            self.btnTopToHybridConstraint = topToHybrid
            self.btnTopToSecondaryConstraint = topToSecondary
            topToHybrid.isActive = !startHybrid
            topToSecondary.isActive = startHybrid

            NSLayoutConstraint.activate([
                titleLbl.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
                titleLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),

                subLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 3),
                subLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),

                presetLbl.topAnchor.constraint(equalTo: subLbl.bottomAnchor, constant: 20),
                presetLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                presetLbl.widthAnchor.constraint(equalToConstant: 96),

                presetPopUp.centerYAnchor.constraint(equalTo: presetLbl.centerYAnchor),
                presetPopUp.leadingAnchor.constraint(equalTo: presetLbl.trailingAnchor, constant: 10),
                presetPopUp.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),

                resLbl.topAnchor.constraint(equalTo: presetLbl.bottomAnchor, constant: 18),
                resLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                resLbl.widthAnchor.constraint(equalToConstant: 96),

                resStack.centerYAnchor.constraint(equalTo: resLbl.centerYAnchor),
                resStack.leadingAnchor.constraint(equalTo: resLbl.trailingAnchor, constant: 10),
                widthField.widthAnchor.constraint(equalToConstant: 78),
                heightField.widthAnchor.constraint(equalToConstant: 78),
                swapDimsBtn.widthAnchor.constraint(equalToConstant: 26),
                swapDimsBtn.heightAnchor.constraint(equalToConstant: 24),

                fpsLbl.topAnchor.constraint(equalTo: resLbl.bottomAnchor, constant: 18),
                fpsLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                fpsLbl.widthAnchor.constraint(equalToConstant: 96),

                fpsPopUp.centerYAnchor.constraint(equalTo: fpsLbl.centerYAnchor),
                fpsPopUp.leadingAnchor.constraint(equalTo: fpsLbl.trailingAnchor, constant: 10),
                fpsPopUp.widthAnchor.constraint(equalToConstant: 146),

                conversionHintLbl.topAnchor.constraint(equalTo: fpsPopUp.bottomAnchor, constant: 8),
                conversionHintLbl.leadingAnchor.constraint(equalTo: fpsPopUp.leadingAnchor),
                conversionHintLbl.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),

                sep.topAnchor.constraint(equalTo: fpsPopUp.bottomAnchor, constant: 24),
                sep.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                sep.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),

                hybridCheck.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 12),
                hybridCheck.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                hybridCheck.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -22),

                secondaryContainer.topAnchor.constraint(equalTo: hybridCheck.bottomAnchor, constant: 10),
                secondaryContainer.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
                secondaryContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),

                secPresetLbl.topAnchor.constraint(equalTo: secondaryContainer.topAnchor, constant: 14),
                secPresetLbl.leadingAnchor.constraint(equalTo: secondaryContainer.leadingAnchor, constant: 8),
                secPresetLbl.widthAnchor.constraint(equalToConstant: 88),

                secPresetPopUp.centerYAnchor.constraint(equalTo: secPresetLbl.centerYAnchor),
                secPresetPopUp.leadingAnchor.constraint(equalTo: secPresetLbl.trailingAnchor, constant: 10),
                secPresetPopUp.trailingAnchor.constraint(equalTo: secondaryContainer.trailingAnchor, constant: -12),

                secResLbl.topAnchor.constraint(equalTo: secPresetLbl.bottomAnchor, constant: 16),
                secResLbl.leadingAnchor.constraint(equalTo: secPresetLbl.leadingAnchor),
                secResLbl.widthAnchor.constraint(equalToConstant: 88),

                secResStack.centerYAnchor.constraint(equalTo: secResLbl.centerYAnchor),
                secResStack.leadingAnchor.constraint(equalTo: secResLbl.trailingAnchor, constant: 10),
                secWidthField.widthAnchor.constraint(equalToConstant: 78),
                secHeightField.widthAnchor.constraint(equalToConstant: 78),
                secSwapDimsBtn.widthAnchor.constraint(equalToConstant: 26),
                secSwapDimsBtn.heightAnchor.constraint(equalToConstant: 24),

                secScalingLbl.topAnchor.constraint(equalTo: secResLbl.bottomAnchor, constant: 16),
                secScalingLbl.leadingAnchor.constraint(equalTo: secPresetLbl.leadingAnchor),
                secScalingLbl.widthAnchor.constraint(equalToConstant: 88),
                secScalingLbl.bottomAnchor.constraint(equalTo: secondaryContainer.bottomAnchor, constant: -16),

                secScalingPopUp.centerYAnchor.constraint(equalTo: secScalingLbl.centerYAnchor),
                secScalingPopUp.leadingAnchor.constraint(equalTo: secScalingLbl.trailingAnchor, constant: 10),
                secScalingPopUp.trailingAnchor.constraint(equalTo: secondaryContainer.trailingAnchor, constant: -12),

                btnStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
                btnStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
                cancelBtn.widthAnchor.constraint(equalToConstant: 86),
                cancelBtn.heightAnchor.constraint(equalToConstant: 28),
                saveBtn.widthAnchor.constraint(equalToConstant: 92),
                saveBtn.heightAnchor.constraint(equalToConstant: 28)
            ])
        }

        private func makeFieldLabel(_ text: String) -> NSTextField {
            let lbl = NSTextField(labelWithString: text)
            lbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            lbl.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
            lbl.alignment = .right
            lbl.translatesAutoresizingMaskIntoConstraints = false
            return lbl
        }

        private func makeTimesLabel() -> NSTextField {
            let lbl = NSTextField(labelWithString: "×")
            lbl.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            lbl.textColor = NSColor(calibratedWhite: 0.65, alpha: 1.0)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            return lbl
        }

        private func makePxLabel() -> NSTextField {
            let lbl = NSTextField(labelWithString: "px")
            lbl.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            lbl.textColor = NSColor(calibratedWhite: 0.55, alpha: 1.0)
            lbl.translatesAutoresizingMaskIntoConstraints = false
            return lbl
        }

        private func configureNumberField(_ field: NSTextField, value: Int) {
            field.stringValue = "\(value)"
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.alignment = .right
            field.bezelStyle = .roundedBezel
            field.translatesAutoresizingMaskIntoConstraints = false
        }

        private func syncPresetSelection(_ popUp: VisionDropdownButton, width w: Double, height h: Double, fps: Float?) {
            if let fps = fps, let idx = TimelineFormat.presets.firstIndex(where: {
                abs(Double($0.size.width) - w) < 1 &&
                abs(Double($0.size.height) - h) < 1 &&
                abs($0.fps - fps) < 0.05
            }) {
                popUp.selectItem(at: idx)
            } else if let idx = TimelineFormat.presets.firstIndex(where: {
                abs(Double($0.size.width) - w) < 1 &&
                abs(Double($0.size.height) - h) < 1
            }) {
                popUp.selectItem(at: idx)
            } else {
                popUp.selectItem(at: TimelineFormat.presets.count)
            }
        }

        private func syncControlsFromFormat(_ format: TimelineFormat) {
            isUpdatingFields = true
            defer { isUpdatingFields = false }

            widthField.stringValue = "\(Int(format.size.width))"
            heightField.stringValue = "\(Int(format.size.height))"

            syncPresetSelection(presetPopUp, width: Double(format.size.width), height: Double(format.size.height), fps: format.fps)

            if let fpsIdx = TimelineSettingsDialog.fpsChoices.firstIndex(where: { abs($0.value - format.fps) < 0.05 }) {
                fpsPopUp.selectItem(at: fpsIdx)
            } else {
                fpsPopUp.selectItem(at: 2) // 25 fps fallback
            }
            updateConversionHint()
        }

        private func syncSecondaryControls(from format: TimelineFormat) {
            isUpdatingFields = true
            defer { isUpdatingFields = false }
            secWidthField.stringValue = "\(Int(format.size.width))"
            secHeightField.stringValue = "\(Int(format.size.height))"
            syncPresetSelection(secPresetPopUp, width: Double(format.size.width), height: Double(format.size.height), fps: nil)
        }

        private func updateConversionHint() {
            let fpsIdx = max(0, min(TimelineSettingsDialog.fpsChoices.count - 1, fpsPopUp.selectedIndex))
            let targetFps = TimelineSettingsDialog.fpsChoices[fpsIdx].value
            if abs(targetFps - timeline.format.fps) >= 0.05 {
                let fromStr = TimelineModel.formatFPSLabel(timeline.format.fps)
                let toStr = TimelineModel.formatFPSLabel(targetFps)
                conversionHintLbl.stringValue = "Conversione frame rate: \(fromStr) → \(toStr) fps (riallinea tagli e tracce)"
                conversionHintLbl.isHidden = false
            } else {
                conversionHintLbl.stringValue = ""
                conversionHintLbl.isHidden = true
            }
        }

        @objc private func onHybridToggleChanged() {
            let isOn = (hybridCheck.state == .on)
            secondaryContainer.isHidden = !isOn
            btnTopToHybridConstraint?.isActive = !isOn
            btnTopToSecondaryConstraint?.isActive = isOn

            if let panel = panel {
                let targetH: CGFloat = isOn ? 458 : 326
                var frame = panel.frame
                let deltaH = targetH - frame.height
                frame.origin.y -= deltaH * 0.5
                frame.size.height = targetH
                panel.setFrame(frame, display: true, animate: true)
            }
        }

        @objc private func onPresetChanged() {
            guard !isUpdatingFields else { return }
            let idx = presetPopUp.selectedIndex
            guard idx >= 0 && idx < TimelineFormat.presets.count else { return }
            let chosen = TimelineFormat.presets[idx]
            syncControlsFromFormat(chosen)
        }

        @objc private func onSecondaryPresetChanged() {
            guard !isUpdatingFields else { return }
            let idx = secPresetPopUp.selectedIndex
            guard idx >= 0 && idx < TimelineFormat.presets.count else { return }
            let chosen = TimelineFormat.presets[idx]
            syncSecondaryControls(from: chosen)
        }

        @objc private func onSwapDimensions() {
            guard !isUpdatingFields else { return }
            isUpdatingFields = true
            defer { isUpdatingFields = false }
            let curW = widthField.stringValue
            let curH = heightField.stringValue
            widthField.stringValue = curH
            heightField.stringValue = curW

            let w = Double(curH) ?? Double(timeline.format.size.width)
            let h = Double(curW) ?? Double(timeline.format.size.height)
            let fpsIdx = max(0, min(TimelineSettingsDialog.fpsChoices.count - 1, fpsPopUp.selectedIndex))
            let fps = TimelineSettingsDialog.fpsChoices[fpsIdx].value
            syncPresetSelection(presetPopUp, width: w, height: h, fps: fps)
        }

        @objc private func onSecondarySwapDimensions() {
            guard !isUpdatingFields else { return }
            isUpdatingFields = true
            defer { isUpdatingFields = false }
            let curW = secWidthField.stringValue
            let curH = secHeightField.stringValue
            secWidthField.stringValue = curH
            secHeightField.stringValue = curW

            let w = Double(curH) ?? Double(timeline.effectiveSecondaryFormat.size.width)
            let h = Double(curW) ?? Double(timeline.effectiveSecondaryFormat.size.height)
            syncPresetSelection(secPresetPopUp, width: w, height: h, fps: nil)
        }

        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField, (field === secWidthField || field === secHeightField) {
                onSecondaryCustomDimensionEdited()
            } else {
                onCustomDimensionEdited()
            }
        }

        @objc private func onCustomDimensionEdited() {
            guard !isUpdatingFields else { return }
            let w = Double(widthField.stringValue) ?? Double(timeline.format.size.width)
            let h = Double(heightField.stringValue) ?? Double(timeline.format.size.height)
            let fpsIdx = max(0, min(TimelineSettingsDialog.fpsChoices.count - 1, fpsPopUp.selectedIndex))
            let fps = TimelineSettingsDialog.fpsChoices[fpsIdx].value
            syncPresetSelection(presetPopUp, width: w, height: h, fps: fps)
        }

        @objc private func onSecondaryCustomDimensionEdited() {
            guard !isUpdatingFields else { return }
            let w = Double(secWidthField.stringValue) ?? Double(timeline.effectiveSecondaryFormat.size.width)
            let h = Double(secHeightField.stringValue) ?? Double(timeline.effectiveSecondaryFormat.size.height)
            syncPresetSelection(secPresetPopUp, width: w, height: h, fps: nil)
        }

        @objc private func onFpsChanged() {
            guard !isUpdatingFields else { return }
            updateConversionHint()
            let idx = presetPopUp.selectedIndex
            let fpsIdx = fpsPopUp.selectedIndex
            guard idx >= 0 && idx < TimelineFormat.presets.count,
                  fpsIdx >= 0 && fpsIdx < TimelineSettingsDialog.fpsChoices.count else { return }
            let preset = TimelineFormat.presets[idx]
            let fps = TimelineSettingsDialog.fpsChoices[fpsIdx].value
            if abs(preset.fps - fps) > 0.05 {
                presetPopUp.selectItem(at: TimelineFormat.presets.count)
            }
        }

        private func buildFormat(width: Int, height: Int, fps: Float) -> TimelineFormat {
            if let matched = TimelineFormat.presets.first(where: {
                Int($0.size.width) == width && Int($0.size.height) == height && abs($0.fps - fps) < 0.05
            }) {
                return matched
            }
            let fpsText: String
            if abs(fps - 23.976) < 0.005 {
                fpsText = "23.976"
            } else if fps.truncatingRemainder(dividingBy: 1) == 0 {
                fpsText = "\(Int(fps))"
            } else {
                fpsText = String(format: "%.2f", fps)
            }
            return TimelineFormat(
                id: "custom_\(width)x\(height)_\(fpsText)",
                name: "\(width) × \(height) @ \(fpsText)fps",
                size: CGSize(width: width, height: height),
                fps: fps
            )
        }

        @objc private func onCancel() {
            resultingSettings = nil
            if panel != nil {
                NSApp.stopModal(withCode: .cancel)
            }
        }

        @objc private func onSave() {
            let w = max(128, min(8192, Int(widthField.stringValue) ?? Int(timeline.format.size.width)))
            let h = max(128, min(8192, Int(heightField.stringValue) ?? Int(timeline.format.size.height)))
            let fpsIdx = max(0, min(TimelineSettingsDialog.fpsChoices.count - 1, fpsPopUp.selectedIndex))
            let fps = TimelineSettingsDialog.fpsChoices[fpsIdx].value
            let primaryFmt = buildFormat(width: w, height: h, fps: fps)

            let isHybrid = (hybridCheck.state == .on)
            let sw = max(128, min(8192, Int(secWidthField.stringValue) ?? Int(timeline.effectiveSecondaryFormat.size.width)))
            let sh = max(128, min(8192, Int(secHeightField.stringValue) ?? Int(timeline.effectiveSecondaryFormat.size.height)))
            let secondaryFmt = buildFormat(width: sw, height: sh, fps: fps)

            let scaleIdx = max(0, min(ClipScalingMode.allCases.count - 1, secScalingPopUp.selectedIndex))
            let secScaling = ClipScalingMode.allCases[scaleIdx]

            resultingSettings = TimelineSettingsResult(
                primaryFormat: primaryFmt,
                isHybridMode: isHybrid,
                secondaryFormat: secondaryFmt,
                secondaryDefaultScaling: secScaling
            )
            if panel != nil {
                NSApp.stopModal(withCode: .OK)
            }
        }
    }
}
