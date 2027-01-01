import Foundation
import CoreImage
import CoreGraphics
import Metal
import simd

/// Warping GPU non-distruttivo a 16-bit half-float (`RGBAh`) con interpolazione **Lanczos-3 (6×6) anti-ringing**
/// per preservare massima nitidezza 4K 10-bit sia con omografia globale (`Perspective`/`Similarity`/`Translation`)
/// sia con griglia elastica `16×9` (`MeshFlow Pro`).
public final class StabilizationWarpProcessor: CIImageProcessorKernel {
    private struct StabWarpUniforms {
        var mode: Int32 // 0 = omografia 3×3, 1 = mesh 17×10
        var meshCols: Int32
        var meshRows: Int32
        var zoom: Float
        var zoomCenterU: Float
        var zoomCenterV: Float
        var extMinX: Float
        var extMaxY: Float
        var extWidth: Float
        var extHeight: Float
        var outMinX: Float
        var outMaxY: Float
        var outRegionW: Int32
        var outRegionH: Int32
        var inMinX: Float
        var inMaxY: Float
        var inRegionW: Int32
        var inRegionH: Int32
        var h00: Float
        var h01: Float
        var h02: Float
        var h10: Float
        var h11: Float
        var h12: Float
        var h20: Float
        var h21: Float
        var h22: Float
    }

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct StabWarpUniforms {
        int mode;
        int meshCols;
        int meshRows;
        float zoom;
        float zoomCenterU;
        float zoomCenterV;
        float extMinX;
        float extMaxY;
        float extWidth;
        float extHeight;
        float outMinX;
        float outMaxY;
        int outRegionW;
        int outRegionH;
        float inMinX;
        float inMaxY;
        int inRegionW;
        int inRegionH;
        float h00;
        float h01;
        float h02;
        float h10;
        float h11;
        float h12;
        float h20;
        float h21;
        float h22;
    };

    inline float lanczos3Weight(float x) {
        float ax = fabs(x);
        if (ax < 1e-5f) {
            return 1.0f;
        }
        if (ax >= 3.0f) {
            return 0.0f;
        }
        const float pi = 3.14159265358979323846f;
        float pix = pi * ax;
        float sinc1 = sin(pix) / pix;
        float sinc2 = sin(pix * (1.0f / 3.0f)) / (pix * (1.0f / 3.0f));
        return sinc1 * sinc2;
    }

    inline float4 sampleLanczos3(
        texture2d<float, access::read> tex,
        float px,
        float py,
        int minX,
        int maxX,
        int minY,
        int maxY
    ) {
        int ix = int(floor(px));
        int iy = int(floor(py));
        float fx = px - float(ix);
        float fy = py - float(iy);

        float wx[6];
        float wy[6];
        for (int k = 0; k < 6; k++) {
            float d = float(k - 2);
            wx[k] = lanczos3Weight(d - fx);
            wy[k] = lanczos3Weight(d - fy);
        }

        float4 acc = float4(0.0f);
        float wSum = 0.0f;
        float4 minCol = float4(1e10f);
        float4 maxCol = float4(-1e10f);

        for (int j = 0; j < 6; j++) {
            int sy = clamp(iy + j - 2, minY, maxY);
            float wRow = wy[j];
            for (int i = 0; i < 6; i++) {
                int sx = clamp(ix + i - 2, minX, maxX);
                float4 s = tex.read(uint2(uint(sx), uint(sy)));
                if (i >= 2 && i <= 3 && j >= 2 && j <= 3) {
                    minCol = min(minCol, s);
                    maxCol = max(maxCol, s);
                }
                float wt = wx[i] * wRow;
                acc += s * wt;
                wSum += wt;
            }
        }
        float4 res = (wSum > 1e-6f) ? (acc / wSum) : float4(0.0f, 0.0f, 0.0f, 1.0f);
        // Anti-ringing soft clamp against local 2x2 neighborhood
        return clamp(res, minCol - 0.02f, maxCol + 0.02f);
    }

