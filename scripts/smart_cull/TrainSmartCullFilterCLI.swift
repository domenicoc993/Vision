import CoreML
import CreateML
import Foundation
import TabularData

// MARK: - Input Dataset Schema

struct GTInterval: Codable {
    let inSec: Double
    let outSec: Double
}

struct CullTrainingFrameRecord: Codable {
    let timeSeconds: Double
    let kept: Bool
    let features: [Double]
    let oldRawScore: Double
    let oldSmoothScore: Double
    let oldUsable: Bool
    let isUtility: Bool
    let aesNorm: Double
    let sharpNorm: Double
    let stabilityNorm: Double
    let exposureNorm: Double
    let jerkLocalMax3: Double
}

struct CullTrainingClipRecord: Codable {
    let shootName: String
    let fileName: String
    let fileKey: String
    let durationSeconds: Double
    let gtIntervals: [GTInterval]
    let frames: [CullTrainingFrameRecord]
}

struct CullTrainingDataset: Codable {
    let generatedAt: String
    let featureNames: [String]
    let shootNames: [String]
    let totalClips: Int
    let totalFrames: Int
    let keptFrames: Int
    let clips: [CullTrainingClipRecord]
}

// MARK: - Output Report Schema

struct FeatureSeparationStat: Codable {
    let name: String
    let meanKept: Double
    let meanCut: Double
    let cohensD: Double
    let singleFeatureAuc: Double
}

struct EvalMetrics: Codable {
    let label: String
    let frameRocAuc: Double
    let frameF1: Double
    let fileRecall: Double
    let filePrecision: Double
    let rejectedAgreed: Int
    let rejectedTotalGT: Int
    let falseRejectsOnKeptFiles: Int
    let keptTotalGT: Int
    let timePrecision: Double
    let timeRecall: Double
    let timeF1: Double
    let timeIoU: Double
    let medianHeadTrimErrorSec: Double
    let medianTailTrimErrorSec: Double
    let internalGapRecall: Double
    let internalGapsHit: Int
    let internalGapsTotal: Int
    let totalRawSec: Double
    let totalPredSec: Double
    let totalGTSec: Double
    let predNetPct: Double
    let gtNetPct: Double
}

struct HyperparamTrial: Codable {
    let maxDepth: Int
    let maxIterations: Int
    let minChildWeight: Double
    let stepSize: Double
    let rowSubsample: Double
    let columnSubsample: Double
    let cvRocAuc: Double
    let cvFrameF1: Double
}

struct ResidualClipError: Codable {
    let fileName: String
    let durationSec: Double
    let gtSec: Double
    let predSec: Double
    let iou: Double
    let gtIntervalsCount: Int
    let predIntervalsCount: Int
}

struct TrainingEvaluationReport: Codable {
    let generatedAt: String
    let shootCount: Int
    let clipCount: Int
    let frameCount: Int
    let keptFrameCount: Int
    let bestParams: HyperparamTrial
    let allTrials: [HyperparamTrial]
    let selectedConfig: SmartCullFilterConfig
    let oldHeuristicMetrics: EvalMetrics
    let oofCoreMLMetrics: EvalMetrics
    let featureSeparation: [FeatureSeparationStat]
    let worstResiduals: [ResidualClipError]
    let modelOutputPath: String
    let configOutputPath: String
}

// MARK: - Math / Interval Utilities

func computeMedian(_ vals: [Double]) -> Double {
    SmartCullFrameFeatureVector.computeMedian(vals)
}

func computeRocAuc(scores: [Double], labels: [Bool]) -> Double {
    var pos = 0
    var neg = 0
    for y in labels {
        if y { pos += 1 } else { neg += 1 }
    }
    guard pos > 0, neg > 0 else { return 0.5 }
    let pairs = zip(scores, labels).sorted { $0.0 < $1.0 }
    var rankSumPos = 0.0
    var i = 0
    while i < pairs.count {
        var j = i
        while j + 1 < pairs.count && pairs[j + 1].0 == pairs[i].0 {
            j += 1
        }
        let avgRank = 0.5 * (Double(i) + Double(j)) + 1.0
        for k in i...j where pairs[k].1 {
            rankSumPos += avgRank
        }
        i = j + 1
    }
    return (rankSumPos - Double(pos) * Double(pos + 1) / 2.0) / (Double(pos) * Double(neg))
}

