import Foundation
import CoreML
import Accelerate
import Compression

/// Errori specifici del motore neurale `DeepFilterNet3-CoreML` (48 kHz nativo).
public enum DeepFilterNet3Error: LocalizedError {
    case modelMissing
    case auxiliaryMissing
    case auxiliaryMalformed(String)
    case downloadFailed(String)
    case dspSetupFailed
    case predictionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelMissing:
            return "Modello AI Studio 48 kHz (DeepFilterNet3) non installato. Premi \"Scarica AI Studio (2.3 MB)\" nell'Inspector Audio."
        case .auxiliaryMissing:
            return "File auxiliary.npz del modello DeepFilterNet3 mancante."
        case .auxiliaryMalformed(let msg):
            return "Dati ausiliari DeepFilterNet3 non validi: \(msg)"
        case .downloadFailed(let msg):
            return "Download del modello AI Studio fallito: \(msg)"
        case .dspSetupFailed:
            return "Inizializzazione DFT 960 punti (Accelerate/vDSP) fallita."
        case .predictionFailed(let msg):
            return "Inferenza DeepFilterNet3 fallita: \(msg)"
        }
    }
}

/// Gestisce scoperta, verifica e download 1-click del modello `aufklarer/DeepFilterNet3-CoreML` (~2.3 MB, Apache-2.0).
public final class DeepFilterNet3ModelManager: @unchecked Sendable {
    public static let shared = DeepFilterNet3ModelManager()

    public static let huggingFaceRepo = "aufklarer/DeepFilterNet3-CoreML"
    private static let treeAPIURL = URL(string: "https://huggingface.co/api/models/aufklarer/DeepFilterNet3-CoreML/tree/main?recursive=true")!
    private static let resolveBaseURLString = "https://huggingface.co/aufklarer/DeepFilterNet3-CoreML/resolve/main/"
    private static let requiredRelativePaths: [String] = [
        "auxiliary.npz",
        "DeepFilterNet3.mlmodelc/model.mil",
        "DeepFilterNet3.mlmodelc/coremldata.bin",
        "DeepFilterNet3.mlmodelc/weights/weight.bin"
    ]
    private static let fallbackDownloadList: [String] = [
        "auxiliary.npz",
        "DeepFilterNet3.mlmodelc/model.mil",
        "DeepFilterNet3.mlmodelc/coremldata.bin",
        "DeepFilterNet3.mlmodelc/weights/weight.bin",
        "DeepFilterNet3.mlmodelc/analytics/coremldata.bin"
    ]

    private let lock = NSLock()
    private init() {}

    public var userModelsBaseDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("Vision/Models", isDirectory: true)
    }

    public var userModelDirectory: URL {
        userModelsBaseDirectory.appendingPathComponent("DeepFilterNet3", isDirectory: true)
    }

    /// Percorso della prima installazione valida trovata (Bundle, dev Resources, Application Support).
    public var installedDirectoryURL: URL? {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("Models/DeepFilterNet3", isDirectory: true))
        }
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Resources/Models/DeepFilterNet3", isDirectory: true)
        candidates.append(devURL)
        candidates.append(userModelDirectory)

        for dir in candidates where Self.isValidModelDirectory(dir) {
            return dir
        }
        return nil
    }

    public var isModelInstalled: Bool {
        installedDirectoryURL != nil
    }

    public static func isValidModelDirectory(_ dir: URL) -> Bool {
        let fm = FileManager.default
        for rel in requiredRelativePaths {
            let fileURL = dir.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value <= 0 {
                return false
            }
        }
        return true
    }

    /// Scarica tutti i file del bundle precompilato `DeepFilterNet3.mlmodelc` e `auxiliary.npz`.
    public func downloadModel(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: userModelsBaseDirectory, withIntermediateDirectories: true)

        progress(0.02)
        let remoteFiles = await fetchRemoteFileList()
        guard !remoteFiles.isEmpty else {
            throw DeepFilterNet3Error.downloadFailed("Elenco file remoto vuoto.")
        }

        let tempDir = userModelsBaseDirectory.appendingPathComponent(".DeepFilterNet3_tmp_\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            if fm.fileExists(atPath: tempDir.path) {
                try? fm.removeItem(at: tempDir)
            }
        }

        let totalCount = Double(remoteFiles.count)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        for (idx, relPath) in remoteFiles.enumerated() {
            try Task.checkCancellation()
            let encoded = relPath
                .split(separator: "/")
                .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            guard let url = URL(string: Self.resolveBaseURLString + encoded) else {
                throw DeepFilterNet3Error.downloadFailed("URL non valido per \(relPath)")
            }

            let destFile = tempDir.appendingPathComponent(relPath)
            try fm.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)

            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(from: url)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw DeepFilterNet3Error.downloadFailed("Errore rete su \(relPath): \(error.localizedDescription)")
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                // analytics/coremldata.bin è opzionale su alcuni mirror.
                if !Self.requiredRelativePaths.contains(relPath) && http.statusCode == 404 {
                    continue
                }
                throw DeepFilterNet3Error.downloadFailed("HTTP \(http.statusCode) scaricando \(relPath).")
            }
            guard !data.isEmpty else {
                throw DeepFilterNet3Error.downloadFailed("File vuoto ricevuto: \(relPath).")
            }
            try data.write(to: destFile, options: .atomic)
            progress(0.05 + 0.90 * (Double(idx + 1) / totalCount))
        }

        guard Self.isValidModelDirectory(tempDir) else {
            throw DeepFilterNet3Error.downloadFailed("Il bundle scaricato è incompleto o danneggiato.")
        }

        let target = userModelDirectory
        lock.lock()
        defer { lock.unlock() }
        if fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
        try fm.moveItem(at: tempDir, to: target)
        progress(1.0)
        return target
    }

    private func fetchRemoteFileList() async -> [String] {
        do {
            var request = URLRequest(url: Self.treeAPIURL)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return Self.fallbackDownloadList
            }
            guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return Self.fallbackDownloadList
            }
            let files = items.compactMap { entry -> String? in
                guard (entry["type"] as? String) == "file",
                      let path = entry["path"] as? String,
                      !path.contains("..") else {
                    return nil
                }
                if path == "auxiliary.npz" || path.hasPrefix("DeepFilterNet3.mlmodelc/") {
                    return path
                }
                return nil
            }
            let hasRequired = Self.requiredRelativePaths.allSatisfy { files.contains($0) }
            return hasRequired ? files.sorted() : Self.fallbackDownloadList
        } catch {
            return Self.fallbackDownloadList
        }
    }
}

