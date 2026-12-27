import AppleVisionBridge
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Engine locale, organico e non aggressivo per:
/// 1. `Auto-Color`: calcola Esposizione (ACEScct Offset, Nodo 1), WB Temp/Tinta (Linear AP1 Slope, Nodo 2)
///    e lievissimo recupero Ombre/Luci solo su clip ad alto contrasto, con protezione volti e alte luci.
/// 2. `Match` (Riferimento Stanza): analizza il look già corretto di una clip di riferimento e allinea
///    morbidamente un intero lotto di clip verso la stessa esposizione e temperatura colore.
public enum AutoColorEngine {
    public struct SampledStats: Sendable {
        public let clipId: UUID
        public let clipName: String
        public let p10: Double
        public let p50: Double
        public let p95: Double
        public let p98: Double
        public let faceMedianCCT: Double?
        public let hasFace: Bool
        public let faceCount: Int
        /// Media pesata Linear AP1 di pixel quasi-neutri (o scena filtrata).
        public let neutralAP1: (r: Double, g: Double, b: Double)
        /// Media pesata Linear AP1 della pelle del volto (se presente).
        public let skinAP1: (r: Double, g: Double, b: Double)?
        /// Confidenza WB [0.15...1.0]: scende automaticamente su luci colorate/discoteca/tramonto.
        public let wbConfidence: Double
        public let sampledFrameCount: Int
    }

    public struct ClipRecommendation: Sendable {
        public let clipId: UUID
        public let clipName: String
        public let grade: ClipColorGrade
        public let confidence: Double
        public let usedFaceAnchor: Bool
        public let skippedReason: String?
    }

    public struct BatchResult: Sendable {
        public let recommendations: [ClipRecommendation]
        public let appliedCount: Int
        public let lowConfidenceCount: Int
        public let faceAnchoredCount: Int
        public let skippedCount: Int
        public let elapsedSeconds: Double
    }

    public struct Options: Sendable {
        /// Intensità morbida globale `[0.0...1.0]` (default 0.60 per Auto-Color, 0.75 per Match).
        public var intensity: Double
        public var includeExposure: Bool
        public var includeWB: Bool
        public var includeTone: Bool
        public var protectFaces: Bool
        public var preferProxies: Bool

        public init(
            intensity: Double = 0.60,
            includeExposure: Bool = true,
            includeWB: Bool = true,
            includeTone: Bool = true,
            protectFaces: Bool = true,
            preferProxies: Bool = true
        ) {
            self.intensity = max(0.0, min(1.0, intensity))
            self.includeExposure = includeExposure
            self.includeWB = includeWB
            self.includeTone = includeTone
            self.protectFaces = protectFaces
            self.preferProxies = preferProxies
        }
    }

    // MARK: - Exact V-Log / AP1 / ACEScct Color Math (matches `ACEScctGradeProcessor` in LUTEngine.swift)

    @inline(__always)
    private static func vlogToLin(_ x: Double) -> Double {
        if x < 0.181 {
            return (x - 0.125) / 5.6
        }
        return pow(10.0, (x - 0.598206) / 0.241514) - 0.00873
    }

    @inline(__always)
    private static func linToCCT(_ l: Double) -> Double {
        if l <= 0.0078125 {
            return 10.54023774 * l + 0.07290553
        }
        return (log2(l) + 9.72) / 17.52
    }

    @inline(__always)
    private static func cctToLin(_ c: Double) -> Double {
        if c <= 0.15525114 {
            return (c - 0.07290553) / 10.54023774
        }
        return pow(2.0, min(c * 17.52 - 9.72, 15.9))
    }

    @inline(__always)
    private static func vlogRGBToAP1(_ r: Double, _ g: Double, _ b: Double) -> (r: Double, g: Double, b: Double) {
        let lr = vlogToLin(r)
        let lg = vlogToLin(g)
        let lb = vlogToLin(b)
        let ar = max(0.0,  1.0486631 * lr + 0.0095534 * lg - 0.0582165 * lb)
        let ag = max(0.0, -0.0293906 * lr + 1.1458044 * lg - 0.1164137 * lb)
        let ab = max(0.0, -0.0033173 * lr - 0.0056074 * lg + 1.0089247 * lb)
        return (ar, ag, ab)
    }

    @inline(__always)
    private static func cctLuma(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2722287 * r + 0.6740818 * g + 0.0536895 * b
    }

