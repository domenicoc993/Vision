import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Input / Output Schemas

struct CalibrationSampleInput: Codable {
    let sample_id: String
    let profile: String
    let root: String
    let name: String
    let rel_path: String
    let path: String
    let duration: Double
    let width: Int
    let height: Int
    let fps: Double
}

struct CatalogFile: Codable {
    let canonical: [CatalogItemInput]
}

struct CatalogItemInput: Codable {
    let profile: String
    let root: String
    let name: String
    let rel_path: String
    let path: String
    let duration: Double
    let width: Int
    let height: Int
    let fps: Double
    let flagged_non_montage: Bool?
}

struct DetectedCut: Codable {
    let timeSeconds: Double
    let frameIndex: Int
    let score: Double
    let histDist: Double
    let blockDist: Double
    let lumaSad: Double
    let type: String            // "hard", "fade_black", "dissolve"
    let segmentIndex: Int
    // Cut-to-beat alignment
    let alignmentClass: String  // "downbeat", "beat", "subbeat", "off_grid"
    let nearestSlotTime: Double?
    let offsetMs: Double?
}

struct VideoAlignmentStats: Codable {
    let cutCountHard: Int
    let cutCountFadeBlack: Int
    let cutCountDissolve: Int
    let cutCountTotal: Int
    let analyzedDurationSeconds: Double
    let cutsPerMinute: Double
    let shotDurMin: Double
    let shotDurP25: Double
    let shotDurMedian: Double
    let shotDurMean: Double
    let shotDurP75: Double
    let shotDurMax: Double
    let pctDownbeat: Double
    let pctBeat: Double
    let pctSubBeat: Double
    let pctOffGrid: Double
    let meanSignedOffsetMs: Double
    let meanAbsOffsetMs: Double
    let burstShotCount: Int     // consecutive shots < 0.9s
    let burstEventCount: Int
}

struct AnalyzedSegmentRange: Codable {
    let startSeconds: Double
    let endSeconds: Double
}

struct AnalyzedVideoRecord: Codable {
    let id: String
    let profile: String
    let root: String
    let name: String
    let relPath: String
    let path: String
    let durationSeconds: Double
    let width: Int
    let height: Int
    let fps: Double
    let bpm: Double
    let usedBeatThisModel: Bool
    let musicRatio: Double
    let musicSegments: [MusicSegment]
    let analyzedSegments: [AnalyzedSegmentRange]?
    let cuts: [DetectedCut]
    let stats: VideoAlignmentStats
    let slotCount: Int
    let musicSlotCount: Int
    let processingSeconds: Double
    let contactSheetPath: String?
    let edlPath: String?
    let richSlots: [RichGridSlot]?
}

func fnv1aHex32(_ text: String) -> String {
    var hash: UInt32 = 2166136261
    for b in text.utf8 {
        hash ^= UInt32(b)
        hash = hash &* 16777619
    }
    return String(format: "%08x", hash)
}

func sampleMusicSegments(_ segments: [MusicSegment], maxTotalSec: Double) -> [(start: Double, end: Double)] {
    let raw = segments.map { (start: $0.startSeconds, end: $0.endSeconds) }.filter { $0.end - $0.start >= 4.0 }
    guard maxTotalSec > 0 else { return raw }
    let total = raw.reduce(0.0) { $0 + ($1.end - $1.start) }
    guard total > maxTotalSec else { return raw }

    // Distribute budget equally across beginning, middle, and final thirds of total music timeline
    let sliceBudget = maxTotalSec / 3.0
    var sampled: [(start: Double, end: Double)] = []

    func takeSubRanges(from anchorFrac: Double, budget: Double) {
        let targetMusicTime = total * anchorFrac
        var accum = 0.0
        var remaining = budget
        for seg in raw {
            let dur = seg.end - seg.start
            let segStartCum = accum
            let segEndCum = accum + dur
            accum = segEndCum
            if segEndCum <= targetMusicTime { continue }
            let localStart = max(seg.start, seg.start + max(0.0, targetMusicTime - segStartCum))
            let avail = seg.end - localStart
            if avail < 4.0 { continue }
            let take = min(avail, remaining)
            let localEnd = localStart + take
            if localEnd - localStart >= 4.0 {
                sampled.append((start: localStart, end: localEnd))
                remaining -= take
                if remaining < 4.0 { break }
            }
        }
    }

    // First third starts at 0.0, middle third at 0.38, final third near end
    takeSubRanges(from: 0.0, budget: sliceBudget)
    takeSubRanges(from: 0.38, budget: sliceBudget)
    let endFrac = max(0.68, (total - sliceBudget) / max(1.0, total))
    takeSubRanges(from: endFrac, budget: sliceBudget)

    // Merge overlapping/adjacent ranges cleanly
    sampled.sort { $0.start < $1.start }
    var merged: [(start: Double, end: Double)] = []
    for s in sampled {
        if let last = merged.last, s.start <= last.end + 0.5 {
            merged[merged.count - 1] = (last.start, max(last.end, s.end))
        } else {
            merged.append(s)
        }
    }
    return merged
}

struct CalibrationSummary: Codable {
    let generatedAt: String
    let samples: [AnalyzedVideoRecord]
}

// MARK: - Compact Per-Frame Descriptor (561 floats = ~2.2 KB/frame)

struct FrameDescriptor {
    let timeSeconds: Double
    let frameIndex: Int
    let meanLuma: Float
    let hist: [Float]       // 512 bins (8x8x8 RGB) normalized to sum=1.0
    let blocks: [Float]     // 48 floats (4x4 spatial mean RGB in 0..1)
    let lumaGrid: [Float]   // 80x45 (or 45x80) normalized luma 0..1 for SAD
}

struct RawCut {
    let timeSeconds: Double
    let frameIndex: Int
    let score: Double
    let histDist: Double
    let blockDist: Double
    let lumaSad: Double
    let type: String
    let segmentIndex: Int
}

// MARK: - Multi-Signal Scene Cut Detector

enum SceneCutDetector {
    static let histBinsPerChannel = 8
    static let histTotalBins = 512
    static let blockGrid = 4
    static let blockFloatCount = 48