/// Reader minimale zero-dipendenze per file NumPy `.npz` (ZIP stored/deflate, Float32, gestione Fortran-order).
enum NpzFloatReader {
    static func read(url: URL) throws -> [String: [Float]] {
        let data = try Data(contentsOf: url)
        var result: [String: [Float]] = [:]

        // Preferisce la lettura tramite Central Directory per supportare anche archivi con data descriptor.
        if let cdEntries = parseCentralDirectory(data), !cdEntries.isEmpty {
            for entry in cdEntries {
                guard let floats = readEntry(data: data, entry: entry) else { continue }
                result[entry.name] = floats
            }
            return result
        }

        // Fallback scansione sequenziale dei local file header.
        var offset = 0
        while offset + 30 <= data.count {
            guard readUInt32(data, at: offset) == 0x04034B50 else { break }
            let method = readUInt16(data, at: offset + 8)
            var compSize = Int(readUInt32(data, at: offset + 18))
            var uncompSize = Int(readUInt32(data, at: offset + 22))
            let nameLen = Int(readUInt16(data, at: offset + 26))
            let extraLen = Int(readUInt16(data, at: offset + 28))
            let nameStart = offset + 30
            guard nameStart + nameLen + extraLen <= data.count else { break }

            let name = cleanEntryName(String(data: data[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? "")
            if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF {
                let extra = parseZip64Extra(data, start: nameStart + nameLen, length: extraLen, needUncomp: uncompSize == 0xFFFFFFFF, needComp: compSize == 0xFFFFFFFF, needOffset: false)
                if let u = extra.uncompSize { uncompSize = u }
                if let c = extra.compSize { compSize = c }
            }

            let dataStart = nameStart + nameLen + extraLen
            let entryCompSize = (method == 0 && compSize == 0) ? uncompSize : compSize
            guard dataStart + entryCompSize <= data.count else { break }

            let entry = ZipEntry(name: name, method: method, compressedSize: entryCompSize, uncompressedSize: uncompSize, localHeaderOffset: offset)
            if let floats = readEntry(data: data, entry: entry) {
                result[name] = floats
            }
            offset = dataStart + entryCompSize
        }
        return result
    }

    private struct ZipEntry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static func parseCentralDirectory(_ data: Data) -> [ZipEntry]? {
        guard data.count >= 22 else { return nil }
        let searchStart = max(0, data.count - 65557)
        var eocdOffset: Int?
        var i = data.count - 22
        while i >= searchStart {
            if readUInt32(data, at: i) == 0x06054B50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else { return nil }
        let entryCount = Int(readUInt16(data, at: eocd + 10))
        let cdOffset = Int(readUInt32(data, at: eocd + 16))
        guard cdOffset >= 0, cdOffset < data.count else { return nil }

        var entries: [ZipEntry] = []
        var offset = cdOffset
        for _ in 0..<entryCount {
            guard offset + 46 <= data.count, readUInt32(data, at: offset) == 0x02014B50 else { break }
            let method = readUInt16(data, at: offset + 10)
            var compSize = Int(readUInt32(data, at: offset + 20))
            var uncompSize = Int(readUInt32(data, at: offset + 24))
            let nameLen = Int(readUInt16(data, at: offset + 28))
            let extraLen = Int(readUInt16(data, at: offset + 30))
            let commentLen = Int(readUInt16(data, at: offset + 32))
            var localOffset = Int(readUInt32(data, at: offset + 42))

            let nameStart = offset + 46
            guard nameStart + nameLen + extraLen + commentLen <= data.count else { break }
            let rawName = String(data: data[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            let name = cleanEntryName(rawName)

            let needUncomp = (uncompSize == 0xFFFFFFFF)
            let needComp = (compSize == 0xFFFFFFFF)
            let needLoc = (localOffset == 0xFFFFFFFF)
            if needUncomp || needComp || needLoc {
                let extra = parseZip64Extra(data, start: nameStart + nameLen, length: extraLen, needUncomp: needUncomp, needComp: needComp, needOffset: needLoc)
                if let u = extra.uncompSize { uncompSize = u }
                if let c = extra.compSize { compSize = c }
                if let l = extra.localOffset { localOffset = l }
            }

            entries.append(ZipEntry(name: name, method: method, compressedSize: compSize, uncompressedSize: uncompSize, localHeaderOffset: localOffset))
            offset = nameStart + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func readEntry(data: Data, entry: ZipEntry) -> [Float]? {
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count, readUInt32(data, at: off) == 0x04034B50 else { return nil }
        let nameLen = Int(readUInt16(data, at: off + 26))
        let extraLen = Int(readUInt16(data, at: off + 28))
        let dataStart = off + 30 + nameLen + extraLen
        guard dataStart + entry.compressedSize <= data.count else { return nil }

        let payload: Data
        if entry.method == 0 {
            payload = data.subdata(in: dataStart..<(dataStart + entry.uncompressedSize))
        } else if entry.method == 8 {
            guard entry.uncompressedSize > 0,
                  let inflated = inflateRawDeflate(data: data, start: dataStart, compLength: entry.compressedSize, expectedLength: entry.uncompressedSize) else {
                return nil
            }
            payload = inflated
        } else {
            return nil
        }

        return parseNpyFloat32(payload)
    }

    private static func inflateRawDeflate(data: Data, start: Int, compLength: Int, expectedLength: Int) -> Data? {
        var output = Data(count: expectedLength)
        let decodedCount = output.withUnsafeMutableBytes { dstRaw -> Int in
            data.withUnsafeBytes { srcRaw -> Int in
                guard let dst = dstRaw.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dst, expectedLength,
                    src.advanced(by: start), compLength,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedLength else { return nil }
        return output
    }

    private static func parseNpyFloat32(_ data: Data) -> [Float]? {
        guard data.count >= 10,
              data[0] == 0x93, data[1] == 0x4E, data[2] == 0x55, data[3] == 0x4D, data[4] == 0x50, data[5] == 0x59 else {
            return nil
        }
        let major = data[6]
        let headerSize: Int
        let headerLen: Int
        if major == 1 {
            headerSize = 10
            headerLen = Int(readUInt16(data, at: 8))
        } else if major == 2 || major == 3 {
            guard data.count >= 12 else { return nil }
            headerSize = 12
            headerLen = Int(readUInt32(data, at: 8))
        } else {
            return nil
        }

        let floatStart = headerSize + headerLen
        guard headerLen > 0, floatStart <= data.count,
              let header = String(data: data[headerSize..<floatStart], encoding: .ascii) else {
            return nil
        }
        // Verifica che sia Float32 little-endian (`<f4`, `=f4` o `f4`).
        guard header.contains("<f4") || header.contains("=f4") || header.contains("'f4'") || header.contains("\"f4\"") else {
            return nil
        }
        let numBytes = data.count - floatStart
        guard numBytes > 0, numBytes.isMultiple(of: MemoryLayout<Float>.size) else { return nil }
        let numFloats = numBytes / MemoryLayout<Float>.size

        var raw = [Float](repeating: 0, count: numFloats)
        _ = raw.withUnsafeMutableBytes { dst in
            data.copyBytes(to: dst, from: floatStart..<(floatStart + numBytes))
        }

        // CRITICAL: auxiliary.npz di aufklarer/DeepFilterNet3-CoreML memorizza erb_inv_fb [32, 481] in Fortran-order!
        let isFortran = header.contains("'fortran_order': True") || header.contains("\"fortran_order\": True")
        guard isFortran else { return raw }
        guard let shape = parseShape(fromNpyHeader: header),
              shape.count > 1,
              checkedElementCount(of: shape, limit: numFloats) == numFloats else {
            return nil
        }
        return fortranToRowMajor(raw, shape: shape)
    }

    private static func parseShape(fromNpyHeader header: String) -> [Int]? {
        guard let keyRange = header.range(of: "shape"),
              let open = header[keyRange.upperBound...].firstIndex(of: "("),
              let close = header[open...].firstIndex(of: ")") else {
            return nil
        }
        let inner = header[header.index(after: open)..<close]
        var dims: [Int] = []
        for token in inner.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let dim = Int(trimmed), dim > 0 else { return nil }
            dims.append(dim)
        }
        return dims.isEmpty ? nil : dims
    }

    private static func checkedElementCount(of shape: [Int], limit: Int) -> Int? {
        var count = 1
        for dim in shape {
            guard dim > 0, count <= limit / dim else { return nil }
            count *= dim
        }
        return count
    }

    private static func fortranToRowMajor(_ input: [Float], shape: [Int]) -> [Float] {
        var rowStrides = Array(repeating: 1, count: shape.count)
        if shape.count > 1 {
            for d in stride(from: shape.count - 2, through: 0, by: -1) {
                rowStrides[d] = rowStrides[d + 1] * shape[d + 1]
            }
        }
        var output = [Float](repeating: 0, count: input.count)
        for rowIdx in output.indices {
            var rem = rowIdx
            var fIdx = 0
            var fStride = 1
            for d in shape.indices {
                let coord = rem / rowStrides[d]
                rem %= rowStrides[d]
                fIdx += coord * fStride
                fStride *= shape[d]
            }
            output[rowIdx] = input[fIdx]
        }
        return output
    }

    private static func parseZip64Extra(_ data: Data, start: Int, length: Int, needUncomp: Bool, needComp: Bool, needOffset: Bool) -> (uncompSize: Int?, compSize: Int?, localOffset: Int?) {
        var cursor = start
        let end = min(data.count, start + length)
        while cursor + 4 <= end {
            let tag = readUInt16(data, at: cursor)
            let size = Int(readUInt16(data, at: cursor + 2))
            cursor += 4
            guard cursor + size <= end else { break }
            if tag == 0x0001 {
                var p = cursor
                var u: Int?
                var c: Int?
                var l: Int?
                if needUncomp && p + 8 <= cursor + size { u = Int(readUInt64(data, at: p)); p += 8 }
                if needComp && p + 8 <= cursor + size { c = Int(readUInt64(data, at: p)); p += 8 }
                if needOffset && p + 8 <= cursor + size { l = Int(readUInt64(data, at: p)); p += 8 }
                return (u, c, l)
            }
            cursor += size
        }
        return (nil, nil, nil)
    }

    private static func cleanEntryName(_ raw: String) -> String {
        raw.hasSuffix(".npy") ? String(raw.dropLast(4)) : raw
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian
        }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        }
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
        }
    }
}

/// Processore `DeepFilterNet3-CoreML` bit-exact rispetto a `libdf`:
/// STFT/iSTFT 960 punti via `vDSP_DFT_zop`, ERB filterbank, normalizzatori esponenziali,
/// rete CoreML (con fallback automatico `.all` -> `.cpuOnly` in caso di NaN/E5RT) e deep filtering complesso 5-tap.
public final class DeepFilterNet3Processor {
    public static let sampleRate = 48_000
    static let fftSize = 960
    static let hopSize = 480
    static let freqBins = fftSize / 2 + 1 // 481
    static let erbBands = 32
    static let dfBins = 96
    static let dfOrder = 5
    static let dfLookahead = 2
    static let padBefore = dfOrder - 1 - dfLookahead // 2
    static let normAlpha: Float = 0.99
    static let maxFrames = 6_000
    private static let defaultChunkSeconds = 45.0
    private static let defaultOverlapMs = 500

    private struct AuxiliaryData {
        let erbFb: [Float]          // [481, 32] row-major
        let erbInvFb: [Float]       // [32, 481] row-major
        let window: [Float]         // [960] Vorbis window
        let meanNormInit: [Float]   // [32]
        let unitNormInit: [Float]   // [96]
    }

    private let modelDirectoryURL: URL
    private let aux: AuxiliaryData
    private let forwardSetup: OpaquePointer
    private let inverseSetup: OpaquePointer
    private let lock = NSLock()
    private var model: MLModel
    private var forceCPUOnly = false

    public init(modelDirectoryURL: URL? = nil) throws {
        guard let dir = modelDirectoryURL ?? DeepFilterNet3ModelManager.shared.installedDirectoryURL,
              DeepFilterNet3ModelManager.isValidModelDirectory(dir) else {
            throw DeepFilterNet3Error.modelMissing
        }
        self.modelDirectoryURL = dir
        self.aux = try Self.loadAuxiliary(from: dir.appendingPathComponent("auxiliary.npz"))

        let modelURL = dir.appendingPathComponent("DeepFilterNet3.mlmodelc", isDirectory: true)
        self.model = try Self.loadCoreMLModel(at: modelURL, cpuOnly: false)

        guard let fwd = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fftSize), .FORWARD),
              let inv = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.fftSize), .INVERSE) else {
            throw DeepFilterNet3Error.dspSetupFailed
        }
        self.forwardSetup = fwd
        self.inverseSetup = inv
    }

    deinit {
        vDSP_DFT_DestroySetup(forwardSetup)
        vDSP_DFT_DestroySetup(inverseSetup)
    }

    private static func loadCoreMLModel(at url: URL, cpuOnly: Bool) throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = cpuOnly ? .cpuOnly : .all
        do {
            return try MLModel(contentsOf: url, configuration: config)
        } catch {
            if !cpuOnly {
                let fallback = MLModelConfiguration()
                fallback.computeUnits = .cpuOnly
                return try MLModel(contentsOf: url, configuration: fallback)
            }
            throw DeepFilterNet3Error.predictionFailed(error.localizedDescription)
        }
    }

