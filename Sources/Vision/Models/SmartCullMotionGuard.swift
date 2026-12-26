import Foundation

/// Pure-Foundation camera motion diagnostics produced by `SmartCullCameraMotionAnalyzer`
/// at 2 fps (0.5 s step) from a 3x3 / 4-quadrant tile block-matching decomposition.
///
/// Unlike a single global (dx, dy) shift, this separates:
/// - **pan/tilt speed** (`panPctPerSec`, % of frame width/height per second)
/// - **zoom / push-in / pull-out** (`zoomPctPerSec`, radial divergence % per second)
/// - **roll / Dutch tilt / rotation** (`rollDegPerSec`, degrees per second)
/// - **acceleration / jerk / bump** (`jerkPctPerSec`)
/// - **non-rigid shake / whip-blur / occlusion** (`matchError`, normalized luma MAD after alignment)
/// - **local tile disagreement / handheld wobble** (`tileSpreadPctPerSec`)
public struct SmartCullMotionSample: Codable, Sendable {
    public let timeSeconds: Double
    public let panDxNorm: Double        // fraction of frame width per step
    public let panDyNorm: Double        // fraction of frame height per step
    public let panPctPerSec: Double     // % of frame diagonal/sec
    public let zoomPctPerSec: Double    // |scale - 1| %/sec
    public let rollDegPerSec: Double    // |rotation| deg/sec
    public let jerkPctPerSec: Double    // change in pan vector (%/sec)
    public let matchError: Double       // mean abs luma diff (0..1) after shift compensation
    public let tileSpreadPctPerSec: Double // IQR/MAD of tile shifts relative to affine fit

    public init(
        timeSeconds: Double,
        panDxNorm: Double,
        panDyNorm: Double,
        panPctPerSec: Double,
        zoomPctPerSec: Double,
        rollDegPerSec: Double,
        jerkPctPerSec: Double,
        matchError: Double,
        tileSpreadPctPerSec: Double
    ) {
        self.timeSeconds = timeSeconds
        self.panDxNorm = panDxNorm
        self.panDyNorm = panDyNorm
        self.panPctPerSec = panPctPerSec
        self.zoomPctPerSec = zoomPctPerSec
        self.rollDegPerSec = rollDegPerSec
        self.jerkPctPerSec = jerkPctPerSec
        self.matchError = matchError
        self.tileSpreadPctPerSec = tileSpreadPctPerSec
    }

    public static let zero = SmartCullMotionSample(
        timeSeconds: 0.0,
        panDxNorm: 0.0,
        panDyNorm: 0.0,
        panPctPerSec: 0.0,
        zoomPctPerSec: 0.0,
        rollDegPerSec: 0.0,
        jerkPctPerSec: 0.0,
        matchError: 0.0,
        tileSpreadPctPerSec: 0.0
    )
}

/// Reason a frame was flagged by the hard camera-motion / zoom / shake guard.
public enum SmartCullMotionFlag: String, Codable, Sendable {
    case clean
    case whipPan = "Whip / Pan rapido"
    case zoom = "Zoomata"
    case roll = "Rotazione / Roll"
    case bump = "Strappo / Bump"
    case shake = "Tremolio / Fuori controllo"
}

/// Severity assigned by the 2-level camera-motion / zoom / shake guard.
public enum SmartCullMotionSeverity: String, Codable, Sendable {
    case none
    case soft
    case hard
}

/// Threshold profile for hard/soft filtering unwanted camera movements (pan/whip, zoom, roll, bump, shake).
public struct SmartCullMotionThresholds: Codable, Sendable {
    public let maxPanPctPerSec: Double
    public let maxZoomPctPerSec: Double
    public let maxRollDegPerSec: Double
    public let maxJerkPctPerSec: Double
    public let maxMatchError: Double
    public let maxTileSpreadPctPerSec: Double
    /// Multiplier for severe single-step spikes that trigger an immediate `.hard` cut.
    public let severeMultiplier: Double
    /// Probability multiplier applied on isolated moderate `.soft` violations.
    public let softPenaltyFactor: Double
    /// When true, a severe spike on the immediately preceding 0.5 s step also triggers `.hard`.
    public let checkPrevSevere: Bool
    /// Backwards-compatible scalar multiplier used by `classify(sample:thresholds:)`.
    public let singleSpikeMultiplier: Double

