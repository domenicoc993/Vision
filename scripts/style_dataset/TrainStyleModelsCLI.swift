import CoreML
import CreateML
import Foundation
import TabularData

// MARK: - Dataset JSON Schema (matches StyleDatasetCLI output)

struct DatasetAnalyzedSegment: Codable {
    let startSeconds: Double
    let endSeconds: Double
}

struct DatasetCut: Codable {
    let timeSeconds: Double
    let type: String
    let offsetMs: Double?
}

struct DatasetStats: Codable {
    let cutCountTotal: Int
    let cutsPerMinute: Double
    let shotDurMedian: Double
    let pctDownbeat: Double
    let pctBeat: Double
    let pctSubBeat: Double
    let pctOffGrid: Double
    let meanSignedOffsetMs: Double
}

struct DatasetVideoRecord: Codable {
    let id: String
    let profile: String
    let root: String
    let name: String
    let relPath: String
    let durationSeconds: Double
    let bpm: Double
    let usedBeatThisModel: Bool
    let musicRatio: Double
    let analyzedSegments: [DatasetAnalyzedSegment]?
    let cuts: [DatasetCut]
    let stats: DatasetStats
    let richSlots: [RichGridSlot]?
}

struct TrainingVideoReport: Codable {
    let profile: String
    let trainVideos: Int
    let valVideos: Int
    let trainRows: Int
    let trainPositives: Int
    let valRows: Int
    let valPositives: Int
    let valRocAuc: Double
    let valBestThreshold: Double
    let valPrecision: Double
    let valRecall: Double
    let valF1: Double
    let valCutRateMaePct: Double
    let valMedianActualCuts: Double
    let valMedianPredCuts: Double
    let prior: StylePacingPrior
    let modelOutputPath: String
}

struct TrainingReport: Codable {
    let generatedAt: String
    let skippedVideos: [String]
    let profiles: [TrainingVideoReport]
}

// MARK: - Helper Statistics

func percentile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return 0.0 }
    let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
    return sorted[idx]
}

