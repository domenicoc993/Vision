import Foundation

/// Pure-Foundation frame-level feature vector shared verbatim between:
/// - `ExtractCullTrainingCLI` (offline multi-shoot feature extraction)
/// - `TrainSmartCullFilterCLI` (CreateML training + 5-fold GroupKFold validation)
/// - `SmartCullEngine` / `SmartCullFilterModel` (runtime inference inside Vision)
///
/// Keeping this file free of AppKit/CoreMedia/Vision imports guarantees zero train/serve skew.
public struct SmartCullFrameFeatureVector: Codable, Sendable {
    public static let featureNames: [String] = [
        // Temporal / clip boundary (4)
        "tFromStart",
        "tFromEnd",
        "relPos",
        "clipDuration",
        // Aesthetics & sharpness (6)
        "aesNorm",
        "aesDeltaClip",
        "isUtilityFlag",
        "sharpNorm",
        "sharpGlobalNorm",
        "sharpDeltaClip",
        // Exposure (5)
        "exposureNorm",
        "meanLuma",
        "contrastStd",
        "darkClipFrac",
        "brightClipFrac",
        // Motion / stability (7)
        "motionSpeed",
        "motionJerk",
        "speedNext",
        "jerkNext",
        "speedLocalMax3",
        "jerkLocalMax3",
        "directionChange",
        // Visual continuity & saliency (5)
        "fpDistPrev",
        "fpDistNext",
        "salientArea",
        "salientCenterDist",
        "salientShift",
        // People / faces (4)
        "hasPeopleFlag",
        "faceCountClamped",
        "bestFaceQuality",
        "faceSharpNorm"
    ]

    public let values: [Double]

    public init(values: [Double]) {
        precondition(values.count == Self.featureNames.count, "SmartCullFrameFeatureVector expects \(Self.featureNames.count) features, got \(values.count)")
        self.values = values
    }

    public init(
        tFromStart: Double,
        tFromEnd: Double,
        relPos: Double,
        clipDuration: Double,
        aesNorm: Double,
        aesDeltaClip: Double,
        isUtilityFlag: Double,
        sharpNorm: Double,
        sharpGlobalNorm: Double,
        sharpDeltaClip: Double,
        exposureNorm: Double,
        meanLuma: Double,
        contrastStd: Double,
        darkClipFrac: Double,
        brightClipFrac: Double,
        motionSpeed: Double,
        motionJerk: Double,
        speedNext: Double,
        jerkNext: Double,
        speedLocalMax3: Double,
        jerkLocalMax3: Double,
        directionChange: Double,
        fpDistPrev: Double,
        fpDistNext: Double,
        salientArea: Double,
        salientCenterDist: Double,
        salientShift: Double,
        hasPeopleFlag: Double,
        faceCountClamped: Double,
        bestFaceQuality: Double,
        faceSharpNorm: Double
    ) {
        self.values = [
            tFromStart,
            tFromEnd,
            relPos,
            clipDuration,
            aesNorm,
            aesDeltaClip,
            isUtilityFlag,
            sharpNorm,
            sharpGlobalNorm,
            sharpDeltaClip,
            exposureNorm,
            meanLuma,
            contrastStd,
            darkClipFrac,
            brightClipFrac,
            motionSpeed,
            motionJerk,
            speedNext,
            jerkNext,
            speedLocalMax3,
            jerkLocalMax3,
            directionChange,
            fpDistPrev,
            fpDistNext,
            salientArea,
            salientCenterDist,
            salientShift,
            hasPeopleFlag,
            faceCountClamped,
            bestFaceQuality,
            faceSharpNorm
        ]
    }

    public func toDictionary() -> [String: Any] {
        var dict = [String: Any](minimumCapacity: Self.featureNames.count)
        for i in 0..<Self.featureNames.count {
            let v = values[i]
            dict[Self.featureNames[i]] = v.isFinite ? v : 0.0
        }
        return dict
    }

    public static func computeMedian(_ vals: [Double]) -> Double {
        guard !vals.isEmpty else { return 0.0 }
        let sorted = vals.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    public static func computeExposureNorm(
        meanLuma: Double,
        contrastStd: Double,
        darkClipFrac: Double,
        brightClipFrac: Double
    ) -> Double {
        var expN = 1.0
        if meanLuma < 0.10 { expN -= (0.10 - meanLuma) * 7.5 }
        if meanLuma > 0.90 { expN -= (meanLuma - 0.90) * 7.5 }
        if brightClipFrac > 0.35 { expN -= (brightClipFrac - 0.35) * 2.0 }
        if darkClipFrac > 0.65 { expN -= (darkClipFrac - 0.65) * 2.5 }
        if contrastStd < 0.045 { expN -= (0.045 - contrastStd) * 14.0 }
        return max(0.0, min(1.0, expN))
    }

    public static func computeDirectionChange(prevDx: Double, prevDy: Double, curDx: Double, curDy: Double) -> Double {
        let pMag = hypot(prevDx, prevDy)
        let cMag = hypot(curDx, curDy)
        guard pMag >= 1.0 && cMag >= 1.0 else { return 0.0 }
        let cosTheta = max(-1.0, min(1.0, (prevDx * curDx + prevDy * curDy) / (pMag * cMag)))
        return 1.0 - cosTheta
    }
}

public struct SmartCullFilterConfig: Codable, Sendable {
    public var version: String
    public var trainedAt: String
    public var shootCount: Int
    public var clipCount: Int
    public var frameCount: Int
    public var enterThreshold: Double
    public var exitThreshold: Double
    public var minSegmentDurationSec: Double
    public var maxBridgeJerk: Double
    public var padStartSec: Double
    public var padEndSec: Double
    public var cvRocAuc: Double
    public var cvFrameF1: Double
    public var cvTimePrecision: Double
    public var cvTimeRecall: Double
    public var cvTimeIoU: Double
    public var featureNames: [String]

