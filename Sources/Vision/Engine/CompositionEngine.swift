import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import AppKit
import Metal
import ImageIO
import MediaToolbox

/// Stateless `MTAudioProcessingTap` that averages all channels into centered Mono so single-channel lapels play in both ears.
private enum AudioMonoDownmixTap {
    static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: nil,
            init: { _, _, _ in },
            finalize: { _ in },
            prepare: { _, _, _ in },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
                guard status == noErr else { return }
                let frames = Int(numberFramesOut.pointee)
                guard frames > 0 else { return }
                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                guard !abl.isEmpty else { return }

                if abl.count >= 2 {
                    // Non-interleaved (planar) Float32 buffers
                    let chCount = abl.count
                    let inv = Float(1.0 / Double(chCount))
                    var ptrs: [UnsafeMutablePointer<Float>] = []
                    ptrs.reserveCapacity(chCount)
                    for i in 0..<chCount {
                        if let data = abl[i].mData {
                            ptrs.append(data.assumingMemoryBound(to: Float.self))
                        }
                    }
                    guard ptrs.count >= 2 else { return }
                    let pInv = Float(1.0 / Double(ptrs.count))
                    _ = inv
                    for f in 0..<frames {
                        var sum: Float = 0
                        for p in ptrs { sum += p[f] }
                        let avg = sum * pInv
                        for p in ptrs { p[f] = avg }
                    }
                } else if let buf = abl.first, buf.mNumberChannels >= 2, let data = buf.mData {
                    // Interleaved Float32 buffer
                    let chCount = Int(buf.mNumberChannels)
                    let inv = Float(1.0 / Double(chCount))
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for f in 0..<frames {
                        let base = f * chCount
                        var sum: Float = 0
                        for c in 0..<chCount { sum += samples[base + c] }
                        let avg = sum * inv
                        for c in 0..<chCount { samples[base + c] = avg }
                    }
                }
            }
        )
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard err == noErr else { return nil }
        return tap
    }
}

public enum CompositionRenderMode: Sendable {
    case livePlayback
    case offlineExport(lutParameters: LUTParameters?)
}

public final class VisionLUTInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    public struct ClipTransformSegment {
        public let clipID: UUID
        public let start: CMTime
        public let end: CMTime
        public let sourceInSeconds: Double
        public let speed: Double
        public let sourceMediaURL: URL
        public let naturalSize: CGSize
        public let preferredTransform: CGAffineTransform
        public let orientationRadians: Double
        public let transformPrimary: ClipTransform
        public let transformSecondary: ClipTransform
        public let colorGrade: ClipColorGrade
        public let stabilization: ClipStabilization
        public let fadeInSeconds: Double
        public let fadeOutSeconds: Double
        public let isStillImage: Bool

        public init(
            clipID: UUID,
            start: CMTime,
            end: CMTime,
            sourceInSeconds: Double,
            speed: Double,
            sourceMediaURL: URL,
            naturalSize: CGSize,
            preferredTransform: CGAffineTransform,
            orientationRadians: Double,
            transformPrimary: ClipTransform,
            transformSecondary: ClipTransform,
            colorGrade: ClipColorGrade,
            stabilization: ClipStabilization,
            fadeInSeconds: Double,
            fadeOutSeconds: Double,
            isStillImage: Bool = false
        ) {
            self.clipID = clipID
            self.start = start
            self.end = end
            self.sourceInSeconds = sourceInSeconds
            self.speed = speed
            self.sourceMediaURL = sourceMediaURL
            self.naturalSize = naturalSize
            self.preferredTransform = preferredTransform
            self.orientationRadians = orientationRadians
            self.transformPrimary = transformPrimary
            self.transformSecondary = transformSecondary
            self.colorGrade = colorGrade
            self.stabilization = stabilization
            self.fadeInSeconds = fadeInSeconds
            self.fadeOutSeconds = fadeOutSeconds
            self.isStillImage = isStillImage
        }
    }

    public struct TrackLayer {
        public let trackID: CMPersistentTrackID
        public let segments: [ClipTransformSegment]
        public let offlineRanges: [CMTimeRange]

        public init(trackID: CMPersistentTrackID, segments: [ClipTransformSegment], offlineRanges: [CMTimeRange] = []) {
            self.trackID = trackID
            self.segments = segments
            self.offlineRanges = offlineRanges
        }
    }

    public let timeRange: CMTimeRange
    public let enablePostProcessing: Bool = false
    public let containsTweening: Bool = true
    public let requiredSourceTrackIDs: [NSValue]?
    public let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    public let trackLayers: [TrackLayer] // Ordered bottom-most track to top-most track
    public let viewerMode: HybridViewerMode
    public let primaryRenderSize: CGSize
    public let secondaryRenderSize: CGSize
    public let dualLayout: DualViewportLayout?
    public let renderMode: CompositionRenderMode

    public init(
        timeRange: CMTimeRange,
        trackLayers: [TrackLayer],
        viewerMode: HybridViewerMode = .primary,
        primaryRenderSize: CGSize = CGSize(width: 1920, height: 1080),
        secondaryRenderSize: CGSize = CGSize(width: 1080, height: 1920),
        dualLayout: DualViewportLayout? = nil,
        renderMode: CompositionRenderMode = .livePlayback
    ) {
        self.timeRange = timeRange
        self.trackLayers = trackLayers
        self.requiredSourceTrackIDs = trackLayers.map { NSNumber(value: $0.trackID) }
        self.viewerMode = viewerMode
        self.primaryRenderSize = primaryRenderSize
        self.secondaryRenderSize = secondaryRenderSize
        self.dualLayout = dualLayout
        self.renderMode = renderMode
        super.init()
    }
}

