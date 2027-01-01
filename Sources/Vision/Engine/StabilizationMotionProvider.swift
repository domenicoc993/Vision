import Foundation
import AVFoundation
import CoreImage
import CoreVideo
import CoreMedia
import AppleVisionBridge
import Accelerate
import simd

/// Campione di moto inter-frame in coordinate normalizzate `[0, 1]²` (top-down, indipendente da proxy/4K).
public struct StabilizationMotionFrame: Codable, Sendable {
    /// Timestamp sorgente del frame (secondi).
    public var timestamp: Double
    /// Traslazione 2-DoF `prev -> curr` in unità normalizzate `[0, 1]`.
    public var tx: Float
    public var ty: Float
    /// Incremento Similarity 4-DoF `prev -> curr` in spazio centrato isotropo (unità = altezza frame).
    public var simDx: Float
    public var simDy: Float
    public var simDTheta: Float
    public var simDLogScale: Float
    /// Residuo proiettivo locale di `R = S⁻¹ · H` (`[r00-1, r01, r10, r11-1, r20, r21]` clamped).
    public var perspRes: [Float]
    /// Residui locali per-vertice MeshFlow (`(meshCols+1)*(meshRows+1)` = 170 float) in unità normalizzate `[0, 1]`.
    public var meshLocalDx: [Float]
    public var meshLocalDy: [Float]
    /// Confidenza del frame (`0...1` ratio inlier RANSAC).
    public var inlierRatio: Float

    public init(
        timestamp: Double,
        tx: Float = 0,
        ty: Float = 0,
        simDx: Float = 0,
        simDy: Float = 0,
        simDTheta: Float = 0,
        simDLogScale: Float = 0,
        perspRes: [Float] = [0, 0, 0, 0, 0, 0],
        meshLocalDx: [Float] = Array(repeating: 0, count: 170),
        meshLocalDy: [Float] = Array(repeating: 0, count: 170),
        inlierRatio: Float = 1.0
    ) {
        self.timestamp = timestamp
        self.tx = tx
        self.ty = ty
        self.simDx = simDx
        self.simDy = simDy
        self.simDTheta = simDTheta
        self.simDLogScale = simDLogScale
        self.perspRes = perspRes
        self.meshLocalDx = meshLocalDx
        self.meshLocalDy = meshLocalDy
        self.inlierRatio = inlierRatio
    }
}

/// Traccia di moto completa per un segmento sorgente (salvabile su disco in formato binario `.vstab`).
public struct StabilizationMotionTrack: Codable, Sendable {
    public var version: Int
    public var providerIdentifier: String
    public var sourceFingerprint: String
    public var rangeStartSeconds: Double
    public var rangeEndSeconds: Double
    public var fps: Double
    public var orientedWidth: Int
    public var orientedHeight: Int
    public var meshCols: Int
    public var meshRows: Int
    public var frames: [StabilizationMotionFrame]

    public var aspect: Double {
        guard orientedHeight > 0 else { return 16.0 / 9.0 }
        return Double(orientedWidth) / Double(orientedHeight)
    }

    public init(
        version: Int = 1,
        providerIdentifier: String,
        sourceFingerprint: String,
        rangeStartSeconds: Double,
        rangeEndSeconds: Double,
        fps: Double,
        orientedWidth: Int,
        orientedHeight: Int,
        meshCols: Int = 16,
        meshRows: Int = 9,
        frames: [StabilizationMotionFrame]
    ) {
        self.version = version
        self.providerIdentifier = providerIdentifier
        self.sourceFingerprint = sourceFingerprint
        self.rangeStartSeconds = rangeStartSeconds
        self.rangeEndSeconds = rangeEndSeconds
        self.fps = fps
        self.orientedWidth = orientedWidth
        self.orientedHeight = orientedHeight
        self.meshCols = meshCols
        self.meshRows = meshRows
        self.frames = frames
    }
}

/// Errori di analisi moto video.
public enum StabilizationError: LocalizedError {
    case sourceMissing(String)
    case noVideoTrack(String)
    case readerFailed(String)
    case insufficientFrames
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let name):
            return "File sorgente video non trovato per \"\(name)\"."
        case .noVideoTrack(let name):
            return "Nessuna traccia video leggibile in \"\(name)\"."
        case .readerFailed(let msg):
            return "Analisi stabilizzazione fallita: \(msg)"
        case .insufficientFrames:
            return "Clip troppo breve per la stabilizzazione (servono almeno 2 frame)."
        case .cancelled:
            return "Analisi stabilizzazione annullata."
        }
    }
}

/// Interfaccia estensibile per fornitori di moto camera: oggi pixel/optical-flow,
/// domani plug-in diretto per metadati gyro (es. Lumix firmware hack / GPMF).
public protocol StabilizationMotionProvider: Sendable {
    var providerIdentifier: String { get }
    func analyzeMotion(
        assetURL: URL,
        sourceFingerprint: String,
        startSeconds: Double,
        endSeconds: Double,
        orientationRadians: Double,
        shouldCancel: @escaping @Sendable () -> Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> StabilizationMotionTrack
}

/// Provider pixel-based ad alta precisione:
/// Apple Vision `VNGenerateOpticalFlowRequest` (High accuracy) fuso con Pyramidal KLT Forward-Backward (`16×9` Shi-Tomasi stratificato)
/// + esclusione automatica soggetti in primo piano (`VNGeneratePersonSegmentationRequest`) + RANSAC multi-modello + MeshFlow ASAP.
public final class PixelOpticalFlowMotionProvider: StabilizationMotionProvider, @unchecked Sendable {
    public let providerIdentifier = "pixel_dense_of_person_mask_v2"

    public static let meshCols = 16
    public static let meshRows = 9
    private static let vertexCols = meshCols + 1 // 17
    private static let vertexRows = meshRows + 1 // 10
    private static let vertexCount = vertexCols * vertexRows // 170
    private static let targetAnalysisWidth = 960
    private static let pyramidLevels = 4
    private static let kltHalfWin = 3
    private static let kltIterations = 10
    private static let fbErrorThreshold: Float = 1.15
    private static let personMaskCoverageLimit: Float = 0.72
    private static let personMaskThreshold: UInt8 = 140

    public init() {}

    private struct GrayFrame {
        let width: Int
        let height: Int
        let data: [Float]
    }

    private struct PersonMask {
        let width: Int
        let height: Int
        let data: [UInt8]
        let coverageRatio: Float

