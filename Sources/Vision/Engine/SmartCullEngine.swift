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
    public let discarded: [SmartCullSubClipRecord]
    public let detectedClipOrientations: [UUID: ClipOrientation]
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

private struct SmartCullMotionStep {
    let time: Double
    var dx: Double
    var dy: Double
    var speed: Double
    var jerk: Double
    var detailed: SmartCullMotionSample
}

private struct SmartCullFrameSample {
    let timeSeconds: Double
    let motionStepIndex: Int
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let globalSharpness: Double
    var subjectSharpness: Double
    var motionSpeed: Double
    var motionJerk: Double
    var speedNext: Double = 0.0
    var jerkNext: Double = 0.0
    var speedLocalMax3: Double = 0.0
    var jerkLocalMax3: Double = 0.0
    var directionChange: Double = 0.0
    var fpDistPrev: Double = 0.0
    var fpDistNext: Double = 0.0
    let salientArea: Double
    let salientCenterDist: Double
    let salientCx: Double
    let salientCy: Double
    let hasSalientBox: Bool
    var salientShift: Double = 0.0
    let aesOverall: Double
    let isUtility: Bool
    let category: String
    let topLabel: String
    let faceCount: Int
    let smilingFaceCount: Int
    let openEyesFaceCount: Int
    let lookingAtCameraCount: Int
    let bestFaceQuality: Double
    let humanEmotionScore: Double
    let faceSharpness: Double
    let hasPeople: Bool
    let featurePrint: SmartFeaturePrint?
    var aesNorm: Double = 0.0
    var sharpNorm: Double = 0.0
    var sharpGlobalNorm: Double = 0.0
    var stabilityNorm: Double = 0.0
    var exposureNorm: Double = 0.0
    var faceComponent: Double = 0.0
    var rawFrameScore: Double = 0.0
    var smoothScore: Double = 0.0
    var keepProbability: Double = 0.0
    var motionDetail: SmartCullMotionSample = .zero
    var motionFlag: SmartCullMotionFlag = .clean
    var motionSeverity: SmartCullMotionSeverity = .none
    var frameOrientation: ClipOrientation = .normal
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

            // Stage 0: Fast clip-level base orientation pre-check (only when clip is currently .normal)
            var baseOrient: ClipOrientation = input.orientation
            var rawOrientVotes: [ClipOrientation: Double] = [.normal: 0, .rotate90: 0, .rotate180: 0, .rotate270: 0]
            if options.autoDetectOrientation && input.orientation == .normal {
                let sampleFracs = [0.25, 0.50, 0.75]
                for frac in sampleFracs {
                    let probeT = segStart + segDur * frac
                    autoreleasepool {
                        guard let rawCG = try? gen.copyCGImage(at: CMTime(seconds: probeT, preferredTimescale: 600), actualTime: nil),
                              let rawPB = makePixelBuffer(from: rawCG) else { return }
                        let oRes = VisionBridgeDetectFrameOrientation(rawPB)
                        rawOrientVotes[.normal, default: 0] += oRes.vote0
                        rawOrientVotes[.rotate90, default: 0] += oRes.vote90
                        rawOrientVotes[.rotate180, default: 0] += oRes.vote180
                        rawOrientVotes[.rotate270, default: 0] += oRes.vote270
                    }
                }
                let totV = rawOrientVotes.values.reduce(0, +)
                if totV >= 1.2, let winner = rawOrientVotes.max(by: { $0.value < $1.value }) {
                    if winner.value >= totV * 0.55 {
                        baseOrient = winner.key
                    }
                }
            }

            var currentActiveOrient: ClipOrientation = baseOrient
            var samples: [SmartCullFrameSample] = []
            var motionSteps: [SmartCullMotionStep] = []
            var prevGrid: SmartCullLumaGrid? = nil
            var prevTime: Double = 0.0
            var prevDx = 0.0
            var prevDy = 0.0
            var prevPanDxNorm = 0.0
            var prevPanDyNorm = 0.0
            var stepIdx = 0

            let tStartSample = segStart + min(0.25, segDur * 0.15)
            let tEndSample = max(tStartSample, segEnd - min(0.15, segDur * 0.10))
            var t = tStartSample

