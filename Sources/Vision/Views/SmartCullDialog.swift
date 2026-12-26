import AppKit
import CoreMedia
import Foundation
import UniformTypeIdentifiers

public final class SmartCullDialog: NSWindowController, NSWindowDelegate {
    private static var activeDialogs: [ObjectIdentifier: SmartCullDialog] = [:]

    private let inputs: [SmartCullInputClip]
    private let sourceLabel: String
    private let sourceFormat: TimelineFormat?
    private let onSelectionCreated: ((TimelineModel, TimelineModel?, SmartCullReport, [UUID: ClipOrientation]) -> Void)?

    private var runTask: Task<Void, Never>?
    private var lastReport: SmartCullReport?

    // Generate Controls
    private let sourceSummaryLabel = NSTextField(wrappingLabelWithString: "")
    private let cullModePopUp = VisionDropdownButton()
    private let nameField = NSTextField()
    private let targetRatioSlider = VisionSlider(value: 0.28, minValue: 0.15, maxValue: 0.60, defaultValue: 0.28)
    private let targetRatioValueLabel = NSTextField(labelWithString: "")
    private let maxDurationPopUp = VisionDropdownButton()
    private let motionFilterPopUp = VisionDropdownButton()
    private let dedupPopUp = VisionDropdownButton()
    private let lutModePopUp = VisionDropdownButton()
    private let rejectedScopePopUp = VisionDropdownButton()
    private let autoOrientCheckbox = NSButton(checkboxWithTitle: "Rileva e correggi orientamento (clip e spezzoni)", target: nil, action: nil)
    private let useProxyCheckbox = NSButton(checkboxWithTitle: "Usa Proxy se disponibili (molto più veloce)", target: nil, action: nil)
    private let bestMomentCheckbox = NSButton(checkboxWithTitle: "Assegna priorità Best Moment (1 OK / 2 Buona / 3 Eccellente)", target: nil, action: nil)
    private let markersCheckbox = NSButton(checkboxWithTitle: "Aggiungi marcatori picco AI (M)", target: nil, action: nil)
    private let audioCheckbox = NSButton(checkboxWithTitle: "Conserva audio collegato (A1)", target: nil, action: nil)
    private let progressBar = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let generateSummaryScroll = NSScrollView()
    private let generateSummaryText = NSTextView()
    private let cancelBtn = FlatButton(title: "Chiudi")
    private let exportReportBtn = FlatButton(title: "Esporta Report JSON...")
    private let startBtn = FlatButton(title: "Avvia Selezione AI")

    private var totalRawInputSeconds: Double {
        inputs.reduce(0.0) { $0 + $1.durationSeconds }
    }

    private var proxyAvailableCount: Int {
        inputs.filter { $0.mediaItem.hasProxy }.count
    }

    public init(
        inputs: [SmartCullInputClip],
        sourceLabel: String,
        sourceFormat: TimelineFormat? = nil,
        defaultOutputName: String? = nil,
        onSelectionCreated: ((TimelineModel, TimelineModel?, SmartCullReport, [UUID: ClipOrientation]) -> Void)? = nil
    ) {
        self.inputs = inputs
        self.sourceLabel = sourceLabel
        self.sourceFormat = sourceFormat
        self.onSelectionCreated = onSelectionCreated

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Selettore AI (Smart Culling)"
        window.minSize = NSSize(width: 580, height: 540)
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        super.init(window: window)
        window.delegate = self

        let fallbackName = defaultOutputName ?? "Selezione AI - \(sourceLabel)"
        nameField.stringValue = fallbackName

        setupUI()
        onCullModeChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    public override func showWindow(_ sender: Any?) {
        SmartCullDialog.activeDialogs[ObjectIdentifier(self)] = self
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    public func windowWillClose(_ notification: Notification) {
        runTask?.cancel()
        runTask = nil
        SmartCullDialog.activeDialogs.removeValue(forKey: ObjectIdentifier(self))
    }

    // MARK: - UI Setup

    private func setupUI() {
        guard let window = self.window else { return }
        let v = NSView(frame: window.contentView!.bounds)
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1.0).cgColor
        window.contentView = v

        // Source Info Card
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 1.0).cgColor
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        v.addSubview(card)

        let rawMin = totalRawInputSeconds / 60.0
        let mlSuffix = SmartCullFilterModel.shared.isMLModelLoaded
            ? "Modello CoreML calibrato (Filtro Tecnico) + "
            : ""
        let apiText = mlSuffix + SmartVisionAnalyzerLabel.current
        if inputs.isEmpty {
            sourceSummaryLabel.stringValue = "Nessuna clip video disponibile in '\(sourceLabel)'.\nSeleziona una cartella, un gruppo di clip o una Selezione dal Media Pool."
            sourceSummaryLabel.textColor = .systemOrange
        } else {
            sourceSummaryLabel.stringValue = String(
                format: "Origine: %@  •  %d clip video  •  %.1f min grezzi  •  %d proxy trovati\nMotore: %@",
                sourceLabel, inputs.count, rawMin, proxyAvailableCount, apiText
            )
            sourceSummaryLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 1.0)
        }
        sourceSummaryLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        sourceSummaryLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(sourceSummaryLabel)