    // Thresholds (calibrated for Resolve-like hard-cut detection + flash rejection)
    static let minHardScore: Float = 0.22
    static let minHardDeltaAbs: Float = 0.12
    static let minHardMadMult: Float = 4.2
    static let minHardRatio: Float = 2.1
    static let minShotSec: Double = 0.16

    static let flashSkipRatio: Float = 0.55
    static let flashSkipMaxDist: Float = 0.22

    static let fadeBlackEnterLuma: Float = 0.045
    static let fadeBlackExitLuma: Float = 0.070

    static let dissolveMinLongDist: Float = 0.40
    static let dissolveMaxLocalS: Float = 0.20
    static let dissolvePeakRatio: Float = 2.2

    static func descriptorDistance(_ a: FrameDescriptor, _ b: FrameDescriptor) -> (total: Float, hist: Float, block: Float, luma: Float) {
        var hSum: Float = 0
        for i in 0..<histTotalBins {
            hSum += abs(a.hist[i] - b.hist[i])
        }
        let histDist = 0.5 * hSum

        var bSum: Float = 0
        for i in 0..<blockFloatCount {
            bSum += abs(a.blocks[i] - b.blocks[i])
        }
        let blockDist = bSum / Float(blockFloatCount)

        let nLuma = min(a.lumaGrid.count, b.lumaGrid.count)
        var lSum: Float = 0
        if nLuma > 0 {
            for i in 0..<nLuma {
                lSum += abs(a.lumaGrid[i] - b.lumaGrid[i])
            }
            lSum /= Float(nLuma)
        }
        let total = 0.50 * histDist + 0.35 * blockDist + 0.15 * lSum
        return (total, histDist, blockDist, lSum)
    }

    static func extractDescriptor(from pb: CVPixelBuffer, timeSeconds: Double, frameIndex: Int, gridW: Int, gridH: Int) -> FrameDescriptor? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let width = CVPixelBufferGetWidth(pb)
        let height = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        guard width > 0, height > 0 else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var hist = [Float](repeating: 0, count: histTotalBins)
        var blockR = [Float](repeating: 0, count: 16)
        var blockG = [Float](repeating: 0, count: 16)
        var blockB = [Float](repeating: 0, count: 16)
        var blockCnt = [Float](repeating: 0, count: 16)
        var lumaGrid = [Float](repeating: 0, count: gridW * gridH)
        var lumaSum: Float = 0

        let inv255: Float = 1.0 / 255.0
        let totalSamples = Float(gridW * gridH)

        for gy in 0..<gridH {
            let py = min(height - 1, (gy * height + height / 2) / gridH)
            let rowPtr = ptr + py * bpr
            let by = min(3, (gy * 4) / gridH)
            let lumaRowOffset = gy * gridW
            for gx in 0..<gridW {
                let px = min(width - 1, (gx * width + width / 2) / gridW)
                let off = px * 4 // 32BGRA
                let bU = rowPtr[off]
                let gU = rowPtr[off + 1]
                let rU = rowPtr[off + 2]

                let r = Float(rU) * inv255
                let g = Float(gU) * inv255
                let b = Float(bU) * inv255
                let luma = 0.299 * r + 0.587 * g + 0.114 * b

                lumaGrid[lumaRowOffset + gx] = luma
                lumaSum += luma

                let hr = Int(rU >> 5) // 0..7
                let hg = Int(gU >> 5)
                let hb = Int(bU >> 5)
                hist[(hr << 6) | (hg << 3) | hb] += 1.0

                let bx = min(3, (gx * 4) / gridW)
                let bi = by * 4 + bx
                blockR[bi] += r
                blockG[bi] += g
                blockB[bi] += b
                blockCnt[bi] += 1.0
            }
        }

        if totalSamples > 0 {
            let invTot = 1.0 / totalSamples
            for i in 0..<histTotalBins {
                hist[i] *= invTot
            }
        }

        var blocks = [Float](repeating: 0, count: blockFloatCount)
        for i in 0..<16 {
            let c = max(1.0, blockCnt[i])
            blocks[i * 3 + 0] = blockR[i] / c
            blocks[i * 3 + 1] = blockG[i] / c
            blocks[i * 3 + 2] = blockB[i] / c
        }