func computeFrameF1(scores: [Double], labels: [Bool], threshold: Double) -> Double {
    var tp = 0, fp = 0, fn = 0
    for i in 0..<scores.count {
        let p = scores[i] >= threshold
        if p && labels[i] { tp += 1 }
        else if p && !labels[i] { fp += 1 }
        else if !p && labels[i] { fn += 1 }
    }
    let prec = tp + fp > 0 ? Double(tp) / Double(tp + fp) : 0.0
    let rec = tp + fn > 0 ? Double(tp) / Double(tp + fn) : 0.0
    return (prec + rec) > 0 ? (2.0 * prec * rec / (prec + rec)) : 0.0
}

func intervalTotal(_ intervals: [GTInterval]) -> Double {
    intervals.reduce(0.0) { $0 + max(0.0, $1.outSec - $1.inSec) }
}

func intervalOverlap(_ a: [GTInterval], _ b: [GTInterval]) -> Double {
    var total = 0.0
    for ia in a {
        for ib in b {
            let lo = max(ia.inSec, ib.inSec)
            let hi = min(ia.outSec, ib.outSec)
            if hi > lo { total += (hi - lo) }
        }
    }
    return total
}

func buildOldHeuristicIntervals(for clip: CullTrainingClipRecord) -> [GTInterval] {
    guard !clip.frames.isEmpty else { return [] }
    let n = clip.frames.count
    var runs: [(Int, Int)] = []
    var start: Int? = nil
    for i in 0..<n {
        if clip.frames[i].oldUsable && start == nil {
            start = i
        } else if !clip.frames[i].oldUsable, let s = start {
            runs.append((s, i - 1))
            start = nil
        }
    }
    if let s = start { runs.append((s, n - 1)) }

    var out: [GTInterval] = []
    for (a, b) in runs {
        let rIn = max(0.0, clip.frames[a].timeSeconds - 0.25)
        let rOut = min(clip.durationSeconds, clip.frames[b].timeSeconds + 0.75)
        if rOut - rIn >= 1.8 {
            out.append(GTInterval(inSec: rIn, outSec: rOut))
        }
    }
    return out
}

func buildDecodedIntervals(
    for clip: CullTrainingClipRecord,
    probs: [Double],
    config: SmartCullFilterConfig
) -> [GTInterval] {
    guard !clip.frames.isEmpty else { return [] }
    let times = clip.frames.map { $0.timeSeconds }
    let jerks = clip.frames.map { $0.jerkLocalMax3 }
    let runs = SmartCullSegmentDecoder.decodeRuns(
        times: times,
        probabilities: probs,
        jerkLocalMax: jerks,
        config: config
    )
    var out: [GTInterval] = []
    for (a, b) in runs {
        if let bounds = SmartCullSegmentDecoder.runBounds(
            startIdx: a,
            endIdx: b,
            times: times,
            segStart: 0.0,
            segEnd: clip.durationSeconds,
            config: config
        ) {
            out.append(GTInterval(inSec: bounds.inSec, outSec: bounds.outSec))
        }
    }
    return out
}

