import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Analizzatore locale ultra-rapido del primo frame di una clip per auto-raddrizzamento:
/// stima in modo morbido e prudente:
/// - `rotationDegrees`: inclinazione media di pareti verticali / orizzonte (clamp ±10°).
/// - `perspectivePitch`: convergenza verticale (sx vs dx) per raddrizzare linee cadenti (clamp ±10°).
/// - `perspectiveYaw`: convergenza orizzontale (alto vs basso) per pareti riprese di sbieco (clamp ±8°).
public enum PerspectiveAutoLevelEngine {
    public struct Suggestion: Sendable {
        public let clipId: UUID
        public let clipName: String
        public let rotationDegrees: Double
        public let perspectivePitch: Double
        public let perspectiveYaw: Double
        public let confidence: Double
        public let edgeCount: Int
    }

    public static func analyzeClip(_ clip: TimelineClip, preferProxy: Bool = true) -> Suggestion? {
        let url: URL
        if preferProxy, clip.mediaItem.hasProxy, let pURL = clip.mediaItem.proxyURL,
           FileManager.default.fileExists(atPath: pURL.path) {
            url = pURL
        } else if FileManager.default.fileExists(atPath: clip.mediaItem.url.path) {
            url = clip.mediaItem.url
        } else {
            return nil
        }

        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 270)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)

        let tStart = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        guard let rawCG = try? gen.copyCGImage(at: CMTime(seconds: tStart + 0.04, preferredTimescale: 600), actualTime: nil) else {
            return nil
        }
        let cg = rotateIfNeeded(rawCG, orientation: clip.orientation) ?? rawCG
        let w = cg.width
        let h = cg.height
        guard w >= 48 && h >= 48 else { return nil }

        // Grayscale luminance buffer (origin top-left)
        var gray = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Sobel gradient magnitudes & angles for strong structural lines
        var leftVertAngles: [(angle: Double, weight: Double)] = []
        var rightVertAngles: [(angle: Double, weight: Double)] = []
        var topHorizAngles: [(angle: Double, weight: Double)] = []
        var bottomHorizAngles: [(angle: Double, weight: Double)] = []

        let marginX = max(4, w / 24)
        let marginY = max(4, h / 24)
        let magThreshold = 42.0 // Strong edges only (walls, pillars, doors, windows, frames)

        for y in marginY..<(h - marginY) {
            let rowPrev = (y - 1) * w
            let rowCurr = y * w
            let rowNext = (y + 1) * w
            let ny = Double(y) / Double(h)

            for x in marginX..<(w - marginX) {
                let p00 = Double(gray[rowPrev + x - 1])
                let p01 = Double(gray[rowPrev + x])
                let p02 = Double(gray[rowPrev + x + 1])
                let p10 = Double(gray[rowCurr + x - 1])
                let p12 = Double(gray[rowCurr + x + 1])
                let p20 = Double(gray[rowNext + x - 1])
                let p21 = Double(gray[rowNext + x])
                let p22 = Double(gray[rowNext + x + 1])

                let gx = -p00 + p02 - 2.0 * p10 + 2.0 * p12 - p20 + p22
                let gy = -p00 - 2.0 * p01 - p02 + p20 + 2.0 * p21 + p22
                let mag = hypot(gx, gy)
                guard mag >= magThreshold else { continue }

                let nx = Double(x) / Double(w)
                // Edge tangent angle (perpendicular to gradient)
                let gradDeg = atan2(gy, gx) * 180.0 / .pi

                // Near-vertical edge: gradient is near horizontal (0° or ±180°)
                let devFromVert: Double
                if abs(gradDeg) <= 18.0 {
                    devFromVert = gradDeg
                } else if gradDeg >= 162.0 {
                    devFromVert = gradDeg - 180.0
                } else if gradDeg <= -162.0 {
                    devFromVert = gradDeg + 180.0
                } else {
                    devFromVert = 999.0
                }
                if abs(devFromVert) <= 14.0 {
                    if nx < 0.42 {
                        leftVertAngles.append((devFromVert, mag))
                    } else if nx > 0.58 {
                        rightVertAngles.append((devFromVert, mag))
                    }
                    continue
                }

                // Near-horizontal edge: gradient is near vertical (±90°)
                let devFromHoriz: Double
                if gradDeg >= 72.0 && gradDeg <= 108.0 {
                    devFromHoriz = gradDeg - 90.0
                } else if gradDeg <= -72.0 && gradDeg >= -108.0 {
                    devFromHoriz = gradDeg + 90.0
                } else {
                    devFromHoriz = 999.0
                }
                if abs(devFromHoriz) <= 14.0 {
                    if ny < 0.42 {
                        topHorizAngles.append((devFromHoriz, mag))
                    } else if ny > 0.58 {
                        bottomHorizAngles.append((devFromHoriz, mag))
                    }
                }
            }
        }

        let totalVert = leftVertAngles.count + rightVertAngles.count
        let totalHoriz = topHorizAngles.count + bottomHorizAngles.count
        let totalEdges = totalVert + totalHoriz
        guard totalEdges >= 140 else {
            return Suggestion(
                clipId: clip.id,
                clipName: clip.mediaItem.name,
                rotationDegrees: 0.0,
                perspectivePitch: 0.0,
                perspectiveYaw: 0.0,
                confidence: 0.0,
                edgeCount: totalEdges
            )
        }

        // Robust weighted median angle (ignores diagonals/people/trees clutter!)
        let medL = weightedMedian(leftVertAngles)
        let medR = weightedMedian(rightVertAngles)
        let medT = weightedMedian(topHorizAngles)
        let medB = weightedMedian(bottomHorizAngles)

        // Roll: average tilt of both vertical sides (if present) and horizontal sides (if present)
        var rollEstimates: [(val: Double, w: Double)] = []
        if let l = medL, let r = medR, leftVertAngles.count >= 40, rightVertAngles.count >= 40 {
            rollEstimates.append(((l + r) * 0.5, 1.4))
        } else if let l = medL, leftVertAngles.count >= 60 {
            rollEstimates.append((l, 0.7))
        } else if let r = medR, rightVertAngles.count >= 60 {
            rollEstimates.append((r, 0.7))
        }
        if let t = medT, let b = medB, topHorizAngles.count >= 40, bottomHorizAngles.count >= 40 {
            rollEstimates.append(((t + b) * 0.5, 1.1))
        }

        let rawRoll: Double
        if !rollEstimates.isEmpty {
            let wSum = rollEstimates.reduce(0.0) { $0 + $1.w }
            rawRoll = rollEstimates.reduce(0.0) { $0 + $1.val * $1.w } / wSum
        } else {
            rawRoll = 0.0
        }

        // Pitch (vertical keystone): difference between left vertical lean and right vertical lean
        var rawPitch = 0.0
        if let l = medL, let r = medR, leftVertAngles.count >= 60, rightVertAngles.count >= 60 {
            let convergence = l - r // positive when walls lean inward toward the top
            rawPitch = convergence * 1.15
        }

        // Yaw (horizontal keystone): difference between top horizontal lean and bottom horizontal lean
        var rawYaw = 0.0
        if let t = medT, let b = medB, topHorizAngles.count >= 60, bottomHorizAngles.count >= 60 {
            let convergence = t - b
            rawYaw = convergence * 0.90
        }

        // Gentle organic damping + deadzone so already-good shots are left alone!
        let conf = max(0.0, min(1.0, Double(totalEdges) / 1800.0))
        let damp = 0.72 * max(0.35, conf)

        let finalRoll = abs(rawRoll) > 0.35 ? max(-10.0, min(10.0, -rawRoll * damp)) : 0.0
        let finalPitch = abs(rawPitch) > 0.80 ? max(-10.0, min(10.0, rawPitch * damp)) : 0.0
        let finalYaw = abs(rawYaw) > 0.90 ? max(-8.0, min(8.0, rawYaw * damp)) : 0.0

        return Suggestion(
            clipId: clip.id,
            clipName: clip.mediaItem.name,
            rotationDegrees: finalRoll,
            perspectivePitch: finalPitch,
            perspectiveYaw: finalYaw,
            confidence: conf,
            edgeCount: totalEdges
        )
    }

    public static func analyzeBatch(
        clips: [TimelineClip],
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> [Suggestion] {
        var out: [Suggestion] = []
        for (idx, clip) in clips.enumerated() {
            if Task.isCancelled { break }
            progress?(idx + 1, clips.count, clip.mediaItem.name)
            if let s = analyzeClip(clip) {
                out.append(s)
            }
        }
        return out
    }

    private static func weightedMedian(_ samples: [(angle: Double, weight: Double)]) -> Double? {
        guard samples.count >= 20 else { return nil }
        let sorted = samples.sorted { $0.angle < $1.angle }
        let totalW = sorted.reduce(0.0) { $0 + $1.weight }
        guard totalW > 0 else { return nil }
        var acc = 0.0
        for s in sorted {
            acc += s.weight
            if acc >= totalW * 0.5 {
                return s.angle
            }
        }
        return sorted.last?.angle
    }

    private static func rotateIfNeeded(_ cg: CGImage, orientation: ClipOrientation) -> CGImage? {
        guard orientation != .normal else { return cg }
        let ci = CIImage(cgImage: cg)
        let exif: CGImagePropertyOrientation
        switch orientation {
        case .normal: return cg
        case .rotate90: exif = .right
        case .rotate180: exif = .down
        case .rotate270: exif = .left
        }
        let rotated = ci.oriented(exif)
        return LUTEngine.unColorManagedCIContext.createCGImage(rotated, from: rotated.extent)
    }
}