        return FrameDescriptor(
            timeSeconds: timeSeconds,
            frameIndex: frameIndex,
            meanLuma: totalSamples > 0 ? lumaSum / totalSamples : 0,
            hist: hist,
            blocks: blocks,
            lumaGrid: lumaGrid
        )
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let m = s.count / 2
        if s.count % 2 == 1 { return s[m] }
        return 0.5 * (s[m - 1] + s[m])
    }

    static func detectCuts(
        url: URL,
        fps: Double,
        isHorizontal: Bool,
        segments: [(start: Double, end: Double)]
    ) throws -> [RawCut] {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        var loadedTrack: AVAssetTrack?
        var loadError: Error?
        Task {
            do {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                loadedTrack = tracks.first
            } catch {
                loadError = error
            }
            semaphore.signal()
        }
        semaphore.wait()
        if let err = loadError { throw err }
        guard let track = loadedTrack else {
            throw NSError(domain: "SceneCutDetector", code: 1, userInfo: [NSLocalizedDescriptionKey: "Nessuna traccia video trovata."])
        }

        let gridW = isHorizontal ? 80 : 45
        let gridH = isHorizontal ? 45 : 80
        let safeFps = max(10.0, min(120.0, fps))
        var allCuts: [RawCut] = []

        for (segIdx, seg) in segments.enumerated() {
            let segDur = seg.end - seg.start
            guard segDur >= 0.4 else { continue }

            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: max(0.0, seg.start), preferredTimescale: 600),
                duration: CMTime(seconds: segDur, preferredTimescale: 600)
            )
            let outputSettings: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
            output.alwaysCopiesSampleData = false
            reader.add(output)

            guard reader.startReading() else {
                continue
            }

            // Use a sliding buffer of 40 frames so memory stays tiny even on long segments
            let bufCap = 40
            var ringDesc: [FrameDescriptor] = []
            ringDesc.reserveCapacity(bufCap)
            var ringDist: [(total: Float, hist: Float, block: Float, luma: Float)] = []
            ringDist.reserveCapacity(bufCap)

            // Wait: simpler and cleaner to store lightweight descriptors in a sliding window and evaluate at lag `evalLag = 15`.
            let evalLag = 15
            var windowDesc: [FrameDescriptor] = []
            var windowDist: [(total: Float, hist: Float, block: Float, luma: Float)] = []
            var windowD12: [Float] = [] // D(i-6, i+6) computed lazily during evaluation

            var segCuts: [RawCut] = []
            var frameIdx = 0
            var inBlackDip = false
            var blackDipStartIdx = -1
            var blackDipStartTime = 0.0
            var blackDipEndIdx = -1
            var blackDipEndTime = 0.0
            var blackSuppressUntilFrame = -1

            // Track recent D(t-6, t+6) for dissolve local peak detection
            var recentLongDist: [(idx: Int, dist: Float)] = []

            func evaluateFrameAtOffset(_ pos: Int) {
                guard pos >= 2 && pos < windowDesc.count else { return }
                let curDesc = windowDesc[pos]
                let d = windowDist[pos]
                let curFrame = curDesc.frameIndex
                let curTime = curDesc.timeSeconds

                // Fade-through-black tracking
                if curDesc.meanLuma < fadeBlackEnterLuma {
                    if !inBlackDip {
                        inBlackDip = true
                        blackDipStartIdx = curFrame
                        blackDipStartTime = curTime
                    }
                    blackDipEndIdx = curFrame
                    blackDipEndTime = curTime
                    return
                } else if inBlackDip && curDesc.meanLuma > fadeBlackExitLuma {
                    inBlackDip = false
                    let midTime = 0.5 * (blackDipStartTime + blackDipEndTime)
                    let midFrame = (blackDipStartIdx + blackDipEndIdx) / 2
                    if blackDipEndTime - blackDipStartTime >= 0.08 && midTime > seg.start + 0.15 {
                        segCuts.append(RawCut(
                            timeSeconds: midTime,
                            frameIndex: midFrame,
                            score: 0.85,
                            histDist: 0.85,
                            blockDist: 0.85,
                            lumaSad: 0.85,
                            type: "fade_black",
                            segmentIndex: segIdx
                        ))
                    }
                    blackSuppressUntilFrame = curFrame + 4
                    return
                }
                if inBlackDip || curFrame <= blackSuppressUntilFrame {
                    return
                }

                // Local baseline [pos-15..pos-2] U [pos+2..pos+15]
                var neighbors: [Float] = []
                neighbors.reserveCapacity(28)
                let lo = max(1, pos - 15)
                let hi = min(windowDesc.count - 1, pos + 15)
                for k in lo...hi {
                    if k >= pos - 1 && k <= pos + 1 { continue }
                    neighbors.append(windowDist[k].total)
                }
                let med = median(neighbors)
                let deviations = neighbors.map { abs($0 - med) }
                let mad = median(deviations)

                let isHardCandidate =
                    d.total >= minHardScore &&
                    d.block >= 0.06 &&
                    d.luma >= 0.06 &&
                    (d.total - med) >= max(minHardDeltaAbs, minHardMadMult * mad) &&
                    (d.total / max(0.025, med)) >= minHardRatio

                if isHardCandidate {
                    // Camera flash / strobe rejection: compare frame just before cut with frames 2..3 after cut
                    var minSkip: Float = 1.0
                    let skipPairs = [(pos - 1, pos + 2), (pos - 2, pos + 2), (pos - 1, pos + 3)]
                    var checkedAny = false
                    for (a, b) in skipPairs {
                        if a >= 0 && b < windowDesc.count {
                            let sd = descriptorDistance(windowDesc[a], windowDesc[b]).total
                            if sd < minSkip { minSkip = sd }
                            checkedAny = true
                        }
                    }
                    if checkedAny && minSkip < flashSkipRatio * d.total && minSkip < flashSkipMaxDist {
                        return
                    }

                    segCuts.append(RawCut(
                        timeSeconds: curTime,
                        frameIndex: curFrame,
                        score: Double(d.total),
                        histDist: Double(d.hist),
                        blockDist: Double(d.block),
                        lumaSad: Double(d.luma),
                        type: "hard",
                        segmentIndex: segIdx
                    ))
                    return
                }

                // Dissolve candidate (tagged separately)
                let pLeft = pos - 6
                let pRight = pos + 6
                if pLeft >= 0 && pRight < windowDesc.count {
                    var maxLocalS: Float = 0
                    for k in pLeft...pRight {
                        if windowDist[k].total > maxLocalS { maxLocalS = windowDist[k].total }
                    }
                    let longD = descriptorDistance(windowDesc[pLeft], windowDesc[pRight]).total
                    recentLongDist.append((curFrame, longD))
                    if recentLongDist.count > 45 { recentLongDist.removeFirst() }

                    if maxLocalS < dissolveMaxLocalS && longD >= dissolveMinLongDist {
                        let others = recentLongDist.filter { abs($0.idx - curFrame) >= 8 }.map(\.dist)
                        let avgOther = others.isEmpty ? 0.1 : (others.reduce(0, +) / Float(others.count))
                        let hasHardNear = segCuts.contains { $0.type == "hard" && abs($0.frameIndex - curFrame) <= 8 }
                        let hasDissNear = segCuts.contains { $0.type == "dissolve" && abs($0.frameIndex - curFrame) <= 14 }
                        if !hasHardNear && !hasDissNear && longD >= dissolvePeakRatio * max(0.05, avgOther) {
                            let fullD = descriptorDistance(windowDesc[pLeft], windowDesc[pRight])
                            segCuts.append(RawCut(
                                timeSeconds: curTime,
                                frameIndex: curFrame,
                                score: Double(fullD.total),
                                histDist: Double(fullD.hist),
                                blockDist: Double(fullD.block),
                                lumaSad: Double(fullD.luma),
                                type: "dissolve",
                                segmentIndex: segIdx
                            ))
                        }
                    }
                }
            }

            var evalCursor = 0
            while let sampleBuffer = output.copyNextSampleBuffer() {
                autoreleasepool {
                    guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let tSec = CMTimeGetSeconds(pts)
                    guard tSec.isFinite else { return }
                    guard let desc = extractDescriptor(from: pb, timeSeconds: tSec, frameIndex: frameIdx, gridW: gridW, gridH: gridH) else {
                        return
                    }
                    let dist: (total: Float, hist: Float, block: Float, luma: Float)
                    if let prev = windowDesc.last {
                        dist = descriptorDistance(prev, desc)
                    } else {
                        dist = (0, 0, 0, 0)
                    }
                    windowDesc.append(desc)
                    windowDist.append(dist)
                    windowD12.append(0)
                    frameIdx += 1

                    while windowDesc.count - 1 - evalCursor >= evalLag {
                        evaluateFrameAtOffset(evalCursor)
                        evalCursor += 1
                    }

                    // Keep only 16 frames behind evalCursor to bound memory tightly
                    let trimMargin = 18
                    if evalCursor > trimMargin {
                        let dropCount = evalCursor - trimMargin
                        windowDesc.removeFirst(dropCount)
                        windowDist.removeFirst(dropCount)
                        windowD12.removeFirst(dropCount)
                        evalCursor -= dropCount
                    }
                }
            }

            // Flush remaining frames in window
            while evalCursor < windowDesc.count {
                evaluateFrameAtOffset(evalCursor)
                evalCursor += 1
            }

            // Non-maximum suppression: enforce minShotSec keeping highest score
            let sortedByScore = segCuts.sorted {
                if $0.type == "fade_black" && $1.type != "fade_black" { return true }
                if $1.type == "fade_black" && $0.type != "fade_black" { return false }
                return $0.score > $1.score
            }
            var kept: [RawCut] = []
            for c in sortedByScore {
                if c.timeSeconds <= seg.start + 0.12 || c.timeSeconds >= seg.end - 0.12 {
                    continue
                }
                if kept.allSatisfy({ abs($0.timeSeconds - c.timeSeconds) >= minShotSec }) {
                    kept.append(c)
                }
            }
            // Adjust global frameIndex approximately by seg.start if needed for readability
            let baseOffsetFrames = Int((seg.start * safeFps).rounded())
            let adjusted = kept.sorted(by: { $0.timeSeconds < $1.timeSeconds }).map { c in
                RawCut(
                    timeSeconds: c.timeSeconds,
                    frameIndex: baseOffsetFrames + c.frameIndex,
                    score: c.score,
                    histDist: c.histDist,
                    blockDist: c.blockDist,
                    lumaSad: c.lumaSad,
                    type: c.type,
                    segmentIndex: c.segmentIndex
                )
            }
            allCuts.append(contentsOf: adjusted)
        }

        return allCuts.sorted { $0.timeSeconds < $1.timeSeconds }
    }
}