    public init(
        maxPanPctPerSec: Double,
        maxZoomPctPerSec: Double,
        maxRollDegPerSec: Double,
        maxJerkPctPerSec: Double,
        maxMatchError: Double,
        maxTileSpreadPctPerSec: Double,
        severeMultiplier: Double = 1.35,
        softPenaltyFactor: Double = 0.70,
        checkPrevSevere: Bool = true,
        singleSpikeMultiplier: Double = 1.0
    ) {
        self.maxPanPctPerSec = maxPanPctPerSec
        self.maxZoomPctPerSec = maxZoomPctPerSec
        self.maxRollDegPerSec = maxRollDegPerSec
        self.maxJerkPctPerSec = maxJerkPctPerSec
        self.maxMatchError = maxMatchError
        self.maxTileSpreadPctPerSec = maxTileSpreadPctPerSec
        self.severeMultiplier = severeMultiplier
        self.softPenaltyFactor = softPenaltyFactor
        self.checkPrevSevere = checkPrevSevere
        self.singleSpikeMultiplier = singleSpikeMultiplier
    }
}

public enum SmartCullCameraMotionAnalyzer {
    /// Decomposes motion between two `w x h` float luma buffers (0..1) spaced `dtSeconds` apart
    /// using a **3x3 grid of local patches** with coarse-to-fine SAD block matching.
    ///
    /// Runs in < 0.5 ms on CPU for 96x64 grids and detects translation, zoom, roll, bumps,
    /// whip-pans beyond the search window, and handheld shake/occlusion.
    public static func analyze(
        prev: [Float],
        curr: [Float],
        width w: Int,
        height h: Int,
        timeSeconds: Double,
        dtSeconds: Double,
        prevPanDxNorm: Double,
        prevPanDyNorm: Double
    ) -> SmartCullMotionSample {
        let dt = max(0.05, dtSeconds)
        let invDt = 1.0 / dt
        let maxShift = max(6, min(14, w / 8)) // e.g., 12 px on 96x64 (~12.5% per step = 25%/s)
        let patchW = max(12, w / 6)           // 16 px
        let patchH = max(10, h / 5)           // 12 px

        // 3x3 interior tile centers (staying safely inside maxShift margin)
        let cxList: [Int] = [w / 4, w / 2, (3 * w) / 4]
        let cyList: [Int] = [h / 4 + 2, h / 2, (3 * h) / 4 - 2]

        struct TileFlow {
            let rx: Double  // centered normalized x (fraction of frame width, -0.5..0.5)
            let ry: Double  // centered normalized y (fraction of frame height, -0.5..0.5)
            let vx: Double  // shift dx / width
            let vy: Double  // shift dy / height
            let sad: Double // mean abs diff per pixel (0..1)
            let texture: Double // local mean abs gradient (reject flat walls)
        }

        var flows: [TileFlow] = []
        flows.reserveCapacity(9)

        let halfPW = patchW / 2
        let halfPH = patchH / 2
        let centerX = Double(w) * 0.5
        let centerY = Double(h) * 0.5
        let invW = 1.0 / Double(w)
        let invH = 1.0 / Double(h)

        for cy in cyList {
            for cx in cxList {
                let x0 = max(maxShift, min(w - patchW - maxShift, cx - halfPW))
                let y0 = max(maxShift, min(h - patchH - maxShift, cy - halfPH))

                // Measure patch texture (skip completely flat walls/sky to prevent bogus flow)
                var texSum: Float = 0
                var texCnt = 0
                for py in stride(from: 0, to: patchH, by: 2) {
                    let row = (y0 + py) * w
                    for px in stride(from: 0, to: patchW - 2, by: 2) {
                        texSum += abs(prev[row + x0 + px + 2] - prev[row + x0 + px])
                        texCnt += 1
                    }
                }
                let tex = texCnt > 0 ? Double(texSum) / Double(texCnt) : 0.0

                // Coarse search (step 2)
                var bestSAD = Float.greatestFiniteMagnitude
                var bestDx = 0
                var bestDy = 0
                for dy in stride(from: -maxShift, through: maxShift, by: 2) {
                    for dx in stride(from: -maxShift, through: maxShift, by: 2) {
                        var sad: Float = 0
                        for py in stride(from: 0, to: patchH, by: 2) {
                            let rowA = (y0 + py) * w
                            let rowB = (y0 + py + dy) * w
                            for px in stride(from: 0, to: patchW, by: 2) {
                                sad += abs(prev[rowA + x0 + px] - curr[rowB + x0 + px + dx])
                            }
                        }
                        if sad < bestSAD {
                            bestSAD = sad
                            bestDx = dx
                            bestDy = dy
                        }
                    }
                }

                // Refine ±1 pixel
                let cDx = bestDx
                let cDy = bestDy
                var samplesCount = 0
                var refinedBestSAD = Float.greatestFiniteMagnitude
                for dy in max(-maxShift, cDy - 1)...min(maxShift, cDy + 1) {
                    for dx in max(-maxShift, cDx - 1)...min(maxShift, cDx + 1) {
                        var sad: Float = 0
                        var cnt = 0
                        for py in stride(from: 0, to: patchH, by: 2) {
                            let rowA = (y0 + py) * w
                            let rowB = (y0 + py + dy) * w
                            for px in stride(from: 0, to: patchW, by: 2) {
                                sad += abs(prev[rowA + x0 + px] - curr[rowB + x0 + px + dx])
                                cnt += 1
                            }
                        }
                        if sad < refinedBestSAD {
                            refinedBestSAD = sad
                            bestDx = dx
                            bestDy = dy
                            samplesCount = cnt
                        }
                    }
                }

                let meanSAD = samplesCount > 0 ? Double(refinedBestSAD) / Double(samplesCount) : 0.0
                if tex >= 0.012 {
                    flows.append(TileFlow(
                        rx: (Double(x0 + halfPW) - centerX) * invW,
                        ry: (Double(y0 + halfPH) - centerY) * invH,
                        vx: Double(bestDx) * invW,
                        vy: Double(bestDy) * invH,
                        sad: meanSAD,
                        texture: tex
                    ))
                }
            }
        }

        // If the entire frame is completely featureless (e.g., blank wall or total black/blur), compute raw frame diff
        guard flows.count >= 2 else {
            var rawDiff: Float = 0
            var rawCnt = 0
            for i in stride(from: 0, to: min(prev.count, curr.count), by: 4) {
                rawDiff += abs(prev[i] - curr[i])
                rawCnt += 1
            }
            let err = rawCnt > 0 ? Double(rawDiff) / Double(rawCnt) : 0.0
            return SmartCullMotionSample(
                timeSeconds: timeSeconds,
                panDxNorm: 0.0,
                panDyNorm: 0.0,
                panPctPerSec: 0.0,
                zoomPctPerSec: 0.0,
                rollDegPerSec: 0.0,
                jerkPctPerSec: 0.0,
                matchError: err,
                tileSpreadPctPerSec: 0.0
            )
        }

        // 1. Robust global translation (median of textured tiles)
        let medVx = SmartCullFrameFeatureVector.computeMedian(flows.map { $0.vx })
        let medVy = SmartCullFrameFeatureVector.computeMedian(flows.map { $0.vy })
        let panPctPerSec = hypot(medVx, medVy) * 100.0 * invDt
        let jerkPctPerSec = hypot(medVx - prevPanDxNorm, medVy - prevPanDyNorm) * 100.0 * invDt

        // 2. Robust zoom (radial divergence) & roll (curl) from off-center tiles
        var zoomEstimates: [Double] = []
        var rollEstimates: [Double] = []
        var aspect = Double(h) / Double(max(1, w))
        if aspect <= 0.1 { aspect = 0.667 }

        for fl in flows {
            // Convert y to isotropic units matching width so zoom/roll are aspect-correct
            let rxIso = fl.rx
            let ryIso = fl.ry * aspect
            let r2 = rxIso * rxIso + ryIso * ryIso
            guard r2 >= 0.015 else { continue } // skip center tile
            let dvxIso = fl.vx - medVx
            let dvyIso = (fl.vy - medVy) * aspect
            let div = (rxIso * dvxIso + ryIso * dvyIso) / r2
            let curl = (rxIso * dvyIso - ryIso * dvxIso) / r2
            zoomEstimates.append(div)
            rollEstimates.append(curl)
        }

        let medZoomStep = zoomEstimates.isEmpty ? 0.0 : SmartCullFrameFeatureVector.computeMedian(zoomEstimates)
        let medRollRadStep = rollEstimates.isEmpty ? 0.0 : SmartCullFrameFeatureVector.computeMedian(rollEstimates)
        let zoomPctPerSec = abs(medZoomStep) * 100.0 * invDt
        let rollDegPerSec = abs(medRollRadStep) * (180.0 / .pi) * invDt

        // 3. Residual spread (non-rigid shake / parallax wobble / whip mismatch)
        var residuals: [Double] = []
        residuals.reserveCapacity(flows.count)
        for fl in flows {
            let rxIso = fl.rx
            let ryIso = fl.ry * aspect
            let predVx = medVx + medZoomStep * rxIso - medRollRadStep * ryIso
            let predVy = medVy + (medZoomStep * ryIso + medRollRadStep * rxIso) / aspect
            let res = hypot(fl.vx - predVx, fl.vy - predVy) * 100.0 * invDt
            residuals.append(res)
        }
        let tileSpreadPctPerSec = SmartCullFrameFeatureVector.computeMedian(residuals)

        // 4. Median block-match error (catches whip-blur, rapid occlusion, and motion exceeding maxShift)
        let matchError = SmartCullFrameFeatureVector.computeMedian(flows.map { $0.sad })

        return SmartCullMotionSample(
            timeSeconds: timeSeconds,
            panDxNorm: medVx,
            panDyNorm: medVy,
            panPctPerSec: panPctPerSec,
            zoomPctPerSec: zoomPctPerSec,
            rollDegPerSec: rollDegPerSec,
            jerkPctPerSec: jerkPctPerSec,
            matchError: matchError,
            tileSpreadPctPerSec: tileSpreadPctPerSec
        )
    }