    /// Analytical inverse of `ClipColorGrade.wbLinearSlope`:
    /// Returns `(temp, tint)` slider values (`-250...250`) that neutralize `rgb` in Linear AP1.
    private static func neutralWBValues(forAP1 rgb: (r: Double, g: Double, b: Double)) -> (temp: Double, tint: Double) {
        let r = max(1e-5, rgb.r)
        let g = max(1e-5, rgb.g)
        let b = max(1e-5, rgb.b)
        let t = log(b / r) / 0.90
        let ti = log((g * g) / (r * b))
        return (max(-250.0, min(250.0, t * 100.0)), max(-250.0, min(250.0, ti * 100.0)))
    }

    /// Relative WB shift to move `current` AP1 neutral point toward `target` AP1 neutral point.
    private static func relativeWBValues(from current: (r: Double, g: Double, b: Double), to target: (r: Double, g: Double, b: Double)) -> (temp: Double, tint: Double) {
        let ratio = (
            r: max(1e-5, current.r) / max(1e-5, target.r),
            g: max(1e-5, current.g) / max(1e-5, target.g),
            b: max(1e-5, current.b) / max(1e-5, target.b)
        )
        return neutralWBValues(forAP1: ratio)
    }

    /// Converts a `ClipColorGrade` applied to a raw AP1 pixel (exact Node 1 -> Node 2).
    private static func applyGradeToAP1(_ ap1: (r: Double, g: Double, b: Double), grade: ClipColorGrade) -> (r: Double, g: Double, b: Double) {
        let n1 = grade.node1CDL
        let s = grade.wbLinearSlope
        func node1(_ lin: Double) -> Double {
            var c = max(linToCCT(max(lin, 0.0)) * n1.slope + n1.offset, 0.0)
            if abs(n1.power - 1.0) > 0.0005 {
                c = pow(c, n1.power)
            }
            return cctToLin(c)
        }
        return (
            r: max(0.0, node1(ap1.r) * s.r),
            g: max(0.0, node1(ap1.g) * s.g),
            b: max(0.0, node1(ap1.b) * s.b)
        )
    }

    // MARK: - Public Entry Points

    /// Runs organic Auto-Color across `clips`, returning recommended `ClipColorGrade` per clip.
    public static func runAutoColor(
        clips: [TimelineClip],
        options: Options = Options(),
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> BatchResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        var recs: [ClipRecommendation] = []
        var applied = 0
        var lowConf = 0
        var faceCount = 0
        var skipped = 0

        for (idx, clip) in clips.enumerated() {
            if Task.isCancelled { break }
            progress?(idx + 1, clips.count, clip.mediaItem.name)

            guard let stats = analyzeClip(clip, appliedGrade: nil, options: options) else {
                recs.append(ClipRecommendation(
                    clipId: clip.id,
                    clipName: clip.mediaItem.name,
                    grade: clip.colorGrade,
                    confidence: 0.0,
                    usedFaceAnchor: false,
                    skippedReason: "File offline o fotogrammi non leggibili"
                ))
                skipped += 1
                continue
            }

            let grade = computeOrganicAutoGrade(from: stats, existing: clip.colorGrade, options: options)
            if stats.hasFace && stats.faceMedianCCT != nil { faceCount += 1 }
            if stats.wbConfidence < 0.40 { lowConf += 1 }
            applied += 1
            recs.append(ClipRecommendation(
                clipId: clip.id,
                clipName: clip.mediaItem.name,
                grade: grade,
                confidence: stats.wbConfidence,
                usedFaceAnchor: stats.hasFace && stats.faceMedianCCT != nil,
                skippedReason: nil
            ))
        }

        return BatchResult(
            recommendations: recs,
            appliedCount: applied,
            lowConfidenceCount: lowConf,
            faceAnchoredCount: faceCount,
            skippedCount: skipped,
            elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0
        )
    }