func computeEnergyTierPrior(beatDurs: [Double], bpmMean: Double, fallbackMedianBeats: Double) -> StyleEnergyTierPrior {
    let valid = beatDurs.filter { $0 >= 0.25 && $0 <= 32.0 }.sorted()
    guard valid.count >= 6 else {
        let m = max(0.5, fallbackMedianBeats)
        let logM = log(m)
        return StyleEnergyTierPrior(
            medianBeats: m,
            p15Beats: max(0.4, m * 0.55),
            p85Beats: min(24.0, m * 1.85),
            logDurMean: logM,
            logDurStd: 0.52,
            targetCutsPerMinute: bpmMean / m
        )
    }
    let logs = valid.map { log($0) }
    let meanL = logs.reduce(0.0, +) / Double(logs.count)
    let varL = logs.reduce(0.0) { $0 + ($1 - meanL) * ($1 - meanL) } / Double(logs.count)
    let stdL = max(0.26, min(0.85, sqrt(varL)))
    let medB = percentile(valid, 0.50)
    return StyleEnergyTierPrior(
        medianBeats: medB,
        p15Beats: max(0.35, percentile(valid, 0.15)),
        p85Beats: min(28.0, percentile(valid, 0.85)),
        logDurMean: meanL,
        logDurStd: stdL,
        targetCutsPerMinute: bpmMean / max(0.35, medB)
    )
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

func bestF1Threshold(scores: [Double], labels: [Bool]) -> (threshold: Double, precision: Double, recall: Double, f1: Double) {
    var bestF1 = -1.0
    var bestT = 0.5
    var bestP = 0.0
    var bestR = 0.0
    for step in 1...95 {
        let t = Double(step) * 0.01
        var tp = 0, fp = 0, fn = 0
        for i in 0..<scores.count {
            let pred = scores[i] >= t
            if pred && labels[i] { tp += 1 }
            else if pred && !labels[i] { fp += 1 }
            else if !pred && labels[i] { fn += 1 }
        }
        let p = tp + fp > 0 ? Double(tp) / Double(tp + fp) : 0.0
        let r = tp + fn > 0 ? Double(tp) / Double(tp + fn) : 0.0
        let f1 = (p + r) > 0 ? 2.0 * p * r / (p + r) : 0.0
        if f1 > bestF1 {
            bestF1 = f1
            bestT = t
            bestP = p
            bestR = r
        }
    }
    return (bestT, bestP, bestR, max(0.0, bestF1))
}

/// Strictly 1-to-1 cut-to-slot assignment inside `analyzedSegments` trimmed by 0.25s on each end.
func buildLabeledRows(for rec: DatasetVideoRecord) -> (
    slots: [RichGridSlot],
    features: [StyleSlotFeatureVector],
    labels: [Bool],
    segmentIds: [Int],
    matchedCutTimes: [Double]
) {
    guard let allSlots = rec.richSlots, !allSlots.isEmpty else {
        return ([], [], [], [], [])
    }
    let segs: [DatasetAnalyzedSegment]
    if let explicit = rec.analyzedSegments, !explicit.isEmpty {
        segs = explicit
    } else {
        segs = [DatasetAnalyzedSegment(startSeconds: 0.0, endSeconds: rec.durationSeconds)]
    }

    let edgeMargin = 0.25
    let allFeatures = StyleSlotFeatureExtractor.extractFeatureRows(slots: allSlots, bpm: rec.bpm)

    // Filter strictly to slots inside trimmed analyzed segments
    var keptSlots: [RichGridSlot] = []
    var keptFeatures: [StyleSlotFeatureVector] = []
    var keptSegIds: [Int] = []
    keptSlots.reserveCapacity(allSlots.count)
    keptFeatures.reserveCapacity(allSlots.count)

    for i in 0..<allSlots.count {
        let t = allSlots[i].timeSeconds
        for (sIdx, seg) in segs.enumerated() {
            if t >= seg.startSeconds + edgeMargin && t <= seg.endSeconds - edgeMargin {
                keptSlots.append(allSlots[i])
                keptFeatures.append(allFeatures[i])
                keptSegIds.append(sIdx)
                break
            }
        }
    }

    guard !keptSlots.isEmpty else {
        return ([], [], [], [], [])
    }

    var labels = [Bool](repeating: false, count: keptSlots.count)
    var matchedCutTimes: [Double] = []
    let tolerance = 0.110
    let realCuts = rec.cuts.filter { $0.type == "hard" || $0.type == "fade_black" }

    // 1-to-1 assignment: each real cut marks ONLY its single closest kept slot within ±110ms
    var claimedBestDist = [Double](repeating: Double.greatestFiniteMagnitude, count: keptSlots.count)
    for cut in realCuts {
        let ct = cut.timeSeconds
        // Verify cut itself falls inside trimmed analyzed segment
        let inside = segs.contains { ct >= $0.startSeconds + edgeMargin && ct <= $0.endSeconds - edgeMargin }
        guard inside else { continue }

        var lo = 0
        var hi = keptSlots.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if keptSlots[mid].timeSeconds < ct { lo = mid + 1 } else { hi = mid }
        }
        var bestIdx = -1
        var bestDist = tolerance + 1e-9
        for idx in max(0, lo - 1)...min(keptSlots.count - 1, lo + 1) {
            let d = abs(keptSlots[idx].timeSeconds - ct)
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        if bestIdx >= 0 && bestDist <= tolerance {
            if bestDist < claimedBestDist[bestIdx] {
                claimedBestDist[bestIdx] = bestDist
                labels[bestIdx] = true
                matchedCutTimes.append(ct)
            }
        }
    }

    return (keptSlots, keptFeatures, labels, keptSegIds, matchedCutTimes.sorted())
}

func makeDataFrame(features: [StyleSlotFeatureVector], labels: [Bool]) -> DataFrame {
    var df = DataFrame()
    let fCount = StyleSlotFeatureVector.featureNames.count
    for colIdx in 0..<fCount {
        let colName = StyleSlotFeatureVector.featureNames[colIdx]
        var colValues = [Double]()
        colValues.reserveCapacity(features.count)
        for row in features {
            colValues.append(row.values[colIdx])
        }
        df.append(column: Column(name: colName, contents: colValues))
    }
    let labelStrings = labels.map { $0 ? "cut" : "no" }
    df.append(column: Column(name: "label", contents: labelStrings))
    return df
}

func predictProbabilities(model: MLModel, features: [StyleSlotFeatureVector]) throws -> [Double] {
    guard !features.isEmpty else { return [] }
    let providers: [MLFeatureProvider] = try features.map { fv in
        try MLDictionaryFeatureProvider(dictionary: fv.toDictionary())
    }
    let batch = MLArrayBatchProvider(array: providers)
    let outBatch = try model.predictions(fromBatch: batch)
    var probs = [Double](repeating: 0.0, count: features.count)
    for i in 0..<outBatch.count {
        let out = outBatch.features(at: i)
        if let dict = out.featureValue(for: "labelProbability")?.dictionaryValue {
            probs[i] = (dict["cut"] as? Double) ?? 0.0
        }
    }
    return probs
}

func computePacingPrior(
    profile: StyleProfile,
    trainRecords: [DatasetVideoRecord],
    trainLabeled: [(slots: [RichGridSlot], features: [StyleSlotFeatureVector], labels: [Bool], segmentIds: [Int], matchedCutTimes: [Double])],
    valMetrics: (auc: Double, f1: Double, prec: Double, rec: Double, cutErrPct: Double)
) -> StylePacingPrior {
    var totalCuts = 0
    var totalSlots = 0
    var dbTot = 0, dbHit = 0
    var bTot = 0, bHit = 0
    var sTot = 0, sHit = 0

    var allSecDurs: [Double] = []
    var allBeatDurs: [Double] = []
    var quietBeatDurs: [Double] = []
    var midBeatDurs: [Double] = []
    var highBeatDurs: [Double] = []
    var offsetsMs: [Double] = []

    var burstCondTot = 0
    var burstCondHit = 0
    var maxStreak = 1
    var bpmValues: [Double] = []

    for (rIdx, rec) in trainRecords.enumerated() {
        let data = trainLabeled[rIdx]
        let bpm = max(40.0, min(220.0, rec.bpm))
        bpmValues.append(bpm)
        let beatPeriod = 60.0 / bpm

        for c in rec.cuts {
            if let off = c.offsetMs { offsetsMs.append(off) }
        }

        totalSlots += data.slots.count
        for i in 0..<data.slots.count {
            let sl = data.slots[i]
            let hit = data.labels[i]
            if hit { totalCuts += 1 }
            if sl.isDownbeat {
                dbTot += 1
                if hit { dbHit += 1 }
            } else if sl.isBeat {
                bTot += 1
                if hit { bHit += 1 }
            } else {
                sTot += 1
                if hit { sHit += 1 }
            }
        }

        // Shot durations strictly inside each analyzed segment
        let segs = rec.analyzedSegments ?? [DatasetAnalyzedSegment(startSeconds: 0.0, endSeconds: rec.durationSeconds)]
        for (sIdx, _) in segs.enumerated() {
            let segCutIndices = data.slots.indices.filter { data.segmentIds[$0] == sIdx && data.labels[$0] }
            guard segCutIndices.count >= 2 else { continue }
            var prevBeats: Double? = nil
            var curStreak = 0
            for k in 1..<segCutIndices.count {
                let i0 = segCutIndices[k - 1]
                let i1 = segCutIndices[k]
                let dt = data.slots[i1].timeSeconds - data.slots[i0].timeSeconds
                guard dt >= 0.16 && dt <= 35.0 else { continue }
                let beats = dt / beatPeriod
                allSecDurs.append(dt)
                allBeatDurs.append(beats)

                var rmsSum = 0.0
                for idx in i0...i1 { rmsSum += data.slots[idx].localRmsNorm }
                let meanRms = rmsSum / Double(max(1, i1 - i0 + 1))
                if meanRms < 0.42 { quietBeatDurs.append(beats) }
                else if meanRms < 0.78 { midBeatDurs.append(beats) }
                else { highBeatDurs.append(beats) }

                let isBurst = beats < 2.2
                if let pb = prevBeats, pb < 2.2 {
                    burstCondTot += 1
                    if isBurst { burstCondHit += 1 }
                }
                if isBurst {
                    curStreak += 1
                    if curStreak > maxStreak { maxStreak = curStreak }
                } else {
                    curStreak = 0
                }
                prevBeats = beats
            }
        }
    }

    let sortedSec = allSecDurs.sorted()
    let sortedBeats = allBeatDurs.sorted()
    let sortedOff = offsetsMs.sorted()
    let bpmMean = bpmValues.isEmpty ? 110.0 : (bpmValues.reduce(0.0, +) / Double(bpmValues.count))
    let globalMedBeats = sortedBeats.isEmpty ? 3.5 : percentile(sortedBeats, 0.50)

    let minGapSec = max(0.20, min(1.2, sortedSec.isEmpty ? 0.35 : percentile(sortedSec, 0.05)))
    let maxGapSec = max(minGapSec + 1.5, min(20.0, sortedSec.isEmpty ? 8.0 : percentile(sortedSec, 0.96)))
    let minGapBeats = max(0.40, sortedBeats.isEmpty ? 0.75 : percentile(sortedBeats, 0.05))
    let maxGapBeats = max(minGapBeats + 2.0, min(32.0, sortedBeats.isEmpty ? 14.0 : percentile(sortedBeats, 0.96)))

    let baseRate = max(0.02, min(0.85, Double(totalCuts) / Double(max(1, totalSlots))))
    let dbRate = dbTot > 0 ? Double(dbHit) / Double(dbTot) : baseRate
    let bRate = bTot > 0 ? Double(bHit) / Double(bTot) : baseRate
    let sRate = sTot > 0 ? Double(sHit) / Double(sTot) : baseRate
    let burstRate = burstCondTot > 0 ? Double(burstCondHit) / Double(burstCondTot) : 0.0

    return StylePacingPrior(
        profile: profile.rawValue,
        videoCount: trainRecords.count,
        totalCuts: totalCuts,
        totalSlots: totalSlots,
        baseCutRate: baseRate,
        minGapSeconds: minGapSec,
        maxGapSeconds: maxGapSec,
        minGapBeats: minGapBeats,
        maxGapBeats: maxGapBeats,
        quietTier: computeEnergyTierPrior(beatDurs: quietBeatDurs, bpmMean: bpmMean, fallbackMedianBeats: globalMedBeats * 1.15),
        midTier: computeEnergyTierPrior(beatDurs: midBeatDurs, bpmMean: bpmMean, fallbackMedianBeats: globalMedBeats),
        highTier: computeEnergyTierPrior(beatDurs: highBeatDurs, bpmMean: bpmMean, fallbackMedianBeats: max(0.5, globalMedBeats * 0.85)),
        downbeatCutRate: dbRate,
        beatCutRate: bRate,
        subbeatCutRate: sRate,
        burstContinueRate: burstRate,
        maxBurstStreak: min(10, max(2, maxStreak)),
        medianSignedOffsetMs: sortedOff.isEmpty ? 0.0 : percentile(sortedOff, 0.50),
        valRocAuc: valMetrics.auc,
        valF1: valMetrics.f1,
        valPrecision: valMetrics.prec,
        valRecall: valMetrics.rec,
        valCutRateErrorPct: valMetrics.cutErrPct
    )
}

@main
struct TrainStyleModelsCLI {
    static func main() throws {
        let fm = FileManager.default
        let projectDir = URL(fileURLWithPath: fm.currentDirectoryPath)
        let datasetDir = projectDir.appendingPathComponent("scripts/style_dataset/output/dataset_json")
        let modelsOutDir = projectDir.appendingPathComponent("Resources/Models")
        let reportURL = projectDir.appendingPathComponent("scripts/style_dataset/output/training_report.json")
        try fm.createDirectory(at: modelsOutDir, withIntermediateDirectories: true)

        let files = try fm.contentsOfDirectory(at: datasetDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        print("Loading \(files.count) extracted JSON records from \(datasetDir.path)...")
        var skipped: [String] = []
        var byProfile: [StyleProfile: [DatasetVideoRecord]] = [:]

        for url in files {
            do {
                let data = try Data(contentsOf: url)
                let rec = try JSONDecoder().decode(DatasetVideoRecord.self, from: data)
                guard let profile = StyleProfile(rawValue: rec.profile) else {
                    skipped.append("\(rec.id): unknown profile \(rec.profile)")
                    continue
                }
                guard rec.usedBeatThisModel else {
                    skipped.append("\(rec.id) (\(rec.name)): BeatThis not used")
                    continue
                }
                guard rec.stats.cutCountTotal >= 2 else {
                    skipped.append("\(rec.id) (\(rec.name)): <2 cuts (\(rec.stats.cutCountTotal))")
                    continue
                }
                guard rec.musicRatio >= 0.35 else {
                    skipped.append("\(rec.id) (\(rec.name)): low musicRatio \(String(format: "%.2f", rec.musicRatio))")
                    continue
                }
                byProfile[profile, default: []].append(rec)
            } catch {
                skipped.append("\(url.lastPathComponent): decode error \(error.localizedDescription)")
            }
        }

        print("Loaded valid records across profiles (skipped \(skipped.count)):")
        for s in skipped { print("  SKIP: \(s)") }

        var priorsMap: [String: StylePacingPrior] = [:]
        var reports: [TrainingVideoReport] = []

        for profile in StyleProfile.allCases {
            let records = (byProfile[profile] ?? []).sorted { $0.id < $1.id }
            print("\n=== TRAINING PROFILE: \(profile.rawValue) (\(records.count) videos) ===")
            guard records.count >= 5 else {
                fputs("ERROR: Profile \(profile.rawValue) has too few valid videos (\(records.count))\n", stderr)
                exit(1)
            }

            // Deterministic 80/20 video-level split (every 5th video -> validation)
            var trainRecs: [DatasetVideoRecord] = []
            var valRecs: [DatasetVideoRecord] = []
            for (idx, r) in records.enumerated() {
                if idx % 5 == 4 { valRecs.append(r) } else { trainRecs.append(r) }
            }
            if valRecs.isEmpty { valRecs.append(trainRecs.removeLast()) }

            let trainLabeled = trainRecs.map { buildLabeledRows(for: $0) }
            let valLabeled = valRecs.map { buildLabeledRows(for: $0) }

            var trainFeatures: [StyleSlotFeatureVector] = []
            var trainLabels: [Bool] = []
            for d in trainLabeled {
                trainFeatures.append(contentsOf: d.features)
                trainLabels.append(contentsOf: d.labels)
            }

            var valFeatures: [StyleSlotFeatureVector] = []
            var valLabels: [Bool] = []
            for d in valLabeled {
                valFeatures.append(contentsOf: d.features)
                valLabels.append(contentsOf: d.labels)
            }

            let trainPos = trainLabels.filter { $0 }.count
            let valPos = valLabels.filter { $0 }.count
            print("  Train: \(trainRecs.count) videos | \(trainLabels.count) slots (\(trainPos) cuts, \(String(format: "%.1f%%", Double(trainPos)*100.0/Double(max(1, trainLabels.count)))))")
            print("  Val:   \(valRecs.count) videos | \(valLabels.count) slots (\(valPos) cuts, \(String(format: "%.1f%%", Double(valPos)*100.0/Double(max(1, valLabels.count)))))")

            let trainDF = makeDataFrame(features: trainFeatures, labels: trainLabels)

            let params = MLBoostedTreeClassifier.ModelParameters(
                validation: .none,
                maxDepth: 5,
                maxIterations: 120,
                minLossReduction: 0.05,
                minChildWeight: 5.0,
                randomSeed: 42,
                stepSize: 0.08,
                rowSubsample: 0.8,
                columnSubsample: 0.8
            )
            let classifier = try MLBoostedTreeClassifier(
                trainingData: trainDF,
                targetColumn: "label",
                featureColumns: StyleSlotFeatureVector.featureNames,
                parameters: params
            )

            // Save temporary .mlmodel and compile to .mlmodelc
            let tmpModelURL = fm.temporaryDirectory.appendingPathComponent("\(profile.modelFileName)_\(UUID().uuidString).mlmodel")
            defer { try? fm.removeItem(at: tmpModelURL) }
            try classifier.write(
                to: tmpModelURL,
                metadata: MLModelMetadata(
                    author: "Vision Style Trainer",
                    shortDescription: "Predicts editing cut probability per beat/subbeat slot for \(profile.displayName) style.",
                    version: "1.0"
                )
            )
            let compiledTempURL = try MLModel.compileModel(at: tmpModelURL)
            let finalModelURL = modelsOutDir.appendingPathComponent("\(profile.modelFileName).mlmodelc")
            if fm.fileExists(atPath: finalModelURL.path) {
                try fm.removeItem(at: finalModelURL)
            }
            try fm.copyItem(at: compiledTempURL, to: finalModelURL)
            try? fm.removeItem(at: compiledTempURL)

            let mlModel = try MLModel(contentsOf: finalModelURL)
            let valProbs = try predictProbabilities(model: mlModel, features: valFeatures)
            let auc = computeRocAuc(scores: valProbs, labels: valLabels)
            let f1Stats = bestF1Threshold(scores: valProbs, labels: valLabels)

            // Preliminary prior to run end-to-end DP decoder evaluation on held-out validation videos
            let rawPrior = computePacingPrior(
                profile: profile,
                trainRecords: trainRecs,
                trainLabeled: trainLabeled,
                valMetrics: (auc, f1Stats.f1, f1Stats.precision, f1Stats.recall, 0.0)
            )

            // Evaluate DP sequence decoder cut-count accuracy on held-out validation videos
            var relErrors: [Double] = []
            var actualCounts: [Double] = []
            var predCounts: [Double] = []
            var cursor = 0
            for (vIdx, vRec) in valRecs.enumerated() {
                let d = valLabeled[vIdx]
                let cnt = d.slots.count
                let sliceProbs = Array(valProbs[cursor..<(cursor + cnt)])
                cursor += cnt
                guard cnt >= 4 else { continue }

                let segs = vRec.analyzedSegments ?? [DatasetAnalyzedSegment(startSeconds: 0.0, endSeconds: vRec.durationSeconds)]
                var predCutsTotal = 0
                var actualCutsTotal = 0
                for (sIdx, _) in segs.enumerated() {
                    let indices = d.slots.indices.filter { d.segmentIds[$0] == sIdx }
                    guard indices.count >= 4 else { continue }
                    let sSlots = indices.map { d.slots[$0] }
                    let sProbs = indices.map { sliceProbs[$0] }
                    let act = indices.filter { d.labels[$0] }.count
                    guard act >= 1 else { continue }
                    let decoded = StyleSequenceDecoder.decodeCuts(
                        slots: sSlots,
                        probs: sProbs,
                        bpm: vRec.bpm,
                        prior: rawPrior,
                        sensitivity: 0.50
                    )
                    predCutsTotal += decoded.count
                    actualCutsTotal += act
                }
                if actualCutsTotal >= 2 {
                    actualCounts.append(Double(actualCutsTotal))
                    predCounts.append(Double(predCutsTotal))
                    relErrors.append(abs(Double(predCutsTotal) - Double(actualCutsTotal)) / Double(actualCutsTotal) * 100.0)
                }
            }
            let cutErrPct = relErrors.isEmpty ? 0.0 : (relErrors.reduce(0.0, +) / Double(relErrors.count))
            let medActual = actualCounts.isEmpty ? 0.0 : percentile(actualCounts.sorted(), 0.50)
            let medPred = predCounts.isEmpty ? 0.0 : percentile(predCounts.sorted(), 0.50)

            let finalPrior = computePacingPrior(
                profile: profile,
                trainRecords: trainRecs,
                trainLabeled: trainLabeled,
                valMetrics: (auc, f1Stats.f1, f1Stats.precision, f1Stats.recall, cutErrPct)
            )
            priorsMap[profile.rawValue] = finalPrior

            print(String(format: "  VAL METRICS: ROC-AUC=%.3f | F1=%.3f (P=%.3f R=%.3f @ t=%.2f) | DP cut-count MAPE=%.1f%% (med actual=%.1f vs pred=%.1f)",
                         auc, f1Stats.f1, f1Stats.precision, f1Stats.recall, f1Stats.threshold, cutErrPct, medActual, medPred))
            print(String(format: "  PRIORS: medShot=%.2f beats (Q:%.2f M:%.2f H:%.2f) | DB=%.1f%% B=%.1f%% Sub=%.1f%% | burstCont=%.2f | medOff=%+.0fms",
                         exp(finalPrior.midTier.logDurMean),
                         finalPrior.quietTier.medianBeats, finalPrior.midTier.medianBeats, finalPrior.highTier.medianBeats,
                         finalPrior.downbeatCutRate * 100.0, finalPrior.beatCutRate * 100.0, finalPrior.subbeatCutRate * 100.0,
                         finalPrior.burstContinueRate, finalPrior.medianSignedOffsetMs))

            reports.append(TrainingVideoReport(
                profile: profile.rawValue,
                trainVideos: trainRecs.count,
                valVideos: valRecs.count,
                trainRows: trainLabels.count,
                trainPositives: trainPos,
                valRows: valLabels.count,
                valPositives: valPos,
                valRocAuc: auc,
                valBestThreshold: f1Stats.threshold,
                valPrecision: f1Stats.precision,
                valRecall: f1Stats.recall,
                valF1: f1Stats.f1,
                valCutRateMaePct: cutErrPct,
                valMedianActualCuts: medActual,
                valMedianPredCuts: medPred,
                prior: finalPrior,
                modelOutputPath: finalModelURL.path
            ))
        }

        let iso = ISO8601DateFormatter().string(from: Date())
        let bundle = StyleCutterPriorsBundle(version: 1, trainedAt: iso, profiles: priorsMap)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let priorsURL = modelsOutDir.appendingPathComponent("style_cutter_priors.json")
        try encoder.encode(bundle).write(to: priorsURL)

        let report = TrainingReport(generatedAt: iso, skippedVideos: skipped, profiles: reports)
        try encoder.encode(report).write(to: reportURL)

        print("\nTRAINING_COMPLETE!")
        print("  Priors saved: \(priorsURL.path)")
        print("  Report saved: \(reportURL.path)")
    }
}