            while t <= tEndSample {
                try Task.checkCancellation()

                var rawFrameCG: CGImage? = nil
                autoreleasepool {
                    let cm = CMTime(seconds: t, preferredTimescale: 600)
                    rawFrameCG = try? gen.copyCGImage(at: cm, actualTime: nil)
                }
                guard let rawCG = rawFrameCG else {
                    t += 0.5
                    stepIdx += 1
                    continue
                }

                // Per-frame orientation check (at 1fps) so mid-clip camera rotations get rotated BEFORE AI analysis!
                var frameOrientForStep = currentActiveOrient
                if options.autoDetectOrientation && input.orientation == .normal && stepIdx % 2 == 0 {
                    autoreleasepool {
                        if let rawPB = makePixelBuffer(from: rawCG) {
                            let oRes = VisionBridgeDetectFrameOrientation(rawPB)
                            let pairs: [(ClipOrientation, Double)] = [
                                (.normal, oRes.vote0),
                                (.rotate90, oRes.vote90),
                                (.rotate180, oRes.vote180),
                                (.rotate270, oRes.vote270)
                            ]
                            let totW = pairs.reduce(0.0) { $0 + $1.1 }
                            if totW >= 1.2, let win = pairs.max(by: { $0.1 < $1.1 }) {
                                let curW = pairs.first(where: { $0.0 == currentActiveOrient })?.1 ?? 0.0
                                if win.0 != currentActiveOrient && win.1 >= max(1.2, curW * 1.6) {
                                    frameOrientForStep = win.0
                                    currentActiveOrient = win.0
                                } else if win.0 == currentActiveOrient {
                                    frameOrientForStep = win.0
                                }
                            }
                        }
                    }
                }

                var preparedCG: CGImage? = nil
                autoreleasepool {
                    preparedCG = prepareFrame(
                        rawCG: rawCG,
                        orientation: frameOrientForStep,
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
                var dx = 0.0
                var dy = 0.0
                var speed = 0.0
                var jerk = 0.0
                var detailedMotion: SmartCullMotionSample = .zero
                if let pg = prevGrid {
                    let sh = estimateShift(prev: pg, curr: grid)
                    dx = sh.dx
                    dy = sh.dy
                    speed = hypot(dx, dy)
                    jerk = hypot(dx - prevDx, dy - prevDy)
                    prevDx = dx
                    prevDy = dy

                    detailedMotion = SmartCullCameraMotionAnalyzer.analyze(
                        prev: pg.pixels,
                        curr: grid.pixels,
                        width: SmartCullLumaGrid.w,
                        height: SmartCullLumaGrid.h,
                        timeSeconds: t,
                        dtSeconds: max(0.1, t - prevTime),
                        prevPanDxNorm: prevPanDxNorm,
                        prevPanDyNorm: prevPanDyNorm
                    )
                    prevPanDxNorm = detailedMotion.panDxNorm
                    prevPanDyNorm = detailedMotion.panDyNorm
                }
                prevGrid = grid
                prevTime = t
                let mIdx = motionSteps.count
                motionSteps.append(SmartCullMotionStep(time: t, dx: dx, dy: dy, speed: speed, jerk: jerk, detailed: detailedMotion))

                // Apple Neural Engine analysis at 1 fps (every 2nd 0.5s sample)
                if stepIdx % 2 == 0, let pb = makePixelBuffer(from: cg) {
                    let primary = VisionBridgeAnalyzePrimary(pb)
                    let classLabels: [(id: String, confidence: Float)] = primary.classifications.map {
                        ($0.identifier, $0.confidence)
                    }
                    let mapped = classifyEventCategory(labels: classLabels)
                    let subjSharp: Double
                    let salArea: Double
                    let salCx: Double
                    let salCy: Double
                    let salCenterDist: Double
                    if primary.hasSalientBox {
                        let salRect = CGRect(
                            x: primary.salientX,
                            y: primary.salientY,
                            width: primary.salientW,
                            height: primary.salientH
                        )
                        subjSharp = boxSharpness(grid: grid.sharpGrid, visionRect: salRect)
                        salArea = primary.salientW * primary.salientH
                        salCx = primary.salientX + primary.salientW * 0.5
                        salCy = primary.salientY + primary.salientH * 0.5
                        salCenterDist = hypot(salCx - 0.5, salCy - 0.5)
                    } else {
                        subjSharp = grid.globalSharpness
                        salArea = 0.50
                        salCx = 0.50
                        salCy = 0.50
                        salCenterDist = 0.0
                    }

                    // Run face, smile, open-eyes, gaze & emotion detection on ALL 1fps frames
                    // so toasts/portraits misclassified as "glass"/"bottle"/"indoor" are never missed.
                    let faceRes = VisionBridgeDetectFaces(pb)
                    let faceCount = Int(faceRes.faceCount)
                    let smilingCount = Int(faceRes.smilingFaceCount)
                    let openEyesCount = Int(faceRes.openEyesFaceCount)
                    let lookingCount = Int(faceRes.lookingAtCameraCount)
                    let bestFaceQ = faceRes.bestFaceQuality
                    var emotionScore = faceRes.humanEmotionScore
                    let faceSharp: Double
                    if faceRes.hasLargestFaceBox {
                        let fRect = CGRect(
                            x: faceRes.faceX,
                            y: faceRes.faceY,
                            width: faceRes.faceW,
                            height: faceRes.faceH
                        )
                        faceSharp = boxSharpness(grid: grid.sharpGrid, visionRect: fRect)
                    } else {
                        faceSharp = grid.globalSharpness
                    }
                    if faceCount > 0 {
                        let emotionKeywords = ["smile", "laughter", "celebration", "toast", "champagne", "hug", "kiss", "applause", "cheers"]
                        if classLabels.contains(where: { lbl in emotionKeywords.contains(where: { lbl.id.lowercased().contains($0) }) && lbl.confidence >= 0.18 }) {
                            emotionScore = min(1.0, emotionScore + 0.10)
                        }
                    }
                    let hasPeopleFrame = mapped.hasPeople || faceCount > 0

                    samples.append(SmartCullFrameSample(
                        timeSeconds: t,
                        motionStepIndex: mIdx,
                        meanLuma: grid.meanLuma,
                        contrastStd: grid.contrastStd,
                        darkClipFrac: grid.darkClipFrac,
                        brightClipFrac: grid.brightClipFrac,
                        globalSharpness: grid.globalSharpness,
                        subjectSharpness: subjSharp,
                        motionSpeed: speed,
                        motionJerk: jerk,
                        salientArea: salArea,
                        salientCenterDist: salCenterDist,
                        salientCx: salCx,
                        salientCy: salCy,
                        hasSalientBox: primary.hasSalientBox,
                        aesOverall: primary.aesOverall,
                        isUtility: primary.isUtility,
                        category: mapped.category,
                        topLabel: mapped.topLabel,
                        faceCount: faceCount,
                        smilingFaceCount: smilingCount,
                        openEyesFaceCount: openEyesCount,
                        lookingAtCameraCount: lookingCount,
                        bestFaceQuality: bestFaceQ,
                        humanEmotionScore: emotionScore,
                        faceSharpness: faceSharp,
                        hasPeople: hasPeopleFrame,
                        featurePrint: primary.featurePrintToken.map { SmartFeaturePrint($0) },
                        frameOrientation: frameOrientForStep
                    ))
                }

                t += 0.5
                stepIdx += 1
            }

            // Backfill motion step 0 from step 1 so t=0 is never fake-zero
            if motionSteps.count >= 2 {
                motionSteps[0].dx = motionSteps[1].dx
                motionSteps[0].dy = motionSteps[1].dy
                motionSteps[0].speed = motionSteps[1].speed
                motionSteps[0].jerk = motionSteps[1].jerk
                motionSteps[0].detailed = motionSteps[1].detailed
            }

            let motionThresholds = options.motionFilterStrength.thresholds
            let motionDetailedSteps = motionSteps.map { $0.detailed }
            // Populate temporal motion, direction change, FeaturePrint continuity, and salient shift
            let sCount = samples.count
            for i in 0..<sCount {
                let mIdx = samples[i].motionStepIndex
                let curM = motionSteps[mIdx]
                samples[i].motionSpeed = curM.speed
                samples[i].motionJerk = curM.jerk
                samples[i].motionDetail = curM.detailed
                if let mTh = motionThresholds {
                    let eval = SmartCullCameraMotionAnalyzer.evaluateFrame(
                        steps: motionDetailedSteps,
                        stepIndex: mIdx,
                        thresholds: mTh
                    )
                    samples[i].motionFlag = eval.flag
                    samples[i].motionSeverity = eval.severity
                    if eval.flag != .clean && eval.offendingStepIndex >= 0 && eval.offendingStepIndex < motionDetailedSteps.count {
                        samples[i].motionDetail = motionDetailedSteps[eval.offendingStepIndex]
                    }
                }

                let next1 = min(motionSteps.count - 1, mIdx + 1)
                let next2 = min(motionSteps.count - 1, mIdx + 2)
                samples[i].speedNext = max(motionSteps[next1].speed, motionSteps[next2].speed)
                samples[i].jerkNext = max(motionSteps[next1].jerk, motionSteps[next2].jerk)

                let lo = max(0, mIdx - 2)
                let hi = min(motionSteps.count - 1, mIdx + 2)
                var maxSpd = 0.0
                var maxJrk = 0.0
                for k in lo...hi {
                    if motionSteps[k].speed > maxSpd { maxSpd = motionSteps[k].speed }
                    if motionSteps[k].jerk > maxJrk { maxJrk = motionSteps[k].jerk }
                }
                samples[i].speedLocalMax3 = maxSpd
                samples[i].jerkLocalMax3 = maxJrk

                if mIdx > 0 {
                    let pM = motionSteps[mIdx - 1]
                    samples[i].directionChange = SmartCullFrameFeatureVector.computeDirectionChange(
                        prevDx: pM.dx, prevDy: pM.dy, curDx: curM.dx, curDy: curM.dy
                    )
                } else if mIdx + 1 < motionSteps.count {
                    let nM = motionSteps[mIdx + 1]
                    samples[i].directionChange = SmartCullFrameFeatureVector.computeDirectionChange(
                        prevDx: curM.dx, prevDy: curM.dy, curDx: nM.dx, curDy: nM.dy
                    )
                }

                if i > 0, let fpA = samples[i - 1].featurePrint, let fpB = samples[i].featurePrint, let d = fpA.distance(to: fpB) {
                    samples[i].fpDistPrev = d
                }
                if i + 1 < sCount, let fpA = samples[i].featurePrint, let fpB = samples[i + 1].featurePrint, let d = fpA.distance(to: fpB) {
                    samples[i].fpDistNext = d
                }
                if i > 0 && samples[i].hasSalientBox && samples[i - 1].hasSalientBox {
                    samples[i].salientShift = hypot(
                        samples[i].salientCx - samples[i - 1].salientCx,
                        samples[i].salientCy - samples[i - 1].salientCy
                    )
                }
            }
            if sCount >= 2 {
                samples[0].fpDistPrev = samples[0].fpDistNext
                samples[sCount - 1].fpDistNext = samples[sCount - 1].fpDistPrev
                samples[0].salientShift = samples[1].salientShift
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
        var allGlobalSharp: [Double] = []
        for ca in clipAnalyses {
            for f in ca.frames {
                if f.subjectSharpness > 0 { allSharp.append(f.subjectSharpness) }
                if f.globalSharpness > 0 { allGlobalSharp.append(f.globalSharpness) }
            }
        }
        allSharp.sort()
        allGlobalSharp.sort()
        let sharpP10 = percentile(allSharp, 0.10)
        let sharpP90 = max(sharpP10 + 1e-6, percentile(allSharp, 0.90))
        let globalSharpP10 = percentile(allGlobalSharp, 0.10)
        let globalSharpP90 = max(globalSharpP10 + 1e-6, percentile(allGlobalSharp, 0.90))
        let filterConfig = SmartCullFilterModel.shared.activeConfig

        // 3. Frame scoring + CoreML technical filter + contiguous sub-clip extraction + traces
        var allSubClips: [SmartCullSubClipRecord] = []
        var subClipFPs: [String: SmartFeaturePrint] = [:]
        var subClipMeanKeepProb: [String: Double] = [:]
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

            let aesNormsClip = ca.frames.map { usesAesthetics ? clamp01(($0.aesOverall + 0.45) / 1.15) : 0.50 }
            let sharpNormsClip = ca.frames.map { clamp01(($0.subjectSharpness - sharpP10) / (sharpP90 - sharpP10)) }
            let globalSharpNormsClip = ca.frames.map { clamp01(($0.globalSharpness - globalSharpP10) / (globalSharpP90 - globalSharpP10)) }
            let medAes = SmartCullFrameFeatureVector.computeMedian(aesNormsClip)
            let medSharp = SmartCullFrameFeatureVector.computeMedian(sharpNormsClip)

            var featureVectors: [SmartCullFrameFeatureVector] = []
            featureVectors.reserveCapacity(ca.frames.count)

            for fIdx in 0..<ca.frames.count {
                var f = ca.frames[fIdx]
                let aesN = aesNormsClip[fIdx]
                let shpN = sharpNormsClip[fIdx]
                let shpGN = globalSharpNormsClip[fIdx]
                let stbN = clamp01(1.0 - max(0.0, (f.motionJerk - 2.5) / 8.5) - max(0.0, (f.motionSpeed - 11.0) / 12.0))
                let expN = SmartCullFrameFeatureVector.computeExposureNorm(
                    meanLuma: f.meanLuma,
                    contrastStd: f.contrastStd,
                    darkClipFrac: f.darkClipFrac,
                    brightClipFrac: f.brightClipFrac
                )

                let faceSharpN = f.faceCount > 0 ? clamp01((f.faceSharpness - sharpP10) / (sharpP90 - sharpP10)) : shpN
                let faceComp: Double
                if f.faceCount > 0 {
                    let fq = clamp01(f.bestFaceQuality / 0.55)
                    let baseF = 0.60 * fq + 0.40 * faceSharpN
                    faceComp = f.bestFaceQuality < 0.12 ? baseF * 0.45 : baseF
                } else {
                    faceComp = 0.55 * aesN + 0.45 * shpN
                }

                var score = 0.34 * aesN + 0.24 * shpN + 0.22 * stbN + 0.10 * expN + 0.10 * faceComp
                // Bokeh / shallow-DOF macro protection: only treat isUtility as bad when aesthetics is low
                let isRealUtility = f.isUtility && ((aesN < 0.55 && shpN < 0.25) || aesN < 0.32)
                if isRealUtility { score *= 0.45 }

                f.aesNorm = aesN
                f.sharpNorm = shpN
                f.sharpGlobalNorm = shpGN
                f.stabilityNorm = stbN
                f.exposureNorm = expN
                f.faceComponent = faceComp
                f.rawFrameScore = score
                ca.frames[fIdx] = f

                let relT = max(0.0, f.timeSeconds - ca.input.sourceInSeconds)
                let remT = max(0.0, ca.input.sourceOutSeconds - f.timeSeconds)
                featureVectors.append(SmartCullFrameFeatureVector(
                    tFromStart: min(15.0, relT),
                    tFromEnd: min(15.0, remT),
                    relPos: clamp01(relT / max(0.5, ca.durationSeconds)),
                    clipDuration: min(60.0, ca.durationSeconds),
                    aesNorm: aesN,
                    aesDeltaClip: aesN - medAes,
                    isUtilityFlag: f.isUtility ? 1.0 : 0.0,
                    sharpNorm: shpN,
                    sharpGlobalNorm: shpGN,
                    sharpDeltaClip: shpN - medSharp,
                    exposureNorm: expN,
                    meanLuma: f.meanLuma,
                    contrastStd: f.contrastStd,
                    darkClipFrac: f.darkClipFrac,
                    brightClipFrac: f.brightClipFrac,
                    motionSpeed: f.motionSpeed,
                    motionJerk: f.motionJerk,
                    speedNext: f.speedNext,
                    jerkNext: f.jerkNext,
                    speedLocalMax3: f.speedLocalMax3,
                    jerkLocalMax3: f.jerkLocalMax3,
                    directionChange: f.directionChange,
                    fpDistPrev: f.fpDistPrev,
                    fpDistNext: f.fpDistNext,
                    salientArea: f.salientArea,
                    salientCenterDist: f.salientCenterDist,
                    salientShift: f.salientShift,
                    hasPeopleFlag: f.hasPeople ? 1.0 : 0.0,
                    faceCountClamped: min(5.0, Double(f.faceCount)),
                    bestFaceQuality: f.bestFaceQuality,
                    faceSharpNorm: faceSharpN
                ))
            }

            // Learned CoreML technical filter probability per frame
            let keepProbs = SmartCullFilterModel.shared.predictKeepProbabilities(features: featureVectors)

            // Smooth rawFrameScore & attach keepProbability
            for fIdx in 0..<ca.frames.count {
                let sPrev = fIdx > 0 ? ca.frames[fIdx - 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                let sCur = ca.frames[fIdx].rawFrameScore
                let sNext = fIdx + 1 < ca.frames.count ? ca.frames[fIdx + 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                ca.frames[fIdx].smoothScore = 0.2 * sPrev + 0.6 * sCur + 0.2 * sNext
                ca.frames[fIdx].keepProbability = fIdx < keepProbs.count ? keepProbs[fIdx] : 0.0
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
                        smoothScore: $0.smoothScore,
                        keepProbability: $0.keepProbability,
                        motionFlag: $0.motionFlag == .clean ? nil : $0.motionFlag.rawValue,
                        zoomPctPerSec: $0.motionDetail.zoomPctPerSec,
                        rollDegPerSec: $0.motionDetail.rollDegPerSec,
                        panPctPerSec: $0.motionDetail.panPctPerSec,
                        smilingFaceCount: $0.smilingFaceCount,
                        lookingAtCameraCount: $0.lookingAtCameraCount,
                        humanEmotionScore: $0.humanEmotionScore
                    )
                }
            ))

            // Decode clean technical-filter segments via hysteresis (no blind bridging over high jerk!)
            // 2-level camera-motion/zoom/roll/bump/shake guard WITH Human Moment Protection:
            // - Alive human moments (faces, smiles, gaze, steady camera) get probability boost and tolerate
            //   subject movement (hands/glasses raising matchError/tileSpread) while still cutting real whips/rolls!
            let frameTimes = ca.frames.map { $0.timeSeconds }
            let motionSoftFactor = options.motionFilterStrength.thresholds?.softPenaltyFactor ?? 1.0
            var effectiveSeverities = [SmartCullMotionSeverity](repeating: .none, count: ca.frames.count)
            var adjustedProbs = [Double](repeating: 0.0, count: ca.frames.count)

            for i in 0..<ca.frames.count {
                let f = ca.frames[i]
                var prob = i < keepProbs.count ? keepProbs[i] : 0.0
                var sev = f.motionSeverity

                let isAliveHumanMoment = f.humanEmotionScore >= 0.42
                    && f.faceCount > 0
                    && f.bestFaceQuality >= 0.22
                let cameraIsNotViolent = f.motionDetail.rollDegPerSec < 22.0
                    && f.motionDetail.panPctPerSec < 32.0
                    && f.motionDetail.jerkPctPerSec < 42.0

                if isAliveHumanMoment && cameraIsNotViolent {
                    prob = min(1.0, prob + 0.15 * f.humanEmotionScore)
                    let cameraFairlySteady = f.motionDetail.panPctPerSec < 24.0
                        && f.motionDetail.rollDegPerSec < 16.0
                        && f.motionDetail.jerkPctPerSec < 32.0
                    if cameraFairlySteady && (f.motionFlag == .shake || f.motionFlag == .whipPan) {
                        // Tolerate foreground subject motion (e.g. hands/glasses during a toast) when camera itself is steady
                        sev = .none
                    }
                }

                effectiveSeverities[i] = sev
                switch sev {
                case .hard:
                    adjustedProbs[i] = 0.0
                case .soft:
                    adjustedProbs[i] = prob * motionSoftFactor
                case .none:
                    adjustedProbs[i] = prob
                }
            }

            let jerkMaxes = (0..<ca.frames.count).map { i -> Double in
                effectiveSeverities[i] != .none ? max(ca.frames[i].jerkLocalMax3, filterConfig.maxBridgeJerk + 1.0) : ca.frames[i].jerkLocalMax3
            }
            let runs = SmartCullSegmentDecoder.decodeRuns(
                times: frameTimes,
                probabilities: adjustedProbs,
                jerkLocalMax: jerkMaxes,
                config: filterConfig
            )

            // Split long runs AND split cleanly whenever detected orientation changes mid-run
            // (so each output segment always has one exact, uniform ClipOrientation!)
            let maxSubDur = options.maxSubClipDuration.seconds
            var orientSplitRuns: [(Int, Int)] = []
            for (a, b) in runs {
                var segStart = a
                var segOrient = ca.frames[a].frameOrientation
                if a < b {
                    for k in (a + 1)...b {
                        let o = ca.frames[k].frameOrientation
                        if o != segOrient {
                            orientSplitRuns.append((segStart, k - 1))
                            segStart = k
                            segOrient = o
                        }
                    }
                }
                orientSplitRuns.append((segStart, b))
            }

            var finalRuns: [(Int, Int)] = []
            for (a, b) in orientSplitRuns {
                let durRun = ca.frames[b].timeSeconds - ca.frames[a].timeSeconds + (filterConfig.padStartSec + filterConfig.padEndSec)
                let shouldSplit: Bool
                if options.mode == .technicalFilter {
                    if let cap = maxSubDur {
                        shouldSplit = durRun > cap + 1.5
                    } else {
                        shouldSplit = false
                    }
                } else {
                    shouldSplit = durRun > 16.0
                }
                if !shouldSplit {
                    finalRuns.append((a, b))
                    continue
                }
                var segStart = a
                let splitLimit = (options.mode == .technicalFilter ? (maxSubDur ?? 14.0) : 14.0)
                if b - a >= 8 {
                    for k in (a + 4)...max(a + 4, b - 4) {
                        let curDur = ca.frames[k].timeSeconds - ca.frames[segStart].timeSeconds
                        var fpJump = 0.0
                        if let fpA = ca.frames[k - 1].featurePrint,
                           let fpB = ca.frames[k].featurePrint,
                           let d = fpA.distance(to: fpB) {
                            fpJump = d
                        }
                        if curDur >= 5.0 && (fpJump >= 0.72 || curDur >= splitLimit) {
                            finalRuns.append((segStart, k - 1))
                            segStart = k
                        }
                    }
                }
                finalRuns.append((segStart, b))
            }

            var keptForThisClip = 0
            for (a, b) in finalRuns {
                guard let bounds = SmartCullSegmentDecoder.runBounds(
                    startIdx: a,
                    endIdx: b,
                    times: frameTimes,
                    segStart: ca.input.sourceInSeconds,
                    segEnd: ca.input.sourceOutSeconds,
                    config: filterConfig
                ) else { continue }
                let rawIn = bounds.inSec
                let rawOut = bounds.outSec
                let segDur = rawOut - rawIn

                var peakIdx = a
                for k in a...b {
                    let curRank = 0.55 * ca.frames[k].rawFrameScore + 0.45 * ca.frames[k].humanEmotionScore
                    let bestRank = 0.55 * ca.frames[peakIdx].rawFrameScore + 0.45 * ca.frames[peakIdx].humanEmotionScore
                    if curRank > bestRank { peakIdx = k }
                }
                let peakFrame = ca.frames[peakIdx]

                var srcIn = rawIn
                var srcOut = rawOut
                if let cap = maxSubDur, segDur > cap {
                    if options.mode == .technicalFilter {
                        srcIn = rawIn
                        srcOut = min(rawOut, srcIn + cap)
                    } else {
                        srcIn = max(rawIn, peakFrame.timeSeconds - cap * 0.45)
                        srcOut = min(rawOut, srcIn + cap)
                        if srcOut - srcIn < cap {
                            srcIn = max(rawIn, srcOut - cap)
                        }
                    }
                }

                var catCounts: [String: Int] = [:]
                var orientCounts: [ClipOrientation: Int] = [:]
                var sumS = 0.0, sumAR = 0.0, sumA = 0.0, sumSh = 0.0, sumSt = 0.0, sumE = 0.0, sumKP = 0.0, sumEm = 0.0
                var maxFaces = 0, maxFaceQ = 0.0, maxSmiles = 0, peakEmotion = 0.0
                for k in a...b {
                    let f = ca.frames[k]
                    catCounts[f.category, default: 0] += 1
                    orientCounts[f.frameOrientation, default: 0] += 1
                    sumS += f.rawFrameScore
                    sumAR += f.aesOverall
                    sumA += f.aesNorm
                    sumSh += f.sharpNorm
                    sumSt += f.stabilityNorm
                    sumE += f.exposureNorm
                    sumKP += f.keepProbability
                    sumEm += f.humanEmotionScore
                    if f.faceCount > maxFaces { maxFaces = f.faceCount }
                    if f.bestFaceQuality > maxFaceQ { maxFaceQ = f.bestFaceQuality }
                    if f.smilingFaceCount > maxSmiles { maxSmiles = f.smilingFaceCount }
                    if f.humanEmotionScore > peakEmotion { peakEmotion = f.humanEmotionScore }
                }
                let domOrient = orientCounts.max(by: { $0.value < $1.value })?.key ?? ca.input.orientation
                let cnt = Double(max(1, b - a + 1))
                let meanAes = sumA / cnt
                let meanSharp = sumSh / cnt
                let meanStab = sumSt / cnt
                let meanKP = sumKP / cnt
                let meanEmotion = sumEm / cnt
                let smileBonus = (maxSmiles > 0 && maxFaceQ >= 0.30) ? 0.06 : 0.0
                let bestMoment = clamp01(
                    0.30 * meanAes
                    + 0.24 * max(meanEmotion, peakEmotion * 0.85)
                    + 0.18 * meanSharp
                    + 0.15 * meanStab
                    + 0.13 * meanKP
                    + smileBonus
                )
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
                    orientationRaw: domOrient.rawValue,
                    category: domCat,
                    topLabel: peakFrame.topLabel,
                    meanScore: sumS / cnt,
                    peakScore: peakFrame.rawFrameScore,
                    aesRaw: sumAR / cnt,
                    aesNorm: meanAes,
                    sharpNorm: meanSharp,
                    stabilityNorm: meanStab,
                    exposureNorm: sumE / cnt,
                    faceCount: maxFaces,
                    bestFaceQuality: maxFaceQ,
                    utilityFlag: false,
                    priority: nil,
                    status: "candidate",
                    isDuplicateOf: nil,
                    duplicateDistance: nil,
                    rejectReason: nil,
                    smilingFaceCount: maxSmiles,
                    humanEmotionScore: max(meanEmotion, peakEmotion * 0.85),
                    bestMomentScore: bestMoment
                )
                allSubClips.append(cand)
                subClipMeanKeepProb[sid] = meanKP
                if let fp = peakFrame.featurePrint {
                    subClipFPs[sid] = fp
                }
                keptForThisClip += 1
            }

            if keptForThisClip == 0 {
                let bestF = ca.frames.max(by: { $0.keepProbability < $1.keepProbability })!
                let utilFrac = Double(ca.frames.filter { $0.isUtility && (($0.aesNorm < 0.55 && $0.sharpNorm < 0.25) || $0.aesNorm < 0.32) }.count) / Double(ca.frames.count)
                let bestIsRealUtil = bestF.isUtility && ((bestF.aesNorm < 0.55 && bestF.sharpNorm < 0.25) || bestF.aesNorm < 0.32)
                var motionFlagCounts: [SmartCullMotionFlag: Int] = [:]
                for f in ca.frames where f.motionFlag != .clean {
                    motionFlagCounts[f.motionFlag, default: 0] += 1
                }
                let flaggedFramesCount = motionFlagCounts.values.reduce(0, +)
                let dominantMotionFlag = motionFlagCounts.max(by: { $0.value < $1.value })?.key

                let reason: String
                if let mFlag = dominantMotionFlag, Double(flaggedFramesCount) / Double(ca.frames.count) >= 0.45 {
                    reason = mFlag.rawValue
                } else if utilFrac >= 0.50 || bestIsRealUtil {
                    reason = "Utility / Scarto tecnico"
                } else if bestF.stabilityNorm < 0.25 || bestF.jerkLocalMax3 >= filterConfig.maxBridgeJerk {
                    reason = "Mossa / Strappo camera"
                } else if bestF.exposureNorm < 0.30 {
                    reason = "Esposizione critica"
                } else if bestF.sharpNorm < 0.25 {
                    reason = "Sfocata / Fuori fuoco"
                } else if ca.durationSeconds < filterConfig.minSegmentDurationSec + 0.3 {
                    reason = "Troppo breve (<\(String(format: "%.1f", filterConfig.minSegmentDurationSec))s)"
                } else {
                    reason = "Filtrata dal modello tecnico"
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

        // Branch final selection by mode
        var duplicatePairs: [SmartCullDuplicatePairRecord] = []
        var finalSelected: [SmartCullSubClipRecord] = []
        var cumNet = 0.0
        var p1Cnt = 0, p2Cnt = 0, p3Cnt = 0
        var p1Dur = 0.0, p2Dur = 0.0, p3Dur = 0.0
        var rejectedLowScoreCount = 0

        if options.mode == .technicalFilter {
            // Stage 1: Keep ALL clean segments chronologically — NO deduplication, NO duration cap.
            // Optionally assign Best Moment priorities:
            //   3 = Clip Eccellente (top ~24%, with mild per-file diversity)
            //   2 = Clip Buona (next ~48%)
            //   1 = Clip OK (rest ~28%)
            if options.assignBestMomentPriorities && !allSubClips.isEmpty {
                var remaining = Array(0..<allSubClips.count)
                var fileP3Count: [UUID: Int] = [:]
                let totalCount = remaining.count
                let p3Target = max(1, Int((Double(totalCount) * 0.24).rounded()))
                let p2Target = max(p3Target, Int((Double(totalCount) * 0.72).rounded()))

                var rankedIndices: [Int] = []
                rankedIndices.reserveCapacity(totalCount)
                while !remaining.isEmpty {
                    let isSelectingBest = rankedIndices.count < p3Target
                    var bestPos = 0
                    var bestVal = -10.0
                    for (pos, idx) in remaining.enumerated() {
                        let c = allSubClips[idx]
                        let base = c.bestMomentScore ?? c.meanScore
                        let divPenalty = isSelectingBest ? (Double(fileP3Count[c.mediaItemId, default: 0]) * 0.025) : 0.0
                        let eff = base - divPenalty
                        if eff > bestVal {
                            bestVal = eff
                            bestPos = pos
                        }
                    }
                    let pickedIdx = remaining.remove(at: bestPos)
                    rankedIndices.append(pickedIdx)
                    if isSelectingBest {
                        fileP3Count[allSubClips[pickedIdx].mediaItemId, default: 0] += 1
                    }
                }

                for (rank, idx) in rankedIndices.enumerated() {
                    if rank < p3Target {
                        allSubClips[idx].priority = 3
                        allSubClips[idx].status = "P3"
                        p3Cnt += 1
                        p3Dur += allSubClips[idx].duration
                    } else if rank < p2Target {
                        allSubClips[idx].priority = 2
                        allSubClips[idx].status = "P2"
                        p2Cnt += 1
                        p2Dur += allSubClips[idx].duration
                    } else {
                        allSubClips[idx].priority = 1
                        allSubClips[idx].status = "P1"
                        p1Cnt += 1
                        p1Dur += allSubClips[idx].duration
                    }
                }
            } else {
                for idx in 0..<allSubClips.count {
                    allSubClips[idx].priority = nil
                    allSubClips[idx].status = "clean"
                }
            }
            finalSelected = allSubClips.sorted {
                if $0.inputIndex != $1.inputIndex { return $0.inputIndex < $1.inputIndex }
                return $0.sourceIn < $1.sourceIn
            }
            cumNet = finalSelected.reduce(0.0) { $0 + $1.duration }
        } else {
            // Stage 2: Highlights — anti-duplicate clustering + diversity + targetNetRatio + P1/P2/P3
            func rankScore(_ sc: SmartCullSubClipRecord) -> Double {
                let kp = subClipMeanKeepProb[sc.id] ?? 0.5
                let bm = sc.bestMomentScore ?? sc.meanScore
                return 0.50 * bm + 0.30 * sc.peakScore + 0.20 * kp
            }

            let scoreSortedIndices = (0..<allSubClips.count).sorted {
                rankScore(allSubClips[$0]) > rankScore(allSubClips[$1])
            }

            var uniqueIndices: [Int] = []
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
                            winnerScore: rankScore(winner),
                            dupId: cand.id,
                            dupFile: cand.fileName,
                            dupPeakTime: cand.peakTimeSeconds,
                            dupScore: rankScore(cand),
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

            let targetNetSec = totalRawDur * options.targetNetRatio
            var pool = uniqueIndices.sorted {
                rankScore(allSubClips[$0]) > rankScore(allSubClips[$1])
            }

            var selectedIndices: [Int] = []
            var catPicked: [String: Int] = [:]
            var filePicked: [UUID: Int] = [:]

            while !pool.isEmpty && cumNet < targetNetSec {
                var bestPos = 0
                var bestEff = -10.0
                for (pos, idx) in pool.enumerated() {
                    let c = allSubClips[idx]
                    let base = rankScore(c)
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
            rejectedLowScoreCount = pool.count

            let selCount = selectedIndices.count
            let p3End = selCount > 0 ? max(1, Int((Double(selCount) * 0.28).rounded())) : 0
            let p2End = selCount > 0 ? max(p3End, Int((Double(selCount) * 0.75).rounded())) : 0
            for (rank, idx) in selectedIndices.enumerated() {
                if rank < p3End {
                    allSubClips[idx].priority = 3
                    allSubClips[idx].status = "P3"
                    p3Cnt += 1
                    p3Dur += allSubClips[idx].duration
                } else if rank < p2End {
                    allSubClips[idx].priority = 2
                    allSubClips[idx].status = "P2"
                    p2Cnt += 1
                    p2Dur += allSubClips[idx].duration
                } else {
                    allSubClips[idx].priority = 1
                    allSubClips[idx].status = "P1"
                    p1Cnt += 1
                    p1Dur += allSubClips[idx].duration
                }
            }

            finalSelected = selectedIndices.map { allSubClips[$0] }.sorted {
                if $0.inputIndex != $1.inputIndex { return $0.inputIndex < $1.inputIndex }
                return $0.sourceIn < $1.sourceIn
            }
        }

        // Build parallel discarded segments list if requested (for "[Nome] - Scarti" Selection)
        var discarded: [SmartCullSubClipRecord] = []
        if options.rejectedSelectionScope != .off {
            discarded = Self.buildDiscardedSegments(
                clipAnalyses: clipAnalyses,
                finalSelected: finalSelected,
                allSubClips: allSubClips,
                rejectedClips: rejectedClips,
                scope: options.rejectedSelectionScope
            )
        }
        let discardedDurationSec = discarded.reduce(0.0) { $0 + $1.duration }

        // Compute clip-wise auto-detected orientations (only when >= 80% of frames share one non-normal orientation)
        var detectedClipOrientations: [UUID: ClipOrientation] = [:]
        if options.autoDetectOrientation {
            for ca in clipAnalyses where ca.input.orientation == .normal && !ca.frames.isEmpty {
                var counts: [ClipOrientation: Int] = [:]
                for f in ca.frames {
                    counts[f.frameOrientation, default: 0] += 1
                }
                if let win = counts.max(by: { $0.value < $1.value }),
                   win.key != .normal,
                   Double(win.value) / Double(ca.frames.count) >= 0.80 {
                    detectedClipOrientations[ca.input.mediaItem.id] = win.key
                }
            }
        }
        let autoRotatedSegmentsCount = finalSelected.filter { rec in
            guard let orig = clipAnalyses.first(where: { $0.inputIndex == rec.inputIndex })?.input.orientation else { return false }
            return (ClipOrientation(rawValue: rec.orientationRaw) ?? .normal) != orig
        }.count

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
            generatedRejectedTimelineId: nil,
            generatedRejectedTimelineName: nil,
            discardedSegmentCount: options.rejectedSelectionScope == .off ? nil : discarded.count,
            discardedDurationSec: options.rejectedSelectionScope == .off ? nil : discardedDurationSec,
            autoRotatedClipsCount: detectedClipOrientations.count,
            autoRotatedSegmentsCount: autoRotatedSegmentsCount,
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
            rejectedLowScoreCount: rejectedLowScoreCount,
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

        return SmartCullRunResult(
            report: report,
            selected: finalSelected,
            discarded: discarded,
            detectedClipOrientations: detectedClipOrientations,
            savedReportURL: savedURL
        )
    }

    // MARK: - Build Discarded Segments (for "[Nome] - Scarti")

    private static func buildDiscardedSegments(
        clipAnalyses: [SmartCullClipAnalysis],
        finalSelected: [SmartCullSubClipRecord],
        allSubClips: [SmartCullSubClipRecord],
        rejectedClips: [SmartCullRejectedClipRecord],
        scope: SmartCullRejectedSelectionScope
    ) -> [SmartCullSubClipRecord] {
        guard scope != .off else { return [] }

        var keptByInput: [Int: [(Double, Double)]] = [:]
        for sc in finalSelected {
            keptByInput[sc.inputIndex, default: []].append((sc.sourceIn, sc.sourceOut))
        }
        // Merge overlapping or touching kept intervals per inputIndex
        for (idx, ivs) in keptByInput {
            let sorted = ivs.sorted { $0.0 < $1.0 }
            var merged: [(Double, Double)] = []
            for cur in sorted {
                if let last = merged.last, cur.0 <= last.1 + 0.05 {
                    merged[merged.count - 1] = (last.0, max(last.1, cur.1))
                } else {
                    merged.append(cur)
                }
            }
            keptByInput[idx] = merged
        }

        var droppedByInput: [Int: [SmartCullSubClipRecord]] = [:]
        for sc in allSubClips where sc.status == "duplicate" || sc.status == "rejected_low_score" {
            droppedByInput[sc.inputIndex, default: []].append(sc)
        }

        var rejReasonByMediaId: [UUID: String] = [:]
        for rc in rejectedClips {
            if rejReasonByMediaId[rc.mediaItemId] == nil {
                rejReasonByMediaId[rc.mediaItemId] = rc.reason
            }
        }

        func intervalOverlap(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
            max(0.0, min(a.1, b.1) - max(a.0, b.0))
        }

        func makeDiscardedRecord(
            counter: inout Int,
            ca: SmartCullClipAnalysis,
            segIn: Double,
            segOut: Double,
            overrideReason: String?
        ) -> SmartCullSubClipRecord {
            counter += 1
            let sid = String(format: "rej_%03d", counter)
            let item = ca.input.mediaItem
            let mid = 0.5 * (segIn + segOut)

            let insideFrames = ca.frames.filter { $0.timeSeconds >= segIn - 0.25 && $0.timeSeconds <= segOut + 0.25 }
            let chosenFrames = insideFrames.isEmpty ? ca.frames : insideFrames

            let peakF = chosenFrames.max(by: { $0.rawFrameScore < $1.rawFrameScore })
            let cnt = Double(max(1, chosenFrames.count))
            var sumS = 0.0, sumAR = 0.0, sumA = 0.0, sumSh = 0.0, sumSt = 0.0, sumE = 0.0
            var maxFaces = 0, maxFaceQ = 0.0
            var catCounts: [String: Int] = [:]
            var motionCounts: [SmartCullMotionFlag: Int] = [:]
            var utilCount = 0
            for f in chosenFrames {
                sumS += f.rawFrameScore
                sumAR += f.aesOverall
                sumA += f.aesNorm
                sumSh += f.sharpNorm
                sumSt += f.stabilityNorm
                sumE += f.exposureNorm
                if f.faceCount > maxFaces { maxFaces = f.faceCount }
                if f.bestFaceQuality > maxFaceQ { maxFaceQ = f.bestFaceQuality }
                catCounts[f.category, default: 0] += 1
                if f.motionFlag != .clean {
                    motionCounts[f.motionFlag, default: 0] += 1
                }
                if f.isUtility { utilCount += 1 }
            }

            let resolvedReason: String
            if let ov = overrideReason, !ov.isEmpty {
                resolvedReason = ov
            } else if let topMotion = motionCounts.max(by: { $0.value < $1.value })?.key {
                resolvedReason = topMotion.rawValue
            } else if !chosenFrames.isEmpty && Double(utilCount) / cnt >= 0.45 {
                resolvedReason = "Utility / Scarto tecnico"
            } else if !chosenFrames.isEmpty && (sumSh / cnt) < 0.25 {
                resolvedReason = "Sfocata / Fuori fuoco"
            } else if !chosenFrames.isEmpty && (sumE / cnt) < 0.30 {
                resolvedReason = "Esposizione critica"
            } else {
                resolvedReason = "Taglio modello AI"
            }

            let domCat = catCounts.max(by: { $0.value < $1.value })?.key ?? peakF?.category ?? "Scarto"
            var oCounts: [ClipOrientation: Int] = [:]
            for f in chosenFrames { oCounts[f.frameOrientation, default: 0] += 1 }
            let domOrient = oCounts.max(by: { $0.value < $1.value })?.key ?? ca.input.orientation
            let rawPeakT = peakF?.timeSeconds ?? mid
            let clampedPeakT = min(max(segIn + 0.05, rawPeakT), max(segIn + 0.05, segOut - 0.05))

            return SmartCullSubClipRecord(
                id: sid,
                inputIndex: ca.inputIndex,
                mediaItemId: item.id,
                fileName: item.name,
                matchFileName: item.matchFileName,
                filePath: item.url.path,
                clipDurationSeconds: max(0.0, CMTimeGetSeconds(item.duration)),
                sourceIn: segIn,
                sourceOut: segOut,
                duration: max(0.0, segOut - segIn),
                peakTimeSeconds: clampedPeakT,
                orientationRaw: domOrient.rawValue,
                category: domCat,
                topLabel: peakF?.topLabel ?? "discarded",
                meanScore: chosenFrames.isEmpty ? 0.0 : sumS / cnt,
                peakScore: peakF?.rawFrameScore ?? 0.0,
                aesRaw: chosenFrames.isEmpty ? 0.0 : sumAR / cnt,
                aesNorm: chosenFrames.isEmpty ? 0.0 : sumA / cnt,
                sharpNorm: chosenFrames.isEmpty ? 0.0 : sumSh / cnt,
                stabilityNorm: chosenFrames.isEmpty ? 0.0 : sumSt / cnt,
                exposureNorm: chosenFrames.isEmpty ? 0.0 : sumE / cnt,
                faceCount: maxFaces,
                bestFaceQuality: maxFaceQ,
                utilityFlag: utilCount > 0,
                priority: nil,
                status: "discarded",
                isDuplicateOf: nil,
                duplicateDistance: nil,
                rejectReason: resolvedReason
            )
        }

        var result: [SmartCullSubClipRecord] = []
        var rejCounter = 0

        for ca in clipAnalyses {
            guard !ca.offlineFailed, ca.durationSeconds >= 0.6 else { continue }
            let segStart = ca.input.sourceInSeconds
            let segEnd = ca.input.sourceOutSeconds
            guard segEnd - segStart >= 0.6 else { continue }

            let kept = keptByInput[ca.inputIndex] ?? []
            let dropped = droppedByInput[ca.inputIndex] ?? []

            if kept.isEmpty {
                // Case A: Entire clip was rejected
                let reason = rejReasonByMediaId[ca.input.mediaItem.id]
                    ?? dropped.first?.rejectReason
                    ?? "Scartata"
                result.append(makeDiscardedRecord(
                    counter: &rejCounter,
                    ca: ca,
                    segIn: segStart,
                    segOut: segEnd,
                    overrideReason: reason
                ))
            } else if scope == .wholeClipsAndDrops {
                // Case B1: Partially kept clip — include only dropped candidate sub-clips (duplicates / low score)
                for dc in dropped {
                    let maxOv = kept.map { intervalOverlap((dc.sourceIn, dc.sourceOut), $0) }.max() ?? 0.0
                    if maxOv < 0.30 && dc.duration >= 0.6 {
                        rejCounter += 1
                        result.append(SmartCullSubClipRecord(
                            id: String(format: "rej_%03d", rejCounter),
                            inputIndex: dc.inputIndex,
                            mediaItemId: dc.mediaItemId,
                            fileName: dc.fileName,
                            matchFileName: dc.matchFileName,
                            filePath: dc.filePath,
                            clipDurationSeconds: dc.clipDurationSeconds,
                            sourceIn: dc.sourceIn,
                            sourceOut: dc.sourceOut,
                            duration: dc.duration,
                            peakTimeSeconds: dc.peakTimeSeconds,
                            orientationRaw: dc.orientationRaw,
                            category: dc.category,
                            topLabel: dc.topLabel,
                            meanScore: dc.meanScore,
                            peakScore: dc.peakScore,
                            aesRaw: dc.aesRaw,
                            aesNorm: dc.aesNorm,
                            sharpNorm: dc.sharpNorm,
                            stabilityNorm: dc.stabilityNorm,
                            exposureNorm: dc.exposureNorm,
                            faceCount: dc.faceCount,
                            bestFaceQuality: dc.bestFaceQuality,
                            utilityFlag: dc.utilityFlag,
                            priority: nil,
                            status: "discarded",
                            isDuplicateOf: dc.isDuplicateOf,
                            duplicateDistance: dc.duplicateDistance,
                            rejectReason: dc.rejectReason ?? "Scartata"
                        ))
                    }
                }
            } else {
                // Case B2: Exact complement inside [segStart, segEnd], keeping discarded gaps >= 1.5s
                var gaps: [(Double, Double)] = []
                var cursor = segStart
                for iv in kept {
                    if iv.0 - cursor >= 1.5 {
                        gaps.append((cursor, iv.0))
                    }
                    cursor = max(cursor, iv.1)
                }
                if segEnd - cursor >= 1.5 {
                    gaps.append((cursor, segEnd))
                }
                for (gIn, gOut) in gaps {
                    let matchingDrop = dropped.first { intervalOverlap((gIn, gOut), ($0.sourceIn, $0.sourceOut)) >= 0.5 }
                    result.append(makeDiscardedRecord(
                        counter: &rejCounter,
                        ca: ca,
                        segIn: gIn,
                        segOut: gOut,
                        overrideReason: matchingDrop?.rejectReason
                    ))
                }
            }
        }

        result.sort {
            if $0.inputIndex != $1.inputIndex { return $0.inputIndex < $1.inputIndex }
            return $0.sourceIn < $1.sourceIn
        }
        return result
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
