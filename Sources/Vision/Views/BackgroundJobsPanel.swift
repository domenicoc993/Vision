import AppKit

/// Non-blocking floating HUD panel displaying active background Voice Isolation, Auto-Ducker, and Proxy jobs.
public final class BackgroundJobsPanel: NSWindowController, NSWindowDelegate {
    public static let shared = BackgroundJobsPanel()

    private let stackView = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "Nessuna elaborazione in corso.")
    private var hasPositionedOnce = false
    private var userDismissedForCurrentBatch = false
    private var stateObserver: Any?
    private var startObserver: Any?
    private var autoHideWorkItem: DispatchWorkItem?

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 150),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Elaborazioni in Background"
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(calibratedWhite: 0.056, alpha: 0.98)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        super.init(window: panel)
        panel.delegate = self

        setupUI()
        observeJobs()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let o = stateObserver { NotificationCenter.default.removeObserver(o) }
        if let o = startObserver { NotificationCenter.default.removeObserver(o) }
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor(calibratedWhite: 0.056, alpha: 1.0).cgColor

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        contentView.addSubview(scroll)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 8
        stackView.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        scroll.documentView = stackView

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = VisionFont.ui(size: 11, weight: .medium)
        emptyLabel.textColor = NSColor(calibratedWhite: 0.56, alpha: 1.0)
        emptyLabel.alignment = .center
        contentView.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: contentView.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stackView.widthAnchor.constraint(equalTo: scroll.widthAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    private func observeJobs() {
        startObserver = NotificationCenter.default.addObserver(
            forName: BackgroundJobsManager.jobStartedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.autoHideWorkItem?.cancel()
            self.userDismissedForCurrentBatch = false
            self.showPanel(force: true)
        }
        stateObserver = NotificationCenter.default.addObserver(
            forName: BackgroundJobsManager.stateChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadJobs()
        }
    }

    public func showPanel(relativeTo parent: NSWindow? = nil, force: Bool = false) {
        if userDismissedForCurrentBatch && !force { return }
        autoHideWorkItem?.cancel()
        reloadJobs()
        if !hasPositionedOnce, let win = window {
            let refFrame = parent?.frame ?? NSApp.mainWindow?.frame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1280, height: 800)
            let x = refFrame.maxX - win.frame.width - 20
            let y = refFrame.minY + 52
            win.setFrameOrigin(NSPoint(x: x, y: y))
            hasPositionedOnce = true
        }
        window?.orderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        if BackgroundJobsManager.shared.isBusy {
            userDismissedForCurrentBatch = true
        }
    }

    public func reloadJobs() {
        let jobs = BackgroundJobsManager.shared.activeJobsSnapshot
        for v in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        emptyLabel.isHidden = !jobs.isEmpty

        for job in jobs {
            let row = makeJobRow(job)
            stackView.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -24).isActive = true
        }

        if let win = window {
            let targetH = CGFloat(max(86, min(320, jobs.count * 64 + 24)))
            var f = win.frame
            if abs(f.height - targetH) > 4 {
                let top = f.maxY
                f.size.height = targetH
                f.origin.y = top - targetH
                win.setFrame(f, display: true, animate: false)
            }
        }

        if jobs.isEmpty && (window?.isVisible == true) {
            autoHideWorkItem?.cancel()
            let wi = DispatchWorkItem { [weak self] in
                if !BackgroundJobsManager.shared.isBusy {
                    self?.window?.orderOut(nil)
                }
            }
            autoHideWorkItem = wi
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: wi)
        }
    }

    private func makeJobRow(_ job: BackgroundJobItem) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.088, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.155, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        let iconKind: LucideIcon
        let iconColor: NSColor
        switch job.kind {
        case .voiceIsolation:
            iconKind = .sparkles
            iconColor = .systemRed
        case .audioDucker:
            iconKind = .volume2
            iconColor = .systemOrange
        case .proxyGeneration:
            iconKind = .rocket
            iconColor = .systemCyan
        }
        icon.image = Lucide.template(iconKind, size: 14)
        icon.contentTintColor = job.isCompleted ? .systemGreen : iconColor
        card.addSubview(icon)

        let titleLbl = NSTextField(labelWithString: job.title)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        titleLbl.font = VisionFont.ui(size: 11, weight: .semibold)
        titleLbl.textColor = .white
        titleLbl.lineBreakMode = .byTruncatingTail
        card.addSubview(titleLbl)

        let pctLbl = NSTextField(labelWithString: String(format: "%.0f%%", min(100, max(0, job.progress * 100))))
        pctLbl.translatesAutoresizingMaskIntoConstraints = false
        pctLbl.font = VisionFont.tabular(size: 10.5, weight: .semibold)
        pctLbl.textColor = job.isCompleted ? .systemGreen : NSColor(calibratedWhite: 0.80, alpha: 1.0)
        pctLbl.alignment = .right
        card.addSubview(pctLbl)

        let detailLbl = NSTextField(labelWithString: job.detail)
        detailLbl.translatesAutoresizingMaskIntoConstraints = false
        detailLbl.font = VisionFont.ui(size: 9.5, weight: .regular)
        detailLbl.textColor = job.errorMessage != nil ? .systemOrange : NSColor(calibratedWhite: 0.62, alpha: 1.0)
        detailLbl.lineBreakMode = .byTruncatingMiddle
        card.addSubview(detailLbl)

        let bar = NSProgressIndicator()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0.0
        bar.maxValue = 1.0
        bar.doubleValue = job.progress
        bar.controlSize = .small
        card.addSubview(bar)

        let cancelBtn = FlatButton(title: "✕")
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.isBoxless = true
        cancelBtn.font = VisionFont.ui(size: 10, weight: .bold)
        cancelBtn.toolTip = "Annulla elaborazione"
        cancelBtn.isHidden = job.isCompleted
        cancelBtn.target = self
        cancelBtn.action = #selector(onCancelJobClicked(_:))
        cancelBtn.identifier = NSUserInterfaceItemIdentifier(job.id.uuidString)
        card.addSubview(cancelBtn)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 56),

            icon.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 9),
            icon.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),

            titleLbl.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            titleLbl.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: pctLbl.leadingAnchor, constant: -6),

            pctLbl.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            pctLbl.trailingAnchor.constraint(equalTo: cancelBtn.leadingAnchor, constant: -4),
            pctLbl.widthAnchor.constraint(equalToConstant: 36),

            cancelBtn.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            cancelBtn.widthAnchor.constraint(equalToConstant: 18),
            cancelBtn.heightAnchor.constraint(equalToConstant: 18),

            detailLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
            detailLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 2),
            detailLbl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),

            bar.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            bar.topAnchor.constraint(equalTo: detailLbl.bottomAnchor, constant: 4),
            bar.heightAnchor.constraint(equalToConstant: 6)
        ])

        return card
    }

    @objc private func onCancelJobClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let uuid = UUID(uuidString: raw) else { return }
        BackgroundJobsManager.shared.cancelJob(id: uuid)
    }
}