    /// Analyzes `referenceClip` (including its current grade!) and softly matches `targetClips`
    /// toward the same room exposure & white balance.
    public static func runRoomMatch(
        referenceClip: TimelineClip,
        targetClips: [TimelineClip],
        options: Options = Options(intensity: 0.75, includeExposure: true, includeWB: true, includeTone: false, protectFaces: true),
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async -> BatchResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let filteredTargets = targetClips.filter { $0.id != referenceClip.id }

        guard let refStats = analyzeClip(referenceClip, appliedGrade: referenceClip.colorGrade, options: options) else {
            return BatchResult(
                recommendations: [],
                appliedCount: 0,
                lowConfidenceCount: 0,
                faceAnchoredCount: 0,
                skippedCount: filteredTargets.count,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0
            )
        }

        var recs: [ClipRecommendation] = []
        var applied = 0
        var lowConf = 0
        var faceCount = 0
        var skipped = 0

        for (idx, clip) in filteredTargets.enumerated() {
            if Task.isCancelled { break }
            progress?(idx + 1, filteredTargets.count, clip.mediaItem.name)

            guard let stats = analyzeClip(clip, appliedGrade: nil, options: options) else {
                recs.append(ClipRecommendation(
                    clipId: clip.id,
                    clipName: clip.mediaItem.name,
                    grade: clip.colorGrade,
                    confidence: 0.0,
                    usedFaceAnchor: false,
                    skippedReason: "File offline o fotogrammi non leggibili"
                ))
                skipped += 1
                continue
            }

            let grade = computeMatchedGrade(target: stats, reference: refStats, referenceGrade: referenceClip.colorGrade, existing: clip.colorGrade, options: options)
            let usedFace = (stats.hasFace && stats.faceMedianCCT != nil && refStats.hasFace && refStats.faceMedianCCT != nil)
            if usedFace { faceCount += 1 }
            if stats.wbConfidence < 0.40 { lowConf += 1 }
            applied += 1
            recs.append(ClipRecommendation(
                clipId: clip.id,
                clipName: clip.mediaItem.name,
                grade: grade,
                confidence: min(stats.wbConfidence, refStats.wbConfidence),
                usedFaceAnchor: usedFace,
                skippedReason: nil
            ))
        }

        return BatchResult(
            recommendations: recs,
            appliedCount: applied,
            lowConfidenceCount: lowConf,
            faceAnchoredCount: faceCount,
            skippedCount: skipped,
            elapsedSeconds: CFAbsoluteTimeGetCurrent() - t0
        )
    }

    // MARK: - Organic Grade Computation

    private static func computeOrganicAutoGrade(
        from stats: SampledStats,
        existing: ClipColorGrade,
        options: Options
    ) -> ClipColorGrade {
        var out = existing
        let k = options.intensity
        guard k > 0.001 else { return out }

        // 1) Exposure (ACEScct Offset, Node 1):
        //    Face-anchored target (~0.465 ≈ +0.9 EV over 18% mid-grey) or moody-friendly midtone target (~0.405).
        if options.includeExposure {
            let rawDelta: Double
            if options.protectFaces, let faceMed = stats.faceMedianCCT {
                let targetFace = 0.465
                rawDelta = targetFace - faceMed
            } else {
                let targetMid = 0.405
                let currentAnchor = 0.70 * stats.p50 + 0.30 * ((stats.p10 + stats.p95) * 0.5)
                rawDelta = targetMid - currentAnchor
            }
            // Organic damping (max ~±0.95 EV at 60%, max ~±1.3 EV at 100%)
            let maxOff = 0.040 + 0.042 * k
            var delta = max(-maxOff, min(maxOff, rawDelta * (0.72 * k)))

            // Highlight headroom guard: never blow windows/shirts/sky when brightening.
            if delta > 0.0 {
                let safeHeadroom = max(0.0, 0.565 - stats.p98)
                delta = min(delta, safeHeadroom + 0.012 * k)
            }
            out.exposureOffset = max(-0.20, min(0.20, delta))
        }

        // 2) White Balance Temp / Tint (Linear AP1 Slope, Node 2):
        if options.includeWB {
            var (rawTemp, rawTint) = neutralWBValues(forAP1: stats.neutralAP1)

            // Skin-tone protection: avoid pushing faces toward green or cold cyan/magenta.
            if options.protectFaces, let skin = stats.skinAP1 {
                let skinRG = log(max(1e-5, skin.r) / max(1e-5, skin.g))
                let skinBG = log(max(1e-5, skin.b) / max(1e-5, skin.g))
                // Healthy warm skin in Linear AP1 sits around R/G > 1.08 and B/G < 0.85.
                let projectedTempShift = rawTemp * 0.0045
                if skinRG + projectedTempShift < 0.06 {
                    rawTemp *= 0.45
                }
                if skinBG - projectedTempShift > -0.05 && rawTemp < 0 {
                    rawTemp *= 0.50
                }
                // Damp strong negative tint (green) on faces
                if rawTint < -12.0 {
                    rawTint *= 0.50
                }
            }

            let wbScale = stats.wbConfidence * k
            let maxTemp = 16.0 + 32.0 * k
            let maxTint = 10.0 + 20.0 * k
            out.wbTemp = max(-maxTemp, min(maxTemp, rawTemp * 0.72 * wbScale))
            out.wbTint = max(-maxTint, min(maxTint, rawTint * 0.58 * wbScale))
        }

        // 3) Very subtle Shadows / Highlights only for clearly high-contrast scenes:
        if options.includeTone {
            let spread = stats.p98 - stats.p10
            var sh = 0.0
            var hi = 0.0
            if spread > 0.34 {
                let excess = min(1.0, (spread - 0.34) / 0.18)
                sh = 28.0 * excess * k
                hi = -26.0 * excess * k
            } else if stats.p10 < 0.145 && stats.p95 > 0.48 {
                sh = 18.0 * k
            }
            if stats.p98 > 0.545 {
                let over = min(1.0, (stats.p98 - 0.545) / 0.08)
                hi = min(hi, -30.0 * over * k)
            }
            out.shadows = max(-100.0, min(100.0, sh))
            out.highlights = max(-100.0, min(100.0, hi))
        }

        return out
    }