        func makeRowLabel(_ text: String) -> NSTextField {
            let l = NSTextField(labelWithString: text)
            l.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            l.textColor = NSColor(calibratedWhite: 0.86, alpha: 1.0)
            l.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(l)
            return l
        }

        let modeLbl = makeRowLabel("Modalità:")
        cullModePopUp.translatesAutoresizingMaskIntoConstraints = false
        for m in SmartCullMode.allCases {
            cullModePopUp.addItem(withTitle: m.rawValue)
        }
        cullModePopUp.selectItem(at: 0) // Pulizia Tecnica (default)
        cullModePopUp.onSelectionChanged = { [weak self] _, _ in
            self?.onCullModeChanged()
        }
        v.addSubview(cullModePopUp)

        let nameLbl = makeRowLabel("Nome Selezione:")
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = NSFont.systemFont(ofSize: 12)
        nameField.placeholderString = "Selezione AI"
        v.addSubview(nameField)

        let ratioLbl = makeRowLabel("Obiettivo durata:")
        targetRatioSlider.translatesAutoresizingMaskIntoConstraints = false
        targetRatioSlider.target = self
        targetRatioSlider.action = #selector(onTargetRatioChanged)
        v.addSubview(targetRatioSlider)

        targetRatioValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        targetRatioValueLabel.textColor = .systemCyan
        targetRatioValueLabel.alignment = .right
        targetRatioValueLabel.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(targetRatioValueLabel)
        updateTargetRatioLabel()

        let maxDurLbl = makeRowLabel("Durata max clip:")
        maxDurationPopUp.translatesAutoresizingMaskIntoConstraints = false
        for mode in SmartCullMaxClipDuration.allCases {
            maxDurationPopUp.addItem(withTitle: mode.rawValue)
        }
        maxDurationPopUp.selectItem(at: 3) // Intera porzione buona
        v.addSubview(maxDurationPopUp)

        let motionLbl = makeRowLabel("Movimento/Zoom:")
        motionFilterPopUp.translatesAutoresizingMaskIntoConstraints = false
        for mode in SmartCullMotionFilterStrength.allCases {
            motionFilterPopUp.addItem(withTitle: mode.rawValue)
        }
        motionFilterPopUp.selectItem(at: 2) // Bilanciato
        v.addSubview(motionFilterPopUp)

        let dedupLbl = makeRowLabel("Anti-doppioni:")
        dedupPopUp.translatesAutoresizingMaskIntoConstraints = false
        for mode in SmartCullDedupStrength.allCases {
            dedupPopUp.addItem(withTitle: mode.rawValue)
        }
        dedupPopUp.selectItem(at: 2) // Bilanciato
        v.addSubview(dedupPopUp)

        let lutLbl = makeRowLabel("LUT Analisi:")
        lutModePopUp.translatesAutoresizingMaskIntoConstraints = false
        for mode in SmartCullLUTMode.allCases {
            lutModePopUp.addItem(withTitle: mode.rawValue)
        }
        lutModePopUp.selectItem(at: 0) // LUT configurata in Vision
        v.addSubview(lutModePopUp)

