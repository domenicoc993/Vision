import CryptoKit
import Foundation

public struct CloudProjectSummary: Codable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let created_at: Double
    public let updated_at: Double
    public let revision: Int
    public let content_hash: String
    public let fps: Double
    public let width: Int
    public let height: Int
    public let timelines_count: Int
    public let media_count: Int
    public let selections_count: Int
    public let compressed_bytes: Int
    public let last_device: String

    public var updatedDate: Date { Date(timeIntervalSince1970: updated_at) }
    public var createdDate: Date { Date(timeIntervalSince1970: created_at) }

    public func toProjectRecord() -> ProjectRecord {
        ProjectRecord(
            id: id,
            name: name,
            createdAt: createdDate,
            updatedAt: updatedDate,
            fps: fps,
            width: width,
            height: height,
            timelinesCount: timelines_count,
            mediaCount: media_count,
            selectionsCount: selections_count
        )
    }
}

public enum CloudSyncState: Equatable, Sendable {
    case synced
    case localChanges
    case localOnly
    case cloudOnly
    case remoteNewer(remoteRev: Int)
    case conflict(remoteRev: Int, remoteDevice: String)
    case syncing

    public var displayText: String {
        switch self {
        case .synced: return "Sincronizzato"
        case .localChanges: return "Da inviare"
        case .localOnly: return "Solo locale"
        case .cloudOnly: return "Da scaricare"
        case .remoteNewer: return "Agg. su Cloud"
        case .conflict: return "Conflitto"
        case .syncing: return "Sincronizzo..."
        }
    }
}

public struct CloudConflictInfo: Sendable {
    public let projectId: UUID
    public let projectName: String
    public let localRevision: Int
    public let remoteRevision: Int
    public let remoteDevice: String
    public let remoteUpdatedAt: Date
}

public enum CloudSyncError: LocalizedError {
    case notConfigured
    case projectNotFoundLocally
    case compressionFailed
    case httpError(Int, String)
    case conflict(CloudConflictInfo)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Cloudflare non configurato."
        case .projectNotFoundLocally: return "Progetto non trovato nel database locale."
        case .compressionFailed: return "Compressione/decompressione progetto fallita."
        case .httpError(let code, let msg): return "Errore Cloud (HTTP \(code)): \(msg)"
        case .conflict(let info): return "Conflitto su '\(info.projectName)': revisione remota \(info.remoteRevision) da \(info.remoteDevice)."
        }
    }
}

public final class CloudSyncManager: @unchecked Sendable {
    public static let shared = CloudSyncManager()
    public static let syncStatusChangedNotification = Notification.Name("CloudSyncManager.syncStatusChanged")
    public static let conflictDetectedNotification = Notification.Name("CloudSyncManager.conflictDetected")

