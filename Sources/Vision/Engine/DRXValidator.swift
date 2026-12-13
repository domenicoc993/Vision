import Foundation

/// Offline validator for DaVinci Resolve `.drx` PowerGrade stills.
/// Decompresses the internal `zstd` protobuf graph in `<Body>` to verify node labels, indices,
/// and detect baked non-default grades before sending timelines from Vision to Resolve.
public enum DRXValidator {
    public enum Status: Equatable, Sendable {
        case valid
        case warning
        case invalid
    }

    public struct NodeSummary: Equatable, Sendable {
        public let index: Int
        public let label: String
        public let hasBakedFloats: Bool
    }

    public struct ValidationResult: Equatable, Sendable {
        public let status: Status
        public let shortBadge: String
        public let detailMessage: String
        public let nodes: [NodeSummary]
    }

    private struct CacheKey: Hashable {
        let path: String
        let modTime: TimeInterval
        let fileSize: Int64
    }
    private static let cacheLock = NSLock()
    private static var validationCache: [CacheKey: ValidationResult] = [:]

    public static func validate(atPath path: String?) -> ValidationResult {
        guard let path = path, !path.isEmpty else {
            return ValidationResult(
                status: .valid,
                shortBadge: "Opzionale",
                detailMessage: "Nessun file .drx selezionato: in Resolve verrà assegnato solo il ColorGroup.",
                nodes: []
            )
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return ValidationResult(
                status: .invalid,
                shortBadge: "File mancante",
                detailMessage: "Il file .drx selezionato non esiste su disco:\n\(path)",
                nodes: []
            )
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modTime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let cacheKey = CacheKey(path: path, modTime: modTime, fileSize: fileSize)
        cacheLock.lock()
        if let cached = validationCache[cacheKey] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let result = computeValidation(atPath: path)
        cacheLock.lock()
        validationCache[cacheKey] = result
        cacheLock.unlock()
        return result
    }

    private static func computeValidation(atPath path: String) -> ValidationResult {
        guard let xml = try? String(contentsOfFile: path, encoding: .utf8),
              xml.contains("Gallery::GyStill") else {
            return ValidationResult(
                status: .invalid,
                shortBadge: ".drx non valido",
                detailMessage: "Il file non ha un header PowerGrade DaVinci Resolve valido (<Gallery::GyStill).",
                nodes: []
            )
        }

        // Extract first <Body> hex blob containing the node graph
        guard let bodyHex = extractFirstTag("Body", in: xml),
              let bodyRaw = hexToData(bodyHex) else {
            return ValidationResult(
                status: .invalid,
                shortBadge: "Grafo assente",
                detailMessage: "Impossibile individuare il grafo nodi (<Body>) dentro il file .drx.",
                nodes: []
            )
        }

        guard let decompressed = decompressZstdBody(bodyRaw) else {
            return ValidationResult(
                status: .warning,
                shortBadge: "XML OK (zstd assente)",
                detailMessage: "Header .drx valido, ma il binario `zstd` non è disponibile per ispezionare i nodi interni.",
                nodes: []
            )
        }

        let nodes = parseNodeSummaries(from: decompressed)
        guard !nodes.isEmpty else {
            return ValidationResult(
                status: .warning,
                shortBadge: "Nodi non letti",
                detailMessage: "Header .drx valido, ma non sono state rilevate etichette nodo riconosciute.",
                nodes: []
            )
        }

        let expectedSlots: [(index: Int, name: String, tokens: [String])] = [
            (1, "EXP", ["exp"]),
            (2, "WB (Linear)", ["wb"]),
            (3, "CON (Luminosity)", ["con", "lum"]),
            (4, "CON", ["con"]),
            (6, "SAT", ["sat"])
        ]

        var warnings: [String] = []
        let maxNodeIdx = nodes.map(\.index).max() ?? 0
        if maxNodeIdx < 6 {
            warnings.append("Indice nodo massimo rilevato: \(maxNodeIdx) (attesi 6 nodi con Nodo 6 SAT; il Mixer al nodo 5 può essere senza etichetta).")
        }

        for slot in expectedSlots {
            if let match = nodes.first(where: { $0.index == slot.index }) {
                let low = match.label.lowercased()
                if !slot.tokens.allSatisfy({ low.contains($0) }) {
                    warnings.append("Nodo \(slot.index) si chiama '\(match.label)' invece di '\(slot.name)'.")
                }
                if match.hasBakedFloats {
                    warnings.append("Nodo \(slot.index) ('\(match.label)') contiene già regolazioni salvate nel .drx (potrebbero sommarsi o essere sovrascritte).")
                }
            } else {
                warnings.append("Nodo \(slot.index) ('\(slot.name)') non trovato nella posizione attesa.")
            }
        }

        let labelsText = nodes.map { "\($0.index): \($0.label)" }.joined(separator: ", ")
        if warnings.isEmpty {
            return ValidationResult(
                status: .valid,
                shortBadge: "✓ Valido (\(nodes.count) nodi puliti)",
                detailMessage: "Struttura nodi verificata e azzerata: \(labelsText).",
                nodes: nodes
            )
        } else {
            return ValidationResult(
                status: .warning,
                shortBadge: "⚠ \(warnings.count) avvis\(warnings.count == 1 ? "o" : "i") (.drx)",
                detailMessage: "Nodi rilevati: \(labelsText)\n\n• " + warnings.joined(separator: "\n• "),
                nodes: nodes
            )
        }
    }

    private static func extractFirstTag(_ tag: String, in text: String) -> String? {
        guard let startRange = text.range(of: "<\(tag)>"),
              let endRange = text.range(of: "</\(tag)>", range: startRange.upperBound..<text.endIndex) else {
            return nil
        }
        return String(text[startRange.upperBound..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hexToData(_ hex: String) -> Data? {
        let clean = hex.filter { !$0.isWhitespace }
        guard clean.count % 2 == 0, !clean.isEmpty else { return nil }
        var data = Data(capacity: clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }

    private static func decompressZstdBody(_ data: Data) -> Data? {
        let magic = Data([0x28, 0xB5, 0x2F, 0xFD])
        guard let magicRange = data.range(of: magic) else { return nil }
        let zstdPayload = data.subdata(in: magicRange.lowerBound..<data.count)

        let fm = FileManager.default
        let candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
        guard let exe = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            return nil
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = ["-d", "-c"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            inPipe.fileHandleForWriting.write(zstdPayload)
            try? inPipe.fileHandleForWriting.close()
            let output = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return proc.terminationStatus == 0 && !output.isEmpty ? output : nil
        } catch {
            return nil
        }
    }

    /// Scans Resolve's protobuf node messages inside decompressed Body[0] (`\x08 <kind> \x10 <nodeIndex> ... \x32 <len> <label>`).
    private static func parseNodeSummaries(from data: Data) -> [NodeSummary] {
        var found: [NodeSummary] = []
        let bytes = [UInt8](data)
        let n = bytes.count
        var i = 0

        while i + 12 < n {
            // Detect node message prefix: field 1 (0x08), varint (1..64), field 2 (0x10), node index (1..32)
            if bytes[i] == 0x08, bytes[i + 1] >= 1, bytes[i + 1] <= 64,
               bytes[i + 2] == 0x10, bytes[i + 3] >= 1, bytes[i + 3] <= 32 {
                let nodeIdx = Int(bytes[i + 3])
                // Search within next 24 bytes for field 6 (0x32) label string
                let limit = min(n - 2, i + 24)
                var label: String?
                var labelEnd = i + 4
                var j = i + 4
                while j < limit {
                    if bytes[j] == 0x32 {
                        let len = Int(bytes[j + 1])
                        if len > 0 && len < 64 && j + 2 + len <= n {
                            let slice = Data(bytes[(j + 2)..<(j + 2 + len)])
                            if slice.allSatisfy({ $0 >= 32 && $0 < 127 }),
                               let str = String(data: slice, encoding: .utf8) {
                                label = str
                                labelEnd = j + 2 + len
                                break
                            }
                        }
                    }
                    j += 1
                }
                if let lbl = label, !found.contains(where: { $0.index == nodeIdx }) {
                    // Heuristic: check for Primaries baked wheel floats inside the first ~140 bytes after label
                    let scanEnd = min(n - 5, labelEnd + 130)
                    var hasBaked = false
                    var k = labelEnd
                    while k < scanEnd {
                        // Tool group entry `0x0d` fixed32 float != 0.0 and != 1.0 (e.g. EXP Offset or SAT Slope != 1.0)
                        if bytes[k] == 0x0d && k + 5 <= n {
                            var f: Float = 0
                            memcpy(&f, Array(bytes[(k + 1)..<(k + 5)]), 4)
                            if f.isFinite && abs(f) > 0.002 && abs(f - 1.0) > 0.002 && abs(f - 3.125) > 0.01 && f < 100.0 && f > -100.0 {
                                hasBaked = true
                                break
                            }
                        }
                        k += 1
                    }
                    found.append(NodeSummary(index: nodeIdx, label: lbl, hasBakedFloats: hasBaked))
                    i = labelEnd
                    continue
                }
            }
            i += 1
        }
        return found.sorted { $0.index < $1.index }
    }
}