// MARK: - Beat Alignment & Stats

func alignCutsAndComputeStats(
    rawCuts: [RawCut],
    slots: [RichGridSlot],
    analyzedSegments: [(start: Double, end: Double)]
) -> (cuts: [DetectedCut], stats: VideoAlignmentStats) {
    let toleranceSec = 0.110
    var aligned: [DetectedCut] = []
    aligned.reserveCapacity(rawCuts.count)

    var nHard = 0
    var nFade = 0
    var nDiss = 0
    var nDb = 0
    var nBeat = 0
    var nSub = 0
    var nOff = 0
    var signedOffsets: [Double] = []
    var absOffsets: [Double] = []

    for c in rawCuts {
        switch c.type {
        case "hard": nHard += 1
        case "fade_black": nFade += 1
        case "dissolve": nDiss += 1
        default: break
        }

        // Binary search nearest slot
        var bestSlot: RichGridSlot? = nil
        var bestDist = toleranceSec + 1e-9
        if !slots.isEmpty {
            var lo = 0
            var hi = slots.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if slots[mid].timeSeconds < c.timeSeconds {
                    lo = mid + 1
                } else {
                    hi = mid
                }
            }
            for idx in max(0, lo - 1)...min(slots.count - 1, lo + 1) {
                let sl = slots[idx]
                let d = abs(sl.timeSeconds - c.timeSeconds)
                if d < bestDist {
                    bestDist = d
                    bestSlot = sl
                }
            }
        }

        let alignClass: String
        let slotTime: Double?
        let offMs: Double?
        if let bs = bestSlot, bestDist <= toleranceSec {
            if bs.isDownbeat {
                alignClass = "downbeat"
                nDb += 1
            } else if bs.isBeat {
                alignClass = "beat"
                nBeat += 1
            } else {
                alignClass = "subbeat"
                nSub += 1
            }
            slotTime = bs.timeSeconds
            let om = (c.timeSeconds - bs.timeSeconds) * 1000.0
            offMs = om
            signedOffsets.append(om)
            absOffsets.append(abs(om))
        } else {
            alignClass = "off_grid"
            nOff += 1
            slotTime = nil
            offMs = nil
        }

        aligned.append(DetectedCut(
            timeSeconds: c.timeSeconds,
            frameIndex: c.frameIndex,
            score: c.score,
            histDist: c.histDist,
            blockDist: c.blockDist,
            lumaSad: c.lumaSad,
            type: c.type,
            segmentIndex: c.segmentIndex,
            alignmentClass: alignClass,
            nearestSlotTime: slotTime,
            offsetMs: offMs
        ))
    }

    // Shot durations within each analyzed segment
    var shotDurs: [Double] = []
    var burstShotCount = 0
    var burstEventCount = 0
    for (segIdx, seg) in analyzedSegments.enumerated() {
        let segCutTimes = aligned.filter { $0.segmentIndex == segIdx }.map(\.timeSeconds).sorted()
        var pts = [seg.start]
        pts.append(contentsOf: segCutTimes)
        pts.append(seg.end)
        var inBurst = false
        for i in 1..<pts.count {
            let dur = pts[i] - pts[i - 1]
            if dur >= 0.08 {
                shotDurs.append(dur)
                if dur < 0.90 {
                    burstShotCount += 1
                    if !inBurst {
                        burstEventCount += 1
                        inBurst = true
                    }
                } else {
                    inBurst = false
                }
            }
        }
    }

    let sortedDurs = shotDurs.sorted()
    func pct(_ q: Double) -> Double {
        guard !sortedDurs.isEmpty else { return 0 }
        let idx = max(0, min(sortedDurs.count - 1, Int((Double(sortedDurs.count - 1) * q).rounded())))
        return sortedDurs[idx]
    }
    let totalAnalyzed = analyzedSegments.reduce(0.0) { $0 + max(0.0, $1.end - $1.start) }
    let totalCuts = aligned.count
    let denom = max(1, totalCuts)

    let stats = VideoAlignmentStats(
        cutCountHard: nHard,
        cutCountFadeBlack: nFade,
        cutCountDissolve: nDiss,
        cutCountTotal: totalCuts,
        analyzedDurationSeconds: totalAnalyzed,
        cutsPerMinute: totalAnalyzed > 0 ? (Double(totalCuts) / totalAnalyzed) * 60.0 : 0,
        shotDurMin: sortedDurs.first ?? 0,
        shotDurP25: pct(0.25),
        shotDurMedian: pct(0.50),
        shotDurMean: sortedDurs.isEmpty ? 0 : (sortedDurs.reduce(0, +) / Double(sortedDurs.count)),
        shotDurP75: pct(0.75),
        shotDurMax: sortedDurs.last ?? 0,
        pctDownbeat: Double(nDb) * 100.0 / Double(denom),
        pctBeat: Double(nBeat) * 100.0 / Double(denom),
        pctSubBeat: Double(nSub) * 100.0 / Double(denom),
        pctOffGrid: Double(nOff) * 100.0 / Double(denom),
        meanSignedOffsetMs: signedOffsets.isEmpty ? 0 : (signedOffsets.reduce(0, +) / Double(signedOffsets.count)),
        meanAbsOffsetMs: absOffsets.isEmpty ? 0 : (absOffsets.reduce(0, +) / Double(absOffsets.count)),
        burstShotCount: burstShotCount,
        burstEventCount: burstEventCount
    )
    return (aligned, stats)
}

