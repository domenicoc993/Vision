import Accelerate
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
import Vision

// MARK: - Output Dataset Schema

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

// MARK: - Helpers

func clamp01(_ x: Double) -> Double {
    max(0.0, min(1.0, x))
}

func percentile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return 0.0 }
    let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
    return sorted[idx]
}

func normalizeFileKey(_ name: String) -> String {
    let base = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

func parseFCPXMLTime(_ s: String?) -> Double? {
    guard let raw = s?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    var str = raw
    if str.hasSuffix("s") { str.removeLast() }
    if let slash = str.firstIndex(of: "/") {
        guard let num = Double(str[..<slash]),
              let den = Double(str[str.index(after: slash)...]),
              abs(den) > 1e-12 else { return nil }
        return num / den
    }
    return Double(str)
}

func mergeIntervals(_ intervals: [GTInterval]) -> [GTInterval] {
    guard !intervals.isEmpty else { return [] }
    let sorted = intervals.sorted { $0.inSec < $1.inSec }
    var out: [GTInterval] = [sorted[0]]
    for cur in sorted.dropFirst() {
        let last = out[out.count - 1]
        if cur.inSec <= last.outSec + 0.02 {
            out[out.count - 1] = GTInterval(inSec: last.inSec, outSec: max(last.outSec, cur.outSec))
        } else {
            out.append(cur)
        }
    }
    return out
}

// MARK: - FCPXML Parser (supports DaVinci Resolve <clip><video ref="..."/></clip> & <asset-clip>)

final class FCPXMLGroundTruthParser: NSObject, XMLParserDelegate {
    struct AssetInfo {
        let name: String
        let startSec: Double
        let durationSec: Double
    }

    private var assets: [String: AssetInfo] = [:]
    private var currentAssetId: String? = nil
    private var inSpine = false
    private var spineDepth = 0

    // Active top-level spine clip state
    private var activeClipRef: String? = nil
    private var activeClipName: String? = nil
    private var activeClipStartSec: Double = 0.0
    private var activeClipDurSec: Double = 0.0
    private var activeClipEnabled = true
    private var activeClipDepth = 0

    private var rawIntervalsByKey: [String: [GTInterval]] = [:]
    private var totalParsedSubClips = 0
    private var sampleLogs: [String] = []

    func parse(url: URL) throws -> (intervalsByKey: [String: [GTInterval]], assetCount: Int, subClipCount: Int, samples: [String]) {
        guard let parser = XMLParser(contentsOf: url) else {
            throw NSError(domain: "FCPXMLParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "Impossibile aprire \(url.path)"])
        }
        parser.delegate = self
        guard parser.parse() else {
            let err = parser.parserError?.localizedDescription ?? "errore sconosciuto"
            throw NSError(domain: "FCPXMLParser", code: 2, userInfo: [NSLocalizedDescriptionKey: "Errore parsing FCPXML: \(err)"])
        }
        var merged: [String: [GTInterval]] = [:]
        for (k, v) in rawIntervalsByKey {
            merged[k] = mergeIntervals(v)
        }
        return (merged, assets.count, totalParsedSubClips, sampleLogs)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "asset" {
            if let id = attributeDict["id"] {
                let name = attributeDict["name"] ?? ""
                let startSec = parseFCPXMLTime(attributeDict["start"]) ?? 0.0
                let durSec = parseFCPXMLTime(attributeDict["duration"]) ?? 0.0
                assets[id] = AssetInfo(name: name, startSec: startSec, durationSec: durSec)
                currentAssetId = id
            }
            return
        }
        if elementName == "media-rep", let aid = currentAssetId, let existing = assets[aid] {
            if existing.name.isEmpty, let src = attributeDict["src"], let u = URL(string: src) {
                assets[aid] = AssetInfo(name: u.lastPathComponent, startSec: existing.startSec, durationSec: existing.durationSec)
            }
            return
        }

        if elementName == "spine" {
            inSpine = true
            spineDepth = 0
            return
        }
        guard inSpine else { return }

        if elementName == "clip" || elementName == "asset-clip" {
            spineDepth += 1
            // Only capture top-level spine video clips (ignore lane="-1" connected audio sub-clips)
            if spineDepth == 1 && attributeDict["lane"] == nil {
                activeClipDepth = spineDepth
                activeClipEnabled = (attributeDict["enabled"] ?? "1") != "0"
                activeClipName = attributeDict["name"]
                activeClipRef = attributeDict["ref"]
                activeClipStartSec = parseFCPXMLTime(attributeDict["start"]) ?? 0.0
                activeClipDurSec = parseFCPXMLTime(attributeDict["duration"]) ?? 0.0
            }
            return
        }

        if elementName == "video", activeClipDepth == 1, activeClipRef == nil {
            if let ref = attributeDict["ref"] {
                activeClipRef = ref
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "asset" {
            currentAssetId = nil
            return
        }
        if elementName == "spine" {
            inSpine = false
            spineDepth = 0
            return
        }
        guard inSpine else { return }

        if elementName == "clip" || elementName == "asset-clip" {
            if spineDepth == 1 && activeClipDepth == 1 {
                if activeClipEnabled && activeClipDurSec > 0.01 {
                    let assetInfo = activeClipRef.flatMap { assets[$0] }
                    let resolvedName = (assetInfo?.name.isEmpty == false ? assetInfo!.name : (activeClipName ?? ""))
                    if !resolvedName.isEmpty {
                        let assetStart = assetInfo?.startSec ?? 0.0
                        let relStart = activeClipStartSec - assetStart
                        let sIn = relStart >= -0.05 ? max(0.0, relStart) : max(0.0, activeClipStartSec)
                        let sOut = sIn + activeClipDurSec
                        let key = normalizeFileKey(resolvedName)
                        rawIntervalsByKey[key, default: []].append(GTInterval(inSec: sIn, outSec: sOut))
                        totalParsedSubClips += 1
                        if sampleLogs.count < 6 {
                            sampleLogs.append(String(format: "%@  [%.2fs -> %.2fs] (dur %.2fs, assetStart %.2fs)", resolvedName, sIn, sOut, activeClipDurSec, assetStart))
                        }
                    }
                }
                activeClipRef = nil
                activeClipName = nil
                activeClipDepth = 0
            }
            spineDepth = max(0, spineDepth - 1)
        }
    }
}

// MARK: - GPU 3D LUT Processor

final class LUT3DProcessor {
    private let ciContext: CIContext
    private let cubeFilter: CIFilter?

    init(cubeURL: URL) throws {
        let device = MTLCreateSystemDefaultDevice()
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        if let dev = device {
            self.ciContext = CIContext(mtlDevice: dev, options: [.workingColorSpace: NSNull(), .outputColorSpace: srgb])
        } else {
            self.ciContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: srgb])
        }

        let text = try String(contentsOf: cubeURL, encoding: .utf8)
        var dim = 0
        var values: [Float] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") {
                continue
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2, let d = Int(parts[1]) {
                    dim = d
                    values.reserveCapacity(d * d * d * 4)
                }
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                values.append(r)
                values.append(g)
                values.append(b)
                values.append(1.0)
            }
        }
        guard dim > 0, values.count == dim * dim * dim * 4 else {
            throw NSError(domain: "LUT3DProcessor", code: 1, userInfo: [NSLocalizedDescriptionKey: "LUT invalida: dim=\(dim) floats=\(values.count)"])
        }
        let data = values.withUnsafeBytes { Data($0) }
        guard let filter = CIFilter(name: "CIColorCube") else {
            throw NSError(domain: "LUT3DProcessor", code: 2, userInfo: [NSLocalizedDescriptionKey: "CIColorCube non disponibile"])
        }
        filter.setValue(dim, forKey: "inputCubeDimension")
        filter.setValue(data, forKey: "inputCubeData")
        self.cubeFilter = filter
    }

    func apply(to rawCG: CGImage) -> CGImage {
        guard let filter = cubeFilter else { return rawCG }
        let input = CIImage(cgImage: rawCG, options: [.colorSpace: NSNull()])
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let out = filter.outputImage else { return rawCG }
        return ciContext.createCGImage(out, from: out.extent) ?? rawCG
    }
}