        var shouldFilterForeground: Bool {
            width > 4 && height > 4 && coverageRatio < personMaskCoverageLimit
        }

        func isForeground(u: Float, v: Float) -> Bool {
            guard shouldFilterForeground else { return false }
            let x = max(0, min(width - 1, Int(u * Float(width))))
            let y = max(0, min(height - 1, Int(v * Float(height))))
            return data[y * width + x] >= personMaskThreshold
        }
    }

    private struct Correspondence {
        let x0: Float // px nella frame scalata [0, w)
        let y0: Float
        let x1: Float
        let y1: Float
    }

    public func analyzeMotion(
        assetURL: URL,
        sourceFingerprint: String,
        startSeconds: Double,
        endSeconds: Double,
        orientationRadians: Double,
        shouldCancel: @escaping @Sendable () -> Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> StabilizationMotionTrack {
        let asset = AVURLAsset(url: assetURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw StabilizationError.noVideoTrack(assetURL.lastPathComponent)
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let safeFPS = (nominalFPS.isFinite && nominalFPS > 1.0) ? nominalFPS : 25.0

        let orientInfo = Self.computeOrientationTransform(
            srcSize: naturalSize,
            preferredTransform: preferredTransform,
            orientationRadians: orientationRadians
        )
        let orientedW = max(2, Int(orientInfo.size.width.rounded()))
        let orientedH = max(2, Int(orientInfo.size.height.rounded()))

        // Scala larghezza a ~640 px (pari) per basso consumo RAM su macchine 8-16 GB mantenendo massima precisione sub-pixel.
        let scale = min(1.0, Double(Self.targetAnalysisWidth) / Double(orientedW))
        let analysisW = max(64, (Int((Double(orientedW) * scale).rounded()) / 2) * 2)
        let analysisH = max(64, (Int((Double(orientedH) * scale).rounded()) / 2) * 2)

        let reader = try AVAssetReader(asset: asset)
        let rangeDur = max(0.08, endSeconds - startSeconds)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: max(0.0, startSeconds), preferredTimescale: 60000),
            duration: CMTime(seconds: rangeDur, preferredTimescale: 60000)
        )

        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw StabilizationError.readerFailed("Impossibile aggiungere output video.")
        }
        reader.add(output)

        guard reader.startReading() else {
            throw StabilizationError.readerFailed(reader.error?.localizedDescription ?? "errore avvio lettura.")
        }

        let estimatedFrames = max(2.0, rangeDur * safeFPS)
        var motionFrames: [StabilizationMotionFrame] = []
        motionFrames.reserveCapacity(Int(estimatedFrames) + 4)

        var prevPB: CVPixelBuffer? = nil
        var prevPyramid: [GrayFrame]? = nil
        var prevPersonMask: PersonMask? = nil
        var frameIdx = 0
        var lastReported = -1.0

        let poolAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: analysisW,
            kCVPixelBufferHeightKey as String: analysisH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, poolAttrs as CFDictionary, &pool)

        while reader.status == .reading {
            if shouldCancel() {
                reader.cancelReading()
                throw StabilizationError.cancelled
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                break
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let ts = CMTimeGetSeconds(pts)
            guard let rawPB = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }

            guard let scaledPB = Self.renderOrientedScaledBGRA(
                srcBuffer: rawPB,
                ciOrient: orientInfo.ciTransform,
                orientedSize: orientInfo.size,
                targetW: analysisW,
                targetH: analysisH,
                pool: pool
            ) else { continue }

            let gray = Self.extractLuminance(from: scaledPB, width: analysisW, height: analysisH)
            let currPyramid = Self.buildPyramid(base: gray, levels: Self.pyramidLevels)
            let currPersonMask: PersonMask?
            if frameIdx % 2 == 0 {
                currPersonMask = Self.extractPersonMask(from: scaledPB)
            } else {
                currPersonMask = prevPersonMask
            }

            if frameIdx == 0 {
                motionFrames.append(StabilizationMotionFrame(timestamp: ts))
            } else if let pPrevPB = prevPB, let pPrevPyr = prevPyramid {
                let mf = Self.estimateMotionFrame(
                    timestamp: ts,
                    prevPB: pPrevPB,
                    currPB: scaledPB,
                    prevPyramid: pPrevPyr,
                    currPyramid: currPyramid,
                    personMask: prevPersonMask,
                    width: analysisW,
                    height: analysisH
                )
                motionFrames.append(mf)
            }

            prevPB = scaledPB
            prevPyramid = currPyramid
            prevPersonMask = currPersonMask
            frameIdx += 1

            let frac = min(0.98, Double(frameIdx) / estimatedFrames)
            if frac - lastReported >= 0.03 {
                lastReported = frac
                progress(frac)
            }
        }

        if reader.status == .failed {
            throw StabilizationError.readerFailed(reader.error?.localizedDescription ?? "lettura interrotta.")
        }
        guard motionFrames.count >= 2 else {
            throw StabilizationError.insufficientFrames
        }

