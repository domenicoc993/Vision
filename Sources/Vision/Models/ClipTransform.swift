import Foundation
import CoreGraphics

/// Modalità di adattamento geometrico della clip dentro la risoluzione di destinazione (stile DaVinci Resolve).
public enum ClipScalingMode: String, CaseIterable, Codable, Hashable, Sendable {
    case fit = "fit"
    case fill = "fill"
    case crop = "crop"
    case stretch = "stretch"

    public var displayName: String {
        switch self {
        case .fit: return "Adatta (Fit)"
        case .fill: return "Riempi (Fill)"
        case .crop: return "Ritaglia 1:1 (Crop)"
        case .stretch: return "Stira (Stretch)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill"
        case .crop: return "Crop"
        case .stretch: return "Stretch"
        }
    }

    /// Costante `Scaling` delle API Python di DaVinci Resolve (`TimelineItem:SetProperty("Scaling", ...)`):
    /// 0 = Use Project, 1 = Crop, 2 = Fit, 3 = Fill, 4 = Stretch.
    public var resolveScalingConstant: Int {
        switch self {
        case .crop: return 1
        case .fit: return 2
        case .fill: return 3
        case .stretch: return 4
        }
    }

    /// Attributo `type` per `<adjust-conform type="..."/>` in FCPXML 1.14.
    public var fcpxmlConformType: String {
        switch self {
        case .fit: return "fit"
        case .fill: return "fill"
        case .crop: return "none"
        case .stretch: return "fill"
        }
    }
}

/// Trasformazione geometrica non-distruttiva per singolo profilo risoluzione di una clip.
/// Convenzioni identiche a DaVinci Resolve:
/// - `positionX` (+ destra), `positionY` (+ su) in pixel dello spazio canvas logico.
/// - `rotationDegrees` (+ antiorario) in gradi.
/// - `cropLeft/Right/Top/Bottom` in percentuale `0.0...49.5`.
public struct ClipTransform: Codable, Hashable, Sendable {
    public var scalingMode: ClipScalingMode
    public var zoomX: Double
    public var zoomY: Double
    public var linkZoom: Bool
    public var positionX: Double
    public var positionY: Double
    public var rotationDegrees: Double
    public var anchorX: Double
    public var anchorY: Double
    public var flipHorizontal: Bool
    public var flipVertical: Bool
    public var cropLeft: Double
    public var cropRight: Double
    public var cropTop: Double
    public var cropBottom: Double
    /// Correzione prospettiva verticale (Pitch / keystone su/giù) in gradi (`-15...+15`).
    public var perspectivePitch: Double
    /// Correzione prospettiva orizzontale (Yaw / keystone sx/dx) in gradi (`-15...+15`).
    public var perspectiveYaw: Double
    /// Scala automaticamente per nascondere eventuali bordi neri introdotti da Pitch/Yaw/Rotazione.
    public var autoPerspectiveZoom: Bool
    /// Dynamic Zoom automatico lungo la durata della clip.
    public var dynamicZoomEnabled: Bool
    /// Fattore finale di Dynamic Zoom (`0.70...1.50`, es. `1.08` = zoom-in +8%, `0.93` = zoom-out -7%).
    public var dynamicZoomScale: Double
    /// Velocità/progressione del Dynamic Zoom rispetto alla durata della clip (`0.25...2.50`, `1.0` = sull'intera clip).
    public var dynamicZoomSpeed: Double
    /// Curva Dynamic Zoom: `0` = Lineare, `1` = Morbida (Ease In-Out).
    public var dynamicZoomEase: Int

    public static let identity = ClipTransform()

