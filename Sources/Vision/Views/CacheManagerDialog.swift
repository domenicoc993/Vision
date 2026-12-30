import AppKit

/// Modal dialog showing per-project and global cache usage across Vision engines with selective clearing.
public final class CacheManagerDialog: NSWindowController, NSWindowDelegate {
    private static var activeDialogs: [ObjectIdentifier: CacheManagerDialog] = [:]

    private let mediaItemsProvider: () -> [MediaItem]
    private let onRemoveProjectProxies: (() -> Void)?
    private let onAuditTimelineRequested: (() -> Void)?

    private let viDetailLabel = NSTextField(labelWithString: "Calcolo...")
    private let duckerDetailLabel = NSTextField(labelWithString: "Calcolo...")
    private let proxyDetailLabel = NSTextField(labelWithString: "Calcolo...")
    private let stabDetailLabel = NSTextField(labelWithString: "Calcolo...")
    private let thumbDetailLabel = NSTextField(labelWithString: "Calcolo...")
    private let summaryLabel = NSTextField(labelWithString: "")

    public init(
        mediaItemsProvider: @escaping () -> [MediaItem],
        onRemoveProjectProxies: (() -> Void)? = nil,
        onAuditTimelineRequested: (() -> Void)? = nil
    ) {
        self.mediaItemsProvider = mediaItemsProvider
        self.onRemoveProjectProxies = onRemoveProjectProxies
        self.onAuditTimelineRequested = onAuditTimelineRequested

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Gestione Cache Progetto"
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(calibratedWhite: 0.056, alpha: 1.0)
        win.center()

        super.init(window: win)
        win.delegate = self
        setupUI()
        refreshStats()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func showModal(relativeTo parent: NSWindow?) {
        CacheManagerDialog.activeDialogs[ObjectIdentifier(self)] = self
        if let parent = parent {
            window?.center()
            let pf = parent.frame
            if let w = window {
                w.setFrameOrigin(NSPoint(x: pf.midX - w.frame.width / 2, y: pf.midY - w.frame.height / 2))
            }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        CacheManagerDialog.activeDialogs.removeValue(forKey: ObjectIdentifier(self))
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.056, alpha: 1.0).cgColor

        let title = NSTextField(labelWithString: "Stato Cache & Risorse")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = VisionFont.ui(size: 14, weight: .bold)
        title.textColor = .white
        root.addSubview(title)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = VisionFont.ui(size: 10.5, weight: .medium)
        summaryLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        root.addSubview(summaryLabel)

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        root.addSubview(stack)

        let cards: [NSView] = [
            makeRow(
                icon: .sparkles,
                title: "Isolamento Vocale AI (.caf)",
                detailLabel: viDetailLabel,
                buttons: [
                    ("Svuota Progetto", #selector(onClearVIProject)),
                    ("Svuota Tutto", #selector(onClearVIAll))
                ]
            ),
            makeRow(
                icon: .volume2,
                title: "Auto-Ducker Envelopes",
                detailLabel: duckerDetailLabel,
                buttons: [("Svuota", #selector(onClearDucker))]
            ),
            makeRow(
                icon: .rocket,
                title: "Proxy Video (Progetto)",
                detailLabel: proxyDetailLabel,
                buttons: [("Rimuovi Proxy", #selector(onClearProxies))]
            ),
            makeRow(
                icon: .move3d,
                title: "Stabilizzazione Video",
                detailLabel: stabDetailLabel,
                buttons: [("Svuota", #selector(onClearStab))]
            ),
            makeRow(
                icon: .layoutGrid,
                title: "Miniature & Anteprime",
                detailLabel: thumbDetailLabel,
                buttons: [("Svuota", #selector(onClearThumbs))]
            )
        ]

        for c in cards {
            stack.addArrangedSubview(c)
            c.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let auditBtn = FlatButton(title: "Verifica Cache Timeline Attuale")
        auditBtn.translatesAutoresizingMaskIntoConstraints = false
        auditBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        auditBtn.isAccentActive = true
        auditBtn.target = self
        auditBtn.action = #selector(onAuditClicked)
        root.addSubview(auditBtn)

        let clearAllBtn = FlatButton(title: "Svuota Tutta la Cache")
        clearAllBtn.translatesAutoresizingMaskIntoConstraints = false
        clearAllBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        clearAllBtn.activeTintColor = .systemRed
        clearAllBtn.target = self
        clearAllBtn.action = #selector(onClearAllClicked)
        root.addSubview(clearAllBtn)

        let closeBtn = FlatButton(title: "Chiudi")
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.font = VisionFont.ui(size: 11, weight: .semibold)
        closeBtn.target = self
        closeBtn.action = #selector(onCloseClicked)
        root.addSubview(closeBtn)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),

            summaryLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            summaryLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            stack.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            auditBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            auditBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            auditBtn.heightAnchor.constraint(equalToConstant: 26),

            clearAllBtn.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -8),
            clearAllBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            clearAllBtn.heightAnchor.constraint(equalToConstant: 26),

            closeBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            closeBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            closeBtn.heightAnchor.constraint(equalToConstant: 26),
            closeBtn.widthAnchor.constraint(equalToConstant: 72)
        ])
    }

    private func makeRow(
        icon: LucideIcon,
        title: String,
        detailLabel: NSTextField,
        buttons: [(String, Selector)]
    ) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.082, alpha: 1.0).cgColor
        card.layer?.borderColor = NSColor(calibratedWhite: 0.148, alpha: 1.0).cgColor
        card.layer?.borderWidth = 1.0
        card.layer?.cornerRadius = 6

        let iv = NSImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.image = Lucide.template(icon, size: 15)
        iv.contentTintColor = .systemCyan
        card.addSubview(iv)

        let tLbl = NSTextField(labelWithString: title)
        tLbl.translatesAutoresizingMaskIntoConstraints = false
        tLbl.font = VisionFont.ui(size: 11, weight: .semibold)
        tLbl.textColor = .white
        card.addSubview(tLbl)

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = VisionFont.tabular(size: 9.5, weight: .regular)
        detailLabel.textColor = NSColor(calibratedWhite: 0.62, alpha: 1.0)
        card.addSubview(detailLabel)

        let btnStack = NSStackView()
        btnStack.translatesAutoresizingMaskIntoConstraints = false
        btnStack.orientation = .horizontal
        btnStack.spacing = 6
        for (lbl, sel) in buttons {
            let b = FlatButton(title: lbl)
            b.font = VisionFont.ui(size: 10, weight: .semibold)
            b.target = self
            b.action = sel
            b.heightAnchor.constraint(equalToConstant: 22).isActive = true
            btnStack.addArrangedSubview(b)
        }
        card.addSubview(btnStack)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 48),

            iv.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            iv.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 18),
            iv.heightAnchor.constraint(equalToConstant: 18),

            tLbl.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 8),
            tLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            tLbl.trailingAnchor.constraint(lessThanOrEqualTo: btnStack.leadingAnchor, constant: -8),

            detailLabel.leadingAnchor.constraint(equalTo: tLbl.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: tLbl.bottomAnchor, constant: 2),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: btnStack.leadingAnchor, constant: -8),

            btnStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            btnStack.centerYAnchor.constraint(equalTo: card.centerYAnchor)
        ])

        return card
    }