    private let stateLock = NSLock()
    private var remoteIndex: [UUID: CloudProjectSummary] = [:]
    private var syncingIds: Set<UUID> = []
    private var pendingUploadTimers: [UUID: DispatchWorkItem] = [:]
    private var lastGlobalSyncDate: Date? = nil
    private let uploadDebounceSeconds: TimeInterval = 4.0

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSNotification.Name("ProjectSavedLocallyForSync"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let pid = note.userInfo?["projectId"] as? UUID else { return }
            self.scheduleUpload(for: pid)
        }
    }

    public var remoteIndexById: [UUID: CloudProjectSummary] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return remoteIndex
    }

    public var lastSyncDate: Date? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastGlobalSyncDate
    }

    public func isSyncing(projectId: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return syncingIds.contains(projectId)
    }

    // MARK: - Canonical Cloud Serialization (Strips Per-Machine Proxy Paths)

    public static func canonicalCloudPayload(for document: ProjectDocumentData) throws -> (compressed: Data, hash: String) {
        var cloudDoc = document
        cloudDoc.isProxyPlaybackEnabled = false
        cloudDoc.proxyOutputFolderPath = nil
        for i in 0..<cloudDoc.mediaItems.count {
            cloudDoc.mediaItems[i].proxyURLPath = nil
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(cloudDoc)
        let hash = SHA256.hash(data: jsonData).map { String(format: "%02x", $0) }.joined()
        guard let compressed = try? (jsonData as NSData).compressed(using: .zlib) as Data else {
            throw CloudSyncError.compressionFailed
        }
        return (compressed, hash)
    }

    public static func computeLocalCanonicalHash(for projectId: UUID) -> String? {
        guard let doc = ProjectDatabase.shared.loadProjectDocument(id: projectId) else { return nil }
        return try? canonicalCloudPayload(for: doc).hash
    }

    // MARK: - Sync State Calculation

    public func syncState(forProjectId id: UUID, hasLocal: Bool) -> CloudSyncState {
        if isSyncing(projectId: id) {
            return .syncing
        }
        let remote = remoteIndexById[id]
        let meta = ProjectDatabase.shared.getCloudMeta(for: id)

        guard hasLocal else {
            return remote != nil ? .cloudOnly : .localOnly
        }
        guard let remote = remote else {
            return .localOnly
        }

        let localRev = meta?.remoteRevision ?? 0
        let localHash = Self.computeLocalCanonicalHash(for: id)
        let localDirty: Bool
        if let meta = meta, !meta.syncedHash.isEmpty, let lh = localHash {
            localDirty = (lh != meta.syncedHash)
        } else if let lh = localHash {
            localDirty = (lh != remote.content_hash)
        } else {
            localDirty = false
        }

        if localRev == remote.revision {
            return localDirty ? .localChanges : .synced
        } else if remote.revision > localRev {
            if let lh = localHash, lh == remote.content_hash {
                // Already identical content
                ProjectDatabase.shared.saveCloudMeta(ProjectCloudMeta(
                    projectId: id,
                    remoteRevision: remote.revision,
                    syncedHash: remote.content_hash,
                    lastSyncedAt: Date(),
                    lastDevice: remote.last_device
                ))
                return .synced
            }
            if localDirty && localRev > 0 {
                return .conflict(remoteRev: remote.revision, remoteDevice: remote.last_device)
            }
            return .remoteNewer(remoteRev: remote.revision)
        } else {
            return .localChanges
        }
    }

    // MARK: - Debounced Auto-Upload

    public func scheduleUpload(for projectId: UUID) {
        guard CloudConfigStore.shared.isConfigured && CloudConfigStore.shared.isCloudSyncEnabled else { return }

        stateLock.lock()
        pendingUploadTimers[projectId]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            self.pendingUploadTimers.removeValue(forKey: projectId)
            self.stateLock.unlock()
            Task.detached(priority: .utility) {
                _ = try? await self.uploadProject(id: projectId, forceOverwrite: false)
            }
        }
        pendingUploadTimers[projectId] = work
        stateLock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + uploadDebounceSeconds, execute: work)
    }

    // MARK: - Remote Index

    @discardableResult
    public func fetchRemoteIndex() async throws -> [CloudProjectSummary] {
        guard let req = CloudConfigStore.shared.authorizedRequest(path: "/projects", method: "GET", timeout: 20) else {
            throw CloudSyncError.notConfigured
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudSyncError.httpError(-1, "Risposta non HTTP")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        struct ListEnvelope: Codable {
            let projects: [CloudProjectSummary]
        }
        let decoded = try JSONDecoder().decode(ListEnvelope.self, from: data)
        var map: [UUID: CloudProjectSummary] = [:]
        for p in decoded.projects { map[p.id] = p }

        stateLock.lock()
        remoteIndex = map
        lastGlobalSyncDate = Date()
        stateLock.unlock()

        notifyStatusChanged(projectId: nil)
        return decoded.projects
    }

    // MARK: - Upload Single Project (Compressed + Optimistic Lock)

    @discardableResult
    public func uploadProject(id: UUID, forceOverwrite: Bool = false) async throws -> Int {
        guard CloudConfigStore.shared.isConfigured else { throw CloudSyncError.notConfigured }
        guard let doc = ProjectDatabase.shared.loadProjectDocument(id: id) else {
            throw CloudSyncError.projectNotFoundLocally
        }

        // Preserve local proxy paths before stripping for cloud upload
        ProjectDatabase.shared.saveLocalProxyPaths(from: doc)
        let (compressed, contentHash) = try Self.canonicalCloudPayload(for: doc)
        let meta = ProjectDatabase.shared.getCloudMeta(for: id)

        if !forceOverwrite,
           let meta = meta,
           meta.syncedHash == contentHash,
           let existingRemote = remoteIndexById[id],
           existingRemote.revision == meta.remoteRevision,
           existingRemote.name == doc.name {
            return meta.remoteRevision
        }

        setSyncing(true, projectId: id)
        defer { setSyncing(false, projectId: id) }

        let primaryTimeline = doc.timelines.indices.contains(doc.activeTimelineIndex)
            ? doc.timelines[doc.activeTimelineIndex]
            : doc.timelines.first

        struct UploadMetaHeader: Codable {
            let name: String
            let createdAt: Double
            let updatedAt: Double
            let fps: Double
            let width: Int
            let height: Int
            let timelinesCount: Int
            let mediaCount: Int
            let selectionsCount: Int
            let contentHash: String
            let deviceName: String
            let expectedRevision: Int
            let forceOverwrite: Bool
        }

        let headerObj = UploadMetaHeader(
            name: doc.name,
            createdAt: doc.createdAt.timeIntervalSince1970,
            updatedAt: doc.updatedAt.timeIntervalSince1970,
            fps: Double(primaryTimeline?.fps ?? 25.0),
            width: Int(primaryTimeline?.width ?? 1920),
            height: Int(primaryTimeline?.height ?? 1080),
            timelinesCount: doc.timelines.filter { !($0.isSelection ?? false) }.count,
            mediaCount: doc.mediaItems.count,
            selectionsCount: doc.timelines.filter { $0.isSelection ?? false }.count,
            contentHash: contentHash,
            deviceName: CloudConfigStore.shared.deviceName,
            expectedRevision: meta?.remoteRevision ?? 0,
            forceOverwrite: forceOverwrite
        )
        let headerJSON = try JSONEncoder().encode(headerObj)
        let headerB64 = headerJSON.base64EncodedString()

        guard var req = CloudConfigStore.shared.authorizedRequest(path: "/projects/\(id.uuidString)", method: "PUT", timeout: 60) else {
            throw CloudSyncError.notConfigured
        }
        req.setValue("application/x-vision-zlib", forHTTPHeaderField: "Content-Type")
        req.setValue(headerB64, forHTTPHeaderField: "X-Vision-Meta")
        req.httpBody = compressed

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudSyncError.httpError(-1, "Risposta non HTTP")
        }

        if http.statusCode == 409 {
            struct ConflictBody: Codable {
                let currentRevision: Int
                let currentHash: String?
                let currentUpdatedAt: Double?
                let currentDevice: String?
                let currentName: String?
            }
            let cb = try? JSONDecoder().decode(ConflictBody.self, from: data)
            let info = CloudConflictInfo(
                projectId: id,
                projectName: doc.name,
                localRevision: meta?.remoteRevision ?? 0,
                remoteRevision: cb?.currentRevision ?? (meta?.remoteRevision ?? 0) + 1,
                remoteDevice: cb?.currentDevice ?? "Altro Mac",
                remoteUpdatedAt: Date(timeIntervalSince1970: cb?.currentUpdatedAt ?? Date().timeIntervalSince1970)
            )
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: Self.conflictDetectedNotification,
                    object: nil,
                    userInfo: ["conflict": info]
                )
            }
            throw CloudSyncError.conflict(info)
        }

        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        struct UploadResp: Codable {
            let ok: Bool
            let id: String
            let revision: Int
            let compressedBytes: Int?
        }
        let parsed = try JSONDecoder().decode(UploadResp.self, from: data)
        let summary = CloudProjectSummary(
            id: id,
            name: doc.name,
            created_at: headerObj.createdAt,
            updated_at: headerObj.updatedAt,
            revision: parsed.revision,
            content_hash: contentHash,
            fps: headerObj.fps,
            width: headerObj.width,
            height: headerObj.height,
            timelines_count: headerObj.timelinesCount,
            media_count: headerObj.mediaCount,
            selections_count: headerObj.selectionsCount,
            compressed_bytes: parsed.compressedBytes ?? compressed.count,
            last_device: headerObj.deviceName
        )

        ProjectDatabase.shared.saveCloudMeta(ProjectCloudMeta(
            projectId: id,
            remoteRevision: parsed.revision,
            syncedHash: contentHash,
            lastSyncedAt: Date(),
            lastDevice: headerObj.deviceName
        ))

        stateLock.lock()
        remoteIndex[id] = summary
        stateLock.unlock()

        notifyStatusChanged(projectId: id)
        return parsed.revision
    }

    // MARK: - Download Single Project (Lazy)

    public func downloadProject(id: UUID) async throws -> ProjectDocumentData {
        guard let req = CloudConfigStore.shared.authorizedRequest(path: "/projects/\(id.uuidString)", method: "GET", timeout: 60) else {
            throw CloudSyncError.notConfigured
        }
        setSyncing(true, projectId: id)
        defer { setSyncing(false, projectId: id) }

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudSyncError.httpError(-1, "Risposta non HTTP")
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudSyncError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        let rev = Int(http.value(forHTTPHeaderField: "X-Vision-Revision") ?? "1") ?? 1
        let hash = http.value(forHTTPHeaderField: "X-Vision-Hash") ?? ""
        let device = http.value(forHTTPHeaderField: "X-Vision-Device") ?? ""

        guard let decompressed = try? (data as NSData).decompressed(using: .zlib) as Data else {
            throw CloudSyncError.compressionFailed
        }
        var doc = try JSONDecoder().decode(ProjectDocumentData.self, from: decompressed)
        let savedDoc = ProjectDatabase.shared.saveDocumentFromCloud(
            &doc,
            remoteRevision: rev,
            contentHash: hash,
            lastDevice: device
        )

        notifyStatusChanged(projectId: id)
        return savedDoc
    }

    // MARK: - Delete Remote Project

    public func deleteRemoteProject(id: UUID) async {
        guard let req = CloudConfigStore.shared.authorizedRequest(path: "/projects/\(id.uuidString)", method: "DELETE", timeout: 20) else { return }
        _ = try? await URLSession.shared.data(for: req)
        ProjectDatabase.shared.deleteCloudMeta(for: id)
        stateLock.lock()
        remoteIndex.removeValue(forKey: id)
        stateLock.unlock()
        notifyStatusChanged(projectId: id)
    }

    // MARK: - Sync All Projects

    public func syncAllProjects() async -> (uploaded: Int, conflicts: Int, errors: Int) {
        guard CloudConfigStore.shared.isConfigured else { return (0, 0, 1) }
        do {
            _ = try await fetchRemoteIndex()
        } catch {
            return (0, 0, 1)
        }

        let locals = ProjectDatabase.shared.getAllProjects()
        var uploaded = 0
        var conflicts = 0
        var errors = 0

        for rec in locals {
            let state = syncState(forProjectId: rec.id, hasLocal: true)
            switch state {
            case .localOnly, .localChanges:
                do {
                    _ = try await uploadProject(id: rec.id, forceOverwrite: false)
                    uploaded += 1
                } catch CloudSyncError.conflict {
                    conflicts += 1
                } catch {
                    errors += 1
                }
            case .conflict:
                conflicts += 1
            default:
                break
            }
        }

        notifyStatusChanged(projectId: nil)
        return (uploaded, conflicts, errors)
    }

    // MARK: - Helpers

    private func setSyncing(_ syncing: Bool, projectId: UUID) {
        stateLock.lock()
        if syncing {
            syncingIds.insert(projectId)
        } else {
            syncingIds.remove(projectId)
        }
        stateLock.unlock()
        notifyStatusChanged(projectId: projectId)
    }

    private func notifyStatusChanged(projectId: UUID?) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.syncStatusChangedNotification,
                object: nil,
                userInfo: projectId.map { ["projectId": $0] }
            )
        }
    }
}
