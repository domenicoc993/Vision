import Foundation
import CoreGraphics
import simd

/// Trasformazione inversa (`output stabilizzato -> sorgente`) pronta per lo shader Metal 16-bit.
public struct SolvedFrameWarp: Sendable {
    public let mode: VideoStabilizationMode
    /// Omografia inversa 3×3 row-major in coordinate normalizzate `[0, 1]²`.
    public let invHomography: [Float]
    /// Griglia `17×10` vertici `(su, sv)` in coordinate normalizzate `[0, 1]²` per `MeshFlow Pro`.
    public let meshSourceUV: [SIMD2<Float>]?
    /// Zoom minimo da applicare attorno al centro della porzione visibile (già incluso in `zoom` dello shader).
    public let autoZoom: Float
    /// Centro normalizzato `[0, 1]²` attorno a cui applicare `autoZoom` (es. centro di `visibleSourceRect` per `R2`).
    public let zoomCenterU: Float
    public let zoomCenterV: Float

    public init(
        mode: VideoStabilizationMode,
        invHomography: [Float],
        meshSourceUV: [SIMD2<Float>]?,
        autoZoom: Float,
        zoomCenterU: Float = 0.5,
        zoomCenterV: Float = 0.5
    ) {
        self.mode = mode
        self.invHomography = invHomography
        self.meshSourceUV = meshSourceUV
        self.autoZoom = autoZoom
        self.zoomCenterU = zoomCenterU
        self.zoomCenterV = zoomCenterV
    }

    public static let identity = SolvedFrameWarp(
        mode: .similarity,
        invHomography: [1, 0, 0, 0, 1, 0, 0, 0, 1],
        meshSourceUV: nil,
        autoZoom: 1.0,
        zoomCenterU: 0.5,
        zoomCenterV: 0.5
    )
}

/// Traiettoria risolta e indicizzata nel tempo per un'intera analisi di stabilizzazione.
public struct SolvedStabilizationSequence: Sendable {
    public let timestamps: [Double]
    public let frames: [SolvedFrameWarp]
    public let globalAutoZoom: Double
    public let meshCols: Int
    public let meshRows: Int

    /// Interpola fluidamente il warp alla marca temporale sorgente richiesta (compatibile con slow-motion / speed ramp).
    public func interpolatedWarp(at sourceTimeSeconds: Double) -> SolvedFrameWarp {
        let count = timestamps.count
        guard count > 0 else { return .identity }
        if count == 1 || sourceTimeSeconds <= timestamps[0] {
            return frames[0]
        }
        if sourceTimeSeconds >= timestamps[count - 1] {
            return frames[count - 1]
        }

        // Ricerca binaria O(log N)
        var lo = 0
        var hi = count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) >> 1
            if timestamps[mid] <= sourceTimeSeconds {
                lo = mid
            } else {
                hi = mid
            }
        }

        let t0 = timestamps[lo]
        let t1 = timestamps[hi]
        let span = max(1e-6, t1 - t0)
        let alpha = Float(max(0.0, min(1.0, (sourceTimeSeconds - t0) / span)))

        let f0 = frames[lo]
        let f1 = frames[hi]
        var h = [Float](repeating: 0, count: 9)
        for k in 0..<9 {
            h[k] = f0.invHomography[k] + (f1.invHomography[k] - f0.invHomography[k]) * alpha
        }
        let z = f0.autoZoom + (f1.autoZoom - f0.autoZoom) * alpha
        let zcu = f0.zoomCenterU + (f1.zoomCenterU - f0.zoomCenterU) * alpha
        let zcv = f0.zoomCenterV + (f1.zoomCenterV - f0.zoomCenterV) * alpha

        let mesh: [SIMD2<Float>]?
        if let m0 = f0.meshSourceUV, let m1 = f1.meshSourceUV, m0.count == m1.count {
            var blended = [SIMD2<Float>](repeating: .zero, count: m0.count)
            for i in 0..<m0.count {
                blended[i] = m0[i] + (m1[i] - m0[i]) * alpha
            }
            mesh = blended
        } else {
            mesh = f0.meshSourceUV
        }

        return SolvedFrameWarp(
            mode: f0.mode,
            invHomography: h,
            meshSourceUV: mesh,
            autoZoom: z,
            zoomCenterU: zcu,
            zoomCenterV: zcv
        )
    }
}

