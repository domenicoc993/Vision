import Accelerate
import AppleVisionBridge
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Metal

private final class SmartFeaturePrint: @unchecked Sendable {
    private let token: Any

    init(_ token: Any) {
        self.token = token
    }

    func distance(to other: SmartFeaturePrint) -> Double? {
        var d = 0.0
        guard VisionBridgeFeaturePrintDistance(token, other.token, &d) else { return nil }
        return d
    }
}

// MARK: - Smart Cull Result

public struct SmartCullRunResult: Sendable {
    public let report: SmartCullReport
    public let selected: [SmartCullSubClipRecord]
    public let savedReportURL: URL?
}

// MARK: - Low-Level DSP

private struct SmartCullLumaGrid {
    static let w = 96
    static let h = 64
    let pixels: [Float]
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let sharpGrid: [Double]
    let globalSharpness: Double
}

private struct SmartCullFrameSample {
    let timeSeconds: Double
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let globalSharpness: Double
    var subjectSharpness: Double
    let motionSpeed: Double
    let motionJerk: Double
    let aesOverall: Double
    let isUtility: Bool
    let category: String
    let topLabel: String
    let faceCount: Int
    let bestFaceQuality: Double
    let faceSharpness: Double
    let hasPeople: Bool
    let featurePrint: SmartFeaturePrint?
    var aesNorm: Double = 0.0
    var sharpNorm: Double = 0.0
    var stabilityNorm: Double = 0.0
    var exposureNorm: Double = 0.0
    var faceComponent: Double = 0.0
    var rawFrameScore: Double = 0.0
    var smoothScore: Double = 0.0
}

private struct SmartCullClipAnalysis {
    let inputIndex: Int
    let input: SmartCullInputClip
    let decodeURL: URL
    let usedProxy: Bool
    let durationSeconds: Double
    var frames: [SmartCullFrameSample]
    let offlineFailed: Bool
}

// MARK: - SmartCullEngine