// MARK: - Low-Level DSP (identical to SmartCullEngine.swift)

struct LumaGrid {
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

func computeLumaGrid(from cg: CGImage) -> LumaGrid {
    let w = LumaGrid.w
    let h = LumaGrid.h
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

    return LumaGrid(
        pixels: pixels,
        meanLuma: mean,
        contrastStd: std,
        darkClipFrac: Double(dark) / n,
        brightClipFrac: Double(bright) / n,
        sharpGrid: sharpGrid,
        globalSharpness: gSharp
    )
}

func estimateShift(prev: LumaGrid, curr: LumaGrid) -> (dx: Double, dy: Double) {
    let w = LumaGrid.w
    let h = LumaGrid.h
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

func boxSharpness(grid: [Double], visionRect: CGRect) -> Double {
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
    // 85th percentile — exact match to SmartCullEngine.swift
    return vals[min(vals.count - 1, Int(Double(vals.count - 1) * 0.85))]
}

func makePixelBuffer(from cg: CGImage) -> CVPixelBuffer? {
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

func hasPeopleFromClassifications(_ labels: [(id: String, confidence: Float)]) -> Bool {
    var maxFaceTrigger = 0.0
    for (id, conf) in labels {
        let low = id.lowercased()
        let c = Double(conf)
        if ["people", "adult", "person", "portrait", "crowd", "face", "man", "woman"].contains(where: { low.contains($0) }) {
            maxFaceTrigger = max(maxFaceTrigger, c)
        }
    }
    return maxFaceTrigger >= 0.22
}

// MARK: - Raw Per-Frame & Per-Clip Buffers

struct MotionStep {
    let time: Double
    var dx: Double
    var dy: Double
    var speed: Double
    var jerk: Double
}

struct RawFrameSample {
    let timeSeconds: Double
    let motionStepIndex: Int
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let globalSharpness: Double
    let subjectSharpness: Double
    let aesOverall: Double
    let isUtility: Bool
    let hasPeople: Bool
    let faceCount: Int
    let bestFaceQuality: Double
    let faceSharpness: Double
    let salientArea: Double
    let salientCenterDist: Double
    let salientCx: Double
    let salientCy: Double
    let hasSalientBox: Bool
    // Filled after clip loop
    var motionSpeed: Double = 0.0
    var motionJerk: Double = 0.0
    var speedNext: Double = 0.0
    var jerkNext: Double = 0.0
    var speedLocalMax3: Double = 0.0
    var jerkLocalMax3: Double = 0.0
    var directionChange: Double = 0.0
    var fpDistPrev: Double = 0.0
    var fpDistNext: Double = 0.0
    var salientShift: Double = 0.0
}

struct RawClipSample {
    let shootName: String
    let fileName: String
    let fileKey: String
    let durationSeconds: Double
    let gtIntervals: [GTInterval]
    var frames: [RawFrameSample]
}

// MARK: - Main Entry

struct ShootArg {
    let videoDir: URL
    let fcpxmlURL: URL
    let name: String
}

@main
struct ExtractCullTrainingCLI {
    static func main() async throws {
        var shootArgs: [ShootArg] = []
        var lutPath = "Sources/Vision/Resources/Panasonic_VLog_ACES2_Rec709_65.cube"
        var outDirPath = "scripts/smart_cull/output"

        let args = CommandLine.arguments
        var argIdx = 1
        while argIdx < args.count {
            switch args[argIdx] {
            case "--shoot":
                if argIdx + 1 < args.count {
                    let val = args[argIdx + 1]
                    argIdx += 1
                    if let colon = val.firstIndex(of: ":") {
                        let vDir = String(val[..<colon])
                        let xPath = String(val[val.index(after: colon)...])
                        let vURL = URL(fileURLWithPath: vDir)
                        let xURL = URL(fileURLWithPath: xPath)
                        let sName = vURL.deletingLastPathComponent().lastPathComponent
                        shootArgs.append(ShootArg(videoDir: vURL, fcpxmlURL: xURL, name: sName))
                    } else {
                        fputs("ERRORE: --shoot richiede formato <videoDir>:<fcpxmlPath>\n", stderr)
                        exit(1)
                    }
                }
            case "--lut":
                if argIdx + 1 < args.count {
                    lutPath = args[argIdx + 1]
                    argIdx += 1
                }
            case "--out":
                if argIdx + 1 < args.count {
                    outDirPath = args[argIdx + 1]
                    argIdx += 1
                }
            default:
                break
            }
            argIdx += 1
        }

        guard !shootArgs.isEmpty else {
            fputs("Uso: ExtractCullTrainingCLI --shoot <videoDir>:<fcpxmlPath> [--shoot ...] [--lut <cube>] [--out <dir>]\n", stderr)
            exit(1)
        }

        let tGlobalStart = Date()
        let fm = FileManager.default
        let outDirURL = URL(fileURLWithPath: outDirPath)
        try fm.createDirectory(at: outDirURL, withIntermediateDirectories: true)

        var lutProcessor: LUT3DProcessor? = nil
        let lutURL = URL(fileURLWithPath: lutPath)
        if fm.fileExists(atPath: lutURL.path) {
            lutProcessor = try LUT3DProcessor(cubeURL: lutURL)
            print("LUT 3D caricata: \(lutURL.lastPathComponent)")
        } else {
            print("ATTENZIONE: LUT non trovata in \(lutURL.path), procedo senza LUT.")
        }

        let videoExts: Set<String> = ["mp4", "mov", "m4v"]
        var allFinalClips: [CullTrainingClipRecord] = []
        var totalFramesAll = 0
        var keptFramesAll = 0
        var shootNames: [String] = []

        do {
        for shoot in shootArgs {
            shootNames.append(shoot.name)
            print("\n=== SHOOT: \(shoot.name) ===")
            let gtParser = FCPXMLGroundTruthParser()
            let parsed = try gtParser.parse(url: shoot.fcpxmlURL)
            print("FCPXML: \(parsed.assetCount) assets, \(parsed.subClipCount) sub-clip, \(parsed.intervalsByKey.count) file unici tenuti")
            for s in parsed.samples {
                print("  sample: \(s)")
            }

            guard let contents = try? fm.contentsOfDirectory(at: shoot.videoDir, includingPropertiesForKeys: nil) else {
                throw NSError(domain: "ExtractCull", code: 1, userInfo: [NSLocalizedDescriptionKey: "Impossibile leggere cartella \(shoot.videoDir.path)"])
            }
            let videoURLs = contents
                .filter { videoExts.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            print("Video trovati: \(videoURLs.count)")

            var matchedKeys = Set<String>()
            var outOfRangeCount = 0
            var rawClips: [RawClipSample] = []
            rawClips.reserveCapacity(videoURLs.count)

            for (idx, vURL) in videoURLs.enumerated() {
                let fileName = vURL.lastPathComponent
                let fileKey = normalizeFileKey(fileName)
                let gtIntervals = parsed.intervalsByKey[fileKey] ?? []
                if !gtIntervals.isEmpty { matchedKeys.insert(fileKey) }

                let asset = AVURLAsset(url: vURL)
                let durCM = try await asset.load(.duration)
                let assetDur = max(0.0, CMTimeGetSeconds(durCM))
                guard assetDur >= 0.6 else { continue }

                for iv in gtIntervals {
                    if iv.inSec < -0.1 || iv.outSec > assetDur + 0.25 {
                        outOfRangeCount += 1
                        print("  [OUT-OF-RANGE] \(fileName): [\(String(format: "%.2f", iv.inSec)) -> \(String(format: "%.2f", iv.outSec))] vs dur \(String(format: "%.2f", assetDur))s")
                    }
                }

                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 480, height: 320)
                gen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
                gen.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

                var motionSteps: [MotionStep] = []
                var samples: [RawFrameSample] = []
                var featurePrints: [VNFeaturePrintObservation?] = []
                var prevGrid: LumaGrid? = nil
                var prevDx = 0.0
                var prevDy = 0.0
                var stepIdx = 0

                let tStartSample = min(0.25, assetDur * 0.15)
                let tEndSample = max(tStartSample, assetDur - min(0.15, assetDur * 0.10))
                var t = tStartSample

                while t <= tEndSample {
                    var preparedCG: CGImage? = nil
                    autoreleasepool {
                        let cm = CMTime(seconds: t, preferredTimescale: 600)
                        guard let rawCG = try? gen.copyCGImage(at: cm, actualTime: nil) else { return }
                        if let lp = lutProcessor {
                            preparedCG = lp.apply(to: rawCG)
                        } else {
                            preparedCG = rawCG
                        }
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
                    if let pg = prevGrid {
                        let sh = estimateShift(prev: pg, curr: grid)
                        dx = sh.dx
                        dy = sh.dy
                        speed = hypot(dx, dy)
                        jerk = hypot(dx - prevDx, dy - prevDy)
                        prevDx = dx
                        prevDy = dy
                    }
                    prevGrid = grid
                    let mIdx = motionSteps.count
                    motionSteps.append(MotionStep(time: t, dx: dx, dy: dy, speed: speed, jerk: jerk))

                    if stepIdx % 2 == 0, let pb = makePixelBuffer(from: cg) {
                        var aesOverall = 0.0
                        var isUtility = false
                        var hasSalient = false
                        var salRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                        var classLabels: [(id: String, confidence: Float)] = []
                        var fpObs: VNFeaturePrintObservation? = nil

                        autoreleasepool {
                            let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
                            let salReq = VNGenerateAttentionBasedSaliencyImageRequest()
                            let clsReq = VNClassifyImageRequest()
                            let fpReq = VNGenerateImageFeaturePrintRequest()
                            var reqs: [VNRequest] = [salReq, clsReq, fpReq]
                            var aesReqObj: VNRequest? = nil
                            if #available(macOS 15.0, *) {
                                let aReq = VNCalculateImageAestheticsScoresRequest()
                                aesReqObj = aReq
                                reqs.append(aReq)
                            }
                            try? handler.perform(reqs)

                            if #available(macOS 15.0, *),
                               let aReq = aesReqObj as? VNCalculateImageAestheticsScoresRequest,
                               let obs = aReq.results?.first {
                                aesOverall = Double(obs.overallScore)
                                isUtility = obs.isUtility
                            }
                            if let salObs = salReq.results?.first,
                               let obj = salObs.salientObjects?.first {
                                hasSalient = true
                                salRect = obj.boundingBox
                            }
                            if let clsObs = clsReq.results {
                                classLabels = clsObs.prefix(12).map { ($0.identifier, $0.confidence) }
                            }
                            fpObs = fpReq.results?.first
                        }

                        let hasPeople = hasPeopleFromClassifications(classLabels)
                        let subjSharp = hasSalient ? boxSharpness(grid: grid.sharpGrid, visionRect: salRect) : grid.globalSharpness
                        let salArea = hasSalient ? Double(salRect.width * salRect.height) : 0.50
                        let salCx = hasSalient ? Double(salRect.midX) : 0.50
                        let salCy = hasSalient ? Double(salRect.midY) : 0.50
                        let salCenterDist = hasSalient ? hypot(salCx - 0.5, salCy - 0.5) : 0.0

                        var faceCount = 0
                        var bestFaceQ = 0.0
                        var faceSharp = grid.globalSharpness
                        if hasPeople {
                            autoreleasepool {
                                let fh = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
                                let fReq = VNDetectFaceCaptureQualityRequest()
                                try? fh.perform([fReq])
                                if let fObs = fReq.results, !fObs.isEmpty {
                                    faceCount = fObs.count
                                    bestFaceQ = Double(fObs.compactMap { $0.faceCaptureQuality }.max() ?? 0.0)
                                    if let largest = fObs.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
                                        faceSharp = boxSharpness(grid: grid.sharpGrid, visionRect: largest.boundingBox)
                                    }
                                }
                            }
                        }

                        samples.append(RawFrameSample(
                            timeSeconds: t,
                            motionStepIndex: mIdx,
                            meanLuma: grid.meanLuma,
                            contrastStd: grid.contrastStd,
                            darkClipFrac: grid.darkClipFrac,
                            brightClipFrac: grid.brightClipFrac,
                            globalSharpness: grid.globalSharpness,
                            subjectSharpness: subjSharp,
                            aesOverall: aesOverall,
                            isUtility: isUtility,
                            hasPeople: hasPeople,
                            faceCount: faceCount,
                            bestFaceQuality: bestFaceQ,
                            faceSharpness: faceSharp,
                            salientArea: salArea,
                            salientCenterDist: salCenterDist,
                            salientCx: salCx,
                            salientCy: salCy,
                            hasSalientBox: hasSalient
                        ))
                        featurePrints.append(fpObs)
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
                }

                // Populate temporal motion, direction change, FeaturePrint continuity, and salient shift
                let fCount = samples.count
                for i in 0..<fCount {
                    let mIdx = samples[i].motionStepIndex
                    let curM = motionSteps[mIdx]
                    samples[i].motionSpeed = curM.speed
                    samples[i].motionJerk = curM.jerk

                    // Lookahead 0.5s - 1.0s
                    let next1 = min(motionSteps.count - 1, mIdx + 1)
                    let next2 = min(motionSteps.count - 1, mIdx + 2)
                    samples[i].speedNext = max(motionSteps[next1].speed, motionSteps[next2].speed)
                    samples[i].jerkNext = max(motionSteps[next1].jerk, motionSteps[next2].jerk)

                    // Local ±1s window (steps [mIdx-2 ... mIdx+2])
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

                    if i > 0, let fpA = featurePrints[i - 1], let fpB = featurePrints[i] {
                        var d: Float = 0.0
                        if (try? fpA.computeDistance(&d, to: fpB)) != nil {
                            samples[i].fpDistPrev = Double(d)
                        }
                    }
                    if i + 1 < fCount, let fpA = featurePrints[i], let fpB = featurePrints[i + 1] {
                        var d: Float = 0.0
                        if (try? fpA.computeDistance(&d, to: fpB)) != nil {
                            samples[i].fpDistNext = Double(d)
                        }
                    }
                    if i > 0 && samples[i].hasSalientBox && samples[i - 1].hasSalientBox {
                        samples[i].salientShift = hypot(
                            samples[i].salientCx - samples[i - 1].salientCx,
                            samples[i].salientCy - samples[i - 1].salientCy
                        )
                    }
                }
                // Boundary mirror for fpDistPrev/fpDistNext/salientShift
                if fCount >= 2 {
                    samples[0].fpDistPrev = samples[0].fpDistNext
                    samples[fCount - 1].fpDistNext = samples[fCount - 1].fpDistPrev
                    samples[0].salientShift = samples[1].salientShift
                }
                featurePrints.removeAll()

                rawClips.append(RawClipSample(
                    shootName: shoot.name,
                    fileName: fileName,
                    fileKey: fileKey,
                    durationSeconds: assetDur,
                    gtIntervals: gtIntervals,
                    frames: samples
                ))

                if (idx + 1) % 20 == 0 || idx + 1 == videoURLs.count {
                    let elapsed = Date().timeIntervalSince(tGlobalStart)
                    print(String(format: "  [%3d/%3d] %@ (dur %.1fs, %d frame, %d gt) • %.1fs",
                                 idx + 1, videoURLs.count, fileName, assetDur, samples.count, gtIntervals.count, elapsed))
                }
            }

            print("Match FCPXML -> videoDir: \(matchedKeys.count)/\(parsed.intervalsByKey.count) file tenuti matchati | outOfRange: \(outOfRangeCount)")

            // Shoot-wide sharpness normalization (10th -> 90th percentile)
            var allSubjSharp: [Double] = []
            var allGlobSharp: [Double] = []
            for rc in rawClips {
                for f in rc.frames {
                    if f.subjectSharpness > 0 { allSubjSharp.append(f.subjectSharpness) }
                    if f.globalSharpness > 0 { allGlobSharp.append(f.globalSharpness) }
                }
            }
            allSubjSharp.sort()
            allGlobSharp.sort()
            let sharpP10 = percentile(allSubjSharp, 0.10)
            let sharpP90 = max(sharpP10 + 1e-6, percentile(allSubjSharp, 0.90))
            let globP10 = percentile(allGlobSharp, 0.10)
            let globP90 = max(globP10 + 1e-6, percentile(allGlobSharp, 0.90))
            print(String(format: "Sharpness shoot-wide: subj [%.5f, %.5f] | global [%.5f, %.5f]", sharpP10, sharpP90, globP10, globP90))

            // Build final normalized feature vectors + labels + old heuristic scores
            for rc in rawClips {
                guard !rc.frames.isEmpty else { continue }
                let aesNorms = rc.frames.map { clamp01(($0.aesOverall + 0.45) / 1.15) }
                let sharpNorms = rc.frames.map { clamp01(($0.subjectSharpness - sharpP10) / (sharpP90 - sharpP10)) }
                let sharpGlobNorms = rc.frames.map { clamp01(($0.globalSharpness - globP10) / (globP90 - globP10)) }
                let medAes = SmartCullFrameFeatureVector.computeMedian(aesNorms)
                let medSharp = SmartCullFrameFeatureVector.computeMedian(sharpNorms)

                var oldRawScores = [Double](repeating: 0.0, count: rc.frames.count)
                var oldStabNorms = [Double](repeating: 0.0, count: rc.frames.count)
                var oldExpNorms = [Double](repeating: 0.0, count: rc.frames.count)
                var oldRealUtils = [Bool](repeating: false, count: rc.frames.count)

                for i in 0..<rc.frames.count {
                    let f = rc.frames[i]
                    let aesN = aesNorms[i]
                    let shpN = sharpNorms[i]
                    let stbN = clamp01(1.0 - max(0.0, (f.motionJerk - 2.5) / 8.5) - max(0.0, (f.motionSpeed - 11.0) / 12.0))
                    let expN = SmartCullFrameFeatureVector.computeExposureNorm(
                        meanLuma: f.meanLuma,
                        contrastStd: f.contrastStd,
                        darkClipFrac: f.darkClipFrac,
                        brightClipFrac: f.brightClipFrac
                    )
                    let faceComp: Double
                    if f.faceCount > 0 {
                        let fq = clamp01(f.bestFaceQuality / 0.55)
                        let fShp = clamp01((f.faceSharpness - sharpP10) / (sharpP90 - sharpP10))
                        let baseF = 0.60 * fq + 0.40 * fShp
                        faceComp = f.bestFaceQuality < 0.12 ? baseF * 0.45 : baseF
                    } else {
                        faceComp = 0.55 * aesN + 0.45 * shpN
                    }
                    var sc = 0.34 * aesN + 0.24 * shpN + 0.22 * stbN + 0.10 * expN + 0.10 * faceComp
                    let isRealUtil = f.isUtility && (aesN < 0.42 || shpN < 0.25)
                    if isRealUtil { sc *= 0.45 }
                    oldRawScores[i] = sc
                    oldStabNorms[i] = stbN
                    oldExpNorms[i] = expN
                    oldRealUtils[i] = isRealUtil
                }

                let oldSmooth = SmartCullSegmentDecoder.smoothProbabilities(oldRawScores)
                var oldUsable = (0..<rc.frames.count).map { i in
                    !oldRealUtils[i] && oldSmooth[i] >= 0.34 && oldStabNorms[i] >= 0.20 && oldExpNorms[i] >= 0.24
                }
                if oldUsable.count >= 3 {
                    for i in 1..<(oldUsable.count - 1) {
                        if !oldUsable[i] && oldUsable[i - 1] && oldUsable[i + 1] && !oldRealUtils[i] {
                            oldUsable[i] = true
                        }
                    }
                }

                var frameRecs: [CullTrainingFrameRecord] = []
                frameRecs.reserveCapacity(rc.frames.count)
                for i in 0..<rc.frames.count {
                    let f = rc.frames[i]
                    let aesN = aesNorms[i]
                    let shpN = sharpNorms[i]
                    let shpGN = sharpGlobNorms[i]
                    let expN = oldExpNorms[i]
                    let faceSharpN = f.faceCount > 0 ? clamp01((f.faceSharpness - sharpP10) / (sharpP90 - sharpP10)) : shpN

                    let fv = SmartCullFrameFeatureVector(
                        tFromStart: min(15.0, max(0.0, f.timeSeconds)),
                        tFromEnd: min(15.0, max(0.0, rc.durationSeconds - f.timeSeconds)),
                        relPos: clamp01(f.timeSeconds / max(0.5, rc.durationSeconds)),
                        clipDuration: min(60.0, rc.durationSeconds),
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
                    )

                    let isKept = rc.gtIntervals.contains { iv in
                        f.timeSeconds >= iv.inSec - 0.05 && f.timeSeconds <= iv.outSec + 0.05
                    }
                    totalFramesAll += 1
                    if isKept { keptFramesAll += 1 }

                    frameRecs.append(CullTrainingFrameRecord(
                        timeSeconds: f.timeSeconds,
                        kept: isKept,
                        features: fv.values,
                        oldRawScore: oldRawScores[i],
                        oldSmoothScore: oldSmooth[i],
                        oldUsable: oldUsable[i],
                        isUtility: f.isUtility,
                        aesNorm: aesN,
                        sharpNorm: shpN,
                        stabilityNorm: oldStabNorms[i],
                        exposureNorm: expN,
                        jerkLocalMax3: f.jerkLocalMax3
                    ))
                }

                allFinalClips.append(CullTrainingClipRecord(
                    shootName: rc.shootName,
                    fileName: rc.fileName,
                    fileKey: rc.fileKey,
                    durationSeconds: rc.durationSeconds,
                    gtIntervals: rc.gtIntervals,
                    frames: frameRecs
                ))
            }
        }

        let dataset = CullTrainingDataset(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            featureNames: SmartCullFrameFeatureVector.featureNames,
            shootNames: shootNames,
            totalClips: allFinalClips.count,
            totalFrames: totalFramesAll,
            keptFrames: keptFramesAll,
            clips: allFinalClips
        )

        let jsonURL = outDirURL.appendingPathComponent("cull_training_dataset.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        let jsonData = try enc.encode(dataset)
        try jsonData.write(to: jsonURL, options: .atomic)

        // Write CSV for quick inspection
        let csvURL = outDirURL.appendingPathComponent("cull_training_dataset.csv")
        var csvLines: [String] = []
        csvLines.reserveCapacity(totalFramesAll + 1)
        let header = (["shootName", "fileName", "timeSeconds", "kept"] + SmartCullFrameFeatureVector.featureNames).joined(separator: ",")
        csvLines.append(header)
        for clip in allFinalClips {
            for f in clip.frames {
                let vals = f.features.map { String(format: "%.6f", $0) }
                let row = ([clip.shootName, clip.fileName, String(format: "%.2f", f.timeSeconds), f.kept ? "1" : "0"] + vals).joined(separator: ",")
                csvLines.append(row)
            }
        }
        try csvLines.joined(separator: "\n").write(to: csvURL, atomically: true, encoding: .utf8)

        let keptPct = totalFramesAll > 0 ? Double(keptFramesAll) * 100.0 / Double(totalFramesAll) : 0.0
        let totalElapsed = Date().timeIntervalSince(tGlobalStart)
        print(String(format: "\nCOMPLETATO in %.1fs: %d clip, %d frame (%d kept = %.1f%%)",
                     totalElapsed, allFinalClips.count, totalFramesAll, keptFramesAll, keptPct))
        print("JSON: \(jsonURL.path)")
        print("CSV:  \(csvURL.path)")
    } catch {
        fputs("ERRORE: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
    }
}
