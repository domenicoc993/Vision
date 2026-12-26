import AppKit
import CryptoKit
import Foundation

public struct AppUpdateManifest: Codable, Sendable {
    public let version: String
    public let build: Int
    public let filename: String
    public let sha256: String
    public let sizeBytes: Int64
    public let publishedAt: String
    public let notes: String?
}

public final class AppUpdateManager: @unchecked Sendable {
    public static let shared = AppUpdateManager()

    public var onWillRestartForUpdate: (() -> Void)?
    private var isChecking = false

    private init() {}

    public var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    public var currentBuildNumber: Int {
        if let s = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, let n = Int(s) {
            return n
        }
        return 1
    }

    /// True solo quando l'app è eseguita da `/Applications` o `~/Applications` (protegge la cartella di sviluppo).
    public var isRunningInstalledApp: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let userApps = (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        return path.hasSuffix(".app") && (path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/"))
    }

    public var currentBundlePath: String {
        Bundle.main.bundleURL.standardizedFileURL.path
    }

    public func checkForUpdates(interactive: Bool, relativeTo window: NSWindow? = nil) {
        guard !isChecking else { return }
        guard CloudConfigStore.shared.isConfigured else {
            if interactive {
                DispatchQueue.main.async { [weak self] in
                    self?.presentInfoAlert(
                        title: "Cloud non configurato",
                        message: "Configura l'URL Worker Cloudflare e il Token API in Vision → Impostazioni Cloud & Sync per verificare gli aggiornamenti.",
                        relativeTo: window
                    )
                }
            }
            return
        }

        isChecking = true
        Task.detached(priority: .utility) { [weak self] in
            defer {
                Task { @MainActor in self?.isChecking = false }
            }
            guard let self = self else { return }

            guard let req = CloudConfigStore.shared.authorizedRequest(path: "/updates/latest.json", method: "GET", timeout: 15) else {
                return
            }

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { return }
                if http.statusCode == 404 {
                    if interactive {
                        await self.presentInfoAlertAsync(
                            title: "Nessuna release pubblicata",
                            message: "Non è ancora stato caricato alcun aggiornamento su Cloudflare R2.\nVersione attuale: \(self.currentVersionString) (build \(self.currentBuildNumber)).",
                            relativeTo: window
                        )
                    }
                    return
                }
                guard (200...299).contains(http.statusCode) else {
                    if interactive {
                        await self.presentInfoAlertAsync(
                            title: "Errore verifica aggiornamenti",
                            message: "Il server ha risposto con HTTP \(http.statusCode).",
                            relativeTo: window
                        )
                    }
                    return
                }

                let manifest = try JSONDecoder().decode(AppUpdateManifest.self, from: data)
                if manifest.build <= self.currentBuildNumber {
                    if interactive {
                        await self.presentInfoAlertAsync(
                            title: "Vision è aggiornato",
                            message: "Stai già usando la versione più recente: \(self.currentVersionString) (build \(self.currentBuildNumber)).",
                            relativeTo: window
                        )
                    }
                    return
                }

                // New build available!
                if self.isRunningInstalledApp {
                    let extractedAppURL = try await self.downloadAndPrepareUpdate(manifest: manifest)
                    await self.promptRestartToApply(manifest: manifest, stagedAppURL: extractedAppURL, targetAppPath: self.currentBundlePath, relativeTo: window)
                } else {
                    // Running dev build in Desktop/Sviluppo/Vision — NEVER self-overwrite
                    if interactive {
                        await self.promptDevBuildUpdate(manifest: manifest, relativeTo: window)
                    } else {
                        DebugLogger.shared.log(
                            "Nuova build disponibile su R2 (\(manifest.version) build \(manifest.build)) — eseguendo build di sviluppo, nessun auto-update.",
                            level: .info
                        )
                    }
                }
            } catch {
                if interactive {
                    await self.presentInfoAlertAsync(
                        title: "Errore aggiornamento",
                        message: error.localizedDescription,
                        relativeTo: window
                    )
                }
            }
        }
    }