    private static func computeMatchedGrade(
        target: SampledStats,
        reference: SampledStats,
        referenceGrade: ClipColorGrade,
        existing: ClipColorGrade,
        options: Options
    ) -> ClipColorGrade {
        var out = existing
        let k = options.intensity
        guard k > 0.001 else { return out }

        // 1) Exposure match toward reference room's already-graded luminance
        if options.includeExposure {
            let rawDelta: Double
            if options.protectFaces, let tFace = target.faceMedianCCT, let rFace = reference.faceMedianCCT {
                rawDelta = rFace - tFace
            } else if options.protectFaces, let tFace = target.faceMedianCCT {
                // Blend between face target and reference midtone when only target has a face
                rawDelta = 0.55 * (0.465 - tFace) + 0.45 * (reference.p50 - target.p50)
            } else {
                rawDelta = reference.p50 - target.p50
            }
            let maxOff = 0.065 + 0.055 * k
            var delta = max(-maxOff, min(maxOff, rawDelta * (0.85 * k)))
            if delta > 0.0 {
                let refCeil = max(0.565, reference.p98 + 0.015)
                let safeHeadroom = max(0.0, refCeil - target.p98)
                delta = min(delta, safeHeadroom + 0.015 * k)
            }
            out.exposureOffset = max(-0.20, min(0.20, delta))
        }

        // 2) White Balance match toward reference room's already-graded neutral color point
        if options.includeWB {
            let (rawTemp, rawTint) = relativeWBValues(from: target.neutralAP1, to: reference.neutralAP1)
            let conf = min(1.0, 0.35 + 0.65 * min(target.wbConfidence, reference.wbConfidence))
            let maxTemp = 28.0 + 48.0 * k
            let maxTint = 16.0 + 28.0 * k
            out.wbTemp = max(-maxTemp, min(maxTemp, rawTemp * 0.80 * conf * k))
            out.wbTint = max(-maxTint, min(maxTint, rawTint * 0.68 * conf * k))
        }

        // 3) Optionally inherit reference Shadows/Highlights gently when enabled
        if options.includeTone {
            out.shadows = referenceGrade.shadows * k
            out.highlights = referenceGrade.highlights * k
        }

        return out
    }

    // MARK: - Frame Sampling & Analysis