public enum SmartCullEngine {
    public static func run(
        inputs: [SmartCullInputClip],
        sourceLabel: String,
        options: SmartCullOptions,
        onProgress: (@MainActor @Sendable (SmartCullProgress) -> Void)? = nil
    ) async throws -> SmartCullRunResult {
        let tStart = Date()
        let totalClips = inputs.count
        let totalInputDuration = inputs.reduce(0.0) { $0 + $1.durationSeconds }
        let usesAesthetics = VisionBridgeSupportsAestheticsAPI()

        // Resolve Metal CIContext + LUT once per run
        let mtlDevice = MTLCreateSystemDefaultDevice()
        let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ciContext: CIContext
        if let dev = mtlDevice {
            ciContext = CIContext(mtlDevice: dev, options: [
                .workingColorSpace: NSNull(),
                .outputColorSpace: srgbSpace
            ])
        } else {
            ciContext = CIContext(options: [
                .workingColorSpace: NSNull(),
                .outputColorSpace: srgbSpace
            ])
        }

        let lutParams: LUTParameters?
        switch options.lutMode {
        case .visionConfigured:
            lutParams = LUTEngine.shared.configuredLUTParameters()
        case .panasonicVLog:
            lutParams = LUTEngine.panasonicVLogCubeParameters()
        case .none:
            lutParams = nil
        }

        var clipAnalyses: [SmartCullClipAnalysis] = []
        clipAnalyses.reserveCapacity(totalClips)
        var proxyClipsCount = 0
        var failedClips = 0
        var totalRawDur = 0.0
        var processedDur = 0.0

        for (cIdx, input) in inputs.enumerated() {
            try Task.checkCancellation()
            let item = input.mediaItem
            let useProxy = options.useProxiesWhenAvailable && item.hasProxy && item.proxyURL != nil
            let decodeURL = useProxy ? item.proxyURL! : item.url
            if useProxy { proxyClipsCount += 1 }

            let elapsed = Date().timeIntervalSince(tStart)
            let frac = totalInputDuration > 0.01
                ? min(0.95, processedDur / totalInputDuration)
                : Double(cIdx) / Double(max(1, totalClips))
            let eta: Double? = (frac > 0.04) ? (elapsed * (1.0 - frac) / frac) : nil
            await onProgress?(SmartCullProgress(
                currentIndex: cIdx + 1,
                totalClips: totalClips,
                clipName: item.name,
                phase: useProxy ? "Analisi (Proxy)..." : "Analisi frame...",
                fractionCompleted: frac * 0.90,
                elapsedSeconds: elapsed,
                estimatedRemainingSeconds: eta
            ))

            guard FileManager.default.fileExists(atPath: decodeURL.path) else {
                failedClips += 1
                clipAnalyses.append(SmartCullClipAnalysis(
                    inputIndex: cIdx,
                    input: input,
                    decodeURL: decodeURL,
                    usedProxy: useProxy,
                    durationSeconds: input.durationSeconds,
                    frames: [],
                    offlineFailed: true
                ))
                processedDur += input.durationSeconds
                continue
            }

            let asset = AVURLAsset(url: decodeURL)
            let assetDurCM = (try? await asset.load(.duration)) ?? item.duration
            let assetDur = max(0.0, CMTimeGetSeconds(assetDurCM))
            guard assetDur >= 0.6 else {
                failedClips += 1
                clipAnalyses.append(SmartCullClipAnalysis(
                    inputIndex: cIdx,
                    input: input,
                    decodeURL: decodeURL,
                    usedProxy: useProxy,
                    durationSeconds: input.durationSeconds,
                    frames: [],
                    offlineFailed: false
                ))
                processedDur += input.durationSeconds
                continue
            }

            let segStart = max(0.0, min(assetDur, input.sourceInSeconds))
            let segEnd = max(segStart, min(assetDur, input.sourceOutSeconds))
            let segDur = segEnd - segStart
            guard segDur >= 0.6 else {
                failedClips += 1
                processedDur += input.durationSeconds
                continue
            }
            totalRawDur += segDur

            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 320)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

            var samples: [SmartCullFrameSample] = []
            var prevGrid: SmartCullLumaGrid? = nil
            var prevDx = 0.0
            var prevDy = 0.0
            var stepIdx = 0

            let tStartSample = segStart + min(0.25, segDur * 0.15)
            let tEndSample = max(tStartSample, segEnd - min(0.15, segDur * 0.10))
            var t = tStartSample

            while t <= tEndSample {
                try Task.checkCancellation()

                var preparedCG: CGImage? = nil
                autoreleasepool {
                    let cm = CMTime(seconds: t, preferredTimescale: 600)
                    guard let rawCG = try? gen.copyCGImage(at: cm, actualTime: nil) else { return }
                    preparedCG = prepareFrame(
                        rawCG: rawCG,
                        orientation: input.orientation,
                        lutParams: lutParams,
                        context: ciContext
                    )
                }

                guard let cg = preparedCG else {
                    t += 0.5
                    stepIdx += 1
                    continue
                }

                let grid = computeLumaGrid(from: cg)
                var speed = 0.0
                var jerk = 0.0
                if let pg = prevGrid {
                    let sh = estimateShift(prev: pg, curr: grid)
                    speed = hypot(sh.dx, sh.dy)
                    jerk = hypot(sh.dx - prevDx, sh.dy - prevDy)
                    prevDx = sh.dx
                    prevDy = sh.dy
                }
                prevGrid = grid

                // Apple Neural Engine analysis at 1 fps (every 2nd 0.5s sample)
                if stepIdx % 2 == 0, let pb = makePixelBuffer(from: cg) {
                    let primary = VisionBridgeAnalyzePrimary(pb)
                    let classLabels: [(id: String, confidence: Float)] = primary.classifications.map {
                        ($0.identifier, $0.confidence)
                    }
                    let mapped = classifyEventCategory(labels: classLabels)
                    let subjSharp: Double
                    if primary.hasSalientBox {
                        let salRect = CGRect(
                            x: primary.salientX,
                            y: primary.salientY,
                            width: primary.salientW,
                            height: primary.salientH
                        )
                        subjSharp = boxSharpness(grid: grid.sharpGrid, visionRect: salRect)
                    } else {
                        subjSharp = grid.globalSharpness
                    }

                    var faceCount = 0
                    var bestFaceQ = 0.0
                    var faceSharp = grid.globalSharpness
                    if mapped.hasPeople {
                        let faceRes = VisionBridgeDetectFaces(pb)
                        faceCount = Int(faceRes.faceCount)
                        bestFaceQ = faceRes.bestFaceQuality
                        if faceRes.hasLargestFaceBox {
                            let fRect = CGRect(
                                x: faceRes.faceX,
                                y: faceRes.faceY,
                                width: faceRes.faceW,
                                height: faceRes.faceH
                            )
                            faceSharp = boxSharpness(grid: grid.sharpGrid, visionRect: fRect)
                        }
                    }

                    samples.append(SmartCullFrameSample(
                        timeSeconds: t,
                        meanLuma: grid.meanLuma,
                        contrastStd: grid.contrastStd,
                        darkClipFrac: grid.darkClipFrac,
                        brightClipFrac: grid.brightClipFrac,
                        globalSharpness: grid.globalSharpness,
                        subjectSharpness: subjSharp,
                        motionSpeed: speed,
                        motionJerk: jerk,
                        aesOverall: primary.aesOverall,
                        isUtility: primary.isUtility,
                        category: mapped.category,
                        topLabel: mapped.topLabel,
                        faceCount: faceCount,
                        bestFaceQuality: bestFaceQ,
                        faceSharpness: faceSharp,
                        hasPeople: mapped.hasPeople,
                        featurePrint: primary.featurePrintToken.map { SmartFeaturePrint($0) }
                    ))
                }

                t += 0.5
                stepIdx += 1
            }

            if samples.isEmpty { failedClips += 1 }
            clipAnalyses.append(SmartCullClipAnalysis(
                inputIndex: cIdx,
                input: input,
                decodeURL: decodeURL,
                usedProxy: useProxy,
                durationSeconds: segDur,
                frames: samples,
                offlineFailed: false
            ))
            processedDur += input.durationSeconds
        }

        try Task.checkCancellation()
        await onProgress?(SmartCullProgress(
            currentIndex: totalClips,
            totalClips: totalClips,
            clipName: "",
            phase: "Scoring, deduplica e bilanciamento...",
            fractionCompleted: 0.93,
            elapsedSeconds: Date().timeIntervalSince(tStart),
            estimatedRemainingSeconds: 1.0
        ))

        // 2. Shoot-wide sharpness normalization (10th -> 90th percentile)
        var allSharp: [Double] = []
        for ca in clipAnalyses {
            for f in ca.frames where f.subjectSharpness > 0 {
                allSharp.append(f.subjectSharpness)
            }
        }
        allSharp.sort()
        let sharpP10 = percentile(allSharp, 0.10)
        let sharpP90 = max(sharpP10 + 1e-6, percentile(allSharp, 0.90))