// MARK: - CMX3600 EDL Writer (importable in DaVinci Resolve for verification)

func formatTC(_ seconds: Double, fps: Double) -> String {
    let fpsInt = max(1, Int(fps.rounded()))
    let totalFrames = max(0, Int((seconds * Double(fpsInt)).rounded()))
    let f = totalFrames % fpsInt
    let s = (totalFrames / fpsInt) % 60
    let m = (totalFrames / (fpsInt * 60)) % 60
    let h = totalFrames / (fpsInt * 3600)
    return String(format: "%02d:%02d:%02d:%02d", h, m, s, f)
}

func writeCMX3600EDL(cuts: [DetectedCut], duration: Double, fps: Double, title: String, reelName: String, to url: URL) throws {
    var lines: [String] = []
    lines.append("TITLE: \(title)")
    lines.append("FCM: NON-DROP FRAME")
    lines.append("")
    var boundaries = [0.0]
    boundaries.append(contentsOf: cuts.map(\.timeSeconds).sorted())
    if let last = boundaries.last, duration > last + 0.05 {
        boundaries.append(duration)
    }
    let cleanReel = String(reelName.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(8))
    let reel = cleanReel.isEmpty ? "AX" : cleanReel
    for i in 1..<boundaries.count {
        let t0 = boundaries[i - 1]
        let t1 = boundaries[i]
        let tc0 = formatTC(t0, fps: fps)
        let tc1 = formatTC(t1, fps: fps)
        lines.append(String(format: "%03d  %-8s V     C        %@ %@ %@ %@", i, (reel as NSString).utf8String!, tc0, tc1, tc0, tc1))
        if i <= cuts.count {
            let c = cuts[i - 1]
            let offStr = c.offsetMs.map { String(format: "%+.0fms", $0) } ?? "off"
            lines.append("* CUT \(c.type.uppercased()) score=\(String(format: "%.2f", c.score)) align=\(c.alignmentClass) (\(offStr))")
        }
    }
    try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - Contact Sheet Renderer (PRIMA | DOPO)

func renderContactSheet(
    videoURL: URL,
    cuts: [DetectedCut],
    fps: Double,
    headerTitle: String,
    headerSubtitle: String,
    outputURL: URL,
    maxCuts: Int = 16
) {
    guard !cuts.isEmpty else { return }

    let selected: [DetectedCut]
    if cuts.count <= maxCuts {
        selected = cuts
    } else {
        // Evenly sample up to maxCuts across the video so we inspect beginning, middle, and end
        selected = (0..<maxCuts).map { i in
            let idx = Int(Double(i) * Double(cuts.count - 1) / Double(maxCuts - 1))
            return cuts[idx]
        }
    }

    let asset = AVURLAsset(url: videoURL)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.requestedTimeToleranceBefore = .zero
    gen.requestedTimeToleranceAfter = .zero
    gen.maximumSize = CGSize(width: 280, height: 180)

    let dt = 2.0 / max(10.0, fps)
    let cols = 2
    let rows = Int(ceil(Double(selected.count) / Double(cols)))
    let thumbW: CGFloat = 240
    let thumbH: CGFloat = 135
    let pairGap: CGFloat = 4
    let cellPad: CGFloat = 10
    let labelH: CGFloat = 34
    let cellW = thumbW * 2 + pairGap + cellPad * 2
    let cellH = thumbH + labelH + cellPad * 2
    let gridGap: CGFloat = 12
    let headerH: CGFloat = 62
    let outerPad: CGFloat = 16

    let canvasW = outerPad * 2 + CGFloat(cols) * cellW + CGFloat(cols - 1) * gridGap
    let canvasH = outerPad * 2 + headerH + CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * gridGap

    let img = NSImage(size: NSSize(width: canvasW, height: canvasH))
    img.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        img.unlockFocus()
        return
    }

    // Background
    ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

    // Draw header at top (NSImage lockFocus is bottom-up!)
    let headerY = canvasH - outerPad - headerH
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 20, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium),
        .foregroundColor: NSColor(calibratedWhite: 0.72, alpha: 1.0)
    ]
    (headerTitle as NSString).draw(at: NSPoint(x: outerPad, y: headerY + 30), withAttributes: titleAttrs)
    let subMaxW = canvasW - outerPad * 2
    let subRect = NSRect(x: outerPad, y: headerY + 4, width: subMaxW, height: 22)
    (headerSubtitle as NSString).draw(in: subRect, withAttributes: subAttrs)

    func extractFrameCGImage(at seconds: Double) -> CGImage? {
        // Use ffmpeg writing to a temp PNG file (avoids pipe deadlocks & handles 10-bit HEVC .mov cleanly)
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("vision_cs_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        let coarse = max(0.0, seconds - 2.0)
        let fine = max(0.0, seconds - coarse)
        proc.arguments = [
            "-y",
            "-loglevel", "error",
            "-nostdin",
            "-ss", String(format: "%.4f", coarse),
            "-i", videoURL.path,
            "-ss", String(format: "%.4f", fine),
            "-frames:v", "1",
            "-vf", "scale=320:-2,format=rgb24",
            tmpFile.path
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let data = try? Data(contentsOf: tmpFile),
               let src = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                return cg
            }
        } catch {
            // Fallback below
        }
        let t = CMTime(seconds: max(0.0, seconds), preferredTimescale: 600)
        return try? gen.copyCGImage(at: t, actualTime: nil)
    }

    func drawAspectFill(_ cgImg: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let iw = CGFloat(cgImg.width)
        let ih = CGFloat(cgImg.height)
        let scale = max(rect.width / max(1, iw), rect.height / max(1, ih))
        let dw = iw * scale
        let dh = ih * scale
        let dx = rect.midX - dw * 0.5
        let dy = rect.midY - dh * 0.5
        ctx.draw(cgImg, in: CGRect(x: dx, y: dy, width: dw, height: dh))
        ctx.restoreGState()
    }

    func badgeColor(for align: String) -> NSColor {
        switch align {
        case "downbeat": return NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.45, alpha: 1.0)
        case "beat": return NSColor(calibratedRed: 0.18, green: 0.65, blue: 0.95, alpha: 1.0)
        case "subbeat": return NSColor(calibratedRed: 0.95, green: 0.68, blue: 0.18, alpha: 1.0)
        default: return NSColor(calibratedRed: 0.85, green: 0.30, blue: 0.32, alpha: 1.0)
        }
    }

    func typeColor(for type: String) -> NSColor {
        switch type {
        case "hard": return NSColor(calibratedRed: 0.25, green: 0.82, blue: 0.96, alpha: 1.0)
        case "fade_black": return NSColor(calibratedRed: 0.75, green: 0.50, blue: 0.98, alpha: 1.0)
        default: return NSColor(calibratedRed: 0.98, green: 0.60, blue: 0.25, alpha: 1.0)
        }
    }

    for (idx, cut) in selected.enumerated() {
        let col = idx % cols
        let row = idx / cols
        let x = outerPad + CGFloat(col) * (cellW + gridGap)
        let y = headerY - CGFloat(row + 1) * cellH - CGFloat(row) * gridGap

        // Card background
        let cardRect = CGRect(x: x, y: y, width: cellW, height: cellH)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.125, blue: 0.155, alpha: 1.0).cgColor)
        ctx.addPath(cardPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.22, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(cardPath)
        ctx.strokePath()

        let imgY = y + cellPad + labelH
        let leftRect = CGRect(x: x + cellPad, y: imgY, width: thumbW, height: thumbH)
        let rightRect = CGRect(x: x + cellPad + thumbW + pairGap, y: imgY, width: thumbW, height: thumbH)

        let tBeforeSec = max(0.0, cut.timeSeconds - dt)
        let tAfterSec = max(0.0, cut.timeSeconds + dt)

        if let cgBefore = extractFrameCGImage(at: tBeforeSec) {
            drawAspectFill(cgBefore, in: leftRect)
        } else {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(leftRect)
        }
        if let cgAfter = extractFrameCGImage(at: tAfterSec) {
            drawAspectFill(cgAfter, in: rightRect)
        } else {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(rightRect)
        }

        // Crisp cyan cut line between PRIMA | DOPO
        ctx.setFillColor(typeColor(for: cut.type).cgColor)
        ctx.fill(CGRect(x: x + cellPad + thumbW, y: imgY, width: pairGap, height: thumbH))

        // Tiny PRIMA / DOPO overlay labels
        let tinyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor(calibratedWhite: 0, alpha: 0.65)
        ]
        (" PRIMA -2f " as NSString).draw(at: NSPoint(x: leftRect.minX + 5, y: leftRect.maxY - 17), withAttributes: tinyAttrs)
        (" DOPO +2f " as NSString).draw(at: NSPoint(x: rightRect.minX + 5, y: rightRect.maxY - 17), withAttributes: tinyAttrs)

        // Bottom metadata bar
        let mins = Int(cut.timeSeconds) / 60
        let secs = cut.timeSeconds - Double(mins * 60)
        let tsStr = String(format: "%02d:%05.2f", mins, secs)
        let offStr = cut.offsetMs.map { String(format: "%+.0fms", $0) } ?? "—"
        let metaLine1 = String(format: "#%02d  %@   score=%.2f (H:%.2f B:%.2f L:%.2f)", idx + 1, tsStr, cut.score, cut.histDist, cut.blockDist, cut.lumaSad)
        let metaAttrs1: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        (metaLine1 as NSString).draw(at: NSPoint(x: x + cellPad, y: y + cellPad + 16), withAttributes: metaAttrs1)

        // Badges for cut type & beat alignment
        let badgeY = y + cellPad
        let typeText = " \(cut.type.uppercased()) "
        let tAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        let typeSize = (typeText as NSString).size(withAttributes: tAttrs)
        let tBadgeRect = CGRect(x: x + cellPad, y: badgeY, width: typeSize.width + 4, height: 14)
        ctx.setFillColor(typeColor(for: cut.type).cgColor)
        ctx.addPath(CGPath(roundedRect: tBadgeRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()
        (typeText as NSString).draw(at: NSPoint(x: tBadgeRect.minX + 2, y: tBadgeRect.minY + 1), withAttributes: tAttrs)

        let alignText = " \(cut.alignmentClass.uppercased()) \(offStr) "
        let alignSize = (alignText as NSString).size(withAttributes: tAttrs)
        let aBadgeRect = CGRect(x: tBadgeRect.maxX + 8, y: badgeY, width: alignSize.width + 4, height: 14)
        ctx.setFillColor(badgeColor(for: cut.alignmentClass).cgColor)
        ctx.addPath(CGPath(roundedRect: aBadgeRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()
        (alignText as NSString).draw(at: NSPoint(x: aBadgeRect.minX + 2, y: aBadgeRect.minY + 1), withAttributes: tAttrs)
    }

    img.unlockFocus()

    if let tiff = img.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: outputURL)
    }
}

