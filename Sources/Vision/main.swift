import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    private var startupProjectManagerWC: ProjectManagerWindowController?
    private var menuBindingsByAction: [(item: NSMenuItem, action: VisionCommandAction)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        VisionFont.registerBundledFonts()
        _ = CloudSyncManager.shared
        AppUpdateManager.shared.onWillRestartForUpdate = { [weak self] in
            if let editor = self?.window?.contentViewController as? MainEditorViewController {
                editor.saveCurrentStateImmediately()
            }
        }
        setupMainMenu()
        showStartupProjectManager()

        if CloudConfigStore.shared.isConfigured && CloudConfigStore.shared.autoCheckUpdatesOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                AppUpdateManager.shared.checkForUpdates(interactive: false, relativeTo: self?.window ?? self?.startupProjectManagerWC?.window)
            }
        }
    }

    private func showStartupProjectManager() {
        let pm = ProjectManagerWindowController()
        pm.onOpenProject = { [weak self] doc in
            self?.openEditor(with: doc)
        }
        pm.onCreateNewProject = { [weak self] name in
            let newProj = EditorProject()
            newProj.projectName = name
            let blankDoc = ProjectDocumentData(project: newProj, mediaItems: [])
            ProjectDatabase.shared.saveProjectImmediately(project: newProj, mediaItems: [])
            self?.openEditor(with: blankDoc)
        }
        pm.onCloseWithoutProject = { [weak self] in
            if self?.window == nil {
                NSApp.terminate(nil)
            }
        }
        self.startupProjectManagerWC = pm
        pm.showModal(relativeTo: nil)
    }

    private func openEditor(with doc: ProjectDocumentData) {
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let win: NSWindow
        if let existingWin = self.window, let editorVC = existingWin.contentViewController as? MainEditorViewController {
            win = existingWin
            editorVC.switchToOpenedProject(doc, historyTitle: "Progetto Aperto")
        } else {
            win = NSWindow(
                contentRect: visibleFrame,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.minSize = NSSize(width: min(950, visibleFrame.width), height: min(600, visibleFrame.height))
            win.title = "Vision"
            win.isReleasedWhenClosed = false
            win.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]

            let editorVC = MainEditorViewController(initialDocument: doc)
            win.contentViewController = editorVC
            self.window = win

            // Apri a finestra massimizzata ("pieno schermo" senza entrare in Space fullscreen)
            win.setFrame(visibleFrame, display: true)
        }

        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        startupProjectManagerWC = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let win = window {
            win.makeKeyAndOrderFront(nil)
            win.orderFrontRegardless()
        } else if let pm = startupProjectManagerWC {
            pm.showModal(relativeTo: nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.saveCurrentStateImmediately()
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let projURL = urls.first(where: {
            let ext = $0.pathExtension.lowercased()
            return ext == ProjectDatabase.projectArchiveExtension || ext == "vbak"
        }) else { return }

        ProjectTransferCoordinator.importProjectFile(at: projURL, relativeTo: window ?? startupProjectManagerWC?.window) { [weak self] result in
            guard let self = self else { return }
            self.startupProjectManagerWC?.window?.orderOut(nil)
            self.startupProjectManagerWC = nil
            self.openEditor(with: result.document)
        }
    }

    @objc func menuOpenCloudSettings() {
        CloudSettingsDialog.show(relativeTo: window ?? startupProjectManagerWC?.window)
    }

    @objc func menuCheckForUpdates() {
        AppUpdateManager.shared.checkForUpdates(interactive: true, relativeTo: window ?? startupProjectManagerWC?.window)
    }

    @objc func menuOpenProjectManager() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.openProjectManager()
        } else {
            startupProjectManagerWC?.showModal(relativeTo: nil)
        }
    }

    @objc func menuImportProject() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.importProjectArchiveFromPanel()
        } else {
            startupProjectManagerWC?.onImportProjectClicked()
        }
    }

    @objc func menuExportProject() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.exportCurrentProjectArchive()
        } else {
            startupProjectManagerWC?.exportSelectedProject()
        }
    }

    @objc func menuExportVideo() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.exportActiveTimelineToVideo()
        }
    }

    @objc func menuExportFCPXML() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.exportActiveTimelineToFCPXML()
        }
    }

    @objc func menuSaveProject() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.saveProjectWithFeedback()
        }
    }

    @objc func menuUndo() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.performUndo()
        }
    }

    @objc func menuRedo() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.performRedo()
        }
    }

    @objc func menuToggleHistory() {
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.toggleHistoryPopover()
        }
    }

    @objc func menuCut() {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
            return
        }
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.performCut()
        }
    }

    @objc func menuCopy() {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            return
        }
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.performCopy()
        }
    }

    @objc func menuPaste() {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            return
        }
        if let editor = window?.contentViewController as? MainEditorViewController {
            editor.performPaste()
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Informazioni su Vision", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Impostazioni Cloud & Sync...", action: #selector(menuOpenCloudSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Verifica aggiornamenti...", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Nascondi Vision", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: "Nascondi altre", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(withTitle: "Mostra tutte", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Esci da Vision", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // File Menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        let pmItem = fileMenu.addItem(withTitle: "Project Manager...", action: #selector(menuOpenProjectManager), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Importa Progetto (.visionproj)...", action: #selector(menuImportProject), keyEquivalent: "")
        let saveItem = fileMenu.addItem(withTitle: "Salva Progetto", action: #selector(menuSaveProject), keyEquivalent: "s")
        fileMenu.addItem(NSMenuItem.separator())
        let exportProjectItem = NSMenuItem(title: "Esporta Progetto (.visionproj)...", action: #selector(menuExportProject), keyEquivalent: "E")
        exportProjectItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(exportProjectItem)
        let exportVideoItem = NSMenuItem(title: "Esporta Video (.mp4 / .mov / ProRes)...", action: #selector(menuExportVideo), keyEquivalent: "e")
        exportVideoItem.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(exportVideoItem)
        let exportFCPXMLItem = fileMenu.addItem(withTitle: "Esporta Final Cut XML (.fcpxmld)...", action: #selector(menuExportFCPXML), keyEquivalent: "e")
        fileMenu.addItem(NSMenuItem.separator())
        fileMenu.addItem(withTitle: "Chiudi Finestra", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu

        // Edit Menu
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Modifica")
        let undoItem = editMenu.addItem(withTitle: "Annulla", action: #selector(menuUndo), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Ripeti", action: #selector(menuRedo), keyEquivalent: "Z")
        editMenu.addItem(redoItem)
        editMenu.addItem(withTitle: "Cronologia Azioni...", action: #selector(menuToggleHistory), keyEquivalent: "y")
        editMenu.addItem(NSMenuItem.separator())
        let cutItem = editMenu.addItem(withTitle: "Taglia", action: #selector(menuCut), keyEquivalent: "x")
        let copyItem = editMenu.addItem(withTitle: "Copia", action: #selector(menuCopy), keyEquivalent: "c")
        let pasteItem = editMenu.addItem(withTitle: "Incolla", action: #selector(menuPaste), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Elimina", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenuItem.submenu = editMenu

        menuBindingsByAction = [
            (pmItem, .openProjectManager),
            (saveItem, .saveProject),
            (exportProjectItem, .exportVisionProj),
            (exportVideoItem, .exportVideo),
            (exportFCPXMLItem, .exportFCPXML),
            (undoItem, .undo),
            (redoItem, .redo),
            (cutItem, .cut),
            (copyItem, .copy),
            (pasteItem, .paste)
        ]
        syncMenuKeyEquivalents()
        NotificationCenter.default.addObserver(
            forName: KeyboardShortcutManager.shortcutsChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncMenuKeyEquivalents()
        }

        // Window Menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Finestra")
        windowMenu.addItem(withTitle: "Contrai", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Ridimensiona", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(NSMenuItem.separator())
        windowMenu.addItem(withTitle: "Porta tutto in primo piano", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func syncMenuKeyEquivalents() {
        let bindings = KeyboardShortcutManager.shared.bindings
        for pair in menuBindingsByAction {
            if let b = bindings.first(where: { $0.action == pair.action && !$0.primaryKeyIds.isEmpty }),
               let keyId = b.primaryKeyIds.first,
               b.modifiers.contains(.command),
               let keyChar = menuKeyEquivalentChar(for: keyId) {
                pair.item.keyEquivalent = keyChar
                pair.item.keyEquivalentModifierMask = b.modifiers
            } else {
                pair.item.keyEquivalent = ""
                pair.item.keyEquivalentModifierMask = []
            }
        }
    }

    private func menuKeyEquivalentChar(for keyId: String) -> String? {
        guard keyId.hasPrefix("key-") else { return nil }
        let suffix = String(keyId.dropFirst(4))
        if suffix.count == 1 {
            return suffix
        }
        return nil
    }
}

var strongDelegate: AppDelegate? = AppDelegate()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = strongDelegate
withExtendedLifetime(strongDelegate) {
    app.run()
}