        // 3. Frame scoring + contiguous sub-clip extraction + traces
        var allSubClips: [SmartCullSubClipRecord] = []
        var subClipFPs: [String: SmartFeaturePrint] = [:]
        var rejectedClips: [SmartCullRejectedClipRecord] = []
        var clipTraces: [SmartCullClipTrace] = []
        var subIdxCounter = 0

        for cIdx in 0..<clipAnalyses.count {
            var ca = clipAnalyses[cIdx]
            let item = ca.input.mediaItem
            guard !ca.frames.isEmpty else {
                rejectedClips.append(SmartCullRejectedClipRecord(
                    mediaItemId: item.id,
                    fileName: item.name,
                    matchFileName: item.matchFileName,
                    filePath: item.url.path,
                    durationSeconds: ca.durationSeconds,
                    peakTimeSeconds: ca.input.sourceInSeconds,
                    bestScore: 0.0,
                    aesRaw: 0.0,
                    aesNorm: 0.0,
                    sharpNorm: 0.0,
                    stabilityNorm: 0.0,
                    exposureNorm: 0.0,
                    isUtility: false,
                    reason: ca.offlineFailed ? "Media offline" : "Errore decodifica"
                ))
                continue
            }

            for fIdx in 0..<ca.frames.count {
                var f = ca.frames[fIdx]
                let aesN = usesAesthetics ? clamp01((f.aesOverall + 0.45) / 1.15) : 0.50
                let shpN = clamp01((f.subjectSharpness - sharpP10) / (sharpP90 - sharpP10))
                let stbN = clamp01(1.0 - max(0.0, (f.motionJerk - 2.5) / 8.5) - max(0.0, (f.motionSpeed - 11.0) / 12.0))
                var expN = 1.0
                if f.meanLuma < 0.10 { expN -= (0.10 - f.meanLuma) * 7.5 }
                if f.meanLuma > 0.90 { expN -= (f.meanLuma - 0.90) * 7.5 }
                if f.brightClipFrac > 0.35 { expN -= (f.brightClipFrac - 0.35) * 2.0 }
                if f.darkClipFrac > 0.65 { expN -= (f.darkClipFrac - 0.65) * 2.5 }
                if f.contrastStd < 0.045 { expN -= (0.045 - f.contrastStd) * 14.0 }
                expN = clamp01(expN)

                let faceComp: Double
                if f.faceCount > 0 {
                    let fq = clamp01(f.bestFaceQuality / 0.55)
                    let fShp = clamp01((f.faceSharpness - sharpP10) / (sharpP90 - sharpP10))
                    let baseF = 0.60 * fq + 0.40 * fShp
                    faceComp = f.bestFaceQuality < 0.12 ? baseF * 0.45 : baseF
                } else {
                    faceComp = 0.55 * aesN + 0.45 * shpN
                }

                var score = 0.34 * aesN + 0.24 * shpN + 0.22 * stbN + 0.10 * expN + 0.10 * faceComp
                let isRealUtility = f.isUtility && (aesN < 0.42 || shpN < 0.25)
                if isRealUtility { score *= 0.45 }

                f.aesNorm = aesN
                f.sharpNorm = shpN
                f.stabilityNorm = stbN
                f.exposureNorm = expN
                f.faceComponent = faceComp
                f.rawFrameScore = score
                ca.frames[fIdx] = f
            }

            // Smooth [0.2, 0.6, 0.2]
            for fIdx in 0..<ca.frames.count {
                let sPrev = fIdx > 0 ? ca.frames[fIdx - 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                let sCur = ca.frames[fIdx].rawFrameScore
                let sNext = fIdx + 1 < ca.frames.count ? ca.frames[fIdx + 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                ca.frames[fIdx].smoothScore = 0.2 * sPrev + 0.6 * sCur + 0.2 * sNext
            }
            clipAnalyses[cIdx] = ca

            // Persist compact per-second trace for AI vs Manual diagnostics
            clipTraces.append(SmartCullClipTrace(
                mediaItemId: item.id,
                fileName: item.name,
                matchFileName: item.matchFileName,
                durationSeconds: CMTimeGetSeconds(item.duration),
                analyzedStart: ca.input.sourceInSeconds,
                analyzedEnd: ca.input.sourceOutSeconds,
                usedProxy: ca.usedProxy,
                frames: ca.frames.map {
                    SmartCullFrameMetric(
                        timeSeconds: $0.timeSeconds,
                        aesRaw: $0.aesOverall,
                        aesNorm: $0.aesNorm,
                        sharpNorm: $0.sharpNorm,
                        stabilityNorm: $0.stabilityNorm,
                        exposureNorm: $0.exposureNorm,
                        faceCount: $0.faceCount,
                        bestFaceQuality: $0.bestFaceQuality,
                        isUtility: $0.isUtility,
                        category: $0.category,
                        rawScore: $0.rawFrameScore,
                        smoothScore: $0.smoothScore
                    )
                }
            ))

            let frameGate = 0.34
            var usable = ca.frames.map {
                let realUtil = $0.isUtility && ($0.aesNorm < 0.42 || $0.sharpNorm < 0.25)
                return !realUtil && $0.smoothScore >= frameGate && $0.stabilityNorm >= 0.20 && $0.exposureNorm >= 0.24
            }
            // Bridge isolated 1s dip
            if usable.count >= 3 {
                for idx in 1..<(usable.count - 1) {
                    let realUtil = ca.frames[idx].isUtility && (ca.frames[idx].aesNorm < 0.42 || ca.frames[idx].sharpNorm < 0.25)
                    if !usable[idx] && usable[idx - 1] && usable[idx + 1] && !realUtil {
                        usable[idx] = true
                    }
                }
            }

            // Contiguous runs
            var runs: [(Int, Int)] = []
            var rStart: Int? = nil
            for idx in 0..<usable.count {
                if usable[idx] && rStart == nil {
                    rStart = idx
                } else if !usable[idx], let st = rStart {
                    runs.append((st, idx - 1))
                    rStart = nil
                }
            }
            if let st = rStart { runs.append((st, usable.count - 1)) }

            // Split long runs (>16s) at FeaturePrint scene cuts (>=0.72) or >=14s
            var finalRuns: [(Int, Int)] = []
            for (a, b) in runs {
                let durRun = ca.frames[b].timeSeconds - ca.frames[a].timeSeconds + 1.0
                if durRun <= 16.0 {
                    finalRuns.append((a, b))
                    continue
                }
                var segStart = a
                for k in (a + 4)...max(a + 4, b - 4) {
                    let curDur = ca.frames[k].timeSeconds - ca.frames[segStart].timeSeconds
                    var fpJump = 0.0
                    if let fpA = ca.frames[k - 1].featurePrint,
                       let fpB = ca.frames[k].featurePrint,
                       let d = fpA.distance(to: fpB) {
                        fpJump = d
                    }
                    if curDur >= 5.0 && (fpJump >= 0.72 || curDur >= 14.0) {
                        finalRuns.append((segStart, k - 1))
                        segStart = k
                    }
                }
                finalRuns.append((segStart, b))
            }

            let maxSubDur = options.maxSubClipDuration.seconds
            var keptForThisClip = 0
            for (a, b) in finalRuns {
                let rawIn = max(ca.input.sourceInSeconds, ca.frames[a].timeSeconds - 0.25)
                let rawOut = min(ca.input.sourceOutSeconds, ca.frames[b].timeSeconds + 0.75)
                let segDur = rawOut - rawIn
                guard segDur >= 1.8 else { continue }

                var peakIdx = a
                for k in a...b where ca.frames[k].rawFrameScore > ca.frames[peakIdx].rawFrameScore {
                    peakIdx = k
                }
                let peakFrame = ca.frames[peakIdx]

                var srcIn = rawIn
                var srcOut = rawOut
                if let cap = maxSubDur, segDur > cap {
                    srcIn = max(rawIn, peakFrame.timeSeconds - cap * 0.45)
                    srcOut = min(rawOut, srcIn + cap)
                    if srcOut - srcIn < cap {
                        srcIn = max(rawIn, srcOut - cap)
                    }
                }

                var catCounts: [String: Int] = [:]
                var sumS = 0.0, sumAR = 0.0, sumA = 0.0, sumSh = 0.0, sumSt = 0.0, sumE = 0.0
                var maxFaces = 0, maxFaceQ = 0.0
                for k in a...b {
                    let f = ca.frames[k]
                    catCounts[f.category, default: 0] += 1
                    sumS += f.rawFrameScore
                    sumAR += f.aesOverall
                    sumA += f.aesNorm
                    sumSh += f.sharpNorm
                    sumSt += f.stabilityNorm
                    sumE += f.exposureNorm
                    if f.faceCount > maxFaces { maxFaces = f.faceCount }
                    if f.bestFaceQuality > maxFaceQ { maxFaceQ = f.bestFaceQuality }
                }
                let cnt = Double(max(1, b - a + 1))
                let domCat = catCounts.max(by: { $0.value < $1.value })?.key ?? peakFrame.category

                subIdxCounter += 1
                let sid = String(format: "sc_%03d", subIdxCounter)
                let cand = SmartCullSubClipRecord(
                    id: sid,
                    inputIndex: ca.inputIndex,
                    mediaItemId: item.id,
                    fileName: item.name,
                    matchFileName: item.matchFileName,
                    filePath: item.url.path,
                    clipDurationSeconds: max(0.0, CMTimeGetSeconds(item.duration)),
                    sourceIn: srcIn,
                    sourceOut: srcOut,
                    duration: srcOut - srcIn,
                    peakTimeSeconds: min(max(srcIn + 0.1, peakFrame.timeSeconds), srcOut - 0.1),
                    orientationRaw: ca.input.orientation.rawValue,
                    category: domCat,
                    topLabel: peakFrame.topLabel,
                    meanScore: sumS / cnt,
                    peakScore: peakFrame.rawFrameScore,
                    aesRaw: sumAR / cnt,
                    aesNorm: sumA / cnt,
                    sharpNorm: sumSh / cnt,
                    stabilityNorm: sumSt / cnt,
                    exposureNorm: sumE / cnt,
                    faceCount: maxFaces,
                    bestFaceQuality: maxFaceQ,
                    utilityFlag: false,
                    priority: nil,
                    status: "candidate",
                    isDuplicateOf: nil,
                    duplicateDistance: nil,
                    rejectReason: nil
                )
                allSubClips.append(cand)
                if let fp = peakFrame.featurePrint {
                    subClipFPs[sid] = fp
                }
                keptForThisClip += 1
            }

            if keptForThisClip == 0 {
                let bestF = ca.frames.max(by: { $0.rawFrameScore < $1.rawFrameScore })!
                let utilFrac = Double(ca.frames.filter { $0.isUtility && ($0.aesNorm < 0.42 || $0.sharpNorm < 0.25) }.count) / Double(ca.frames.count)
                let bestIsRealUtil = bestF.isUtility && (bestF.aesNorm < 0.42 || bestF.sharpNorm < 0.25)
                let reason: String
                if utilFrac >= 0.50 || bestIsRealUtil {
                    reason = "Utility / Scarto tecnico"
                } else if bestF.stabilityNorm < 0.25 {
                    reason = "Mossa / Strappo camera"
                } else if bestF.exposureNorm < 0.30 {
                    reason = "Esposizione critica"
                } else if bestF.sharpNorm < 0.25 {
                    reason = "Sfocata / Fuori fuoco"
                } else if ca.durationSeconds < 2.2 {
                    reason = "Troppo breve (<1.8s)"
                } else {
                    reason = "Qualità estetica bassa"
                }
                rejectedClips.append(SmartCullRejectedClipRecord(
                    mediaItemId: item.id,
                    fileName: item.name,
                    matchFileName: item.matchFileName,
                    filePath: item.url.path,
                    durationSeconds: ca.durationSeconds,
                    peakTimeSeconds: bestF.timeSeconds,
                    bestScore: bestF.rawFrameScore,
                    aesRaw: bestF.aesOverall,
                    aesNorm: bestF.aesNorm,
                    sharpNorm: bestF.sharpNorm,
                    stabilityNorm: bestF.stabilityNorm,
                    exposureNorm: bestF.exposureNorm,
                    isUtility: bestF.isUtility,
                    reason: reason
                ))
            }
        }

        // 4. Anti-duplicate greedy complete-link clustering
        let scoreSortedIndices = (0..<allSubClips.count).sorted {
            let sa = 0.55 * allSubClips[$0].meanScore + 0.45 * allSubClips[$0].peakScore
            let sb = 0.55 * allSubClips[$1].meanScore + 0.45 * allSubClips[$1].peakScore
            return sa > sb
        }

        var uniqueIndices: [Int] = []
        var duplicatePairs: [SmartCullDuplicatePairRecord] = []
        if let thresholds = options.dedupStrength.thresholds {
            for idx in scoreSortedIndices {
                let cand = allSubClips[idx]
                guard let fpCand = subClipFPs[cand.id] else {
                    uniqueIndices.append(idx)
                    continue
                }
                var matchedWinner: Int? = nil
                var matchedDist = 1.0
                for wIdx in uniqueIndices {
                    let winner = allSubClips[wIdx]
                    guard let fpW = subClipFPs[winner.id],
                          let dVal = fpW.distance(to: fpCand) else { continue }
                    let thresh = (winner.mediaItemId == cand.mediaItemId) ? thresholds.sameClip : thresholds.crossClip
                    if dVal < thresh && dVal < matchedDist {
                        matchedWinner = wIdx
                        matchedDist = dVal
                    }
                }
                if let wIdx = matchedWinner {
                    let winner = allSubClips[wIdx]
                    allSubClips[idx].status = "duplicate"
                    allSubClips[idx].isDuplicateOf = winner.id
                    allSubClips[idx].duplicateDistance = matchedDist
                    allSubClips[idx].rejectReason = "Doppione di \(winner.fileName)"
                    duplicatePairs.append(SmartCullDuplicatePairRecord(
                        winnerId: winner.id,
                        winnerFile: winner.fileName,
                        winnerPeakTime: winner.peakTimeSeconds,
                        winnerScore: 0.55 * winner.meanScore + 0.45 * winner.peakScore,
                        dupId: cand.id,
                        dupFile: cand.fileName,
                        dupPeakTime: cand.peakTimeSeconds,
                        dupScore: 0.55 * cand.meanScore + 0.45 * cand.peakScore,
                        distance: matchedDist,
                        category: winner.category
                    ))
                } else {
                    uniqueIndices.append(idx)
                }
            }
            duplicatePairs.sort { $0.distance < $1.distance }
        } else {
            uniqueIndices = scoreSortedIndices
        }

        // 5. Balanced net selection with category + same-file diversity
        let targetNetSec = totalRawDur * options.targetNetRatio
        var pool = uniqueIndices.sorted {
            let sa = 0.55 * allSubClips[$0].meanScore + 0.45 * allSubClips[$0].peakScore
            let sb = 0.55 * allSubClips[$1].meanScore + 0.45 * allSubClips[$1].peakScore
            return sa > sb
        }

        var selectedIndices: [Int] = []
        var catPicked: [String: Int] = [:]
        var filePicked: [UUID: Int] = [:]
        var cumNet = 0.0

        while !pool.isEmpty && cumNet < targetNetSec {
            var bestPos = 0
            var bestEff = -10.0
            for (pos, idx) in pool.enumerated() {
                let c = allSubClips[idx]
                let base = 0.55 * c.meanScore + 0.45 * c.peakScore
                let catPenalty = min(0.08, Double(catPicked[c.category, default: 0]) * 0.004)
                let filePenalty = min(0.075, Double(filePicked[c.mediaItemId, default: 0]) * 0.025)
                let eff = base - catPenalty - filePenalty
                if eff > bestEff {
                    bestEff = eff
                    bestPos = pos
                }
            }
            let chosenIdx = pool.remove(at: bestPos)
            let chosen = allSubClips[chosenIdx]
            selectedIndices.append(chosenIdx)
            cumNet += chosen.duration
            catPicked[chosen.category, default: 0] += 1
            filePicked[chosen.mediaItemId, default: 0] += 1
        }

        let targetPctLabel = Int((options.targetNetRatio * 100.0).rounded())
        for idx in pool {
            allSubClips[idx].status = "rejected_low_score"
            allSubClips[idx].rejectReason = "Fuori soglia \(targetPctLabel)% (score inferiore)"
        }

        // Assign P1 (top ~28%), P2 (next ~47%), P3 (remaining ~25%)
        let selCount = selectedIndices.count
        let p1End = selCount > 0 ? max(1, Int((Double(selCount) * 0.28).rounded())) : 0
        let p2End = selCount > 0 ? max(p1End, Int((Double(selCount) * 0.75).rounded())) : 0
        var p1Cnt = 0, p2Cnt = 0, p3Cnt = 0
        var p1Dur = 0.0, p2Dur = 0.0, p3Dur = 0.0
        for (rank, idx) in selectedIndices.enumerated() {
            if rank < p1End {
                allSubClips[idx].priority = 1
                allSubClips[idx].status = "P1"
                p1Cnt += 1
                p1Dur += allSubClips[idx].duration
            } else if rank < p2End {
                allSubClips[idx].priority = 2
                allSubClips[idx].status = "P2"
                p2Cnt += 1
                p2Dur += allSubClips[idx].duration
            } else {
                allSubClips[idx].priority = 3
                allSubClips[idx].status = "P3"
                p3Cnt += 1
                p3Dur += allSubClips[idx].duration
            }
        }

        // Sort final selected chronologically by input order & sourceIn
        let finalSelected = selectedIndices.map { allSubClips[$0] }.sorted {
            if $0.inputIndex != $1.inputIndex { return $0.inputIndex < $1.inputIndex }
            return $0.sourceIn < $1.sourceIn
        }

        var rejByReason: [String: Int] = [:]
        for rc in rejectedClips { rejByReason[rc.reason, default: 0] += 1 }
        var selByCat: [String: Int] = [:]
        for sc in finalSelected { selByCat[sc.category, default: 0] += 1 }

        let elapsedSec = Date().timeIntervalSince(tStart)
        let project = EditorProject.shared
        let report = SmartCullReport(
            reportId: UUID(),
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            projectId: project.projectId,
            projectName: project.projectName,
            sourceLabel: sourceLabel,
            generatedTimelineId: nil,
            generatedTimelineName: options.outputSelectionName,
            options: options,
            usedAestheticsAPI: usesAesthetics,
            proxyClipsCount: proxyClipsCount,
            totalClips: totalClips,
            failedClips: failedClips,
            totalRawDurationSec: totalRawDur,
            totalNetDurationSec: cumNet,
            netPercentOfRaw: totalRawDur > 0 ? (cumNet * 100.0 / totalRawDur) : 0.0,
            elapsedSec: elapsedSec,
            sharpP10: sharpP10,
            sharpP90: sharpP90,
            p1Count: p1Cnt,
            p1DurationSec: p1Dur,
            p2Count: p2Cnt,
            p2DurationSec: p2Dur,
            p3Count: p3Cnt,
            p3DurationSec: p3Dur,
            duplicateCount: duplicatePairs.count,
            rejectedClipCount: rejectedClips.count,
            rejectedLowScoreCount: pool.count,
            rejectedByReason: rejByReason,
            selectedByCategory: selByCat,
            candidates: allSubClips,
            duplicatePairs: duplicatePairs,
            rejectedClips: rejectedClips,
            clipTraces: clipTraces
        )

        let savedURL = SmartCullReportStore.save(report)
        await onProgress?(SmartCullProgress(
            currentIndex: totalClips,
            totalClips: totalClips,
            clipName: "",
            phase: "Completato",
            fractionCompleted: 1.0,
            elapsedSeconds: elapsedSec,
            estimatedRemainingSeconds: 0.0
        ))

        return SmartCullRunResult(report: report, selected: finalSelected, savedReportURL: savedURL)
    }

    // MARK: - Build Vision Selection Timeline

    public static func buildSelectionTimeline(
        name: String,
        selected: [SmartCullSubClipRecord],
        mediaById: [UUID: MediaItem],
        sourceFormat: TimelineFormat?,
        options: SmartCullOptions
    ) -> TimelineModel {
        let sel = TimelineModel(name: name, isSelection: true)
        sel.format = sourceFormat ?? .fhdLandscape

        var cursor = CMTime.zero
        for rec in selected {
            guard let item = mediaById[rec.mediaItemId] else { continue }
            let sIn = CMTime(seconds: rec.sourceIn, preferredTimescale: 600)
            let sOut = CMTime(seconds: rec.sourceOut, preferredTimescale: 600)
            let dur = max(.zero, CMTimeSubtract(sOut, sIn))
            guard CMTimeGetSeconds(dur) >= 0.1 else { continue }

            let includeAudio = options.includeLinkedAudio && item.hasAudio
            let linkId: UUID? = includeAudio ? UUID() : nil
            let orient = ClipOrientation(rawValue: rec.orientationRaw) ?? item.orientation
            let markers = options.addPeakMarkers ? [rec.peakTimeSeconds] : []

            let vClip = TimelineClip(
                mediaItem: item,
                sourceIn: sIn,
                sourceOut: sOut,
                timelineStart: cursor,
                trackIndex: 0,
                mediaType: .video,
                orientation: orient,
                linkGroupId: linkId,
                markers: markers,
                priority: rec.priority,
                selectionSourceIn: rec.sourceIn,
                selectionSourceOut: rec.sourceOut
            )
            sel.videoTracks[0].clips.append(vClip)

            if includeAudio {
                let aClip = TimelineClip(
                    mediaItem: item,
                    sourceIn: sIn,
                    sourceOut: sOut,
                    timelineStart: cursor,
                    trackIndex: 0,
                    mediaType: .audio,
                    orientation: .normal,
                    linkGroupId: linkId,
                    markers: markers,
                    priority: rec.priority,
                    selectionSourceIn: rec.sourceIn,
                    selectionSourceOut: rec.sourceOut
                )
                sel.audioTracks[0].clips.append(aClip)
            }

            cursor = CMTimeAdd(cursor, dur)
        }
        return sel
    }

    // MARK: - Helpers

    private static func clamp01(_ x: Double) -> Double {
        max(0.0, min(1.0, x))
    }

    private static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
        return sorted[idx]
    }

