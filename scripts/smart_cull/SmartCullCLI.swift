import Accelerate
import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import Vision

// MARK: - Telemetry & Data Models

func currentPeakRssMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    if kr == KERN_SUCCESS {
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    return Double(ru.ru_maxrss) / (1024.0 * 1024.0)
}

func maxRssMB() -> Double {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    return Double(ru.ru_maxrss) / (1024.0 * 1024.0)
}

func clamp01(_ x: Double) -> Double {
    max(0.0, min(1.0, x))
}

func percentile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return 0.0 }
    let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
    return sorted[idx]
}

// MARK: - GPU 3D LUT Processor (Panasonic V-Log -> Rec.709)

final class LUT3DProcessor {
    private let ciContext: CIContext
    private let cubeFilter: CIFilter?
    let dimension: Int

    init(cubeURL: URL) throws {
        let device = MTLCreateSystemDefaultDevice()
        if let dev = device {
            self.ciContext = CIContext(mtlDevice: dev, options: [.workingColorSpace: NSNull(), .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        } else {
            self.ciContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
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
        self.dimension = dim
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

// MARK: - Low-Level DSP (Exposure, Spatial Sharpness Grid, Motion & Jerk)

struct LumaGrid {
    static let w = 96
    static let h = 64
    let pixels: [Float] // w*h in 0..1
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let sharpGrid: [Double] // 8x6 = 48 cells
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

    // 8x6 spatial Laplacian variance map (measures true sharpness per region)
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
    for i in 0..<(cols * rows) {
        if cellCounts[i] > 0 {
            sharpGrid[i] /= Double(cellCounts[i])
        }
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

/// Fast coarse 2D block-matching shift (dx, dy) between consecutive 2 fps luma grids.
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

    // Coarse step 2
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

    // Refine ±1 around coarse winner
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
    // Vision boundingBox uses bottom-left normalized origin; our LumaGrid uses top-left origin.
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
    // Upper-median rewards crisp subject edges even if part of the bounding box includes bokeh
    return vals[min(vals.count - 1, Int(Double(vals.count - 1) * 0.70))]
}

// MARK: - Scene Category Mapping (Italian Event Taxonomy)

func classifyEventCategory(labels: [(id: String, conf: Float)]) -> (category: String, hasPeople: Bool, topLabel: String) {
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

    // Priority heuristics for inauguration event storytelling
    if sFood >= 0.45 && sFood >= sPeople * 0.65 {
        return ("Food & Brindisi", hasPeople, topLabel)
    }
    if sLogo >= 0.55 && sPeople < 0.60 {
        return ("Insegna/Logo", hasPeople, topLabel)
    }
    if sPeople >= 1.15 || maxFaceTrigger >= 0.55 {
        if labels.contains(where: { $0.id.lowercased().contains("portrait") && $0.conf >= 0.25 }) {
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

// MARK: - Analysis Records

struct FrameSample {
    let timeSeconds: Double
    let meanLuma: Double
    let contrastStd: Double
    let darkClipFrac: Double
    let brightClipFrac: Double
    let globalSharpness: Double
    var subjectSharpness: Double
    let motionSpeed: Double
    let motionJerk: Double
    // Neural Engine fields (evaluated at 1 fps)
    let aesOverall: Double
    let isUtility: Bool
    let category: String
    let topLabel: String
    let faceCount: Int
    let bestFaceQuality: Double
    let faceSharpness: Double
    let hasPeople: Bool
    let featurePrint: FeaturePrintObservation?
    // Final normalized scores
    var aesNorm: Double = 0.0
    var sharpNorm: Double = 0.0
    var stabilityNorm: Double = 0.0
    var exposureNorm: Double = 0.0
    var faceComponent: Double = 0.0
    var rawFrameScore: Double = 0.0
    var smoothScore: Double = 0.0
}

struct ClipAnalysis {
    let fileName: String
    let url: URL
    let durationSeconds: Double
    let width: Int
    let height: Int
    let fps: Double
    var frames: [FrameSample]
    let failed: Bool
}

struct SubClipCandidate: Codable {
    let id: String
    let fileName: String
    let filePath: String
    let clipDurationSeconds: Double
    let width: Int
    let height: Int
    let fps: Double
    let sourceIn: Double
    let sourceOut: Double
    let duration: Double
    let peakTimeSeconds: Double
    let category: String
    let topLabel: String
    let meanScore: Double
    let peakScore: Double
    let aesNorm: Double
    let sharpNorm: Double
    let stabilityNorm: Double
    let exposureNorm: Double
    let faceCount: Int
    let bestFaceQuality: Double
    let utilityFlag: Bool
    let headTrimSec: Double
    let tailTrimSec: Double
    var priority: Int? = nil          // 1, 2, 3 for selected
    var status: String = "candidate"  // "P1", "P2", "P3", "duplicate", "rejected_low_score"
    var isDuplicateOf: String? = nil
    var duplicateDistance: Double? = nil
    var rejectReason: String? = nil
}

struct DuplicatePairRecord: Codable {
    let winnerId: String
    let winnerFile: String
    let winnerPeakTime: Double
    let winnerScore: Double
    let dupId: String
    let dupFile: String
    let dupPeakTime: Double
    let dupScore: Double
    let distance: Double
    let category: String
}

struct RejectedClipRecord: Codable {
    let fileName: String
    let filePath: String
    let durationSeconds: Double
    let peakTimeSeconds: Double
    let bestScore: Double
    let aesNorm: Double
    let sharpNorm: Double
    let stabilityNorm: Double
    let exposureNorm: Double
    let isUtility: Bool
    let reason: String
}

struct TelemetrySummary: Codable {
    let totalClips: Int
    let failedClips: Int
    let totalRawDurationSec: Double
    let framesDecoded2fps: Int
    let framesNeural1fps: Int
    let faceChecksRun: Int
    let totalElapsedSec: Double
    let decodeSec: Double
    let lutSec: Double
    let dspSec: Double
    let visionAneSec: Double
    let faceSec: Double
    let clusteringSec: Double
    let contactSheetsSec: Double
    let peakRssMB: Double
    let pairwiseDistP05: Double
    let pairwiseDistP10: Double
    let pairwiseDistP25: Double
    let pairwiseDistP50: Double
    let pairwiseDistP90: Double
    let duplicateThresholdUsed: Double
}

struct VozzaCullSummary: Codable {
    let generatedAt: String
    let inputFolder: String
    let lutPath: String
    let telemetry: TelemetrySummary
    let totalNetDurationSec: Double
    let netPercentOfRaw: Double
    let p1Count: Int
    let p1DurationSec: Double
    let p2Count: Int
    let p2DurationSec: Double
    let p3Count: Int
    let p3DurationSec: Double
    let duplicateCount: Int
    let rejectedClipCount: Int
    let rejectedLowScoreSubClipCount: Int
    let rejectedByReason: [String: Int]
    let selectedByCategory: [String: Int]
    let selected: [SubClipCandidate]
    let duplicatePairs: [DuplicatePairRecord]
    let rejectedClips: [RejectedClipRecord]
    let fcpxmlPath: String
    let contactSheets: [String]
}

// MARK: - Helpers for Formatting & Contact Sheets

func formatSec(_ s: Double) -> String {
    let m = Int(s) / 60
    let rem = s - Double(m * 60)
    return String(format: "%d:%04.1f", m, rem)
}

func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&apos;")
}

func rationalTime(_ seconds: Double, timescale: Int = 50) -> String {
    let frames = max(0, Int((seconds * Double(timescale)).rounded()))
    if frames == 0 { return "0s" }
    return "\(frames)/\(timescale)s"
}

func renderGridSheet(
    title: String,
    subtitle: String,
    cards: [(cgImage: CGImage?, line1: String, line2: String, badgeText: String, badgeColor: NSColor)],
    outputURL: URL,
    cols: Int = 4
) {
    guard !cards.isEmpty else { return }
    let rows = Int(ceil(Double(cards.count) / Double(cols)))
    let thumbW: CGFloat = 288
    let thumbH: CGFloat = 176
    let pad: CGFloat = 9
    let textH: CGFloat = 50
    let cellW = thumbW + pad * 2
    let cellH = thumbH + textH + pad * 2
    let gap: CGFloat = 12
    let outerPad: CGFloat = 18
    let headerH: CGFloat = 58

    let canvasW = outerPad * 2 + CGFloat(cols) * cellW + CGFloat(cols - 1) * gap
    let canvasH = outerPad * 2 + headerH + CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * gap

    let img = NSImage(size: NSSize(width: canvasW, height: canvasH))
    img.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        img.unlockFocus()
        return
    }
    ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

    let headerY = canvasH - outerPad - headerH
    let hTitleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 21, weight: .bold),
        .foregroundColor: NSColor.white
    ]
    let hSubAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
        .foregroundColor: NSColor(calibratedWhite: 0.72, alpha: 1.0)
    ]
    (title as NSString).draw(at: NSPoint(x: outerPad, y: headerY + 28), withAttributes: hTitleAttrs)
    (subtitle as NSString).draw(in: NSRect(x: outerPad, y: headerY + 4, width: canvasW - outerPad * 2, height: 20), withAttributes: hSubAttrs)

    func drawAspectFill(_ cg: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let iw = CGFloat(cg.width)
        let ih = CGFloat(cg.height)
        let scale = max(rect.width / max(1, iw), rect.height / max(1, ih))
        let dw = iw * scale
        let dh = ih * scale
        ctx.draw(cg, in: CGRect(x: rect.midX - dw * 0.5, y: rect.midY - dh * 0.5, width: dw, height: dh))
        ctx.restoreGState()
    }

    let l1Attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
        .foregroundColor: NSColor.white
    ]
    let l2Attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
        .foregroundColor: NSColor(calibratedWhite: 0.76, alpha: 1.0)
    ]
    let bAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
        .foregroundColor: NSColor.black
    ]

    for (idx, card) in cards.enumerated() {
        let c = idx % cols
        let r = idx / cols
        let x = outerPad + CGFloat(c) * (cellW + gap)
        let y = headerY - CGFloat(r + 1) * cellH - CGFloat(r) * gap

        let cardRect = CGRect(x: x, y: y, width: cellW, height: cellH)
        let path = CGPath(roundedRect: cardRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.125, blue: 0.155, alpha: 1.0).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(card.badgeColor.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(path)
        ctx.strokePath()

        let imgRect = CGRect(x: x + pad, y: y + pad + textH, width: thumbW, height: thumbH)
        if let cg = card.cgImage {
            drawAspectFill(cg, in: imgRect)
        } else {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(imgRect)
        }

        // Badge top-left over thumbnail
        let bt = " \(card.badgeText) "
        let bs = (bt as NSString).size(withAttributes: bAttrs)
        let br = CGRect(x: imgRect.minX + 6, y: imgRect.maxY - 21, width: bs.width + 4, height: 15)
        ctx.setFillColor(card.badgeColor.cgColor)
        ctx.addPath(CGPath(roundedRect: br, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.fillPath()
        (bt as NSString).draw(at: NSPoint(x: br.minX + 2, y: br.minY + 1.5), withAttributes: bAttrs)

        // Two metadata lines below
        (card.line1 as NSString).draw(in: NSRect(x: x + pad, y: y + pad + 26, width: thumbW, height: 18), withAttributes: l1Attrs)
        (card.line2 as NSString).draw(in: NSRect(x: x + pad, y: y + pad + 4, width: thumbW, height: 22), withAttributes: l2Attrs)
    }

    img.unlockFocus()
    if let tiff = img.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: outputURL)
    }
}

func renderDuplicatePairsSheet(
    title: String,
    subtitle: String,
    pairs: [(leftCG: CGImage?, rightCG: CGImage?, pair: DuplicatePairRecord)],
    outputURL: URL
) {
    guard !pairs.isEmpty else { return }
    let cols = 2
    let rows = Int(ceil(Double(pairs.count) / Double(cols)))
    let thumbW: CGFloat = 240
    let thumbH: CGFloat = 144
    let pairGap: CGFloat = 6
    let pad: CGFloat = 10
    let textH: CGFloat = 34
    let cellW = thumbW * 2 + pairGap + pad * 2
    let cellH = thumbH + textH + pad * 2
    let gap: CGFloat = 12
    let outerPad: CGFloat = 18
    let headerH: CGFloat = 58
    let canvasW = outerPad * 2 + CGFloat(cols) * cellW + CGFloat(cols - 1) * gap
    let canvasH = outerPad * 2 + headerH + CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * gap

    let img = NSImage(size: NSSize(width: canvasW, height: canvasH))
    img.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        img.unlockFocus()
        return
    }
    ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0).cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

