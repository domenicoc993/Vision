import Foundation
import AppKit
import CoreMedia

/// Ponte diretto verso DaVinci Resolve tramite le API Python ufficiali (`DaVinciResolveScript`).
public final class DaVinciResolveBridge {
    public struct SendResult {
        public let timelineName: String
        public let projectName: String
        public let clipCount: Int
        public let isAlbumMode: Bool
        public let methodUsed: String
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
                albumPayloads.append(AlbumFramePayload(
                    path: targetURL.path,
                    name: block.clip.mediaItem.name,
                    sourceSeconds: max(0.0, block.markerSourceSeconds),
                    sourceFps: srcFps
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
                        isVideo: true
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
                        isVideo: false
                    ))
                }
            }
        }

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
                        methodUsed: parsed.methodUsed ?? "DaVinci Resolve Scripting API"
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
        return None, 0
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
        return None, 0

    added = 0
    res = media_pool.AppendToTimeline(batch)
    if res:
        added = len(res)
    else:
        for info in batch:
            single = media_pool.AppendToTimeline([info])
            if single:
                added += len(single)

    if added == 0:
        try:
            media_pool.DeleteTimelines([tl])
        except Exception:
            pass
        return None, 0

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

    return tl, added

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
        if batch:
            res = media_pool.AppendToTimeline(batch)
            if res:
                added_count = len(res)
            else:
                for info in batch:
                    single = media_pool.AppendToTimeline([info])
                    if single:
                        added_count += len(single)

        if added_count == 0:
            try:
                media_pool.DeleteTimelines([tl])
            except Exception:
                pass
            fail("EMPTY_TIMELINE", "Nessuno scatto Album inserito in timeline su DaVinci Resolve.")

        try:
            resolve.OpenPage("edit")
        except Exception:
            pass

        emit({
            "ok": True,
            "timelineName": tl.GetName() or target_name,
            "projectName": project_name,
            "clipCount": added_count,
            "methodUsed": "Python API Album (1 frame per scatto)"
        })
        return

    # Mode: Timeline o Selezione (AppendToTimeline con allineamento frame esatto zero-gap + moltiplicazione tracce multi-canale, fallback FCPXML)
    direct_clips = payload.get("directClips") or []
    fcpxml_path = payload.get("fcpxmlPath")
    tl = None
    added_count = 0
    method_used = "Python API AppendToTimeline (tracce multi-canale, zero gap)"

    if direct_clips:
        tl, added_count = append_clips_direct(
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
        "methodUsed": method_used
    })

if __name__ == "__main__":
    main()
"""#
}