// MARK: - Core Analyzer

func analyzeVideo(
    id: String,
    profile: String,
    root: String,
    name: String,
    relPath: String,
    path: String,
    duration: Double,
    width: Int,
    height: Int,
    fps: Double,
    outDir: URL,
    contactsDir: URL?,
    contactPrefix: String?,
    includeRichSlots: Bool,
    writeEDL: Bool = true,
    maxFilmMusicSec: Double = 0.0
) async throws -> AnalyzedVideoRecord {
    let t0 = Date()
    let url = URL(fileURLWithPath: path)
    let isHoriz = width >= height

    print("  [AUDIO] Extracting rich features + BeatThis for \(name) (\(String(format: "%.1f", duration))s)...")
    fflush(stdout)
    let audio = try await AudioBeatDetector.shared.extractRichAudioFeatures(url: url)
    print(String(format: "    -> BPM=%.1f | usedBeatThis=%@ | beats=%d | downbeats=%d | musicSegments=%d (%.1f%%)",
                 audio.bpm,
                 audio.usedBeatThisModel ? "YES" : "NO",
                 audio.beatSeconds.count,
                 audio.downbeatSeconds.count,
                 audio.musicSegments.count,
                 audio.musicRatio * 100.0))
    fflush(stdout)

    let segmentsToScan: [(start: Double, end: Double)]
    if profile == "film_eventi" {
        segmentsToScan = sampleMusicSegments(audio.musicSegments, maxTotalSec: maxFilmMusicSec)
        let scannedTotal = segmentsToScan.reduce(0.0) { $0 + ($1.end - $1.start) }
        print(String(format: "  [VIDEO] Scanning %d music segments (%.1fs) for film_eventi...", segmentsToScan.count, scannedTotal))
    } else {
        segmentsToScan = [(0.0, duration)]
        print("  [VIDEO] Scanning full video for scene cuts...")
    }
    fflush(stdout)

    let rawCuts = try SceneCutDetector.detectCuts(
        url: url,
        fps: fps,
        isHorizontal: isHoriz,
        segments: segmentsToScan
    )

    let (alignedCuts, stats) = alignCutsAndComputeStats(
        rawCuts: rawCuts,
        slots: audio.richSlots,
        analyzedSegments: segmentsToScan
    )

    let safeFileStem = id.replacingOccurrences(of: " ", with: "_")
    let jsonURL = outDir.appendingPathComponent("\(safeFileStem).json")
    let edlURL = outDir.appendingPathComponent("\(safeFileStem).edl")

    var savedEdlPath: String? = nil
    if writeEDL {
        try? writeCMX3600EDL(cuts: alignedCuts, duration: duration, fps: fps, title: name, reelName: id, to: edlURL)
        savedEdlPath = edlURL.path
    }

    var contactPath: String? = nil
    if let cDir = contactsDir, let prefix = contactPrefix, !alignedCuts.isEmpty {
        let pngURL = cDir.appendingPathComponent("\(prefix).png")
        let sub = String(
            format: "Profile: %@ | Dur: %.1fs (analizzati %.1fs) | BPM: %.1f | Tagli: %d (H:%d F:%d D:%d) | Mediana shot: %.2fs | Beat+DB: %.0f%% | Offset: %+.0fms",
            profile, duration, stats.analyzedDurationSeconds, audio.bpm,
            stats.cutCountTotal, stats.cutCountHard, stats.cutCountFadeBlack, stats.cutCountDissolve,
            stats.shotDurMedian, stats.pctDownbeat + stats.pctBeat, stats.meanSignedOffsetMs
        )
        renderContactSheet(
            videoURL: url,
            cuts: alignedCuts,
            fps: fps,
            headerTitle: "\(id) — \(name)",
            headerSubtitle: sub,
            outputURL: pngURL,
            maxCuts: 16
        )
        if FileManager.default.fileExists(atPath: pngURL.path) {
            contactPath = pngURL.path
        }
    }

    let elapsed = Date().timeIntervalSince(t0)
    print(String(format: "  [DONE] %@ in %.1fs | cuts=%d (hard=%d fade=%d diss=%d) | %.1f cuts/min | medShot=%.2fs | DB=%.0f%% Beat=%.0f%% Sub=%.0f%% Off=%.0f%% | meanOff=%+.0fms",
                 id, elapsed, stats.cutCountTotal, stats.cutCountHard, stats.cutCountFadeBlack, stats.cutCountDissolve,
                 stats.cutsPerMinute, stats.shotDurMedian,
                 stats.pctDownbeat, stats.pctBeat, stats.pctSubBeat, stats.pctOffGrid, stats.meanSignedOffsetMs))
    fflush(stdout)

    let record = AnalyzedVideoRecord(
        id: id,
        profile: profile,
        root: root,
        name: name,
        relPath: relPath,
        path: path,
        durationSeconds: duration,
        width: width,
        height: height,
        fps: fps,
        bpm: audio.bpm,
        usedBeatThisModel: audio.usedBeatThisModel,
        musicRatio: audio.musicRatio,
        musicSegments: audio.musicSegments,
        analyzedSegments: segmentsToScan.map { AnalyzedSegmentRange(startSeconds: $0.start, endSeconds: $0.end) },
        cuts: alignedCuts,
        stats: stats,
        slotCount: audio.richSlots.count,
        musicSlotCount: audio.richSlots.filter(\.isMusicSection).count,
        processingSeconds: elapsed,
        contactSheetPath: contactPath,
        edlPath: savedEdlPath,
        richSlots: includeRichSlots ? audio.richSlots : nil
    )

    let encoder = JSONEncoder()
    encoder.outputFormatting = includeRichSlots ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(record) {
        try? data.write(to: jsonURL)
    }
    return record
}