func evaluatePredictions(
    label: String,
    clips: [CullTrainingClipRecord],
    frameScoresByClip: [[Double]],
    predIntervalsByClip: [[GTInterval]],
    frameThreshold: Double
) -> (metrics: EvalMetrics, residuals: [ResidualClipError]) {
    var allScores: [Double] = []
    var allLabels: [Bool] = []

    var totalRaw = 0.0
    var totalGT = 0.0
    var totalPred = 0.0
    var totalInter = 0.0

    var gtKeptFiles = 0
    var gtRejFiles = 0
    var fileTP = 0
    var fileFP = 0
    var fileTN = 0
    var fileFN = 0

    var headErrors: [Double] = []
    var tailErrors: [Double] = []
    var gapsTotal = 0
    var gapsHit = 0
    var residuals: [ResidualClipError] = []

    for (idx, clip) in clips.enumerated() {
        let scores = frameScoresByClip[idx]
        let preds = predIntervalsByClip[idx]
        let gts = clip.gtIntervals

        allScores.append(contentsOf: scores)
        allLabels.append(contentsOf: clip.frames.map { $0.kept })

        let gtDur = intervalTotal(gts)
        let predDur = intervalTotal(preds)
        let inter = intervalOverlap(gts, preds)
        totalRaw += clip.durationSeconds
        totalGT += gtDur
        totalPred += predDur
        totalInter += inter

        let gtHasClip = !gts.isEmpty
        let predHasClip = !preds.isEmpty
        if gtHasClip {
            gtKeptFiles += 1
            if predHasClip { fileTP += 1 } else { fileFN += 1 }
        } else {
            gtRejFiles += 1
            if predHasClip { fileFP += 1 } else { fileTN += 1 }
        }

        if gtHasClip && predHasClip {
            headErrors.append(abs(preds.first!.inSec - gts.first!.inSec))
            tailErrors.append(abs(preds.last!.outSec - gts.last!.outSec))
        }

        if gts.count >= 2 {
            for gIdx in 1..<gts.count {
                let gapStart = gts[gIdx - 1].outSec
                let gapEnd = gts[gIdx].inSec
                guard gapEnd - gapStart >= 0.5 else { continue }
                gapsTotal += 1
                // Gap considered "hit" if at least 40% of the gap is NOT covered by predictions
                let gapCovered = intervalOverlap([GTInterval(inSec: gapStart, outSec: gapEnd)], preds)
                let gapLen = gapEnd - gapStart
                if gapCovered <= gapLen * 0.60 {
                    gapsHit += 1
                }
            }
        }

        let union = gtDur + predDur - inter
        let clipIoU = union > 1e-6 ? (inter / union) : 1.0
        residuals.append(ResidualClipError(
            fileName: clip.fileName,
            durationSec: clip.durationSeconds,
            gtSec: gtDur,
            predSec: predDur,
            iou: clipIoU,
            gtIntervalsCount: gts.count,
            predIntervalsCount: preds.count
        ))
    }

    let auc = computeRocAuc(scores: allScores, labels: allLabels)
    let f1 = computeFrameF1(scores: allScores, labels: allLabels, threshold: frameThreshold)
    let fRec = gtKeptFiles > 0 ? Double(fileTP) / Double(gtKeptFiles) : 0.0
    let fPrec = (fileTP + fileFP) > 0 ? Double(fileTP) / Double(fileTP + fileFP) : 0.0
    let tPrec = totalPred > 0 ? totalInter / totalPred : 0.0
    let tRec = totalGT > 0 ? totalInter / totalGT : 0.0
    let tF1 = (tPrec + tRec) > 0 ? (2.0 * tPrec * tRec / (tPrec + tRec)) : 0.0
    let tUnion = totalPred + totalGT - totalInter
    let tIoU = tUnion > 0 ? totalInter / tUnion : 0.0
    let gapRec = gapsTotal > 0 ? Double(gapsHit) / Double(gapsTotal) : 0.0

    let metrics = EvalMetrics(
        label: label,
        frameRocAuc: auc,
        frameF1: f1,
        fileRecall: fRec,
        filePrecision: fPrec,
        rejectedAgreed: fileTN,
        rejectedTotalGT: gtRejFiles,
        falseRejectsOnKeptFiles: fileFN,
        keptTotalGT: gtKeptFiles,
        timePrecision: tPrec,
        timeRecall: tRec,
        timeF1: tF1,
        timeIoU: tIoU,
        medianHeadTrimErrorSec: computeMedian(headErrors),
        medianTailTrimErrorSec: computeMedian(tailErrors),
        internalGapRecall: gapRec,
        internalGapsHit: gapsHit,
        internalGapsTotal: gapsTotal,
        totalRawSec: totalRaw,
        totalPredSec: totalPred,
        totalGTSec: totalGT,
        predNetPct: totalRaw > 0 ? totalPred * 100.0 / totalRaw : 0.0,
        gtNetPct: totalRaw > 0 ? totalGT * 100.0 / totalRaw : 0.0
    )
    residuals.sort { $0.iou < $1.iou }
    return (metrics, residuals)
}