    let headerY = canvasH - outerPad - headerH
    (title as NSString).draw(at: NSPoint(x: outerPad, y: headerY + 28), withAttributes: [.font: NSFont.systemFont(ofSize: 21, weight: .bold), .foregroundColor: NSColor.white])
    (subtitle as NSString).draw(in: NSRect(x: outerPad, y: headerY + 4, width: canvasW - outerPad * 2, height: 20), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.72, alpha: 1.0)])

    func drawFill(_ cg: CGImage, in rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let iw = CGFloat(cg.width)
        let ih = CGFloat(cg.height)
        let scale = max(rect.width / max(1, iw), rect.height / max(1, ih))
        let dw = iw * scale
        let dh = ih * scale
        ctx.draw(cg, in: CGRect(x: rect.midX - dw * 0.5, y: rect.midY - dh * 0.5, width: dw, height: dh))
        ctx.restoreGState()
    }

    let bAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold), .foregroundColor: NSColor.black]
    let mAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.85, alpha: 1.0)]

    for (idx, item) in pairs.enumerated() {
        let c = idx % cols
        let r = idx / cols
        let x = outerPad + CGFloat(c) * (cellW + gap)
        let y = headerY - CGFloat(r + 1) * cellH - CGFloat(r) * gap
        let path = CGPath(roundedRect: CGRect(x: x, y: y, width: cellW, height: cellH), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.125, blue: 0.155, alpha: 1.0).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.25, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.0); ctx.addPath(path); ctx.strokePath()

        let imgY = y + pad + textH
        let leftRect = CGRect(x: x + pad, y: imgY, width: thumbW, height: thumbH)
        let rightRect = CGRect(x: x + pad + thumbW + pairGap, y: imgY, width: thumbW, height: thumbH)
        if let cg = item.leftCG { drawFill(cg, in: leftRect) }
        if let cg = item.rightCG { drawFill(cg, in: rightRect) }

        let green = NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.45, alpha: 1.0)
        let orange = NSColor(calibratedRed: 0.96, green: 0.62, blue: 0.18, alpha: 1.0)
        ctx.setStrokeColor(green.cgColor); ctx.setLineWidth(2.0); ctx.stroke(leftRect)
        ctx.setStrokeColor(orange.cgColor); ctx.setLineWidth(2.0); ctx.stroke(rightRect)

        let t1 = " TENUTA (\(String(format: "%.2f", item.pair.winnerScore))) "
        let s1 = (t1 as NSString).size(withAttributes: bAttrs)
        ctx.setFillColor(green.cgColor)
        ctx.fill(CGRect(x: leftRect.minX + 5, y: leftRect.maxY - 19, width: s1.width + 4, height: 14))
        (t1 as NSString).draw(at: NSPoint(x: leftRect.minX + 7, y: leftRect.maxY - 18), withAttributes: bAttrs)

        let t2 = " DOPPIONE (\(String(format: "%.2f", item.pair.dupScore))) "
        let s2 = (t2 as NSString).size(withAttributes: bAttrs)
        ctx.setFillColor(orange.cgColor)
        ctx.fill(CGRect(x: rightRect.minX + 5, y: rightRect.maxY - 19, width: s2.width + 4, height: 14))
        (t2 as NSString).draw(at: NSPoint(x: rightRect.minX + 7, y: rightRect.maxY - 18), withAttributes: bAttrs)

        let wShort = item.pair.winnerFile.split(separator: " - ").last.map(String.init) ?? item.pair.winnerFile
        let dShort = item.pair.dupFile.split(separator: " - ").last.map(String.init) ?? item.pair.dupFile
        let meta = String(format: "%@ @%.1fs  vs  %@ @%.1fs   | dist=%.3f | %@",
                          wShort, item.pair.winnerPeakTime, dShort, item.pair.dupPeakTime, item.pair.distance, item.pair.category)
        (meta as NSString).draw(in: NSRect(x: x + pad, y: y + pad + 8, width: cellW - pad * 2, height: 20), withAttributes: mAttrs)
    }

    img.unlockFocus()
    if let tiff = img.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff),
       let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: outputURL)
    }
}