// MARK: - Main Entrypoint

@main
struct StyleDatasetCLI {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 4 else {
            fputs("Usage:\n  StyleDatasetCLI --calibrate <samples.json> --out <outDir> --contacts <contactsDir>\n  StyleDatasetCLI --extract-all <catalog.json> --out <outDir>\n", stderr)
            exit(1)
        }

        let mode = args[1]
        var inputPath = ""
        var outPath = ""
        var contactsPath: String? = nil
        var maxFilmMusicSec: Double = 420.0

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--calibrate", "--extract-all", "--render-contacts":
                if i + 1 < args.count { inputPath = args[i + 1]; i += 1 }
            case "--out":
                if i + 1 < args.count { outPath = args[i + 1]; i += 1 }
            case "--contacts":
                if i + 1 < args.count { contactsPath = args[i + 1]; i += 1 }
            case "--max-film-music-sec":
                if i + 1 < args.count { maxFilmMusicSec = Double(args[i + 1]) ?? 420.0; i += 1 }
            default:
                break
            }
            i += 1
        }

        let fm = FileManager.default
        let outDir = URL(fileURLWithPath: outPath)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        let contactsDir = contactsPath.map { URL(fileURLWithPath: $0) }
        if let cd = contactsDir {
            try? fm.createDirectory(at: cd, withIntermediateDirectories: true)
        }

        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: inputPath))
            if mode == "--calibrate" {
                let samples = try JSONDecoder().decode([CalibrationSampleInput].self, from: data)
                var results: [AnalyzedVideoRecord] = []
                for (idx, s) in samples.enumerated() {
                    print("\n=== [\(idx + 1)/\(samples.count)] \(s.sample_id) (\(s.profile)) ===")
                    let prefix = "calibration_\(idx + 1)_\(s.profile)"
                    let rec = try await analyzeVideo(
                        id: s.sample_id,
                        profile: s.profile,
                        root: s.root,
                        name: s.name,
                        relPath: s.rel_path,
                        path: s.path,
                        duration: s.duration,
                        width: s.width,
                        height: s.height,
                        fps: s.fps,
                        outDir: outDir,
                        contactsDir: contactsDir,
                        contactPrefix: prefix,
                        includeRichSlots: false
                    )
                    results.append(rec)
                }
                let iso = ISO8601DateFormatter().string(from: Date())
                let summary = CalibrationSummary(generatedAt: iso, samples: results)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let sumURL = outDir.appendingPathComponent("calibration_summary.json")
                try encoder.encode(summary).write(to: sumURL)
                print("\nCALIBRATION_COMPLETE: \(sumURL.path)")
            } else if mode == "--render-contacts" {
                let summary = try JSONDecoder().decode(CalibrationSummary.self, from: data)
                guard let cDir = contactsDir else {
                    fputs("--contacts required for --render-contacts\n", stderr)
                    exit(1)
                }
                for (idx, rec) in summary.samples.enumerated() {
                    let prefix = "calibration_\(idx + 1)_\(rec.profile)"
                    let pngURL = cDir.appendingPathComponent("\(prefix).png")
                    let sub = String(
                        format: "Profile: %@ | Dur: %.1fs (analizzati %.1fs) | BPM: %.1f | Tagli: %d (H:%d F:%d D:%d) | Mediana shot: %.2fs | Beat+DB: %.0f%% | Offset: %+.0fms",
                        rec.profile, rec.durationSeconds, rec.stats.analyzedDurationSeconds, rec.bpm,
                        rec.stats.cutCountTotal, rec.stats.cutCountHard, rec.stats.cutCountFadeBlack, rec.stats.cutCountDissolve,
                        rec.stats.shotDurMedian, rec.stats.pctDownbeat + rec.stats.pctBeat, rec.stats.meanSignedOffsetMs
                    )
                    print("Rendering contact sheet \(prefix).png (\(rec.cuts.count) cuts)...")
                    renderContactSheet(
                        videoURL: URL(fileURLWithPath: rec.path),
                        cuts: rec.cuts,
                        fps: rec.fps,
                        headerTitle: "\(rec.id) — \(rec.name)",
                        headerSubtitle: sub,
                        outputURL: pngURL,
                        maxCuts: 16
                    )
                }
                print("CONTACTS_RENDERED")
            } else if mode == "--extract-all" {
                let catalog = try JSONDecoder().decode(CatalogFile.self, from: data)
                let items = catalog.canonical.filter { !($0.flagged_non_montage ?? false) }
                print(String(format: "Starting extraction of %d videos (maxFilmMusicSec=%.0f)...", items.count, maxFilmMusicSec))
                fflush(stdout)
                for (idx, item) in items.enumerated() {
                    let hashHex = fnv1aHex32(item.rel_path)
                    let safeId = "\(item.profile)_\(hashHex)"
                    let existingJSON = outDir.appendingPathComponent("\(safeId).json")
                    if fm.fileExists(atPath: existingJSON.path) {
                        continue
                    }
                    print("\n=== [\(idx + 1)/\(items.count)] \(item.name) (\(item.profile)) -> \(safeId) ===")
                    fflush(stdout)
                    do {
                        _ = try await analyzeVideo(
                            id: safeId,
                            profile: item.profile,
                            root: item.root,
                            name: item.name,
                            relPath: item.rel_path,
                            path: item.path,
                            duration: item.duration,
                            width: item.width,
                            height: item.height,
                            fps: item.fps,
                            outDir: outDir,
                            contactsDir: nil,
                            contactPrefix: nil,
                            includeRichSlots: true,
                            writeEDL: false,
                            maxFilmMusicSec: maxFilmMusicSec
                        )
                    } catch {
                        fputs("ERROR on \(item.rel_path): \(error.localizedDescription)\n", stderr)
                        fflush(stderr)
                    }
                }
                print("\nEXTRACT_ALL_COMPLETE")
                fflush(stdout)
            } else {
                fputs("Unknown mode: \(mode)\n", stderr)
                exit(1)
            }
        } catch {
            fputs("FATAL: \(error)\n", stderr)
            exit(1)
        }
    }
}