// MARK: - DataFrame & Model Helpers

func makeDataFrame(featureNames: [String], rows: [[Double]], labels: [Bool]) -> DataFrame {
    var df = DataFrame()
    for (colIdx, name) in featureNames.enumerated() {
        var col = [Double]()
        col.reserveCapacity(rows.count)
        for r in rows {
            let v = r[colIdx]
            col.append(v.isFinite ? v : 0.0)
        }
        df.append(column: Column(name: name, contents: col))
    }
    df.append(column: Column(name: "label", contents: labels.map { $0 ? "keep" : "cut" }))
    return df
}

func predictKeepProbs(model: MLModel, featureNames: [String], rows: [[Double]]) throws -> [Double] {
    guard !rows.isEmpty else { return [] }
    let providers: [MLFeatureProvider] = try rows.map { row in
        var dict = [String: Any](minimumCapacity: featureNames.count)
        for i in 0..<featureNames.count {
            let v = row[i]
            dict[featureNames[i]] = v.isFinite ? v : 0.0
        }
        return try MLDictionaryFeatureProvider(dictionary: dict)
    }
    let batch = MLArrayBatchProvider(array: providers)
    let outBatch = try model.predictions(fromBatch: batch)
    var probs = [Double](repeating: 0.0, count: rows.count)
    for i in 0..<outBatch.count {
        let out = outBatch.features(at: i)
        if let dict = out.featureValue(for: "labelProbability")?.dictionaryValue {
            probs[i] = (dict["keep"] as? Double) ?? 0.0
        } else if let str = out.featureValue(for: "label")?.stringValue {
            probs[i] = (str == "keep") ? 1.0 : 0.0
        }
    }
    return probs
}

func trainAndCompileModel(
    featureNames: [String],
    rows: [[Double]],
    labels: [Bool],
    maxDepth: Int,
    maxIterations: Int,
    minChildWeight: Double,
    stepSize: Double,
    rowSubsample: Double,
    columnSubsample: Double,
    destURL: URL,
    version: String
) throws -> MLModel {
    let df = makeDataFrame(featureNames: featureNames, rows: rows, labels: labels)
    let params = MLBoostedTreeClassifier.ModelParameters(
        validation: .none,
        maxDepth: maxDepth,
        maxIterations: maxIterations,
        minLossReduction: 0.05,
        minChildWeight: minChildWeight,
        randomSeed: 42,
        stepSize: stepSize,
        rowSubsample: rowSubsample,
        columnSubsample: columnSubsample
    )
    let classifier = try MLBoostedTreeClassifier(
        trainingData: df,
        targetColumn: "label",
        featureColumns: featureNames,
        parameters: params
    )
    let fm = FileManager.default
    let tmpModelURL = fm.temporaryDirectory.appendingPathComponent("SmartCullFilter_\(UUID().uuidString).mlmodel")
    defer { try? fm.removeItem(at: tmpModelURL) }
    try classifier.write(
        to: tmpModelURL,
        metadata: MLModelMetadata(
            author: "Vision Smart Cull Trainer",
            shortDescription: "Predicts probability that a video frame passes Domenico's technical filter (keep vs cut).",
            version: version
        )
    )
    let compiledTmp = try MLModel.compileModel(at: tmpModelURL)
    if fm.fileExists(atPath: destURL.path) {
        try fm.removeItem(at: destURL)
    }
    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: compiledTmp, to: destURL)
    try? fm.removeItem(at: compiledTmp)
    let cfg = MLModelConfiguration()
    cfg.computeUnits = .cpuOnly
    return try MLModel(contentsOf: destURL, configuration: cfg)
}