    private static func analyzeClip(
        _ clip: TimelineClip,
        appliedGrade: ClipColorGrade?,
        options: Options
    ) -> SampledStats? {
        let url: URL
        if options.preferProxies, clip.mediaItem.hasProxy, let pURL = clip.mediaItem.proxyURL,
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
        gen.maximumSize = CGSize(width: 320, height: 180)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let sIn = max(0.0, CMTimeGetSeconds(clip.sourceIn))
        let sOut = max(sIn + 0.1, CMTimeGetSeconds(clip.sourceOut))
        let dur = max(0.1, sOut - sIn)
        let fracs: [Double] = dur < 1.2 ? [0.50] : (dur < 3.5 ? [0.25, 0.50, 0.75] : [0.18, 0.38, 0.58, 0.78])

        var lumas: [Double] = []
        lumas.reserveCapacity(fracs.count * 12000)

        var faceLumas: [Double] = []
        var skinRSum = 0.0, skinGSum = 0.0, skinBSum = 0.0, skinCount = 0
        var totalFaces = 0

        // Neutral AP1 candidates (mid-to-bright, relatively low chroma)
        var neuRSum = 0.0, neuGSum = 0.0, neuBSum = 0.0, neuWeightSum = 0.0
        var allRSum = 0.0, allGSum = 0.0, allBSum = 0.0, allCount = 0
        var vividCount = 0
        var validFrames = 0

        for f in fracs {
            let t = CMTime(seconds: sIn + dur * f, preferredTimescale: 600)
            guard let rawCG = try? gen.copyCGImage(at: t, actualTime: nil) else { continue }
            let frameCG = rotateCGImage(rawCG, orientation: clip.orientation) ?? rawCG
            guard let bitmap = renderUnmanagedRGBAf(frameCG) else { continue }
            validFrames += 1

            let w = bitmap.width
            let h = bitmap.height
            let px = bitmap.pixels

            // Face detection on upright frame so coordinates match `bitmap` directly
            var faceRect: CGRect? = nil
            if options.protectFaces {
                if let pb = makePixelBuffer(from: frameCG) {
                    let fr = VisionBridgeDetectFaces(pb)
                    if fr.faceCount > 0 && fr.hasLargestFaceBox && fr.largestFaceArea >= 0.008 {
                        totalFaces = max(totalFaces, Int(fr.faceCount))
                        // Vision coords are normalized bottom-left; shrink slightly to focus on skin.
                        let padX = fr.faceW * 0.16
                        let padY = fr.faceH * 0.16
                        faceRect = CGRect(
                            x: max(0.0, fr.faceX + padX),
                            y: max(0.0, fr.faceY + padY),
                            width: max(0.02, fr.faceW - 2.0 * padX),
                            height: max(0.02, fr.faceH - 2.0 * padY)
                        )
                    }
                }
            }

            let step = (w * h > 36000) ? 2 : 1
            for y in stride(from: 0, to: h, by: step) {
                let ny = 1.0 - (Double(y) + 0.5) / Double(h) // bottom-left normalized Y
                let rowOff = y * w * 4
                for x in stride(from: 0, to: w, by: step) {
                    let idx = rowOff + x * 4
                    let vr = Double(px[idx])
                    let vg = Double(px[idx + 1])
                    let vb = Double(px[idx + 2])
                    guard vr.isFinite && vg.isFinite && vb.isFinite else { continue }

                    var ap1 = vlogRGBToAP1(vr, vg, vb)
                    if let g = appliedGrade, !g.isIdentity {
                        ap1 = applyGradeToAP1(ap1, grade: g)
                    }

                    let cR = linToCCT(ap1.r)
                    let cG = linToCCT(ap1.g)
                    let cB = linToCCT(ap1.b)
                    let luma = cctLuma(cR, cG, cB)
                    lumas.append(luma)

                    // Face box sampling (coordinates already aligned to upright frame)
                    if let box = faceRect {
                        let nx = (Double(x) + 0.5) / Double(w)
                        if box.contains(CGPoint(x: nx, y: ny)) {
                            faceLumas.append(luma)
                            if luma > 0.25 && luma < 0.62 {
                                skinRSum += ap1.r
                                skinGSum += ap1.g
                                skinBSum += ap1.b
                                skinCount += 1
                            }
                        }
                    }

                    let mx = max(ap1.r, max(ap1.g, ap1.b))
                    let mn = min(ap1.r, min(ap1.g, ap1.b))
                    let sat = mx > 1e-4 ? (mx - mn) / mx : 0.0

                    if luma >= 0.22 && luma <= 0.62 {
                        allRSum += ap1.r
                        allGSum += ap1.g
                        allBSum += ap1.b
                        allCount += 1

                        if sat > 0.45 {
                            vividCount += 1
                        }
                        // Shades-of-Gray / near-neutral weighting: strongly favors quiet walls/shirts/surfaces
                        if sat < 0.48 {
                            let neutralWeight = pow(max(0.0, 1.0 - sat / 0.48), 2.0) * (0.4 + 0.6 * min(1.0, (luma - 0.18) / 0.35))
                            neuRSum += ap1.r * neutralWeight
                            neuGSum += ap1.g * neutralWeight
                            neuBSum += ap1.b * neutralWeight
                            neuWeightSum += neutralWeight
                        }
                    }
                }
            }
        }

        guard validFrames > 0, lumas.count >= 120 else { return nil }
        lumas.sort()
        let p10 = quantile(lumas, 0.10)
        let p50 = quantile(lumas, 0.50)
        let p95 = quantile(lumas, 0.95)
        let p98 = quantile(lumas, 0.98)

        let faceMed: Double?
        if faceLumas.count >= 40 {
            faceLumas.sort()
            faceMed = quantile(faceLumas, 0.50)
        } else {
            faceMed = nil
        }

        let neutralAP1: (r: Double, g: Double, b: Double)
        let neutralFraction: Double
        if neuWeightSum > 5.0 {
            neutralAP1 = (neuRSum / neuWeightSum, neuGSum / neuWeightSum, neuBSum / neuWeightSum)
            neutralFraction = max(0.0, min(1.0, neuWeightSum / Double(max(1, allCount))))
        } else if allCount > 0 {
            neutralAP1 = (allRSum / Double(allCount), allGSum / Double(allCount), allBSum / Double(allCount))
            neutralFraction = 0.08
        } else {
            return nil
        }

        let vividRatio = Double(vividCount) / Double(max(1, allCount))
        // Drop WB confidence gracefully in saturated party/neon/sunset lighting
        let confFromNeutrals = min(1.0, neutralFraction * 2.4)
        let confFromVivid = max(0.15, 1.0 - max(0.0, vividRatio - 0.20) * 1.45)
        let wbConfidence = max(0.15, min(1.0, 0.45 * confFromNeutrals + 0.55 * confFromVivid))

        let skinAP1: (r: Double, g: Double, b: Double)? = skinCount >= 40
            ? (skinRSum / Double(skinCount), skinGSum / Double(skinCount), skinBSum / Double(skinCount))
            : nil

        return SampledStats(
            clipId: clip.id,
            clipName: clip.mediaItem.name,
            p10: p10,
            p50: p50,
            p95: p95,
            p98: p98,
            faceMedianCCT: faceMed,
            hasFace: totalFaces > 0,
            faceCount: totalFaces,
            neutralAP1: neutralAP1,
            skinAP1: skinAP1,
            wbConfidence: wbConfidence,
            sampledFrameCount: validFrames
        )
    }

