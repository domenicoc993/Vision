import AppKit
import Foundation
import CoreMedia

public final class VideoExportDialog: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private static var activeDialogs: [ObjectIdentifier: VideoExportDialog] = [:]

    private let timeline: TimelineModel
    private weak var parentWindow: NSWindow?
    private let totalTimelineSeconds: Double
    private let timelineFPS: Float

    private var settings: VideoExportSettings
    private var displayedVideoCodecs: [VideoExportCodec] = []
    private var displayedAudioFormats: [VideoExportAudioFormat] = []
    private var isSyncingUI = false
    private var isExporting = false
    private var isCompleted = false
    private var exportTask: Task<Void, Never>?
    private var exportedURLs: [URL] = []

    // Controls
    private let presetPopUp = VisionDropdownButton()

    private let fileNameField = NSTextField()
    private let folderPathLabel = NSTextField(labelWithString: "")
    private let chooseFolderBtn = NSButton()
    private let hybridSegment = NSSegmentedControl()
    private let outputPreviewLabel = NSTextField(labelWithString: "")

    private let containerPopUp = VisionDropdownButton()
    private let codecPopUp = VisionDropdownButton()
    private let resolutionPopUp = VisionDropdownButton()
    private let fpsPopUp = VisionDropdownButton()
    private let qualityPopUp = VisionDropdownButton()
    private let customBitrateField = NSTextField()
    private let customBitrateUnitLabel = NSTextField(labelWithString: "Mbps")
    private let proResNoteLabel = NSTextField(labelWithString: "Bitrate gestito automaticamente dallo standard Apple ProRes.")
    private let lutPopUp = VisionDropdownButton()
    private let originalMediaCheck = NSButton(checkboxWithTitle: "Usa media originali ad alta risoluzione (ignora Proxy)", target: nil, action: nil)
    private let fastStartCheck = NSButton(checkboxWithTitle: "Ottimizza per Web / Streaming (Fast Start)", target: nil, action: nil)

    private let audioFormatPopUp = VisionDropdownButton()
    private let sampleRatePopUp = VisionDropdownButton()
    private let aacBitratePopUp = VisionDropdownButton()
    private let rangeSegment = NSSegmentedControl()
    private let startTimeField = NSTextField()
    private let endTimeField = NSTextField()

    private let summaryLabel = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let statusLabel = NSTextField(labelWithString: "")
    private let revealBtn = NSButton()
    private let cancelBtn = NSButton()
    private let exportBtn = NSButton()

    private var videoCard: NSView!

    public init(timeline: TimelineModel, parentWindow: NSWindow? = nil) {
        self.timeline = timeline
        self.parentWindow = parentWindow

        let exportSnapshot = timeline.materializedForExport()
        self.totalTimelineSeconds = max(0.0, CMTimeGetSeconds(exportSnapshot.totalDuration))
        self.timelineFPS = timeline.format.fps > 0 ? timeline.format.fps : 25.0
        self.settings = VideoExportSettings.loadFromDefaults(for: timeline)

        let windowHeight: CGFloat = timeline.isHybridMode ? 700 : 656
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: windowHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Esporta Video — \(timeline.name)"
        window.appearance = NSAppearance(named: .darkAqua)
        if let parent = parentWindow {
            let pf = parent.frame
            window.setFrameOrigin(NSPoint(
                x: pf.midX - window.frame.width * 0.5,
                y: pf.midY - window.frame.height * 0.5
            ))
        } else {
            window.center()
        }

        super.init(window: window)
        window.delegate = self

        setupUI()
        populateStaticMenus()
        syncUIFromSettings()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func showWindow(_ sender: Any?) {
        VideoExportDialog.activeDialogs[ObjectIdentifier(self)] = self
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if isExporting {
            let alert = NSAlert()
            alert.messageText = "Esportazione in corso"
            alert.informativeText = "Vuoi annullare l'esportazione video corrente? Il file parziale verrà eliminato."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Annulla Esportazione")
            alert.addButton(withTitle: "Continua")
            if alert.runModal() == .alertFirstButtonReturn {
                VideoExportEngine.shared.cancel()
                exportTask?.cancel()
                return true
            }
            return false
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        if isExporting {
            VideoExportEngine.shared.cancel()
            exportTask?.cancel()
        }
        VideoExportDialog.activeDialogs.removeValue(forKey: ObjectIdentifier(self))
    }

    // MARK: - UI Setup

    private func makeCard() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(calibratedWhite: 0.125, alpha: 1.0).cgColor
        v.layer?.cornerRadius = 8
        v.layer?.borderWidth = 1
        v.layer?.borderColor = NSColor(calibratedWhite: 0.22, alpha: 1.0).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    private func makeFieldLabel(_ text: String, width: CGFloat = 118) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        lbl.textColor = NSColor(calibratedWhite: 0.84, alpha: 1.0)
        lbl.alignment = .right
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.widthAnchor.constraint(equalToConstant: width).isActive = true
        return lbl
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text.uppercased())
        lbl.font = NSFont.systemFont(ofSize: 10.5, weight: .bold)
        lbl.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        return lbl
    }

    private func makeBadge(text: String, color: NSColor) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = color.withAlphaComponent(0.16).cgColor
        box.layer?.borderColor = color.withAlphaComponent(0.5).cgColor
        box.layer?.borderWidth = 1
        box.layer?.cornerRadius = 4
        box.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        lbl.textColor = color
        lbl.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 7),
            lbl.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -7),
            lbl.topAnchor.constraint(equalTo: box.topAnchor, constant: 3),
            lbl.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -3)
        ])
        return box
    }

    private func configureTextField(_ tf: NSTextField, placeholder: String = "", width: CGFloat? = nil) {
        tf.font = NSFont.systemFont(ofSize: 12)
        tf.placeholderString = placeholder
        tf.bezelStyle = .roundedBezel
        tf.delegate = self
        tf.translatesAutoresizingMaskIntoConstraints = false
        if let w = width {
            tf.widthAnchor.constraint(equalToConstant: w).isActive = true
        }
    }

    private func setupUI() {
        guard let window = self.window else { return }
        let root = NSView(frame: window.contentView!.bounds)
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1.0).cgColor
        window.contentView = root

        // Header
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: "Esporta Video (Deliver)")
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = .white
        headerRow.addArrangedSubview(titleLabel)

        if timeline.isHybridMode {
            let pSz = timeline.format(for: .primary).size
            let sSz = timeline.format(for: .secondary).size
            headerRow.addArrangedSubview(makeBadge(
                text: "IBRIDA \(Int(pSz.width))×\(Int(pSz.height)) + \(Int(sSz.width))×\(Int(sSz.height))",
                color: .systemCyan
            ))
        }
        if timeline.isAlbumMode {
            headerRow.addArrangedSubview(makeBadge(text: "ALBUM", color: .systemOrange))
        } else if timeline.isSmartFilterActive {
            headerRow.addArrangedSubview(makeBadge(text: "FILTRO ATTIVO", color: .systemPurple))
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerRow.addArrangedSubview(spacer)

        let subtitleLabel = NSTextField(labelWithString: "\(timeline.name) • \(Self.formatTimecode(totalTimelineSeconds, fps: timelineFPS)) • \(Self.formatFPS(timelineFPS))")
        subtitleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subtitleLabel.textColor = NSColor(calibratedWhite: 0.65, alpha: 1.0)
        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        // Preset row
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.alignment = .centerY
        presetRow.spacing = 10
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        presetRow.addArrangedSubview(makeFieldLabel("Preset Rapido:", width: 118))
        presetPopUp.translatesAutoresizingMaskIntoConstraints = false
        presetRow.addArrangedSubview(presetPopUp)

        // Card 1: Destinazione
        let destCard = makeCard()
        let destStack = NSStackView()
        destStack.orientation = .vertical
        destStack.alignment = .leading
        destStack.spacing = 10
        destStack.translatesAutoresizingMaskIntoConstraints = false
        destCard.addSubview(destStack)
        destStack.addArrangedSubview(makeSectionTitle("Destinazione"))

        let nameRow = NSStackView()
        nameRow.orientation = .horizontal
        nameRow.alignment = .centerY
        nameRow.spacing = 10
        configureTextField(fileNameField, placeholder: "Nome file")
        nameRow.addArrangedSubview(makeFieldLabel("Nome File:", width: 106))
        nameRow.addArrangedSubview(fileNameField)
        destStack.addArrangedSubview(nameRow)
        nameRow.widthAnchor.constraint(equalTo: destStack.widthAnchor).isActive = true

        let folderRow = NSStackView()
        folderRow.orientation = .horizontal
        folderRow.alignment = .centerY
        folderRow.spacing = 10
        folderPathLabel.font = NSFont.systemFont(ofSize: 11.5)
        folderPathLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        folderPathLabel.lineBreakMode = .byTruncatingHead
        folderPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        chooseFolderBtn.title = "Scegli..."
        chooseFolderBtn.bezelStyle = .rounded
        chooseFolderBtn.target = self
        chooseFolderBtn.action = #selector(onChooseFolderClicked)
        chooseFolderBtn.widthAnchor.constraint(equalToConstant: 82).isActive = true
        folderRow.addArrangedSubview(makeFieldLabel("Cartella:", width: 106))
        folderRow.addArrangedSubview(folderPathLabel)
        folderRow.addArrangedSubview(chooseFolderBtn)
        destStack.addArrangedSubview(folderRow)
        folderRow.widthAnchor.constraint(equalTo: destStack.widthAnchor).isActive = true

        if timeline.isHybridMode {
            let pSz = timeline.format(for: .primary).size
            let sSz = timeline.format(for: .secondary).size
            hybridSegment.segmentCount = 3
            hybridSegment.setLabel("Entrambe (R1 + R2)", forSegment: 0)
            hybridSegment.setLabel("Solo R1 (\(Int(pSz.width))×\(Int(pSz.height)))", forSegment: 1)
            hybridSegment.setLabel("Solo R2 (\(Int(sSz.width))×\(Int(sSz.height)))", forSegment: 2)
            hybridSegment.segmentStyle = .rounded
            hybridSegment.target = self
            hybridSegment.action = #selector(onHybridTargetChanged)

            let hybridRow = NSStackView()
            hybridRow.orientation = .horizontal
            hybridRow.alignment = .centerY
            hybridRow.spacing = 10
            hybridRow.addArrangedSubview(makeFieldLabel("Profilo Ibrido:", width: 106))
            hybridRow.addArrangedSubview(hybridSegment)
            destStack.addArrangedSubview(hybridRow)
            hybridRow.widthAnchor.constraint(equalTo: destStack.widthAnchor).isActive = true
        }

        let previewRow = NSStackView()
        previewRow.orientation = .horizontal
        previewRow.alignment = .top
        previewRow.spacing = 10
        outputPreviewLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        outputPreviewLabel.textColor = NSColor.systemCyan.withAlphaComponent(0.92)
        outputPreviewLabel.maximumNumberOfLines = 2
        outputPreviewLabel.lineBreakMode = .byTruncatingMiddle
        previewRow.addArrangedSubview(makeFieldLabel("Output:", width: 106))
        previewRow.addArrangedSubview(outputPreviewLabel)
        destStack.addArrangedSubview(previewRow)
        previewRow.widthAnchor.constraint(equalTo: destStack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            destStack.topAnchor.constraint(equalTo: destCard.topAnchor, constant: 12),
            destStack.bottomAnchor.constraint(equalTo: destCard.bottomAnchor, constant: -12),
            destStack.leadingAnchor.constraint(equalTo: destCard.leadingAnchor, constant: 14),
            destStack.trailingAnchor.constraint(equalTo: destCard.trailingAnchor, constant: -14)
        ])

        // Card 2: Video
        videoCard = makeCard()
        let videoStack = NSStackView()
        videoStack.orientation = .vertical
        videoStack.alignment = .leading
        videoStack.spacing = 10
        videoStack.translatesAutoresizingMaskIntoConstraints = false
        videoCard.addSubview(videoStack)
        videoStack.addArrangedSubview(makeSectionTitle("Formato & Video"))

        let containerRow = NSStackView()
        containerRow.orientation = .horizontal
        containerRow.alignment = .centerY
        containerRow.spacing = 10
        containerPopUp.translatesAutoresizingMaskIntoConstraints = false
        containerRow.addArrangedSubview(makeFieldLabel("Contenitore:", width: 106))
        containerRow.addArrangedSubview(containerPopUp)
        videoStack.addArrangedSubview(containerRow)
        containerRow.widthAnchor.constraint(equalTo: videoStack.widthAnchor).isActive = true

        let codecRow = NSStackView()
        codecRow.orientation = .horizontal
        codecRow.alignment = .centerY
        codecRow.spacing = 10
        codecPopUp.translatesAutoresizingMaskIntoConstraints = false
        codecRow.addArrangedSubview(makeFieldLabel("Codec Video:", width: 106))
        codecRow.addArrangedSubview(codecPopUp)
        videoStack.addArrangedSubview(codecRow)
        codecRow.widthAnchor.constraint(equalTo: videoStack.widthAnchor).isActive = true

        let resFpsRow = NSStackView()
        resFpsRow.orientation = .horizontal
        resFpsRow.alignment = .centerY
        resFpsRow.spacing = 10
        resolutionPopUp.translatesAutoresizingMaskIntoConstraints = false
        fpsPopUp.translatesAutoresizingMaskIntoConstraints = false
        fpsPopUp.widthAnchor.constraint(equalToConstant: 155).isActive = true
        let fpsLbl = makeFieldLabel("FPS:", width: 38)
        resFpsRow.addArrangedSubview(makeFieldLabel("Risoluzione:", width: 106))
        resFpsRow.addArrangedSubview(resolutionPopUp)
        resFpsRow.addArrangedSubview(fpsLbl)
        resFpsRow.addArrangedSubview(fpsPopUp)
        videoStack.addArrangedSubview(resFpsRow)
        resFpsRow.widthAnchor.constraint(equalTo: videoStack.widthAnchor).isActive = true

        let qualityRow = NSStackView()
        qualityRow.orientation = .horizontal
        qualityRow.alignment = .centerY
        qualityRow.spacing = 8
        qualityPopUp.translatesAutoresizingMaskIntoConstraints = false
        configureTextField(customBitrateField, placeholder: "20", width: 64)
        customBitrateField.alignment = .right
        customBitrateUnitLabel.font = NSFont.systemFont(ofSize: 11.5)
        customBitrateUnitLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        proResNoteLabel.font = NSFont.systemFont(ofSize: 11)
        proResNoteLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        proResNoteLabel.isHidden = true
        qualityRow.addArrangedSubview(makeFieldLabel("Qualità / Bitrate:", width: 106))
        qualityRow.addArrangedSubview(qualityPopUp)
        qualityRow.addArrangedSubview(customBitrateField)
        qualityRow.addArrangedSubview(customBitrateUnitLabel)
        qualityRow.addArrangedSubview(proResNoteLabel)
        videoStack.addArrangedSubview(qualityRow)
        qualityRow.widthAnchor.constraint(equalTo: videoStack.widthAnchor).isActive = true

        let lutRow = NSStackView()
        lutRow.orientation = .horizontal
        lutRow.alignment = .centerY
        lutRow.spacing = 10
        lutPopUp.translatesAutoresizingMaskIntoConstraints = false
        lutRow.addArrangedSubview(makeFieldLabel("LUT Colore:", width: 106))
        lutRow.addArrangedSubview(lutPopUp)
        videoStack.addArrangedSubview(lutRow)
        lutRow.widthAnchor.constraint(equalTo: videoStack.widthAnchor).isActive = true

        let checksRow = NSStackView()
        checksRow.orientation = .horizontal
        checksRow.alignment = .centerY
        checksRow.spacing = 10
        originalMediaCheck.font = NSFont.systemFont(ofSize: 11.5)
        originalMediaCheck.target = self
        originalMediaCheck.action = #selector(onCheckToggled)
        let checksSpacer = NSView()
        checksSpacer.widthAnchor.constraint(equalToConstant: 106).isActive = true
        checksRow.addArrangedSubview(checksSpacer)
        checksRow.addArrangedSubview(originalMediaCheck)
        videoStack.addArrangedSubview(checksRow)

        let fastRow = NSStackView()
        fastRow.orientation = .horizontal
        fastRow.alignment = .centerY
        fastRow.spacing = 10
        fastStartCheck.font = NSFont.systemFont(ofSize: 11.5)
        fastStartCheck.target = self
        fastStartCheck.action = #selector(onCheckToggled)
        let fastSpacer = NSView()
        fastSpacer.widthAnchor.constraint(equalToConstant: 106).isActive = true
        fastRow.addArrangedSubview(fastSpacer)
        fastRow.addArrangedSubview(fastStartCheck)
        videoStack.addArrangedSubview(fastRow)

        NSLayoutConstraint.activate([
            videoStack.topAnchor.constraint(equalTo: videoCard.topAnchor, constant: 12),
            videoStack.bottomAnchor.constraint(equalTo: videoCard.bottomAnchor, constant: -12),
            videoStack.leadingAnchor.constraint(equalTo: videoCard.leadingAnchor, constant: 14),
            videoStack.trailingAnchor.constraint(equalTo: videoCard.trailingAnchor, constant: -14)
        ])

        // Card 3: Audio & Intervallo
        let audioCard = makeCard()
        let audioStack = NSStackView()
        audioStack.orientation = .vertical
        audioStack.alignment = .leading
        audioStack.spacing = 10
        audioStack.translatesAutoresizingMaskIntoConstraints = false
        audioCard.addSubview(audioStack)
        audioStack.addArrangedSubview(makeSectionTitle("Audio & Intervallo"))

        let audioRow1 = NSStackView()
        audioRow1.orientation = .horizontal
        audioRow1.alignment = .centerY
        audioRow1.spacing = 10
        audioFormatPopUp.translatesAutoresizingMaskIntoConstraints = false
        sampleRatePopUp.translatesAutoresizingMaskIntoConstraints = false
        sampleRatePopUp.widthAnchor.constraint(equalToConstant: 168).isActive = true
        audioRow1.addArrangedSubview(makeFieldLabel("Formato Audio:", width: 106))
        audioRow1.addArrangedSubview(audioFormatPopUp)
        audioRow1.addArrangedSubview(sampleRatePopUp)
        audioStack.addArrangedSubview(audioRow1)
        audioRow1.widthAnchor.constraint(equalTo: audioStack.widthAnchor).isActive = true

        let audioRow2 = NSStackView()
        audioRow2.orientation = .horizontal
        audioRow2.alignment = .centerY
        audioRow2.spacing = 10
        aacBitratePopUp.translatesAutoresizingMaskIntoConstraints = false
        aacBitratePopUp.widthAnchor.constraint(equalToConstant: 140).isActive = true
        audioRow2.addArrangedSubview(makeFieldLabel("Bitrate AAC:", width: 106))
        audioRow2.addArrangedSubview(aacBitratePopUp)
        audioStack.addArrangedSubview(audioRow2)

        let rangeRow = NSStackView()
        rangeRow.orientation = .horizontal
        rangeRow.alignment = .centerY
        rangeRow.spacing = 8
        rangeSegment.segmentCount = 2
        rangeSegment.setLabel("Intera Timeline", forSegment: 0)
        rangeSegment.setLabel("Personalizzato", forSegment: 1)
        rangeSegment.segmentStyle = .rounded
        rangeSegment.target = self
        rangeSegment.action = #selector(onRangeModeChanged)

        let fromLbl = NSTextField(labelWithString: "Da")
        fromLbl.font = NSFont.systemFont(ofSize: 11.5)
        fromLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        let toLbl = NSTextField(labelWithString: "a")
        toLbl.font = NSFont.systemFont(ofSize: 11.5)
        toLbl.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        configureTextField(startTimeField, placeholder: "00:00:00:00", width: 92)
        configureTextField(endTimeField, placeholder: "00:00:10:00", width: 92)
        startTimeField.alignment = .center
        endTimeField.alignment = .center

        rangeRow.addArrangedSubview(makeFieldLabel("Intervallo:", width: 106))
        rangeRow.addArrangedSubview(rangeSegment)
        rangeRow.addArrangedSubview(fromLbl)
        rangeRow.addArrangedSubview(startTimeField)
        rangeRow.addArrangedSubview(toLbl)
        rangeRow.addArrangedSubview(endTimeField)
        audioStack.addArrangedSubview(rangeRow)

        NSLayoutConstraint.activate([
            audioStack.topAnchor.constraint(equalTo: audioCard.topAnchor, constant: 12),
            audioStack.bottomAnchor.constraint(equalTo: audioCard.bottomAnchor, constant: -12),
            audioStack.leadingAnchor.constraint(equalTo: audioCard.leadingAnchor, constant: 14),
            audioStack.trailingAnchor.constraint(equalTo: audioCard.trailingAnchor, constant: -14)
        ])

        // Footer
        summaryLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        summaryLabel.textColor = NSColor(calibratedWhite: 0.78, alpha: 1.0)
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.isIndeterminate = false
        progressBar.minValue = 0.0
        progressBar.maxValue = 1.0
        progressBar.doubleValue = 0.0
        progressBar.isHidden = true
        progressBar.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        statusLabel.textColor = .systemCyan
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        revealBtn.title = "Mostra nel Finder"
        revealBtn.bezelStyle = .rounded
        revealBtn.target = self
        revealBtn.action = #selector(onRevealInFinderClicked)
        revealBtn.isHidden = true
        revealBtn.translatesAutoresizingMaskIntoConstraints = false

        cancelBtn.title = "Annulla"
        cancelBtn.bezelStyle = .rounded
        cancelBtn.target = self
        cancelBtn.action = #selector(onCancelClicked)
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false

        exportBtn.title = "Esporta Video"
        exportBtn.bezelStyle = .rounded
        exportBtn.keyEquivalent = "\r"
        exportBtn.contentTintColor = .systemGreen
        exportBtn.target = self
        exportBtn.action = #selector(onExportClicked)
        exportBtn.translatesAutoresizingMaskIntoConstraints = false

        let mainItems: [NSView] = [
            headerRow, subtitleLabel, presetRow, destCard, videoCard, audioCard,
            summaryLabel, progressBar, statusLabel, revealBtn, cancelBtn, exportBtn
        ]
        for v in mainItems {
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            headerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            headerRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            subtitleLabel.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            subtitleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            presetRow.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 14),
            presetRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            presetRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            destCard.topAnchor.constraint(equalTo: presetRow.bottomAnchor, constant: 12),
            destCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            destCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            videoCard.topAnchor.constraint(equalTo: destCard.bottomAnchor, constant: 12),
            videoCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            videoCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            audioCard.topAnchor.constraint(equalTo: videoCard.bottomAnchor, constant: 12),
            audioCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            audioCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            summaryLabel.topAnchor.constraint(equalTo: audioCard.bottomAnchor, constant: 14),
            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            summaryLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            progressBar.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 8),
            progressBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            progressBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            progressBar.heightAnchor.constraint(equalToConstant: 14),

            statusLabel.topAnchor.constraint(equalTo: progressBar.bottomAnchor, constant: 5),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            revealBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            revealBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            exportBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            exportBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            exportBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 126),

            cancelBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            cancelBtn.trailingAnchor.constraint(equalTo: exportBtn.leadingAnchor, constant: -10),
            cancelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
    }

    private func populateStaticMenus() {
        presetPopUp.removeAllItems()
        for preset in VideoExportPreset.allCases {
            presetPopUp.addItem(withTitle: preset.displayName)
        }
        presetPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            let preset = VideoExportPreset.allCases[max(0, min(VideoExportPreset.allCases.count - 1, idx))]
            preset.apply(to: &self.settings)
            self.syncUIFromSettings()
        }

        containerPopUp.removeAllItems()
        for container in VideoExportContainer.allCases {
            containerPopUp.addItem(withTitle: container.displayName)
        }
        containerPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.container = VideoExportContainer.allCases[max(0, min(VideoExportContainer.allCases.count - 1, idx))]
            self.settings.preset = .custom
            self.settings = self.settings.normalized()
            self.syncUIFromSettings()
        }

        resolutionPopUp.removeAllItems()
        for res in VideoExportResolutionOption.allCases {
            resolutionPopUp.addItem(withTitle: res.displayName)
        }
        resolutionPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.resolution = VideoExportResolutionOption.allCases[max(0, min(VideoExportResolutionOption.allCases.count - 1, idx))]
            self.settings.preset = .custom
            self.syncUIFromSettings()
        }

        fpsPopUp.removeAllItems()
        for fpsOpt in VideoExportFPSOption.allCases {
            fpsPopUp.addItem(withTitle: fpsOpt.displayName)
        }
        fpsPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.fps = VideoExportFPSOption.allCases[max(0, min(VideoExportFPSOption.allCases.count - 1, idx))]
            self.settings.preset = .custom
            self.syncUIFromSettings()
        }

        qualityPopUp.removeAllItems()
        for tier in VideoExportQualityTier.allCases {
            qualityPopUp.addItem(withTitle: tier.displayName)
        }
        qualityPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.qualityTier = VideoExportQualityTier.allCases[max(0, min(VideoExportQualityTier.allCases.count - 1, idx))]
            self.settings.preset = .custom
            self.syncUIFromSettings()
        }

        let activeLUTName = LUTEngine.shared.activeLUTDisplayName
        let viewerState = LUTEngine.shared.isEnabled ? "ON" : "OFF"
        lutPopUp.removeAllItems()
        lutPopUp.addItem(withTitle: "Come Viewer (\(viewerState) — \(activeLUTName))")
        lutPopUp.addItem(withTitle: "Applica LUT (\(activeLUTName))")
        lutPopUp.addItem(withTitle: "Disattiva LUT (Log / Raw)")
        lutPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.lutMode = VideoExportLUTMode.allCases[max(0, min(VideoExportLUTMode.allCases.count - 1, idx))]
            self.updateSummaryAndPreview()
        }

        sampleRatePopUp.removeAllItems()
        for sr in VideoExportAudioSampleRate.allCases {
            sampleRatePopUp.addItem(withTitle: sr.displayName)
        }
        sampleRatePopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.audioSampleRate = VideoExportAudioSampleRate.allCases[max(0, min(VideoExportAudioSampleRate.allCases.count - 1, idx))]
            self.updateSummaryAndPreview()
        }

        aacBitratePopUp.removeAllItems()
        for br in VideoExportAACBitrate.allCases {
            aacBitratePopUp.addItem(withTitle: br.displayName)
        }
        aacBitratePopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            self.settings.aacBitrate = VideoExportAACBitrate.allCases[max(0, min(VideoExportAACBitrate.allCases.count - 1, idx))]
            self.updateSummaryAndPreview()
        }

        codecPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            guard idx >= 0 && idx < self.displayedVideoCodecs.count else { return }
            let chosen = self.displayedVideoCodecs[idx]
            self.settings.videoCodec = chosen
            if chosen.requiresQuickTimeContainer {
                self.settings.container = .mov
            }
            self.settings.preset = .custom
            self.settings = self.settings.normalized()
            self.syncUIFromSettings()
        }

        audioFormatPopUp.onSelectionChanged = { [weak self] idx, _ in
            guard let self = self, !self.isSyncingUI else { return }
            guard idx >= 0 && idx < self.displayedAudioFormats.count else { return }
            self.settings.audioFormat = self.displayedAudioFormats[idx]
            self.settings.preset = .custom
            self.settings = self.settings.normalized()
            self.syncUIFromSettings()
        }
    }

    private func syncUIFromSettings() {
        isSyncingUI = true
        defer { isSyncingUI = false }

        settings = settings.normalized()

        if let pIdx = VideoExportPreset.allCases.firstIndex(of: settings.preset) {
            presetPopUp.selectItem(at: pIdx)
        }

        if fileNameField.stringValue != settings.baseFileName {
            fileNameField.stringValue = settings.baseFileName
        }
        folderPathLabel.stringValue = settings.outputFolderPath

        if timeline.isHybridMode {
            let hIdx: Int
            switch settings.hybridTarget {
            case .both: hIdx = 0
            case .primary: hIdx = 1
            case .secondary: hIdx = 2
            }
            hybridSegment.selectedSegment = hIdx
            hybridSegment.isEnabled = !isExporting && !settings.container.isAudioOnly
        }

        if let cIdx = VideoExportContainer.allCases.firstIndex(of: settings.container) {
            containerPopUp.selectItem(at: cIdx)
        }

        let isAudioOnly = settings.container.isAudioOnly

        // Codec menu: mostra tutti i codec compatibili, o lascia i codec correnti disabilitati se solo audio.
        displayedVideoCodecs = isAudioOnly ? [] : settings.container.compatibleVideoCodecs
        codecPopUp.removeAllItems()
        if isAudioOnly {
            codecPopUp.addItem(withTitle: "— Solo Audio (nessuna traccia video) —")
            codecPopUp.selectItem(at: 0)
        } else {
            for codec in displayedVideoCodecs {
                codecPopUp.addItem(withTitle: codec.displayName)
            }
            if let vIdx = displayedVideoCodecs.firstIndex(of: settings.videoCodec) {
                codecPopUp.selectItem(at: vIdx)
            } else {
                codecPopUp.selectItem(at: 0)
            }
        }

        if let rIdx = VideoExportResolutionOption.allCases.firstIndex(of: settings.resolution) {
            resolutionPopUp.selectItem(at: rIdx)
        }
        if let fIdx = VideoExportFPSOption.allCases.firstIndex(of: settings.fps) {
            fpsPopUp.selectItem(at: fIdx)
        }
        if let qIdx = VideoExportQualityTier.allCases.firstIndex(of: settings.qualityTier) {
            qualityPopUp.selectItem(at: qIdx)
        }

        let isProRes = settings.videoCodec.isProRes
        qualityPopUp.isHidden = isProRes
        customBitrateField.isHidden = isProRes || settings.qualityTier != .custom
        customBitrateUnitLabel.isHidden = isProRes || settings.qualityTier != .custom
        proResNoteLabel.isHidden = !isProRes || isAudioOnly
        customBitrateField.stringValue = String(format: "%.0f", settings.customVideoBitrateMbps)

        if let lIdx = VideoExportLUTMode.allCases.firstIndex(of: settings.lutMode) {
            lutPopUp.selectItem(at: lIdx)
        }

        originalMediaCheck.state = settings.useOriginalMedia ? .on : .off
        fastStartCheck.state = settings.optimizeForNetworkUse ? .on : .off

        let videoEnabled = !isExporting && !isAudioOnly
        codecPopUp.isEnabled = videoEnabled
        resolutionPopUp.isEnabled = videoEnabled
        fpsPopUp.isEnabled = videoEnabled
        qualityPopUp.isEnabled = videoEnabled && !isProRes
        customBitrateField.isEnabled = videoEnabled && !isProRes && settings.qualityTier == .custom
        lutPopUp.isEnabled = videoEnabled
        originalMediaCheck.isEnabled = !isExporting
        fastStartCheck.isEnabled = !isExporting && settings.container.supportsNetworkOptimization
        videoCard.alphaValue = isAudioOnly ? 0.55 : 1.0

        // Audio
        displayedAudioFormats = settings.container.compatibleAudioFormats
        audioFormatPopUp.removeAllItems()
        for af in displayedAudioFormats {
            audioFormatPopUp.addItem(withTitle: af.displayName)
        }
        if let aIdx = displayedAudioFormats.firstIndex(of: settings.audioFormat) {
            audioFormatPopUp.selectItem(at: aIdx)
        } else {
            audioFormatPopUp.selectItem(at: 0)
        }

        if let srIdx = VideoExportAudioSampleRate.allCases.firstIndex(of: settings.audioSampleRate) {
            sampleRatePopUp.selectItem(at: srIdx)
        }
        if let abIdx = VideoExportAACBitrate.allCases.firstIndex(of: settings.aacBitrate) {
            aacBitratePopUp.selectItem(at: abIdx)
        }
        let hasAudio = settings.audioFormat != .none
        sampleRatePopUp.isEnabled = !isExporting && hasAudio
        aacBitratePopUp.isEnabled = !isExporting && settings.audioFormat == .aac

        // Range
        rangeSegment.selectedSegment = (settings.rangeMode == .entireTimeline) ? 0 : 1
        let isCustomRange = (settings.rangeMode == .customRange)
        startTimeField.isEnabled = !isExporting && isCustomRange
        endTimeField.isEnabled = !isExporting && isCustomRange
        if startTimeField.stringValue.isEmpty || !isCustomRange {
            startTimeField.stringValue = Self.formatTimecode(settings.customStartSeconds, fps: timelineFPS)
        }
        if endTimeField.stringValue.isEmpty || !isCustomRange {
            endTimeField.stringValue = Self.formatTimecode(settings.customEndSeconds > 0 ? settings.customEndSeconds : totalTimelineSeconds, fps: timelineFPS)
        }

        updateSummaryAndPreview()
    }

    private func updateSummaryAndPreview() {
        let jobs = settings.resolvedExportJobs(for: timeline)
        let previewLines = jobs.map { "→ \($0.outputURL.lastPathComponent)" }
        outputPreviewLabel.stringValue = previewLines.joined(separator: "\n")

        let estBytes = settings.estimatedTotalFileSizeBytes(for: timeline)
        let estText = ByteCountFormatter.string(fromByteCount: estBytes, countStyle: .file)
        let durSec = settings.effectiveDurationSeconds(for: timeline)
        let durText = Self.formatTimecode(durSec, fps: timelineFPS)

        if settings.container.isAudioOnly {
            let srLabel = settings.audioSampleRate == .hz48000 ? "48 kHz" : "44.1 kHz"
            summaryLabel.stringValue = "1 file Solo Audio • \(settings.container.fileExtension.uppercased()) • \(srLabel) • \(durText) • Stimato ~\(estText)"
        } else {
            let resText = jobs.map { "\(Int($0.targetSize.width))×\(Int($0.targetSize.height))" }.joined(separator: " + ")
            let fpsVal = jobs.first?.fps ?? timelineFPS
            let fileLabel = jobs.count == 1 ? "1 file" : "\(jobs.count) file"
            let bitDepthTag = settings.videoCodec.isHighBitDepth ? "10-bit+" : "8-bit"
            summaryLabel.stringValue = "\(fileLabel) • \(resText) • \(Self.formatFPS(fpsVal)) • \(settings.videoCodec.shortLabel) (\(bitDepthTag)) • \(durText) • Stimato ~\(estText)"
        }
    }

    private func setControlsEnabled(_ enabled: Bool) {
        presetPopUp.isEnabled = enabled
        fileNameField.isEnabled = enabled
        chooseFolderBtn.isEnabled = enabled
        containerPopUp.isEnabled = enabled
        audioFormatPopUp.isEnabled = enabled
        rangeSegment.isEnabled = enabled
        if enabled {
            syncUIFromSettings()
        } else {
            hybridSegment.isEnabled = false
            codecPopUp.isEnabled = false
            resolutionPopUp.isEnabled = false
            fpsPopUp.isEnabled = false
            qualityPopUp.isEnabled = false
            customBitrateField.isEnabled = false
            lutPopUp.isEnabled = false
            originalMediaCheck.isEnabled = false
            fastStartCheck.isEnabled = false
            sampleRatePopUp.isEnabled = false
            aacBitratePopUp.isEnabled = false
            startTimeField.isEnabled = false
            endTimeField.isEnabled = false
        }
    }

    // MARK: - Actions

    @objc private func onChooseFolderClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Seleziona Cartella"
        panel.message = "Scegli la cartella di destinazione per l'esportazione:"
        panel.directoryURL = settings.outputFolderURL

        if panel.runModal() == .OK, let url = panel.url {
            settings.outputFolderURL = url
            folderPathLabel.stringValue = url.path
            updateSummaryAndPreview()
        }
    }

    @objc private func onHybridTargetChanged() {
        guard !isSyncingUI else { return }
        switch hybridSegment.selectedSegment {
        case 1: settings.hybridTarget = .primary
        case 2: settings.hybridTarget = .secondary
        default: settings.hybridTarget = .both
        }
        updateSummaryAndPreview()
    }

    @objc private func onCheckToggled() {
        guard !isSyncingUI else { return }
        settings.useOriginalMedia = (originalMediaCheck.state == .on)
        settings.optimizeForNetworkUse = (fastStartCheck.state == .on)
        updateSummaryAndPreview()
    }

    @objc private func onRangeModeChanged() {
        guard !isSyncingUI else { return }
        if rangeSegment.selectedSegment == 1 {
            settings.rangeMode = .customRange
            if settings.customEndSeconds <= settings.customStartSeconds {
                settings.customStartSeconds = 0.0
                settings.customEndSeconds = totalTimelineSeconds
            }
        } else {
            settings.rangeMode = .entireTimeline
        }
        syncUIFromSettings()
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard !isSyncingUI, let field = obj.object as? NSTextField else { return }
        if field === fileNameField {
            settings.baseFileName = field.stringValue
            updateSummaryAndPreview()
        } else if field === customBitrateField {
            let cleaned = field.stringValue.replacingOccurrences(of: ",", with: ".")
            if let val = Double(cleaned), val.isFinite {
                settings.customVideoBitrateMbps = max(2.0, min(400.0, val))
                updateSummaryAndPreview()
            }
        } else if field === startTimeField {
            if let sec = Self.parseTimecode(field.stringValue, fps: timelineFPS) {
                settings.customStartSeconds = max(0.0, min(totalTimelineSeconds, sec))
                updateSummaryAndPreview()
            }
        } else if field === endTimeField {
            if let sec = Self.parseTimecode(field.stringValue, fps: timelineFPS) {
                settings.customEndSeconds = max(0.0, min(totalTimelineSeconds, sec))
                updateSummaryAndPreview()
            }
        }
    }

    @objc private func onExportClicked() {
        if isCompleted {
            window?.close()
            return
        }

        // Forza rilettura dei campi testuali prima dell'avvio
        settings.baseFileName = VideoExportSettings.sanitizeFileBaseName(fileNameField.stringValue)
        if settings.qualityTier == .custom {
            let cleaned = customBitrateField.stringValue.replacingOccurrences(of: ",", with: ".")
            if let val = Double(cleaned), val.isFinite {
                settings.customVideoBitrateMbps = max(2.0, min(400.0, val))
            }
        }
        if settings.rangeMode == .customRange {
            if let s = Self.parseTimecode(startTimeField.stringValue, fps: timelineFPS) {
                settings.customStartSeconds = max(0.0, min(totalTimelineSeconds, s))
            }
            if let e = Self.parseTimecode(endTimeField.stringValue, fps: timelineFPS) {
                settings.customEndSeconds = max(0.0, min(totalTimelineSeconds, e))
            }
            if settings.customEndSeconds - settings.customStartSeconds < 0.04 {
                statusLabel.textColor = .systemOrange
                statusLabel.stringValue = "Intervallo non valido: la fine deve essere successiva all'inizio (minimo 1 frame)."
                return
            }
        }

        settings = settings.normalized()
        let jobs = settings.resolvedExportJobs(for: timeline)
        let existingFiles = jobs.map(\.outputURL).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existingFiles.isEmpty {
            let alert = NSAlert()
            alert.messageText = existingFiles.count == 1 ? "Il file esiste già" : "Alcuni file esistono già"
            let names = existingFiles.map { "• \($0.lastPathComponent)" }.joined(separator: "\n")
            alert.informativeText = "Vuoi sovrascrivere:\n\(names)"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Sovrascrivi")
            alert.addButton(withTitle: "Annulla")
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        settings.saveAsDefaults()

        isExporting = true
        isCompleted = false
        exportedURLs = []
        setControlsEnabled(false)
        exportBtn.isEnabled = false
        revealBtn.isHidden = true
        cancelBtn.title = "Annulla"
        cancelBtn.isEnabled = true
        progressBar.isHidden = false
        progressBar.doubleValue = 0.0
        statusLabel.textColor = .systemCyan
        statusLabel.stringValue = "Preparazione esportazione..."

        let timelineRef = timeline
        let chosenSettings = settings

        exportTask = Task { [weak self] in
            do {
                let results = try await VideoExportEngine.shared.exportTimeline(
                    timelineRef,
                    settings: chosenSettings
                ) { [weak self] prog in
                    DispatchQueue.main.async {
                        guard let self = self, self.isExporting else { return }
                        self.progressBar.doubleValue = prog.overallProgress
                        if let eta = prog.etaSeconds, eta.isFinite, eta >= 1.0 {
                            self.statusLabel.stringValue = "\(prog.statusText) • Rimanenti \(Self.formatShortDuration(eta))"
                        } else {
                            self.statusLabel.stringValue = prog.statusText
                        }
                    }
                }

                await MainActor.run {
                    guard let self = self else { return }
                    self.isExporting = false
                    self.isCompleted = true
                    self.exportedURLs = results.map(\.outputURL)
                    self.progressBar.doubleValue = 1.0
                    let totalBytes = results.reduce(Int64(0)) { $0 + $1.fileSizeBytes }
                    let sizeStr = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
                    let totalTime = results.reduce(0.0) { $0 + $1.elapsedSeconds }
                    self.statusLabel.textColor = .systemGreen
                    if results.count == 1, let first = results.first {
                        self.statusLabel.stringValue = "Completato: \(first.outputURL.lastPathComponent) (\(sizeStr) in \(Self.formatShortDuration(totalTime)))"
                    } else {
                        self.statusLabel.stringValue = "Completato: \(results.count) file esportati (\(sizeStr) in \(Self.formatShortDuration(totalTime)))"
                    }
                    self.revealBtn.isHidden = false
                    self.cancelBtn.isHidden = true
                    self.exportBtn.title = "Chiudi"
                    self.exportBtn.isEnabled = true
                }
            } catch is CancellationError {
                await MainActor.run { self?.handleExportCancelled() }
            } catch let err as VideoExportError {
                await MainActor.run {
                    if case .cancelled = err {
                        self?.handleExportCancelled()
                    } else {
                        self?.handleExportError(err.localizedDescription)
                    }
                }
            } catch {
                await MainActor.run { self?.handleExportError(error.localizedDescription) }
            }
        }
    }

    private func handleExportCancelled() {
        isExporting = false
        setControlsEnabled(true)
        exportBtn.isEnabled = true
        exportBtn.title = "Esporta Video"
        cancelBtn.isHidden = false
        cancelBtn.isEnabled = true
        progressBar.doubleValue = 0.0
        statusLabel.textColor = .systemOrange
        statusLabel.stringValue = "Esportazione annullata."
    }

    private func handleExportError(_ message: String) {
        isExporting = false
        setControlsEnabled(true)
        exportBtn.isEnabled = true
        exportBtn.title = "Riprova"
        cancelBtn.isHidden = false
        cancelBtn.isEnabled = true
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
    }

    @objc private func onRevealInFinderClicked() {
        guard !exportedURLs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(exportedURLs)
    }

    @objc private func onCancelClicked() {
        if isExporting {
            statusLabel.textColor = .systemOrange
            statusLabel.stringValue = "Annullamento in corso..."
            cancelBtn.isEnabled = false
            VideoExportEngine.shared.cancel()
            exportTask?.cancel()
        } else {
            window?.close()
        }
    }

    // MARK: - Formatting Helpers

    private static func formatFPS(_ fps: Float) -> String {
        let rounded = (fps * 1000).rounded() / 1000
        if abs(rounded - rounded.rounded()) < 0.01 {
            return String(format: "%.0f fps", rounded)
        }
        return String(format: "%.3f fps", rounded)
    }

    private static func formatShortDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private static func formatTimecode(_ seconds: Double, fps: Float) -> String {
        let safeSec = max(0.0, seconds.isFinite ? seconds : 0.0)
        let safeFPS = max(1, Int(fps.rounded()))
        let totalFrames = Int((safeSec * Double(safeFPS)).rounded())
        let ff = totalFrames % safeFPS
        let totalSecs = totalFrames / safeFPS
        let ss = totalSecs % 60
        let mm = (totalSecs / 60) % 60
        let hh = totalSecs / 3600
        return String(format: "%02d:%02d:%02d:%02d", hh, mm, ss, ff)
    }

    private static func parseTimecode(_ text: String, fps: Float) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let safeFPS = max(1.0, Double(fps.isFinite && fps > 0 ? fps : 25.0))
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ":").map(String.init)
        switch parts.count {
        case 1:
            return Double(parts[0])
        case 2:
            guard let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
            return m * 60.0 + s
        case 3:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600.0 + m * 60.0 + s
        case 4:
            guard let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]), let f = Double(parts[3]) else { return nil }
            return h * 3600.0 + m * 60.0 + s + (f / safeFPS)
        default:
            return nil
        }
    }
}
