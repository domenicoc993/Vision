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
        cropBottom: Double = 0.0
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
        self.clampValues()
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

    public var hasGeometricAdjustments: Bool {
        abs(zoomX - 1.0) > 0.0005 ||
        abs(zoomY - 1.0) > 0.0005 ||
        abs(positionX) > 0.05 ||
        abs(positionY) > 0.05 ||
        abs(rotationDegrees) > 0.01 ||
        abs(anchorX) > 0.05 ||
        abs(anchorY) > 0.05 ||
        flipHorizontal ||
        flipVertical
    }

    public mutating func clampValues() {
        zoomX = max(0.05, min(10.0, zoomX.isFinite ? zoomX : 1.0))
        zoomY = max(0.05, min(10.0, zoomY.isFinite ? zoomY : 1.0))
        positionX = max(-8000.0, min(8000.0, positionX.isFinite ? positionX : 0.0))
        positionY = max(-8000.0, min(8000.0, positionY.isFinite ? positionY : 0.0))
        rotationDegrees = max(-360.0, min(360.0, rotationDegrees.isFinite ? rotationDegrees : 0.0))
        anchorX = max(-8000.0, min(8000.0, anchorX.isFinite ? anchorX : 0.0))
        anchorY = max(-8000.0, min(8000.0, anchorY.isFinite ? anchorY : 0.0))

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
