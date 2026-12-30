import Foundation
import CoreMedia
import AVFoundation

/// Esporta qualsiasi `TimelineModel` (Timeline o Selezione) nel formato nativo Final Cut Pro / DaVinci Resolve (`FCPXML 1.14` / `.fcpxmld`).
public final class FCPXMLExporter {
    public struct AlignedClipTiming {
        public let clip: TimelineClip
        public let startSeconds: Double
        public let durationSeconds: Double
        public let startFrame: Int64
        public let durationFrames: Int64
    }

    public struct AudioChannelLayoutInfo {
        public let trackSpan: Int
        public let totalChannels: Int
        public let audioSources: Int
    }

    private struct ConnectedEntry {
        let clip: TimelineClip
        let startSeconds: Double
        let durationSeconds: Double
        let lane: Int
        let isEnabled: Bool
        let srcChSpec: String
        let role: String?
    }

    private struct SpineNode {
        let timelineStartSec: Double
        let durationSec: Double
        let localStartSec: Double
        let assetStartTC: Double
        let clip: TimelineClip? // nil = <gap>
        let linkedAudio: TimelineClip?
        let isVideoEnabled: Bool
        let linkedAudioSrcCh: String
        var connected: [ConnectedEntry] = []
    }

    public static func exportTimeline(
        _ timeline: TimelineModel,
        to destinationURL: URL,
        eventName: String? = nil,
        slot: TimelineResolutionSlot = .primary
    ) throws -> URL {
        let xmlString = generateXML(for: timeline, eventName: eventName, slot: slot)
        guard let data = xmlString.data(using: .utf8) else {
            throw NSError(domain: "FCPXMLExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "Impossibile codificare XML UTF-8."])
        }

        let ext = destinationURL.pathExtension.lowercased()
        let fm = FileManager.default

        if ext == "fcpxml" || ext == "xml" {
            let parent = destinationURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try data.write(to: destinationURL, options: .atomic)
            DebugLogger.shared.log("Esportato FCPXML: \(destinationURL.path)", level: .info)
            return destinationURL
        }

        // Default: bundle .fcpxmld identico al formato Final Cut Pro / DaVinci Resolve (`Info.fcpxml` dentro la cartella bundle)
        let bundleURL: URL
        if ext == "fcpxmld" {
            bundleURL = destinationURL
        } else {
            bundleURL = destinationURL.appendingPathExtension("fcpxmld")
        }

        if fm.fileExists(atPath: bundleURL.path) {
            try fm.removeItem(at: bundleURL)
        }
        try fm.createDirectory(at: bundleURL, withIntermediateDirectories: true)

        let infoURL = bundleURL.appendingPathComponent("Info.fcpxml")
        try data.write(to: infoURL, options: .atomic)

        DebugLogger.shared.log("Esportato bundle Final Cut Pro (.fcpxmld): \(bundleURL.path)", level: .info)
        return bundleURL
    }

    /// Legge l'eventuale start timecode reale dalla traccia `.timecode` (`tmcd`) del media (necessario a Resolve per .MOV/.MXF di camera).
    private static func readAssetStartTimecodeSeconds(url: URL, fallbackFps: Double) -> Double {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0.0 }
        let asset = AVURLAsset(url: url)
        let tcTracks = asset.tracks(withMediaType: .timecode)
        guard let tcTrack = tcTracks.first,
              let reader = try? AVAssetReader(asset: asset) else {
            return 0.0
        }
        let out = AVAssetReaderTrackOutput(track: tcTrack, outputSettings: nil)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { return 0.0 }
        reader.add(out)
        guard reader.startReading() else { return 0.0 }
        defer { reader.cancelReading() }

        while let sb = out.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb),
                  let fDesc = CMSampleBufferGetFormatDescription(sb) else {
                continue
            }
            var totalLen = 0
            CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: nil)
            guard totalLen >= 4 else { continue }
            var buf = [UInt8](repeating: 0, count: 4)
            let status = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: 4, destination: &buf)
            guard status == kCMBlockBufferNoErr else { continue }

            let frameNum = (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
            // Nei file .MOV 50fps Lumix la traccia tmcd memorizza frameNum a 25 TC-fps (`quanta = 25`) anche se `frameDuration` e' 1/50s
            let quanta = CMTimeCodeFormatDescriptionGetFrameQuanta(fDesc)
            if quanta > 0 {
                return Double(frameNum) / Double(quanta)
            }
            let fDur = CMTimeCodeFormatDescriptionGetFrameDuration(fDesc)
            let frameDurSec = CMTimeGetSeconds(fDur)
            let resolvedFrameDur = (frameDurSec.isFinite && frameDurSec > 0) ? frameDurSec : (1.0 / max(1.0, fallbackFps))
            return Double(frameNum) * resolvedFrameDur
        }
        return 0.0
    }

    /// Legge i canali/stream audio reali del file sorgente per dimensionare esattamente le tracce su Resolve (`4ch` MOV = 4 tracce, stereo = 1 traccia).
    public static func audioChannelInfo(for item: MediaItem) -> AudioChannelLayoutInfo {
        guard item.hasAudio else {
            return AudioChannelLayoutInfo(trackSpan: 1, totalChannels: 0, audioSources: 0)
        }
        let targetURL = FileManager.default.fileExists(atPath: item.url.path) ? item.url : item.effectiveURL
        if FileManager.default.fileExists(atPath: targetURL.path) {
            let asset = AVURLAsset(url: targetURL)
            let aTracks = asset.tracks(withMediaType: .audio)
            if !aTracks.isEmpty {
                var perTrackCh: [Int] = []
                perTrackCh.reserveCapacity(aTracks.count)
                for at in aTracks {
                    var ch = 1
                    if let fd = at.formatDescriptions.first {
                        let desc = fd as! CMAudioFormatDescription
                        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                            ch = max(1, Int(asbd.mChannelsPerFrame))
                        }
                    }
                    perTrackCh.append(ch)
                }
                let totalCh = max(aTracks.count, perTrackCh.reduce(0, +))
                let span: Int
                if aTracks.count > 1 {
                    span = aTracks.count
                } else {
                    span = totalCh > 2 ? totalCh : 1
                }
                return AudioChannelLayoutInfo(trackSpan: span, totalChannels: totalCh, audioSources: aTracks.count)
            }
        }
        let fallbackTracks = max(1, item.audioTrackCount)
        let fallbackCh = fallbackTracks > 1 ? fallbackTracks : 2
        return AudioChannelLayoutInfo(trackSpan: fallbackTracks, totalChannels: fallbackCh, audioSources: fallbackTracks)
    }

    /// Calcola l'indice di partenza (1-based) su DaVinci Resolve per ogni traccia audio di Vision moltiplicando per il max numero di canali/stream usati.
    public static func audioTrackStartOffsets(for tracks: [TimelineTrack]) -> (offsets: [Int: Int], spans: [Int: Int], totalResolveTracks: Int) {
        let sorted = tracks.sorted { $0.id < $1.id }
        var offsets: [Int: Int] = [:]
        var spans: [Int: Int] = [:]
        var nextResolveTrack = 1
        for track in sorted {
            let span: Int
            if track.clips.isEmpty {
                span = 1
            } else {
                span = max(1, track.clips.map { audioChannelInfo(for: $0.mediaItem).trackSpan }.max() ?? 1)
            }
            offsets[track.id] = nextResolveTrack
            spans[track.id] = span
            nextResolveTrack += span
        }
        return (offsets, spans, max(1, nextResolveTrack - 1))
    }

    public static func srcChSpecification(for totalChannels: Int) -> String {
        let count = max(1, totalChannels)
        return (1...count).map(String.init).joined(separator: ", ")
    }

    /// Quantizza le clip di una traccia alla griglia `seqFps` eliminando gap/overlap spuri da 1 frame sui tagli continui.
    public static func alignTrackClipsToFrameGrid(_ clips: [TimelineClip], seqFps: Double) -> [AlignedClipTiming] {
        let sorted = clips.sorted { CMTimeCompare($0.timelineStart, $1.timelineStart) < 0 }
        guard !sorted.isEmpty else { return [] }

        let spec = rationalFrameSpec(for: seqFps)
        let exactFrameSec = Double(spec.frameNum) / Double(spec.frameDen)
        let toleranceSec = exactFrameSec * 1.5

        var result: [AlignedClipTiming] = []
        result.reserveCapacity(sorted.count)
        var minAllowedStartFrame: Int64 = 0

        for i in 0..<sorted.count {
            let clip = sorted[i]
            let rawStartSec = max(0.0, CMTimeGetSeconds(clip.timelineStart))
            let rawDurSec = max(exactFrameSec, CMTimeGetSeconds(clip.duration))
            let startFrame = max(minAllowedStartFrame, Int64((rawStartSec / exactFrameSec).rounded()))

            let durFrames: Int64
            if i + 1 < sorted.count {
                let nextRawStartSec = max(0.0, CMTimeGetSeconds(sorted[i + 1].timelineStart))
                let rawEndSec = rawStartSec + rawDurSec
                let nextStartFrame = max(startFrame + 1, Int64((nextRawStartSec / exactFrameSec).rounded()))
                if abs(nextRawStartSec - rawEndSec) <= toleranceSec {
                    // Taglio continuo (es. gabbie ritmiche): aggancia il fine-clip esattamente all'inizio della clip successiva
                    durFrames = max(1, nextStartFrame - startFrame)
                } else {
                    durFrames = max(1, Int64((rawDurSec / exactFrameSec).rounded()))
                }
            } else {
                durFrames = max(1, Int64((rawDurSec / exactFrameSec).rounded()))
            }

            minAllowedStartFrame = startFrame + durFrames
            result.append(AlignedClipTiming(
                clip: clip,
                startSeconds: Double(startFrame) * exactFrameSec,
                durationSeconds: Double(durFrames) * exactFrameSec,
                startFrame: startFrame,
                durationFrames: durFrames
            ))
        }
        return result
    }

    public static func generateXML(
        for rawTimeline: TimelineModel,
        eventName: String? = nil,
        slot: TimelineResolutionSlot = .primary
    ) -> String {
        let timeline = rawTimeline.materializedForExport(resolvingSlot: slot)
        let seqFps = Double(timeline.format.fps > 0 ? timeline.format.fps : 25.0)
        let seqRat = rationalFrameSpec(for: seqFps)
        let seqWidth = max(1, Int(timeline.format.size.width.rounded()))
        let seqHeight = max(1, Int(timeline.format.size.height.rounded()))
        let seqSize = CGSize(width: seqWidth, height: seqHeight)

        // 1. Raccolta formati unici: r0 = formato timeline
        var formatIndexByKey: [String: String] = [:]
        var formatLines: [String] = []
        let seqFmtKey = "\(seqWidth)x\(seqHeight)@\(seqRat.frameNum)/\(seqRat.frameDen)"
        formatIndexByKey[seqFmtKey] = "r0"
        formatLines.append(
            "        <format id=\"r0\" name=\"FFVideoFormatRateUndefined\" width=\"\(seqWidth)\" height=\"\(seqHeight)\" frameDuration=\"\(seqRat.frameNum)/\(seqRat.frameDen)s\"/>"
        )

        var nextResourceCounter = 1
        func allocateResourceId() -> String {
            let id = "r\(nextResourceCounter)"
            nextResourceCounter += 1
            return id
        }

        func formatId(for item: MediaItem) -> String {
            let w = item.resolution.width > 1 ? Int(item.resolution.width.rounded()) : seqWidth
            let h = item.resolution.height > 1 ? Int(item.resolution.height.rounded()) : seqHeight
            let fps = item.frameRate > 1 ? Double(item.frameRate) : seqFps
            let rat = rationalFrameSpec(for: fps)
            let key = "\(w)x\(h)@\(rat.frameNum)/\(rat.frameDen)"
            if let existing = formatIndexByKey[key] {
                return existing
            }
            let newId = allocateResourceId()
            formatIndexByKey[key] = newId
            formatLines.append(
                "        <format id=\"\(newId)\" name=\"FFVideoFormatRateUndefined\" width=\"\(w)\" height=\"\(h)\" frameDuration=\"\(rat.frameNum)/\(rat.frameDen)s\"/>"
            )
            return newId
        }

        var audioInfoCache: [UUID: AudioChannelLayoutInfo] = [:]
        func cachedAudioInfo(for item: MediaItem) -> AudioChannelLayoutInfo {
            if let cached = audioInfoCache[item.id] {
                return cached
            }
            let computed = audioChannelInfo(for: item)
            audioInfoCache[item.id] = computed
            return computed
        }

        // 2. Raccolta asset unici referenziati in timeline + timecode reale di partenza
        var assetInfoByMediaUUID: [UUID: (assetId: String, fmtId: String, startTC: Double, itemFps: Double, itemDur: Double, totalCh: Int)] = [:]
        var assetBlocks: [String] = []

        func registerAsset(for item: MediaItem) -> (assetId: String, fmtId: String, startTC: Double, itemFps: Double, itemDur: Double, totalCh: Int) {
            let itemFps = item.frameRate > 1 ? Double(item.frameRate) : seqFps
            let fmtId = formatId(for: item)
            if let existing = assetInfoByMediaUUID[item.id] {
                return existing
            }
            let aId = allocateResourceId()
            let itemDur = max(0.04, CMTimeGetSeconds(item.duration))
            let startTC = (item.hasVideo && !item.isStillImage) ? readAssetStartTimecodeSeconds(url: item.url, fallbackFps: itemFps) : 0.0
            let startTCStr = item.isStillImage ? "0s" : formatRationalSeconds(startTC, fps: itemFps)
            let durStr = item.isStillImage ? "0s" : formatRationalSeconds(itemDur, fps: itemFps)
            let chInfo = cachedAudioInfo(for: item)
            let audioChannels = chInfo.totalChannels
            let audioSources = chInfo.audioSources
            let formatAttr = item.hasVideo ? " format=\"\(fmtId)\"" : ""

            let block = """
                    <asset id="\(aId)" name="\(xmlEscape(item.name))" start="\(startTCStr)" duration="\(durStr)"\(formatAttr) hasVideo="\(item.hasVideo ? 1 : 0)" hasAudio="\(item.hasAudio ? 1 : 0)" audioSources="\(audioSources)" audioChannels="\(audioChannels)">
                        <media-rep kind="original-media" src="\(xmlEscape(item.url.absoluteString))"/>
                    </asset>
            """
            assetBlocks.append(block)
            let info = (aId, fmtId, startTC, itemFps, itemDur, max(1, audioChannels))
            assetInfoByMediaUUID[item.id] = info
            return info
        }

        for track in timeline.videoTracks {
            for clip in track.clips { _ = registerAsset(for: clip.mediaItem) }
        }
        for track in timeline.audioTracks {
            for clip in track.clips { _ = registerAsset(for: clip.mediaItem) }
        }

        // 3. Allineamento preciso al frame di V1 e di tutte le tracce audio/video secondarie
        let tcStartSec = 3600.0
        let v1Track = timeline.videoTracks.first
        let alignedV1 = alignTrackClipsToFrameGrid(v1Track?.clips ?? [], seqFps: seqFps)

        let a1Track = timeline.audioTracks.first
        let alignedA1 = alignTrackClipsToFrameGrid(a1Track?.clips ?? [], seqFps: seqFps)
        let a1IsEnabled = a1Track?.isEnabled ?? true

        let audioLayout = audioTrackStartOffsets(for: timeline.audioTracks)

        var matchedAudioIds: Set<UUID> = []
        var matchedAudioByVideoId: [UUID: TimelineClip] = [:]

        for vAligned in alignedV1 {
            let vClip = vAligned.clip
            if let lId = vClip.linkGroupId,
               let aMatch = alignedA1.first(where: {
                   $0.clip.linkGroupId == lId &&
                   abs($0.startSeconds - vAligned.startSeconds) <= (1.5 / seqFps)
               }) {
                matchedAudioByVideoId[vClip.id] = aMatch.clip
                matchedAudioIds.insert(aMatch.clip.id)
            }
        }

        let spec = rationalFrameSpec(for: seqFps)
        let exactFrameSec = Double(spec.frameNum) / Double(spec.frameDen)

        var spineNodes: [SpineNode] = []
        var cursorSec = 0.0

        for vAligned in alignedV1 {
            let vClip = vAligned.clip
            let cStart = vAligned.startSeconds
            let cDur = vAligned.durationSeconds
            if cStart - cursorSec > exactFrameSec * 0.5 {
                let gapDur = cStart - cursorSec
                spineNodes.append(SpineNode(
                    timelineStartSec: cursorSec,
                    durationSec: gapDur,
                    localStartSec: tcStartSec,
                    assetStartTC: 0.0,
                    clip: nil,
                    linkedAudio: nil,
                    isVideoEnabled: true,
                    linkedAudioSrcCh: "1, 2"
                ))
            }

            let assetInfo = registerAsset(for: vClip.mediaItem)
            let srcInSec = max(0.0, CMTimeGetSeconds(vClip.sourceIn))
            let localStartSec = assetInfo.startTC + srcInSec
            let linkedA = matchedAudioByVideoId[vClip.id]
            let linkedCh = linkedA.map { srcChSpecification(for: max(1, cachedAudioInfo(for: $0.mediaItem).totalChannels)) } ?? "1, 2"
            spineNodes.append(SpineNode(
                timelineStartSec: cStart,
                durationSec: cDur,
                localStartSec: localStartSec,
                assetStartTC: assetInfo.startTC,
                clip: vClip,
                linkedAudio: linkedA,
                isVideoEnabled: (v1Track?.isEnabled ?? true) && vClip.isEnabled,
                linkedAudioSrcCh: linkedCh
            ))
            cursorSec = cStart + cDur
        }

        let alignedTracksEndSec: Double = {
            var maxEnd = cursorSec
            for track in timeline.videoTracks where track.id >= 1 {
                if let last = alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps).last {
                    maxEnd = max(maxEnd, last.startSeconds + last.durationSeconds)
                }
            }
            for track in timeline.audioTracks {
                if let last = alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps).last {
                    maxEnd = max(maxEnd, last.startSeconds + last.durationSeconds)
                }
            }
            return maxEnd
        }()

        if alignedTracksEndSec - cursorSec > exactFrameSec * 0.5 || spineNodes.isEmpty {
            let tailDur = max(exactFrameSec, alignedTracksEndSec - cursorSec)
            spineNodes.append(SpineNode(
                timelineStartSec: cursorSec,
                durationSec: tailDur,
                localStartSec: tcStartSec,
                assetStartTC: 0.0,
                clip: nil,
                linkedAudio: nil,
                isVideoEnabled: true,
                linkedAudioSrcCh: "1, 2"
            ))
        }

        // 4. Raccogli tutti gli elementi connessi (V2.., A1 indipendenti, A2..)
        var connectedItems: [ConnectedEntry] = []
        for track in timeline.videoTracks where track.id >= 1 {
            for aligned in alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps) {
                    connectedItems.append(ConnectedEntry(
                    clip: aligned.clip,
                    startSeconds: aligned.startSeconds,
                    durationSeconds: aligned.durationSeconds,
                    lane: track.id,
                    isEnabled: track.isEnabled && aligned.clip.isEnabled,
                    srcChSpec: "",
                    role: "video"
                ))
            }
        }
        for track in timeline.audioTracks {
            let resolveTrackStart = audioLayout.offsets[track.id] ?? (track.id + 1)
            let lane = -resolveTrackStart // Rispetta la moltiplicazione tracce (es. A1 4ch -> A2 su lane -5)
            let role = track.id == 0 ? "dialogue" : "music"
            for aligned in alignTrackClipsToFrameGrid(track.clips, seqFps: seqFps) {
                if track.id == 0 && matchedAudioIds.contains(aligned.clip.id) {
                    continue
                }
                let chSpec = srcChSpecification(for: max(1, cachedAudioInfo(for: aligned.clip.mediaItem).totalChannels))
                connectedItems.append(ConnectedEntry(
                    clip: aligned.clip,
                    startSeconds: aligned.startSeconds,
                    durationSeconds: aligned.durationSeconds,
                    lane: lane,
                    isEnabled: track.isEnabled && aligned.clip.isEnabled,
                    srcChSpec: chSpec,
                    role: role
                ))
            }
        }

        connectedItems.sort { $0.startSeconds < $1.startSeconds }

        for entry in connectedItems {
            let cStart = entry.startSeconds
            if let hostIdx = spineNodes.lastIndex(where: { cStart >= $0.timelineStartSec - 0.002 }) {
                spineNodes[hostIdx].connected.append(entry)
            } else if !spineNodes.isEmpty {
                spineNodes[0].connected.append(entry)
            }
        }

        // 5. Renderizza XML della Spine usando <clip><video/></clip> + <clip lane="-N"><audio srcCh="..."/></clip>
        var spineXML = ""
        for node in spineNodes {
            let nodeOffsetStr = formatRationalSeconds(tcStartSec + node.timelineStartSec, fps: seqFps)
            let nodeDurStr = formatRationalSeconds(node.durationSec, fps: seqFps)

            if let vClip = node.clip {
                let info = registerAsset(for: vClip.mediaItem)
                let localStartSec = node.localStartSec
                let startStr = formatRationalSeconds(localStartSec, fps: seqFps)
                let enabledFlag = node.isVideoEnabled ? "1" : "0"
                let clipName = xmlEscape(vClip.mediaItem.name)

                let assetTCStr = formatRationalSeconds(info.startTC, fps: info.itemFps)
                let assetDurStr = formatRationalSeconds(info.itemDur, fps: info.itemFps)

                var innerXML = ""
                innerXML += "                            <video ref=\"\(info.assetId)\" offset=\"\(assetTCStr)\" start=\"\(assetTCStr)\" duration=\"\(assetDurStr)\"/>\n"
                innerXML += videoTransformXML(for: vClip, seqSize: seqSize, indent: "                            ")
                if vClip.speed > 0 && abs(vClip.speed - 1.0) > 0.001 {
                    innerXML += speedTimeMapXML(
                        sourceStartSec: localStartSec,
                        sourceDurationSec: CMTimeGetSeconds(vClip.sourceDuration),
                        timelineDurationSec: node.durationSec,
                        fps: seqFps,
                        indent: "                            "
                    )
                }
                innerXML += markersXML(for: vClip, assetStartTC: info.startTC, fps: seqFps, indent: "                            ")
                innerXML += priorityKeywordXML(for: vClip, startSec: localStartSec, durSec: CMTimeGetSeconds(vClip.sourceDuration), fps: seqFps, indent: "                            ")

                if let linkedA = node.linkedAudio, a1IsEnabled {
                    let aInfo = registerAsset(for: linkedA.mediaItem)
                    let aSrcInSec = max(0.0, CMTimeGetSeconds(linkedA.sourceIn))
                    let aLocalStartSec = aInfo.startTC + aSrcInSec
                    let aStartStr = formatRationalSeconds(aLocalStartSec, fps: seqFps)
                    let aAssetTCStr = formatRationalSeconds(aInfo.startTC, fps: aInfo.itemFps)
                    let aAssetDurStr = formatRationalSeconds(aInfo.itemDur, fps: aInfo.itemFps)
                    let srcCh = node.linkedAudioSrcCh
                    let aTrackVol = timeline.audioTracks.first?.volumeDb ?? 0.0
                    let aDuckEnv = AudioDuckerEngine.shared.cachedEnvelope(for: timeline, targetTrackId: 0)
                    let adjVol = adjustVolumeXML(
                        for: linkedA,
                        trackVolumeDb: aTrackVol,
                        duckEnvelope: aDuckEnv,
                        fps: seqFps,
                        indent: "                                                "
                    )
                    let aTimeMap = (linkedA.speed > 0 && abs(linkedA.speed - 1.0) > 0.001)
                        ? speedTimeMapXML(
                            sourceStartSec: aLocalStartSec,
                            sourceDurationSec: CMTimeGetSeconds(linkedA.sourceDuration),
                            timelineDurationSec: node.durationSec,
                            fps: seqFps,
                            indent: "                                                "
                        )
                        : ""
                    let linkedEnabledFlag = (a1IsEnabled && linkedA.isEnabled) ? "1" : "0"
                    innerXML += """
                                                <clip lane="-1" name="\(xmlEscape(linkedA.mediaItem.name))" offset="\(startStr)" start="\(aStartStr)" duration="\(nodeDurStr)" enabled="\(linkedEnabledFlag)" tcFormat="NDF">
                                                    <audio ref="\(aInfo.assetId)" offset="\(aAssetTCStr)" start="\(aAssetTCStr)" duration="\(aAssetDurStr)" srcCh="\(srcCh)" role="dialogue"/>
                    \(adjVol)\(aTimeMap)                            </clip>

                    """
                }

                innerXML += renderConnectedChildren(
                    node.connected,
                    timeline: timeline,
                    parentTimelineStart: node.timelineStartSec,
                    parentLocalStart: node.localStartSec,
                    seqFps: seqFps,
                    seqSize: seqSize,
                    registerAsset: registerAsset,
                    indent: "                            "
                )

                spineXML += "                        <clip tcFormat=\"NDF\" duration=\"\(nodeDurStr)\" enabled=\"\(enabledFlag)\" offset=\"\(nodeOffsetStr)\" format=\"\(info.fmtId)\" start=\"\(startStr)\" name=\"\(clipName)\">\n"
                spineXML += innerXML
                spineXML += "                        </clip>\n"
            } else {
                let childXML = renderConnectedChildren(
                    node.connected,
                    timeline: timeline,
                    parentTimelineStart: node.timelineStartSec,
                    parentLocalStart: node.localStartSec,
                    seqFps: seqFps,
                    seqSize: seqSize,
                    registerAsset: registerAsset,
                    indent: "                            "
                )
                let startGapStr = formatRationalSeconds(node.localStartSec, fps: seqFps)
                if childXML.isEmpty {
                    spineXML += "                        <gap name=\"Gap\" offset=\"\(nodeOffsetStr)\" duration=\"\(nodeDurStr)\" start=\"\(startGapStr)\"/>\n"
                } else {
                    spineXML += "                        <gap name=\"Gap\" offset=\"\(nodeOffsetStr)\" duration=\"\(nodeDurStr)\" start=\"\(startGapStr)\">\n"
                    spineXML += childXML
                    spineXML += "                        </gap>\n"
                }
            }
        }

        let seqTotalDurStr = formatRationalSeconds(max(exactFrameSec, max(cursorSec, alignedTracksEndSec)), fps: seqFps)
        let tcStartStr = formatRationalSeconds(tcStartSec, fps: seqFps)
        let safeProjectName = xmlEscape(timeline.name)
        let safeEventName = xmlEscape(eventName ?? timeline.name)

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.14">
            <resources>
        \(formatLines.joined(separator: "\n"))
        \(assetBlocks.joined(separator: "\n"))
            </resources>
            <library>
                <event name="\(safeEventName)">
                    <project name="\(safeProjectName)">
                        <sequence tcFormat="NDF" tcStart="\(tcStartStr)" duration="\(seqTotalDurStr)" format="r0">
                            <spine>
        \(spineXML)                    </spine>
                        </sequence>
                    </project>
                </event>
            </library>
        </fcpxml>
        """
    }

    private static func renderConnectedChildren(
        _ entries: [ConnectedEntry],
        timeline: TimelineModel,
        parentTimelineStart: Double,
        parentLocalStart: Double,
        seqFps: Double,
        seqSize: CGSize,
        registerAsset: (MediaItem) -> (assetId: String, fmtId: String, startTC: Double, itemFps: Double, itemDur: Double, totalCh: Int),
        indent: String
    ) -> String {
        var out = ""
        for entry in entries {
            let clip = entry.clip
            let info = registerAsset(clip.mediaItem)
            let cStart = entry.startSeconds
            let cDur = entry.durationSeconds
            let srcInSec = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let localStartSec = info.startTC + srcInSec

            let relOffsetInParent = parentLocalStart + (cStart - parentTimelineStart)
            let offsetStr = formatRationalSeconds(relOffsetInParent, fps: seqFps)
            let startStr = formatRationalSeconds(localStartSec, fps: seqFps)
            let durStr = formatRationalSeconds(cDur, fps: seqFps)
            let enabledFlag = entry.isEnabled ? "1" : "0"
            let assetTCStr = formatRationalSeconds(info.startTC, fps: info.itemFps)
            let assetDurStr = formatRationalSeconds(info.itemDur, fps: info.itemFps)

            var nested = ""
            if entry.lane > 0 {
                nested += "\(indent)    <video ref=\"\(info.assetId)\" offset=\"\(assetTCStr)\" start=\"\(assetTCStr)\" duration=\"\(assetDurStr)\"/>\n"
                nested += videoTransformXML(for: clip, seqSize: seqSize, indent: indent + "    ")
            } else {
                let srcCh = entry.srcChSpec
                let roleAttr = entry.role.map { " role=\"\(xmlEscape($0))\"" } ?? ""
                nested += "\(indent)    <audio ref=\"\(info.assetId)\" offset=\"\(assetTCStr)\" start=\"\(assetTCStr)\" duration=\"\(assetDurStr)\" srcCh=\"\(srcCh)\"\(roleAttr)/>\n"
                let trVol = timeline.audioTracks.first(where: { $0.id == clip.trackIndex })?.volumeDb ?? 0.0
                let duckEnv = AudioDuckerEngine.shared.cachedEnvelope(for: timeline, targetTrackId: clip.trackIndex)
                nested += adjustVolumeXML(for: clip, trackVolumeDb: trVol, duckEnvelope: duckEnv, fps: seqFps, indent: indent + "    ")
            }

            if clip.speed > 0 && abs(clip.speed - 1.0) > 0.001 {
                nested += speedTimeMapXML(
                    sourceStartSec: localStartSec,
                    sourceDurationSec: CMTimeGetSeconds(clip.sourceDuration),
                    timelineDurationSec: cDur,
                    fps: seqFps,
                    indent: indent + "    "
                )
            }
            nested += markersXML(for: clip, assetStartTC: info.startTC, fps: seqFps, indent: indent + "    ")
            nested += priorityKeywordXML(for: clip, startSec: localStartSec, durSec: CMTimeGetSeconds(clip.sourceDuration), fps: seqFps, indent: indent + "    ")

            let formatAttr = entry.lane > 0 ? " format=\"\(info.fmtId)\"" : ""
            out += "\(indent)<clip lane=\"\(entry.lane)\" name=\"\(xmlEscape(clip.mediaItem.name))\" offset=\"\(offsetStr)\" start=\"\(startStr)\" duration=\"\(durStr)\" enabled=\"\(enabledFlag)\"\(formatAttr) tcFormat=\"NDF\">\n"
            out += nested
            out += "\(indent)</clip>\n"
        }
        return out
    }

    private static func videoTransformXML(for clip: TimelineClip, seqSize: CGSize, indent: String) -> String {
        let t = clip.transformPrimary
        var out = ""

        if t.scalingMode != .fit {
            out += "\(indent)<adjust-conform type=\"\(t.scalingMode.fcpxmlConformType)\"/>\n"
        }

        if t.hasCrop {
            let lStr = String(format: "%.3f", t.cropLeft)
            let rStr = String(format: "%.3f", t.cropRight)
            let tStr = String(format: "%.3f", t.cropTop)
            let bStr = String(format: "%.3f", t.cropBottom)
            out += "\(indent)<adjust-crop mode=\"trim\">\n"
            out += "\(indent)    <trim-rect left=\"\(lStr)\" right=\"\(rStr)\" top=\"\(tStr)\" bottom=\"\(bStr)\"/>\n"
            out += "\(indent)</adjust-crop>\n"
        }

        if t.hasGeometricAdjustments || clip.orientation != .normal {
            let refH = max(1.0, Double(seqSize.height))
            // In FCPXML posizione e anchor sono espressi in % rispetto all'altezza della sequenza
            let xPct = (t.positionX / refH) * 100.0
            let yPct = (t.positionY / refH) * 100.0
            let axPct = (t.anchorX / refH) * 100.0
            let ayPct = (t.anchorY / refH) * 100.0
            let sx = t.zoomX * (t.flipHorizontal ? -1.0 : 1.0)
            let sy = t.zoomY * (t.flipVertical ? -1.0 : 1.0)
            // Convenzione FCPXML/Resolve: + = antiorario, mentre ClipOrientation.rotate90 = 90° orario
            var totalRot = t.rotationDegrees - Double(clip.orientation.degrees)
            while totalRot > 360.0 { totalRot -= 360.0 }
            while totalRot < -360.0 { totalRot += 360.0 }

            let posAttr = String(format: "%.4f %.4f", xPct, yPct)
            let scaleAttr = String(format: "%.4f %.4f", sx, sy)
            let rotAttr = String(format: "%.3f", totalRot)
            let ancAttr = String(format: "%.4f %.4f", axPct, ayPct)
            out += "\(indent)<adjust-transform position=\"\(posAttr)\" scale=\"\(scaleAttr)\" rotation=\"\(rotAttr)\" anchor=\"\(ancAttr)\"/>\n"
        }

        return out
    }

    private static func adjustVolumeXML(
        for clip: TimelineClip,
        trackVolumeDb: Double = 0.0,
        duckEnvelope: AudioDuckingEnvelope? = nil,
        fps: Double,
        indent: String
    ) -> String {
        let totalDb = clip.volumeDb + trackVolumeDb
        let hasVol = abs(totalDb) > 0.01
        let hasIn = clip.fadeInSeconds > 0.005
        let hasOut = clip.fadeOutSeconds > 0.005
        let tlStart = CMTimeGetSeconds(clip.timelineStart)
        let tlEnd = tlStart + CMTimeGetSeconds(clip.duration)
        let duckPoints = duckEnvelope?.points.filter { $0.timeSec >= tlStart - 0.1 && $0.timeSec <= tlEnd + 0.1 } ?? []
        let hasDuck = duckPoints.count >= 2 && duckPoints.contains(where: { abs($0.gainDb) > 0.1 })

        guard hasVol || hasIn || hasOut || hasDuck else { return "" }
        let amountStr = String(format: "%.2fdB", totalDb)
        if !hasIn && !hasOut && !hasDuck {
            return "\(indent)<adjust-volume amount=\"\(amountStr)\"/>\n"
        }
        var out = "\(indent)<adjust-volume amount=\"\(amountStr)\">\n"
        if hasDuck, let env = duckEnvelope {
            let srcStart = max(0.0, CMTimeGetSeconds(clip.sourceIn))
            let speed = clip.speed > 0.0 ? clip.speed : 1.0
            out += "\(indent)    <param name=\"amount\" key=\"9999/999166631/999166633/2/100\" value=\"\(amountStr)\">\n"
            out += "\(indent)        <keyframeAnimation>\n"
            var ts: [Double] = [tlStart, tlEnd]
            for pt in duckPoints where pt.timeSec > tlStart + 0.02 && pt.timeSec < tlEnd - 0.02 {
                ts.append(pt.timeSec)
            }
            for t in ts.sorted() {
                let localSrc = srcStart + (t - tlStart) * speed
                let tStr = formatRationalSeconds(localSrc, fps: fps)
                let dbVal = totalDb + env.gainDb(at: t)
                out += "\(indent)            <keyframe time=\"\(tStr)\" value=\"\(String(format: "%.2fdB", dbVal))\"/>\n"
            }
            out += "\(indent)        </keyframeAnimation>\n"
            out += "\(indent)    </param>\n"
        }
        if hasIn {
            let inStr = formatRationalSeconds(clip.fadeInSeconds, fps: fps)
            out += "\(indent)    <fadeIn type=\"linear\" duration=\"\(inStr)\"/>\n"
        }
        if hasOut {
            let outStr = formatRationalSeconds(clip.fadeOutSeconds, fps: fps)
            out += "\(indent)    <fadeOut type=\"linear\" duration=\"\(outStr)\"/>\n"
        }
        out += "\(indent)</adjust-volume>\n"
        return out
    }

    private static func markersXML(for clip: TimelineClip, assetStartTC: Double, fps: Double, indent: String) -> String {
        let sIn = CMTimeGetSeconds(clip.sourceIn)
        let sOut = CMTimeGetSeconds(clip.sourceOut)
        let frameSpec = rationalFrameSpec(for: fps)
        let markerDurStr = "\(frameSpec.frameNum)/\(frameSpec.frameDen)s"
        var out = ""
        for m in clip.markers where m >= sIn - 0.05 && m <= sOut + 0.05 {
            let mClamped = max(sIn, min(sOut, m))
            let startStr = formatRationalSeconds(assetStartTC + mClamped, fps: fps)
            out += "\(indent)<marker start=\"\(startStr)\" duration=\"\(markerDurStr)\" value=\"Marker\"/>\n"
        }
        return out
    }

    private static func priorityKeywordXML(for clip: TimelineClip, startSec: Double, durSec: Double, fps: Double, indent: String) -> String {
        guard let p = clip.priority, (1...3).contains(p) else { return "" }
        let sStr = formatRationalSeconds(startSec, fps: fps)
        let dStr = formatRationalSeconds(max(0.04, durSec), fps: fps)
        return "\(indent)<keyword start=\"\(sStr)\" duration=\"\(dStr)\" value=\"Vision-P\(p)\"/>\n"
    }

    private static func speedTimeMapXML(
        sourceStartSec: Double,
        sourceDurationSec: Double,
        timelineDurationSec: Double,
        fps: Double,
        indent: String
    ) -> String {
        let tStartStr = formatRationalSeconds(sourceStartSec, fps: fps)
        let tOutTlStr = formatRationalSeconds(sourceStartSec + timelineDurationSec, fps: fps)
        let vInStr = formatRationalSeconds(sourceStartSec, fps: fps)
        let vOutStr = formatRationalSeconds(sourceStartSec + sourceDurationSec, fps: fps)
        return """
        \(indent)<timeMap>
        \(indent)    <timept time="\(tStartStr)" value="\(vInStr)" interp="linear"/>
        \(indent)    <timept time="\(tOutTlStr)" value="\(vOutStr)" interp="linear"/>
        \(indent)</timeMap>
        """
    }

    // MARK: - Rational Frame Timing & XML Helpers
    private static func rationalFrameSpec(for fps: Double) -> (frameNum: Int64, frameDen: Int64) {
        let standards: [(fps: Double, num: Int64, den: Int64)] = [
            (23.976, 1001, 24000),
            (24.0, 1, 24),
            (25.0, 1, 25),
            (29.97, 1001, 30000),
            (30.0, 1, 30),
            (48.0, 1, 48),
            (50.0, 1, 50),
            (59.94, 1001, 60000),
            (60.0, 1, 60),
            (120.0, 1, 120)
        ]
        if let best = standards.min(by: { abs($0.fps - fps) < abs($1.fps - fps) }), abs(best.fps - fps) < 0.05 {
            return (best.num, best.den)
        }
        let roundedFps = max(1, Int64(fps.rounded()))
        return (1, roundedFps)
    }

    public static func formatRationalSeconds(_ seconds: Double, fps: Double) -> String {
        let safeSec = max(0.0, seconds)
        let spec = rationalFrameSpec(for: fps)
        let frames = Int64((safeSec * Double(spec.frameDen) / Double(spec.frameNum)).rounded())
        if frames == 0 {
            return "0/1s"
        }
        let rawNum = frames * spec.frameNum
        let rawDen = spec.frameDen
        let g = gcd(abs(rawNum), abs(rawDen))
        return "\(rawNum / g)/\(rawDen / g)s"
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = a
        var y = b
        while y != 0 {
            let r = x % y
            x = y
            y = r
        }
        return max(1, x)
    }

    private static func xmlEscape(_ str: String) -> String {
        var s = str
        s = s.replacingOccurrences(of: "&", with: "&amp;")
        s = s.replacingOccurrences(of: "\"", with: "&quot;")
        s = s.replacingOccurrences(of: "<", with: "&lt;")
        s = s.replacingOccurrences(of: ">", with: "&gt;")
        return s
    }
}
