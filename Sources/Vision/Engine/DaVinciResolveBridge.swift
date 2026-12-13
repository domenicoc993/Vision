import Foundation
import AppKit
import CoreMedia

/// Ponte diretto verso DaVinci Resolve tramite le API Python ufficiali (`DaVinciResolveScript`).
public final class DaVinciResolveBridge {
    public struct ResolveColorConfig: Codable, Equatable, Sendable {
        public var isEnabled: Bool
        public var colorGroupName: String
        public var drxPath: String?

        public static let `default` = ResolveColorConfig(
            isEnabled: true,
            colorGroupName: "Lumix - VLog",
            drxPath: nil
        )

        public var isUsingBundledDefaultDRX: Bool {
            let trimmed = drxPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty
        }

        public var effectiveDRXPath: String? {
            let trimmed = drxPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
            return DaVinciResolveBridge.defaultBundledDRXPath
        }
    }

    public static var defaultBundledDRXPath: String? {
        Bundle.module.url(forResource: "DefaultLumixVLog", withExtension: "drx")?.path
    }

    private static let colorConfigDefaultsKey = "com.vision.resolveColorConfig.v1"
    private static let colorConfigLock = NSLock()

    public static var colorConfig: ResolveColorConfig {
        get {
            colorConfigLock.lock()
            defer { colorConfigLock.unlock() }
            if let data = UserDefaults.standard.data(forKey: colorConfigDefaultsKey),
               let cfg = try? JSONDecoder().decode(ResolveColorConfig.self, from: data) {
                return cfg
            }
            return .default
        }
        set {
            colorConfigLock.lock()
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: colorConfigDefaultsKey)
            }
            colorConfigLock.unlock()
        }
    }

    public struct SendResult {
        public let timelineName: String
        public let projectName: String
        public let clipCount: Int
        public let isAlbumMode: Bool
        public let methodUsed: String
        public let colorNote: String?
    }

    public enum BridgeError: LocalizedError {
        case emptySource(String)
        case pythonNotFound
        case resolveModulesNotFound
        case resolveScriptFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptySource(let msg), .resolveScriptFailed(let msg):
                return msg
            case .pythonNotFound:
                return "Python 3 non trovato sul sistema (`/usr/bin/python3`)."
            case .resolveModulesNotFound:
                return "Moduli Python di DaVinci Resolve non trovati in `/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/Modules`."
            }
        }
    }

    private struct AlbumFramePayload: Encodable {
        let path: String
        let name: String
        let sourceSeconds: Double
        let sourceFps: Double
        let exposureOffset: Double
        let wbSlopeR: Double
        let wbSlopeG: Double
        let wbSlopeB: Double
        let contrastLum: Double
        let contrastNorm: Double
        let hsvSaturation: Double
    }

    private struct DirectClipPayload: Encodable {
        let path: String
        let name: String
        let sourceInSeconds: Double
        let sourceOutSeconds: Double
        let timelineStartSeconds: Double
        let alignedStartFrame: Int64
        let alignedDurationFrames: Int64
        let sourceFps: Double
        let speed: Double
        let trackIndex: Int
        let audioTrackSpan: Int
        let isVideo: Bool
        let volumeDb: Double
        let fadeInSeconds: Double
        let fadeOutSeconds: Double
        let exposureOffset: Double
        let wbSlopeR: Double
        let wbSlopeG: Double
        let wbSlopeB: Double
        let contrastLum: Double
        let contrastNorm: Double
        let hsvSaturation: Double
    }

    private struct ScriptPayload: Encodable {
        let mode: String
        let timelineName: String
        let projectHint: String
        let fps: Double
        let width: Int
        let height: Int
        let requiredVideoTracks: Int
        let requiredAudioTracks: Int
        let disabledVideoTracks: [Int]
        let disabledAudioTracks: [Int]
        let fcpxmlPath: String?
        let applyColorConfig: Bool
        let colorGroupName: String
        let drxPath: String?
        let albumFrames: [AlbumFramePayload]
        let directClips: [DirectClipPayload]
    }

    private struct ScriptResponse: Decodable {
        let ok: Bool
        let errorCode: String?
        let error: String?
        let timelineName: String?
        let projectName: String?
        let clipCount: Int?
        let methodUsed: String?
        let colorNote: String?
    }

    private static let resolveModulesDir = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/Modules"
    private static let resolveLibPath = "/Applications/DaVinci Resolve/DaVinci Resolve.app/Contents/Libraries/Fusion/fusionscript.so"

    public static func isResolveRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.blackmagic-design.DaVinciResolve").isEmpty == false ||
        NSWorkspace.shared.runningApplications.contains { app in
            let name = app.localizedName?.lowercased() ?? ""
            return name.contains("davinci resolve") || app.bundleIdentifier?.lowercased().contains("davinciresolve") == true
        }
    }

    public static func sendTimelineToResolve(_ timeline: TimelineModel) async throws -> SendResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: (resolveModulesDir as NSString).appendingPathComponent("DaVinciResolveScript.py")) else {
            throw BridgeError.resolveModulesNotFound
        }
        guard let pythonPath = findPython3Executable() else {
            throw BridgeError.pythonNotFound
        }

        let isAlbum = timeline.isAlbumMode
        let exportTL = timeline.materializedForExport()
        let seqFps = Double(exportTL.format.fps > 0 ? exportTL.format.fps : 25.0)
        let seqWidth = max(1, Int(exportTL.format.size.width.rounded()))
        let seqHeight = max(1, Int(exportTL.format.size.height.rounded()))

        var albumPayloads: [AlbumFramePayload] = []
        var directPayloads: [DirectClipPayload] = []
        var requiredVideoTracks = 1
        var requiredAudioTracks = 1
        var disabledVideoTracks: [Int] = []
        var disabledAudioTracks: [Int] = []
        var fcpxmlTempURL: URL? = nil

        if isAlbum {
            let blocks = timeline.albumFrameBlocks()
            guard !blocks.isEmpty else {
                throw BridgeError.emptySource("Nessun frame visibile in Modalità Album. Aggiungi almeno un marcatore (M) su una clip video.")
            }
            for block in blocks {
                let rawURL = block.clip.mediaItem.url
                let targetURL = fm.fileExists(atPath: rawURL.path) ? rawURL : block.clip.mediaItem.effectiveURL
                let srcFps = Double(block.clip.mediaItem.frameRate > 0 ? block.clip.mediaItem.frameRate : Float(seqFps))
                let slope = block.clip.colorGrade.wbLinearSlope
                albumPayloads.append(AlbumFramePayload(
                    path: targetURL.path,
                    name: block.clip.mediaItem.name,
                    sourceSeconds: max(0.0, block.markerSourceSeconds),
                    sourceFps: srcFps,
                    exposureOffset: block.clip.exposureOffset,
                    wbSlopeR: slope.r,
                    wbSlopeG: slope.g,
                    wbSlopeB: slope.b,
                    contrastLum: block.clip.contrastLum,
                    contrastNorm: block.clip.contrastNorm,
                    hsvSaturation: block.clip.hsvSaturation
                ))
            }
        } else {
            let totalClips = exportTL.videoTracks.reduce(0) { $0 + $1.clips.count } + exportTL.audioTracks.reduce(0) { $0 + $1.clips.count }
            guard totalClips > 0 else {
                throw BridgeError.emptySource("La timeline o selezione attiva non contiene clip visibili da inviare a DaVinci Resolve.")
            }

            let tempXML = fm.temporaryDirectory.appendingPathComponent("vision_resolve_\(UUID().uuidString).fcpxml")
            let xmlString = FCPXMLExporter.generateXML(for: exportTL, eventName: EditorProject.shared.projectName)
            try xmlString.write(to: tempXML, atomically: true, encoding: .utf8)
            fcpxmlTempURL = tempXML

            let audioLayout = FCPXMLExporter.audioTrackStartOffsets(for: exportTL.audioTracks)
            requiredVideoTracks = max(1, (exportTL.videoTracks.map { $0.id + 1 }.max() ?? 1))
            requiredAudioTracks = audioLayout.totalResolveTracks

            for track in exportTL.videoTracks {
                let targetTrackIndex = track.id + 1
                if !track.isEnabled {
                    disabledVideoTracks.append(targetTrackIndex)
                }
                let alignedClips = FCPXMLExporter.alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps)
                for aligned in alignedClips {
                    let clip = aligned.clip
                    let rawURL = clip.mediaItem.url
                    let targetURL = fm.fileExists(atPath: rawURL.path) ? rawURL : clip.mediaItem.effectiveURL
                    let srcFps = Double(clip.mediaItem.frameRate > 0 ? clip.mediaItem.frameRate : Float(seqFps))
                    let slope = clip.colorGrade.wbLinearSlope
                    directPayloads.append(DirectClipPayload(
                        path: targetURL.path,
                        name: clip.mediaItem.name,
                        sourceInSeconds: max(0.0, CMTimeGetSeconds(clip.sourceIn)),
                        sourceOutSeconds: max(0.0, CMTimeGetSeconds(clip.sourceOut)),
                        timelineStartSeconds: aligned.startSeconds,
                        alignedStartFrame: aligned.startFrame,
                        alignedDurationFrames: aligned.durationFrames,
                        sourceFps: srcFps,
                        speed: clip.speed,
                        trackIndex: targetTrackIndex,
                        audioTrackSpan: 1,
                        isVideo: true,
                        volumeDb: 0.0,
                        fadeInSeconds: 0.0,
                        fadeOutSeconds: 0.0,
                        exposureOffset: clip.exposureOffset,
                        wbSlopeR: slope.r,
                        wbSlopeG: slope.g,
                        wbSlopeB: slope.b,
                        contrastLum: clip.contrastLum,
                        contrastNorm: clip.contrastNorm,
                        hsvSaturation: clip.hsvSaturation
                    ))
                }
            }

            var audioSpanCache: [UUID: Int] = [:]
            for track in exportTL.audioTracks {
                let startTrackIndex = audioLayout.offsets[track.id] ?? (track.id + 1)
                let trackSpan = audioLayout.spans[track.id] ?? 1
                if !track.isEnabled {
                    for offsetSlot in startTrackIndex..<(startTrackIndex + max(1, trackSpan)) {
                        disabledAudioTracks.append(offsetSlot)
                    }
                }
                let alignedClips = FCPXMLExporter.alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps)
                for aligned in alignedClips {
                    let clip = aligned.clip
                    let rawURL = clip.mediaItem.url
                    let targetURL = fm.fileExists(atPath: rawURL.path) ? rawURL : clip.mediaItem.effectiveURL
                    let srcFps = Double(clip.mediaItem.frameRate > 0 ? clip.mediaItem.frameRate : Float(seqFps))
                    let span: Int
                    if let cached = audioSpanCache[clip.mediaItem.id] {
                        span = cached
                    } else {
                        span = FCPXMLExporter.audioChannelInfo(for: clip.mediaItem).trackSpan
                        audioSpanCache[clip.mediaItem.id] = span
                    }
                    directPayloads.append(DirectClipPayload(
                        path: targetURL.path,
                        name: clip.mediaItem.name,
                        sourceInSeconds: max(0.0, CMTimeGetSeconds(clip.sourceIn)),
                        sourceOutSeconds: max(0.0, CMTimeGetSeconds(clip.sourceOut)),
                        timelineStartSeconds: aligned.startSeconds,
                        alignedStartFrame: aligned.startFrame,
                        alignedDurationFrames: aligned.durationFrames,
                        sourceFps: srcFps,
                        speed: clip.speed,
                        trackIndex: startTrackIndex,
                        audioTrackSpan: span,
                        isVideo: false,
                        volumeDb: clip.volumeDb,
                        fadeInSeconds: clip.fadeInSeconds,
                        fadeOutSeconds: clip.fadeOutSeconds,
                        exposureOffset: 0.0,
                        wbSlopeR: 1.0,
                        wbSlopeG: 1.0,
                        wbSlopeB: 1.0,
                        contrastLum: 1.0,
                        contrastNorm: 1.0,
                        hsvSaturation: 1.0
                    ))
                }
            }
        }

        let cfg = DaVinciResolveBridge.colorConfig
        let payload = ScriptPayload(
            mode: isAlbum ? "album" : "timeline",
            timelineName: isAlbum ? "\(timeline.name) (Album)" : exportTL.name,
            projectHint: EditorProject.shared.projectName,
            fps: seqFps,
            width: seqWidth,
            height: seqHeight,
            requiredVideoTracks: requiredVideoTracks,
            requiredAudioTracks: requiredAudioTracks,
            disabledVideoTracks: disabledVideoTracks,
            disabledAudioTracks: disabledAudioTracks,
            fcpxmlPath: fcpxmlTempURL?.path,
            applyColorConfig: cfg.isEnabled,
            colorGroupName: cfg.colorGroupName.trimmingCharacters(in: .whitespacesAndNewlines),
            drxPath: cfg.effectiveDRXPath,
            albumFrames: albumPayloads,
            directClips: directPayloads
        )

        let payloadURL = fm.temporaryDirectory.appendingPathComponent("vision_resolve_payload_\(UUID().uuidString).json")
        let scriptURL = fm.temporaryDirectory.appendingPathComponent("vision_resolve_send_\(UUID().uuidString).py")

        let jsonData = try JSONEncoder().encode(payload)
        try jsonData.write(to: payloadURL, options: .atomic)
        try pythonBridgeScript.write(to: scriptURL, atomically: true, encoding: .utf8)

        let resolveAlreadyRunning = isResolveRunning()

        return try await Task.detached(priority: .userInitiated) {
            defer {
                try? fm.removeItem(at: payloadURL)
                try? fm.removeItem(at: scriptURL)
                if let xmlURL = fcpxmlTempURL {
                    try? fm.removeItem(at: xmlURL)
                }
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: pythonPath)
            process.arguments = [scriptURL.path, payloadURL.path]

            var env = ProcessInfo.processInfo.environment
            let prevPythonPath = env["PYTHONPATH"] ?? ""
            env["PYTHONPATH"] = prevPythonPath.isEmpty ? resolveModulesDir : "\(resolveModulesDir):\(prevPythonPath)"
            env["RESOLVE_SCRIPT_API"] = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting"
            env["RESOLVE_SCRIPT_LIB"] = resolveLibPath
            process.environment = env

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()
            process.waitUntilExit()

            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if let jsonLine = outStr.split(separator: "\n").last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }),
               let lineData = String(jsonLine).data(using: .utf8),
               let parsed = try? JSONDecoder().decode(ScriptResponse.self, from: lineData) {
                if parsed.ok {
                    return SendResult(
                        timelineName: parsed.timelineName ?? payload.timelineName,
                        projectName: parsed.projectName ?? "Progetto Corrente",
                        clipCount: parsed.clipCount ?? (isAlbum ? albumPayloads.count : directPayloads.count),
                        isAlbumMode: isAlbum,
                        methodUsed: parsed.methodUsed ?? "DaVinci Resolve Scripting API",
                        colorNote: parsed.colorNote
                    )
                }

                if parsed.errorCode == "NO_RESOLVE" {
                    if !resolveAlreadyRunning {
                        throw BridgeError.resolveScriptFailed(
                            "DaVinci Resolve non sembra avviato.\nApri DaVinci Resolve con il progetto di destinazione e riprova."
                        )
                    } else {
                        throw BridgeError.resolveScriptFailed(
                            "Impossibile connettersi a DaVinci Resolve via API Python.\n\nVerifica in DaVinci Resolve:\n1. Preferenze -> Sistema -> Generale -> External scripting using: Local (richiede DaVinci Resolve Studio per scripting da app esterne).\n2. Un progetto deve essere aperto."
                        )
                    }
                }
                throw BridgeError.resolveScriptFailed(parsed.error ?? "Errore sconosciuto da DaVinci Resolve.")
            }

            let combined = [outStr, errStr].filter { !$0.isEmpty }.joined(separator: "\n")
            throw BridgeError.resolveScriptFailed(
                combined.isEmpty ? "Script Python DaVinci Resolve terminato con codice \(process.terminationStatus)." : combined
            )
        }.value
    }

    private static func findPython3Executable() -> String? {
        let candidates = [
            "/usr/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3"
        ]
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private static let pythonBridgeScript: String = #"""
import sys
import os
import json

MODULES_DIR = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Developer/Scripting/Modules"
if MODULES_DIR not in sys.path:
    sys.path.insert(0, MODULES_DIR)

def emit(obj):
    print(json.dumps(obj, ensure_ascii=False))

def fail(code, message):
    emit({"ok": False, "errorCode": code, "error": message})
    sys.exit(0)

def ensure_current_folder(media_pool):
    try:
        cf = media_pool.GetCurrentFolder()
        if cf:
            return cf
    except Exception:
        pass
    try:
        root = media_pool.GetRootFolder()
        if root:
            media_pool.SetCurrentFolder(root)
            return media_pool.GetCurrentFolder() or root
    except Exception:
        pass
    return None

def collect_media_items(folder, out_map):
    if not folder:
        return
    try:
        clips = folder.GetClipList() or []
        for c in clips:
            try:
                props = c.GetClipProperty() or {}
                fp = props.get("File Path", "")
                if fp:
                    out_map[os.path.realpath(fp)] = c
            except Exception:
                pass
        subs = folder.GetSubFolderList() or []
        for s in subs:
            collect_media_items(s, out_map)
    except Exception:
        pass

def ensure_media_items(resolve, media_pool, paths):
    root = media_pool.GetRootFolder()
    ensure_current_folder(media_pool)
    items_by_path = {}
    collect_media_items(root, items_by_path)
    missing = []
    seen = set()
    for p in paths:
        if not p or not os.path.exists(p):
            continue
        rp = os.path.realpath(p)
        if rp not in items_by_path and rp not in seen:
            missing.append(p)
            seen.add(rp)
    if missing:
        # Resolve Studio Python API richiede una lista di path stringa (non dict) su ImportMedia
        imported = []
        try:
            imported = media_pool.ImportMedia(missing) or []
        except Exception:
            imported = []
        if not imported:
            try:
                ms = resolve.GetMediaStorage()
                if ms:
                    imported = ms.AddItemListToMediaPool(missing) or []
            except Exception:
                imported = []
        for c in imported:
            try:
                props = c.GetClipProperty() or {}
                fp = props.get("File Path", "")
                if fp:
                    items_by_path[os.path.realpath(fp)] = c
            except Exception:
                pass
        collect_media_items(root, items_by_path)
    return items_by_path

def unique_timeline_name(project, base_name):
    existing = set()
    try:
        count = project.GetTimelineCount() or 0
        for idx in range(1, count + 1):
            tl = project.GetTimelineByIndex(idx)
            if tl:
                n = tl.GetName()
                if n:
                    existing.add(n)
    except Exception:
        pass
    clean_base = (base_name or "Vision Timeline").strip() or "Vision Timeline"
    if clean_base not in existing:
        return clean_base
    suffix = 2
    while f"{clean_base} ({suffix})" in existing:
        suffix += 1
    return f"{clean_base} ({suffix})"

def format_fps_setting(fps):
    if abs(fps - round(fps)) < 0.001:
        return str(int(round(fps)))
    return f"{fps:.3f}".rstrip("0").rstrip(".")

def safe_parse_float(val, fallback):
    try:
        if val is None or val == "":
            return fallback
        return float(val)
    except Exception:
        return fallback

def safe_parse_int(val, fallback):
    try:
        if val is None or val == "":
            return fallback
        return int(float(val))
    except Exception:
        return fallback

def configure_timeline_settings(tl, width, height, fps):
    fps_str = format_fps_setting(fps)
    try:
        tl.SetSettings({
            "useCustomSettings": "1",
            "timelineResolutionWidth": str(width),
            "timelineResolutionHeight": str(height),
            "timelineFrameRate": fps_str,
        })
    except Exception:
        pass
    for k, v in [
        ("timelineFrameRate", fps_str),
        ("timelineOutputResolutionWidth", str(width)),
        ("timelineOutputResolutionHeight", str(height)),
    ]:
        try:
            tl.SetSetting(k, v)
        except Exception:
            pass

def append_clips_direct(resolve, project, media_pool, tl_name, width, height, tl_fps, clips, req_v_tracks=1, req_a_tracks=1, disabled_v=None, disabled_a=None):
    ensure_current_folder(media_pool)
    paths = [c["path"] for c in clips if c.get("path")]
    items_by_path = ensure_media_items(resolve, media_pool, paths)
    if not items_by_path:
        return None, 0

    tl = media_pool.CreateEmptyTimeline(tl_name)
    if not tl:
        return None, 0, []
    configure_timeline_settings(tl, width, height, tl_fps)
    project.SetCurrentTimeline(tl)

    # Verifica dinamica anche lato Resolve (`Audio Ch`) per eventuali file dove i canali reali superano lo span calcolato
    video_clips = [c for c in clips if c.get("isVideo", True)]
    audio_clips = [c for c in clips if not c.get("isVideo", True)]
    max_v_track = max([req_v_tracks] + [int(c.get("trackIndex", 1)) for c in video_clips] + [1])
    max_a_track = max([req_a_tracks] + [int(c.get("trackIndex", 1)) + max(1, int(c.get("audioTrackSpan", 1))) - 1 for c in audio_clips] + [1])

    while (tl.GetTrackCount("video") or 1) < max_v_track:
        tl.AddTrack("video")
    while (tl.GetTrackCount("audio") or 1) < max_a_track:
        try:
            tl.AddTrack("audio", "stereo")
        except Exception:
            tl.AddTrack("audio")

    tl_start_frame = tl.GetStartFrame() or 0
    ordered = sorted(
        clips,
        key=lambda c: (
            int(c.get("alignedStartFrame", round(c.get("timelineStartSeconds", 0.0) * tl_fps))),
            0 if c.get("isVideo", True) else 1,
            int(c.get("trackIndex", 1))
        )
    )

    batch = []
    for c in ordered:
        rp = os.path.realpath(c["path"])
        mp_item = items_by_path.get(rp)
        if not mp_item:
            continue
        props = mp_item.GetClipProperty() or {}
        src_fps = safe_parse_float(props.get("FPS"), c.get("sourceFps", tl_fps))
        total_frames = safe_parse_int(props.get("Frames"), 0)

        # In Resolve AppendToTimeline, endFrame e' ESCLUSIVO: [startFrame, endFrame)
        aligned_sf = max(0, int(c.get("alignedStartFrame", round(c.get("timelineStartSeconds", 0.0) * tl_fps))))
        aligned_df = max(1, int(c.get("alignedDurationFrames", round(max(1.0 / max(1.0, tl_fps), c.get("sourceOutSeconds", 0.0) - c.get("sourceInSeconds", 0.0)) * tl_fps))))

        sf = max(0, int(round(c["sourceInSeconds"] * src_fps)))
        src_len_f = max(1, int(round(aligned_df * src_fps / max(1.0, tl_fps))))
        if total_frames > 0:
            sf = min(sf, max(0, total_frames - src_len_f))
            ef = min(total_frames, sf + src_len_f)
        else:
            ef = sf + src_len_f

        rec_frame = tl_start_frame + aligned_sf
        batch.append({
            "mediaPoolItem": mp_item,
            "startFrame": sf,
            "endFrame": max(sf + 1, ef),
            "mediaType": 1 if c.get("isVideo", True) else 2,
            "trackIndex": max(1, int(c.get("trackIndex", 1))),
            "recordFrame": rec_frame,
        })

    if not batch:
        try:
            media_pool.DeleteTimelines([tl])
        except Exception:
            pass
        return None, 0, []

    added = 0
    created_pairs = []
    res = media_pool.AppendToTimeline(batch)
    if res and len(res) == len(batch):
        added = len(res)
        created_pairs = list(zip(ordered, res))
    elif res:
        added = len(res)
    else:
        for c_meta, info in zip(ordered, batch):
            single = media_pool.AppendToTimeline([info])
            if single:
                added += len(single)
                created_pairs.append((c_meta, single[0]))

    if added == 0:
        try:
            media_pool.DeleteTimelines([tl])
        except Exception:
            pass
        return None, 0, []

    def apply_audio_props(tl_item, c_meta):
        if not tl_item or c_meta.get("isVideo", True):
            return
        vol_db = float(c_meta.get("volumeDb", 0.0) or 0.0)
        fi_sec = float(c_meta.get("fadeInSeconds", 0.0) or 0.0)
        fo_sec = float(c_meta.get("fadeOutSeconds", 0.0) or 0.0)
        if abs(vol_db) > 0.01:
            try:
                tl_item.SetProperties({"AudioVolumeEnabled": True, "AudioVolume": max(-100.0, min(30.0, vol_db))})
            except Exception:
                pass
        fi_frames = max(0, int(round(fi_sec * tl_fps)))
        fo_frames = max(0, int(round(fo_sec * tl_fps)))
        if fi_frames > 0 or fo_frames > 0:
            try:
                tl_item.SetFades({"FadeIn": fi_frames, "FadeOut": fo_frames})
            except Exception:
                pass

    if created_pairs:
        for c_meta, tl_item in created_pairs:
            apply_audio_props(tl_item, c_meta)
    else:
        # Fallback match by track + start frame if multi-channel AppendToTimeline expanded items
        acount = tl.GetTrackCount("audio") or 0
        audio_metas = [c for c in ordered if not c.get("isVideo", True)]
        items_by_track_start = {}
        for ak in range(1, acount + 1):
            for it in (tl.GetItemListInTrack("audio", ak) or []):
                try:
                    items_by_track_start[(ak, int(round(it.GetStart())))] = it
                except Exception:
                    pass
        for c_meta in audio_metas:
            sf_rec = tl_start_frame + max(0, int(c_meta.get("alignedStartFrame", round(c_meta.get("timelineStartSeconds", 0.0) * tl_fps))))
            t_base = max(1, int(c_meta.get("trackIndex", 1)))
            span = max(1, int(c_meta.get("audioTrackSpan", 1)))
            for offset in range(span):
                tl_item = items_by_track_start.get((t_base + offset, sf_rec))
                if tl_item:
                    apply_audio_props(tl_item, c_meta)

    for v_idx in (disabled_v or []):
        try:
            tl.SetTrackEnable("video", int(v_idx), False)
        except Exception:
            pass
    for a_idx in (disabled_a or []):
        try:
            tl.SetTrackEnable("audio", int(a_idx), False)
        except Exception:
            pass

    return tl, added, created_pairs

def apply_color_pipeline(project, tl, video_pairs, payload):
    apply_cfg = bool(payload.get("applyColorConfig", True))
    cg_name = (payload.get("colorGroupName") or "").strip()
    drx_path = (payload.get("drxPath") or "").strip()

    target_cg = None
    cg_missing = False
    if apply_cfg and cg_name:
        try:
            cgs = project.GetColorGroupsList() or []
            for cg in cgs:
                if (cg.GetName() or "").strip() == cg_name:
                    target_cg = cg
                    break
            if not target_cg:
                low = cg_name.lower()
                for cg in cgs:
                    if (cg.GetName() or "").strip().lower() == low:
                        target_cg = cg
                        break
        except Exception:
            target_cg = None
        if not target_cg:
            cg_missing = True

    valid_drx = drx_path if (apply_cfg and drx_path and os.path.isfile(drx_path)) else None
    drx_missing = bool(apply_cfg and drx_path and not valid_drx)

    if not video_pairs and tl:
        vc = tl.GetTrackCount("video") or 0
        for vk in range(1, vc + 1):
            for it in (tl.GetItemListInTrack("video", vk) or []):
                video_pairs.append(({}, it))

    cg_count = 0
    drx_count = 0
    cdl_count = 0

    for c_meta, tl_item in video_pairs:
        if not tl_item:
            continue
        if target_cg:
            try:
                if tl_item.AssignToColorGroup(target_cg):
                    cg_count += 1
            except Exception:
                pass
        if valid_drx:
            try:
                g = tl_item.GetNodeGraph()
                if g and g.ApplyGradeFromDRX(valid_drx, 0):
                    drx_count += 1
            except Exception:
                pass

        exp_off = float(c_meta.get("exposureOffset", 0.0) or 0.0)
        sr = float(c_meta.get("wbSlopeR", 1.0) or 1.0)
        sg = float(c_meta.get("wbSlopeG", 1.0) or 1.0)
        sb = float(c_meta.get("wbSlopeB", 1.0) or 1.0)
        con_lum = float(c_meta.get("contrastLum", 1.0) or 1.0)
        con_norm = float(c_meta.get("contrastNorm", 1.0) or 1.0)
        hsv_sat = float(c_meta.get("hsvSaturation", 1.0) or 1.0)

        has_exp = abs(exp_off) > 0.0002
        has_wb = (abs(sr - 1.0) > 0.001 or abs(sg - 1.0) > 0.001 or abs(sb - 1.0) > 0.001)
        has_con_lum = abs(con_lum - 1.0) > 0.0005
        has_con_norm = abs(con_norm - 1.0) > 0.0005
        has_sat = abs(hsv_sat - 1.0) > 0.001

        if has_exp or has_wb or has_con_lum or has_con_norm or has_sat:
            try:
                g = tl_item.GetNodeGraph()
                num_nodes = (g.GetNumNodes() or 1) if g else 1
                applied_any = False
                if num_nodes >= 2:
                    if has_exp:
                        if tl_item.SetCDL({
                            "NodeIndex": 1,
                            "Offset": f"{exp_off:.6f} {exp_off:.6f} {exp_off:.6f}",
                            "Slope": "1.000000 1.000000 1.000000",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                    if has_wb:
                        if tl_item.SetCDL({
                            "NodeIndex": 2,
                            "Slope": f"{sr:.6f} {sg:.6f} {sb:.6f}",
                            "Offset": "0.000000 0.000000 0.000000",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                    if has_con_lum and num_nodes >= 3:
                        off3 = 0.435 * (1.0 - con_lum)
                        if tl_item.SetCDL({
                            "NodeIndex": 3,
                            "Slope": f"{con_lum:.6f} {con_lum:.6f} {con_lum:.6f}",
                            "Offset": f"{off3:.6f} {off3:.6f} {off3:.6f}",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                    if has_con_norm and num_nodes >= 4:
                        off4 = 0.435 * (1.0 - con_norm)
                        if tl_item.SetCDL({
                            "NodeIndex": 4,
                            "Slope": f"{con_norm:.6f} {con_norm:.6f} {con_norm:.6f}",
                            "Offset": f"{off4:.6f} {off4:.6f} {off4:.6f}",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                    if has_sat and num_nodes >= 6:
                        if tl_item.SetCDL({
                            "NodeIndex": 6,
                            "Slope": f"{hsv_sat:.6f} {hsv_sat:.6f} {hsv_sat:.6f}",
                            "Offset": "0.000000 0.000000 0.000000",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                else:
                    if has_exp or has_wb:
                        if tl_item.SetCDL({
                            "NodeIndex": 1,
                            "Slope": f"{sr:.6f} {sg:.6f} {sb:.6f}",
                            "Offset": f"{exp_off:.6f} {exp_off:.6f} {exp_off:.6f}",
                            "Power": "1.000000 1.000000 1.000000",
                            "Saturation": "1.0"
                        }):
                            applied_any = True
                if applied_any:
                    cdl_count += 1
            except Exception:
                pass

    notes = []
    if cg_count > 0:
        notes.append(f"ColorGroup '{cg_name}' ({cg_count} clip)")
    elif cg_missing:
        notes.append(f"ColorGroup '{cg_name}' non trovato in Resolve")
    if drx_count > 0:
        notes.append(f"PowerGrade '{os.path.basename(valid_drx)}' ({drx_count} clip)")
    elif drx_missing:
        notes.append("File .drx non trovato su disco")
    if cdl_count > 0:
        notes.append(f"Grade Nodi 1-6 ({cdl_count} clip)")
    return " • ".join(notes) if notes else None

def main():
    if len(sys.argv) < 2:
        fail("BAD_ARGS", "Payload JSON mancante.")
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        payload = json.load(f)

    try:
        import DaVinciResolveScript as bmd
    except Exception as exc:
        fail("IMPORT_ERROR", f"Errore caricamento DaVinciResolveScript: {exc}")

    resolve = None
    try:
        resolve = bmd.scriptapp("Resolve")
    except Exception:
        resolve = None

    if not resolve:
        fail("NO_RESOLVE", "Connessione a DaVinci Resolve non riuscita.")

    pm = resolve.GetProjectManager()
    project = pm.GetCurrentProject() if pm else None
    if not project:
        fail("NO_PROJECT", "Nessun progetto aperto in DaVinci Resolve. Apri un progetto e riprova.")

    media_pool = project.GetMediaPool()
    if not media_pool:
        fail("NO_MEDIAPOOL", "Impossibile accedere al Media Pool del progetto Resolve corrente.")

    ensure_current_folder(media_pool)
    mode = payload.get("mode", "timeline")
    tl_fps = float(payload.get("fps") or 25.0)
    width = int(payload.get("width") or 1920)
    height = int(payload.get("height") or 1080)
    target_name = unique_timeline_name(project, payload.get("timelineName", "Vision Timeline"))
    project_name = project.GetName() or "Progetto DaVinci Resolve"

    if mode == "album":
        frames = payload.get("albumFrames") or []
        if not frames:
            fail("EMPTY", "Nessun frame Album da inviare.")
        paths = [fr["path"] for fr in frames if fr.get("path")]
        items_by_path = ensure_media_items(resolve, media_pool, paths)
        if not items_by_path:
            fail("IMPORT_FAILED", "DaVinci Resolve non e' riuscito a importare i file video sorgenti dell'Album.")

        tl = media_pool.CreateEmptyTimeline(target_name)
        if not tl:
            fail("TIMELINE_CREATE_FAILED", f"Impossibile creare la timeline '{target_name}' in DaVinci Resolve.")
        configure_timeline_settings(tl, width, height, tl_fps)
        project.SetCurrentTimeline(tl)

        tl_start_frame = tl.GetStartFrame() or 0
        batch = []
        for idx, fr in enumerate(frames):
            rp = os.path.realpath(fr["path"])
            mp_item = items_by_path.get(rp)
            if not mp_item:
                continue
            props = mp_item.GetClipProperty() or {}
            src_fps = safe_parse_float(props.get("FPS"), fr.get("sourceFps", tl_fps))
            total_frames = safe_parse_int(props.get("Frames"), 0)

            # In Resolve endFrame e' esclusivo [startFrame, endFrame): +step_frames garantisce 1 frame in timeline
            step_frames = max(1, int(round(src_fps / max(1.0, tl_fps))))
            f_idx = max(0, int(round(fr["sourceSeconds"] * src_fps)))
            if total_frames > 0:
                f_idx = min(f_idx, max(0, total_frames - step_frames))
                end_f = min(total_frames, f_idx + step_frames)
            else:
                end_f = f_idx + step_frames

            rec_frame = tl_start_frame + idx
            batch.append({
                "mediaPoolItem": mp_item,
                "startFrame": f_idx,
                "endFrame": max(f_idx + 1, end_f),
                "mediaType": 1,
                "trackIndex": 1,
                "recordFrame": rec_frame,
            })

        added_count = 0
        album_pairs = []
        if batch:
            res = media_pool.AppendToTimeline(batch)
            if res:
                added_count = len(res)
                if len(res) == len(frames):
                    album_pairs = list(zip(frames, res))
            else:
                for fr_meta, info in zip(frames, batch):
                    single = media_pool.AppendToTimeline([info])
                    if single:
                        added_count += len(single)
                        album_pairs.append((fr_meta, single[0]))

        if added_count == 0:
            try:
                media_pool.DeleteTimelines([tl])
            except Exception:
                pass
            fail("EMPTY_TIMELINE", "Nessuno scatto Album inserito in timeline su DaVinci Resolve.")

        color_note = apply_color_pipeline(project, tl, album_pairs, payload)

        try:
            resolve.OpenPage("edit")
        except Exception:
            pass

        emit({
            "ok": True,
            "timelineName": tl.GetName() or target_name,
            "projectName": project_name,
            "clipCount": added_count,
            "methodUsed": "Python API Album (1 frame per scatto)",
            "colorNote": color_note
        })
        return

    # Mode: Timeline o Selezione (AppendToTimeline con allineamento frame esatto zero-gap + moltiplicazione tracce multi-canale, fallback FCPXML)
    direct_clips = payload.get("directClips") or []
    fcpxml_path = payload.get("fcpxmlPath")
    tl = None
    added_count = 0
    created_pairs = []
    method_used = "Python API AppendToTimeline (tracce multi-canale, zero gap)"

    if direct_clips:
        tl, added_count, created_pairs = append_clips_direct(
            resolve,
            project,
            media_pool,
            target_name,
            width,
            height,
            tl_fps,
            direct_clips,
            req_v_tracks=int(payload.get("requiredVideoTracks") or 1),
            req_a_tracks=int(payload.get("requiredAudioTracks") or 1),
            disabled_v=payload.get("disabledVideoTracks") or [],
            disabled_a=payload.get("disabledAudioTracks") or [],
        )

    if (not tl or added_count == 0) and fcpxml_path and os.path.exists(fcpxml_path):
        method_used = "Python API ImportTimelineFromFile (FCPXML)"
        created_pairs = []
        try:
            ensure_media_items(resolve, media_pool, [c["path"] for c in direct_clips if c.get("path")])
            tl = media_pool.ImportTimelineFromFile(fcpxml_path, {
                "timelineName": target_name,
                "importSourceClips": True,
            })
            if tl:
                vc = tl.GetTrackCount("video") or 0
                ac = tl.GetTrackCount("audio") or 0
                for vk in range(1, vc + 1):
                    added_count += len(tl.GetItemListInTrack("video", vk) or [])
                for ak in range(1, ac + 1):
                    added_count += len(tl.GetItemListInTrack("audio", ak) or [])
                if added_count == 0:
                    try:
                        media_pool.DeleteTimelines([tl])
                    except Exception:
                        pass
                    tl = None
        except Exception:
            tl = None

    if not tl or added_count == 0:
        fail("TIMELINE_CREATE_FAILED", f"DaVinci Resolve non e' riuscito a popolare la timeline '{target_name}' (verifica percorsi media e permessi accesso disco di Resolve).")

    video_pairs = [(m, it) for (m, it) in created_pairs if m.get("isVideo", True)]
    color_note = apply_color_pipeline(project, tl, video_pairs, payload)

    try:
        project.SetCurrentTimeline(tl)
        resolve.OpenPage("edit")
    except Exception:
        pass

    emit({
        "ok": True,
        "timelineName": tl.GetName() or target_name,
        "projectName": project_name,
        "clipCount": added_count,
        "methodUsed": method_used,
        "colorNote": color_note
    })

if __name__ == "__main__":
    main()
"""#
}