        let rejScopeLbl = makeRowLabel("Selezione scarti:")
        rejectedScopePopUp.translatesAutoresizingMaskIntoConstraints = false
        for scope in SmartCullRejectedSelectionScope.allCases {
            rejectedScopePopUp.addItem(withTitle: scope.rawValue)
        }
        rejectedScopePopUp.selectItem(at: 2) // Tutti gli scarti (default)
        v.addSubview(rejectedScopePopUp)

        let checkStack = NSStackView(views: [autoOrientCheckbox, useProxyCheckbox, bestMomentCheckbox, markersCheckbox, audioCheckbox])
        checkStack.orientation = .vertical
        checkStack.alignment = .leading
        checkStack.spacing = 5
        checkStack.translatesAutoresizingMaskIntoConstraints = false
        autoOrientCheckbox.state = .on
        useProxyCheckbox.state = .on
        bestMomentCheckbox.state = .on
        markersCheckbox.state = .on
        audioCheckbox.state = .on
        for cb in [autoOrientCheckbox, useProxyCheckbox, bestMomentCheckbox, markersCheckbox, audioCheckbox] {
            cb.font = NSFont.systemFont(ofSize: 11.5)
        }
        v.addSubview(checkStack)

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isIndeterminate = false
        progressBar.minValue = 0.0
        progressBar.maxValue = 1.0
        progressBar.doubleValue = 0.0
        progressBar.isHidden = true
        v.addSubview(progressBar)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .systemCyan
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.stringValue = inputs.isEmpty ? "" : "Pronto per analizzare \(inputs.count) clip in locale."
        v.addSubview(statusLabel)

        configureMonospacedTextView(scroll: generateSummaryScroll, textView: generateSummaryText)
        v.addSubview(generateSummaryScroll)

        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.target = self
        cancelBtn.action = #selector(onCancelOrCloseClicked)
        v.addSubview(cancelBtn)

        exportReportBtn.translatesAutoresizingMaskIntoConstraints = false
        exportReportBtn.target = self
        exportReportBtn.action = #selector(onExportReportClicked)
        exportReportBtn.isEnabled = false
        v.addSubview(exportReportBtn)