    private static func makePixelBuffer(from cg: CGImage) -> CVPixelBuffer? {
        let w = cg.width
        let h = cg.height
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        var pbOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            w,
            h,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pbOut
        )
        guard status == kCVReturnSuccess, let pb = pbOut else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        if let ctx = CGContext(
            data: base,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bpr,
            space: cs,
            bitmapInfo: bitmapInfo
        ) {
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return pb
        }
        return nil
    }

    private static func prepareFrame(
        rawCG: CGImage,
        orientation: ClipOrientation,
        lutParams: LUTParameters?,
        context: CIContext
    ) -> CGImage? {
        if orientation == .normal && lutParams == nil {
            return rawCG
        }
        var img = CIImage(cgImage: rawCG, options: [.colorSpace: NSNull()])
        if let lut = lutParams {
            img = LUTEngine.apply(lut, to: img)
        }
        switch orientation {
        case .normal:
            break
        case .rotate90:
            img = img.oriented(.right)
        case .rotate180:
            img = img.oriented(.down)
        case .rotate270:
            img = img.oriented(.left)
        }
        return context.createCGImage(img, from: img.extent)
    }

    private static func computeLumaGrid(from cg: CGImage) -> SmartCullLumaGrid {
        let w = SmartCullLumaGrid.w
        let h = SmartCullLumaGrid.h
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        var pixels = [Float](repeating: 0, count: w * h)
        var sum = 0.0
        var sumSq = 0.0
        var dark = 0
        var bright = 0
        let inv255: Float = 1.0 / 255.0

        for i in 0..<(w * h) {
            let off = i * 4
            let l = (0.299 * Float(rgba[off]) + 0.587 * Float(rgba[off + 1]) + 0.114 * Float(rgba[off + 2])) * inv255
            pixels[i] = l
            let d = Double(l)
            sum += d
            sumSq += d * d
            if l < 0.04 { dark += 1 }
            if l > 0.96 { bright += 1 }
        }
        let n = Double(w * h)
        let mean = sum / n
        let std = sqrt(max(0.0, sumSq / n - mean * mean))

        let cols = 8
        let rows = 6
        var sharpGrid = [Double](repeating: 0.0, count: cols * rows)
        var cellCounts = [Int](repeating: 0, count: cols * rows)
        var gSum = 0.0
        var gCnt = 0
        for y in 1..<(h - 1) {
            let ry = min(rows - 1, (y * rows) / h)
            for x in 1..<(w - 1) {
                let cx = min(cols - 1, (x * cols) / w)
                let idx = y * w + x
                let lap = Double(
                    4.0 * pixels[idx] - pixels[idx - 1] - pixels[idx + 1] - pixels[idx - w] - pixels[idx + w]
                )
                let lapSq = lap * lap
                sharpGrid[ry * cols + cx] += lapSq
                cellCounts[ry * cols + cx] += 1
                gSum += lapSq
                gCnt += 1
            }
        }
        for i in 0..<(cols * rows) where cellCounts[i] > 0 {
            sharpGrid[i] /= Double(cellCounts[i])
        }
        let gSharp = gCnt > 0 ? gSum / Double(gCnt) : 0.0

        return SmartCullLumaGrid(
            pixels: pixels,
            meanLuma: mean,
            contrastStd: std,
            darkClipFrac: Double(dark) / n,
            brightClipFrac: Double(bright) / n,
            sharpGrid: sharpGrid,
            globalSharpness: gSharp
        )
    }

    private static func estimateShift(prev: SmartCullLumaGrid, curr: SmartCullLumaGrid) -> (dx: Double, dy: Double) {
        let w = SmartCullLumaGrid.w
        let h = SmartCullLumaGrid.h
        let maxShift = 10
        let cropX0 = 16
        let cropX1 = w - 16
        let cropY0 = 12
        let cropY1 = h - 12

        var bestSAD = Float.greatestFiniteMagnitude
        var bestDx = 0
        var bestDy = 0

        for dy in stride(from: -maxShift, through: maxShift, by: 2) {
            for dx in stride(from: -maxShift, through: maxShift, by: 2) {
                var sad: Float = 0
                for y in stride(from: cropY0, to: cropY1, by: 2) {
                    let rowA = y * w
                    let rowB = (y + dy) * w
                    for x in stride(from: cropX0, to: cropX1, by: 2) {
                        sad += abs(prev.pixels[rowA + x] - curr.pixels[rowB + x + dx])
                    }
                }
                if sad < bestSAD {
                    bestSAD = sad
                    bestDx = dx
                    bestDy = dy
                }
            }
        }

        let cDx = bestDx
        let cDy = bestDy
        for dy in max(-maxShift, cDy - 1)...min(maxShift, cDy + 1) {
            for dx in max(-maxShift, cDx - 1)...min(maxShift, cDx + 1) {
                var sad: Float = 0
                for y in stride(from: cropY0, to: cropY1, by: 2) {
                    let rowA = y * w
                    let rowB = (y + dy) * w
                    for x in stride(from: cropX0, to: cropX1, by: 2) {
                        sad += abs(prev.pixels[rowA + x] - curr.pixels[rowB + x + dx])
                    }
                }
                if sad < bestSAD {
                    bestSAD = sad
                    bestDx = dx
                    bestDy = dy
                }
            }
        }

        return (Double(bestDx), Double(bestDy))
    }

    private static func boxSharpness(grid: [Double], visionRect: CGRect) -> Double {
        let cols = 8
        let rows = 6
        let x0 = max(0.0, min(1.0, Double(visionRect.minX)))
        let x1 = max(x0 + 0.01, min(1.0, Double(visionRect.maxX)))
        let yTop = max(0.0, min(1.0, Double(1.0 - visionRect.maxY)))
        let yBot = max(yTop + 0.01, min(1.0, Double(1.0 - visionRect.minY)))

        let c0 = max(0, min(cols - 1, Int(floor(x0 * Double(cols)))))
        let c1 = max(c0, min(cols - 1, Int(ceil(x1 * Double(cols))) - 1))
        let r0 = max(0, min(rows - 1, Int(floor(yTop * Double(rows)))))
        let r1 = max(r0, min(rows - 1, Int(ceil(yBot * Double(rows))) - 1))

        var vals: [Double] = []
        for r in r0...r1 {
            for c in c0...c1 {
                vals.append(grid[r * cols + c])
            }
        }
        guard !vals.isEmpty else { return 0.0 }
        vals.sort()
        // 85th percentile preserves crisp in-focus edges on shallow-DOF macro shots
        return vals[min(vals.count - 1, Int(Double(vals.count - 1) * 0.85))]
    }

    private static func classifyEventCategory(labels: [(id: String, confidence: Float)]) -> (category: String, hasPeople: Bool, topLabel: String) {
        let peopleKeywords = ["people", "adult", "person", "portrait", "crowd", "audience", "man", "woman", "face", "human", "smile", "group", "clothing", "suit", "dress", "conversation"]
        let foodKeywords = ["food", "drink", "beverage", "wine", "champagne", "cocktail", "glass", "bottle", "dessert", "cake", "pastry", "meal", "dish", "plate", "coffee", "tableware", "buffet", "cup"]
        let logoKeywords = ["text", "sign", "logo", "poster", "banner", "billboard", "letter", "font", "document", "book", "label", "typography", "whiteboard"]
        let exteriorKeywords = ["outdoor", "sky", "building", "architecture", "street", "road", "city", "car", "night", "tree", "plant", "facade", "urban", "park"]
        let interiorKeywords = ["room", "interior", "furniture", "chair", "table", "lamp", "light", "shelf", "ceiling", "floor", "hall", "corridor", "door", "window", "sofa", "couch", "sink", "bathroom", "tile", "ceramic", "counter", "display"]
        let detailKeywords = ["material", "wood", "metal", "stone", "ceramic", "porcelain", "texture", "gadget", "electronics", "object", "tool", "flower", "bouquet", "decoration", "ribbon", "jewelry", "glassware", "faucet", "appliance", "vase"]

        var sPeople = 0.0, sFood = 0.0, sLogo = 0.0, sExt = 0.0, sInt = 0.0, sDet = 0.0
        var maxFaceTrigger = 0.0
        for (id, conf) in labels {
            let low = id.lowercased()
            let c = Double(conf)
            if peopleKeywords.contains(where: { low.contains($0) }) {
                sPeople += c
                if ["people", "adult", "person", "portrait", "crowd", "face", "man", "woman"].contains(where: { low.contains($0) }) {
                    maxFaceTrigger = max(maxFaceTrigger, c)
                }
            }
            if foodKeywords.contains(where: { low.contains($0) }) { sFood += c }
            if logoKeywords.contains(where: { low.contains($0) }) { sLogo += c }
            if exteriorKeywords.contains(where: { low.contains($0) }) { sExt += c }
            if interiorKeywords.contains(where: { low.contains($0) }) { sInt += c }
            if detailKeywords.contains(where: { low.contains($0) }) { sDet += c }
        }

        let topLabel = labels.first?.id ?? "unknown"
        let hasPeople = maxFaceTrigger >= 0.22

        if sFood >= 0.45 && sFood >= sPeople * 0.65 {
            return ("Food & Brindisi", hasPeople, topLabel)
        }
        if sLogo >= 0.55 && sPeople < 0.60 {
            return ("Insegna/Logo", hasPeople, topLabel)
        }
        if sPeople >= 1.15 || maxFaceTrigger >= 0.55 {
            if labels.contains(where: { $0.id.lowercased().contains("portrait") && $0.confidence >= 0.25 }) {
                return ("Ritratto/Volti", hasPeople, topLabel)
            }
            return ("Persone/Gruppo", hasPeople, topLabel)
        }
        if sExt >= 0.65 && sExt >= sInt {
            return ("Esterni/Location", hasPeople, topLabel)
        }
        if sDet >= 0.50 && sDet >= sInt * 0.85 {
            return ("Dettaglio/Prodotto", hasPeople, topLabel)
        }
        if sInt >= 0.35 {
            return ("Showroom/Interni", hasPeople, topLabel)
        }
        if hasPeople {
            return ("Persone/Gruppo", true, topLabel)
        }
        return ("Dettaglio/Prodotto", false, topLabel)
    }
}