    private static func loadAuxiliary(from url: URL) throws -> AuxiliaryData {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DeepFilterNet3Error.auxiliaryMissing
        }
        let arrays = try NpzFloatReader.read(url: url)
        guard let erbFb = arrays["erb_fb"],
              let erbInvFb = arrays["erb_inv_fb"],
              let window = arrays["window"],
              let meanNorm = arrays["mean_norm_state"],
              let unitNorm = arrays["unit_norm_state"] else {
            throw DeepFilterNet3Error.auxiliaryMalformed("Chiavi richieste mancanti in auxiliary.npz.")
        }
        guard erbFb.count == freqBins * erbBands,
              erbInvFb.count == erbBands * freqBins,
              window.count == fftSize,
              meanNorm.count == erbBands,
              unitNorm.count == dfBins else {
            throw DeepFilterNet3Error.auxiliaryMalformed("Dimensioni tensori non corrispondenti allo standard DeepFilterNet3.")
        }
        return AuxiliaryData(
            erbFb: erbFb,
            erbInvFb: erbInvFb,
            window: window,
            meanNormInit: meanNorm,
            unitNormInit: unitNorm
        )
    }

    /// Elabora canali audio PCM Float32 nativi a 48 kHz (mono o stereo / multicanale).
    public func process(
        channels: [[Float]],
        shouldCancel: () -> Bool = { false },
        progress: ((Double) -> Void)? = nil
    ) throws -> [[Float]] {
        lock.lock()
        defer { lock.unlock() }

        guard !channels.isEmpty else { return [] }
        var output: [[Float]] = []
        output.reserveCapacity(channels.count)

        let totalChannels = Double(channels.count)
        for (chIdx, ch) in channels.enumerated() {
            if shouldCancel() { throw CancellationError() }
            let base = Double(chIdx) / totalChannels
            let span = 1.0 / totalChannels
            let enhanced = try enhanceChannel48k(
                ch,
                shouldCancel: shouldCancel,
                progress: { p in progress?(base + p * span) }
            )
            output.append(enhanced)
        }
        progress?(1.0)
        return output
    }

    private func enhanceChannel48k(
        _ samples: [Float],
        shouldCancel: () -> Bool,
        progress: ((Double) -> Void)?
    ) throws -> [Float] {
        guard samples.count > Self.hopSize else { return samples }

        let chunkSamples = Int(Self.defaultChunkSeconds * Double(Self.sampleRate))
        var meanState = aux.meanNormInit
        var unitState = aux.unitNormInit

        if samples.count <= chunkSamples {
            let result = try enhanceChunkCore(
                samples,
                meanNormState: &meanState,
                unitNormState: &unitState,
                shouldCancel: shouldCancel
            )
            progress?(1.0)
            return result
        }

        let overlapSamples = max(1, Self.defaultOverlapMs * Self.sampleRate / 1000)
        let roughHop = chunkSamples - overlapSamples
        let numChunks = max(2, Int(ceil(Double(samples.count - overlapSamples) / Double(roughHop))))
        let evenChunkSamples = max(
            overlapSamples + 1,
            (samples.count + overlapSamples * (numChunks - 1) + numChunks - 1) / numChunks
        )
        let evenHop = evenChunkSamples - overlapSamples

        var output: [Float] = []
        output.reserveCapacity(samples.count)
        var prevTail: [Float] = []

        var offset = 0
        var chunkIdx = 0
        while offset < samples.count {
            if shouldCancel() { throw CancellationError() }
            let end = min(offset + evenChunkSamples, samples.count)
            let chunk = Array(samples[offset..<end])
            let enhanced = try enhanceChunkCore(
                chunk,
                meanNormState: &meanState,
                unitNormState: &unitState,
                shouldCancel: shouldCancel
            )
            let effectiveOverlap = min(overlapSamples, enhanced.count, prevTail.count)

            if prevTail.isEmpty {
                let keepEnd = max(0, enhanced.count - overlapSamples)
                output.append(contentsOf: enhanced[0..<keepEnd])
                prevTail = Array(enhanced[keepEnd..<enhanced.count])
            } else {
                for i in 0..<effectiveOverlap {
                    let t = Float(i) / Float(max(effectiveOverlap - 1, 1))
                    let fadeOut = cos(t * .pi * 0.5)
                    let fadeIn = sin(t * .pi * 0.5)
                    output.append(prevTail[i] * fadeOut + enhanced[i] * fadeIn)
                }
                if prevTail.count > effectiveOverlap {
                    output.append(contentsOf: prevTail[effectiveOverlap..<prevTail.count])
                }
                let midStart = effectiveOverlap
                let midEnd = max(midStart, enhanced.count - overlapSamples)
                output.append(contentsOf: enhanced[midStart..<midEnd])
                prevTail = Array(enhanced[midEnd..<enhanced.count])
            }

            chunkIdx += 1
            progress?(min(0.99, Double(chunkIdx) / Double(numChunks)))
            offset += evenHop
            if samples.count - offset < overlapSamples * 2 { break }
        }

        output.append(contentsOf: prevTail)
        if output.count > samples.count {
            output.removeLast(output.count - samples.count)
        } else if output.count < samples.count {
            output.append(contentsOf: samples[output.count..<samples.count])
        }
        progress?(1.0)
        return output
    }

    private func enhanceChunkCore(
        _ samples: [Float],
        meanNormState: inout [Float],
        unitNormState: inout [Float],
        shouldCancel: () -> Bool
    ) throws -> [Float] {
        if shouldCancel() { throw CancellationError() }

        let padded = samples + [Float](repeating: 0, count: Self.fftSize)
        var analysisMem = [Float](repeating: 0, count: Self.fftSize - Self.hopSize)
        var synthesisMem = [Float](repeating: 0, count: Self.fftSize - Self.hopSize)

        let (specReal, specImag, numFrames) = stftForward(padded, analysisMem: &analysisMem)
        guard numFrames > 0 else { return samples }

        // 1) Feature ERB [T, 32] + exponential mean normalization
        var erbFeats = computeERBFeatures(real: specReal, imag: specImag, numFrames: numFrames)
        let oneMinusAlpha = 1.0 - Self.normAlpha
        for t in 0..<numFrames {
            let base = t * Self.erbBands
            for b in 0..<Self.erbBands {
                let x = erbFeats[base + b]
                let st = x * oneMinusAlpha + meanNormState[b] * Self.normAlpha
                meanNormState[b] = st
                erbFeats[base + b] = (x - st) / 40.0
            }
        }

        // 2) Feature spettrali primi 96 bin + exponential unit normalization
        var specFeatR = [Float](repeating: 0, count: numFrames * Self.dfBins)
        var specFeatI = [Float](repeating: 0, count: numFrames * Self.dfBins)
        for t in 0..<numFrames {
            let srcBase = t * Self.freqBins
            let dstBase = t * Self.dfBins
            for f in 0..<Self.dfBins {
                let re = specReal[srcBase + f]
                let im = specImag[srcBase + f]
                let mag = sqrt(re * re + im * im)
                let st = mag * oneMinusAlpha + unitNormState[f] * Self.normAlpha
                unitNormState[f] = st
                let denom = sqrt(max(st, 1e-10))
                specFeatR[dstBase + f] = re / denom
                specFeatI[dstBase + f] = im / denom
            }
        }

        if shouldCancel() { throw CancellationError() }

        // 3) Inferenza CoreML (con retry automatico su .cpuOnly se ANE produce NaN/Inf o errore)
        let (erbMask, dfCoefsRaw) = try predictWithFallback(
            erbFeats: erbFeats,
            specFeatR: specFeatR,
            specFeatI: specFeatI,
            numFrames: numFrames
        )

        if shouldCancel() { throw CancellationError() }

        // 4) Applica maschera ERB sull'intero spettro
        var fullMask = [Float](repeating: 0, count: numFrames * Self.freqBins)
        erbMask.withUnsafeBufferPointer { mPtr in
            aux.erbInvFb.withUnsafeBufferPointer { invPtr in
                vDSP_mmul(
                    mPtr.baseAddress!, 1,
                    invPtr.baseAddress!, 1,
                    &fullMask, 1,
                    vDSP_Length(numFrames),
                    vDSP_Length(Self.freqBins),
                    vDSP_Length(Self.erbBands)
                )
            }
        }
        var outReal = [Float](repeating: 0, count: specReal.count)
        var outImag = [Float](repeating: 0, count: specImag.count)
        let specCount = vDSP_Length(specReal.count)
        vDSP_vmul(specReal, 1, fullMask, 1, &outReal, 1, specCount)
        vDSP_vmul(specImag, 1, fullMask, 1, &outImag, 1, specCount)

        // 5) Applica Deep Filtering complesso 5-tap sui primi 96 bin (layout df_coefs [1, O=5, T, F=96, 2])
        for t in 0..<numFrames {
            let dstBase = t * Self.freqBins
            for f in 0..<Self.dfBins {
                var accR: Float = 0
                var accI: Float = 0
                for n in 0..<Self.dfOrder {
                    let srcT = t + n - Self.padBefore
                    guard srcT >= 0 && srcT < numFrames else { continue }
                    let sIdx = srcT * Self.freqBins + f
                    let cIdx = ((n * numFrames + t) * Self.dfBins + f) * 2
                    let xRe = specReal[sIdx]
                    let xIm = specImag[sIdx]
                    let wRe = dfCoefsRaw[cIdx]
                    let wIm = dfCoefsRaw[cIdx + 1]
                    accR += xRe * wRe - xIm * wIm
                    accI += xIm * wRe + xRe * wIm
                }
                outReal[dstBase + f] = accR
                outImag[dstBase + f] = accI
            }
        }

        // 6) iSTFT 960 punti e compensazione ritardo algoritmico (`fftSize - hopSize = 480` campioni)
        let rawOut = stftInverse(real: outReal, imag: outImag, numFrames: numFrames, synthesisMem: &synthesisMem)
        let trimStart = Self.fftSize - Self.hopSize
        let trimEnd = min(trimStart + samples.count, rawOut.count)
        guard trimEnd > trimStart else { return samples }

        var enhanced = Array(rawOut[trimStart..<trimEnd])
        if enhanced.count < samples.count {
            enhanced.append(contentsOf: samples[enhanced.count..<samples.count])
        }
        return enhanced
    }

    private func predictWithFallback(
        erbFeats: [Float],
        specFeatR: [Float],
        specFeatI: [Float],
        numFrames: Int
    ) throws -> (mask: [Float], coefs: [Float]) {
        guard numFrames <= Self.maxFrames else {
            throw DeepFilterNet3Error.predictionFailed("Finestra audio oltre il limite di 6000 frame.")
        }

        let erbInput = try MLMultiArray(shape: [1, 1, NSNumber(value: numFrames), NSNumber(value: Self.erbBands)], dataType: .float32)
        let erbPtr = erbInput.dataPointer.assumingMemoryBound(to: Float.self)
        erbFeats.withUnsafeBufferPointer { src in
            erbPtr.update(from: src.baseAddress!, count: numFrames * Self.erbBands)
        }

        let specInput = try MLMultiArray(shape: [1, 2, NSNumber(value: numFrames), NSNumber(value: Self.dfBins)], dataType: .float32)
        let specPtr = specInput.dataPointer.assumingMemoryBound(to: Float.self)
        let chStride = numFrames * Self.dfBins
        specFeatR.withUnsafeBufferPointer { src in
            specPtr.update(from: src.baseAddress!, count: chStride)
        }
        specFeatI.withUnsafeBufferPointer { src in
            specPtr.advanced(by: chStride).update(from: src.baseAddress!, count: chStride)
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "feat_erb": MLFeatureValue(multiArray: erbInput),
            "feat_spec": MLFeatureValue(multiArray: specInput)
        ])

        let maskCount = numFrames * Self.erbBands
        let coefsCount = Self.dfOrder * numFrames * Self.dfBins * 2

        func run(on targetModel: MLModel) throws -> (mask: [Float], coefs: [Float]) {
            let output = try targetModel.prediction(from: provider)
            guard let maskArray = output.featureValue(for: "erb_mask")?.multiArrayValue,
                  let coefsArray = output.featureValue(for: "df_coefs")?.multiArrayValue else {
                throw DeepFilterNet3Error.predictionFailed("Output erb_mask/df_coefs assente.")
            }
            let mask = Self.extractFloats(from: maskArray, expectedCount: maskCount)
            let coefs = Self.extractFloats(from: coefsArray, expectedCount: coefsCount)
            return (mask, coefs)
        }

        do {
            let result = try run(on: model)
            if Self.hasNonFinite(result.mask) || Self.hasNonFinite(result.coefs) {
                if !forceCPUOnly {
                    forceCPUOnly = true
                    let modelURL = modelDirectoryURL.appendingPathComponent("DeepFilterNet3.mlmodelc", isDirectory: true)
                    model = try Self.loadCoreMLModel(at: modelURL, cpuOnly: true)
                    let retry = try run(on: model)
                    if Self.hasNonFinite(retry.mask) || Self.hasNonFinite(retry.coefs) {
                        throw DeepFilterNet3Error.predictionFailed("Valori NaN/Inf rilevati nell'output del modello.")
                    }
                    return retry
                }
                throw DeepFilterNet3Error.predictionFailed("Valori NaN/Inf rilevati nell'output del modello.")
            }
            return result
        } catch {
            if !forceCPUOnly {
                forceCPUOnly = true
                let modelURL = modelDirectoryURL.appendingPathComponent("DeepFilterNet3.mlmodelc", isDirectory: true)
                model = try Self.loadCoreMLModel(at: modelURL, cpuOnly: true)
                let retry = try run(on: model)
                if Self.hasNonFinite(retry.mask) || Self.hasNonFinite(retry.coefs) {
                    throw DeepFilterNet3Error.predictionFailed("Valori NaN/Inf rilevati nell'output del modello.")
                }
                return retry
            }
            throw error
        }
    }

    private func computeERBFeatures(real: [Float], imag: [Float], numFrames: Int) -> [Float] {
        let count = numFrames * Self.freqBins
        var power = [Float](repeating: 0, count: count)
        for i in 0..<count {
            power[i] = real[i] * real[i] + imag[i] * imag[i]
        }

        var erb = [Float](repeating: 0, count: numFrames * Self.erbBands)
        power.withUnsafeBufferPointer { pPtr in
            aux.erbFb.withUnsafeBufferPointer { fbPtr in
                vDSP_mmul(
                    pPtr.baseAddress!, 1,
                    fbPtr.baseAddress!, 1,
                    &erb, 1,
                    vDSP_Length(numFrames),
                    vDSP_Length(Self.erbBands),
                    vDSP_Length(Self.freqBins)
                )
            }
        }

        let erbCount = erb.count
        let erbLen = vDSP_Length(erbCount)
        var erbAdded = [Float](repeating: 0, count: erbCount)
        var erbLog = [Float](repeating: 0, count: erbCount)
        var erbDb = [Float](repeating: 0, count: erbCount)
        var eps: Float = 1e-10
        vDSP_vsadd(erb, 1, &eps, &erbAdded, 1, erbLen)
        var n32 = Int32(erbCount)
        vvlog10f(&erbLog, erbAdded, &n32)
        var ten: Float = 10.0
        vDSP_vsmul(erbLog, 1, &ten, &erbDb, 1, erbLen)
        return erbDb
    }

    private func stftForward(_ audio: [Float], analysisMem: inout [Float]) -> (real: [Float], imag: [Float], frames: Int) {
        let n = Self.fftSize
        let hop = Self.hopSize
        let bins = Self.freqBins
        let overlap = n - hop
        let buffer = analysisMem + audio
        let numFrames = max(0, (buffer.count - n) / hop + 1)
        guard numFrames > 0 else {
            analysisMem = Array(buffer.suffix(overlap))
            return ([], [], 0)
        }

        var real = [Float](repeating: 0, count: numFrames * bins)
        var imag = [Float](repeating: 0, count: numFrames * bins)
        var windowed = [Float](repeating: 0, count: n)
        let zeroImag = [Float](repeating: 0, count: n)
        var outR = [Float](repeating: 0, count: n)
        var outI = [Float](repeating: 0, count: n)
        var scaledR = [Float](repeating: 0, count: bins)
        var scaledI = [Float](repeating: 0, count: bins)
        var invN: Float = 1.0 / Float(n)

        buffer.withUnsafeBufferPointer { buf in
            for frame in 0..<numFrames {
                let start = frame * hop
                vDSP_vmul(buf.baseAddress! + start, 1, aux.window, 1, &windowed, 1, vDSP_Length(n))
                vDSP_DFT_Execute(forwardSetup, windowed, zeroImag, &outR, &outI)
                vDSP_vsmul(outR, 1, &invN, &scaledR, 1, vDSP_Length(bins))
                vDSP_vsmul(outI, 1, &invN, &scaledI, 1, vDSP_Length(bins))
                let dstBase = frame * bins
                for k in 0..<bins {
                    real[dstBase + k] = scaledR[k]
                    imag[dstBase + k] = scaledI[k]
                }
            }
        }

        let consumed = numFrames * hop
        let tail = Array(buffer.suffix(buffer.count - consumed))
        if tail.count >= overlap {
            analysisMem = Array(tail.suffix(overlap))
        } else {
            analysisMem = [Float](repeating: 0, count: overlap - tail.count) + tail
        }
        return (real, imag, numFrames)
    }

    private func stftInverse(real: [Float], imag: [Float], numFrames: Int, synthesisMem: inout [Float]) -> [Float] {
        let n = Self.fftSize
        let hop = Self.hopSize
        let bins = Self.freqBins
        let overlap = n - hop
        let outLen = numFrames * hop
        var output = [Float](repeating: 0, count: outLen)

        var fullR = [Float](repeating: 0, count: n)
        var fullI = [Float](repeating: 0, count: n)
        var outR = [Float](repeating: 0, count: n)
        var outI = [Float](repeating: 0, count: n)
        var windowed = [Float](repeating: 0, count: n)

        for frame in 0..<numFrames {
            let srcBase = frame * bins
            for k in 0..<bins {
                fullR[k] = real[srcBase + k]
                fullI[k] = imag[srcBase + k]
            }
            for k in 1..<(n / 2) {
                fullR[n - k] = fullR[k]
                fullI[n - k] = -fullI[k]
            }

            vDSP_DFT_Execute(inverseSetup, fullR, fullI, &outR, &outI)
            vDSP_vmul(outR, 1, aux.window, 1, &windowed, 1, vDSP_Length(n))

            let memCount = min(n, synthesisMem.count)
            for i in 0..<memCount {
                windowed[i] += synthesisMem[i]
            }

            let dstBase = frame * hop
            for i in 0..<hop where dstBase + i < outLen {
                output[dstBase + i] = windowed[i]
            }

            synthesisMem = Array(windowed[hop..<n])
            if synthesisMem.count < overlap {
                synthesisMem.append(contentsOf: [Float](repeating: 0, count: overlap - synthesisMem.count))
            }
        }
        return output
    }

    private static func hasNonFinite(_ values: [Float]) -> Bool {
        for v in values where !v.isFinite {
            return true
        }
        return false
    }

    private static func extractFloats(from array: MLMultiArray, expectedCount: Int) -> [Float] {
        var out = [Float](repeating: 0, count: expectedCount)
        let shape = array.shape.map { $0.intValue }
        let strides = array.strides.map { $0.intValue }
        let isPacked = isContiguousRowMajor(shape: shape, strides: strides)

        if isPacked {
            if array.dataType == .float16 {
                let ptr = array.dataPointer.assumingMemoryBound(to: UInt16.self)
                for i in 0..<min(expectedCount, array.count) {
                    out[i] = float16BitsToFloat32(ptr[i])
                }
            } else if array.dataType == .float32 {
                let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
                let n = min(expectedCount, array.count)
                out.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: ptr, count: n)
                }
            } else {
                for i in 0..<min(expectedCount, array.count) {
                    out[i] = array[i].floatValue
                }
            }
            return out
        }

        // Fallback strided-safe nel caso CoreML restituisca padding interno.
        let total = shape.reduce(1, *)
        let count = min(expectedCount, total)
        var indices = [Int](repeating: 0, count: shape.count)
        for flat in 0..<count {
            var offset = 0
            for d in 0..<shape.count {
                offset += indices[d] * strides[d]
            }
            if array.dataType == .float16 {
                let ptr = array.dataPointer.assumingMemoryBound(to: UInt16.self)
                out[flat] = float16BitsToFloat32(ptr[offset])
            } else if array.dataType == .float32 {
                let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
                out[flat] = ptr[offset]
            } else {
                out[flat] = array[offset].floatValue
            }
            for d in stride(from: shape.count - 1, through: 0, by: -1) {
                indices[d] += 1
                if indices[d] < shape[d] { break }
                indices[d] = 0
            }
        }
        return out
    }

    private static func isContiguousRowMajor(shape: [Int], strides: [Int]) -> Bool {
        guard !shape.isEmpty, shape.count == strides.count else { return false }
        var expected = 1
        for d in stride(from: shape.count - 1, through: 0, by: -1) {
            if shape[d] > 1 && strides[d] != expected {
                return false
            }
            expected *= max(1, shape[d])
        }
        return true
    }

    /// Conversione IEEE-754 half (`UInt16`) -> `Float32`, portabile sia su Apple Silicon sia su Intel x86_64.
    private static func float16BitsToFloat32(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 {
                return Float(bitPattern: sign)
            }
            var m = mant
            var e = -14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            let fExp = UInt32(e + 127) << 23
            return Float(bitPattern: sign | fExp | (m << 13))
        } else if exp == 31 {
            let fExp: UInt32 = 0xFF << 23
            return Float(bitPattern: sign | fExp | (mant << 13))
        } else {
            let fExp = UInt32(exp - 15 + 127) << 23
            return Float(bitPattern: sign | fExp | (mant << 13))
        }
    }
}