    public init(
        scalingMode: ClipScalingMode = .fit,
        zoomX: Double = 1.0,
        zoomY: Double = 1.0,
        linkZoom: Bool = true,
        positionX: Double = 0.0,
        positionY: Double = 0.0,
        rotationDegrees: Double = 0.0,
        anchorX: Double = 0.0,
        anchorY: Double = 0.0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        cropLeft: Double = 0.0,
        cropRight: Double = 0.0,
        cropTop: Double = 0.0,
        cropBottom: Double = 0.0,
        perspectivePitch: Double = 0.0,
        perspectiveYaw: Double = 0.0,
        autoPerspectiveZoom: Bool = true,
        dynamicZoomEnabled: Bool = false,
        dynamicZoomScale: Double = 1.08,
        dynamicZoomSpeed: Double = 1.0,
        dynamicZoomEase: Int = 1
    ) {
        self.scalingMode = scalingMode
        self.zoomX = zoomX
        self.zoomY = zoomY
        self.linkZoom = linkZoom
        self.positionX = positionX
        self.positionY = positionY
        self.rotationDegrees = rotationDegrees
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.cropLeft = cropLeft
        self.cropRight = cropRight
        self.cropTop = cropTop
        self.cropBottom = cropBottom
        self.perspectivePitch = perspectivePitch
        self.perspectiveYaw = perspectiveYaw
        self.autoPerspectiveZoom = autoPerspectiveZoom
        self.dynamicZoomEnabled = dynamicZoomEnabled
        self.dynamicZoomScale = dynamicZoomScale
        self.dynamicZoomSpeed = dynamicZoomSpeed
        self.dynamicZoomEase = dynamicZoomEase
        self.clampValues()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            scalingMode: try c.decodeIfPresent(ClipScalingMode.self, forKey: .scalingMode) ?? .fit,
            zoomX: try c.decodeIfPresent(Double.self, forKey: .zoomX) ?? 1.0,
            zoomY: try c.decodeIfPresent(Double.self, forKey: .zoomY) ?? 1.0,
            linkZoom: try c.decodeIfPresent(Bool.self, forKey: .linkZoom) ?? true,
            positionX: try c.decodeIfPresent(Double.self, forKey: .positionX) ?? 0.0,
            positionY: try c.decodeIfPresent(Double.self, forKey: .positionY) ?? 0.0,
            rotationDegrees: try c.decodeIfPresent(Double.self, forKey: .rotationDegrees) ?? 0.0,
            anchorX: try c.decodeIfPresent(Double.self, forKey: .anchorX) ?? 0.0,
            anchorY: try c.decodeIfPresent(Double.self, forKey: .anchorY) ?? 0.0,
            flipHorizontal: try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false,
            flipVertical: try c.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false,
            cropLeft: try c.decodeIfPresent(Double.self, forKey: .cropLeft) ?? 0.0,
            cropRight: try c.decodeIfPresent(Double.self, forKey: .cropRight) ?? 0.0,
            cropTop: try c.decodeIfPresent(Double.self, forKey: .cropTop) ?? 0.0,
            cropBottom: try c.decodeIfPresent(Double.self, forKey: .cropBottom) ?? 0.0,
            perspectivePitch: try c.decodeIfPresent(Double.self, forKey: .perspectivePitch) ?? 0.0,
            perspectiveYaw: try c.decodeIfPresent(Double.self, forKey: .perspectiveYaw) ?? 0.0,
            autoPerspectiveZoom: try c.decodeIfPresent(Bool.self, forKey: .autoPerspectiveZoom) ?? true,
            dynamicZoomEnabled: try c.decodeIfPresent(Bool.self, forKey: .dynamicZoomEnabled) ?? false,
            dynamicZoomScale: try c.decodeIfPresent(Double.self, forKey: .dynamicZoomScale) ?? 1.08,
            dynamicZoomSpeed: try c.decodeIfPresent(Double.self, forKey: .dynamicZoomSpeed) ?? 1.0,
            dynamicZoomEase: try c.decodeIfPresent(Int.self, forKey: .dynamicZoomEase) ?? 1
        )
    }

    public static func defaultForSecondary(scaling: ClipScalingMode) -> ClipTransform {
        ClipTransform(scalingMode: scaling)
    }

    public var isIdentity: Bool {
        isDefault(forScaling: .fit)
    }

    public func isDefault(forScaling expected: ClipScalingMode) -> Bool {
        scalingMode == expected &&
        !hasGeometricAdjustments &&
        !hasCrop
    }

    public var hasCrop: Bool {
        cropLeft > 0.001 || cropRight > 0.001 || cropTop > 0.001 || cropBottom > 0.001
    }

    public var hasPerspective: Bool {
        abs(perspectivePitch) > 0.05 || abs(perspectiveYaw) > 0.05
    }

    public var hasDynamicZoom: Bool {
        dynamicZoomEnabled && abs(dynamicZoomScale - 1.0) > 0.002
    }

    public var hasGeometricAdjustments: Bool {
        abs(zoomX - 1.0) > 0.0005 ||
        abs(zoomY - 1.0) > 0.0005 ||
        abs(positionX) > 0.05 ||
        abs(positionY) > 0.05 ||
        abs(rotationDegrees) > 0.01 ||
        abs(anchorX) > 0.05 ||
        abs(anchorY) > 0.05 ||
        flipHorizontal ||
        flipVertical ||
        hasPerspective ||
        hasDynamicZoom
    }

    /// Fattore zoom dinamico al progresso temporale normalizzato `u ∈ [0, 1]`.
    public func dynamicZoomFactor(atNormalizedProgress u: Double) -> Double {
        guard hasDynamicZoom else { return 1.0 }
        let clampedU = max(0.0, min(1.0, u))
        let p = max(0.0, min(1.0, clampedU * max(0.25, min(2.50, dynamicZoomSpeed))))
        let eased = (dynamicZoomEase == 0) ? p : (p * p * (3.0 - 2.0 * p))
        return 1.0 + (dynamicZoomScale - 1.0) * eased
    }

    /// Calcola i 4 angoli di `CIPerspectiveTransform` in coordinate immagine `(0...w, 0...h)` (origine bottom-left).
    public func perspectiveCorners(for size: CGSize) -> (tl: CGPoint, tr: CGPoint, bl: CGPoint, br: CGPoint) {
        let w = size.width
        let h = size.height
        let dxPitch = CGFloat(perspectivePitch / 15.0) * w * 0.14
        let dyYaw = CGFloat(perspectiveYaw / 15.0) * h * 0.14
        // Pitch > 0: allarga la parte alta (raddrizza edifici/pareti che convergono in alto)
        // Yaw > 0: allarga il lato sinistro (compensa ripresa angolata verso destra)
        return (
            tl: CGPoint(x: -dxPitch, y: h + dyYaw),
            tr: CGPoint(x: w + dxPitch, y: h - dyYaw),
            bl: CGPoint(x: dxPitch, y: -dyYaw),
            br: CGPoint(x: w - dxPitch, y: dyYaw)
        )
    }

    /// Zoom minimo di sicurezza per evitare triangoli neri ai bordi con Pitch/Yaw/Rotazione.
    public func autoZoomScaleFactor(for size: CGSize) -> Double {
        guard autoPerspectiveZoom else { return 1.0 }
        let w = max(1.0, Double(size.width))
        let h = max(1.0, Double(size.height))
        var scale = 1.0
        if hasPerspective {
            let pInset = abs(perspectivePitch / 15.0) * 0.14
            let yInset = abs(perspectiveYaw / 15.0) * 0.14
            // Inscribed rectangle inside trapezoid margins
            let sx = 1.0 / max(0.55, 1.0 - 2.0 * pInset)
            let sy = 1.0 / max(0.55, 1.0 - 2.0 * yInset)
            scale = max(scale, max(sx, sy))
        }
        if abs(rotationDegrees) > 0.05 && abs(rotationDegrees) < 45.0 {
            let rad = abs(rotationDegrees) * .pi / 180.0
            let c = cos(rad), s = sin(rad)
            let sx = c + s * (h / w)
            let sy = c + s * (w / h)
            scale = max(scale, max(sx, sy))
        }
        return min(1.55, scale)
    }

    /// Zoom minimo cumulativo per nascondere bordi neri di Pitch/Yaw/Rotazione tenendo conto
    /// di `scalingMode`, `zoomX/Y`, `position`, `anchor`, `flip` ed eventuale `extraBaseZoom`.
    /// Se il contenuto copre già il viewport logico, restituisce `1.0` (zero crop ridondante).
    public func cumulativeAutoZoomFactor(
        orientedSize: CGSize,
        logicalSize: CGSize,
        extraBaseZoom: Double = 1.0
    ) -> Double {
        guard autoPerspectiveZoom, (hasPerspective || abs(rotationDegrees) > 0.05) else {
            return 1.0
        }
        let w = max(1.0, Double(orientedSize.width))
        let h = max(1.0, Double(orientedSize.height))
        let lw = max(1.0, Double(logicalSize.width))
        let lh = max(1.0, Double(logicalSize.height))

        let (baseSX, baseSY) = Self.baseScales(mode: scalingMode, orientedW: w, orientedH: h, logicalW: lw, logicalH: lh)
        let invPersp: [Double]?
        if hasPerspective {
            let c = perspectiveCorners(for: CGSize(width: w, height: h))
            invPersp = Self.solveHomography(
                src: [c.tl, c.tr, c.bl, c.br],
                dst: [
                    CGPoint(x: 0.0, y: h),
                    CGPoint(x: w, y: h),
                    CGPoint(x: 0.0, y: 0.0),
                    CGPoint(x: w, y: 0.0)
                ]
            )
        } else {
            invPersp = nil
        }

        let probePts: [CGPoint] = [
            CGPoint(x: 0.0, y: 0.0), CGPoint(x: lw * 0.5, y: 0.0), CGPoint(x: lw, y: 0.0),
            CGPoint(x: 0.0, y: lh * 0.5),                         CGPoint(x: lw, y: lh * 0.5),
            CGPoint(x: 0.0, y: lh), CGPoint(x: lw * 0.5, y: lh),   CGPoint(x: lw, y: lh)
        ]

        let minX = w * 0.001
        let maxX = w * 0.999
        let minY = h * 0.001
        let maxY = h * 0.999

        let safeBaseExtra = max(0.05, extraBaseZoom.isFinite ? extraBaseZoom : 1.0)
        func fits(_ candAutoZoom: Double) -> Bool {
            let invT = makeLogicalTransform(
                orientedW: w,
                orientedH: h,
                logicalW: lw,
                logicalH: lh,
                baseScaleX: baseSX,
                baseScaleY: baseSY,
                extraZoom: candAutoZoom * safeBaseExtra
            ).inverted()

            for p in probePts {
                let u = p.applying(invT)
                let ux = Double(u.x)
                let uy = Double(u.y)
                if ux < minX || ux > maxX || uy < minY || uy > maxY {
                    return false
                }
                if let hp = invPersp {
                    guard let s = Self.applyHomography(hp, x: ux, y: uy) else {
                        return false
                    }
                    if s.x < minX || s.x > maxX || s.y < minY || s.y > maxY {
                        return false
                    }
                }
            }
            return true
        }

        if fits(1.0) { return 1.0 }
        var lo = 1.0
        var hi = 1.55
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

    /// Bounding box normalizzato top-down `[0, 1]²` della porzione effettivamente visibile del sorgente
    /// nel viewport logico (inclusi `scalingMode`, `zoomX/Y`, `extraZoom`, `position`, `anchor`, `flip`, `rotationDegrees`).
    public func effectiveVisibleSourceRect(
        orientedSize: CGSize,
        logicalSize: CGSize,
        extraZoom: Double = 1.0
    ) -> CGRect {
        let w = max(1.0, Double(orientedSize.width))
        let h = max(1.0, Double(orientedSize.height))
        let lw = max(1.0, Double(logicalSize.width))
        let lh = max(1.0, Double(logicalSize.height))
        let (baseSX, baseSY) = Self.baseScales(mode: scalingMode, orientedW: w, orientedH: h, logicalW: lw, logicalH: lh)
        let safeExtra = max(0.05, extraZoom.isFinite ? extraZoom : 1.0)

        let invT = makeLogicalTransform(
            orientedW: w,
            orientedH: h,
            logicalW: lw,
            logicalH: lh,
            baseScaleX: baseSX,
            baseScaleY: baseSY,
            extraZoom: safeExtra
        ).inverted()

        let corners: [CGPoint] = [
            CGPoint(x: 0.0, y: 0.0),
            CGPoint(x: lw, y: 0.0),
            CGPoint(x: 0.0, y: lh),
            CGPoint(x: lw, y: lh)
        ]

        var minU = Double.greatestFiniteMagnitude
        var maxU = -Double.greatestFiniteMagnitude
        var minV = Double.greatestFiniteMagnitude
        var maxV = -Double.greatestFiniteMagnitude

        for c in corners {
            let s = c.applying(invT)
            // CoreImage bottom-left -> normalized top-down [0, 1]²
            let u = Double(s.x) / w
            let v = 1.0 - (Double(s.y) / h)
            if u < minU { minU = u }
            if u > maxU { maxU = u }
            if v < minV { minV = v }
            if v > maxV { maxV = v }
        }

        let x0 = max(0.0, min(0.95, minU))
        let y0 = max(0.0, min(0.95, minV))
        let x1 = max(x0 + 0.05, min(1.0, maxU))
        let y1 = max(y0 + 0.05, min(1.0, maxV))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func makeLogicalTransform(
        orientedW: Double,
        orientedH: Double,
        logicalW: Double,
        logicalH: Double,
        baseScaleX: Double,
        baseScaleY: Double,
        extraZoom: Double
    ) -> CGAffineTransform {
        let zx = zoomX * extraZoom * (flipHorizontal ? -1.0 : 1.0)
        let zy = zoomY * extraZoom * (flipVertical ? -1.0 : 1.0)
        let rotRad = rotationDegrees * .pi / 180.0

        var logicalT = CGAffineTransform(translationX: -orientedW * 0.5, y: -orientedH * 0.5)
        logicalT = logicalT.concatenating(CGAffineTransform(scaleX: baseScaleX, y: baseScaleY))
        if anchorX != 0 || anchorY != 0 {
            logicalT = logicalT.concatenating(CGAffineTransform(translationX: -anchorX, y: -anchorY))
        }
        if zx != 1.0 || zy != 1.0 {
            logicalT = logicalT.concatenating(CGAffineTransform(scaleX: zx, y: zy))
        }
        if rotRad != 0 {
            logicalT = logicalT.concatenating(CGAffineTransform(rotationAngle: rotRad))
        }
        logicalT = logicalT.concatenating(CGAffineTransform(
            translationX: anchorX + positionX + logicalW * 0.5,
            y: anchorY + positionY + logicalH * 0.5
        ))
        return logicalT
    }

    private static func baseScales(
        mode: ClipScalingMode,
        orientedW: Double,
        orientedH: Double,
        logicalW: Double,
        logicalH: Double
    ) -> (Double, Double) {
        let fitX = logicalW / orientedW
        let fitY = logicalH / orientedH
        switch mode {
        case .fit:
            let s = min(fitX, fitY)
            return (s, s)
        case .fill:
            let s = max(fitX, fitY)
            return (s, s)
        case .crop:
            return (1.0, 1.0)
        case .stretch:
            return (fitX, fitY)
        }
    }

    /// Risolve l'omografia 3×3 row-major (`h[8] = 1`) che mappa 4 punti sorgente nei 4 punti destinazione.
    private static func solveHomography(src: [CGPoint], dst: [CGPoint]) -> [Double]? {
        guard src.count == 4, dst.count == 4 else { return nil }
        var mat = [Double](repeating: 0.0, count: 64)
        var rhs = [Double](repeating: 0.0, count: 8)
        for i in 0..<4 {
            let x = Double(src[i].x)
            let y = Double(src[i].y)
            let u = Double(dst[i].x)
            let v = Double(dst[i].y)

            let r0 = i * 2
            mat[r0 * 8 + 0] = x
            mat[r0 * 8 + 1] = y
            mat[r0 * 8 + 2] = 1.0
            mat[r0 * 8 + 6] = -u * x
            mat[r0 * 8 + 7] = -u * y
            rhs[r0] = u

            let r1 = i * 2 + 1
            mat[r1 * 8 + 3] = x
            mat[r1 * 8 + 4] = y
            mat[r1 * 8 + 5] = 1.0
            mat[r1 * 8 + 6] = -v * x
            mat[r1 * 8 + 7] = -v * y
            rhs[r1] = v
        }

        let n = 8
        for col in 0..<n {
            var pivotRow = col
            var maxAbs = abs(mat[col * n + col])
            for r in (col + 1)..<n {
                let val = abs(mat[r * n + col])
                if val > maxAbs {
                    maxAbs = val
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
                mat[r * n + col] = 0.0
                for c in (col + 1)..<n {
                    mat[r * n + c] -= factor * mat[col * n + c]
                }
                rhs[r] -= factor * rhs[col]
            }
        }
        var h8 = [Double](repeating: 0.0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var sum = rhs[r]
            for c in (r + 1)..<n {
                sum -= mat[r * n + c] * h8[c]
            }
            h8[r] = sum / mat[r * n + r]
        }
        if h8.contains(where: { !$0.isFinite }) { return nil }
        return [h8[0], h8[1], h8[2], h8[3], h8[4], h8[5], h8[6], h8[7], 1.0]
    }

    private static func applyHomography(_ h: [Double], x: Double, y: Double) -> (x: Double, y: Double)? {
        let den = h[6] * x + h[7] * y + h[8]
        guard abs(den) > 1e-9 else { return nil }
        let nx = (h[0] * x + h[1] * y + h[2]) / den
        let ny = (h[3] * x + h[4] * y + h[5]) / den
        guard nx.isFinite && ny.isFinite else { return nil }
        return (nx, ny)
    }

    public mutating func clampValues() {
        zoomX = max(0.05, min(10.0, zoomX.isFinite ? zoomX : 1.0))
        zoomY = max(0.05, min(10.0, zoomY.isFinite ? zoomY : 1.0))
        positionX = max(-8000.0, min(8000.0, positionX.isFinite ? positionX : 0.0))
        positionY = max(-8000.0, min(8000.0, positionY.isFinite ? positionY : 0.0))
        rotationDegrees = max(-360.0, min(360.0, rotationDegrees.isFinite ? rotationDegrees : 0.0))
        anchorX = max(-8000.0, min(8000.0, anchorX.isFinite ? anchorX : 0.0))
        anchorY = max(-8000.0, min(8000.0, anchorY.isFinite ? anchorY : 0.0))
        perspectivePitch = max(-15.0, min(15.0, perspectivePitch.isFinite ? perspectivePitch : 0.0))
        perspectiveYaw = max(-15.0, min(15.0, perspectiveYaw.isFinite ? perspectiveYaw : 0.0))
        dynamicZoomScale = max(0.70, min(1.50, dynamicZoomScale.isFinite ? dynamicZoomScale : 1.08))
        dynamicZoomSpeed = max(0.25, min(2.50, dynamicZoomSpeed.isFinite ? dynamicZoomSpeed : 1.0))
        dynamicZoomEase = (dynamicZoomEase == 0) ? 0 : 1

        cropLeft = max(0.0, min(49.5, cropLeft.isFinite ? cropLeft : 0.0))
        cropRight = max(0.0, min(49.5, cropRight.isFinite ? cropRight : 0.0))
        let hSum = cropLeft + cropRight
        if hSum > 98.0 {
            let s = 98.0 / hSum
            cropLeft *= s
            cropRight *= s
        }

        cropTop = max(0.0, min(49.5, cropTop.isFinite ? cropTop : 0.0))
        cropBottom = max(0.0, min(49.5, cropBottom.isFinite ? cropBottom : 0.0))
        let vSum = cropTop + cropBottom
        if vSum > 98.0 {
            let s = 98.0 / vSum
            cropTop *= s
            cropBottom *= s
        }
    }
}

/// Profilo risoluzione di una Timeline Ibrida (`R1` primaria, `R2` secondaria).
public enum TimelineResolutionSlot: String, CaseIterable, Codable, Hashable, Sendable {
    case primary = "primary"
    case secondary = "secondary"

    public var shortTag: String {
        switch self {
        case .primary: return "R1"
        case .secondary: return "R2"
        }
    }
}

/// Modalità di anteprima nel Viewer per timeline ibride.
public enum HybridViewerMode: String, CaseIterable, Codable, Hashable, Sendable {
    case primary = "primary"
    case secondary = "secondary"
    case both = "both"
}

/// Destinazione export per timeline ibride (FCPXML / Resolve).
public enum HybridExportTarget: String, CaseIterable, Sendable {
    case primary
    case secondary
    case both
}

/// Geometria calcolata del canvas side-by-side quando il Viewer mostra entrambe le risoluzioni (`R1` + `R2`).
/// Tutte le coordinate `primaryRect`/`secondaryRect` e `...NormalizedRect` sono in sistema bottom-left (CoreImage / AppKit non-flipped).
public struct DualViewportLayout: Sendable, Equatable {
    public let canvasSize: CGSize
    public let primaryRect: CGRect
    public let secondaryRect: CGRect
    public let primaryNormalizedRect: CGRect
    public let secondaryNormalizedRect: CGRect

    public static func compute(primarySize: CGSize, secondarySize: CGSize) -> DualViewportLayout {
        let pW = max(16.0, primarySize.width)
        let pH = max(16.0, primarySize.height)
        let sW = max(16.0, secondarySize.width)
        let sH = max(16.0, secondarySize.height)

        let pAspect = pW / pH
        let sAspect = sW / sH

        let refHeight: CGFloat = 1080.0
        let gap: CGFloat = 36.0
        let padX: CGFloat = 24.0
        let padY: CGFloat = 24.0

        var r1H = refHeight - padY * 2.0
        var r1W = r1H * pAspect
        var r2H = refHeight - padY * 2.0
        var r2W = r2H * sAspect

        let maxTotalW: CGFloat = 3840.0
        var totalW = padX * 2.0 + r1W + gap + r2W
        var totalH = refHeight

        if totalW > maxTotalW {
            let innerAvailW = max(64.0, maxTotalW - padX * 2.0 - gap)
            let scale = innerAvailW / max(1.0, r1W + r2W)
            r1W *= scale
            r1H *= scale
            r2W *= scale
            r2H *= scale
            totalW = maxTotalW
            totalH = max(r1H, r2H) + padY * 2.0
        }

        // Dimensioni pari per compatibilità codec VideoToolbox / CoreVideo
        var evenW = Int(totalW.rounded())
        if evenW % 2 != 0 { evenW += 1 }
        var evenH = Int(totalH.rounded())
        if evenH % 2 != 0 { evenH += 1 }

        let canvasSize = CGSize(width: max(64, evenW), height: max(64, evenH))
        let contentW = r1W + gap + r2W
        let startX = (canvasSize.width - contentW) * 0.5
        let r1Y = (canvasSize.height - r1H) * 0.5
        let r2Y = (canvasSize.height - r2H) * 0.5

        let pRect = CGRect(x: startX, y: r1Y, width: r1W, height: r1H).integral
        let sRect = CGRect(x: startX + r1W + gap, y: r2Y, width: r2W, height: r2H).integral

        let cw = max(1.0, canvasSize.width)
        let ch = max(1.0, canvasSize.height)
        let pNorm = CGRect(x: pRect.minX / cw, y: pRect.minY / ch, width: pRect.width / cw, height: pRect.height / ch)
        let sNorm = CGRect(x: sRect.minX / cw, y: sRect.minY / ch, width: sRect.width / cw, height: sRect.height / ch)

        return DualViewportLayout(
            canvasSize: canvasSize,
            primaryRect: pRect,
            secondaryRect: sRect,
            primaryNormalizedRect: pNorm,
            secondaryNormalizedRect: sNorm
        )
    }
}
