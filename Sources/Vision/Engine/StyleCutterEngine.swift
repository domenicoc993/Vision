import CoreML
import Foundation

/// Runtime inference engine for Vision's 4 CreateML-trained editing style models
/// (`reel_social`, `spot_recap`, `trailer_eventi`, `film_eventi`).
public final class StyleCutterEngine {
    public static let shared = StyleCutterEngine()

    private let lock = NSLock()
    private var cachedModels: [StyleProfile: MLModel] = [:]
    private var cachedPriors: StyleCutterPriorsBundle?
    private var priorsLoaded: Bool = false

    private struct CacheKey: Hashable {
        let profile: StyleProfile
        let slotCount: Int
        let firstTimeMs: Int
        let lastTimeMs: Int
        let bpmInt: Int
    }
    private var probabilityCache: [CacheKey: [Double]] = [:]

    public init() {}

    // MARK: - Resource Loading

    private func findModelResourceURL(name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Models") {
            return url
        }
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        let fm = FileManager.default
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("Resources/Models/\(name).\(ext)")
        if fm.fileExists(atPath: cwdCandidate.path) {
            return cwdCandidate
        }
        return nil
    }

    public func loadPriorsBundle() -> StyleCutterPriorsBundle? {
        lock.lock()
        defer { lock.unlock() }
        if priorsLoaded { return cachedPriors }
        priorsLoaded = true
        guard let url = findModelResourceURL(name: "style_cutter_priors", ext: "json"),
              let data = try? Data(contentsOf: url),
              let bundle = try? JSONDecoder().decode(StyleCutterPriorsBundle.self, from: data) else {
            DebugLogger.shared.log("style_cutter_priors.json non trovato; uso fallback euristico per stili AI.", level: .warning)
            return nil
        }
        cachedPriors = bundle
        return bundle
    }

    public func prior(for profile: StyleProfile) -> StylePacingPrior {
        if let p = loadPriorsBundle()?.profiles[profile.rawValue] {
            return p
        }
        return Self.fallbackPrior(for: profile)
    }

    public func loadModel(for profile: StyleProfile) -> MLModel? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedModels[profile] {
            return cached
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly // Small tabular boosted trees run fastest on CPU (<5ms batch)

        if let compiledURL = findModelResourceURL(name: profile.modelFileName, ext: "mlmodelc"),
           let model = try? MLModel(contentsOf: compiledURL, configuration: config) {
            cachedModels[profile] = model
            return model
        }
        if let pkgURL = findModelResourceURL(name: profile.modelFileName, ext: "mlpackage"),
           let tempCompiled = try? MLModel.compileModel(at: pkgURL),
           let model = try? MLModel(contentsOf: tempCompiled, configuration: config) {
            cachedModels[profile] = model
            return model
        }
        return nil
    }

    // MARK: - Batch Probability Prediction (Cached)

    public func predictSlotProbabilities(
        profile: StyleProfile,
        slots: [RichGridSlot],
        bpm: Double
    ) -> [Double] {
        guard !slots.isEmpty else { return [] }
        let key = CacheKey(
            profile: profile,
            slotCount: slots.count,
            firstTimeMs: Int((slots[0].timeSeconds * 1000.0).rounded()),
            lastTimeMs: Int((slots[slots.count - 1].timeSeconds * 1000.0).rounded()),
            bpmInt: Int((bpm * 10.0).rounded())
        )
        lock.lock()
        if let hit = probabilityCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let probs: [Double]
        if let model = loadModel(for: profile) {
            let featureRows = StyleSlotFeatureExtractor.extractFeatureRows(slots: slots, bpm: bpm)
            do {
                let providers: [MLFeatureProvider] = try featureRows.map { fv in
                    try MLDictionaryFeatureProvider(dictionary: fv.toDictionary())
                }
                let batch = MLArrayBatchProvider(array: providers)
                let outBatch = try model.predictions(fromBatch: batch)
                var result = [Double](repeating: 0.0, count: slots.count)
                for i in 0..<outBatch.count {
                    let out = outBatch.features(at: i)
                    if let dict = out.featureValue(for: "labelProbability")?.dictionaryValue {
                        result[i] = (dict["cut"] as? Double) ?? 0.0
                    }
                }
                probs = result
            } catch {
                DebugLogger.shared.log("StyleCutter CoreML errore (\(profile.rawValue)): \(error.localizedDescription); uso euristica.", level: .warning)
                probs = Self.heuristicSlotProbabilities(slots: slots, profile: profile)
            }
        } else {
            probs = Self.heuristicSlotProbabilities(slots: slots, profile: profile)
        }

        lock.lock()
        if probabilityCache.count > 48 {
            probabilityCache.removeAll(keepingCapacity: true)
        }
        probabilityCache[key] = probs
        lock.unlock()
        return probs
    }

    // MARK: - End-to-End Cut Selection (CoreML + DP Viterbi Decoder)

    public func selectStyleCuts(
        profile: StyleProfile,
        from result: BeatAnalysisResult,
        sensitivity: Double
    ) -> [Double] {
        let slots: [RichGridSlot]
        if !result.richSlots.isEmpty {
            slots = result.richSlots
        } else {
            slots = StyleSlotFeatureExtractor.synthesizeRichSlots(
                from: result.adaptiveGrid,
                bpm: result.bpm,
                durationSeconds: max(1.0, result.duration.seconds)
            )
        }
        guard slots.count >= 2 else {
            return result.selectAdaptiveCuts(sensitivity: sensitivity)
        }

        let probs = predictSlotProbabilities(profile: profile, slots: slots, bpm: result.bpm)
        let p = prior(for: profile)
        return StyleSequenceDecoder.decodeCuts(
            slots: slots,
            probs: probs,
            bpm: result.bpm,
            prior: p,
            sensitivity: sensitivity
        )
    }

    // MARK: - Safe Fallbacks

    private static func heuristicSlotProbabilities(slots: [RichGridSlot], profile: StyleProfile) -> [Double] {
        let base = fallbackPrior(for: profile).baseCutRate
        return slots.map { sl in
            var score = base
            if sl.isDownbeat { score += 0.22 }
            else if sl.isBeat { score += 0.08 }
            else { score -= 0.06 }
            score += min(0.25, max(-0.08, (sl.localRatio - 1.0) * 0.14))
            score += min(0.20, sl.globalStrength * 0.20)
            return max(0.01, min(0.95, score))
        }
    }

    private static func fallbackPrior(for profile: StyleProfile) -> StylePacingPrior {
        let (medBeats, baseRate, minSec, maxSec, dbRate, bRate, sRate, burst): (Double, Double, Double, Double, Double, Double, Double, Double)
        switch profile {
        case .reelSocial:
            (medBeats, baseRate, minSec, maxSec, dbRate, bRate, sRate, burst) = (2.0, 0.28, 0.35, 3.8, 0.42, 0.30, 0.16, 0.55)
        case .spotRecap:
            (medBeats, baseRate, minSec, maxSec, dbRate, bRate, sRate, burst) = (3.5, 0.16, 0.55, 6.0, 0.32, 0.18, 0.08, 0.25)
        case .trailerEventi:
            (medBeats, baseRate, minSec, maxSec, dbRate, bRate, sRate, burst) = (4.2, 0.12, 0.80, 9.0, 0.28, 0.12, 0.06, 0.12)
        case .filmEventi:
            (medBeats, baseRate, minSec, maxSec, dbRate, bRate, sRate, burst) = (6.0, 0.08, 1.20, 14.0, 0.18, 0.09, 0.04, 0.06)
        }
        let tier = StyleEnergyTierPrior(
            medianBeats: medBeats,
            p15Beats: max(0.5, medBeats * 0.55),
            p85Beats: medBeats * 1.9,
            logDurMean: log(medBeats),
            logDurStd: 0.50,
            targetCutsPerMinute: 110.0 / medBeats
        )
        return StylePacingPrior(
            profile: profile.rawValue,
            videoCount: 0,
            totalCuts: 0,
            totalSlots: 0,
            baseCutRate: baseRate,
            minGapSeconds: minSec,
            maxGapSeconds: maxSec,
            minGapBeats: max(0.5, medBeats * 0.35),
            maxGapBeats: medBeats * 3.0,
            quietTier: tier,
            midTier: tier,
            highTier: tier,
            downbeatCutRate: dbRate,
            beatCutRate: bRate,
            subbeatCutRate: sRate,
            burstContinueRate: burst,
            maxBurstStreak: 4,
            medianSignedOffsetMs: 0.0,
            valRocAuc: 0.5,
            valF1: 0.0,
            valPrecision: 0.0,
            valRecall: 0.0,
            valCutRateErrorPct: 0.0
        )
    }
}