        progress(1.0)
        return StabilizationMotionTrack(
            version: 1,
            providerIdentifier: providerIdentifier,
            sourceFingerprint: sourceFingerprint,
            rangeStartSeconds: startSeconds,
            rangeEndSeconds: endSeconds,
            fps: safeFPS,
            orientedWidth: orientedW,
            orientedHeight: orientedH,
            meshCols: Self.meshCols,
            meshRows: Self.meshRows,
            frames: motionFrames
        )
    }

    // MARK: - Frame Orientation & Scaling

    private static func computeOrientationTransform(
        srcSize: CGSize,
        preferredTransform: CGAffineTransform,
        orientationRadians: Double
    ) -> (ciTransform: CGAffineTransform, size: CGSize) {
        var tlTransform = preferredTransform
        if orientationRadians != 0 {
            tlTransform = tlTransform.concatenating(CGAffineTransform(rotationAngle: CGFloat(orientationRadians)))
        }
        let orientedTLRect = CGRect(origin: .zero, size: srcSize).applying(tlTransform)
        let normTL = CGAffineTransform(translationX: -orientedTLRect.origin.x, y: -orientedTLRect.origin.y)
        tlTransform = tlTransform.concatenating(normTL)

        let orientedSize = orientedTLRect.size
        let toTopLeft = CGAffineTransform(translationX: 0, y: srcSize.height).scaledBy(x: 1, y: -1)
        let backToBottomLeft = CGAffineTransform(translationX: 0, y: orientedSize.height).scaledBy(x: 1, y: -1)
        let ciOrient = toTopLeft.concatenating(tlTransform).concatenating(backToBottomLeft)
        return (ciOrient, orientedSize)
    }

    private static func renderOrientedScaledBGRA(
        srcBuffer: CVPixelBuffer,
        ciOrient: CGAffineTransform,
        orientedSize: CGSize,
        targetW: Int,
        targetH: Int,
        pool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        var outPB: CVPixelBuffer?
        if let pool = pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
        }
        if outPB == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: targetW,
                kCVPixelBufferHeightKey as String: targetH,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            CVPixelBufferCreate(nil, targetW, targetH, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &outPB)
        }
        guard let dst = outPB else { return nil }

        let img = LUTEngine.makeUnColorManagedImage(cvPixelBuffer: srcBuffer)
            .transformed(by: ciOrient)
        let sx = CGFloat(targetW) / max(1.0, orientedSize.width)
        let sy = CGFloat(targetH) / max(1.0, orientedSize.height)
        let scaled = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        let bounds = CGRect(x: 0, y: 0, width: targetW, height: targetH)
        LUTEngine.unColorManagedCIContext.render(scaled, to: dst, bounds: bounds, colorSpace: nil)
        return dst
    }

    private static func extractLuminance(from pb: CVPixelBuffer, width: Int, height: Int) -> GrayFrame {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }

        var luma = [Float](repeating: 0, count: width * height)
        guard let base = CVPixelBufferGetBaseAddress(pb) else {
            return GrayFrame(width: width, height: height, data: luma)
        }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let rowOff = y * bpr
            let dstRow = y * width
            for x in 0..<width {
                let p = rowOff + x * 4
                let b = Float(ptr[p])
                let g = Float(ptr[p + 1])
                let r = Float(ptr[p + 2])
                luma[dstRow + x] = 0.299 * r + 0.587 * g + 0.114 * b
            }
        }
        return GrayFrame(width: width, height: height, data: luma)
    }

    private static func buildPyramid(base: GrayFrame, levels: Int) -> [GrayFrame] {
        var pyr: [GrayFrame] = [base]
        for _ in 1..<levels {
            let prev = pyr[pyr.count - 1]
            let nw = max(16, prev.width / 2)
            let nh = max(16, prev.height / 2)
            var next = [Float](repeating: 0, count: nw * nh)
            for y in 0..<nh {
                let sy = min(prev.height - 2, y * 2)
                for x in 0..<nw {
                    let sx = min(prev.width - 2, x * 2)
                    // 2x2 box downsample seguito da peso centrale leggero (veloce e anti-aliasing).
                    let v00 = prev.data[sy * prev.width + sx]
                    let v10 = prev.data[sy * prev.width + sx + 1]
                    let v01 = prev.data[(sy + 1) * prev.width + sx]
                    let v11 = prev.data[(sy + 1) * prev.width + sx + 1]
                    next[y * nw + x] = 0.25 * (v00 + v10 + v01 + v11)
                }
            }
            pyr.append(GrayFrame(width: nw, height: nh, data: next))
        }
        return pyr
    }

    // MARK: - Foreground Person Segmentation Mask

    private static func extractPersonMask(from pb: CVPixelBuffer) -> PersonMask? {
        guard let maskPB = VisionBridgeCreatePersonMask(pb) else {
            return nil
        }
        let mw = CVPixelBufferGetWidth(maskPB)
        let mh = CVPixelBufferGetHeight(maskPB)
        guard mw > 4, mh > 4 else { return nil }

        CVPixelBufferLockBaseAddress(maskPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(maskPB, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(maskPB) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(maskPB)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        var data = [UInt8](repeating: 0, count: mw * mh)
        var fgCount = 0
        for y in 0..<mh {
            let srcRow = y * bpr
            let dstRow = y * mw
            for x in 0..<mw {
                let v = ptr[srcRow + x]
                data[dstRow + x] = v
                if v >= personMaskThreshold {
                    fgCount += 1
                }
            }
        }
        let coverage = Float(fgCount) / Float(max(1, mw * mh))
        return PersonMask(width: mw, height: mh, data: data, coverageRatio: coverage)
    }

    // MARK: - Core Motion Estimation (Vision High Dense OF + KLT FB + Person Mask + Multi-Model RANSAC + MeshFlow)

    private static func estimateMotionFrame(
        timestamp: Double,
        prevPB: CVPixelBuffer,
        currPB: CVPixelBuffer,
        prevPyramid: [GrayFrame],
        currPyramid: [GrayFrame],
        personMask: PersonMask?,
        width: Int,
        height: Int
    ) -> StabilizationMotionFrame {
        let wF = Float(width)
        let hF = Float(height)
        let aspect = wF / hF
        let invW = 1.0 / wF
        let invH = 1.0 / hF

        let basePrev = prevPyramid[0]
        let corners = detectStratifiedCorners(in: basePrev, cols: meshCols, rows: meshRows, perCell: 3)

        var matches: [Correspondence] = []
        matches.reserveCapacity(corners.count + meshCols * meshRows)
        var kltCellCounts = [Int](repeating: 0, count: meshCols * meshRows)

        for pt in corners {
            if let mask = personMask, mask.isForeground(u: pt.x * invW, v: pt.y * invH) {
                continue
            }
            guard let fwd = trackPyramidalLK(prevPyramid: prevPyramid, currPyramid: currPyramid, x: pt.x, y: pt.y),
                  let bwd = trackPyramidalLK(prevPyramid: currPyramid, currPyramid: prevPyramid, x: fwd.x, y: fwd.y) else {
                continue
            }
            let fbErr = hypot(bwd.x - pt.x, bwd.y - pt.y)
            if fbErr <= fbErrorThreshold && fwd.x >= 2 && fwd.x < Float(width - 2) && fwd.y >= 2 && fwd.y < Float(height - 2) {
                matches.append(Correspondence(x0: pt.x, y0: pt.y, x1: fwd.x, y1: fwd.y))
                let cc = max(0, min(meshCols - 1, Int(pt.x * invW * Float(meshCols))))
                let cr = max(0, min(meshRows - 1, Int(pt.y * invH * Float(meshRows))))
                kltCellCounts[cr * meshCols + cc] += 1
            }
        }

        // Fusione primaria con Apple Vision Dense Optical Flow (High accuracy) filtrato dalla maschera foreground.
        let visionMatches = sampleVisionOpticalFlow(
            prevPB: prevPB,
            currPB: currPB,
            prevBase: prevPyramid[0],
            currBase: currPyramid[0],
            personMask: personMask,
            width: width,
            height: height
        )
        for vm in visionMatches {
            let cc = max(0, min(meshCols - 1, Int(vm.x0 * invW * Float(meshCols))))
            let cr = max(0, min(meshRows - 1, Int(vm.y0 * invH * Float(meshRows))))
            if kltCellCounts[cr * meshCols + cc] < 2 || matches.count < 120 {
                matches.append(vm)
            }
        }

        guard matches.count >= 4 else {
            return StabilizationMotionFrame(timestamp: timestamp, inlierRatio: 0.0)
        }

        // Spazio centrato isotropo (unità = altezza frame): u_iso = (u - 0.5) * aspect, v_iso = (v - 0.5)
        let srcIso = matches.map { SIMD2<Float>(($0.x0 * invW - 0.5) * aspect, $0.y0 * invH - 0.5) }
        let dstIso = matches.map { SIMD2<Float>(($0.x1 * invW - 0.5) * aspect, $0.y1 * invH - 0.5) }

        // 1) RANSAC Similarity 4-DoF
        let simResult = fitSimilarityRANSAC(src: srcIso, dst: dstIso, threshold: 0.010, iterations: 100)
        let sim = simResult.model
        let inliers = simResult.inliers
        let inlierRatio = Float(inliers.count) / Float(max(1, matches.count))

        // 2) Translation 2-DoF robusta (mediana sugli inlier in coordinate normalizzate [0, 1])
        var dxs: [Float] = []
        var dys: [Float] = []
        let activeIdx = inliers.count >= 4 ? inliers : Array(0..<matches.count)
        dxs.reserveCapacity(activeIdx.count)
        dys.reserveCapacity(activeIdx.count)
        for idx in activeIdx {
            dxs.append((matches[idx].x1 - matches[idx].x0) * invW)
            dys.append((matches[idx].y1 - matches[idx].y0) * invH)
        }
        let tx = median(dxs)
        let ty = median(dys)

        // 3) RANSAC Perspective Homography 8-DoF + decomposizione S⁻¹ · H per evitare esplosioni sui pan lunghi
        var perspRes: [Float] = [0, 0, 0, 0, 0, 0]
        if matches.count >= 8 {
            if let hom = fitHomographyRANSAC(src: srcIso, dst: dstIso, threshold: 0.012, iterations: 120) {
                let sMat = similarityMatrix(sim)
                if let sInv = invert3x3(sMat) {
                    var rMat = mul3x3(sInv, hom)
                    let norm = rMat[8]
                    if abs(norm) > 1e-6 {
                        for k in 0..<9 { rMat[k] /= norm }
                        // Limita residui proiettivi locali contro soluzioni degeneri.
                        let r00 = clamp(rMat[0] - 1.0, -0.08, 0.08)
                        let r01 = clamp(rMat[1], -0.08, 0.08)
                        let r10 = clamp(rMat[3], -0.08, 0.08)
                        let r11 = clamp(rMat[4] - 1.0, -0.08, 0.08)
                        let r20 = clamp(rMat[6], -0.06, 0.06)
                        let r21 = clamp(rMat[7], -0.06, 0.06)
                        perspRes = [r00, r01, r10, r11, r20, r21]
                    }
                }
            }
        }

        // 4) MeshFlow 16×9 (residui locali dopo sottrazione Similarity + doppio filtro mediano + smoothing ASAP)
        let (meshDx, meshDy) = computeMeshResiduals(
            matches: matches,
            inliers: activeIdx,
            sim: sim,
            width: wF,
            height: hF,
            aspect: aspect
        )

        return StabilizationMotionFrame(
            timestamp: timestamp,
            tx: tx,
            ty: ty,
            simDx: sim.dx,
            simDy: sim.dy,
            simDTheta: sim.dTheta,
            simDLogScale: sim.dLogScale,
            perspRes: perspRes,
            meshLocalDx: meshDx,
            meshLocalDy: meshDy,
            inlierRatio: inlierRatio
        )
    }

    // MARK: - Stratified Shi-Tomasi Feature Detection

    private static func detectStratifiedCorners(in frame: GrayFrame, cols: Int, rows: Int, perCell: Int) -> [SIMD2<Float>] {
        let w = frame.width
        let h = frame.height
        let cellW = Float(w) / Float(cols)
        let cellH = Float(h) / Float(rows)
        let margin = kltHalfWin + 3

        var gx = [Float](repeating: 0, count: w * h)
        var gy = [Float](repeating: 0, count: w * h)
        for y in 1..<(h - 1) {
            let rowOff = y * w
            for x in 1..<(w - 1) {
                gx[rowOff + x] = 0.5 * (frame.data[rowOff + x + 1] - frame.data[rowOff + x - 1])
                gy[rowOff + x] = 0.5 * (frame.data[(y + 1) * w + x] - frame.data[(y - 1) * w + x])
            }
        }

        var selected: [SIMD2<Float>] = []
        selected.reserveCapacity(cols * rows * perCell)
        let step = 2

        for r in 0..<rows {
            let yStart = max(margin, Int(Float(r) * cellH))
            let yEnd = min(h - margin, Int(Float(r + 1) * cellH))
            for c in 0..<cols {
                let xStart = max(margin, Int(Float(c) * cellW))
                let xEnd = min(w - margin, Int(Float(c + 1) * cellW))
                var candidates: [(score: Float, x: Float, y: Float)] = []
                var y = yStart
                while y < yEnd {
                    var x = xStart
                    while x < xEnd {
                        var sxx: Float = 0
                        var sxy: Float = 0
                        var syy: Float = 0
                        for wy in -1...1 {
                            let ro = (y + wy) * w
                            for wx in -1...1 {
                                let ix = gx[ro + x + wx]
                                let iy = gy[ro + x + wx]
                                sxx += ix * ix
                                sxy += ix * iy
                                syy += iy * iy
                            }
                        }
                        let trace = sxx + syy
                        let diff = sxx - syy
                        let disc = sqrt(max(0, diff * diff + 4 * sxy * sxy))
                        let lambdaMin = 0.5 * (trace - disc)
                        if lambdaMin > 45.0 {
                            candidates.append((lambdaMin, Float(x), Float(y)))
                        }
                        x += step
                    }
                    y += step
                }
                candidates.sort { $0.score > $1.score }
                var picked: [SIMD2<Float>] = []
                for cand in candidates {
                    if picked.count >= perCell { break }
                    let p = SIMD2<Float>(cand.x, cand.y)
                    if picked.allSatisfy({ simd_distance($0, p) >= 6.0 }) {
                        picked.append(p)
                    }
                }
                selected.append(contentsOf: picked)
            }
        }
        return selected
    }

    // MARK: - Pyramidal Lucas-Kanade

    private static func trackPyramidalLK(
        prevPyramid: [GrayFrame],
        currPyramid: [GrayFrame],
        x: Float,
        y: Float
    ) -> SIMD2<Float>? {
        let levels = min(prevPyramid.count, currPyramid.count)
        let topScale = Float(1 << (levels - 1))
        var gx = x / topScale
        var gy = y / topScale

        for lvl in stride(from: levels - 1, through: 0, by: -1) {
            let pImg = prevPyramid[lvl]
            let cImg = currPyramid[lvl]
            let lvlScale = Float(1 << lvl)
            let px = x / lvlScale
            let py = y / lvlScale

            var vx = gx - px
            var vy = gy - py
            let half = kltHalfWin

            var patchI = [Float](repeating: 0, count: (2 * half + 1) * (2 * half + 1))
            var patchIx = [Float](repeating: 0, count: patchI.count)
            var patchIy = [Float](repeating: 0, count: patchI.count)

            var gxx: Float = 0
            var gxy: Float = 0
            var gyy: Float = 0
            var idx = 0
            for wy in -half...half {
                for wx in -half...half {
                    let sx = px + Float(wx)
                    let sy = py + Float(wy)
                    guard let val = sampleBilinear(pImg, x: sx, y: sy),
                          let ixP = sampleBilinear(pImg, x: sx + 1, y: sy),
                          let ixM = sampleBilinear(pImg, x: sx - 1, y: sy),
                          let iyP = sampleBilinear(pImg, x: sx, y: sy + 1),
                          let iyM = sampleBilinear(pImg, x: sx, y: sy - 1) else {
                        return nil
                    }
                    let ix = 0.5 * (ixP - ixM)
                    let iy = 0.5 * (iyP - iyM)
                    patchI[idx] = val
                    patchIx[idx] = ix
                    patchIy[idx] = iy
                    gxx += ix * ix
                    gxy += ix * iy
                    gyy += iy * iy
                    idx += 1
                }
            }

            let det = gxx * gyy - gxy * gxy
            if det < 1e-3 { return nil }
            let invDet = 1.0 / det

            for _ in 0..<kltIterations {
                var bx: Float = 0
                var by: Float = 0
                var k = 0
                var valid = true
                for wy in -half...half {
                    for wx in -half...half {
                        let tx = px + vx + Float(wx)
                        let ty = py + vy + Float(wy)
                        guard let jVal = sampleBilinear(cImg, x: tx, y: ty) else {
                            valid = false
                            break
                        }
                        let diff = patchI[k] - jVal
                        bx += diff * patchIx[k]
                        by += diff * patchIy[k]
                        k += 1
                    }
                    if !valid { break }
                }
                if !valid { return nil }
                let dvx = (gyy * bx - gxy * by) * invDet
                let dvy = (-gxy * bx + gxx * by) * invDet
                if !dvx.isFinite || !dvy.isFinite { return nil }
                vx += dvx
                vy += dvy
                if abs(dvx) < 0.01 && abs(dvy) < 0.01 { break }
                if hypot(vx, vy) > Float(pImg.width) * 0.25 { return nil }
            }

            if lvl == 0 {
                // Verifica errore fotometrico medio per filtrare occlusioni / motion blur estremo.
                var errSum: Float = 0
                var k = 0
                for wy in -half...half {
                    for wx in -half...half {
                        guard let jVal = sampleBilinear(cImg, x: px + vx + Float(wx), y: py + vy + Float(wy)) else {
                            return nil
                        }
                        errSum += abs(patchI[k] - jVal)
                        k += 1
                    }
                }
                if errSum / Float(patchI.count) > 28.0 { return nil }
                return SIMD2<Float>(px + vx, py + vy)
            } else {
                gx = (px + vx) * 2.0
                gy = (py + vy) * 2.0
            }
        }
        return nil
    }

    private static func sampleBilinear(_ img: GrayFrame, x: Float, y: Float) -> Float? {
        if x < 1.0 || y < 1.0 || x >= Float(img.width - 2) || y >= Float(img.height - 2) {
            return nil
        }
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        let w = img.width
        let v00 = img.data[y0 * w + x0]
        let v10 = img.data[y0 * w + x0 + 1]
        let v01 = img.data[(y0 + 1) * w + x0]
        let v11 = img.data[(y0 + 1) * w + x0 + 1]
        let top = v00 + (v10 - v00) * fx
        let bot = v01 + (v11 - v01) * fx
        return top + (bot - top) * fy
    }

    // MARK: - Apple Vision Dense Optical Flow Primary Fusion (High Accuracy)

    private static func sampleVisionOpticalFlow(
        prevPB: CVPixelBuffer,
        currPB: CVPixelBuffer,
        prevBase: GrayFrame,
        currBase: GrayFrame,
        personMask: PersonMask?,
        width: Int,
        height: Int
    ) -> [Correspondence] {
        guard let flowPB = VisionBridgeCreateDenseOpticalFlowEx(prevPB, currPB, 2) else {
            return []
        }
        let fw = CVPixelBufferGetWidth(flowPB)
        let fh = CVPixelBufferGetHeight(flowPB)
        guard fw > 8, fh > 8 else { return [] }

        CVPixelBufferLockBaseAddress(flowPB, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(flowPB, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(flowPB) else { return [] }
        let bpr = CVPixelBufferGetBytesPerRow(flowPB)

        var rawSamples: [(x0: Float, y0: Float, dx: Float, dy: Float)] = []
        rawSamples.reserveCapacity(meshCols * meshRows)
        let maxShift = Float(max(width, height)) * 0.25

        for r in 0..<meshRows {
            let v = (Float(r) + 0.5) / Float(meshRows)
            let fy = min(fh - 1, max(0, Int(v * Float(fh))))
            let rowPtr = base.advanced(by: fy * bpr).assumingMemoryBound(to: Float.self)
            for c in 0..<meshCols {
                let u = (Float(c) + 0.5) / Float(meshCols)
                if let mask = personMask, mask.isForeground(u: u, v: v) {
                    continue
                }
                let fx = min(fw - 1, max(0, Int(u * Float(fw))))
                let dxFlow = rowPtr[fx * 2]
                let dyFlow = rowPtr[fx * 2 + 1]
                guard dxFlow.isFinite && dyFlow.isFinite else { continue }
                let dx = dxFlow * (Float(width) / Float(fw))
                let dy = dyFlow * (Float(height) / Float(fh))
                if hypot(dx, dy) > maxShift { continue }
                let x0 = u * Float(width)
                let y0 = v * Float(height)
                rawSamples.append((x0: x0, y0: y0, dx: dx, dy: dy))
            }
        }
        guard !rawSamples.isEmpty else { return [] }

        // Verifica fotometrica automatica della convenzione di segno/asse del buffer restituito da Vision.
        let signCandidates: [(Float, Float)] = [(1, 1), (-1, -1), (1, -1), (-1, 1)]
        var bestSX: Float = 1
        var bestSY: Float = 1
        var bestErr: Float = .greatestFiniteMagnitude
        let movingSamples = rawSamples.filter { hypot($0.dx, $0.dy) >= 0.35 }
        if !movingSamples.isEmpty {
            for (sx, sy) in signCandidates {
                var errSum: Float = 0
                var count = 0
                for s in movingSamples {
                    guard let pVal = sampleBilinear(prevBase, x: s.x0, y: s.y0),
                          let cVal = sampleBilinear(currBase, x: s.x0 + sx * s.dx, y: s.y0 + sy * s.dy) else {
                        continue
                    }
                    errSum += abs(pVal - cVal)
                    count += 1
                }
                if count >= 4 {
                    let meanErr = errSum / Float(count)
                    if meanErr < bestErr {
                        bestErr = meanErr
                        bestSX = sx
                        bestSY = sy
                    }
                }
            }
        }

        var matches: [Correspondence] = []
        matches.reserveCapacity(rawSamples.count)
        let wLim = Float(width - 2)
        let hLim = Float(height - 2)
        for s in rawSamples {
            let x1 = s.x0 + bestSX * s.dx
            let y1 = s.y0 + bestSY * s.dy
            guard x1 >= 2.0 && x1 < wLim && y1 >= 2.0 && y1 < hLim else { continue }
            guard let pVal = sampleBilinear(prevBase, x: s.x0, y: s.y0),
                  let cVal = sampleBilinear(currBase, x: x1, y: y1) else {
                continue
            }
            if abs(pVal - cVal) <= 26.0 {
                matches.append(Correspondence(x0: s.x0, y0: s.y0, x1: x1, y1: y1))
            }
        }
        return matches
    }

    // MARK: - Similarity 4-DoF (Umeyama + RANSAC + Huber IRLS)

    private struct SimModel {
        var dx: Float = 0
        var dy: Float = 0
        var dTheta: Float = 0
        var dLogScale: Float = 0
    }

    private static func similarityMatrix(_ s: SimModel) -> [Float] {
        let sc = exp(s.dLogScale)
        let co = cos(s.dTheta)
        let si = sin(s.dTheta)
        return [
            sc * co, -sc * si, s.dx,
            sc * si,  sc * co, s.dy,
            0,        0,       1
        ]
    }

    private static func applySimilarity(_ s: SimModel, to p: SIMD2<Float>) -> SIMD2<Float> {
        let sc = exp(s.dLogScale)
        let co = cos(s.dTheta)
        let si = sin(s.dTheta)
        return SIMD2<Float>(
            sc * (co * p.x - si * p.y) + s.dx,
            sc * (si * p.x + co * p.y) + s.dy
        )
    }

    private static func fitSimilarityPair(p0: SIMD2<Float>, p1: SIMD2<Float>, q0: SIMD2<Float>, q1: SIMD2<Float>) -> SimModel? {
        let v = p1 - p0
        let w = q1 - q0
        let vLen2 = v.x * v.x + v.y * v.y
        let wLen2 = w.x * w.x + w.y * w.y
        guard vLen2 > 1e-4, wLen2 > 1e-4 else { return nil }
        let sc = sqrt(wLen2 / vLen2)
        guard sc > 0.7 && sc < 1.45 else { return nil }
        let dot = v.x * w.x + v.y * w.y
        let cross = v.x * w.y - v.y * w.x
        let theta = atan2(cross, dot)
        guard abs(theta) < 0.45 else { return nil }
        let co = cos(theta)
        let si = sin(theta)
        let dx = q0.x - sc * (co * p0.x - si * p0.y)
        let dy = q0.y - sc * (si * p0.x + co * p0.y)
        return SimModel(dx: dx, dy: dy, dTheta: theta, dLogScale: log(sc))
    }

    private static func fitSimilarityWeighted(src: [SIMD2<Float>], dst: [SIMD2<Float>], indices: [Int], weights: [Float]) -> SimModel? {
        var wSum: Float = 0
        var c0 = SIMD2<Float>(0, 0)
        var c1 = SIMD2<Float>(0, 0)
        for (i, idx) in indices.enumerated() {
            let wt = weights[i]
            wSum += wt
            c0 += src[idx] * wt
            c1 += dst[idx] * wt
        }
        guard wSum > 1e-6 else { return nil }
        c0 /= wSum
        c1 /= wSum

        var numC: Float = 0
        var numS: Float = 0
        var den: Float = 0
        for (i, idx) in indices.enumerated() {
            let wt = weights[i]
            let a = src[idx] - c0
            let b = dst[idx] - c1
            numC += wt * (a.x * b.x + a.y * b.y)
            numS += wt * (a.x * b.y - a.y * b.x)
            den += wt * (a.x * a.x + a.y * a.y)
        }
        guard den > 1e-6 else {
            let d = c1 - c0
            return SimModel(dx: d.x, dy: d.y, dTheta: 0, dLogScale: 0)
        }
        let a = numC / den
        let b = numS / den
        let sc = max(0.75, min(1.35, hypot(a, b)))
        let theta = atan2(b, a)
        let co = cos(theta)
        let si = sin(theta)
        let dx = c1.x - sc * (co * c0.x - si * c0.y)
        let dy = c1.y - sc * (si * c0.x + co * c0.y)
        return SimModel(dx: dx, dy: dy, dTheta: theta, dLogScale: log(sc))
    }

    private static func fitSimilarityRANSAC(src: [SIMD2<Float>], dst: [SIMD2<Float>], threshold: Float, iterations: Int) -> (model: SimModel, inliers: [Int]) {
        let n = src.count
        if n < 2 { return (SimModel(), []) }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func nextRand() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }

        var bestModel = SimModel()
        var bestInliers: [Int] = []
        let thr2 = threshold * threshold

        for _ in 0..<iterations {
            let i0 = nextRand()
            let i1 = nextRand()
            if i0 == i1 { continue }
            guard let cand = fitSimilarityPair(p0: src[i0], p1: src[i1], q0: dst[i0], q1: dst[i1]) else { continue }
            var inl: [Int] = []
            for j in 0..<n {
                let pred = applySimilarity(cand, to: src[j])
                let d = pred - dst[j]
                if d.x * d.x + d.y * d.y <= thr2 {
                    inl.append(j)
                }
            }
            if inl.count > bestInliers.count {
                bestInliers = inl
                bestModel = cand
            }
        }

        if bestInliers.count < 2 {
            let allIdx = Array(0..<n)
            let dxs = allIdx.map { dst[$0].x - src[$0].x }
            let dys = allIdx.map { dst[$0].y - src[$0].y }
            return (SimModel(dx: median(dxs), dy: median(dys), dTheta: 0, dLogScale: 0), allIdx)
        }

        // Rifinitura Huber IRLS (4 iterazioni)
        var model = bestModel
        for _ in 0..<4 {
            var weights = [Float](repeating: 1.0, count: bestInliers.count)
            let delta: Float = threshold * 0.5
            for (k, idx) in bestInliers.enumerated() {
                let err = simd_distance(applySimilarity(model, to: src[idx]), dst[idx])
                if err > delta {
                    weights[k] = delta / max(err, 1e-6)
                }
            }
            if let refined = fitSimilarityWeighted(src: src, dst: dst, indices: bestInliers, weights: weights) {
                model = refined
            }
        }
        return (model, bestInliers)
    }

    // MARK: - Perspective Homography 8-DoF (Normalized DLT + RANSAC)

    private static func fitHomographyRANSAC(src: [SIMD2<Float>], dst: [SIMD2<Float>], threshold: Float, iterations: Int) -> [Float]? {
        let n = src.count
        guard n >= 4 else { return nil }
        var seed: UInt64 = 0x517CC1B727220A95
        func nextRand() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }

        var bestH: [Float]? = nil
        var bestInliers: [Int] = []
        let thr2 = threshold * threshold

        for _ in 0..<iterations {
            var quad: [Int] = []
            var tries = 0
            while quad.count < 4 && tries < 16 {
                tries += 1
                let idx = nextRand()
                if !quad.contains(idx) { quad.append(idx) }
            }
            guard quad.count == 4 else { continue }
            guard let H = fitHomographyDLT(src: src, dst: dst, indices: quad) else { continue }
            var inl: [Int] = []
            for j in 0..<n {
                guard let proj = applyHomography(H, to: src[j]) else { continue }
                let d = proj - dst[j]
                if d.x * d.x + d.y * d.y <= thr2 {
                    inl.append(j)
                }
            }
            if inl.count > bestInliers.count {
                bestInliers = inl
                bestH = H
            }
        }

        guard bestInliers.count >= 6 else { return bestH }
        return fitHomographyDLT(src: src, dst: dst, indices: bestInliers) ?? bestH
    }

    /// Hartley-normalized DLT risolto tramite equazioni normali 8×8 con regolarizzazione ridge leggera.
    private static func fitHomographyDLT(src: [SIMD2<Float>], dst: [SIMD2<Float>], indices: [Int]) -> [Float]? {
        guard indices.count >= 4 else { return nil }
        let m = Double(indices.count)
        var mu0 = SIMD2<Double>(0, 0)
        var mu1 = SIMD2<Double>(0, 0)
        for idx in indices {
            mu0 += SIMD2<Double>(Double(src[idx].x), Double(src[idx].y))
            mu1 += SIMD2<Double>(Double(dst[idx].x), Double(dst[idx].y))
        }
        mu0 /= m
        mu1 /= m

        var d0: Double = 0
        var d1: Double = 0
        for idx in indices {
            let a = SIMD2<Double>(Double(src[idx].x), Double(src[idx].y)) - mu0
            let b = SIMD2<Double>(Double(dst[idx].x), Double(dst[idx].y)) - mu1
            d0 += hypot(a.x, a.y)
            d1 += hypot(b.x, b.y)
        }
        let s0 = d0 > 1e-9 ? (sqrt(2.0) * m / d0) : 1.0
        let s1 = d1 > 1e-9 ? (sqrt(2.0) * m / d1) : 1.0

        // Risolve A * h = b per i primi 8 parametri con h8 = 1 (A: 8×8 sym via AtA).
        var ata = Array(repeating: 0.0, count: 64)
        var atb = Array(repeating: 0.0, count: 8)

        for idx in indices {
            let x = (Double(src[idx].x) - mu0.x) * s0
            let y = (Double(src[idx].y) - mu0.y) * s0
            let u = (Double(dst[idx].x) - mu1.x) * s1
            let v = (Double(dst[idx].y) - mu1.y) * s1

            let r1: [Double] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            let r2: [Double] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            for r in 0..<8 {
                atb[r] += r1[r] * u + r2[r] * v
                for c in 0..<8 {
                    ata[r * 8 + c] += r1[r] * r1[c] + r2[r] * r2[c]
                }
            }
        }
        for r in 0..<8 { ata[r * 8 + r] += 1e-7 }

        guard let h8 = solveLinear8x8(a: ata, b: atb) else { return nil }
        let hn: [Double] = [h8[0], h8[1], h8[2], h8[3], h8[4], h8[5], h8[6], h8[7], 1.0]

        let t0: [Double] = [s0, 0, -s0 * mu0.x, 0, s0, -s0 * mu0.y, 0, 0, 1]
        let t1Inv: [Double] = [1.0 / s1, 0, mu1.x, 0, 1.0 / s1, mu1.y, 0, 0, 1]
        let hFull = mul3x3D(mul3x3D(t1Inv, hn), t0)
        guard abs(hFull[8]) > 1e-9 else { return nil }
        let out = hFull.map { Float($0 / hFull[8]) }
        if out.contains(where: { !$0.isFinite }) { return nil }
        return out
    }

    private static func applyHomography(_ H: [Float], to p: SIMD2<Float>) -> SIMD2<Float>? {
        let den = H[6] * p.x + H[7] * p.y + H[8]
        guard abs(den) > 1e-5 else { return nil }
        return SIMD2<Float>((H[0] * p.x + H[1] * p.y + H[2]) / den, (H[3] * p.x + H[4] * p.y + H[5]) / den)
    }

    private static func solveLinear8x8(a: [Double], b: [Double]) -> [Double]? {
        var mat = a
        var rhs = b
        let n = 8
        for col in 0..<n {
            var pivotRow = col
            var maxAbs = abs(mat[col * n + col])
            for r in (col + 1)..<n {
                let v = abs(mat[r * n + col])
                if v > maxAbs {
                    maxAbs = v
                    pivotRow = r
                }
            }
            guard maxAbs > 1e-12 else { return nil }
            if pivotRow != col {
                for c in col..<n {
                    mat.swapAt(col * n + c, pivotRow * n + c)
                }
                rhs.swapAt(col, pivotRow)
            }
            let piv = mat[col * n + col]
            for r in (col + 1)..<n {
                let factor = mat[r * n + col] / piv
                mat[r * n + col] = 0
                for c in (col + 1)..<n {
                    mat[r * n + c] -= factor * mat[col * n + c]
                }
                rhs[r] -= factor * rhs[col]
            }
        }
        var x = Array(repeating: 0.0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var sum = rhs[r]
            for c in (r + 1)..<n {
                sum -= mat[r * n + c] * x[c]
            }
            x[r] = sum / mat[r * n + r]
        }
        return x
    }

    // MARK: - MeshFlow 16×9 Local Residuals (Median + ASAP Laplacian)

    private static func computeMeshResiduals(
        matches: [Correspondence],
        inliers: [Int],
        sim: SimModel,
        width: Float,
        height: Float,
        aspect: Float
    ) -> ([Float], [Float]) {
        var bucketsX = Array(repeating: [Float](), count: vertexCount)
        var bucketsY = Array(repeating: [Float](), count: vertexCount)
        let invW = 1.0 / width
        let invH = 1.0 / height
        let radius = 0.16

        for idx in inliers {
            let m = matches[idx]
            let u0 = m.x0 * invW
            let v0 = m.y0 * invH
            let iso0 = SIMD2<Float>((u0 - 0.5) * aspect, v0 - 0.5)
            let predIso = applySimilarity(sim, to: iso0)
            let predU = predIso.x / aspect + 0.5
            let predV = predIso.y + 0.5
            let resU = m.x1 * invW - predU
            let resV = m.y1 * invH - predV
            // Limita outlier locali estremi per impedire pieghe sulla mesh.
            if hypot(resU, resV) > 0.045 { continue }

            let vc = Int((u0 * Float(meshCols)).rounded())
            let vr = Int((v0 * Float(meshRows)).rounded())
            for r in max(0, vr - 2)...min(vertexRows - 1, vr + 2) {
                let vy = Float(r) / Float(meshRows)
                for c in max(0, vc - 2)...min(vertexCols - 1, vc + 2) {
                    let vx = Float(c) / Float(meshCols)
                    if hypot(u0 - vx, v0 - vy) <= Float(radius) {
                        let vi = r * vertexCols + c
                        bucketsX[vi].append(resU)
                        bucketsY[vi].append(resV)
                    }
                }
            }
        }

        // Filtro f1: mediana per vertice
        var dx = [Float](repeating: 0, count: vertexCount)
        var dy = [Float](repeating: 0, count: vertexCount)
        for i in 0..<vertexCount {
            if !bucketsX[i].isEmpty {
                dx[i] = median(bucketsX[i])
                dy[i] = median(bucketsY[i])
            }
        }

        // Filtro f2: mediana spaziale 3×3
        var f2x = dx
        var f2y = dy
        for r in 0..<vertexRows {
            for c in 0..<vertexCols {
                var nx: [Float] = []
                var ny: [Float] = []
                for rr in max(0, r - 1)...min(vertexRows - 1, r + 1) {
                    for cc in max(0, c - 1)...min(vertexCols - 1, c + 1) {
                        let vi = rr * vertexCols + cc
                        nx.append(dx[vi])
                        ny.append(dy[vi])
                    }
                }
                let idx = r * vertexCols + c
                f2x[idx] = median(nx)
                f2y[idx] = median(ny)
            }
        }

        // Smoothing ASAP Laplaciano (3 iterazioni) + clamp finale
        var curX = f2x
        var curY = f2y
        for _ in 0..<3 {
            var nxtX = curX
            var nxtY = curY
            for r in 0..<vertexRows {
                for c in 0..<vertexCols {
                    var sumX: Float = 0
                    var sumY: Float = 0
                    var cnt: Float = 0
                    let dirs = [(-1, 0), (1, 0), (0, -1), (0, 1)]
                    for (dr, dc) in dirs {
                        let nr = r + dr
                        let nc = c + dc
                        if nr >= 0 && nr < vertexRows && nc >= 0 && nc < vertexCols {
                            let ni = nr * vertexCols + nc
                            sumX += curX[ni]
                            sumY += curY[ni]
                            cnt += 1
                        }
                    }
                    let vi = r * vertexCols + c
                    if cnt > 0 {
                        nxtX[vi] = 0.45 * curX[vi] + 0.55 * (sumX / cnt)
                        nxtY[vi] = 0.45 * curY[vi] + 0.55 * (sumY / cnt)
                    }
                }
            }
            curX = nxtX
            curY = nxtY
        }

        for i in 0..<vertexCount {
            curX[i] = clamp(curX[i], -0.04, 0.04)
            curY[i] = clamp(curY[i], -0.04, 0.04)
        }
        return (curX, curY)
    }

    // MARK: - Small Linear Algebra & Math Utilities

    private static func mul3x3(_ a: [Float], _ b: [Float]) -> [Float] {
        var c = [Float](repeating: 0, count: 9)
        for r in 0..<3 {
            for col in 0..<3 {
                c[r * 3 + col] = a[r * 3] * b[col] + a[r * 3 + 1] * b[3 + col] + a[r * 3 + 2] * b[6 + col]
            }
        }
        return c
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

    private static func invert3x3(_ m: [Float]) -> [Float]? {
        let a = m[0], b = m[1], c = m[2]
        let d = m[3], e = m[4], f = m[5]
        let g = m[6], h = m[7], i = m[8]
        let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(det) > 1e-7 else { return nil }
        let inv = 1.0 / det
        return [
            (e * i - f * h) * inv, (c * h - b * i) * inv, (b * f - c * e) * inv,
            (f * g - d * i) * inv, (a * i - c * g) * inv, (c * d - a * f) * inv,
            (d * h - e * g) * inv, (b * g - a * h) * inv, (a * e - b * d) * inv
        ]
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    private static func clamp(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
        max(lo, min(hi, v))
    }
}