func renderRec709Thumb(url: URL, atSeconds: Double, lut: LUT3DProcessor, maxSize: CGSize = CGSize(width: 480, height: 320)) -> CGImage? {
    let asset = AVURLAsset(url: url)
    let gen = AVAssetImageGenerator(asset: asset)
    gen.appliesPreferredTrackTransform = true
    gen.maximumSize = maxSize
    gen.requestedTimeToleranceBefore = CMTime(seconds: 0.12, preferredTimescale: 600)
    gen.requestedTimeToleranceAfter = CMTime(seconds: 0.12, preferredTimescale: 600)
    let t = CMTime(seconds: max(0.0, atSeconds), preferredTimescale: 600)
    guard let raw = try? gen.copyCGImage(at: t, actualTime: nil) else { return nil }
    return lut.apply(to: raw)
}

// MARK: - FCPXML Export (Vision & Resolve Compatible)

func writeFCPXML(
    selected: [SubClipCandidate],
    outputURL: URL,
    eventName: String = "Vozza AI Selezione"
) throws {
    // Group unique formats and assets
    var formatIdByKey: [String: String] = [:]
    var formatDefs: [(id: String, w: Int, h: Int, fps: Double)] = []
    var assetIdByPath: [String: String] = [:]
    var assetDefs: [(id: String, name: String, path: String, dur: Double, fmtId: String)] = []

    for clip in selected {
        let fpsRound = Int(clip.fps.rounded())
        let fKey = "\(clip.width)x\(clip.height)_\(fpsRound)"
        let fmtId: String
        if let existing = formatIdByKey[fKey] {
            fmtId = existing
        } else {
            fmtId = "r\(formatDefs.count + 1)"
            formatIdByKey[fKey] = fmtId
            formatDefs.append((fmtId, clip.width, clip.height, clip.fps))
        }
        if assetIdByPath[clip.filePath] == nil {
            let aId = "r\(formatDefs.count + assetDefs.count + 10)"
            assetIdByPath[clip.filePath] = aId
            assetDefs.append((aId, clip.fileName, clip.filePath, clip.clipDurationSeconds, fmtId))
        }
    }

    let seqFmtId = formatDefs.first?.id ?? "r1"
    let totalDur = selected.reduce(0.0) { $0 + $1.duration }

    var lines: [String] = []
    lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
    lines.append("<!DOCTYPE fcpxml>")
    lines.append("<fcpxml version=\"1.10\">")
    lines.append("  <resources>")
    for f in formatDefs {
        let fd = Int(f.fps.rounded()) == 50 ? "1/50s" : "1/25s"
        lines.append("    <format id=\"\(f.id)\" name=\"FFVideoFormat\(f.w)x\(f.h)p\(Int(f.fps.rounded()))\" frameDuration=\"\(fd)\" width=\"\(f.w)\" height=\"\(f.h)\"/>")
    }
    for a in assetDefs {
        let fileURL = URL(fileURLWithPath: a.path).absoluteString
        let cleanName = xmlEscape(URL(fileURLWithPath: a.name).deletingPathExtension().lastPathComponent)
        let durStr = rationalTime(a.dur, timescale: 50)
        lines.append("    <asset id=\"\(a.id)\" name=\"\(cleanName)\" start=\"0s\" duration=\"\(durStr)\" hasVideo=\"1\" hasAudio=\"1\" format=\"\(a.fmtId)\" audioSources=\"1\" audioChannels=\"2\">")
        lines.append("      <media-rep kind=\"original-media\" src=\"\(xmlEscape(fileURL))\"/>")
        lines.append("    </asset>")
    }
    lines.append("  </resources>")
    lines.append("  <library>")
    lines.append("    <event name=\"\(xmlEscape(eventName))\">")
    lines.append("      <project name=\"\(xmlEscape(eventName))\">")
    lines.append("        <sequence format=\"\(seqFmtId)\" duration=\"\(rationalTime(totalDur, timescale: 50))\" tcStart=\"0s\" tcFormat=\"NDF\" audioLayout=\"stereo\" audioRate=\"48k\">")
    lines.append("          <spine>")

    var cursor = 0.0
    for clip in selected {
        guard let aId = assetIdByPath[clip.filePath] else { continue }
        let cleanName = xmlEscape(URL(fileURLWithPath: clip.fileName).deletingPathExtension().lastPathComponent)
        let offStr = rationalTime(cursor, timescale: 50)
        let startStr = rationalTime(clip.sourceIn, timescale: 50)
        let durStr = rationalTime(clip.duration, timescale: 50)
        let peakStr = rationalTime(clip.peakTimeSeconds, timescale: 50)
        let pTag = clip.priority.map { "Vision-P\($0)" } ?? "Vision-P2"
        let scoreStr = String(format: "%.2f", clip.peakScore)
        let markerVal = xmlEscape("AI Peak \(scoreStr) • \(clip.category)")

        lines.append("            <asset-clip ref=\"\(aId)\" offset=\"\(offStr)\" name=\"\(cleanName)\" start=\"\(startStr)\" duration=\"\(durStr)\" format=\"\(seqFmtId)\" tcFormat=\"NDF\" audioRole=\"dialogue\">")
        lines.append("              <marker start=\"\(peakStr)\" duration=\"1/25s\" value=\"\(markerVal)\"/>")
        lines.append("              <keyword start=\"\(startStr)\" duration=\"\(durStr)\" value=\"\(xmlEscape(pTag))\"/>")
        lines.append("              <keyword start=\"\(startStr)\" duration=\"\(durStr)\" value=\"\(xmlEscape("AI-" + clip.category))\"/>")
        lines.append("            </asset-clip>")
        cursor += clip.duration
    }

    lines.append("          </spine>")
    lines.append("        </sequence>")
    lines.append("      </project>")
    lines.append("    </event>")
    lines.append("  </library>")
    lines.append("</fcpxml>")

    try lines.joined(separator: "\n").write(to: outputURL, atomically: true, encoding: .utf8)
}