public final class VisionLUTCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let offlineImageLock = NSLock()
    private static var cachedOfflineImages: [String: CIImage] = [:]
    private static let stillImageCache: NSCache<NSURL, CIImage> = {
        let c = NSCache<NSURL, CIImage>()
        c.countLimit = 48
        return c
    }()

    private static func loadStillCIImage(from url: URL) -> CIImage? {
        if let cached = stillImageCache.object(forKey: url as NSURL) {
            return cached
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let cgImg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: true] as CFDictionary) else {
            return nil
        }
        var orientation: CGImagePropertyOrientation = .up
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let raw = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
           let o = CGImagePropertyOrientation(rawValue: raw) {
            orientation = o
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        var ci = CIImage(cgImage: cgImg, options: srgb != nil ? [.colorSpace: srgb!] : nil)
        if orientation != .up {
            ci = ci.oriented(orientation)
        }
        // Normalize origin to (0, 0) for predictable scaling & transforms
        let ext = ci.extent
        if ext.minX != 0 || ext.minY != 0 {
            ci = ci.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        }
        stillImageCache.setObject(ci, forKey: url as NSURL)
        return ci
    }

    private static func applyLanczosScale(_ image: CIImage, scaleX: CGFloat, scaleY: CGFloat) -> CIImage {
        let absX = abs(scaleX)
        let absY = abs(scaleY)
        guard absX > 0.001, absY > 0.001, abs(absX - 1.0) > 0.005 || abs(absY - 1.0) > 0.005 else {
            return image
        }
        guard let lanczos = CIFilter(name: "CILanczosScaleTransform") else {
            return image
        }
        lanczos.setValue(image, forKey: kCIInputImageKey)
        lanczos.setValue(absY, forKey: kCIInputScaleKey)
        lanczos.setValue(absX / absY, forKey: kCIInputAspectRatioKey)
        return lanczos.outputImage ?? image
    }

    private static func offlineImage(for size: CGSize) -> CIImage {
        let w = max(64, Int(size.width.rounded()))
        let h = max(64, Int(size.height.rounded()))
        let key = "\(w)x\(h)"
        offlineImageLock.lock()
        if let cached = cachedOfflineImages[key] {
            offlineImageLock.unlock()
            return cached
        }
        offlineImageLock.unlock()

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 32
        )

        var builtImage: CIImage?
        if let rep = rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let cg = nsCtx.cgContext

            cg.setFillColor(NSColor(calibratedRed: 0.14, green: 0.02, blue: 0.03, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))

            let barH = max(8.0, CGFloat(h) * 0.018)
            cg.setFillColor(NSColor(calibratedRed: 0.85, green: 0.16, blue: 0.18, alpha: 0.95).cgColor)
            cg.fill(CGRect(x: 0, y: CGFloat(h) - barH, width: CGFloat(w), height: barH))
            cg.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: barH))

            let titleSize = max(18.0, min(96.0, CGFloat(h) * 0.075))
            let subSize = max(11.0, min(32.0, titleSize * 0.34))

            let titlePara = NSMutableParagraphStyle()
            titlePara.alignment = .center
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: titleSize, weight: .heavy),
                .foregroundColor: NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.28, alpha: 1.0),
                .paragraphStyle: titlePara
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: subSize, weight: .semibold),
                .foregroundColor: NSColor(calibratedWhite: 0.86, alpha: 0.9),
                .paragraphStyle: titlePara
            ]

            let titleStr = "MEDIA OFFLINE" as NSString
            let subStr = "File sorgente non disponibile su disco" as NSString
            let tSz = titleStr.size(withAttributes: titleAttrs)
            let sSz = subStr.size(withAttributes: subAttrs)
            let totalH = tSz.height + sSz.height + 8
            let startY = (CGFloat(h) - totalH) * 0.5
            subStr.draw(in: CGRect(x: 20, y: startY, width: CGFloat(w) - 40, height: sSz.height + 4), withAttributes: subAttrs)
            titleStr.draw(in: CGRect(x: 20, y: startY + sSz.height + 8, width: CGFloat(w) - 40, height: tSz.height + 4), withAttributes: titleAttrs)

            NSGraphicsContext.restoreGraphicsState()
            if let cgImg = rep.cgImage {
                builtImage = CIImage(cgImage: cgImg)
            }
        }

        let finalImg = builtImage ?? CIImage(color: CIColor(red: 0.25, green: 0.03, blue: 0.04, alpha: 1.0))
            .cropped(to: CGRect(origin: .zero, size: size))
        offlineImageLock.lock()
        cachedOfflineImages[key] = finalImg
        offlineImageLock.unlock()
        return finalImg
    }

    /// Orienta `srcImg` (coordinate CoreImage bottom-left) applicando `preferredTransform` e `orientationRadians`
    /// (definiti in coordinate video top-left), restituendo un'immagine upright con origine `(0, 0)`.
    private static func orientSourceImage(
        _ srcImg: CIImage,
        preferredTransform: CGAffineTransform,
        orientationRadians: Double
    ) -> (image: CIImage, size: CGSize) {
        let srcExtent = srcImg.extent
        let srcSize = srcExtent.size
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
        let upright = srcImg.transformed(by: ciOrient)
        return (upright, orientedSize)
    }

    private static func compositeLayer(
        layer: VisionLUTInstruction.TrackLayer,
        entry: (image: CIImage, size: CGSize, seg: VisionLUTInstruction.ClipTransformSegment),
        compTime: CMTime,
        slot: TimelineResolutionSlot,
        lw: CGFloat,
        lh: CGFloat,
        vpScaleX: CGFloat,
        vpScaleY: CGFloat,
        viewportRect: CGRect,
        isOfflineExport: Bool,
        pane: inout CIImage,
        perfStabMs: inout Double,
        perfStabApplied: inout Bool
    ) {
        let seg = entry.seg
        let fallbackT = (slot == .primary) ? seg.transformPrimary : seg.transformSecondary
        let t = isOfflineExport
            ? fallbackT
            : LiveTransformEngine.shared.resolvedTransform(for: seg.clipID, slot: slot, fallback: fallbackT)

        var img = entry.image
        let orientedW = max(1.0, entry.size.width)
        let orientedH = max(1.0, entry.size.height)

        // 0. Stabilizzazione video non-distruttiva 16-bit (skip per immagini statiche)
        if !seg.isStillImage {
            let stab = isOfflineExport
                ? seg.stabilization
                : LiveStabilizationEngine.shared.resolvedStabilization(for: seg.clipID, fallback: seg.stabilization)
            if stab.isActive {
                let stabT0 = CFAbsoluteTimeGetCurrent()
                let elapsedTL = max(0.0, CMTimeGetSeconds(CMTimeSubtract(compTime, seg.start)))
                let speedFactor = seg.speed > 0.0 ? seg.speed : 1.0
                let srcTimeSec = seg.sourceInSeconds + elapsedTL * speedFactor

                let preFitX = lw / orientedW
                let preFitY = lh / orientedH
                let visibleSourceRect: CGRect
                switch t.scalingMode {
                case .fill:
                    let s = max(preFitX, preFitY)
                    let visW = min(1.0, Double(lw / max(1.0, orientedW * s)))
                    let visH = min(1.0, Double(lh / max(1.0, orientedH * s)))
                    visibleSourceRect = CGRect(x: (1.0 - visW) * 0.5, y: (1.0 - visH) * 0.5, width: visW, height: visH)
                case .crop:
                    let visW = min(1.0, Double(lw / orientedW))
                    let visH = min(1.0, Double(lh / orientedH))
                    visibleSourceRect = CGRect(x: (1.0 - visW) * 0.5, y: (1.0 - visH) * 0.5, width: visW, height: visH)
                case .fit, .stretch:
                    visibleSourceRect = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
                }

                if let warp = VideoStabilizationEngine.shared.solvedFrameWarp(
                    for: seg.clipID,
                    sourceURL: seg.sourceMediaURL,
                    sourceTimeSeconds: srcTimeSec,
                    orientationRadians: seg.orientationRadians,
                    settings: stab,
                    visibleSourceRect: visibleSourceRect
                ) {
                    img = StabilizationWarpProcessor.apply(warp: warp, to: img)
                    perfStabApplied = true
                }
                perfStabMs += (CFAbsoluteTimeGetCurrent() - stabT0) * 1000.0
            }
        }

        // 1. Crop percentuale in spazio upright (senza spostare il centro geometrico, stile Resolve)
        if t.hasCrop {
            let cropL = orientedW * CGFloat(t.cropLeft / 100.0)
            let cropR = orientedW * CGFloat(t.cropRight / 100.0)
            let cropT = orientedH * CGFloat(t.cropTop / 100.0)
            let cropB = orientedH * CGFloat(t.cropBottom / 100.0)
            let cropRect = CGRect(
                x: cropL,
                y: cropB,
                width: max(1.0, orientedW - cropL - cropR),
                height: max(1.0, orientedH - cropT - cropB)
            )
            img = img.cropped(to: cropRect)
        }

        // 1b. Prospettiva (Pitch / Yaw) in spazio upright prima del transform finale
        if t.hasPerspective, let pFilter = CIFilter(name: "CIPerspectiveTransform") {
            let corners = t.perspectiveCorners(for: CGSize(width: orientedW, height: orientedH))
            pFilter.setValue(img, forKey: kCIInputImageKey)
            pFilter.setValue(CIVector(cgPoint: corners.tl), forKey: "inputTopLeft")
            pFilter.setValue(CIVector(cgPoint: corners.tr), forKey: "inputTopRight")
            pFilter.setValue(CIVector(cgPoint: corners.bl), forKey: "inputBottomLeft")
            pFilter.setValue(CIVector(cgPoint: corners.br), forKey: "inputBottomRight")
            if let pOut = pFilter.outputImage {
                img = pOut.cropped(to: CGRect(x: 0, y: 0, width: orientedW, height: orientedH))
            }
        }

        // 2. Scaling base verso logicalSize
        let fitX = lw / orientedW
        let fitY = lh / orientedH
        let baseScaleX: CGFloat
        let baseScaleY: CGFloat
        switch t.scalingMode {
        case .fit:
            let s = min(fitX, fitY)
            baseScaleX = s
            baseScaleY = s
        case .fill:
            let s = max(fitX, fitY)
            baseScaleX = s
            baseScaleY = s
        case .crop:
            baseScaleX = 1.0
            baseScaleY = 1.0
        case .stretch:
            baseScaleX = fitX
            baseScaleY = fitY
        }

        // 3. Transform utente in spazio bottom-left (coerente con Resolve: +X destra, +Y su, +angle antiorario)
        let autoZoom = CGFloat(t.autoZoomScaleFactor(for: CGSize(width: orientedW, height: orientedH)))
        let segDurSec = max(0.001, CMTimeGetSeconds(CMTimeSubtract(seg.end, seg.start)))
        let segElapsed = max(0.0, CMTimeGetSeconds(CMTimeSubtract(compTime, seg.start)))
        let dynZoom = CGFloat(t.dynamicZoomFactor(atNormalizedProgress: segElapsed / segDurSec))
        let combinedExtraZoom = autoZoom * dynZoom

        let ax = CGFloat(t.anchorX)
        let ay = CGFloat(t.anchorY)
        let px = CGFloat(t.positionX)
        let py = CGFloat(t.positionY)
        let zx = CGFloat(t.zoomX) * combinedExtraZoom * (t.flipHorizontal ? -1.0 : 1.0)
        let zy = CGFloat(t.zoomY) * combinedExtraZoom * (t.flipVertical ? -1.0 : 1.0)
        let rotRad = CGFloat(t.rotationDegrees * .pi / 180.0)

        var transformed: CIImage
        if seg.isStillImage {
            // High-quality Lanczos resampling for logos/graphics/stills before rotation & translation
            let targetSX = abs(baseScaleX * zx) * vpScaleX
            let targetSY = abs(baseScaleY * zy) * vpScaleY
            let signX: CGFloat = zx < 0 ? -1.0 : 1.0
            let signY: CGFloat = zy < 0 ? -1.0 : 1.0
            let scaledImg = Self.applyLanczosScale(img, scaleX: targetSX, scaleY: targetSY)
            let scaledW = orientedW * targetSX
            let scaledH = orientedH * targetSY

            var postT = CGAffineTransform(translationX: -scaledW * 0.5, y: -scaledH * 0.5)
            if signX < 0 || signY < 0 {
                postT = postT.concatenating(CGAffineTransform(scaleX: signX, y: signY))
            }
            if ax != 0 || ay != 0 {
                postT = postT.concatenating(CGAffineTransform(translationX: -ax * vpScaleX, y: -ay * vpScaleY))
            }
            if rotRad != 0 {
                postT = postT.concatenating(CGAffineTransform(rotationAngle: rotRad))
            }
            postT = postT.concatenating(CGAffineTransform(
                translationX: viewportRect.minX + (ax + px + lw * 0.5) * vpScaleX,
                y: viewportRect.minY + (ay + py + lh * 0.5) * vpScaleY
            ))
            transformed = scaledImg.transformed(by: postT).cropped(to: viewportRect)
        } else {
            var logicalT = CGAffineTransform(translationX: -orientedW * 0.5, y: -orientedH * 0.5)
            logicalT = logicalT.concatenating(CGAffineTransform(scaleX: baseScaleX, y: baseScaleY))
            if ax != 0 || ay != 0 {
                logicalT = logicalT.concatenating(CGAffineTransform(translationX: -ax, y: -ay))
            }
            if zx != 1.0 || zy != 1.0 {
                logicalT = logicalT.concatenating(CGAffineTransform(scaleX: zx, y: zy))
            }
            if rotRad != 0 {
                logicalT = logicalT.concatenating(CGAffineTransform(rotationAngle: rotRad))
            }
            logicalT = logicalT.concatenating(CGAffineTransform(translationX: ax + px + lw * 0.5, y: ay + py + lh * 0.5))

            if vpScaleX != 1.0 || vpScaleY != 1.0 || viewportRect.minX != 0 || viewportRect.minY != 0 {
                logicalT = logicalT
                    .concatenating(CGAffineTransform(scaleX: vpScaleX, y: vpScaleY))
                    .concatenating(CGAffineTransform(translationX: viewportRect.minX, y: viewportRect.minY))
            }
            transformed = img.transformed(by: logicalT).cropped(to: viewportRect)
        }

        // 5. Video Fade In / Fade Out opacity dissolve (timeline-only)
        var fadeAlpha: Double = 1.0
        if seg.fadeInSeconds > 0.005 && segElapsed < seg.fadeInSeconds {
            fadeAlpha = min(fadeAlpha, max(0.0, segElapsed / seg.fadeInSeconds))
        }
        let remaining = segDurSec - segElapsed
        if seg.fadeOutSeconds > 0.005 && remaining < seg.fadeOutSeconds {
            fadeAlpha = min(fadeAlpha, max(0.0, remaining / seg.fadeOutSeconds))
        }
        if fadeAlpha < 0.999 {
            transformed = transformed.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(fadeAlpha))
            ])
        }
        pane = transformed.composited(over: pane)
    }

    /// Renderizza un singolo viewport (`R1` o `R2`) applicando crop, scaling stile Resolve, transform utente, LUT (solo video camera) e immagini/loghi sopra con Lanczos.
    private static func renderPane(
        instruction: VisionLUTInstruction,
        compTime: CMTime,
        slot: TimelineResolutionSlot,
        logicalSize: CGSize,
        viewportRect: CGRect,
        gradedSources: [CMPersistentTrackID: (image: CIImage, size: CGSize, seg: VisionLUTInstruction.ClipTransformSegment)],
        lutParams: LUTParameters?,
        isOfflineExport: Bool,
        perfStabMs: inout Double,
        perfStabApplied: inout Bool
    ) -> CIImage {
        var pane = CIImage(color: CIColor.black).cropped(to: viewportRect)
        let lw = max(1.0, logicalSize.width)
        let lh = max(1.0, logicalSize.height)
        let vpScaleX = viewportRect.width / lw
        let vpScaleY = viewportRect.height / lh

        // Pass 1: video tracks + offline banners
        var stillLayers: [(layer: VisionLUTInstruction.TrackLayer, entry: (image: CIImage, size: CGSize, seg: VisionLUTInstruction.ClipTransformSegment))] = []
        for layer in instruction.trackLayers {
            if layer.offlineRanges.contains(where: { CMTimeRangeContainsTime($0, time: compTime) }) {
                let offImg = Self.offlineImage(for: logicalSize)
                    .transformed(by: CGAffineTransform(scaleX: vpScaleX, y: vpScaleY)
                        .concatenating(CGAffineTransform(translationX: viewportRect.minX, y: viewportRect.minY)))
                    .cropped(to: viewportRect)
                pane = offImg.composited(over: pane)
                continue
            }
            guard let entry = gradedSources[layer.trackID] else { continue }
            if entry.seg.isStillImage {
                stillLayers.append((layer, entry))
                continue
            }
            Self.compositeLayer(
                layer: layer, entry: entry, compTime: compTime, slot: slot,
                lw: lw, lh: lh, vpScaleX: vpScaleX, vpScaleY: vpScaleY, viewportRect: viewportRect,
                isOfflineExport: isOfflineExport, pane: &pane,
                perfStabMs: &perfStabMs, perfStabApplied: &perfStabApplied
            )
        }

        // Apply camera LUT to video base before overlaying sRGB/alpha logos & still images
        if let lutParams = lutParams {
            pane = LUTEngine.apply(lutParams, to: pane.clampedToExtent()).cropped(to: viewportRect)
        }

        // Pass 2: still images & transparent logos on top with Lanczos scaling (preserving exact colors & alpha)
        for item in stillLayers {
            Self.compositeLayer(
                layer: item.layer, entry: item.entry, compTime: compTime, slot: slot,
                lw: lw, lh: lh, vpScaleX: vpScaleX, vpScaleY: vpScaleY, viewportRect: viewportRect,
                isOfflineExport: isOfflineExport, pane: &pane,
                perfStabMs: &perfStabMs, perfStabApplied: &perfStabApplied
            )
        }

        return pane.cropped(to: viewportRect)
    }

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func cancelAllPendingVideoCompositionRequests() {}

    public func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        Self.renderRequest(asyncVideoCompositionRequest)
    }

    internal static func renderRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            let reqStart = CFAbsoluteTimeGetCurrent()
            guard let instruction = asyncVideoCompositionRequest.videoCompositionInstruction as? VisionLUTInstruction else {
                asyncVideoCompositionRequest.finishCancelledRequest()
                return
            }

            guard let dstBuffer = asyncVideoCompositionRequest.renderContext.newPixelBuffer() else {
                asyncVideoCompositionRequest.finish(with: NSError(domain: "VisionLUTCompositor", code: -1))
                return
            }

            let isOfflineExport: Bool
            let lutParams: LUTParameters?
            switch instruction.renderMode {
            case .livePlayback:
                isOfflineExport = false
                lutParams = LUTEngine.shared.currentLUTParameters()
            case .offlineExport(let frozenLUT):
                isOfflineExport = true
                lutParams = frozenLUT
            }

            let renderSize = asyncVideoCompositionRequest.renderContext.size
            let renderRect = CGRect(origin: .zero, size: renderSize)
            let compTime = asyncVideoCompositionRequest.compositionTime

            var gradeMs: Double = 0.0
            var gradeApplied = false
            var stabLookupMs: Double = 0.0
            var stabApplied = false

            // Decode + ACEScct grade + orientamento UNA sola volta per track (condiviso tra R1 e R2 in Dual View).
            var gradedSources: [CMPersistentTrackID: (image: CIImage, size: CGSize, seg: VisionLUTInstruction.ClipTransformSegment)] = [:]
            for layer in instruction.trackLayers {
                if layer.offlineRanges.contains(where: { CMTimeRangeContainsTime($0, time: compTime) }) {
                    continue
                }
                guard let seg = layer.segments.first(where: {
                    CMTimeCompare(compTime, $0.start) >= 0 && CMTimeCompare(compTime, $0.end) < 0
                }) ?? layer.segments.first(where: {
                    CMTimeCompare(compTime, $0.start) >= 0 && CMTimeCompare(compTime, $0.end) <= 0
                }) else {
                    continue
                }
                if seg.isStillImage {
                    guard let stillImg = Self.loadStillCIImage(from: seg.sourceMediaURL) else {
                        continue
                    }
                    let oriented = Self.orientSourceImage(
                        stillImg,
                        preferredTransform: .identity,
                        orientationRadians: seg.orientationRadians
                    )
                    gradedSources[layer.trackID] = (image: oriented.image, size: oriented.size, seg: seg)
                    continue
                }
                guard let srcBuffer = asyncVideoCompositionRequest.sourceFrame(byTrackID: layer.trackID) else {
                    continue
                }
                var srcImg = LUTEngine.makeUnColorManagedImage(cvPixelBuffer: srcBuffer)
                let resolvedGrade = isOfflineExport
                    ? seg.colorGrade
                    : LUTEngine.shared.resolvedColorGrade(for: seg.clipID, fallback: seg.colorGrade)
                if !resolvedGrade.isIdentity {
                    let g0 = CFAbsoluteTimeGetCurrent()
                    srcImg = LUTEngine.applyGrade(resolvedGrade, to: srcImg).cropped(to: srcImg.extent)
                    gradeMs += (CFAbsoluteTimeGetCurrent() - g0) * 1000.0
                    gradeApplied = true
                }
                let oriented = Self.orientSourceImage(
                    srcImg,
                    preferredTransform: seg.preferredTransform,
                    orientationRadians: seg.orientationRadians
                )
                gradedSources[layer.trackID] = (image: oriented.image, size: oriented.size, seg: seg)
            }

            let composited: CIImage
            let scopeSource: (image: CIImage, extent: CGRect)

            switch instruction.viewerMode {
            case .primary:
                let pane = Self.renderPane(
                    instruction: instruction,
                    compTime: compTime,
                    slot: .primary,
                    logicalSize: instruction.primaryRenderSize,
                    viewportRect: renderRect,
                    gradedSources: gradedSources,
                    lutParams: lutParams,
                    isOfflineExport: isOfflineExport,
                    perfStabMs: &stabLookupMs,
                    perfStabApplied: &stabApplied
                )
                composited = pane
                scopeSource = (pane, renderRect)

            case .secondary:
                let pane = Self.renderPane(
                    instruction: instruction,
                    compTime: compTime,
                    slot: .secondary,
                    logicalSize: instruction.secondaryRenderSize,
                    viewportRect: renderRect,
                    gradedSources: gradedSources,
                    lutParams: lutParams,
                    isOfflineExport: isOfflineExport,
                    perfStabMs: &stabLookupMs,
                    perfStabApplied: &stabApplied
                )
                composited = pane
                scopeSource = (pane, renderRect)

            case .both:
                let layout = instruction.dualLayout ?? DualViewportLayout.compute(
                    primarySize: instruction.primaryRenderSize,
                    secondarySize: instruction.secondaryRenderSize
                )
                let bg = CIImage(color: CIColor(red: 0.055, green: 0.055, blue: 0.06, alpha: 1.0)).cropped(to: renderRect)
                let paneR1 = Self.renderPane(
                    instruction: instruction,
                    compTime: compTime,
                    slot: .primary,
                    logicalSize: instruction.primaryRenderSize,
                    viewportRect: layout.primaryRect,
                    gradedSources: gradedSources,
                    lutParams: lutParams,
                    isOfflineExport: isOfflineExport,
                    perfStabMs: &stabLookupMs,
                    perfStabApplied: &stabApplied
                )
                let paneR2 = Self.renderPane(
                    instruction: instruction,
                    compTime: compTime,
                    slot: .secondary,
                    logicalSize: instruction.secondaryRenderSize,
                    viewportRect: layout.secondaryRect,
                    gradedSources: gradedSources,
                    lutParams: lutParams,
                    isOfflineExport: isOfflineExport,
                    perfStabMs: &stabLookupMs,
                    perfStabApplied: &stabApplied
                )
                composited = paneR2.composited(over: paneR1.composited(over: bg)).cropped(to: renderRect)
                scopeSource = (paneR1, layout.primaryRect)
            }

            let ciStart = CFAbsoluteTimeGetCurrent()
            LUTEngine.unColorManagedCIContext.render(composited, to: dstBuffer, bounds: renderRect, colorSpace: nil)
            let ciRenderMs = (CFAbsoluteTimeGetCurrent() - ciStart) * 1000.0
            if isOfflineExport {
                LUTEngine.applyRec709ExportColorAttachments(to: dstBuffer)
            } else {
                LUTEngine.applyOutputColorAttachments(to: dstBuffer)
                if VectorscopeEngine.shared.isVisible {
                    VectorscopeEngine.shared.submitFrame(ciImage: scopeSource.image, extent: scopeSource.extent)
                }
                let totalMs = (CFAbsoluteTimeGetCurrent() - reqStart) * 1000.0
                DebugLogger.shared.recordCompositorFrame(
                    totalMs: totalMs,
                    gradeMs: gradeMs,
                    stabLookupMs: stabLookupMs,
                    ciRenderMs: ciRenderMs,
                    stabApplied: stabApplied,
                    gradeApplied: gradeApplied,
                    lutApplied: (lutParams != nil),
                    dualView: (instruction.viewerMode == .both),
                    width: Int(renderSize.width),
                    height: Int(renderSize.height)
                )
            }
            asyncVideoCompositionRequest.finish(withComposedVideoFrame: dstBuffer)
        }
    }
}