/// Solver cinematografico L1 (Grundmann IRLS con fattorizzazione Cholesky a banda esatta `O(N)`).
/// Calcola traiettorie statiche, lineari o paraboliche dolci con `O(N)` memoria, anti-zoom pumping e
/// Smart Auto-Zoom consapevole della porzione visibile (`R1` 16:9 vs `R2` 9:16).
public enum StabilizationTrajectorySolver {

    public static func solve(
        track: StabilizationMotionTrack,
        settings: ClipStabilization,
        visibleSourceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) -> SolvedStabilizationSequence {
        let n = track.frames.count
        let timestamps = track.frames.map(\.timestamp)
        guard n >= 2, settings.isActive else {
            return SolvedStabilizationSequence(
                timestamps: timestamps,
                frames: Array(repeating: .identity, count: n),
                globalAutoZoom: 1.0,
                meshCols: track.meshCols,
                meshRows: track.meshRows
            )
        }

        let aspect = Float(max(0.25, min(4.0, track.aspect)))
        let smooth = settings.clampedSmooth
        let strength = settings.cameraLock ? 1.0 : settings.clampedStrength
        let maxZoom = Float(settings.maxAllowedZoom)
        let rsFactor = Float(settings.clampedRollingShutter * settings.clampedStrength)
        let meshCols = track.meshCols
        let meshRows = track.meshRows
        let vCols = meshCols + 1
        let vRows = meshRows + 1
        let vCount = vCols * vRows

        let conf = track.frames.map { max(0.15, Double($0.inlierRatio)) }

        // 1) Costruzione traiettorie cumulative `M_t` (0 -> t) in spazio isotropo (unità = altezza frame) o normalizzato
        var rawTx = [Double](repeating: 0, count: n)
        var rawTy = [Double](repeating: 0, count: n)
        var rawSimX = [Double](repeating: 0, count: n)
        var rawSimY = [Double](repeating: 0, count: n)
        var rawTheta = [Double](repeating: 0, count: n)
        var rawLogS = [Double](repeating: 0, count: n)
        var rawPersp = Array(repeating: [Double](repeating: 0, count: 6), count: n)

        for t in 1..<n {
            let f = track.frames[t]
            rawTx[t] = rawTx[t - 1] + Double(f.tx)
            rawTy[t] = rawTy[t - 1] + Double(f.ty)

            // Composizione corretta del gruppo Similarity 2D in spazio isotropo (S_t = ΔS_t * S_{t-1})
            let dx = Double(f.simDx)
            let dy = Double(f.simDy)
            let dSc = exp(Double(f.simDLogScale))
            let dCo = cos(Double(f.simDTheta))
            let dSi = sin(Double(f.simDTheta))
            rawSimX[t] = dSc * (dCo * rawSimX[t - 1] - dSi * rawSimY[t - 1]) + dx
            rawSimY[t] = dSc * (dSi * rawSimX[t - 1] + dCo * rawSimY[t - 1]) + dy
            rawTheta[t] = rawTheta[t - 1] + Double(f.simDTheta)
            rawLogS[t] = rawLogS[t - 1] + Double(f.simDLogScale)

            // Residuo proiettivo con leaky decay per evitare deriva sui pan lunghi
            let decay = 0.965
            for k in 0..<6 {
                let inc = (k < f.perspRes.count) ? Double(f.perspRes[k]) : 0.0
                rawPersp[t][k] = rawPersp[t - 1][k] * decay + inc
            }
        }

        // 2) Risoluzione traiettoria target `P_t` (L1 cinematografico IRLS oppure Camera Lock)
        let refIdx = n / 2
        let targetTx = settings.cameraLock ? Array(repeating: rawTx[refIdx], count: n) : solveL1Path(raw: rawTx, weights: conf, smooth: smooth)
        let targetTy = settings.cameraLock ? Array(repeating: rawTy[refIdx], count: n) : solveL1Path(raw: rawTy, weights: conf, smooth: smooth)
        let targetSimX = settings.cameraLock ? Array(repeating: rawSimX[refIdx], count: n) : solveL1Path(raw: rawSimX, weights: conf, smooth: smooth)
        let targetSimY = settings.cameraLock ? Array(repeating: rawSimY[refIdx], count: n) : solveL1Path(raw: rawSimY, weights: conf, smooth: smooth)
        let targetTheta = settings.cameraLock ? Array(repeating: rawTheta[refIdx], count: n) : solveL1Path(raw: rawTheta, weights: conf, smooth: smooth)
        let targetLogS = settings.cameraLock ? Array(repeating: rawLogS[refIdx], count: n) : solveL1Path(raw: rawLogS, weights: conf, smooth: smooth)

        var targetPersp = Array(repeating: [Double](repeating: 0, count: 6), count: n)
        if settings.mode == .perspective {
            for k in 0..<6 {
                let col = rawPersp.map { $0[k] }
                let smoothed = settings.cameraLock ? Array(repeating: col[refIdx], count: n) : solveL1Path(raw: col, weights: conf, smooth: smooth)
                for t in 0..<n {
                    targetPersp[t][k] = smoothed[t]
                }
            }
        }

        // 3) Traiettorie locali MeshFlow (solo se modalità `.meshFlowPro`)
        var corrMeshDx: [[Float]]? = nil
        var corrMeshDy: [[Float]]? = nil
        if settings.mode == .meshFlowPro && rsFactor > 0.001 {
            var mdx = Array(repeating: [Float](repeating: 0, count: vCount), count: n)
            var mdy = Array(repeating: [Float](repeating: 0, count: vCount), count: n)
            // Ottimizzazione temporale L1 sui residui locali: rimuove wobble Rolling Shutter senza effetto gommoso né trascinamento oggetti.
            let localSmooth = min(1.0, smooth * 0.65)
            for vi in 0..<vCount {
                var seriesX = [Double](repeating: 0, count: n)
                var seriesY = [Double](repeating: 0, count: n)
                for t in 1..<n {
                    let f = track.frames[t]
                    let ix = (vi < f.meshLocalDx.count) ? Double(f.meshLocalDx[vi]) : 0.0
                    let iy = (vi < f.meshLocalDy.count) ? Double(f.meshLocalDy[vi]) : 0.0
                    seriesX[t] = seriesX[t - 1] * 0.90 + ix
                    seriesY[t] = seriesY[t - 1] * 0.90 + iy
                }
                let smoothX = solveL1Path(raw: seriesX, weights: conf, smooth: localSmooth)
                let smoothY = solveL1Path(raw: seriesY, weights: conf, smooth: localSmooth)
                for t in 0..<n {
                    let deltaX = Float((seriesX[t] - smoothX[t]) * Double(rsFactor))
                    let deltaY = Float((seriesY[t] - smoothY[t]) * Double(rsFactor))
                    mdx[t][vi] = max(-0.035, min(0.035, deltaX))
                    mdy[t][vi] = max(-0.035, min(0.035, deltaY))
                }
            }
            // Coerenza per righe Rolling Shutter (15% verso la mediana orizzontale della riga) per pulire lo shear CMOS sui pan veloci.
            var rowValues = [Float](repeating: 0, count: vCols)
            for t in 0..<n {
                for r in 0..<vRows {
                    let rowBase = r * vCols
                    for c in 0..<vCols {
                        rowValues[c] = mdx[t][rowBase + c]
                    }
                    let sorted = rowValues.sorted()
                    let rowMed = (vCols % 2 == 1) ? sorted[vCols / 2] : 0.5 * (sorted[vCols / 2 - 1] + sorted[vCols / 2])
                    for c in 0..<vCols {
                        let vi = rowBase + c
                        mdx[t][vi] = mdx[t][vi] * 0.85 + rowMed * 0.15
                    }
                }
            }
            corrMeshDx = mdx
            corrMeshDy = mdy
        }

        // 4) Costruzione matrici inverse normalizzate `[0, 1]²` + rilassamento `alpha[t]` per rispettare `croppingRatio`
        let visRect = clampedNormalizedRect(visibleSourceRect)
        let probePoints = boundaryProbePoints(in: visRect)
        let centerU = Float(visRect.midX)
        let centerV = Float(visRect.midY)

        var rawInvHomographies = Array(repeating: [Float](), count: n)
        var frameZooms = [Float](repeating: 1.0, count: n)

        for t in 0..<n {
            // W_inv(t) = M_t * P_t⁻¹ in spazio centrato isotropo, poi coniugata in [0, 1]²
            let fullH: [Float]
            switch settings.mode {
            case .translation:
                let dx = Float((rawTx[t] - targetTx[t]) * strength)
                let dy = Float((rawTy[t] - targetTy[t]) * strength)
                fullH = [1, 0, dx, 0, 1, dy, 0, 0, 1]

            case .similarity, .meshFlowPro:
                let mIso = makeSimMatrix(dx: rawSimX[t], dy: rawSimY[t], theta: rawTheta[t], logScale: rawLogS[t])
                let pX = rawSimX[t] + (targetSimX[t] - rawSimX[t]) * strength
                let pY = rawSimY[t] + (targetSimY[t] - rawSimY[t]) * strength
                let pTh = rawTheta[t] + (targetTheta[t] - rawTheta[t]) * strength
                let pLs = rawLogS[t] + (targetLogS[t] - rawLogS[t]) * strength
                let pIso = makeSimMatrix(dx: pX, dy: pY, theta: pTh, logScale: pLs)
                fullH = composeInvNormalized(mIso: mIso, pIso: pIso, aspect: aspect)

            case .perspective:
                let mSim = makeSimMatrix(dx: rawSimX[t], dy: rawSimY[t], theta: rawTheta[t], logScale: rawLogS[t])
                let mRes = makeResMatrix(rawPersp[t])
                let mFull = mul3x3D(mSim, mRes)

                let pX = rawSimX[t] + (targetSimX[t] - rawSimX[t]) * strength
                let pY = rawSimY[t] + (targetSimY[t] - rawSimY[t]) * strength
                let pTh = rawTheta[t] + (targetTheta[t] - rawTheta[t]) * strength
                let pLs = rawLogS[t] + (targetLogS[t] - rawLogS[t]) * strength
                let pSim = makeSimMatrix(dx: pX, dy: pY, theta: pTh, logScale: pLs)
                var interpRes = Array(repeating: 0.0, count: 6)
                for k in 0..<6 {
                    interpRes[k] = rawPersp[t][k] + (targetPersp[t][k] - rawPersp[t][k]) * strength
                }
                let pRes = makeResMatrix(interpRes)
                let pFull = mul3x3D(pSim, pRes)
                fullH = composeInvNormalized(mIso: mFull, pIso: pFull, aspect: aspect)
            }

            if settings.zoomEnabled {
                let reqZoom = requiredZoom(
                    invH: fullH,
                    probePoints: probePoints,
                    centerU: centerU,
                    centerV: centerV,
                    maxZoom: maxZoom + 0.35
                )
                if reqZoom <= maxZoom {
                    rawInvHomographies[t] = fullH
                    frameZooms[t] = reqZoom
                } else {
                    // Rilassa dolcemente la correzione verso identità tramite ricerca binaria così non compaiono bordi neri
                    var lo: Float = 0.0
                    var hi: Float = 1.0
                    var bestH: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
                    for _ in 0..<12 {
                        let mid = 0.5 * (lo + hi)
                        let cand = blendWithIdentity(fullH, alpha: mid)
                        if requiredZoom(invH: cand, probePoints: probePoints, centerU: centerU, centerV: centerV, maxZoom: maxZoom + 0.1) <= maxZoom {
                            bestH = cand
                            lo = mid
                        } else {
                            hi = mid
                        }
                    }
                    rawInvHomographies[t] = bestH
                    frameZooms[t] = min(maxZoom, requiredZoom(invH: bestH, probePoints: probePoints, centerU: centerU, centerV: centerV, maxZoom: maxZoom))
                }
            } else {
                rawInvHomographies[t] = fullH
                frameZooms[t] = 1.0
            }
        }

        var globalZoom: Float = settings.zoomEnabled ? min(maxZoom, max(1.0, frameZooms.max() ?? 1.0)) : 1.0

        // 5) Genera prima tutte le griglie MeshFlow (con verifica no fold-over) per includere i residui locali in `globalZoom`.
        var meshUVs = Array<[SIMD2<Float>]?>(repeating: nil, count: n)
        var baseVertsPerFrame = Array<[SIMD2<Float>]?>(repeating: nil, count: n)
        if settings.mode == .meshFlowPro, let mdx = corrMeshDx, let mdy = corrMeshDy {
            for t in 0..<n {
                let h = rawInvHomographies[t]
                var baseVerts = [SIMD2<Float>](repeating: .zero, count: vCount)
                var verts = [SIMD2<Float>](repeating: .zero, count: vCount)
                for r in 0..<vRows {
                    let v = Float(r) / Float(meshRows)
                    for c in 0..<vCols {
                        let u = Float(c) / Float(meshCols)
                        let idx = r * vCols + c
                        let basePt = applyHomography(h, u: u, v: v)
                        baseVerts[idx] = basePt
                        verts[idx] = SIMD2<Float>(basePt.x + mdx[t][idx], basePt.y + mdy[t][idx])
                    }
                }
                sanitizeMeshFoldOvers(&verts, cols: meshCols, rows: meshRows, invH: h)
                meshUVs[t] = verts
                baseVertsPerFrame[t] = baseVerts
            }

            if settings.zoomEnabled {
                for t in 0..<n {
                    guard let verts = meshUVs[t] else { continue }
                    let reqM = requiredMeshZoom(
                        verts: verts,
                        cols: meshCols,
                        rows: meshRows,
                        probePoints: probePoints,
                        centerU: centerU,
                        centerV: centerV,
                        maxZoom: maxZoom
                    )
                    if reqM > globalZoom {
                        globalZoom = min(maxZoom, reqM)
                    }
                }

                // Se a `maxZoom` la mesh esce ancora da [0.002, 0.998]², fonde verso `baseVerts` via ricerca binaria (8 iterazioni).
                for t in 0..<n {
                    guard let verts = meshUVs[t], let baseVerts = baseVertsPerFrame[t] else { continue }
                    if !meshFitsInBounds(
                        verts: verts,
                        cols: meshCols,
                        rows: meshRows,
                        probePoints: probePoints,
                        centerU: centerU,
                        centerV: centerV,
                        zoom: globalZoom
                    ) {
                        var lo: Float = 0.0
                        var hi: Float = 1.0
                        var bestVerts = baseVerts
                        for _ in 0..<8 {
                            let mid = 0.5 * (lo + hi)
                            var cand = [SIMD2<Float>](repeating: .zero, count: vCount)
                            for i in 0..<vCount {
                                cand[i] = baseVerts[i] + (verts[i] - baseVerts[i]) * mid
                            }
                            if meshFitsInBounds(
                                verts: cand,
                                cols: meshCols,
                                rows: meshRows,
                                probePoints: probePoints,
                                centerU: centerU,
                                centerV: centerV,
                                zoom: globalZoom
                            ) {
                                bestVerts = cand
                                lo = mid
                            } else {
                                hi = mid
                            }
                        }
                        sanitizeMeshFoldOvers(&bestVerts, cols: meshCols, rows: meshRows, invH: rawInvHomographies[t])
                        meshUVs[t] = bestVerts
                    }
                }
            }
        }

        // 6) Assembla la sequenza finale di frame risolti
        var solvedFrames: [SolvedFrameWarp] = []
        solvedFrames.reserveCapacity(n)
        for t in 0..<n {
            solvedFrames.append(SolvedFrameWarp(
                mode: settings.mode,
                invHomography: rawInvHomographies[t],
                meshSourceUV: meshUVs[t],
                autoZoom: globalZoom,
                zoomCenterU: centerU,
                zoomCenterV: centerV
            ))
        }

        return SolvedStabilizationSequence(
            timestamps: timestamps,
            frames: solvedFrames,
            globalAutoZoom: Double(globalZoom),
            meshCols: meshCols,
            meshRows: meshRows
        )
    }