func printMetrics(_ m: EvalMetrics) {
    print("\n--- \(m.label) ---")
    print(String(format: "  Frame ROC-AUC:        %.4f | Frame F1: %.4f", m.frameRocAuc, m.frameF1))
    print(String(format: "  File Precision/Rec:   %.1f%% / %.1f%%", m.filePrecision * 100, m.fileRecall * 100))
    print(String(format: "  Clip scartate match:  %d/%d | Falsi scarti su buone: %d/%d",
                 m.rejectedAgreed, m.rejectedTotalGT, m.falseRejectsOnKeptFiles, m.keptTotalGT))
    print(String(format: "  Time Precision:       %.1f%%", m.timePrecision * 100))
    print(String(format: "  Time Recall:          %.1f%%", m.timeRecall * 100))
    print(String(format: "  Time F1 / IoU:        %.1f%% / %.1f%%", m.timeF1 * 100, m.timeIoU * 100))
    print(String(format: "  Head/Tail Trim Err:   mediana %.2fs / %.2fs", m.medianHeadTrimErrorSec, m.medianTailTrimErrorSec))
    print(String(format: "  Internal Gap Recall:  %d/%d (%.1f%%)", m.internalGapsHit, m.internalGapsTotal, m.internalGapRecall * 100))
    print(String(format: "  Net Ratio:            %.1f%% (%.1f min) vs GT %.1f%% (%.1f min)",
                 m.predNetPct, m.totalPredSec / 60.0, m.gtNetPct, m.totalGTSec / 60.0))
}

// MARK: - Main Entry