    private func downloadAndPrepareUpdate(manifest: AppUpdateManifest) async throws -> URL {
        guard let req = CloudConfigStore.shared.authorizedRequest(
            path: "/updates/download/\(manifest.filename)",
            method: "GET",
            timeout: 300
        ) else {
            throw NSError(domain: "VisionUpdate", code: -1, userInfo: [NSLocalizedDescriptionKey: "Impossibile creare la richiesta di download."])
        }

        let fm = FileManager.default
        let cachesRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("com.domenicoc993.Vision/Updates", isDirectory: true)
        try? fm.removeItem(at: cachesRoot)
        try fm.createDirectory(at: cachesRoot, withIntermediateDirectories: true)

        let (tempDownloadURL, resp) = try await URLSession.shared.download(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "VisionUpdate", code: -2, userInfo: [NSLocalizedDescriptionKey: "Download aggiornamento fallito."])
        }

        let archiveURL = cachesRoot.appendingPathComponent(manifest.filename)
        try fm.moveItem(at: tempDownloadURL, to: archiveURL)

        // Verify SHA-256 streaming in chunks
        let computedHash = try Self.sha256File(at: archiveURL)
        guard computedHash.lowercased() == manifest.sha256.lowercased() else {
            try? fm.removeItem(at: archiveURL)
            throw NSError(
                domain: "VisionUpdate",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Verifica SHA-256 fallita.\nAtteso: \(manifest.sha256)\nOttenuto: \(computedHash)"]
            )
        }

        let stagingDir = cachesRoot.appendingPathComponent("staging", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let appURL = stagingDir.appendingPathComponent("Vision.app", isDirectory: true)

        if manifest.filename.lowercased().hasSuffix(".dmg") {
            let mntDir = cachesRoot.appendingPathComponent("mnt", isDirectory: true)
            try fm.createDirectory(at: mntDir, withIntermediateDirectories: true)

            let mountProc = Process()
            mountProc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            mountProc.arguments = ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mntDir.path, archiveURL.path]
            try mountProc.run()
            mountProc.waitUntilExit()
            guard mountProc.terminationStatus == 0 else {
                throw NSError(domain: "VisionUpdate", code: -4, userInfo: [NSLocalizedDescriptionKey: "Montaggio del pacchetto DMG fallito."])
            }
            defer {
                let detachProc = Process()
                detachProc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detachProc.arguments = ["detach", mntDir.path, "-force"]
                try? detachProc.run()
                detachProc.waitUntilExit()
            }

            let sourceAppURL = mntDir.appendingPathComponent("Vision.app", isDirectory: true)
            guard fm.fileExists(atPath: sourceAppURL.path) else {
                throw NSError(domain: "VisionUpdate", code: -5, userInfo: [NSLocalizedDescriptionKey: "Il DMG scaricato non contiene Vision.app."])
            }

            let copyProc = Process()
            copyProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            copyProc.arguments = [sourceAppURL.path, appURL.path]
            try copyProc.run()
            copyProc.waitUntilExit()
            guard copyProc.terminationStatus == 0 else {
                throw NSError(domain: "VisionUpdate", code: -6, userInfo: [NSLocalizedDescriptionKey: "Copia di Vision.app dal DMG fallita."])
            }
        } else {
            // Legacy .zip fallback
            let unzipProc = Process()
            unzipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzipProc.arguments = ["-xk", archiveURL.path, stagingDir.path]
            try unzipProc.run()
            unzipProc.waitUntilExit()
            guard unzipProc.terminationStatus == 0 else {
                throw NSError(domain: "VisionUpdate", code: -4, userInfo: [NSLocalizedDescriptionKey: "Decompressione dell'aggiornamento fallita."])
            }
        }

        let binaryURL = appURL.appendingPathComponent("Contents/MacOS/Vision")
        guard fm.fileExists(atPath: binaryURL.path) else {
            throw NSError(domain: "VisionUpdate", code: -5, userInfo: [NSLocalizedDescriptionKey: "Il pacchetto scaricato non contiene un Vision.app valido."])
        }