    public static func classify(
        sample: SmartCullMotionSample,
        thresholds: SmartCullMotionThresholds
    ) -> SmartCullMotionFlag {
        let m = max(0.5, thresholds.singleSpikeMultiplier)
        if sample.matchError >= thresholds.maxMatchError * m { return .whipPan }
        if sample.panPctPerSec >= thresholds.maxPanPctPerSec * m { return .whipPan }
        if sample.zoomPctPerSec >= thresholds.maxZoomPctPerSec * m { return .zoom }
        if sample.rollDegPerSec >= thresholds.maxRollDegPerSec * m { return .roll }
        if sample.jerkPctPerSec >= thresholds.maxJerkPctPerSec * m { return .bump }
        if sample.tileSpreadPctPerSec >= thresholds.maxTileSpreadPctPerSec * m { return .shake }
        return .clean
    }

    /// 2-level frame evaluation shared between Vision runtime and offline validation:
    /// - `.hard` (`prob = 0.0`, blocks bridge): severe spike on `stepIndex` (or `stepIndex - 1` when `checkPrevSevere`),
    ///   OR sustained moderate violation across `stepIndex` and an adjacent 0.5 s step.
    /// - `.soft` (`prob *= softPenaltyFactor`, blocks bridge): isolated moderate violation on `stepIndex`.
    /// - `.none`: clean.
    public static func evaluateFrame(
        steps: [SmartCullMotionSample],
        stepIndex: Int,
        thresholds: SmartCullMotionThresholds
    ) -> (flag: SmartCullMotionFlag, severity: SmartCullMotionSeverity, offendingStepIndex: Int) {
        guard !steps.isEmpty, stepIndex >= 0, stepIndex < steps.count else {
            return (.clean, .none, max(0, stepIndex))
        }
        let sevTh = SmartCullMotionThresholds(
            maxPanPctPerSec: thresholds.maxPanPctPerSec,
            maxZoomPctPerSec: thresholds.maxZoomPctPerSec,
            maxRollDegPerSec: thresholds.maxRollDegPerSec,
            maxJerkPctPerSec: thresholds.maxJerkPctPerSec,
            maxMatchError: thresholds.maxMatchError,
            maxTileSpreadPctPerSec: thresholds.maxTileSpreadPctPerSec,
            severeMultiplier: thresholds.severeMultiplier,
            softPenaltyFactor: thresholds.softPenaltyFactor,
            checkPrevSevere: thresholds.checkPrevSevere,
            singleSpikeMultiplier: thresholds.severeMultiplier
        )

        let curSev = classify(sample: steps[stepIndex], thresholds: sevTh)
        if curSev != .clean {
            return (curSev, .hard, stepIndex)
        }
        if thresholds.checkPrevSevere && stepIndex > 0 {
            let prevSev = classify(sample: steps[stepIndex - 1], thresholds: sevTh)
            if prevSev != .clean {
                return (prevSev, .hard, stepIndex - 1)
            }
        }
        let curMod = classify(sample: steps[stepIndex], thresholds: thresholds)
        if curMod != .clean {
            let prevMod = stepIndex > 0 && classify(sample: steps[stepIndex - 1], thresholds: thresholds) != .clean
            let nextMod = (stepIndex + 1 < steps.count) && classify(sample: steps[stepIndex + 1], thresholds: thresholds) != .clean
            if prevMod || nextMod {
                return (curMod, .hard, stepIndex)
            }
            return (curMod, .soft, stepIndex)
        }
        return (.clean, .none, stepIndex)
    }
}
