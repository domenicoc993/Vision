import AppKit
import Foundation

public final class CloudSettingsDialog: NSWindowController, NSWindowDelegate {
    private static var activeDialog: CloudSettingsDialog?

    private let versionBadgeLabel = NSTextField(labelWithString: "")
    private let urlField = NSTextField()
    private let tokenField = NSSecureTextField()
    private let deviceField = NSTextField()
    private let autoSyncCheckbox = NSButton(checkboxWithTitle: "Sincronizza progetti automaticamente su Cloudflare", target: nil, action: nil)
    private let autoUpdateCheckbox = NSButton(checkboxWithTitle: "Controlla aggiornamenti all'avvio", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private let testBtn = FlatButton(title: "Test Connessione")
    private let checkUpdateBtn = FlatButton(title: "Verifica Aggiornamenti")
    private let syncAllBtn = FlatButton(title: "Sincronizza Tutti")
    private let cancelBtn = FlatButton(title: "Annulla")
    private let saveBtn = FlatButton(title: "Salva")

    public static func show(relativeTo parentWindow: NSWindow? = nil) {
        if let existing = activeDialog, let win = existing.window {
            existing.reloadFields()
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let dialog = CloudSettingsDialog()
        activeDialog = dialog
        dialog.showWindow(nil)
        dialog.window?.center()
        dialog.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "Impostazioni Cloud & Aggiornamenti"
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1.0)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        setupUI()
        reloadFields()
    }

    required init?(coder: NSCoder) { fatalError() }

    public func windowWillClose(_ notification: Notification) {
        CloudSettingsDialog.activeDialog = nil
    }

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.085, alpha: 1.0).cgColor