        startBtn.translatesAutoresizingMaskIntoConstraints = false
        startBtn.isAccentActive = true
        startBtn.activeTintColor = .systemCyan
        startBtn.isEnabled = !inputs.isEmpty
        startBtn.target = self
        startBtn.action = #selector(onStartClicked)
        v.addSubview(startBtn)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            card.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            card.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),

            sourceSummaryLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            sourceSummaryLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            sourceSummaryLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            sourceSummaryLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),

            modeLbl.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 14),
            modeLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            modeLbl.widthAnchor.constraint(equalToConstant: 124),

            cullModePopUp.centerYAnchor.constraint(equalTo: modeLbl.centerYAnchor),
            cullModePopUp.leadingAnchor.constraint(equalTo: modeLbl.trailingAnchor, constant: 10),
            cullModePopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            nameLbl.topAnchor.constraint(equalTo: modeLbl.bottomAnchor, constant: 12),
            nameLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            nameLbl.widthAnchor.constraint(equalToConstant: 124),

            nameField.centerYAnchor.constraint(equalTo: nameLbl.centerYAnchor),
            nameField.leadingAnchor.constraint(equalTo: nameLbl.trailingAnchor, constant: 10),
            nameField.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            ratioLbl.topAnchor.constraint(equalTo: nameLbl.bottomAnchor, constant: 13),
            ratioLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            ratioLbl.widthAnchor.constraint(equalToConstant: 124),

            targetRatioSlider.centerYAnchor.constraint(equalTo: ratioLbl.centerYAnchor),
            targetRatioSlider.leadingAnchor.constraint(equalTo: ratioLbl.trailingAnchor, constant: 10),
            targetRatioSlider.trailingAnchor.constraint(equalTo: targetRatioValueLabel.leadingAnchor, constant: -10),

            targetRatioValueLabel.centerYAnchor.constraint(equalTo: ratioLbl.centerYAnchor),
            targetRatioValueLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            targetRatioValueLabel.widthAnchor.constraint(equalToConstant: 118),

            maxDurLbl.topAnchor.constraint(equalTo: ratioLbl.bottomAnchor, constant: 13),
            maxDurLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            maxDurLbl.widthAnchor.constraint(equalToConstant: 124),

            maxDurationPopUp.centerYAnchor.constraint(equalTo: maxDurLbl.centerYAnchor),
            maxDurationPopUp.leadingAnchor.constraint(equalTo: maxDurLbl.trailingAnchor, constant: 10),
            maxDurationPopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            motionLbl.topAnchor.constraint(equalTo: maxDurLbl.bottomAnchor, constant: 12),
            motionLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            motionLbl.widthAnchor.constraint(equalToConstant: 124),

            motionFilterPopUp.centerYAnchor.constraint(equalTo: motionLbl.centerYAnchor),
            motionFilterPopUp.leadingAnchor.constraint(equalTo: motionLbl.trailingAnchor, constant: 10),
            motionFilterPopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            dedupLbl.topAnchor.constraint(equalTo: motionLbl.bottomAnchor, constant: 12),
            dedupLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            dedupLbl.widthAnchor.constraint(equalToConstant: 124),

            dedupPopUp.centerYAnchor.constraint(equalTo: dedupLbl.centerYAnchor),
            dedupPopUp.leadingAnchor.constraint(equalTo: dedupLbl.trailingAnchor, constant: 10),
            dedupPopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            lutLbl.topAnchor.constraint(equalTo: dedupLbl.bottomAnchor, constant: 12),
            lutLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            lutLbl.widthAnchor.constraint(equalToConstant: 124),

            lutModePopUp.centerYAnchor.constraint(equalTo: lutLbl.centerYAnchor),
            lutModePopUp.leadingAnchor.constraint(equalTo: lutLbl.trailingAnchor, constant: 10),
            lutModePopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            rejScopeLbl.topAnchor.constraint(equalTo: lutLbl.bottomAnchor, constant: 12),
            rejScopeLbl.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            rejScopeLbl.widthAnchor.constraint(equalToConstant: 124),

            rejectedScopePopUp.centerYAnchor.constraint(equalTo: rejScopeLbl.centerYAnchor),
            rejectedScopePopUp.leadingAnchor.constraint(equalTo: rejScopeLbl.trailingAnchor, constant: 10),
            rejectedScopePopUp.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            checkStack.topAnchor.constraint(equalTo: rejScopeLbl.bottomAnchor, constant: 14),
            checkStack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            checkStack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),

            progressBar.topAnchor.constraint(equalTo: checkStack.bottomAnchor, constant: 14),
            progressBar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
            progressBar.heightAnchor.constraint(equalToConstant: 14),

            statusLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 5),
            statusLabel.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),

            generateSummaryScroll.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            generateSummaryScroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            generateSummaryScroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),
            generateSummaryScroll.bottomAnchor.constraint(equalTo: startBtn.topAnchor, constant: -12),

            cancelBtn.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            cancelBtn.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 18),
            cancelBtn.heightAnchor.constraint(equalToConstant: 28),

            exportReportBtn.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            exportReportBtn.leadingAnchor.constraint(equalTo: cancelBtn.trailingAnchor, constant: 8),
            exportReportBtn.heightAnchor.constraint(equalToConstant: 28),

            startBtn.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            startBtn.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -18),
            startBtn.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func configureMonospacedTextView(scroll: NSScrollView, textView: NSTextView) {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0)
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = NSColor(calibratedWhite: 0.06, alpha: 1.0)
        textView.textColor = NSColor(calibratedWhite: 0.90, alpha: 1.0)
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
    }

    // MARK: - Helpers

    private func selectedCullMode() -> SmartCullMode {
        let idx = max(0, min(SmartCullMode.allCases.count - 1, cullModePopUp.selectedIndex))
        return SmartCullMode.allCases[idx]
    }

    private func onCullModeChanged() {
        let isTech = selectedCullMode() == .technicalFilter
        if isTech {
            maxDurationPopUp.selectItem(at: 3) // Intera porzione buona
            dedupPopUp.selectItem(at: 0) // Disattivo
        } else {
            maxDurationPopUp.selectItem(at: 1) // 10s
            if dedupPopUp.selectedIndex == 0 {
                dedupPopUp.selectItem(at: 2) // Bilanciato
            }
        }
        applyCullModeControlStates()
    }

    private func applyCullModeControlStates() {
        let isRunning = runTask != nil
        let isTech = selectedCullMode() == .technicalFilter
        targetRatioSlider.isEnabled = !isRunning && !isTech
        dedupPopUp.isEnabled = !isRunning && !isTech
        updateTargetRatioLabel()
        if !isRunning {
            if isTech {
                generateSummaryText.string = "Modalità PULIZIA TECNICA: rileva prima l'orientamento di clip e spezzoni, poi mantiene tutto il girato tecnicamente valido (rimuove teste/code sporche, strappi camera, riposizionamenti e clip fuori fuoco) proteggendo volti e sorrisi.\n\nPriorità Best Moment: 1 = Clip OK, 2 = Clip Buona, 3 = Clip Eccellente, 4 = Da mantenere totale."
            } else {
                generateSummaryText.string = "Modalità HIGHLIGHTS: corregge orientamento e applica il filtro tecnico calibrato, poi rimuove i doppioni visivi e seleziona i momenti migliori (1 OK / 2 Buona / 3 Eccellente) fino alla durata obiettivo."
            }
        }
    }

    private func updateTargetRatioLabel() {
        if selectedCullMode() == .technicalFilter {
            targetRatioValueLabel.stringValue = "Automatico (valido)"
            targetRatioValueLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
            return
        }
        let ratio = targetRatioSlider.doubleValue
        let pct = Int((ratio * 100.0).rounded())
        let estMin = (totalRawInputSeconds * ratio) / 60.0
        targetRatioValueLabel.stringValue = String(format: "%d%% (~%.1f min)", pct, estMin)
        targetRatioValueLabel.textColor = .systemCyan
    }

    private func formatDurationMMSS(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func setControlsEnabled(_ enabled: Bool) {
        cullModePopUp.isEnabled = enabled
        nameField.isEnabled = enabled
        let isTech = selectedCullMode() == .technicalFilter
        targetRatioSlider.isEnabled = enabled && !isTech
        maxDurationPopUp.isEnabled = enabled
        motionFilterPopUp.isEnabled = enabled
        dedupPopUp.isEnabled = enabled && !isTech
        lutModePopUp.isEnabled = enabled
        rejectedScopePopUp.isEnabled = enabled
        autoOrientCheckbox.isEnabled = enabled
        useProxyCheckbox.isEnabled = enabled
        bestMomentCheckbox.isEnabled = enabled
        markersCheckbox.isEnabled = enabled
        audioCheckbox.isEnabled = enabled
        startBtn.isEnabled = enabled && !inputs.isEmpty
    }

    // MARK: - Actions

    @objc private func onTargetRatioChanged() {
        updateTargetRatioLabel()
    }

    @objc private func onStartClicked() {
        guard !inputs.isEmpty, runTask == nil else { return }

        let mode = selectedCullMode()
        let outName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = outName.isEmpty ? "Selezione AI" : outName
        let options = SmartCullOptions(
            mode: mode,
            motionFilterStrength: SmartCullMotionFilterStrength.allCases[max(0, motionFilterPopUp.selectedIndex)],
            rejectedSelectionScope: SmartCullRejectedSelectionScope.allCases[max(0, rejectedScopePopUp.selectedIndex)],
            assignBestMomentPriorities: bestMomentCheckbox.state == .on,
            autoDetectOrientation: autoOrientCheckbox.state == .on,
            outputSelectionName: finalName,
            targetNetRatio: targetRatioSlider.doubleValue,
            maxSubClipDuration: SmartCullMaxClipDuration.allCases[max(0, maxDurationPopUp.selectedIndex)],
            dedupStrength: mode == .technicalFilter ? .off : SmartCullDedupStrength.allCases[max(0, dedupPopUp.selectedIndex)],
            lutMode: SmartCullLUTMode.allCases[max(0, lutModePopUp.selectedIndex)],
            useProxiesWhenAvailable: useProxyCheckbox.state == .on,
            addPeakMarkers: markersCheckbox.state == .on,
            includeLinkedAudio: audioCheckbox.state == .on
        )

        var mediaById = Dictionary(inputs.map { ($0.mediaItem.id, $0.mediaItem) }, uniquingKeysWith: { first, _ in first })
        let runInputs = self.inputs
        let srcLabel = self.sourceLabel
        let srcFmt = self.sourceFormat

        setControlsEnabled(false)
        exportReportBtn.isEnabled = false
        cancelBtn.title = "Interrompi"
        progressBar.isHidden = false
        progressBar.doubleValue = 0.0
        statusLabel.textColor = .systemCyan
        statusLabel.stringValue = "Avvio analisi locale..."
        generateSummaryText.string = "Analisi orientamento, volti/sorrisi e qualità in corso sul Neural Engine locale...\n"

        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try await SmartCullEngine.run(
                    inputs: runInputs,
                    sourceLabel: srcLabel,
                    options: options
                ) { progress in
                    guard let self = self else { return }
                    self.progressBar.doubleValue = progress.fractionCompleted
                    var txt = "[\(progress.currentIndex)/\(progress.totalClips)]"
                    if !progress.clipName.isEmpty {
                        txt += " \(progress.clipName) —"
                    }
                    txt += " \(progress.phase) • \(self.formatDurationMMSS(progress.elapsedSeconds))"
                    if let eta = progress.estimatedRemainingSeconds, eta > 0.5 {
                        txt += " / ~\(self.formatDurationMMSS(eta)) rimasti"
                    }
                    self.statusLabel.stringValue = txt
                }

                await MainActor.run {
                    guard let self = self else { return }
                    self.runTask = nil

                    // Apply clip-wise auto-detected orientations for consistently rotated clips
                    var appliedClipOrientations: [UUID: ClipOrientation] = [:]
                    if options.autoDetectOrientation {
                        for (mId, orient) in result.detectedClipOrientations {
                            if var item = mediaById[mId], item.orientation == .normal {
                                item.orientation = orient
                                mediaById[mId] = item
                                appliedClipOrientations[mId] = orient
                            }
                        }
                    }

                    let newSel = SmartCullEngine.buildSelectionTimeline(
                        name: finalName,
                        selected: result.selected,
                        mediaById: mediaById,
                        sourceFormat: srcFmt,
                        options: options
                    )

                    var rejectedSel: TimelineModel? = nil
                    if options.rejectedSelectionScope != .off && !result.discarded.isEmpty {
                        var rejOptions = options
                        rejOptions.addPeakMarkers = false
                        let rejTL = SmartCullEngine.buildSelectionTimeline(
                            name: "\(finalName) - Scarti",
                            selected: result.discarded,
                            mediaById: mediaById,
                            sourceFormat: srcFmt,
                            options: rejOptions
                        )
                        rejTL.linkedAISelectionId = newSel.id
                        rejectedSel = rejTL
                    }

                    var finalReport = result.report
                    finalReport.generatedTimelineId = newSel.id
                    finalReport.generatedTimelineName = newSel.name
                    finalReport.generatedRejectedTimelineId = rejectedSel?.id
                    finalReport.generatedRejectedTimelineName = rejectedSel?.name
                    _ = SmartCullReportStore.save(finalReport)

                    self.lastReport = finalReport
                    self.onSelectionCreated?(newSel, rejectedSel, finalReport, appliedClipOrientations)

                    self.setControlsEnabled(true)
                    self.cancelBtn.title = "Chiudi"
                    self.exportReportBtn.isEnabled = true
                    self.progressBar.doubleValue = 1.0
                    self.statusLabel.textColor = .systemGreen
                    if let rejSel = rejectedSel {
                        self.statusLabel.stringValue = String(
                            format: "Completato in %.1fs • '%@' (%d clip) + '%@' (%d scarti)",
                            finalReport.elapsedSec, newSel.name, result.selected.count, rejSel.name, result.discarded.count
                        )
                    } else {
                        self.statusLabel.stringValue = String(
                            format: "Completato in %.1fs • Creata '%@' (%d sub-clip, %.1f min)",
                            finalReport.elapsedSec, newSel.name, result.selected.count, finalReport.totalNetDurationSec / 60.0
                        )
                    }
                    self.generateSummaryText.string = Self.formatRunSummary(report: finalReport, selectedCount: result.selected.count)
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard let self = self else { return }
                    self.runTask = nil
                    self.setControlsEnabled(true)
                    self.cancelBtn.title = "Chiudi"
                    self.progressBar.isHidden = true
                    self.statusLabel.textColor = .systemOrange
                    self.statusLabel.stringValue = "Analisi interrotta dall'utente."
                }
            } catch {
                await MainActor.run {
                    guard let self = self else { return }
                    self.runTask = nil
                    self.setControlsEnabled(true)
                    self.cancelBtn.title = "Chiudi"
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.stringValue = "Errore: \(error.localizedDescription)"
                }
            }
        }
    }

    @objc private func onCancelOrCloseClicked() {
        if let task = runTask {
            task.cancel()
            statusLabel.stringValue = "Interruzione in corso..."
            return
        }
        window?.close()
    }

    @objc private func onExportReportClicked() {
        guard let report = lastReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(report.generatedTimelineName)_report.json"
        if panel.runModal() == .OK, let url = panel.url {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(report) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func formatRunSummary(report: SmartCullReport, selectedCount: Int) -> String {
        var lines: [String] = []
        lines.append("RIEPILOGO SELEZIONE AI")
        lines.append("======================")
        lines.append("Modalità: \(report.options.mode.rawValue)")
        lines.append("Filtro movimento/zoom: \(report.options.motionFilterStrength.rawValue)")
        lines.append(String(format: "Grezzo:   %.1f min (%d clip, %d proxy usati, %d errori/offline)",
                            report.totalRawDurationSec / 60.0, report.totalClips, report.proxyClipsCount, report.failedClips))
        lines.append(String(format: "Netto:    %.1f min (%.1f%%) — %d sub-clip in '%@'",
                            report.totalNetDurationSec / 60.0, report.netPercentOfRaw, selectedCount, report.generatedTimelineName))
        if let rClips = report.autoRotatedClipsCount, let rSegs = report.autoRotatedSegmentsCount, (rClips > 0 || rSegs > 0) {
            lines.append("Orientamento auto: \(rClips) clip intere, \(rSegs) spezzoni ruotati automaticamente")
        }
        if let rejName = report.generatedRejectedTimelineName,
           let rejCount = report.discardedSegmentCount,
           let rejDur = report.discardedDurationSec,
           rejCount > 0 {
            lines.append(String(format: "Scarti:   %.1f min — %d spezzoni in '%@' (usa ⇧R per ripristinare con Smart Merge)",
                                rejDur / 60.0, rejCount, rejName))
        }
        lines.append("")
        if report.p1Count + report.p2Count + report.p3Count > 0 {
            lines.append(String(format: "3 — Clip Eccellente:  %3d clip  (%.1f min)", report.p3Count, report.p3DurationSec / 60.0))
            lines.append(String(format: "2 — Clip Buona:       %3d clip  (%.1f min)", report.p2Count, report.p2DurationSec / 60.0))
            lines.append(String(format: "1 — Clip OK:          %3d clip  (%.1f min)", report.p1Count, report.p1DurationSec / 60.0))
            lines.append("")
        }
        if report.options.mode == .highlights {
            lines.append("Doppioni uniti:              \(report.duplicateCount)")
            lines.append("Sub-clip sotto soglia:       \(report.rejectedLowScoreCount)")
        }
        lines.append("Clip scartate interamente:   \(report.rejectedClipCount)")
        if !report.rejectedByReason.isEmpty {
            lines.append("Motivi scarto:")
            for (k, v) in report.rejectedByReason.sorted(by: { $0.value > $1.value }) {
                lines.append("  • \(k): \(v)")
            }
        }
        if !report.selectedByCategory.isEmpty {
            lines.append("")
            lines.append("Categorie selezionate:")
            for (k, v) in report.selectedByCategory.sorted(by: { $0.value > $1.value }) {
                lines.append("  • \(k): \(v)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

private enum SmartVisionAnalyzerLabel {
    static var current: String {
        if #available(macOS 15.0, *) {
            return "Apple Vision ANE (Orientamento + Volti/Sorrisi + Estetica + Saliency + FeaturePrint)"
        }
        return "Apple Vision macOS 14 (Orientamento + Volti/Sorrisi + Saliency + FeaturePrint)"
    }
}
