import Foundation
import Security

public final class CloudConfigStore: @unchecked Sendable {
    public static let shared = CloudConfigStore()
    public static let changedNotification = Notification.Name("CloudConfigStore.changed")

    public static let defaultWorkerURL = "https://vision-cloud.domenicoc993.workers.dev"
    public static let keychainService = "com.domenicoc993.Vision.cloud"
    public static let keychainAccount = "apiToken"

    private let urlDefaultsKey = "visionCloudWorkerURL"
    private let deviceDefaultsKey = "visionCloudDeviceName"
    private let syncEnabledDefaultsKey = "visionCloudSyncEnabled"
    private let autoCheckUpdatesDefaultsKey = "visionAutoCheckUpdatesOnLaunch"

    private let lock = NSLock()
    private var cachedToken: String?

    private init() {}

    public var workerBaseURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: urlDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stored.isEmpty ? Self.defaultWorkerURL : stored
        }
        set {
            let cleaned = Self.normalizeBaseURL(newValue)
            UserDefaults.standard.set(cleaned, forKey: urlDefaultsKey)
            notifyChanged()
        }
    }

    public var deviceName: String {
        get {
            let stored = UserDefaults.standard.string(forKey: deviceDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !stored.isEmpty { return stored }
            return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed, forKey: deviceDefaultsKey)
            notifyChanged()
        }
    }

    public var isCloudSyncEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: syncEnabledDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: syncEnabledDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: syncEnabledDefaultsKey)
            notifyChanged()
        }
    }

    public var autoCheckUpdatesOnLaunch: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoCheckUpdatesDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: autoCheckUpdatesDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoCheckUpdatesDefaultsKey)
            notifyChanged()
        }
    }

    public var apiToken: String {
        get {
            lock.lock()
            if let cached = cachedToken {
                lock.unlock()
                return cached
            }
            lock.unlock()

            // Primary storage: chmod 600 file in Application Support (never triggers macOS Keychain prompts on ad-hoc updates!)
            let loaded: String
            if let fileToken = Self.readTokenFromFile() {
                loaded = fileToken
            } else if let legacy = Self.readTokenFromKeychain(), !legacy.isEmpty {
                // One-time migration from legacy Keychain so subsequent updates never prompt again.
                Self.writeTokenToFile(legacy)
                loaded = legacy
            } else {
                loaded = ""
            }
            lock.lock()
            cachedToken = loaded
            lock.unlock()
            return loaded
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                Self.deleteTokenFile()
            } else {
                Self.writeTokenToFile(trimmed)
            }
            lock.lock()
            cachedToken = trimmed
            lock.unlock()
            notifyChanged()
        }
    }

    public var isConfigured: Bool {
        let base = workerBaseURL
        return !base.isEmpty && URL(string: base) != nil && !apiToken.isEmpty
    }

    public func authorizedRequest(path: String, method: String = "GET", timeout: TimeInterval = 30) -> URLRequest? {
        let base = Self.normalizeBaseURL(workerBaseURL)
        guard !base.isEmpty, !apiToken.isEmpty else { return nil }
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard let url = URL(string: base + normalizedPath) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        req.setValue("VisionMacApp/1.0", forHTTPHeaderField: "User-Agent")
        return req
    }

    public func testConnection() async -> Result<String, Error> {
        guard let req = authorizedRequest(path: "/health", method: "GET", timeout: 12) else {
            return .failure(NSError(
                domain: "VisionCloud",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "URL Worker o Token API mancanti."]
            ))
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return .failure(NSError(domain: "VisionCloud", code: -2, userInfo: [NSLocalizedDescriptionKey: "Risposta non HTTP."]))
            }
            if http.statusCode == 401 {
                return .failure(NSError(domain: "VisionCloud", code: 401, userInfo: [NSLocalizedDescriptionKey: "Token API non valido (HTTP 401)."]))
            }
            guard (200...299).contains(http.statusCode) else {
                let body = String(data: data, encoding: .utf8) ?? ""
                return .failure(NSError(domain: "VisionCloud", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Errore HTTP \(http.statusCode): \(body)"]))
            }
            return .success("Connesso a \(workerBaseURL)")
        } catch {
            return .failure(error)
        }
    }

    public func reloadTokenCache() {
        lock.lock()
        cachedToken = nil
        lock.unlock()
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil)
        }
    }

    private static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: - Private Token File (chmod 600 — survives ad-hoc re-signing with zero Keychain prompts)

    private static var tokenFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("Vision/cloud_token", isDirectory: false)
    }

    private static func readTokenFromFile() -> String? {
        let url = tokenFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func writeTokenToFile(_ token: String) {
        let fm = FileManager.default
        let url = tokenFileURL
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        guard let data = token.data(using: .utf8) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func deleteTokenFile() {
        try? FileManager.default.removeItem(at: tokenFileURL)
    }

    // MARK: - Legacy macOS Keychain (read-only one-time migration)

    private static func readTokenFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeTokenToKeychain(_ token: String) {
        guard let data = token.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data
        ]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private static func deleteTokenFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