        // Version & Install Status Card
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 1.0).cgColor
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        root.addSubview(card)

        versionBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        versionBadgeLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        versionBadgeLabel.textColor = NSColor(calibratedWhite: 0.88, alpha: 1.0)
        card.addSubview(versionBadgeLabel)

        func makeLabel(_ text: String) -> NSTextField {
            let l = NSTextField(labelWithString: text)
            l.font = NSFont.systemFont(ofSize: 12, weight: .medium)
            l.textColor = NSColor(calibratedWhite: 0.85, alpha: 1.0)
            l.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(l)
            return l
        }

        let urlLbl = makeLabel("URL Worker:")
        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.placeholderString = CloudConfigStore.defaultWorkerURL
        urlField.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        root.addSubview(urlField)

        let tokenLbl = makeLabel("Token API:")
        tokenField.translatesAutoresizingMaskIntoConstraints = false
        tokenField.placeholderString = "Inserisci token (salvato nel Keychain macOS)"
        tokenField.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        root.addSubview(tokenField)

        let devLbl = makeLabel("Nome questo Mac:")
        deviceField.translatesAutoresizingMaskIntoConstraints = false
        deviceField.placeholderString = "es. Mac Studio Ufficio"
        deviceField.font = NSFont.systemFont(ofSize: 12)
        root.addSubview(deviceField)

        autoSyncCheckbox.translatesAutoresizingMaskIntoConstraints = false
        autoSyncCheckbox.font = NSFont.systemFont(ofSize: 11.5)
        root.addSubview(autoSyncCheckbox)

        autoUpdateCheckbox.translatesAutoresizingMaskIntoConstraints = false
        autoUpdateCheckbox.font = NSFont.systemFont(ofSize: 11.5)
        root.addSubview(autoUpdateCheckbox)

        // Action row
        let actionStack = NSStackView(views: [testBtn, checkUpdateBtn, syncAllBtn])
        actionStack.orientation = .horizontal
        actionStack.spacing = 8
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(actionStack)

        for b in [testBtn, checkUpdateBtn, syncAllBtn, cancelBtn, saveBtn] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        testBtn.target = self
        testBtn.action = #selector(onTestClicked)
        checkUpdateBtn.target = self
        checkUpdateBtn.action = #selector(onCheckUpdatesClicked)
        syncAllBtn.target = self
        syncAllBtn.action = #selector(onSyncAllClicked)
        cancelBtn.target = self
        cancelBtn.action = #selector(onCancelClicked)
        saveBtn.target = self
        saveBtn.action = #selector(onSaveClicked)
        saveBtn.isAccentActive = true
        saveBtn.activeTintColor = .systemCyan

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        statusLabel.textColor = NSColor(calibratedWhite: 0.72, alpha: 1.0)
        root.addSubview(statusLabel)

        root.addSubview(cancelBtn)
        root.addSubview(saveBtn)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),

            versionBadgeLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            versionBadgeLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            versionBadgeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            versionBadgeLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),

            urlLbl.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 18),
            urlLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            urlLbl.widthAnchor.constraint(equalToConstant: 124),

            urlField.centerYAnchor.constraint(equalTo: urlLbl.centerYAnchor),
            urlField.leadingAnchor.constraint(equalTo: urlLbl.trailingAnchor, constant: 10),
            urlField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            tokenLbl.topAnchor.constraint(equalTo: urlLbl.bottomAnchor, constant: 14),
            tokenLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            tokenLbl.widthAnchor.constraint(equalToConstant: 124),

            tokenField.centerYAnchor.constraint(equalTo: tokenLbl.centerYAnchor),
            tokenField.leadingAnchor.constraint(equalTo: tokenLbl.trailingAnchor, constant: 10),
            tokenField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            devLbl.topAnchor.constraint(equalTo: tokenLbl.bottomAnchor, constant: 14),
            devLbl.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            devLbl.widthAnchor.constraint(equalToConstant: 124),

            deviceField.centerYAnchor.constraint(equalTo: devLbl.centerYAnchor),
            deviceField.leadingAnchor.constraint(equalTo: devLbl.trailingAnchor, constant: 10),
            deviceField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            autoSyncCheckbox.topAnchor.constraint(equalTo: devLbl.bottomAnchor, constant: 18),
            autoSyncCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            autoUpdateCheckbox.topAnchor.constraint(equalTo: autoSyncCheckbox.bottomAnchor, constant: 8),
            autoUpdateCheckbox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            actionStack.topAnchor.constraint(equalTo: autoUpdateCheckbox.bottomAnchor, constant: 20),
            actionStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            statusLabel.topAnchor.constraint(equalTo: actionStack.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            cancelBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            cancelBtn.trailingAnchor.constraint(equalTo: saveBtn.leadingAnchor, constant: -8),

            saveBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            saveBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20)
        ])
    }

    private func reloadFields() {
        let up = AppUpdateManager.shared
        let installMode = up.isRunningInstalledApp
            ? "✓ Installata in /Applications (Auto-Update attivo)"
            : "Modalità Sviluppo (non si sovrascrive automaticamente)"
        versionBadgeLabel.stringValue = "Vision \(up.currentVersionString) (build \(up.currentBuildNumber))  •  \(installMode)"

        urlField.stringValue = CloudConfigStore.shared.workerBaseURL
        tokenField.stringValue = CloudConfigStore.shared.apiToken
        deviceField.stringValue = CloudConfigStore.shared.deviceName
        autoSyncCheckbox.state = CloudConfigStore.shared.isCloudSyncEnabled ? .on : .off
        autoUpdateCheckbox.state = CloudConfigStore.shared.autoCheckUpdatesOnLaunch ? .on : .off
        statusLabel.stringValue = CloudConfigStore.shared.isConfigured
            ? "Cloud configurato — token protetto nel Keychain macOS."
            : "Inserisci il Token API per attivare Auto-Update e Cloud Sync."
        statusLabel.textColor = CloudConfigStore.shared.isConfigured ? .systemGreen : .systemOrange
    }

    private func applyFieldsToStore() {
        CloudConfigStore.shared.workerBaseURL = urlField.stringValue
        CloudConfigStore.shared.apiToken = tokenField.stringValue
        CloudConfigStore.shared.deviceName = deviceField.stringValue
        CloudConfigStore.shared.isCloudSyncEnabled = (autoSyncCheckbox.state == .on)
        CloudConfigStore.shared.autoCheckUpdatesOnLaunch = (autoUpdateCheckbox.state == .on)
    }

    @objc private func onTestClicked() {
        applyFieldsToStore()
        statusLabel.stringValue = "Verifica connessione a Cloudflare..."
        statusLabel.textColor = .systemCyan
        testBtn.isEnabled = false
        Task {
            let res = await CloudConfigStore.shared.testConnection()
            await MainActor.run {
                self.testBtn.isEnabled = true
                switch res {
                case .success(let msg):
                    self.statusLabel.stringValue = "✓ \(msg)"
                    self.statusLabel.textColor = .systemGreen
                case .failure(let err):
                    self.statusLabel.stringValue = "✕ \(err.localizedDescription)"
                    self.statusLabel.textColor = .systemRed
                }
            }
        }
    }

    @objc private func onCheckUpdatesClicked() {
        applyFieldsToStore()
        AppUpdateManager.shared.checkForUpdates(interactive: true, relativeTo: window)
    }

    @objc private func onSyncAllClicked() {
        applyFieldsToStore()
        statusLabel.stringValue = "Sincronizzazione progetti in corso..."
        statusLabel.textColor = .systemCyan
        syncAllBtn.isEnabled = false
        Task {
            let stats = await CloudSyncManager.shared.syncAllProjects()
            await MainActor.run {
                self.syncAllBtn.isEnabled = true
                if stats.errors > 0 {
                    self.statusLabel.stringValue = "Sincronizzazione completata con \(stats.errors) errori (inviati: \(stats.uploaded), conflitti: \(stats.conflicts))."
                    self.statusLabel.textColor = .systemOrange
                } else {
                    self.statusLabel.stringValue = "✓ Sincronizzati! Inviati: \(stats.uploaded) • Conflitti: \(stats.conflicts)"
                    self.statusLabel.textColor = stats.conflicts > 0 ? .systemOrange : .systemGreen
                }
            }
        }
    }

    @objc private func onCancelClicked() {
        window?.close()
    }

    @objc private func onSaveClicked() {
        applyFieldsToStore()
        window?.close()
    }
}