/// Compositor ad alta profondità bit (64-bit half-float RGBA) per export HEVC 10-bit e Apple ProRes.
public final class VisionHighBitDepthCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf]]
    }

    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf]]
    }

    public var supportsWideColorSourceFrames: Bool { true }
    public var supportsHDRSourceFrames: Bool { true }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func cancelAllPendingVideoCompositionRequests() {}

    public func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        VisionLUTCompositor.renderRequest(asyncVideoCompositionRequest)
    }
}

public final class CompositionEngine {
    public static let shared = CompositionEngine()

    public struct CachedAssetMetadata {
        public let asset: AVURLAsset
        public let videoTrack: AVAssetTrack?
        public let naturalSize: CGSize
        public let preferredTransform: CGAffineTransform
        public let audioTracks: [AVAssetTrack]
    }

    private var metadataCache: [URL: CachedAssetMetadata] = [:]
    private let cacheLock = NSLock()
    private var offlineBlankVideoURL: URL?

    public init() {}

    private func getCachedOfflineURL() -> URL? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let existing = offlineBlankVideoURL, FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }
        return nil
    }

    private func setCachedOfflineURL(_ url: URL) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        offlineBlankVideoURL = url
    }

    private func ensureOfflineBlankVideoURL() async -> URL? {
        if let existing = getCachedOfflineURL() {
            return existing
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vision_offline_blank_v1.mov")
        if FileManager.default.fileExists(atPath: url.path) {
            setCachedOfflineURL(url)
            return url
        }

        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64
            ]
        )
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)

        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        if let buffer = pb {
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * 64)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            adaptor.append(buffer, withPresentationTime: .zero)
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            adaptor.append(buffer, withPresentationTime: CMTime(value: 1, timescale: 25))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { return nil }
        setCachedOfflineURL(url)
        return url
    }

    private func getCachedMetadata(for url: URL) -> CachedAssetMetadata? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return metadataCache[url]
    }

    private func setCachedMetadata(_ metadata: CachedAssetMetadata, for url: URL) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        metadataCache[url] = metadata
    }

    /// Invalida la cache metadati per uno specifico URL (es. stem audio isolato ricalcolato).
    public func invalidateMetadata(for url: URL) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        metadataCache.removeValue(forKey: url)
    }

    /// Preloads and caches track metadata in memory to guarantee 0ms rebuild latency during trimming and editing
    public func preloadMetadata(for url: URL) async {
        _ = try? await getMetadata(for: url)
    }

    private func getMetadata(for url: URL) async throws -> CachedAssetMetadata {
        if let cached = getCachedMetadata(for: url) {
            return cached
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let vTracks = try await asset.loadTracks(withMediaType: .video)
        let videoTrack = vTracks.first

        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        if let vt = videoTrack {
            naturalSize = try await vt.load(.naturalSize)
            preferredTransform = try await vt.load(.preferredTransform)
        } else {
            naturalSize = .zero
            preferredTransform = .identity
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)

        let metadata = CachedAssetMetadata(
            asset: asset,
            videoTrack: videoTrack,
            naturalSize: naturalSize,
            preferredTransform: preferredTransform,
            audioTracks: audioTracks
        )

        setCachedMetadata(metadata, for: url)
        return metadata
    }

    public func buildComposition(
        from model: TimelineModel,
        forcedSlot: TimelineResolutionSlot? = nil,
        preferOriginalMedia: Bool = false,
        overrideRenderSize: CGSize? = nil,
        overrideFrameDuration: CMTime? = nil,
        renderMode: CompositionRenderMode = .livePlayback,
        useHighBitDepthCompositor: Bool = false,
        includeVideo: Bool = true,
        includeAudio: Bool = true
    ) async throws -> (AVComposition, AVVideoComposition?, AVAudioMix?) {
        let startTime = CFAbsoluteTimeGetCurrent()
        let composition = AVMutableComposition()

        let primarySize = model.format.size
        let secondarySize = model.effectiveSecondaryFormat.size
        let effectiveMode: HybridViewerMode
        if let forced = forcedSlot {
            effectiveMode = (forced == .primary) ? .primary : .secondary
        } else if model.isHybridMode {
            effectiveMode = model.hybridViewerMode
        } else {
            effectiveMode = .primary
        }

        let dualLayout: DualViewportLayout?
        let renderSize: CGSize
        switch effectiveMode {
        case .primary:
            dualLayout = nil
            renderSize = primarySize
        case .secondary:
            dualLayout = nil
            renderSize = secondarySize
        case .both:
            let layout = DualViewportLayout.compute(primarySize: primarySize, secondarySize: secondarySize)
            dualLayout = layout
            renderSize = layout.canvasSize
        }
        let frameRate: Float = model.format.fps

        var compVideoTracks: [Int: AVMutableCompositionTrack] = [:]
        var clipTransforms: [Int: [VisionLUTInstruction.ClipTransformSegment]] = [:]
        var offlineVideoRanges: [Int: [CMTimeRange]] = [:]
        var audioMixParameters: [AVMutableAudioMixInputParameters] = []
        var totalClipsCount = 0
        var urlExistsCache: [URL: Bool] = [:]

        if case .livePlayback = renderMode {
            LUTEngine.shared.syncLiveColorGrades(from: model.videoTracks)
            LiveTransformEngine.shared.sync(from: model)
            LiveStabilizationEngine.shared.sync(from: model)
        }

        func fileExistsCached(_ url: URL) -> Bool {
            if let cached = urlExistsCache[url] { return cached }
            let exists = FileManager.default.fileExists(atPath: url.path)
            urlExistsCache[url] = exists
            return exists
        }

        func resolvedClipURL(_ clip: TimelineClip) -> URL {
            if preferOriginalMedia && fileExistsCached(clip.mediaItem.url) {
                return clip.mediaItem.url
            }
            return clip.mediaItem.effectiveURL
        }

        // 1. Populate Video Tracks that have clips and are enabled
        for track in (includeVideo ? model.videoTracks : []) {
            guard track.isEnabled else { continue }
            guard !track.clips.isEmpty else { continue }
            
            guard let compTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            compVideoTracks[track.id] = compTrack
            clipTransforms[track.id] = []
            offlineVideoRanges[track.id] = []

            for clip in track.clips {
                guard clip.isEnabled else { continue }
                let effURL = resolvedClipURL(clip)
                let isAvailable = !clip.isOrphan && fileExistsCached(effURL)
                if !isAvailable {
                    DebugLogger.shared.log("Media offline per '\(clip.mediaItem.name)' in V\(track.id + 1)", level: .warning)
                    if let blankURL = await ensureOfflineBlankVideoURL(),
                       let blankMeta = try? await getMetadata(for: blankURL),
                       let blankTrack = blankMeta.videoTrack {
                        let baseRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 25))
                        if (try? compTrack.insertTimeRange(baseRange, of: blankTrack, at: clip.timelineStart)) != nil {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: baseRange.duration)
                            compTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }
                    }
                    offlineVideoRanges[track.id]?.append(CMTimeRange(start: clip.timelineStart, duration: clip.duration))
                    totalClipsCount += 1
                    continue
                }
                totalClipsCount += 1
                if clip.mediaItem.isStillImage {
                    if let blankURL = await ensureOfflineBlankVideoURL(),
                       let blankMeta = try? await getMetadata(for: blankURL),
                       let blankTrack = blankMeta.videoTrack {
                        let baseRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 25))
                        if (try? compTrack.insertTimeRange(baseRange, of: blankTrack, at: clip.timelineStart)) != nil {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: baseRange.duration)
                            compTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }
                    }
                    let tPrimary = model.resolvedTransform(for: clip, slot: .primary)
                    let tSecondary = model.resolvedTransform(for: clip, slot: .secondary)
                    clipTransforms[track.id]?.append(VisionLUTInstruction.ClipTransformSegment(
                        clipID: clip.id,
                        start: clip.timelineStart,
                        end: clip.timelineEnd,
                        sourceInSeconds: 0.0,
                        speed: 1.0,
                        sourceMediaURL: effURL,
                        naturalSize: clip.mediaItem.resolution.width > 0 ? clip.mediaItem.resolution : CGSize(width: 1920, height: 1080),
                        preferredTransform: .identity,
                        orientationRadians: clip.orientation.radians,
                        transformPrimary: tPrimary,
                        transformSecondary: tSecondary,
                        colorGrade: .identity,
                        stabilization: ClipStabilization(),
                        fadeInSeconds: clip.fadeInSeconds,
                        fadeOutSeconds: clip.fadeOutSeconds,
                        isStillImage: true
                    ))
                    continue
                }
                do {
                    let metadata = try await getMetadata(for: effURL)
                    if let videoTrack = metadata.videoTrack {
                        try compTrack.insertTimeRange(
                            clip.sourceTimeRange,
                            of: videoTrack,
                            at: clip.timelineStart
                        )

                        if clip.speed != 1.0 && clip.speed > 0 {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                            compTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }

                        let tPrimary = model.resolvedTransform(for: clip, slot: .primary)
                        let tSecondary = model.resolvedTransform(for: clip, slot: .secondary)
                        let grade = clip.colorGrade
                        let stabSourceURL = VideoStabilizationEngine.shared.sourceVideoURL(for: clip)
                        clipTransforms[track.id]?.append(VisionLUTInstruction.ClipTransformSegment(
                            clipID: clip.id,
                            start: clip.timelineStart,
                            end: clip.timelineEnd,
                            sourceInSeconds: max(0.0, CMTimeGetSeconds(clip.sourceIn)),
                            speed: clip.speed > 0.0 ? clip.speed : 1.0,
                            sourceMediaURL: stabSourceURL,
                            naturalSize: metadata.naturalSize,
                            preferredTransform: metadata.preferredTransform,
                            orientationRadians: clip.orientation.radians,
                            transformPrimary: tPrimary,
                            transformSecondary: tSecondary,
                            colorGrade: grade,
                            stabilization: clip.stabilization,
                            fadeInSeconds: clip.fadeInSeconds,
                            fadeOutSeconds: clip.fadeOutSeconds
                        ))
                    }
                } catch {
                    DebugLogger.shared.log("ERRORE inserimento video '\(clip.mediaItem.name)': \(error)", level: .error)
                }
            }
        }

        // 2. Populate Audio Tracks that have clips and are enabled (mute check), reusing channel tracks per TimelineTrack
        //    so 65 clips x 4 channels uses only 4 composition tracks instead of 260 parallel pipelines.
        for track in (includeAudio ? model.audioTracks : []) {
            guard track.isEnabled else { continue }
            guard !track.clips.isEmpty else { continue }

            let trackGain = track.linearGain
            let duckEnvelope = AudioDuckerEngine.shared.cachedEnvelope(for: model, targetTrackId: track.id)

            var trackAudioChannels: [AVMutableCompositionTrack] = []
            var isolatedAudioTracks: [AVMutableCompositionTrack] = []
            var spilloverAudioTracks: [AVMutableCompositionTrack] = []
            var audioSegmentsByTrackID: [CMPersistentTrackID: [(start: CMTime, duration: CMTime, gain: Float, fadeIn: Double, fadeOut: Double)]] = [:]

            func insertDryAudio(for clip: TimelineClip, metadata: CachedAssetMetadata, gain: Float, fadeIn: Double, fadeOut: Double) {
                for (chIdx, srcAudioTrack) in metadata.audioTracks.enumerated() {
                    let compAudioTrack: AVMutableCompositionTrack
                    if chIdx < trackAudioChannels.count {
                        compAudioTrack = trackAudioChannels[chIdx]
                    } else if let newTrack = composition.addMutableTrack(
                        withMediaType: .audio,
                        preferredTrackID: kCMPersistentTrackID_Invalid
                    ) {
                        trackAudioChannels.append(newTrack)
                        compAudioTrack = newTrack
                    } else {
                        continue
                    }

                    do {
                        try compAudioTrack.insertTimeRange(
                            clip.sourceTimeRange,
                            of: srcAudioTrack,
                            at: clip.timelineStart
                        )
                        if clip.speed != 1.0 && clip.speed > 0 {
                            let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                            compAudioTrack.scaleTimeRange(insertedRange, toDuration: clip.duration)
                        }
                        audioSegmentsByTrackID[compAudioTrack.trackID, default: []].append(
                            (start: clip.timelineStart, duration: clip.duration, gain: gain, fadeIn: fadeIn, fadeOut: fadeOut)
                        )
                    } catch {
                        // Overlapping clip fallback on dedicated spillover track
                        if let spill = composition.addMutableTrack(
                            withMediaType: .audio,
                            preferredTrackID: kCMPersistentTrackID_Invalid
                        ) {
                            try? spill.insertTimeRange(
                                clip.sourceTimeRange,
                                of: srcAudioTrack,
                                at: clip.timelineStart
                            )
                            if clip.speed != 1.0 && clip.speed > 0 {
                                let insertedRange = CMTimeRange(start: clip.timelineStart, duration: clip.sourceDuration)
                                spill.scaleTimeRange(insertedRange, toDuration: clip.duration)
                            }
                            spilloverAudioTracks.append(spill)
                            audioSegmentsByTrackID[spill.trackID, default: []].append(
                                (start: clip.timelineStart, duration: clip.duration, gain: gain, fadeIn: fadeIn, fadeOut: fadeOut)
                            )
                        }
                    }
                }
            }

            for clip in track.clips {
                guard clip.isEnabled else { continue }
                guard !clip.isOrphan else { continue }
                let effURL = resolvedClipURL(clip)
                guard fileExistsCached(effURL) else {
                    DebugLogger.shared.log("Media offline per '\(clip.mediaItem.name)' in A\(track.id + 1)", level: .warning)
                    continue
                }
                let clipGain = clip.linearGain * trackGain
                let clipFadeIn = clip.fadeInSeconds
                let clipFadeOut = clip.fadeOutSeconds
                do {
                    let metadata = try await getMetadata(for: effURL)
                    let vi = model.effectiveVoiceIsolation(for: clip, on: track)
                    var handledWithVoiceIsolation = false

                    if vi.isActive {
                        if let stem = VoiceIsolationEngine.shared.cachedStem(for: clip, effectiveVI: vi),
                           fileExistsCached(stem.fileURL) {
                            let mix = Float(vi.clampedIntensity)
                            do {
                                let stemMeta = try await getMetadata(for: stem.fileURL)
                                let stemDurCM = try await stemMeta.asset.load(.duration)
                                let stemDurSec = max(0.0, CMTimeGetSeconds(stemDurCM))
                                if let stemSrcTrack = stemMeta.audioTracks.first {
                                    let stemOffsetSec = max(0.0, CMTimeGetSeconds(clip.sourceIn) - stem.rangeStartSeconds)
                                    let stemMaxDur = max(0.0, stemDurSec - stemOffsetSec)
                                    let reqSrcDur = max(0.01, CMTimeGetSeconds(clip.sourceDuration))
                                    let safeSrcDur = min(reqSrcDur, stemMaxDur)
                                    if safeSrcDur > 0.01 {
                                        let stemRange = CMTimeRange(
                                            start: CMTime(seconds: stemOffsetSec, preferredTimescale: 48000),
                                            duration: CMTime(seconds: safeSrcDur, preferredTimescale: 48000)
                                        )
                                        let stemTargetDur = (clip.speed != 1.0 && clip.speed > 0)
                                            ? CMTime(seconds: safeSrcDur / clip.speed, preferredTimescale: 48000)
                                            : stemRange.duration

                                        let stemCompTrack: AVMutableCompositionTrack?
                                        if let existing = isolatedAudioTracks.first {
                                            stemCompTrack = existing
                                        } else if let created = composition.addMutableTrack(
                                            withMediaType: .audio,
                                            preferredTrackID: kCMPersistentTrackID_Invalid
                                        ) {
                                            isolatedAudioTracks.append(created)
                                            stemCompTrack = created
                                        } else {
                                            stemCompTrack = nil
                                        }

                                        if let stemTrack = stemCompTrack {
                                            let wetGain = (mix >= 0.995) ? clipGain : (clipGain * mix)
                                            do {
                                                try stemTrack.insertTimeRange(stemRange, of: stemSrcTrack, at: clip.timelineStart)
                                                if clip.speed != 1.0 && clip.speed > 0 {
                                                    stemTrack.scaleTimeRange(
                                                        CMTimeRange(start: clip.timelineStart, duration: stemRange.duration),
                                                        toDuration: stemTargetDur
                                                    )
                                                }
                                                audioSegmentsByTrackID[stemTrack.trackID, default: []].append(
                                                    (start: clip.timelineStart, duration: stemTargetDur, gain: wetGain, fadeIn: clipFadeIn, fadeOut: clipFadeOut)
                                                )
                                            } catch {
                                                if let spill = composition.addMutableTrack(
                                                    withMediaType: .audio,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid
                                                ) {
                                                    try spill.insertTimeRange(stemRange, of: stemSrcTrack, at: clip.timelineStart)
                                                    if clip.speed != 1.0 && clip.speed > 0 {
                                                        spill.scaleTimeRange(
                                                            CMTimeRange(start: clip.timelineStart, duration: stemRange.duration),
                                                            toDuration: stemTargetDur
                                                        )
                                                    }
                                                    spilloverAudioTracks.append(spill)
                                                    audioSegmentsByTrackID[spill.trackID, default: []].append(
                                                        (start: clip.timelineStart, duration: stemTargetDur, gain: wetGain, fadeIn: clipFadeIn, fadeOut: clipFadeOut)
                                                    )
                                                }
                                            }

                                            if mix < 0.995 {
                                                insertDryAudio(
                                                    for: clip,
                                                    metadata: metadata,
                                                    gain: clipGain * (1.0 - mix),
                                                    fadeIn: clipFadeIn,
                                                    fadeOut: clipFadeOut
                                                )
                                            }
                                            handledWithVoiceIsolation = true
                                        }
                                    }
                                }
                            } catch {
                                DebugLogger.shared.log("Fallback audio originale per stem VI '\(clip.mediaItem.name)': \(error)", level: .warning)
                            }
                        }
                    }

                    if !handledWithVoiceIsolation {
                        insertDryAudio(
                            for: clip,
                            metadata: metadata,
                            gain: clipGain,
                            fadeIn: clipFadeIn,
                            fadeOut: clipFadeOut
                        )
                    }
                } catch {
                    DebugLogger.shared.log("ERRORE inserimento audio '\(clip.mediaItem.name)': \(error)", level: .error)
                }
            }

            for chTrack in trackAudioChannels + isolatedAudioTracks + spilloverAudioTracks {
                let inputParam = AVMutableAudioMixInputParameters(track: chTrack)
                if track.channelFormat == .mono, let monoTap = AudioMonoDownmixTap.makeTap() {
                    inputParam.audioTapProcessor = monoTap
                }
                let segs = (audioSegmentsByTrackID[chTrack.trackID] ?? []).sorted { CMTimeCompare($0.start, $1.start) < 0 }
                if segs.isEmpty {
                    inputParam.setVolume(trackGain, at: .zero)
                } else if let env = duckEnvelope, !env.points.isEmpty {
                    let minStepSec = 1.0 / 600.0
                    for seg in segs {
                        let startSec = CMTimeGetSeconds(seg.start)
                        let durSec = CMTimeGetSeconds(seg.duration)
                        guard durSec > 0.01 else { continue }
                        let endSec = startSec + durSec
                        let fadeInSec = min(max(0.0, seg.fadeIn), durSec)
                        let fadeOutSec = min(max(0.0, seg.fadeOut), max(0.0, durSec - fadeInSec))
                        let baseGain = max(0.0, seg.gain)

                        var ts: [Double] = [startSec, endSec]
                        if fadeInSec > 0.005 { ts.append(startSec + fadeInSec) }
                        if fadeOutSec > 0.005 { ts.append(endSec - fadeOutSec) }
                        for pt in env.points where pt.timeSec > startSec + minStepSec && pt.timeSec < endSec - minStepSec {
                            ts.append(pt.timeSec)
                        }
                        ts.sort()
                        var dedup: [Double] = []
                        dedup.reserveCapacity(ts.count)
                        for t in ts {
                            if let last = dedup.last, t - last < minStepSec * 2.0 { continue }
                            dedup.append(t)
                        }
                        if dedup.count < 2 {
                            inputParam.setVolume(baseGain * env.linearGain(at: startSec), at: seg.start)
                            continue
                        }

                        func fadeFactor(at t: Double) -> Float {
                            var f: Double = 1.0
                            let local = t - startSec
                            if fadeInSec > 0.005 && local < fadeInSec {
                                f = min(f, max(0.0, local / fadeInSec))
                            }
                            let rem = endSec - t
                            if fadeOutSec > 0.005 && rem < fadeOutSec {
                                f = min(f, max(0.0, rem / fadeOutSec))
                            }
                            return Float(f)
                        }

                        for i in 0..<(dedup.count - 1) {
                            let t0 = dedup[i]
                            let t1 = dedup[i + 1]
                            let dt = t1 - t0
                            guard dt >= minStepSec else { continue }
                            let g0 = baseGain * fadeFactor(at: t0) * env.linearGain(at: t0)
                            let g1 = baseGain * fadeFactor(at: t1) * env.linearGain(at: t1)
                            let cmStart = CMTime(seconds: t0, preferredTimescale: 600)
                            let cmDur = CMTime(seconds: max(minStepSec, dt - (i == dedup.count - 2 ? minStepSec : 0.0)), preferredTimescale: 600)
                            if CMTimeGetSeconds(cmDur) >= minStepSec {
                                inputParam.setVolumeRamp(
                                    fromStartVolume: g0,
                                    toEndVolume: g1,
                                    timeRange: CMTimeRange(start: cmStart, duration: cmDur)
                                )
                            }
                        }
                    }
                } else {
                    let oneTick = CMTime(value: 1, timescale: 600)
                    for seg in segs {
                        let durSec = CMTimeGetSeconds(seg.duration)
                        guard durSec > 0.01 else { continue }
                        let fadeInSec = min(max(0.0, seg.fadeIn), durSec)
                        let fadeOutSec = min(max(0.0, seg.fadeOut), max(0.0, durSec - fadeInSec))
                        let gain = max(0.0, seg.gain)
                        let segEnd = CMTimeAdd(seg.start, seg.duration)

                        var outStart: CMTime? = nil
                        var safeOutDur: CMTime = .zero
                        if fadeOutSec > 0.005 {
                            safeOutDur = max(oneTick, CMTimeSubtract(CMTime(seconds: fadeOutSec, preferredTimescale: 600), oneTick))
                            let candidateStart = CMTimeSubtract(segEnd, CMTimeAdd(safeOutDur, oneTick))
                            if CMTimeCompare(candidateStart, seg.start) >= 0 {
                                outStart = candidateStart
                            }
                        }

                        if fadeInSec > 0.005 {
                            var inDur = max(oneTick, CMTime(seconds: fadeInSec, preferredTimescale: 600))
                            if let oStart = outStart {
                                let maxIn = CMTimeSubtract(oStart, seg.start)
                                if CMTimeCompare(maxIn, oneTick) >= 0 && CMTimeCompare(inDur, maxIn) > 0 {
                                    inDur = maxIn
                                }
                            }
                            inputParam.setVolumeRamp(
                                fromStartVolume: 0.0,
                                toEndVolume: gain,
                                timeRange: CMTimeRange(start: seg.start, duration: inDur)
                            )
                        } else {
                            inputParam.setVolume(gain, at: seg.start)
                        }

                        if let oStart = outStart {
                            inputParam.setVolumeRamp(
                                fromStartVolume: gain,
                                toEndVolume: 0.0,
                                timeRange: CMTimeRange(start: oStart, duration: safeOutDur)
                            )
                        }
                    }
                }
                audioMixParameters.append(inputParam)
            }
        }

        // Build Audio Mix if active
        var audioMix: AVMutableAudioMix? = nil
        if !audioMixParameters.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioMixParameters
            audioMix = mix
        }

        // If timeline has offline audio-only clips extending beyond composition.duration, pad a silent video range so playback works
        if includeVideo && CMTimeCompare(composition.duration, model.totalDuration) < 0 {
            let anyOfflineAudio = model.audioTracks.contains { tr in
                tr.isEnabled && tr.clips.contains { $0.isOrphan || !fileExistsCached(resolvedClipURL($0)) }
            }
            if anyOfflineAudio,
               let blankURL = await ensureOfflineBlankVideoURL(),
               let blankMeta = try? await getMetadata(for: blankURL),
               let blankTrack = blankMeta.videoTrack,
               let padTrack = compVideoTracks[0] ?? composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let targetTrackId = compVideoTracks.first(where: { $0.value === padTrack })?.key ?? 0
                compVideoTracks[targetTrackId] = padTrack
                let startT = composition.duration
                let missingDur = CMTimeSubtract(model.totalDuration, startT)
                if CMTimeGetSeconds(missingDur) > 0.01 {
                    let baseRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 25))
                    if (try? padTrack.insertTimeRange(baseRange, of: blankTrack, at: startT)) != nil {
                        padTrack.scaleTimeRange(CMTimeRange(start: startT, duration: baseRange.duration), toDuration: missingDur)
                        var arr = offlineVideoRanges[targetTrackId] ?? []
                        arr.append(CMTimeRange(start: startT, duration: missingDur))
                        offlineVideoRanges[targetTrackId] = arr
                    }
                }
            }
        }

        // 3. Build Video Composition if we have active video tracks
        // composition.duration is synchronous and instant in memory!
        let totalDuration = composition.duration
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

        var videoComposition: AVVideoComposition? = nil
        if includeVideo && CMTimeCompare(totalDuration, .zero) > 0 && !compVideoTracks.isEmpty {
            let vComp = AVMutableVideoComposition()
            vComp.renderSize = overrideRenderSize ?? renderSize
            vComp.frameDuration = overrideFrameDuration ?? VideoExportFPSOption.exactFrameDuration(for: frameRate)

            // Always attach VisionLUTCompositor (or VisionHighBitDepthCompositor for 10-bit/ProRes export)
            // so Color Grading, LUT, Transform/Crop, and Offline frames share the exact same GPU math.
            var layers: [VisionLUTInstruction.TrackLayer] = []
            for track in model.videoTracks where track.isEnabled {
                if let compTrack = compVideoTracks[track.id] {
                    let segs = clipTransforms[track.id] ?? []
                    let offRanges = offlineVideoRanges[track.id] ?? []
                    layers.append(VisionLUTInstruction.TrackLayer(trackID: compTrack.trackID, segments: segs, offlineRanges: offRanges))
                }
            }
            if layers.isEmpty, let firstTrack = compVideoTracks.sorted(by: { $0.key < $1.key }).first {
                let offRanges = offlineVideoRanges[firstTrack.key] ?? []
                layers.append(VisionLUTInstruction.TrackLayer(trackID: firstTrack.value.trackID, segments: [], offlineRanges: offRanges))
            }
            // Keep vComp input pipeline at 1-1-1 (ITU_R_709_2) so CoreVideo delivers EXACT raw camera V-Log code values
            // to both 32BGRA (live) and 64RGBAHalf (10-bit HEVC / ProRes export).
            // Setting vComp.colorTransferFunction = IEC_sRGB causes CoreVideo to linearize 64RGBAHalf inputs (pow(x, 2.2),
            // crushing shadows to pure black!) and lift 32BGRA inputs (+8/255) before our V-Log LUT runs.
            // Output tagging to 1-13-1 (IEC_sRGB) is applied strictly AFTER rendering on dstBuffer & AVAssetWriter.
            vComp.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            vComp.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            vComp.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            if case .offlineExport = renderMode {
                vComp.customVideoCompositorClass = useHighBitDepthCompositor
                    ? VisionHighBitDepthCompositor.self
                    : VisionLUTCompositor.self
            } else {
                vComp.customVideoCompositorClass = VisionLUTCompositor.self
            }
            vComp.instructions = [VisionLUTInstruction(
                timeRange: CMTimeRange(start: .zero, duration: totalDuration),
                trackLayers: layers,
                viewerMode: effectiveMode,
                primaryRenderSize: primarySize,
                secondaryRenderSize: secondarySize,
                dualLayout: dualLayout,
                renderMode: renderMode
            )]
            videoComposition = vComp
        }

        let viActiveCount = model.audioTracks.filter(\.isEnabled).flatMap(\.clips).filter { $0.isEnabled && $0.voiceIsolation.isActive }.count
        let viStemHitsCount = model.audioTracks.filter(\.isEnabled).flatMap(\.clips).filter { $0.isEnabled && $0.voiceIsolation.isActive && VoiceIsolationEngine.shared.cachedStem(for: $0) != nil }.count
        let stabActiveCount = model.videoTracks.filter(\.isEnabled).flatMap(\.clips).filter { $0.isEnabled && $0.stabilization.isActive }.count
        let videoClipsTotal = model.videoTracks.filter(\.isEnabled).reduce(0) { $0 + $1.clips.filter(\.isEnabled).count }
        let audioClipsTotal = model.audioTracks.filter(\.isEnabled).reduce(0) { $0 + $1.clips.filter(\.isEnabled).count }
        DebugLogger.shared.recordCompositionBuild(
            totalMs: Double(elapsedMs),
            videoClips: videoClipsTotal,
            audioClips: audioClipsTotal,
            viActiveClips: viActiveCount,
            viStemHits: viStemHitsCount,
            stabActiveClips: stabActiveCount,
            viewerMode: effectiveMode.rawValue,
            renderSize: overrideRenderSize ?? renderSize
        )
        DebugLogger.shared.log(
            "Composizione rigenerata in \(elapsedMs)ms (\(totalClipsCount) clip | VI:\(viStemHitsCount)/\(viActiveCount) | STAB:\(stabActiveCount) | \(effectiveMode.rawValue))",
            level: .playback
        )

        return (composition, videoComposition, audioMix)
    }

    @MainActor
    public func createPlayerItem(from model: TimelineModel, forcedSlot: TimelineResolutionSlot? = nil) async throws -> AVPlayerItem? {
        guard CMTimeCompare(model.totalDuration, .zero) > 0 else {
            return nil
        }
        let (composition, videoComp, audioMix) = try await buildComposition(from: model, forcedSlot: forcedSlot)
        guard CMTimeCompare(composition.duration, .zero) > 0 else {
            return nil
        }
        let item = AVPlayerItem(asset: composition)
        if let videoComp = videoComp {
            item.videoComposition = videoComp
        }
        if let audioMix = audioMix {
            item.audioMix = audioMix
        }
        return item
    }
}