    // MARK: - L1 Cinematographic IRLS Banded Solver (O(N))

    /// Minimizza `∑ w_data (p_t - c_t)² + λ1 ∑ |D1 p| + λ2 ∑ |D2 p| + λ3 ∑ |D3 p|` via 8 iterazioni IRLS
    /// risolvendo il sistema simmetrico a banda 3 con fattorizzazione Cholesky esatta in puro Swift.
    private static func solveL1Path(raw: [Double], weights: [Double], smooth: Double) -> [Double] {
        let n = raw.count
        guard n >= 4 else { return raw }

        let s = max(0.0, min(1.0, smooth))
        let lambda1 = 12.0 * pow(10.0, s * 1.45) // tratti statici
        let lambda2 = 40.0 * pow(10.0, s * 1.65) // pan a velocità costante
        let lambda3 = 60.0 * pow(10.0, s * 1.85) // curve paraboliche morbide
        let eps = 1e-4

        var path = raw
        // Lower-band matrix storage: bw = 3 -> band[i * 4 + (i - j)] for 0 <= i - j <= 3
        let strideW = 4

        for _ in 0..<8 {
            var ab = [Double](repeating: 0, count: n * strideW)
            var rhs = [Double](repeating: 0, count: n)

            @inline(__always)
            func addSym(_ r: Int, _ c: Int, _ val: Double) {
                let lo = r >= c ? r : c
                let hi = r >= c ? c : r
                let d = lo - hi
                if d < strideW {
                    ab[lo * strideW + d] += val
                }
            }

            // Termine fedeltà dati
            for t in 0..<n {
                let w = max(0.05, weights[t])
                ab[t * strideW] += w
                rhs[t] += w * raw[t]
            }

            // D1: p[t+1] - p[t]
            if n >= 2 {
                for t in 0..<(n - 1) {
                    let g = abs(path[t + 1] - path[t])
                    let w = lambda1 / max(g, eps)
                    addSym(t, t, w)
                    addSym(t + 1, t + 1, w)
                    addSym(t + 1, t, -w)
                }
            }

            // D2: p[t+2] - 2 p[t+1] + p[t]
            if n >= 3 {
                let coeffs = [1.0, -2.0, 1.0]
                for t in 0..<(n - 2) {
                    let g = abs(path[t + 2] - 2.0 * path[t + 1] + path[t])
                    let w = lambda2 / max(g, eps)
                    for i in 0..<3 {
                        for j in 0...i {
                            addSym(t + i, t + j, w * coeffs[i] * coeffs[j])
                        }
                    }
                }
            }

            // D3: p[t+3] - 3 p[t+2] + 3 p[t+1] - p[t]
            if n >= 4 {
                let coeffs = [-1.0, 3.0, -3.0, 1.0]
                for t in 0..<(n - 3) {
                    let g = abs(path[t + 3] - 3.0 * path[t + 2] + 3.0 * path[t + 1] - path[t])
                    let w = lambda3 / max(g, eps)
                    for i in 0..<4 {
                        for j in 0...i {
                            addSym(t + i, t + j, w * coeffs[i] * coeffs[j])
                        }
                    }
                }
            }

            guard let solved = solveBandedCholesky(ab: ab, rhs: rhs, n: n, bw: 3) else {
                break
            }
            path = solved
        }
        return path
    }