    private static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let idx = max(0, min(sorted.count - 1, Int(Double(sorted.count - 1) * q)))
        return sorted[idx]
    }

    private struct FloatBitmap {
        let width: Int
        let height: Int
        let pixels: [Float]
    }

    /// Reads raw unmanaged RGBA float pixels directly (zero Apple ColorSync gamma shift on V-Log!).
    private static func renderUnmanagedRGBAf(_ cgImage: CGImage) -> FloatBitmap? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 8, h > 8 else { return nil }
        let ci = LUTEngine.makeUnColorManagedImage(cgImage: cgImage)
        var pixels = [Float](repeating: 0, count: w * h * 4)
        let rowBytes = w * 4 * MemoryLayout<Float>.size
        pixels.withUnsafeMutableBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return }
            LUTEngine.unColorManagedCIContext.render(
                ci,
                toBitmap: ptr,
                rowBytes: rowBytes,
                bounds: CGRect(x: 0, y: 0, width: w, height: h),
                format: .RGBAf,
                colorSpace: nil
            )
        }
        return FloatBitmap(width: w, height: h, pixels: pixels)
    }

    private static func rotateCGImage(_ cg: CGImage, orientation: ClipOrientation) -> CGImage? {
        guard orientation != .normal else { return cg }
        let ci = LUTEngine.makeUnColorManagedImage(cgImage: cg)
        let exif: CGImagePropertyOrientation
        switch orientation {
        case .normal: return cg
        case .rotate90: exif = .right
        case .rotate180: exif = .down
        case .rotate270: exif = .left
        }
        let rotated = ci.oriented(exif)
        let extent = rotated.extent
        return LUTEngine.unColorManagedCIContext.createCGImage(rotated, from: extent)
    }

    private static func makePixelBuffer(from cg: CGImage) -> CVPixelBuffer? {
        let w = cg.width
        let h = cg.height
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let buf = pb else { return nil }
        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buf),
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }
}
