import AVFoundation
import AppleVisionBridge
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Analizzatore locale ultra-rapido del frame visibile (o primo frame) di una clip per auto-raddrizzamento:
/// fonde `VNDetectHorizonRequest` (orizzonte nativo Apple Vision) con linee strutturali Sobel (verticali sx/dx + orizzontali alto/centro/basso):
/// - `rotationDegrees`: inclinazione orizzonte / pareti verticali (clamp ±12°).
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

    public static func analyzeClip(
        _ clip: TimelineClip,
        atSourceTimeSeconds: Double? = nil,
        preferProxy: Bool = true
    ) -> Suggestion? {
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
        let tEnd = max(tStart, CMTimeGetSeconds(clip.sourceOut))
        let sampleSec: Double
        if let requested = atSourceTimeSeconds, requested.isFinite {
            sampleSec = max(tStart, min(max(tStart, tEnd - 0.02), requested))
        } else {
            sampleSec = min(max(tStart, tEnd - 0.02), tStart + 0.04)
        }
        guard let rawCG = try? gen.copyCGImage(at: CMTime(seconds: sampleSec, preferredTimescale: 600), actualTime: nil) else {
            return nil
        }
        let cg = rotateIfNeeded(rawCG, orientation: clip.orientation) ?? rawCG
        let w = cg.width
        let h = cg.height
        guard w >= 48 && h >= 48 else { return nil }

        // 1) Rilevamento orizzonte nativo Apple Vision (VNHorizonObservation)
        var horizonRad: Double = 0.0
        var horizonConf: Float = 0.0
        let hasHorizonRaw = VisionBridgeDetectHorizonAngle(cg, &horizonRad, &horizonConf)
        let visionDeg = hasHorizonRaw ? (horizonRad * 180.0 / .pi) : 0.0
        let hasValidHorizon = hasHorizonRaw && horizonRad.isFinite && horizonConf >= 0.35 && abs(visionDeg) <= 15.0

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
        var centerHorizAngles: [(angle: Double, weight: Double)] = []
        var bottomHorizAngles: [(angle: Double, weight: Double)] = []

        let marginX = max(4, w / 24)
        let marginY = max(4, h / 24)
        let magThreshold = 42.0 // Strong edges only (walls, pillars, doors, windows, horizons)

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
                    if ny >= 0.25 && ny <= 0.75 {
                        centerHorizAngles.append((devFromHoriz, mag))
                    }
                }
            }
        }

        let totalVert = leftVertAngles.count + rightVertAngles.count
        let totalHoriz = topHorizAngles.count + bottomHorizAngles.count
        let totalEdges = totalVert + totalHoriz
        if totalEdges < 140 && !hasValidHorizon {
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
        let medC = weightedMedian(centerHorizAngles)
        let medB = weightedMedian(bottomHorizAngles)

        // Roll: average tilt of both vertical sides (if present) and horizontal bands (including center horizon!)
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
        if let c = medC, centerHorizAngles.count >= 50 {
            rollEstimates.append((c, 1.25))
        }

        let hasSobelRoll = !rollEstimates.isEmpty
        let sobelRollCorrection: Double
        let sobelRollWeight: Double
        if hasSobelRoll {
            let wSum = rollEstimates.reduce(0.0) { $0 + $1.w }
            let rawRoll = rollEstimates.reduce(0.0) { $0 + $1.val * $1.w } / wSum
            sobelRollCorrection = -rawRoll
            sobelRollWeight = wSum
        } else {
            sobelRollCorrection = 0.0
            sobelRollWeight = 0.0
        }

        // Fusione Vision Horizon + Sobel
        let fusedRollCorrection: Double
        if hasValidHorizon && hasSobelRoll {
            let vWeight = Double(horizonConf) * 2.2
            if abs(visionDeg - sobelRollCorrection) <= 6.0 {
                fusedRollCorrection = (visionDeg * vWeight + sobelRollCorrection * sobelRollWeight) / (vWeight + sobelRollWeight)
            } else {
                fusedRollCorrection = horizonConf >= 0.55 ? visionDeg : sobelRollCorrection
            }
        } else if hasValidHorizon {
            fusedRollCorrection = visionDeg
        } else {
            fusedRollCorrection = sobelRollCorrection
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
        let sobelConf = max(0.0, min(1.0, Double(totalEdges) / 1800.0))
        let conf = hasValidHorizon ? max(sobelConf, Double(horizonConf)) : sobelConf
        let rollDamp = hasValidHorizon ? max(0.75, Double(horizonConf)) : (0.78 * max(0.40, sobelConf))
        let perspDamp = 0.72 * max(0.35, sobelConf)

        let finalRoll = abs(fusedRollCorrection) > 0.25 ? max(-12.0, min(12.0, fusedRollCorrection * rollDamp)) : 0.0
        let finalPitch = abs(rawPitch) > 0.80 ? max(-10.0, min(10.0, rawPitch * perspDamp)) : 0.0
        let finalYaw = abs(rawYaw) > 0.90 ? max(-8.0, min(8.0, rawYaw * perspDamp)) : 0.0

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
        sourceTimesByClipId: [UUID: Double] = [:],
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> [Suggestion] {
        var out: [Suggestion] = []
        for (idx, clip) in clips.enumerated() {
            if Task.isCancelled { break }
            progress?(idx + 1, clips.count, clip.mediaItem.name)
            if let s = analyzeClip(clip, atSourceTimeSeconds: sourceTimesByClipId[clip.id]) {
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