@main
struct TrainSmartCullFilterCLI {
    static func main() throws {
        var datasetPath = "scripts/smart_cull/output/cull_training_dataset.json"
        var modelsOutPath = "Resources/Models"
        var reportOutPath = "scripts/smart_cull/output/training_evaluation_report.json"

        let args = CommandLine.arguments
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--dataset":
                if i + 1 < args.count { datasetPath = args[i + 1]; i += 1 }
            case "--models-out":
                if i + 1 < args.count { modelsOutPath = args[i + 1]; i += 1 }
            case "--report-out":
                if i + 1 < args.count { reportOutPath = args[i + 1]; i += 1 }
            default:
                break
            }
            i += 1
        }

        let fm = FileManager.default
        let data = try Data(contentsOf: URL(fileURLWithPath: datasetPath))
        let dataset = try JSONDecoder().decode(CullTrainingDataset.self, from: data)
        let fNames = dataset.featureNames
        let clips = dataset.clips.filter { !$0.frames.isEmpty }
        print("Dataset caricato: \(clips.count) clip, \(dataset.totalFrames) frame (\(dataset.keptFrames) kept = \(String(format: "%.1f%%", Double(dataset.keptFrames) * 100.0 / Double(max(1, dataset.totalFrames)))))")

        // 1. Per-feature separation analysis
        var sepStats: [FeatureSeparationStat] = []
        for (fIdx, name) in fNames.enumerated() {
            var keptVals: [Double] = []
            var cutVals: [Double] = []
            var scores: [Double] = []
            var labels: [Bool] = []
            for c in clips {
                for f in c.frames {
                    let v = f.features[fIdx]
                    scores.append(v)
                    labels.append(f.kept)
                    if f.kept { keptVals.append(v) } else { cutVals.append(v) }
                }
            }
            let meanK = keptVals.isEmpty ? 0.0 : keptVals.reduce(0.0, +) / Double(keptVals.count)
            let meanC = cutVals.isEmpty ? 0.0 : cutVals.reduce(0.0, +) / Double(cutVals.count)
            let varK = keptVals.count > 1 ? keptVals.reduce(0.0) { $0 + ($1 - meanK) * ($1 - meanK) } / Double(keptVals.count - 1) : 0.0
            let varC = cutVals.count > 1 ? cutVals.reduce(0.0) { $0 + ($1 - meanC) * ($1 - meanC) } / Double(cutVals.count - 1) : 0.0
            let pooled = sqrt(0.5 * (varK + varC))
            let cohensD = pooled > 1e-8 ? (meanK - meanC) / pooled : 0.0
            let auc = computeRocAuc(scores: scores, labels: labels)
            sepStats.append(FeatureSeparationStat(
                name: name,
                meanKept: meanK,
                meanCut: meanC,
                cohensD: cohensD,
                singleFeatureAuc: auc
            ))
        }
        sepStats.sort { abs($0.cohensD) > abs($1.cohensD) }
        print("\n=== TOP FEATURE SEPARATION (Cohen's d, positive = higher when KEPT) ===")
        for s in sepStats.prefix(16) {
            print(String(format: "  %-20s  kept=%.3f  cut=%.3f  d=%+.3f  AUC=%.3f",
                         (s.name as NSString).utf8String!, s.meanKept, s.meanCut, s.cohensD, s.singleFeatureAuc))
        }

        // 2. Stratified 5-Fold GroupKFold by clip (zero same-clip leakage)
        let kFolds = 5
        let clipKeptRatios: [(idx: Int, ratio: Double)] = clips.enumerated().map { (idx, c) in
            let r = Double(c.frames.filter { $0.kept }.count) / Double(max(1, c.frames.count))
            return (idx, r)
        }.sorted { $0.ratio < $1.ratio }

        var foldOfClip = [Int](repeating: 0, count: clips.count)
        for (rank, entry) in clipKeptRatios.enumerated() {
            foldOfClip[entry.idx] = rank % kFolds
        }

        // 3. Regularized hyperparameter grid evaluated strictly out-of-fold
        let candidates: [(depth: Int, iters: Int, minChild: Double, step: Double, rowSub: Double, colSub: Double)] = [
            (3, 45, 10.0, 0.07, 0.75, 0.75),
            (4, 45, 8.0,  0.07, 0.75, 0.75),
            (4, 60, 10.0, 0.06, 0.75, 0.75),
            (3, 65, 12.0, 0.06, 0.80, 0.75)
        ]

        print("\n=== 5-FOLD GROUPKFOLD HYPERPARAMETER SWEEP ===")
        var trials: [HyperparamTrial] = []
        var bestIdx = 0
        var bestOOFProbsByClip: [[Double]] = []
        var bestAuc = -1.0

        let tmpFoldModelURL = fm.temporaryDirectory.appendingPathComponent("fold_tmp_\(UUID().uuidString).mlmodelc")
        defer { try? fm.removeItem(at: tmpFoldModelURL) }

        for (cIdx, hp) in candidates.enumerated() {
            var oofByClip = [[Double]](repeating: [], count: clips.count)
            var allScores: [Double] = []
            var allLabels: [Bool] = []

            for fold in 0..<kFolds {
                var trainRows: [[Double]] = []
                var trainLabels: [Bool] = []
                for (clipIdx, clip) in clips.enumerated() where foldOfClip[clipIdx] != fold {
                    for f in clip.frames {
                        trainRows.append(f.features)
                        trainLabels.append(f.kept)
                    }
                }
                let foldModel = try trainAndCompileModel(
                    featureNames: fNames,
                    rows: trainRows,
                    labels: trainLabels,
                    maxDepth: hp.depth,
                    maxIterations: hp.iters,
                    minChildWeight: hp.minChild,
                    stepSize: hp.step,
                    rowSubsample: hp.rowSub,
                    columnSubsample: hp.colSub,
                    destURL: tmpFoldModelURL,
                    version: "cv"
                )

                for (clipIdx, clip) in clips.enumerated() where foldOfClip[clipIdx] == fold {
                    let rows = clip.frames.map { $0.features }
                    let probs = try predictKeepProbs(model: foldModel, featureNames: fNames, rows: rows)
                    oofByClip[clipIdx] = probs
                    allScores.append(contentsOf: probs)
                    allLabels.append(contentsOf: clip.frames.map { $0.kept })
                }
            }

            let cvAuc = computeRocAuc(scores: allScores, labels: allLabels)
            let cvF1 = computeFrameF1(scores: allScores, labels: allLabels, threshold: 0.50)
            let trial = HyperparamTrial(
                maxDepth: hp.depth,
                maxIterations: hp.iters,
                minChildWeight: hp.minChild,
                stepSize: hp.step,
                rowSubsample: hp.rowSub,
                columnSubsample: hp.colSub,
                cvRocAuc: cvAuc,
                cvFrameF1: cvF1
            )
            trials.append(trial)
            print(String(format: "  [%d] depth=%d iter=%d minChild=%.0f step=%.2f  -> CV ROC-AUC=%.4f  F1@0.5=%.4f",
                         cIdx + 1, hp.depth, hp.iters, hp.minChild, hp.step, cvAuc, cvF1))
            if cvAuc > bestAuc {
                bestAuc = cvAuc
                bestIdx = cIdx
                bestOOFProbsByClip = oofByClip
            }
        }

        let bestHP = trials[bestIdx]
        print(String(format: "\nMigliore configurazione: depth=%d iter=%d minChild=%.0f step=%.2f (CV ROC-AUC=%.4f)",
                     bestHP.maxDepth, bestHP.maxIterations, bestHP.minChildWeight, bestHP.stepSize, bestHP.cvRocAuc))

        // 4. Evaluate Old Heuristic
        let oldScoresByClip = clips.map { $0.frames.map { $0.oldSmoothScore } }
        let oldIntervalsByClip = clips.map { buildOldHeuristicIntervals(for: $0) }
        let (oldMetrics, _) = evaluatePredictions(
            label: "VECCHIA EURISTICA (frameGate=0.34)",
            clips: clips,
            frameScoresByClip: oldScoresByClip,
            predIntervalsByClip: oldIntervalsByClip,
            frameThreshold: 0.34
        )

        // 5. Sweep hysteresis thresholds on strictly out-of-fold probabilities
        var bestCfg = SmartCullFilterConfig(
            version: "2.0",
            trainedAt: ISO8601DateFormatter().string(from: Date()),
            shootCount: dataset.shootNames.count,
            clipCount: clips.count,
            frameCount: dataset.totalFrames,
            enterThreshold: 0.54,
            exitThreshold: 0.42,
            minSegmentDurationSec: 1.65,
            maxBridgeJerk: 5.5,
            padStartSec: 0.20,
            padEndSec: 0.60,
            cvRocAuc: bestHP.cvRocAuc,
            cvFrameF1: bestHP.cvFrameF1,
            featureNames: fNames
        )
        var bestScoreObj = -1.0
        var bestOOFMetrics = oldMetrics
        var bestResiduals: [ResidualClipError] = []

        for enterStep in stride(from: 0.42, through: 0.70, by: 0.02) {
            for gap in stride(from: 0.04, through: 0.20, by: 0.02) {
                let exitVal = max(0.25, enterStep - gap)
                var testCfg = bestCfg
                testCfg.enterThreshold = (enterStep * 100).rounded() / 100
                testCfg.exitThreshold = (exitVal * 100).rounded() / 100

                let predIntervals = clips.enumerated().map { (idx, clip) in
                    buildDecodedIntervals(for: clip, probs: bestOOFProbsByClip[idx], config: testCfg)
                }
                let (m, res) = evaluatePredictions(
                    label: "NUOVO FILTRO COREML (5-Fold Out-of-Fold)",
                    clips: clips,
                    frameScoresByClip: bestOOFProbsByClip,
                    predIntervalsByClip: predIntervals,
                    frameThreshold: testCfg.enterThreshold
                )
                // Optimize Time IoU primarily, with mild regularizer to keep Net% near GT
                let obj = m.timeIoU
                if obj > bestScoreObj {
                    bestScoreObj = obj
                    bestCfg = testCfg
                    bestOOFMetrics = m
                    bestResiduals = res
                }
            }
        }

        bestCfg.cvFrameF1 = bestOOFMetrics.frameF1
        bestCfg.cvTimePrecision = bestOOFMetrics.timePrecision
        bestCfg.cvTimeRecall = bestOOFMetrics.timeRecall
        bestCfg.cvTimeIoU = bestOOFMetrics.timeIoU

        print(String(format: "\nSoglie isteresi scelte (OOF): enter=%.2f  exit=%.2f  minSeg=%.2fs  maxBridgeJerk=%.1f",
                     bestCfg.enterThreshold, bestCfg.exitThreshold, bestCfg.minSegmentDurationSec, bestCfg.maxBridgeJerk))
        printMetrics(oldMetrics)
        printMetrics(bestOOFMetrics)

        print("\n=== PEGGIORI 10 CLIP (RESIDUI OOF) ===")
        for r in bestResiduals.prefix(10) {
            print(String(format: "  %-32s dur=%.1fs  GT=%.1fs (%d seg)  Pred=%.1fs (%d seg)  IoU=%.1f%%",
                         (r.fileName as NSString).utf8String!, r.durationSec, r.gtSec, r.gtIntervalsCount, r.predSec, r.predIntervalsCount, r.iou * 100))
        }

        // 6. Train final model on ALL clips
        var allRows: [[Double]] = []
        var allLabels: [Bool] = []
        allRows.reserveCapacity(dataset.totalFrames)
        allLabels.reserveCapacity(dataset.totalFrames)
        for c in clips {
            for f in c.frames {
                allRows.append(f.features)
                allLabels.append(f.kept)
            }
        }

        let modelsOutURL = URL(fileURLWithPath: modelsOutPath)
        try fm.createDirectory(at: modelsOutURL, withIntermediateDirectories: true)
        let finalModelURL = modelsOutURL.appendingPathComponent("SmartCullTechnicalFilter.mlmodelc")
        _ = try trainAndCompileModel(
            featureNames: fNames,
            rows: allRows,
            labels: allLabels,
            maxDepth: bestHP.maxDepth,
            maxIterations: bestHP.maxIterations,
            minChildWeight: bestHP.minChildWeight,
            stepSize: bestHP.stepSize,
            rowSubsample: bestHP.rowSubsample,
            columnSubsample: bestHP.columnSubsample,
            destURL: finalModelURL,
            version: bestCfg.version
        )

        let configOutURL = modelsOutURL.appendingPathComponent("smart_cull_filter_config.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(bestCfg).write(to: configOutURL, options: .atomic)

        let evalReport = TrainingEvaluationReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            shootCount: dataset.shootNames.count,
            clipCount: clips.count,
            frameCount: dataset.totalFrames,
            keptFrameCount: dataset.keptFrames,
            bestParams: bestHP,
            allTrials: trials,
            selectedConfig: bestCfg,
            oldHeuristicMetrics: oldMetrics,
            oofCoreMLMetrics: bestOOFMetrics,
            featureSeparation: sepStats,
            worstResiduals: Array(bestResiduals.prefix(20)),
            modelOutputPath: finalModelURL.path,
            configOutputPath: configOutURL.path
        )
        let repURL = URL(fileURLWithPath: reportOutPath)
        try fm.createDirectory(at: repURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(evalReport).write(to: repURL, options: .atomic)

        print("\nModello compilato: \(finalModelURL.path)")
        print("Config salvata:    \(configOutURL.path)")
        print("Report salvato:    \(repURL.path)")
    }
}
