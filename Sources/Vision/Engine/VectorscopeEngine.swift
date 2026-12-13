import Foundation
import CoreImage
import CoreGraphics
import CoreVideo

/// Real-time Rec.709 Cb/Cr Vectorscope analyzer fed by VisionLUTCompositor & Source/Album previews.
public final class VectorscopeEngine: @unchecked Sendable {
    public static let shared = VectorscopeEngine()
    public static let frameUpdatedNotification = Notification.Name("Vision.Vectorscope.FrameUpdated")
    public static let visibilityChangedNotification = Notification.Name("Vision.Vectorscope.VisibilityChanged")

    private static let visibleDefaultsKey = "com.vision.vectorscope.visible.v1"
    private static let zoomDefaultsKey = "com.vision.vectorscope.zoom2x.v1"

    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "com.vision.vectorscope.analyze", qos: .userInteractive)
    private var lastSubmitTime: CFAbsoluteTime = 0
    private var isComputing = false
    private var cachedScopeImage: CGImage?
    private var pixelScratch = [UInt8](repeating: 0, count: 160 * 90 * 4)

    public var isVisible: Bool {
        didSet {
            UserDefaults.standard.set(isVisible, forKey: Self.visibleDefaultsKey)
            NotificationCenter.default.post(name: Self.visibilityChangedNotification, object: nil)
        }
    }

    public var zoom2x: Bool {
        didSet {
            UserDefaults.standard.set(zoom2x, forKey: Self.zoomDefaultsKey)
            NotificationCenter.default.post(name: Self.frameUpdatedNotification, object: nil)
        }
    }

    public var latestImage: CGImage? {
        lock.lock()
        defer { lock.unlock() }
        return cachedScopeImage
    }

    private init() {
        if UserDefaults.standard.object(forKey: Self.visibleDefaultsKey) != nil {
            self.isVisible = UserDefaults.standard.bool(forKey: Self.visibleDefaultsKey)
        } else {
            self.isVisible = true
        }
        self.zoom2x = UserDefaults.standard.bool(forKey: Self.zoomDefaultsKey)
    }

    public func submitFrame(ciImage: CIImage, extent: CGRect, force: Bool = false) {
        guard isVisible, extent.width >= 2, extent.height >= 2 else { return }

        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if isComputing || (!force && (now - lastSubmitTime) < (1.0 / 20.0)) {
            lock.unlock()
            return
        }
        lastSubmitTime = now
        isComputing = true
        lock.unlock()

        let w = 160
        let h = 90
        let sx = CGFloat(w) / extent.width
        let sy = CGFloat(h) / extent.height
        let translated = ciImage
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        let targetBounds = CGRect(x: 0, y: 0, width: w, height: h)

        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                LUTEngine.unColorManagedCIContext.render(
                    translated,
                    toBitmap: base,
                    rowBytes: w * 4,
                    bounds: targetBounds,
                    format: .RGBA8,
                    colorSpace: nil
                )
            }
        }

        let currentZoom: Double = zoom2x ? 2.0 : 1.0
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let cg = Self.renderVectorscopeCGImage(rgbaBytes: buf, width: w, height: h, zoom: currentZoom)
            self.lock.lock()
            self.cachedScopeImage = cg
            self.isComputing = false
            self.lock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.frameUpdatedNotification, object: nil)
            }
        }
    }

    public func submitPixelBuffer(_ pb: CVPixelBuffer, force: Bool = false) {
        guard isVisible else { return }
        let ci = LUTEngine.makeUnColorManagedImage(cvPixelBuffer: pb)
        submitFrame(ciImage: ci, extent: ci.extent, force: force)
    }

    /// Computes colorized Rec.709 Cb/Cr vectorscope bitmap (`192x192`).
    private static func renderVectorscopeCGImage(rgbaBytes: [UInt8], width: Int, height: Int, zoom: Double) -> CGImage? {
        let dim = 192
        let half = Double(dim) * 0.5
        let radius = Double(dim) * 0.45
        let bins = dim * dim

        var counts = [Int32](repeating: 0, count: bins)
        var sumR = [Float](repeating: 0, count: bins)
        var sumG = [Float](repeating: 0, count: bins)
        var sumB = [Float](repeating: 0, count: bins)

        let totalPixels = width * height
        for i in 0..<totalPixels {
            let p = i * 4
            let r = Float(rgbaBytes[p + 0]) / 255.0
            let g = Float(rgbaBytes[p + 1]) / 255.0
            let b = Float(rgbaBytes[p + 2]) / 255.0

            // Rec.709 normalized Cb/Cr in [-0.5, +0.5]
            let cb = Double(-0.1145721 * r - 0.3854279 * g + 0.5000000 * b)
            let cr = Double( 0.5000000 * r - 0.4541529 * g - 0.0458471 * b)

            let px = Int((half + cb * 2.0 * radius * zoom).rounded())
            let py = Int((half - cr * 2.0 * radius * zoom).rounded())
            guard px >= 0, px < dim, py >= 0, py < dim else { continue }
            let idx = py * dim + px
            counts[idx] &+= 1
            sumR[idx] += r
            sumG[idx] += g
            sumB[idx] += b
        }

        var maxCount: Int32 = 1
        for c in counts where c > maxCount {
            maxCount = c
        }
        let logMax = log(1.0 + Float(maxCount))

        var outRGBA = [UInt8](repeating: 0, count: bins * 4)
        for idx in 0..<bins {
            let cnt = counts[idx]
            guard cnt > 0 else { continue }
            let intensity = min(1.0, max(0.28, (log(1.0 + Float(cnt)) / max(0.01, logMax)) * 1.15))
            let fCnt = Float(cnt)
            var r = sumR[idx] / fCnt
            var g = sumG[idx] / fCnt
            var b = sumB[idx] / fCnt
            // Boost chroma slightly so trace stays readable on dark scope graticule
            let maxC = max(r, max(g, b))
            if maxC > 0.01 {
                let lift = min(1.0, 0.72 / maxC)
                r = min(1.0, max(r, r * lift * 0.65 + 0.25 * intensity))
                g = min(1.0, max(g, g * lift * 0.65 + 0.25 * intensity))
                b = min(1.0, max(b, b * lift * 0.65 + 0.25 * intensity))
            } else {
                r = 0.85; g = 0.88; b = 0.92
            }
            let o = idx * 4
            outRGBA[o + 0] = UInt8(min(255.0, r * 255.0))
            outRGBA[o + 1] = UInt8(min(255.0, g * 255.0))
            outRGBA[o + 2] = UInt8(min(255.0, b * 255.0))
            outRGBA[o + 3] = UInt8(min(255.0, intensity * 255.0))
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(outRGBA) as CFData) else { return nil }
        return CGImage(
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: dim * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