    public init(
        version: String = "1.0",
        trainedAt: String = "",
        shootCount: Int = 0,
        clipCount: Int = 0,
        frameCount: Int = 0,
        enterThreshold: Double = 0.55,
        exitThreshold: Double = 0.42,
        minSegmentDurationSec: Double = 1.65,
        maxBridgeJerk: Double = 5.5,
        padStartSec: Double = 0.20,
        padEndSec: Double = 0.60,
        cvRocAuc: Double = 0.5,
        cvFrameF1: Double = 0.0,
        cvTimePrecision: Double = 0.0,
        cvTimeRecall: Double = 0.0,
        cvTimeIoU: Double = 0.0,
        featureNames: [String] = SmartCullFrameFeatureVector.featureNames
    ) {
        self.version = version
        self.trainedAt = trainedAt
        self.shootCount = shootCount
        self.clipCount = clipCount
        self.frameCount = frameCount
        self.enterThreshold = enterThreshold
        self.exitThreshold = exitThreshold
        self.minSegmentDurationSec = minSegmentDurationSec
        self.maxBridgeJerk = maxBridgeJerk
        self.padStartSec = padStartSec
        self.padEndSec = padEndSec
        self.cvRocAuc = cvRocAuc
        self.cvFrameF1 = cvFrameF1
        self.cvTimePrecision = cvTimePrecision
        self.cvTimeRecall = cvTimeRecall
        self.cvTimeIoU = cvTimeIoU
        self.featureNames = featureNames
    }

    public static let defaultConfig = SmartCullFilterConfig()
}

public enum SmartCullSegmentDecoder {
    public static func smoothProbabilities(_ probs: [Double]) -> [Double] {
        guard !probs.isEmpty else { return [] }
        var smoothed = [Double](repeating: 0.0, count: probs.count)
        for i in 0..<probs.count {
            let pPrev = i > 0 ? probs[i - 1] : probs[i]
            let pCur = probs[i]
            let pNext = i + 1 < probs.count ? probs[i + 1] : probs[i]
            smoothed[i] = 0.2 * pPrev + 0.6 * pCur + 0.2 * pNext
        }
        return smoothed
    }

    public static func decodeRuns(
        times: [Double],
        probabilities: [Double],
        jerkLocalMax: [Double],
        config: SmartCullFilterConfig
    ) -> [(startIdx: Int, endIdx: Int)] {
        let n = min(times.count, min(probabilities.count, jerkLocalMax.count))
        guard n > 0 else { return [] }

        let smooth = smoothProbabilities(Array(probabilities.prefix(n)))
        var usable = [Bool](repeating: false, count: n)
        var inKept = false
        for i in 0..<n {
            if !inKept {
                if smooth[i] >= config.enterThreshold {
                    inKept = true
                }
            } else {
                if smooth[i] < config.exitThreshold {
                    inKept = false
                }
            }
            usable[i] = inKept
        }

        // Bridge isolated 1s dip ONLY when local jerk is low (never bridge camera whips/repositions)
        if n >= 3 {
            let minBridgeProb = config.exitThreshold * 0.72
            for i in 1..<(n - 1) {
                if !usable[i] && usable[i - 1] && usable[i + 1] {
                    if jerkLocalMax[i] < config.maxBridgeJerk && smooth[i] >= minBridgeProb {
                        usable[i] = true
                    }
                }
            }
        }

        var runs: [(startIdx: Int, endIdx: Int)] = []
        var runStart: Int? = nil
        for i in 0..<n {
            if usable[i] && runStart == nil {
                runStart = i
            } else if !usable[i], let st = runStart {
                runs.append((st, i - 1))
                runStart = nil
            }
        }
        if let st = runStart {
            runs.append((st, n - 1))
        }
        return runs
    }

    public static func runBounds(
        startIdx: Int,
        endIdx: Int,
        times: [Double],
        segStart: Double,
        segEnd: Double,
        config: SmartCullFilterConfig
    ) -> (inSec: Double, outSec: Double)? {
        guard startIdx >= 0, endIdx >= startIdx, endIdx < times.count else { return nil }
        let rawIn = max(segStart, times[startIdx] - config.padStartSec)
        let rawOut = min(segEnd, times[endIdx] + config.padEndSec)
        guard rawOut - rawIn >= config.minSegmentDurationSec else { return nil }
        return (rawIn, rawOut)
    }
}