    private static func solveBandedCholesky(ab: [Double], rhs: [Double], n: Int, bw: Int) -> [Double]? {
        let w = bw + 1
        var lMat = [Double](repeating: 0, count: n * w)

        for i in 0..<n {
            let jStart = max(0, i - bw)
            for j in jStart...i {
                var sum = ab[i * w + (i - j)]
                let kStart = max(0, i - bw)
                if kStart < j {
                    for k in kStart..<j {
                        sum -= lMat[i * w + (i - k)] * lMat[j * w + (j - k)]
                    }
                }
                if i == j {
                    guard sum > 1e-12 && sum.isFinite else { return nil }
                    lMat[i * w] = sqrt(sum)
                } else {
                    lMat[i * w + (i - j)] = sum / lMat[j * w]
                }
            }
        }

        // Forward substitution: L * y = rhs
        var y = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var sum = rhs[i]
            let jStart = max(0, i - bw)
            if jStart < i {
                for j in jStart..<i {
                    sum -= lMat[i * w + (i - j)] * y[j]
                }
            }
            y[i] = sum / lMat[i * w]
        }

        // Back substitution: L^T * x = y
        var x = [Double](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = y[i]
            let jEnd = min(n - 1, i + bw)
            if i < jEnd {
                for j in (i + 1)...jEnd {
                    sum -= lMat[j * w + (j - i)] * x[j]
                }
            }
            x[i] = sum / lMat[i * w]
        }
        return x
    }

    private static func fastGaussianSmooth(_ series: [Double], radius: Int) -> [Double] {
        let n = series.count
        guard n > 2, radius >= 1 else { return series }
        let sigma = max(0.8, Double(radius) * 0.5)
        var kernel = [Double](repeating: 0, count: radius * 2 + 1)
        var kSum = 0.0
        for i in -radius...radius {
            let v = exp(-(Double(i * i)) / (2.0 * sigma * sigma))
            kernel[i + radius] = v
            kSum += v
        }
        for i in 0..<kernel.count { kernel[i] /= kSum }

        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var acc = 0.0
            for k in -radius...radius {
                let idx = max(0, min(n - 1, i + k))
                acc += series[idx] * kernel[k + radius]
            }
            out[i] = acc
        }
        return out
    }

    // MARK: - Matrix & Auto-Crop Helpers

    private static func makeSimMatrix(dx: Double, dy: Double, theta: Double, logScale: Double) -> [Double] {
        let sc = exp(max(-0.5, min(0.5, logScale)))
        let co = cos(theta)
        let si = sin(theta)
        return [
            sc * co, -sc * si, dx,
            sc * si,  sc * co, dy,
            0,        0,       1
        ]
    }

    private static func makeResMatrix(_ res: [Double]) -> [Double] {
        guard res.count >= 6 else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        return [
            1.0 + max(-0.12, min(0.12, res[0])), max(-0.12, min(0.12, res[1])), 0,
            max(-0.12, min(0.12, res[2])),       1.0 + max(-0.12, min(0.12, res[3])), 0,
            max(-0.08, min(0.08, res[4])),       max(-0.08, min(0.08, res[5])), 1
        ]
    }

    private static func composeInvNormalized(mIso: [Double], pIso: [Double], aspect: Float) -> [Float] {
        guard let pInv = invert3x3D(pIso) else {
            return [1, 0, 0, 0, 1, 0, 0, 0, 1]
        }
        let wIso = mul3x3D(mIso, pInv)
        let a = Double(aspect)
        // normToIso: u_iso = a*u - 0.5*a, v_iso = v - 0.5
        let toIso: [Double] = [a, 0, -0.5 * a, 0, 1, -0.5, 0, 0, 1]
        let toNorm: [Double] = [1.0 / a, 0, 0.5, 0, 1, 0.5, 0, 0, 1]
        let wNorm = mul3x3D(mul3x3D(toNorm, wIso), toIso)
        guard abs(wNorm[8]) > 1e-8 else { return [1, 0, 0, 0, 1, 0, 0, 0, 1] }
        let out = wNorm.map { Float($0 / wNorm[8]) }
        if out.contains(where: { !$0.isFinite }) {
            return [1, 0, 0, 0, 1, 0, 0, 0, 1]
        }
        return out
    }

    private static func blendWithIdentity(_ h: [Float], alpha: Float) -> [Float] {
        let id: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        return (0..<9).map { id[$0] + (h[$0] - id[$0]) * alpha }
    }

    private static func applyHomography(_ h: [Float], u: Float, v: Float) -> SIMD2<Float> {
        let den = h[6] * u + h[7] * v + h[8]
        if abs(den) < 1e-6 { return SIMD2<Float>(u, v) }
        return SIMD2<Float>((h[0] * u + h[1] * v + h[2]) / den, (h[3] * u + h[4] * v + h[5]) / den)
    }

    private static func clampedNormalizedRect(_ r: CGRect) -> CGRect {
        let x0 = max(0.0, min(0.95, r.minX))
        let y0 = max(0.0, min(0.95, r.minY))
        let x1 = max(x0 + 0.05, min(1.0, r.maxX))
        let y1 = max(y0 + 0.05, min(1.0, r.maxY))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private static func boundaryProbePoints(in r: CGRect) -> [SIMD2<Float>] {
        let x0 = Float(r.minX), x1 = Float(r.maxX), xm = Float(r.midX)
        let y0 = Float(r.minY), y1 = Float(r.maxY), ym = Float(r.midY)
        return [
            SIMD2<Float>(x0, y0), SIMD2<Float>(xm, y0), SIMD2<Float>(x1, y0),
            SIMD2<Float>(x0, ym),                       SIMD2<Float>(x1, ym),
            SIMD2<Float>(x0, y1), SIMD2<Float>(xm, y1), SIMD2<Float>(x1, y1)
        ]
    }

    private static func requiredZoom(invH: [Float], probePoints: [SIMD2<Float>], centerU: Float, centerV: Float, maxZoom: Float) -> Float {
        func fits(_ z: Float) -> Bool {
            let invZ = 1.0 / max(1.0, z)
            for p in probePoints {
                let u = centerU + (p.x - centerU) * invZ
                let v = centerV + (p.y - centerV) * invZ
                let s = applyHomography(invH, u: u, v: v)
                if s.x < 0.002 || s.x > 0.998 || s.y < 0.002 || s.y > 0.998 {
                    return false
                }
            }
            return true
        }
        if fits(1.0) { return 1.0 }
        var lo: Float = 1.0
        var hi: Float = maxZoom
        if !fits(hi) { return hi }
        for _ in 0..<14 {
            let mid = 0.5 * (lo + hi)
            if fits(mid) {
                hi = mid
            } else {
                lo = mid
            }
        }
        return hi
    }

    private static func sampleMeshUV(verts: [SIMD2<Float>], cols: Int, rows: Int, u: Float, v: Float) -> SIMD2<Float> {
        let gx = max(0.0, min(1.0, u)) * Float(cols)
        let gy = max(0.0, min(1.0, v)) * Float(rows)
        let c0 = max(0, min(cols - 1, Int(floor(gx))))
        let r0 = max(0, min(rows - 1, Int(floor(gy))))
        let fx = gx - Float(c0)
        let fy = gy - Float(r0)
        let vCols = cols + 1
        let p00 = verts[r0 * vCols + c0]
        let p10 = verts[r0 * vCols + c0 + 1]
        let p01 = verts[(r0 + 1) * vCols + c0]
        let p11 = verts[(r0 + 1) * vCols + c0 + 1]
        let top = p00 + (p10 - p00) * fx
        let bot = p01 + (p11 - p01) * fx
        return top + (bot - top) * fy
    }

    private static func meshFitsInBounds(
        verts: [SIMD2<Float>],
        cols: Int,
        rows: Int,
        probePoints: [SIMD2<Float>],
        centerU: Float,
        centerV: Float,
        zoom: Float
    ) -> Bool {
        let invZ = 1.0 / max(1.0, zoom)
        for p in probePoints {
            let u = centerU + (p.x - centerU) * invZ
            let v = centerV + (p.y - centerV) * invZ
            let s = sampleMeshUV(verts: verts, cols: cols, rows: rows, u: u, v: v)
            if s.x < 0.002 || s.x > 0.998 || s.y < 0.002 || s.y > 0.998 {
                return false
            }
        }
        return true
    }

    private static func requiredMeshZoom(
        verts: [SIMD2<Float>],
        cols: Int,
        rows: Int,
        probePoints: [SIMD2<Float>],
        centerU: Float,
        centerV: Float,
        maxZoom: Float
    ) -> Float {
        if meshFitsInBounds(verts: verts, cols: cols, rows: rows, probePoints: probePoints, centerU: centerU, centerV: centerV, zoom: 1.0) {
            return 1.0
        }
        var lo: Float = 1.0
        var hi: Float = maxZoom
        if !meshFitsInBounds(verts: verts, cols: cols, rows: rows, probePoints: probePoints, centerU: centerU, centerV: centerV, zoom: hi) {
            return hi
        }
        for _ in 0..<14 {
            let mid = 0.5 * (lo + hi)
            if meshFitsInBounds(verts: verts, cols: cols, rows: rows, probePoints: probePoints, centerU: centerU, centerV: centerV, zoom: mid) {
                hi = mid
            } else {
                lo = mid
            }
        }
        return hi
    }

    /// Verifica che nessuna cella della mesh abbia area orientata negativa (anti fold-over).
    private static func sanitizeMeshFoldOvers(_ verts: inout [SIMD2<Float>], cols: Int, rows: Int, invH: [Float]) {
        let vCols = cols + 1
        var baseVerts: [SIMD2<Float>]? = nil

        for _ in 0..<5 {
            var hasFlip = false
            for r in 0..<rows {
                for c in 0..<cols {
                    let p00 = verts[r * vCols + c]
                    let p10 = verts[r * vCols + c + 1]
                    let p01 = verts[(r + 1) * vCols + c]
                    let p11 = verts[(r + 1) * vCols + c + 1]
                    let area1 = (p10.x - p00.x) * (p01.y - p00.y) - (p10.y - p00.y) * (p01.x - p00.x)
                    let area2 = (p10.x - p11.x) * (p01.y - p11.y) - (p10.y - p11.y) * (p01.x - p11.x)
                    if area1 <= 1e-6 || area2 >= -1e-6 {
                        hasFlip = true
                        break
                    }
                }
                if hasFlip { break }
            }
            if !hasFlip { return }

            if baseVerts == nil {
                var bv = [SIMD2<Float>](repeating: .zero, count: verts.count)
                for r in 0...rows {
                    let v = Float(r) / Float(rows)
                    for c in 0...cols {
                        let u = Float(c) / Float(cols)
                        bv[r * vCols + c] = applyHomography(invH, u: u, v: v)
                    }
                }
                baseVerts = bv
            }
            if let bv = baseVerts {
                for i in 0..<verts.count {
                    verts[i] = bv[i] + (verts[i] - bv[i]) * 0.5
                }
            }
        }
    }

    private static func mul3x3D(_ a: [Double], _ b: [Double]) -> [Double] {
        var c = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for col in 0..<3 {
                c[r * 3 + col] = a[r * 3] * b[col] + a[r * 3 + 1] * b[3 + col] + a[r * 3 + 2] * b[6 + col]
            }
        }
        return c
    }

    private static func invert3x3D(_ m: [Double]) -> [Double]? {
        let a = m[0], b = m[1], c = m[2]
        let d = m[3], e = m[4], f = m[5]
        let g = m[6], h = m[7], i = m[8]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-10 else { return nil }
        let inv = 1.0 / det
        return [
            (e * i - f * h) * inv, (c * h - b * i) * inv, (b * f - c * e) * inv,
            (f * g - d * i) * inv, (a * i - c * g) * inv, (c * d - a * f) * inv,
            (d * h - e * g) * inv, (b * g - a * h) * inv, (a * e - b * d) * inv
        ]
    }
}