// MARK: - Main Smart Culling Pipeline

@main
struct SmartCullCLI {
    static func main() async {
        let tStart = Date()
        let args = CommandLine.arguments
        var inputPath = ""
        var lutPath = ""
        var outPath = ""
        var contactsPath = ""

        var i = 1
        while i < args.count {
            switch args[i] {
            case "--input": if i + 1 < args.count { inputPath = args[i + 1]; i += 1 }
            case "--lut": if i + 1 < args.count { lutPath = args[i + 1]; i += 1 }
            case "--out": if i + 1 < args.count { outPath = args[i + 1]; i += 1 }
            case "--contacts": if i + 1 < args.count { contactsPath = args[i + 1]; i += 1 }
            default: break
            }
            i += 1
        }
        guard !inputPath.isEmpty, !lutPath.isEmpty, !outPath.isEmpty else {
            fputs("Usage: SmartCullCLI --input <dir> --lut <.cube> --out <outDir> --contacts <contactsDir>\n", stderr)
            exit(1)
        }

        let fm = FileManager.default
        let inputDir = URL(fileURLWithPath: inputPath)
        let outDir = URL(fileURLWithPath: outPath)
        let contactsDir = URL(fileURLWithPath: contactsPath.isEmpty ? outPath : contactsPath)
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: contactsDir, withIntermediateDirectories: true)

        let videoExts: Set<String> = ["mp4", "mov", "m4v", "mxf"]
        let clipURLs: [URL]
        do {
            clipURLs = try fm.contentsOfDirectory(at: inputDir, includingPropertiesForKeys: nil)
                .filter { !$0.lastPathComponent.hasPrefix("._") && videoExts.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            fputs("FATAL listing input: \(error)\n", stderr)
            exit(1)
        }

        print("Loading V-Log -> Rec.709 3D LUT...")
        let lut: LUT3DProcessor
        do {
            lut = try LUT3DProcessor(cubeURL: URL(fileURLWithPath: lutPath))
            print("  LUT loaded: \(lut.dimension)³")
        } catch {
            fputs("FATAL loading LUT: \(error)\n", stderr)
            exit(1)
        }
        fflush(stdout)

        var decodeSec = 0.0
        var lutSec = 0.0
        var dspSec = 0.0
        var visionAneSec = 0.0
        var faceSec = 0.0
        var framesDecoded2fps = 0
        var framesNeural1fps = 0
        var faceChecksRun = 0
        var failedClips = 0
        var totalRawDur = 0.0

        var clipAnalyses: [ClipAnalysis] = []
        clipAnalyses.reserveCapacity(clipURLs.count)

        print("Analyzing \(clipURLs.count) clips from \(inputDir.lastPathComponent)...")
        fflush(stdout)

        for (cIdx, url) in clipURLs.enumerated() {
            let fileName = url.lastPathComponent
            let asset = AVURLAsset(url: url)
            guard let durCM = try? await asset.load(.duration),
                  let vTracks = try? await asset.loadTracks(withMediaType: .video),
                  let vTrack = vTracks.first,
                  let natSize = try? await vTrack.load(.naturalSize),
                  let fpsRaw = try? await vTrack.load(.nominalFrameRate) else {
                failedClips += 1
                fputs("  SKIP (probe failed): \(fileName)\n", stderr)
                continue
            }
            let dur = CMTimeGetSeconds(durCM)
            guard dur.isFinite, dur >= 0.6 else {
                failedClips += 1
                continue
            }
            totalRawDur += dur

            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 320)
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.08, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.08, preferredTimescale: 600)

            var samples: [FrameSample] = []
            var prevGrid: LumaGrid? = nil
            var prevDx = 0.0
            var prevDy = 0.0
            var stepIdx = 0

