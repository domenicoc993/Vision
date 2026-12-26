import CoreML
import Foundation

/// Loads Vision's CreateML-trained technical filter (`SmartCullTechnicalFilter.mlmodelc` +
/// `smart_cull_filter_config.json`) and performs fast CPU-only batch inference on the 31
/// frame-level features shared with `ExtractCullTrainingCLI` and `TrainSmartCullFilterCLI`.
public final class SmartCullFilterModel {
    public static let shared = SmartCullFilterModel()

    private let lock = NSLock()
    private var loadedModel: MLModel?
    private var modelAttempted = false
    private var loadedConfig: SmartCullFilterConfig?
    private var configAttempted = false

    public init() {}

    // MARK: - Resource Discovery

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

    public var isMLModelLoaded: Bool {
        return getModel() != nil
    }

    public var activeConfig: SmartCullFilterConfig {
        lock.lock()
        defer { lock.unlock() }
        if configAttempted {
            return loadedConfig ?? .defaultConfig
        }
        configAttempted = true
        if let url = findModelResourceURL(name: "smart_cull_filter_config", ext: "json"),
           let data = try? Data(contentsOf: url),
           let cfg = try? JSONDecoder().decode(SmartCullFilterConfig.self, from: data) {
            loadedConfig = cfg
            return cfg
        }
        DebugLogger.shared.log("smart_cull_filter_config.json non trovato; uso soglie di default.", level: .warning)
        return .defaultConfig
    }

    private func getModel() -> MLModel? {
        lock.lock()
        defer { lock.unlock() }
        if modelAttempted { return loadedModel }
        modelAttempted = true

        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly

        if let compiledURL = findModelResourceURL(name: "SmartCullTechnicalFilter", ext: "mlmodelc"),
           let model = try? MLModel(contentsOf: compiledURL, configuration: cfg) {
            loadedModel = model
            return model
        }
        if let pkgURL = findModelResourceURL(name: "SmartCullTechnicalFilter", ext: "mlpackage"),
           let tmpCompiled = try? MLModel.compileModel(at: pkgURL),
           let model = try? MLModel(contentsOf: tmpCompiled, configuration: cfg) {
            loadedModel = model
            return model
        }
        DebugLogger.shared.log("SmartCullTechnicalFilter.mlmodelc non trovato; uso fallback euristico calibrato.", level: .warning)
        return nil
    }

    // MARK: - Batch Keep-Probability Prediction

    public func predictKeepProbabilities(features: [SmartCullFrameFeatureVector]) -> [Double] {
        guard !features.isEmpty else { return [] }
        guard let model = getModel() else {
            return features.map { Self.heuristicKeepProbability(for: $0) }
        }
        do {
            let providers: [MLFeatureProvider] = try features.map { fv in
                try MLDictionaryFeatureProvider(dictionary: fv.toDictionary())
            }
            let batch = MLArrayBatchProvider(array: providers)
            let outBatch = try model.predictions(fromBatch: batch)
            var result = [Double](repeating: 0.0, count: features.count)
            for i in 0..<outBatch.count {
                let out = outBatch.features(at: i)
                if let dict = out.featureValue(for: "labelProbability")?.dictionaryValue {
                    result[i] = (dict["keep"] as? Double) ?? 0.0
                } else if let str = out.featureValue(for: "label")?.stringValue {
                    result[i] = (str == "keep") ? 1.0 : 0.0
                }
            }
            return result
        } catch {
            DebugLogger.shared.log("SmartCullFilterModel CoreML errore: \(error.localizedDescription); uso fallback euristico.", level: .warning)
            return features.map { Self.heuristicKeepProbability(for: $0) }
        }
    }

    // MARK: - Calibrated Heuristic Fallback (with bokeh/macro protection)

    private static func heuristicKeepProbability(for fv: SmartCullFrameFeatureVector) -> Double {
        let v = fv.values
        let tFromStart = v[0]
        let tFromEnd = v[1]
        let aesNorm = v[4]
        let isUtility = v[6] > 0.5
        let sharpNorm = v[7]
        let exposureNorm = v[10]
        let motionJerk = v[16]
        let jerkLocalMax = v[20]

        var p = 0.25 + 0.35 * aesNorm + 0.20 * sharpNorm + 0.20 * exposureNorm
        // Penalize whip/reposition jerk
        p -= min(0.45, max(0.0, (max(motionJerk, jerkLocalMax * 0.7) - 3.0) * 0.055))
        // Slight boundary caution (head/tail trims)
        if tFromStart < 0.9 { p -= 0.14 }
        if tFromEnd < 0.8 { p -= 0.12 }
        // Bokeh/macro protection: only penalize utility if aesthetics is low
        let realUtil = isUtility && ((aesNorm < 0.55 && sharpNorm < 0.25) || aesNorm < 0.32)
        if realUtil { p *= 0.40 }
        return max(0.0, min(1.0, p))
    }
}