        return appURL
    }

    @MainActor
    private func promptRestartToApply(manifest: AppUpdateManifest, stagedAppURL: URL, targetAppPath: String, relativeTo window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Aggiornamento Vision pronto"
        var info = "È disponibile la versione \(manifest.version) (build \(manifest.build)).\nVersione attuale: \(currentVersionString) (build \(currentBuildNumber))."
        if let notes = manifest.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            info += "\n\nNovità:\n\(notes)"
        }
        info += "\n\nL'aggiornamento è già stato scaricato e verificato (SHA-256). Vuoi riavviare ora per installarlo?"
        alert.informativeText = info
        alert.addButton(withTitle: "Riavvia e aggiorna")
        alert.addButton(withTitle: "Più tardi")

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            self?.launchSwapHelperAndTerminate(stagedAppURL: stagedAppURL, targetAppPath: targetAppPath)
        }

        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    @MainActor
    private func promptDevBuildUpdate(manifest: AppUpdateManifest, relativeTo window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Nuova versione disponibile (Modalità Sviluppo)"
        var info = "Su Cloudflare R2 è disponibile Vision \(manifest.version) (build \(manifest.build)).\n\nStai eseguendo la build dalla cartella di sviluppo, quindi non verrà sovrascritta automaticamente."
        if let notes = manifest.notes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            info += "\n\nNovità:\n\(notes)"
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Aggiorna /Applications/Vision.app")
        alert.addButton(withTitle: "Chiudi")

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self = self else { return }
            Task.detached(priority: .userInitiated) {
                do {
                    let staged = try await self.downloadAndPrepareUpdate(manifest: manifest)
                    let target = "/Applications/Vision.app"
                    let fm = FileManager.default
                    let bak = "/Applications/Vision.app.bak"
                    try? fm.removeItem(atPath: bak)
                    if fm.fileExists(atPath: target) {
                        try fm.moveItem(atPath: target, toPath: bak)
                    }
                    do {
                        try fm.moveItem(atPath: staged.path, toPath: target)
                        try? fm.removeItem(atPath: bak)
                    } catch {
                        if fm.fileExists(atPath: bak) {
                            try? fm.moveItem(atPath: bak, toPath: target)
                        }
                        throw error
                    }
                    await self.presentInfoAlertAsync(
                        title: "Installazione completata",
                        message: "/Applications/Vision.app è stato aggiornato alla versione \(manifest.version) (build \(manifest.build)).",
                        relativeTo: window
                    )
                } catch {
                    await self.presentInfoAlertAsync(
                        title: "Errore aggiornamento",
                        message: error.localizedDescription,
                        relativeTo: window
                    )
                }
            }
        }

        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: handleChoice)
        } else {
            handleChoice(alert.runModal())
        }
    }

    @MainActor
    private func launchSwapHelperAndTerminate(stagedAppURL: URL, targetAppPath: String) {
        onWillRestartForUpdate?()

        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = URL(fileURLWithPath: "/tmp/vision_update_\(pid).sh")
        let escapedTarget = targetAppPath.replacingOccurrences(of: "'", with: "'\\''")
        let escapedStaged = stagedAppURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        #!/bin/sh
        PID=\(pid)
        TARGET='\(escapedTarget)'
        STAGED='\(escapedStaged)'
        BACKUP="${TARGET}.bak"

        # Attendi chiusura processo Vision (max ~20s)
        i=0
        while kill -0 "$PID" 2>/dev/null && [ $i -lt 40 ]; do
          sleep 0.5
          i=$((i+1))
        done

        xattr -dr com.apple.quarantine "$STAGED" 2>/dev/null || true
        rm -rf "$BACKUP" 2>/dev/null || true

        if [ -e "$TARGET" ]; then
          if ! mv "$TARGET" "$BACKUP"; then
            open "$TARGET" 2>/dev/null || true
            rm -f "$0"
            exit 1
          fi
        fi

        if mv "$STAGED" "$TARGET"; then
          rm -rf "$BACKUP" 2>/dev/null || true
        else
          [ -e "$BACKUP" ] && mv "$BACKUP" "$TARGET" 2>/dev/null || true
        fi

        open "$TARGET" 2>/dev/null || true
        rm -f "$0"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.arguments = [scriptURL.path]
            try proc.run()
            NSApp.terminate(nil)
        } catch {
            presentInfoAlert(
                title: "Impossibile avviare l'updater",
                message: error.localizedDescription,
                relativeTo: nil
            )
        }
    }

    private static func sha256File(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1024 * 1024)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private func presentInfoAlert(title: String, message: String, relativeTo window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let win = window {
            alert.beginSheetModal(for: win, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    private func presentInfoAlertAsync(title: String, message: String, relativeTo window: NSWindow?) async {
        await MainActor.run {
            self.presentInfoAlert(title: title, message: message, relativeTo: window)
        }
    }
}