            let tEnd = max(0.25, dur - 0.15)
            var t = 0.25
            while t <= tEnd {
                var decodedCG: CGImage? = nil
                var t0 = Date()
                autoreleasepool {
                    let cm = CMTime(seconds: t, preferredTimescale: 600)
                    decodedCG = try? gen.copyCGImage(at: cm, actualTime: nil)
                }
                decodeSec += Date().timeIntervalSince(t0)

                if let rawCG = decodedCG {
                    framesDecoded2fps += 1
                    t0 = Date()
                    var rec709CG: CGImage? = nil
                    autoreleasepool {
                        rec709CG = lut.apply(to: rawCG)
                    }
                    lutSec += Date().timeIntervalSince(t0)

                    guard let cg = rec709CG else {
                        t += 0.5
                        stepIdx += 1
                        continue
                    }

                    t0 = Date()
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
                    dspSec += Date().timeIntervalSince(t0)

                    // Run Apple Neural Engine models at 1 fps (every 2nd sample)
                    if stepIdx % 2 == 0 {
                        framesNeural1fps += 1
                        let tv = Date()
                        var aesOverall = 0.0
                        var isUtility = false
                        var subjSharp = grid.globalSharpness
                        var category = "Altro"
                        var topLabel = "unknown"
                        var hasPeople = false
                        var fpObs: FeaturePrintObservation? = nil
                        var faceCount = 0
                        var bestFaceQ = 0.0
                        var faceSharp = grid.globalSharpness

                        if #available(macOS 15.0, *) {
                            if let aes = try? await CalculateImageAestheticsScoresRequest().perform(on: cg) {
                                aesOverall = Double(aes.overallScore)
                                isUtility = aes.isUtility
                            }
                            if let sal = try? await GenerateAttentionBasedSaliencyImageRequest().perform(on: cg),
                               let firstObj = sal.salientObjects.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
                                subjSharp = boxSharpness(grid: grid.sharpGrid, visionRect: firstObj.boundingBox.cgRect)
                            }
                            if let cls = try? await ClassifyImageRequest().perform(on: cg) {
                                let filtered = cls.filter { $0.confidence >= 0.15 }.prefix(14).map { ($0.identifier, $0.confidence) }
                                let mapped = classifyEventCategory(labels: filtered)
                                category = mapped.category
                                hasPeople = mapped.hasPeople
                                topLabel = mapped.topLabel
                            }
                            if let fp = try? await GenerateImageFeaturePrintRequest().perform(on: cg) {
                                fpObs = fp
                            }
                        }
                        visionAneSec += Date().timeIntervalSince(tv)

                        if hasPeople {
                            let tf = Date()
                            faceChecksRun += 1
                            if #available(macOS 15.0, *) {
                                if let faces = try? await DetectFaceCaptureQualityRequest().perform(on: cg), !faces.isEmpty {
                                    faceCount = faces.count
                                    let largest = faces.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) })!
                                    bestFaceQ = Double(faces.compactMap { $0.captureQuality?.score }.max() ?? 0.0)
                                    faceSharp = boxSharpness(grid: grid.sharpGrid, visionRect: largest.boundingBox.cgRect)
                                }
                            }
                            faceSec += Date().timeIntervalSince(tf)
                        }

                        samples.append(FrameSample(
                            timeSeconds: t,
                            meanLuma: grid.meanLuma,
                            contrastStd: grid.contrastStd,
                            darkClipFrac: grid.darkClipFrac,
                            brightClipFrac: grid.brightClipFrac,
                            globalSharpness: grid.globalSharpness,
                            subjectSharpness: subjSharp,
                            motionSpeed: speed,
                            motionJerk: jerk,
                            aesOverall: aesOverall,
                            isUtility: isUtility,
                            category: category,
                            topLabel: topLabel,
                            faceCount: faceCount,
                            bestFaceQuality: bestFaceQ,
                            faceSharpness: faceSharp,
                            hasPeople: hasPeople,
                            featurePrint: fpObs
                        ))
                    }
                }
                t += 0.5
                stepIdx += 1
            }

            clipAnalyses.append(ClipAnalysis(
                fileName: fileName,
                url: url,
                durationSeconds: dur,
                width: Int(natSize.width),
                height: Int(natSize.height),
                fps: Double(fpsRaw > 1 ? fpsRaw : 25.0),
                frames: samples,
                failed: samples.isEmpty
            ))

            if (cIdx + 1) % 15 == 0 || (cIdx + 1) == clipURLs.count {
                print(String(format: "  [%3d/%d] %@ | elapsed=%.1fs | RSS=%.0f MB",
                             cIdx + 1, clipURLs.count, fileName, Date().timeIntervalSince(tStart), currentPeakRssMB()))
                fflush(stdout)
            }
        }

        // 2. Shoot-wide sharpness normalization (10th -> 90th percentile adapts to evening indoor lighting)
        var allSharp: [Double] = []
        for ca in clipAnalyses {
            for f in ca.frames where f.subjectSharpness > 0 {
                allSharp.append(f.subjectSharpness)
            }
        }
        allSharp.sort()
        let sharpP10 = percentile(allSharp, 0.10)
        let sharpP90 = max(sharpP10 + 1e-6, percentile(allSharp, 0.90))
        print(String(format: "Sharpness p10=%.6f p90=%.6f across %d frames", sharpP10, sharpP90, allSharp.count))

        // 3. Score frames & extract smart sub-clips (head/tail trim + long-clip scene split)
        var allSubClips: [SubClipCandidate] = []
        var subClipFPs: [String: FeaturePrintObservation] = [:]
        var rejectedClips: [RejectedClipRecord] = []
        var subIdxCounter = 0

        for cIdx in 0..<clipAnalyses.count {
            var ca = clipAnalyses[cIdx]
            guard !ca.frames.isEmpty else {
                rejectedClips.append(RejectedClipRecord(
                    fileName: ca.fileName, filePath: ca.url.path, durationSeconds: ca.durationSeconds,
                    peakTimeSeconds: 0.0, bestScore: 0.0, aesNorm: 0, sharpNorm: 0, stabilityNorm: 0, exposureNorm: 0,
                    isUtility: false, reason: "Errore decodifica"
                ))
                continue
            }

            // Compute raw frame scores
            for fIdx in 0..<ca.frames.count {
                var f = ca.frames[fIdx]
                let aesN = clamp01((f.aesOverall + 0.45) / 1.15)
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
                // Apple's isUtility flags clean architectural/design/product shots in commercial shoots;
                // only treat it as a technical reject when aesthetics are ALSO genuinely weak or blurry.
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

            // Smooth scores [0.2, 0.6, 0.2]
            for fIdx in 0..<ca.frames.count {
                let sPrev = fIdx > 0 ? ca.frames[fIdx - 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                let sCur = ca.frames[fIdx].rawFrameScore
                let sNext = fIdx + 1 < ca.frames.count ? ca.frames[fIdx + 1].rawFrameScore : ca.frames[fIdx].rawFrameScore
                ca.frames[fIdx].smoothScore = 0.2 * sPrev + 0.6 * sCur + 0.2 * sNext
            }
            clipAnalyses[cIdx] = ca

            // Determine usable gate (avoid killing high-aesthetic commercial/design shots flagged isUtility by Apple Photos)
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

            // Extract contiguous runs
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

            // Split long runs (>16s) at strong FeaturePrint jumps (>0.72) or clear stability dips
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
                    if let fpA = ca.frames[k - 1].featurePrint, let fpB = ca.frames[k].featurePrint,
                       let d = try? fpA.distance(to: fpB) {
                        fpJump = Double(d)
                    }
                    if curDur >= 5.0 && (fpJump >= 0.72 || curDur >= 14.0) {
                        finalRuns.append((segStart, k - 1))
                        segStart = k
                    }
                }
                finalRuns.append((segStart, b))
            }

            var keptForThisClip = 0
            for (a, b) in finalRuns {
                let rawIn = max(0.0, ca.frames[a].timeSeconds - 0.25)
                let rawOut = min(ca.durationSeconds, ca.frames[b].timeSeconds + 0.75)
                let segDur = rawOut - rawIn
                guard segDur >= 1.8 else { continue }

                // Peak frame inside run
                var peakIdx = a
                for k in a...b where ca.frames[k].rawFrameScore > ca.frames[peakIdx].rawFrameScore {
                    peakIdx = k
                }
                let peakFrame = ca.frames[peakIdx]

                // Cap single sub-clip to 10.0s centered around peak for punchy editorial selection
                var srcIn = rawIn
                var srcOut = rawOut
                if segDur > 10.0 {
                    srcIn = max(rawIn, peakFrame.timeSeconds - 4.5)
                    srcOut = min(rawOut, srcIn + 10.0)
                    if srcOut - srcIn < 10.0 {
                        srcIn = max(rawIn, srcOut - 10.0)
                    }
                }

                // Majority category inside run
                var catCounts: [String: Int] = [:]
                var sumS = 0.0, sumA = 0.0, sumSh = 0.0, sumSt = 0.0, sumE = 0.0
                var maxFaces = 0, maxFaceQ = 0.0
                for k in a...b {
                    let f = ca.frames[k]
                    catCounts[f.category, default: 0] += 1
                    sumS += f.rawFrameScore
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
                let cand = SubClipCandidate(
                    id: sid,
                    fileName: ca.fileName,
                    filePath: ca.url.path,
                    clipDurationSeconds: ca.durationSeconds,
                    width: ca.width,
                    height: ca.height,
                    fps: ca.fps,
                    sourceIn: srcIn,
                    sourceOut: srcOut,
                    duration: srcOut - srcIn,
                    peakTimeSeconds: min(max(srcIn + 0.1, peakFrame.timeSeconds), srcOut - 0.1),
                    category: domCat,
                    topLabel: peakFrame.topLabel,
                    meanScore: sumS / cnt,
                    peakScore: peakFrame.rawFrameScore,
                    aesNorm: sumA / cnt,
                    sharpNorm: sumSh / cnt,
                    stabilityNorm: sumSt / cnt,
                    exposureNorm: sumE / cnt,
                    faceCount: maxFaces,
                    bestFaceQuality: maxFaceQ,
                    utilityFlag: false,
                    headTrimSec: srcIn,
                    tailTrimSec: max(0.0, ca.durationSeconds - srcOut)
                )
                allSubClips.append(cand)
                if let fp = peakFrame.featurePrint {
                    subClipFPs[sid] = fp
                }
                keptForThisClip += 1
            }

            if keptForThisClip == 0 {
                // Record exact primary rejection reason using best frame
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
                rejectedClips.append(RejectedClipRecord(
                    fileName: ca.fileName,
                    filePath: ca.url.path,
                    durationSeconds: ca.durationSeconds,
                    peakTimeSeconds: bestF.timeSeconds,
                    bestScore: bestF.rawFrameScore,
                    aesNorm: bestF.aesNorm,
                    sharpNorm: bestF.sharpNorm,
                    stabilityNorm: bestF.stabilityNorm,
                    exposureNorm: bestF.exposureNorm,
                    isUtility: bestF.isUtility,
                    reason: reason
                ))
            }
        }

        print("Extracted \(allSubClips.count) usable sub-clips (fully rejected clips: \(rejectedClips.count)).")

        // 4. Anti-duplicate greedy complete-link clustering (compares directly against cluster winner — NO chaining!)
        let tc0 = Date()
        let nSub = allSubClips.count
        var pairwiseDists: [Double] = []
        let dupThresholdCrossClip = 0.24
        let dupThresholdSameClip = 0.34
        let dupThreshold = dupThresholdCrossClip

        for a in 0..<nSub {
            guard let fpA = subClipFPs[allSubClips[a].id] else { continue }
            for b in (a + 1)..<nSub {
                guard let fpB = subClipFPs[allSubClips[b].id] else { continue }
                if let d = try? fpA.distance(to: fpB) {
                    pairwiseDists.append(Double(d))
                }
            }
        }
        pairwiseDists.sort()
        let p05 = percentile(pairwiseDists, 0.05)
        let p10 = percentile(pairwiseDists, 0.10)
        let p25 = percentile(pairwiseDists, 0.25)
        let p50 = percentile(pairwiseDists, 0.50)
        let p90 = percentile(pairwiseDists, 0.90)
        print(String(format: "FeaturePrint pairwise distances: p05=%.3f p10=%.3f p25=%.3f p50=%.3f p90=%.3f (sameClip<%.2f crossClip<%.2f)",
                     p05, p10, p25, p50, p90, dupThresholdSameClip, dupThresholdCrossClip))

        let scoreSortedIndices = (0..<nSub).sorted {
            let sa = 0.55 * allSubClips[$0].meanScore + 0.45 * allSubClips[$0].peakScore
            let sb = 0.55 * allSubClips[$1].meanScore + 0.45 * allSubClips[$1].peakScore
            return sa > sb
        }

        var uniqueIndices: [Int] = []
        var duplicatePairs: [DuplicatePairRecord] = []
        for idx in scoreSortedIndices {
            let cand = allSubClips[idx]
            guard let fpCand = subClipFPs[cand.id] else {
                uniqueIndices.append(idx)
                continue
            }
            var matchedWinner: Int? = nil
            var matchedDist: Double = 1.0
            for wIdx in uniqueIndices {
                let winner = allSubClips[wIdx]
                guard let fpW = subClipFPs[winner.id] else { continue }
                guard let rawD = try? fpW.distance(to: fpCand) else { continue }
                let dVal = Double(rawD)
                let thresh = (winner.fileName == cand.fileName) ? dupThresholdSameClip : dupThresholdCrossClip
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
                duplicatePairs.append(DuplicatePairRecord(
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
        let clusteringSec = Date().timeIntervalSince(tc0)

        // 5. Balanced Net Selection (~28% target, clamped cleanly within ~20-35% of raw footage)
        let targetNetSec = totalRawDur * 0.28
        let rankedUnique = uniqueIndices.sorted {
            let sa = 0.55 * allSubClips[$0].meanScore + 0.45 * allSubClips[$0].peakScore
            let sb = 0.55 * allSubClips[$1].meanScore + 0.45 * allSubClips[$1].peakScore
            return sa > sb
        }

        // Light diversity re-ranking: pick greedily with small penalty per already-chosen item in same category
        var selectedIndices: [Int] = []
        var catPicked: [String: Int] = [:]
        var cumNet = 0.0
        var pool = rankedUnique
        while !pool.isEmpty && cumNet < targetNetSec {
            var bestPos = 0
            var bestEff = -1.0
            for (pos, idx) in pool.enumerated() {
                let c = allSubClips[idx]
                let base = 0.55 * c.meanScore + 0.45 * c.peakScore
                let repCount = catPicked[c.category, default: 0]
                let diversityPenalty = min(0.08, Double(repCount) * 0.004)
                let eff = base - diversityPenalty
                if eff > bestEff {
                    bestEff = eff
                    bestPos = pos
                }
            }
            let chosenIdx = pool.remove(at: bestPos)
            selectedIndices.append(chosenIdx)
            cumNet += allSubClips[chosenIdx].duration
            catPicked[allSubClips[chosenIdx].category, default: 0] += 1
        }
        // Remaining unique items -> rejected_low_score
        for idx in pool {
            allSubClips[idx].status = "rejected_low_score"
            allSubClips[idx].rejectReason = "Fuori soglia 30% (score inferiore)"
        }

        // Assign P1 (top ~28%), P2 (next ~47%), P3 (remaining ~25%)
        let selCount = selectedIndices.count
        let p1End = max(1, Int((Double(selCount) * 0.28).rounded()))
        let p2End = max(p1End, Int((Double(selCount) * 0.75).rounded()))
        var p1Dur = 0.0, p2Dur = 0.0, p3Dur = 0.0
        var p1Cnt = 0, p2Cnt = 0, p3Cnt = 0
        for (rank, idx) in selectedIndices.enumerated() {
            if rank < p1End {
                allSubClips[idx].priority = 1
                allSubClips[idx].status = "P1"
                p1Dur += allSubClips[idx].duration
                p1Cnt += 1
            } else if rank < p2End {
                allSubClips[idx].priority = 2
                allSubClips[idx].status = "P2"
                p2Dur += allSubClips[idx].duration
                p2Cnt += 1
            } else {
                allSubClips[idx].priority = 3
                allSubClips[idx].status = "P3"
                p3Dur += allSubClips[idx].duration
                p3Cnt += 1
            }
        }

        // Sort final selected chronologically for FCPXML timeline
        let finalSelected = selectedIndices.map { allSubClips[$0] }.sorted {
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.sourceIn < $1.sourceIn
        }

        // Export FCPXML
        let fcpxmlURL = outDir.appendingPathComponent("Vozza_AI_Selezione.fcpxml")
        try? writeFCPXML(selected: finalSelected, outputURL: fcpxmlURL)

        // 6. Render 4 Rec.709 Visual Contact Sheets
        let ts0 = Date()
        var sheetPaths: [String] = []
        let green = NSColor(calibratedRed: 0.16, green: 0.80, blue: 0.45, alpha: 1.0)
        let cyan = NSColor(calibratedRed: 0.20, green: 0.72, blue: 0.96, alpha: 1.0)
        let red = NSColor(calibratedRed: 0.92, green: 0.34, blue: 0.32, alpha: 1.0)
        let orange = NSColor(calibratedRed: 0.96, green: 0.62, blue: 0.18, alpha: 1.0)

        let p1Items = selectedIndices.map { allSubClips[$0] }.filter { $0.priority == 1 }.prefix(16)
        let p1Cards = p1Items.map { c -> (CGImage?, String, String, String, NSColor) in
            let cg = renderRec709Thumb(url: URL(fileURLWithPath: c.filePath), atSeconds: c.peakTimeSeconds, lut: lut)
            let shortName = c.fileName.split(separator: " - ").last.map(String.init) ?? c.fileName
            let l1 = String(format: "%@  %@→%@ (%.1fs)", shortName, formatSec(c.sourceIn), formatSec(c.sourceOut), c.duration)
            let l2 = String(format: "%@  |  A:%.2f Sh:%.2f St:%.2f F:%d", c.category, c.aesNorm, c.sharpNorm, c.stabilityNorm, c.faceCount)
            return (cg, l1, l2, String(format: "P1 HERO • %.2f", c.peakScore), green)
        }
        let p1URL = contactsDir.appendingPathComponent("vozza_cull_1_p1_hero.png")
        renderGridSheet(
            title: "Inaugurazione Vozza — P1 HERO (Migliori Inquadrature AI)",
            subtitle: String(format: "P1: %d clip (%.1f min) su %.1f min netti (%.1f%% di %.1f min grezzi)  •  LUT V-Log -> Rec.709 applicata", p1Cnt, p1Dur / 60.0, cumNet / 60.0, cumNet * 100.0 / max(1.0, totalRawDur), totalRawDur / 60.0),
            cards: p1Cards,
            outputURL: p1URL
        )
        sheetPaths.append(p1URL.path)

        let p2Items = selectedIndices.map { allSubClips[$0] }.filter { $0.priority == 2 }.prefix(16)
        let p2Cards = p2Items.map { c -> (CGImage?, String, String, String, NSColor) in
            let cg = renderRec709Thumb(url: URL(fileURLWithPath: c.filePath), atSeconds: c.peakTimeSeconds, lut: lut)
            let shortName = c.fileName.split(separator: " - ").last.map(String.init) ?? c.fileName
            let l1 = String(format: "%@  %@→%@ (%.1fs)", shortName, formatSec(c.sourceIn), formatSec(c.sourceOut), c.duration)
            let l2 = String(format: "%@  |  A:%.2f Sh:%.2f St:%.2f F:%d", c.category, c.aesNorm, c.sharpNorm, c.stabilityNorm, c.faceCount)
            return (cg, l1, l2, String(format: "P2 BUONA • %.2f", c.peakScore), cyan)
        }
        let p2URL = contactsDir.appendingPathComponent("vozza_cull_2_p2_buone.png")
        renderGridSheet(
            title: "Inaugurazione Vozza — P2 BUONE (Copertura & Sviluppo)",
            subtitle: String(format: "P2: %d clip (%.1f min)  •  P3 Riserva: %d clip (%.1f min)  •  Doppioni uniti: %d", p2Cnt, p2Dur / 60.0, p3Cnt, p3Dur / 60.0, duplicatePairs.count),
            cards: p2Cards,
            outputURL: p2URL
        )
        sheetPaths.append(p2URL.path)

        let dupSlice = Array(duplicatePairs.prefix(8))
        if !dupSlice.isEmpty {
            let dupPairsRender = dupSlice.map { dp -> (CGImage?, CGImage?, DuplicatePairRecord) in
                let wPath = allSubClips.first(where: { $0.id == dp.winnerId })?.filePath ?? ""
                let dPath = allSubClips.first(where: { $0.id == dp.dupId })?.filePath ?? ""
                let lcg = renderRec709Thumb(url: URL(fileURLWithPath: wPath), atSeconds: dp.winnerPeakTime, lut: lut)
                let rcg = renderRec709Thumb(url: URL(fileURLWithPath: dPath), atSeconds: dp.dupPeakTime, lut: lut)
                return (lcg, rcg, dp)
            }
            let dupURL = contactsDir.appendingPathComponent("vozza_cull_3_clusters_dedup.png")
            renderDuplicatePairsSheet(
                title: "Inaugurazione Vozza — Cluster Anti-Doppioni (FeaturePrint)",
                subtitle: String(format: "Totale doppioni uniti: %d  •  Soglia distanza FeaturePrint < %.2f  •  Mediana globale tra clip: %.3f", duplicatePairs.count, dupThreshold, p50),
                pairs: dupPairsRender,
                outputURL: dupURL
            )
            sheetPaths.append(dupURL.path)
        }

        // Rejected contact sheet: combine fully rejected clips first, then low-score sub-clips if <16
        var rejCards: [(CGImage?, String, String, String, NSColor)] = []
        for rc in rejectedClips.prefix(16) {
            let cg = renderRec709Thumb(url: URL(fileURLWithPath: rc.filePath), atSeconds: rc.peakTimeSeconds, lut: lut)
            let shortName = rc.fileName.split(separator: " - ").last.map(String.init) ?? rc.fileName
            let l1 = String(format: "%@  @%@ (dur %.1fs)", shortName, formatSec(rc.peakTimeSeconds), rc.durationSeconds)
            let l2 = String(format: "Score:%.2f | A:%.2f Sh:%.2f St:%.2f Ex:%.2f", rc.bestScore, rc.aesNorm, rc.sharpNorm, rc.stabilityNorm, rc.exposureNorm)
            rejCards.append((cg, l1, l2, rc.reason.uppercased(), rc.isUtility ? orange : red))
        }
        if rejCards.count < 16 {
            let lowPool = allSubClips.filter { $0.status == "rejected_low_score" }.sorted { $0.meanScore < $1.meanScore }
            for lc in lowPool.prefix(16 - rejCards.count) {
                let cg = renderRec709Thumb(url: URL(fileURLWithPath: lc.filePath), atSeconds: lc.peakTimeSeconds, lut: lut)
                let shortName = lc.fileName.split(separator: " - ").last.map(String.init) ?? lc.fileName
                let l1 = String(format: "%@  %@→%@ (%.1fs)", shortName, formatSec(lc.sourceIn), formatSec(lc.sourceOut), lc.duration)
                let l2 = String(format: "%@ | Score:%.2f | A:%.2f Sh:%.2f St:%.2f", lc.category, lc.meanScore, lc.aesNorm, lc.sharpNorm, lc.stabilityNorm)
                rejCards.append((cg, l1, l2, "FUORI SOGLIA 30%", red))
            }
        }
        let rejURL = contactsDir.appendingPathComponent("vozza_cull_4_scartate.png")
        renderGridSheet(
            title: "Inaugurazione Vozza — Clip Scartate dall'AI",
            subtitle: String(format: "Clip scartate interamente: %d  •  Sub-clip sotto soglia 30%%: %d", rejectedClips.count, pool.count),
            cards: rejCards,
            outputURL: rejURL
        )
        sheetPaths.append(rejURL.path)

        let contactSheetsSec = Date().timeIntervalSince(ts0)
        let totalElapsed = Date().timeIntervalSince(tStart)

        var rejByReason: [String: Int] = [:]
        for rc in rejectedClips { rejByReason[rc.reason, default: 0] += 1 }
        var selByCat: [String: Int] = [:]
        for sc in finalSelected { selByCat[sc.category, default: 0] += 1 }

        let telemetry = TelemetrySummary(
            totalClips: clipURLs.count,
            failedClips: failedClips,
            totalRawDurationSec: totalRawDur,
            framesDecoded2fps: framesDecoded2fps,
            framesNeural1fps: framesNeural1fps,
            faceChecksRun: faceChecksRun,
            totalElapsedSec: totalElapsed,
            decodeSec: decodeSec,
            lutSec: lutSec,
            dspSec: dspSec,
            visionAneSec: visionAneSec,
            faceSec: faceSec,
            clusteringSec: clusteringSec,
            contactSheetsSec: contactSheetsSec,
            peakRssMB: maxRssMB(),
            pairwiseDistP05: p05,
            pairwiseDistP10: p10,
            pairwiseDistP25: p25,
            pairwiseDistP50: p50,
            pairwiseDistP90: p90,
            duplicateThresholdUsed: dupThreshold
        )

        let summary = VozzaCullSummary(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            inputFolder: inputDir.path,
            lutPath: lutPath,
            telemetry: telemetry,
            totalNetDurationSec: cumNet,
            netPercentOfRaw: totalRawDur > 0 ? cumNet * 100.0 / totalRawDur : 0,
            p1Count: p1Cnt,
            p1DurationSec: p1Dur,
            p2Count: p2Cnt,
            p2DurationSec: p2Dur,
            p3Count: p3Cnt,
            p3DurationSec: p3Dur,
            duplicateCount: duplicatePairs.count,
            rejectedClipCount: rejectedClips.count,
            rejectedLowScoreSubClipCount: pool.count,
            rejectedByReason: rejByReason,
            selectedByCategory: selByCat,
            selected: finalSelected,
            duplicatePairs: duplicatePairs,
            rejectedClips: rejectedClips,
            fcpxmlPath: fcpxmlURL.path,
            contactSheets: sheetPaths
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(summary).write(to: outDir.appendingPathComponent("vozza_cull_summary.json"))

        print(String(format: "\nSMART_CULL_COMPLETE in %.1fs | Peak RSS: %.0f MB", totalElapsed, telemetry.peakRssMB))
        print(String(format: "  Raw: %.1f min (%.0fs) -> Net: %.1f min (%.1f%%) | P1=%d (%.0fs) P2=%d (%.0fs) P3=%d (%.0fs)",
                     totalRawDur / 60.0, totalRawDur, cumNet / 60.0, summary.netPercentOfRaw,
                     p1Cnt, p1Dur, p2Cnt, p2Dur, p3Cnt, p3Dur))
        print("  Duplicates merged: \(duplicatePairs.count) | Fully rejected clips: \(rejectedClips.count) | Low-score sub-clips: \(pool.count)")
        print("  Categories: \(selByCat)")
        print("  Reject reasons: \(rejByReason)")
        print(String(format: "  Timings: decode=%.1fs lut=%.1fs dsp=%.1fs vision=%.1fs face=%.1fs cluster=%.2fs sheets=%.1fs",
                     decodeSec, lutSec, dspSec, visionAneSec, faceSec, clusteringSec, contactSheetsSec))
        print("  FCPXML: \(fcpxmlURL.path)")
    }
}