    private func projectMediaURLs() -> Set<URL> {
        Set(mediaItemsProvider().map { $0.url })
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.0f KB", max(0.0, Double(bytes) / 1024.0))
    }

    private func refreshStats() {
        let urls = projectMediaURLs()
        let items = mediaItemsProvider()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let vi = VoiceIsolationEngine.shared.cacheStats(forProjectMediaURLs: urls)
            let duckBytes = AudioDuckerEngine.shared.diskCacheSizeBytes()
            var proxyBytes: Int64 = 0
            var proxyCount = 0
            for item in items {
                if let p = item.proxyURL, FileManager.default.fileExists(atPath: p.path) {
                    proxyCount += 1
                    proxyBytes += MediaItem.measureFileSizeBytes(at: p) ?? 0
                }
            }
            let stabSnap = VideoStabilizationEngine.shared.diagnosticSnapshot(includeDiskSize: true)
            let stabBytes = Int64((stabSnap.cacheSizeMB ?? 0.0) * 1024.0 * 1024.0)
            let thumbBytes = ThumbnailCache.shared.diskCacheSizeBytes()
            let totalBytes = vi.totalBytes + duckBytes + proxyBytes + stabBytes + thumbBytes

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.viDetailLabel.stringValue = "Progetto: \(Self.formatBytes(vi.projectBytes)) (\(vi.projectCount) file)  •  Totale: \(Self.formatBytes(vi.totalBytes)) (\(vi.totalCount) file)"
                self.duckerDetailLabel.stringValue = "Envelope salvati: \(Self.formatBytes(duckBytes))"
                self.proxyDetailLabel.stringValue = "\(proxyCount) proxy collegati  •  \(Self.formatBytes(proxyBytes))"
                self.stabDetailLabel.stringValue = "Cache traiettorie: \(Self.formatBytes(stabBytes))"
                self.thumbDetailLabel.stringValue = "Cache disco: \(Self.formatBytes(thumbBytes))"
                self.summaryLabel.stringValue = "Spazio totale gestito: \(Self.formatBytes(totalBytes)) — \(EditorProject.shared.projectName)"
            }
        }
    }

    @objc private func onClearVIProject() {
        VoiceIsolationEngine.shared.clearCache(forProjectMediaURLs: projectMediaURLs())
        refreshStats()
    }

    @objc private func onClearVIAll() {
        VoiceIsolationEngine.shared.clearCache()
        refreshStats()
    }

    @objc private func onClearDucker() {
        AudioDuckerEngine.shared.clearCache()
        refreshStats()
    }

    @objc private func onClearProxies() {
        onRemoveProjectProxies?()
        refreshStats()
    }

    @objc private func onClearStab() {
        VideoStabilizationEngine.shared.clearCache()
        refreshStats()
    }

    @objc private func onClearThumbs() {
        ThumbnailCache.shared.clearDiskCache()
        refreshStats()
    }

    @objc private func onClearAllClicked() {
        VoiceIsolationEngine.shared.clearCache()
        AudioDuckerEngine.shared.clearCache()
        VideoStabilizationEngine.shared.clearCache()
        ThumbnailCache.shared.clearDiskCache()
        onRemoveProjectProxies?()
        refreshStats()
    }

    @objc private func onAuditClicked() {
        onAuditTimelineRequested?()
        BackgroundJobsPanel.shared.showPanel(relativeTo: window, force: true)
    }

    @objc private func onCloseClicked() {
        window?.close()
    }
}