    kernel void vision_stabilize_warp(
        texture2d<float, access::read> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant StabWarpUniforms& u [[buffer(0)]],
        constant float2* meshVerts [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint maxOutW = min(outTex.get_width(), uint(max(0, u.outRegionW)));
        uint maxOutH = min(outTex.get_height(), uint(max(0, u.outRegionH)));
        if (gid.x >= maxOutW || gid.y >= maxOutH) { return; }

        float extW = max(1.0f, u.extWidth);
        float extH = max(1.0f, u.extHeight);
        float outCiX = u.outMinX + float(gid.x) + 0.5f;
        float outCiY = u.outMaxY - (float(gid.y) + 0.5f);
        float2 uv = float2((outCiX - u.extMinX) / extW, (u.extMaxY - outCiY) / extH);

        // Applica zoom centrato attorno al centro della porzione visibile (R1/R2) prima della proiezione inversa
        float z = max(1.0f, u.zoom);
        float2 zc = float2(u.zoomCenterU, u.zoomCenterV);
        float2 zuv = (uv - zc) / z + zc;

        float2 srcUV = zuv;
        if (u.mode == 1) {
            float gx = clamp(zuv.x, 0.0f, 1.0f) * float(u.meshCols);
            float gy = clamp(zuv.y, 0.0f, 1.0f) * float(u.meshRows);
            int c0 = clamp(int(floor(gx)), 0, u.meshCols - 1);
            int r0 = clamp(int(floor(gy)), 0, u.meshRows - 1);
            float fx = gx - float(c0);
            float fy = gy - float(r0);
            int vCols = u.meshCols + 1;
            float2 p00 = meshVerts[r0 * vCols + c0];
            float2 p10 = meshVerts[r0 * vCols + c0 + 1];
            float2 p01 = meshVerts[(r0 + 1) * vCols + c0];
            float2 p11 = meshVerts[(r0 + 1) * vCols + c0 + 1];
            float2 top = mix(p00, p10, fx);
            float2 bot = mix(p01, p11, fx);
            srcUV = mix(top, bot, fy);
        } else {
            float den = u.h20 * zuv.x + u.h21 * zuv.y + u.h22;
            if (fabs(den) < 1e-6f) {
                outTex.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
                return;
            }
            srcUV = float2(
                (u.h00 * zuv.x + u.h01 * zuv.y + u.h02) / den,
                (u.h10 * zuv.x + u.h11 * zuv.y + u.h12) / den
            );
        }

        if (srcUV.x < 0.0f || srcUV.x > 1.0f || srcUV.y < 0.0f || srcUV.y > 1.0f) {
            outTex.write(float4(0.0f, 0.0f, 0.0f, 1.0f), gid);
            return;
        }

        float srcCiX = u.extMinX + srcUV.x * extW;
        float srcCiY = u.extMaxY - srcUV.y * extH;
        float px = (srcCiX - u.inMinX) - 0.5f;
        float py = (u.inMaxY - srcCiY) - 0.5f;
        int inW = min(int(inTex.get_width()), max(1, u.inRegionW));
        int inH = min(int(inTex.get_height()), max(1, u.inRegionH));
        int minSX = clamp(int(floor(u.extMinX - u.inMinX)), 0, inW - 1);
        int maxSX = clamp(int(ceil(u.extMinX + extW - u.inMinX)) - 1, minSX, inW - 1);
        int minSY = clamp(int(floor(u.inMaxY - u.extMaxY)), 0, inH - 1);
        int maxSY = clamp(int(ceil(u.inMaxY - (u.extMaxY - extH))) - 1, minSY, inH - 1);
        float4 color = sampleLanczos3(inTex, px, py, minSX, maxSX, minSY, maxSY);
        outTex.write(float4(max(color.rgb, 0.0f), 1.0f), gid);
    }
    """

    private static let pipelineState: MTLComputePipelineState? = {
        guard let device = LUTEngine.sharedMetalDevice,
              let lib = try? device.makeLibrary(source: metalSource, options: nil),
              let fn = lib.makeFunction(name: "vision_stabilize_warp") else {
            return nil
        }
        return try? device.makeComputePipelineState(function: fn)
    }()

    public override class var outputFormat: CIFormat { .RGBAh }
    public override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    public override class var synchronizeInputs: Bool { false }

    /// CRITICAL: restituisce sempre l'intero `inputExtent` così CoreImage non taglia mai i bordi/tile durante il warp.
    public override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        if let extent = arguments?["inputExtent"] as? CGRect, !extent.isEmpty {
            return extent
        }
        return outputRect
    }

    public override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let pso = pipelineState else { return }

        let h = (arguments?["invHomography"] as? [Float]) ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
        let modeInt: Int32 = ((arguments?["useMesh"] as? Bool) == true) ? 1 : 0
        let meshCols = Int32((arguments?["meshCols"] as? Int) ?? 16)
        let meshRows = Int32((arguments?["meshRows"] as? Int) ?? 9)
        let zoom = (arguments?["zoom"] as? Float) ?? 1.0
        let zoomCenterU = (arguments?["zoomCenterU"] as? Float) ?? 0.5
        let zoomCenterV = (arguments?["zoomCenterV"] as? Float) ?? 0.5
        let ext = (arguments?["inputExtent"] as? CGRect) ?? input.region
        let outReg = output.region
        let inReg = input.region
        let outRegW = max(1, Int(outReg.width.rounded()))
        let outRegH = max(1, Int(outReg.height.rounded()))
        let inRegW = max(1, Int(inReg.width.rounded()))
        let inRegH = max(1, Int(inReg.height.rounded()))

        var uniforms = StabWarpUniforms(
            mode: modeInt,
            meshCols: meshCols,
            meshRows: meshRows,
            zoom: max(1.0, zoom),
            zoomCenterU: zoomCenterU,
            zoomCenterV: zoomCenterV,
            extMinX: Float(ext.minX),
            extMaxY: Float(ext.maxY),
            extWidth: Float(max(1.0, ext.width)),
            extHeight: Float(max(1.0, ext.height)),
            outMinX: Float(outReg.minX),
            outMaxY: Float(outReg.maxY),
            outRegionW: Int32(outRegW),
            outRegionH: Int32(outRegH),
            inMinX: Float(inReg.minX),
            inMaxY: Float(inReg.maxY),
            inRegionW: Int32(inRegW),
            inRegionH: Int32(inRegH),
            h00: h.count > 0 ? h[0] : 1,
            h01: h.count > 1 ? h[1] : 0,
            h02: h.count > 2 ? h[2] : 0,
            h10: h.count > 3 ? h[3] : 0,
            h11: h.count > 4 ? h[4] : 1,
            h12: h.count > 5 ? h[5] : 0,
            h20: h.count > 6 ? h[6] : 0,
            h21: h.count > 7 ? h[7] : 0,
            h22: h.count > 8 ? h[8] : 1
        )

        let verts: [SIMD2<Float>] = (arguments?["meshVertices"] as? [SIMD2<Float>]) ?? [SIMD2<Float>(0, 0)]

        guard let enc = cmdBuf.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pso)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<StabWarpUniforms>.size, index: 0)
        verts.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 {
                if raw.count > 4096, let buf = inTex.device.makeBuffer(bytes: base, length: raw.count, options: .storageModeShared) {
                    enc.setBuffer(buf, offset: 0, index: 1)
                } else {
                    enc.setBytes(base, length: raw.count, index: 1)
                }
            }
        }
        let w = pso.threadExecutionWidth
        let hGroup = max(1, pso.maxTotalThreadsPerThreadgroup / w)
        let tg = MTLSize(width: w, height: hGroup, depth: 1)
        let dispatchW = min(outTex.width, outRegW)
        let dispatchH = min(outTex.height, outRegH)
        let grid = MTLSize(width: (dispatchW + w - 1) / w, height: (dispatchH + hGroup - 1) / hGroup, depth: 1)
        enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
        enc.endEncoding()
    }

    /// Applica il warp GPU 16-bit non distruttivo all'immagine `CIImage` già orientata (`(0,0,W,H)`).
    public static func apply(warp: SolvedFrameWarp, to image: CIImage) -> CIImage {
        guard pipelineState != nil else { return image }
        let ext = image.extent
        guard !ext.isEmpty && ext.width > 1 && ext.height > 1 else { return image }

        let useMesh = (warp.mode == .meshFlowPro && warp.meshSourceUV != nil)
        let args: [String: Any] = [
            "inputExtent": ext,
            "invHomography": warp.invHomography,
            "useMesh": useMesh,
            "meshCols": PixelOpticalFlowMotionProvider.meshCols,
            "meshRows": PixelOpticalFlowMotionProvider.meshRows,
            "zoom": warp.autoZoom,
            "zoomCenterU": warp.zoomCenterU,
            "zoomCenterV": warp.zoomCenterV,
            "meshVertices": warp.meshSourceUV ?? [SIMD2<Float>(0, 0)]
        ]
        if let out = try? Self.apply(withExtent: ext, inputs: [image], arguments: args) {
            return out
        }
        return image
    }
}
