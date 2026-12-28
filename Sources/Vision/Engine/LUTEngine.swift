import Foundation
import CoreImage
import CoreVideo
import AppKit
import Metal

public enum LUTPreset: String, CaseIterable, Sendable {
    case panasonicVLog = "Panasonic V-Log -> Rec.709"
    case sonySLog3 = "Sony S-Log3 -> Rec.709"
    case cinematicWarm = "Cinematic Film Warm"
    case highContrast = "High Contrast Rec.709"
    case custom = "Personalizzato (.cube)..."
}

public struct SavedCustomLUT: Codable, Hashable, Sendable {
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum LUTParameters: Sendable, Equatable {
    case colorControls(saturation: Double, contrast: Double, brightness: Double)
    case cube(dimension: Int, data: Data)
}

public struct ClipColorGrade: Equatable, Codable, Sendable {
    public var exposureOffset: Double
    public var shadows: Double
    public var highlights: Double
    public var wbTemp: Double
    public var wbTint: Double
    public var contrastLum: Double
    public var contrastNorm: Double
    public var hsvSaturation: Double

    public static let identity = ClipColorGrade()

    public init(
        exposureOffset: Double = 0.0,
        shadows: Double = 0.0,
        highlights: Double = 0.0,
        wbTemp: Double = 0.0,
        wbTint: Double = 0.0,
        contrastLum: Double = 1.0,
        contrastNorm: Double = 1.0,
        hsvSaturation: Double = 1.0
    ) {
        self.exposureOffset = max(-0.25, min(0.25, exposureOffset))
        self.shadows = max(-100.0, min(100.0, shadows))
        self.highlights = max(-100.0, min(100.0, highlights))
        self.wbTemp = max(-250.0, min(250.0, wbTemp))
        self.wbTint = max(-250.0, min(250.0, wbTint))
        self.contrastLum = max(0.40, min(2.00, contrastLum))
        self.contrastNorm = max(0.40, min(2.00, contrastNorm))
        self.hsvSaturation = max(0.0, min(5.0, hsvSaturation))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let exp = try c.decodeIfPresent(Double.self, forKey: .exposureOffset) ?? 0.0
        let sh = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
        let hi = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        let wt = try c.decodeIfPresent(Double.self, forKey: .wbTemp) ?? 0.0
        let wti = try c.decodeIfPresent(Double.self, forKey: .wbTint) ?? 0.0
        let cl = try c.decodeIfPresent(Double.self, forKey: .contrastLum) ?? 1.0
        let cn = try c.decodeIfPresent(Double.self, forKey: .contrastNorm) ?? 1.0
        let sat = try c.decodeIfPresent(Double.self, forKey: .hsvSaturation) ?? 1.0
        self.init(
            exposureOffset: exp,
            shadows: sh,
            highlights: hi,
            wbTemp: wt,
            wbTint: wti,
            contrastLum: cl,
            contrastNorm: cn,
            hsvSaturation: sat
        )
    }

    public var isIdentity: Bool {
        abs(exposureOffset) <= 0.0002 &&
        abs(shadows) <= 0.1 &&
        abs(highlights) <= 0.1 &&
        abs(wbTemp) <= 0.1 &&
        abs(wbTint) <= 0.1 &&
        abs(contrastLum - 1.0) <= 0.001 &&
        abs(contrastNorm - 1.0) <= 0.001 &&
        abs(hsvSaturation - 1.0) <= 0.001
    }

    public var exposureStops: Double {
        exposureOffset * 17.52
    }

    /// Gentle two-anchor organic Shadows/Highlights curve in ACEScct expressed strictly as ASC-CDL (Slope, Offset, Power).
    /// Anchored so Shadows (+100 ≈ +0.89 EV deep black, -0.01 EV white) and Highlights (-100 ≈ -0.67 EV white, +0.02 EV shadow)
    /// stay silky, non-clipping, and 1:1 exact in DaVinci Resolve `SetCDL`.
    public var toneCDL: (slope: Double, offset: Double, power: Double) {
        let sh = max(-100.0, min(100.0, shadows)) / 100.0
        let hi = max(-100.0, min(100.0, highlights)) / 100.0
        if abs(sh) < 0.001 && abs(hi) < 0.001 {
            return (1.0, 0.0, 1.0)
        }
        // Softer negative shadow pull so ACEScct black floor (~0.073) never clips even at -100.
        let shEff = sh >= 0.0 ? sh : sh * 0.62
        let p = max(0.76, min(1.32, exp(0.22 * shEff + 0.18 * hi)))
        let x1 = 0.15
        let x2 = 0.62
        let y1 = max(0.05, 0.15 + 0.036 * shEff)
        let y2 = max(0.20, 0.62 + 0.050 * hi)
        let t1 = pow(y1, 1.0 / p)
        let t2 = pow(y2, 1.0 / p)
        let s = (t2 - t1) / (x2 - x1)
        let o = t1 - s * x1
        return (s, o, p)
    }

    /// Algebraically exact composition of `EXP (c + exposureOffset)` followed by `TONE (s, o, p)` on Node 1 (`SetCDL`).
    public var node1CDL: (slope: Double, offset: Double, power: Double) {
        let t = toneCDL
        return (slope: t.slope, offset: exposureOffset * t.slope + t.offset, power: t.power)
    }

    public var wbLinearSlope: (r: Double, g: Double, b: Double) {
        let t = max(-250.0, min(250.0, wbTemp)) / 100.0
        let ti = max(-250.0, min(250.0, wbTint)) / 100.0
        if abs(t) < 0.001 && abs(ti) < 0.001 {
            return (1.0, 1.0, 1.0)
        }
        let rRaw = exp(0.45 * t + 0.25 * ti)
        let gRaw = exp(-0.25 * ti)
        let bRaw = exp(-0.45 * t + 0.25 * ti)
        let lum = max(0.001, 0.2722287 * rRaw + 0.6740818 * gRaw + 0.0536895 * bRaw)
        return (rRaw / lum, gRaw / lum, bRaw / lum)
    }

    public static func contrastPivotOffset(_ contrast: Double, pivot: Double = 0.435) -> Double {
        pivot * (1.0 - contrast)
    }
}

public final class ColorGradeClipboard: @unchecked Sendable {
    public static let shared = ColorGradeClipboard()
    public static let changedNotification = Notification.Name("ColorGradeClipboard.changed")

    public struct Entry: Equatable, Sendable {
        public var exposureOffset: Double?
        public var shadows: Double?
        public var highlights: Double?
        public var wbTemp: Double?
        public var wbTint: Double?
        public var contrastLum: Double?
        public var contrastNorm: Double?
        public var hsvSaturation: Double?
        public var summaryLabel: String

        public var isEmpty: Bool {
            exposureOffset == nil && shadows == nil && highlights == nil && wbTemp == nil && wbTint == nil && contrastLum == nil && contrastNorm == nil && hsvSaturation == nil
        }
    }

    private let lock = NSLock()
    private var currentEntry: Entry? = nil

    public var entry: Entry? {
        lock.lock()
        defer { lock.unlock() }
        return currentEntry
    }

    public func copy(
        from grade: ClipColorGrade,
        includeExposure: Bool,
        includeTone: Bool = false,
        includeWB: Bool,
        includeContrast: Bool,
        includeSaturation: Bool
    ) {
        var tags: [String] = []
        if includeExposure { tags.append("EXP") }
        if includeTone { tags.append("SH/HI") }
        if includeWB { tags.append("WB") }
        if includeContrast { tags.append("CON") }
        if includeSaturation { tags.append("SAT") }
        let e = Entry(
            exposureOffset: includeExposure ? grade.exposureOffset : nil,
            shadows: includeTone ? grade.shadows : nil,
            highlights: includeTone ? grade.highlights : nil,
            wbTemp: includeWB ? grade.wbTemp : nil,
            wbTint: includeWB ? grade.wbTint : nil,
            contrastLum: includeContrast ? grade.contrastLum : nil,
            contrastNorm: includeContrast ? grade.contrastNorm : nil,
            hsvSaturation: includeSaturation ? grade.hsvSaturation : nil,
            summaryLabel: tags.joined(separator: "+")
        )
        lock.lock()
        currentEntry = e
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }
}

/// 6 banchi di memoria persistenti (stile Memorie di DaVinci Resolve):
/// `⌥1..⌥6` salva tutti gli attributi colore della clip selezionata (`Copia Tutto`);
/// `⌘1..⌘6` li incolla istantaneamente sulle clip selezionate o sotto testina.
public final class ColorGradeMemoryBank: @unchecked Sendable {
    public static let shared = ColorGradeMemoryBank()
    public static let slotRange = 1...6
    public static let changedNotification = Notification.Name("ColorGradeMemoryBank.changed")

    private static let defaultsKey = "com.vision.colorGradeMemories.v1"
    private let lock = NSLock()
    private var slots: [Int: ClipColorGrade] = [:]

    private init() {
        loadFromDefaults()
    }

    public func grade(forSlot slot: Int) -> ClipColorGrade? {
        guard Self.slotRange.contains(slot) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return slots[slot]
    }

    public func hasMemory(inSlot slot: Int) -> Bool {
        grade(forSlot: slot) != nil
    }

    public func save(_ grade: ClipColorGrade, toSlot slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        lock.lock()
        slots[slot] = grade
        persistLocked()
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    public func clearSlot(_ slot: Int) {
        guard Self.slotRange.contains(slot) else { return }
        lock.lock()
        slots.removeValue(forKey: slot)
        persistLocked()
        lock.unlock()
        NotificationCenter.default.post(name: Self.changedNotification, object: nil)
    }

    public func summaryText(forSlot slot: Int) -> String? {
        guard let g = grade(forSlot: slot) else { return nil }
        let ev = g.exposureOffset * 17.52
        let toneTag = (abs(g.shadows) > 0.1 || abs(g.highlights) > 0.1)
            ? String(format: " • SH %+.0f/HI %+.0f", g.shadows, g.highlights)
            : ""
        return String(
            format: "EXP %+.2f EV%@ • WB %.0f/%.0f • CON %.2f/%.2f • SAT %.2f×",
            ev, toneTag, g.wbTemp, g.wbTint, g.contrastLum, g.contrastNorm, g.hsvSaturation
        )
    }

    private func loadFromDefaults() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([String: ClipColorGrade].self, from: data) else {
            return
        }
        var loaded: [Int: ClipColorGrade] = [:]
        for (k, v) in decoded {
            if let slot = Int(k), Self.slotRange.contains(slot) {
                loaded[slot] = v
            }
        }
        slots = loaded
    }

    private func persistLocked() {
        let encodable = Dictionary(uniqueKeysWithValues: slots.map { (String($0.key), $0.value) })
        if let data = try? JSONEncoder().encode(encodable) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// GPU Metal compute processor applying Resolve-calibrated ACEScct nodes 1->2->3->4->6:
/// EXP (ACEScct Offset) -> WB (Linear AP1 Slope) -> CON Luminosity (Pivot 0.435) -> CON Normal (Pivot 0.435) -> SAT (HSV Ch2 Gain)
/// directly on raw camera V-Log code values (`workingColorSpace = NSNull`).
private final class ACEScctGradeProcessor: CIImageProcessorKernel {
    private struct GradeUniforms {
        var node1Slope: Float
        var offset: Float
        var node1Power: Float
        var slopeR: Float
        var slopeG: Float
        var slopeB: Float
        var contrastLum: Float
        var contrastNorm: Float
        var hsvSat: Float
    }

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct GradeUniforms {
        float node1Slope;
        float offset;
        float node1Power;
        float slopeR;
        float slopeG;
        float slopeB;
        float contrastLum;
        float contrastNorm;
        float hsvSat;
    };

    inline float vlogToLin(float x) {
        return (x < 0.181f) ? (x - 0.125f) / 5.6f : (pow(10.0f, (x - 0.598206f) / 0.241514f) - 0.00873f);
    }
    inline float linToVlog(float l) {
        return (l < 0.01f) ? (5.6f * l + 0.125f) : (0.241514f * log10(max(l + 0.00873f, 1e-7f)) + 0.598206f);
    }
    inline float linToCCT(float l) {
        return (l <= 0.0078125f) ? (10.54023774f * l + 0.07290553f) : ((log2(l) + 9.72f) / 17.52f);
    }
    inline float cctToLin(float c) {
        return (c <= 0.15525114f) ? ((c - 0.07290553f) / 10.54023774f) : pow(2.0f, min(c * 17.52f - 9.72f, 15.9f));
    }

    inline float3 applyHSVChannel2Gain(float3 cct, float satGain) {
        float mx = max(cct.r, max(cct.g, cct.b));
        float mn = min(cct.r, min(cct.g, cct.b));
        float d = mx - mn;
        if (d <= 1e-6f || mx <= 1e-6f) { return cct; }
        float sOld = d / mx;
        float sNew = clamp(sOld * satGain, 0.0f, 1.0f);
        float ratio = sNew / sOld;
        return float3(
            mx - (mx - cct.r) * ratio,
            mx - (mx - cct.g) * ratio,
            mx - (mx - cct.b) * ratio
        );
    }

    kernel void acescct_grade(
        texture2d<float, access::read> inTex [[texture(0)]],
        texture2d<float, access::write> outTex [[texture(1)]],
        constant GradeUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) { return; }
        float4 px = inTex.read(gid);

        float3 vlin = float3(vlogToLin(px.r), vlogToLin(px.g), vlogToLin(px.b));

        // Bradford D65 -> ACES AP1 (verified vs Resolve ACES Transform + WB + HSV Saturation)
        float ap1_r =  1.0486631f * vlin.r + 0.0095534f * vlin.g - 0.0582165f * vlin.b;
        float ap1_g = -0.0293906f * vlin.r + 1.1458044f * vlin.g - 0.1164137f * vlin.b;
        float ap1_b = -0.0033173f * vlin.r - 0.0056074f * vlin.g + 1.0089247f * vlin.b;

        // Node 1 (EXP Offset + organic Shadows/Highlights ASC-CDL in ACEScct) -> Node 2 (WB Slope in Linear AP1)
        float3 c1 = float3(
            max(linToCCT(max(ap1_r, 0.0f)) * u.node1Slope + u.offset, 0.0f),
            max(linToCCT(max(ap1_g, 0.0f)) * u.node1Slope + u.offset, 0.0f),
            max(linToCCT(max(ap1_b, 0.0f)) * u.node1Slope + u.offset, 0.0f)
        );
        if (abs(u.node1Power - 1.0f) > 0.0005f) {
            c1 = pow(c1, float3(u.node1Power));
        }
        float lr = cctToLin(c1.r) * u.slopeR;
        float lg = cctToLin(c1.g) * u.slopeG;
        float lb = cctToLin(c1.b) * u.slopeB;

        float3 cct = float3(linToCCT(max(lr, 0.0f)), linToCCT(max(lg, 0.0f)), linToCCT(max(lb, 0.0f)));

        // Node 3 (CON Luminosity, Pivot 0.435, Rec.601 Y blend verified at 0.84/255)
        if (abs(u.contrastLum - 1.0f) > 0.0005f) {
            float offL = 0.435f * (1.0f - u.contrastLum);
            float3 cL = cct * u.contrastLum + offL;
            float y0 = 0.299f * cct.r + 0.587f * cct.g + 0.114f * cct.b;
            float y1 = 0.299f * cL.r  + 0.587f * cL.g  + 0.114f * cL.b;
            cct += (y1 - y0);
        }

        // Node 4 (CON Normal, Pivot 0.435 verified at 1.04/255)
        if (abs(u.contrastNorm - 1.0f) > 0.0005f) {
            float offN = 0.435f * (1.0f - u.contrastNorm);
            cct = cct * u.contrastNorm + offN;
        }

        // Node 6 (SAT: HSV Channel 2 Gain, verified at 1.76/255 @ 2.5x)
        if (abs(u.hsvSat - 1.0f) > 0.001f) {
            cct = applyHSVChannel2Gain(cct, u.hsvSat);
        }

        float r1 = cctToLin(cct.r);
        float g1 = cctToLin(cct.g);
        float b1 = cctToLin(cct.b);

        // Inverse Bradford AP1 -> V-Gamut
        float vg_r = 0.9535510f * r1 - 0.0076855f * g1 + 0.0541345f * b1;
        float vg_g = 0.0247917f * r1 + 0.8730426f * g1 + 0.1021656f * b1;
        float vg_b = 0.0032730f * r1 + 0.0048269f * g1 + 0.9919000f * b1;

        outTex.write(float4(linToVlog(vg_r), linToVlog(vg_g), linToVlog(vg_b), px.a), gid);
    }
    """

    private static let pipelineState: MTLComputePipelineState? = {
        guard let device = LUTEngine.sharedMetalDevice,
              let lib = try? device.makeLibrary(source: metalSource, options: nil),
              let fn = lib.makeFunction(name: "acescct_grade") else {
            return nil
        }
        return try? device.makeComputePipelineState(function: fn)
    }()

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let pso = pipelineState else { return }

        var uniforms = GradeUniforms(
            node1Slope: (arguments?["node1Slope"] as? Float) ?? 1.0,
            offset: (arguments?["offset"] as? Float) ?? 0.0,
            node1Power: (arguments?["node1Power"] as? Float) ?? 1.0,
            slopeR: (arguments?["slopeR"] as? Float) ?? 1.0,
            slopeG: (arguments?["slopeG"] as? Float) ?? 1.0,
            slopeB: (arguments?["slopeB"] as? Float) ?? 1.0,
            contrastLum: (arguments?["contrastLum"] as? Float) ?? 1.0,
            contrastNorm: (arguments?["contrastNorm"] as? Float) ?? 1.0,
            hsvSat: (arguments?["hsvSat"] as? Float) ?? 1.0
        )
        guard let enc = cmdBuf.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(pso)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&uniforms, length: MemoryLayout<GradeUniforms>.size, index: 0)
        let w = pso.threadExecutionWidth
        let h = max(1, pso.maxTotalThreadsPerThreadgroup / w)
        let tg = MTLSize(width: w, height: h, depth: 1)
        let grid = MTLSize(width: (outTex.width + w - 1) / w, height: (outTex.height + h - 1) / h, depth: 1)
        enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
        enc.endEncoding()
    }
}

public final class LUTEngine: @unchecked Sendable {
    public static let shared = LUTEngine()
    public static let stateChangedNotification = Notification.Name("LUTEngine.stateChanged")

    public static let sharedMetalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()

    /// Unmanaged working/output CoreImage context so raw V-Log code values enter `.cube` and Metal ACEScct kernels
    /// without Apple HDTV->sRGB ColorSync shifts (+19/255 gamma error).
    public static let unColorManagedCIContext: CIContext = {
        let opts: [CIContextOption: Any] = [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ]
        if let device = sharedMetalDevice {
            return CIContext(mtlDevice: device, options: opts)
        }
        return CIContext(options: opts)
    }()

    private static let cachedPanasonicVLogCube: (dimension: Int, data: Data)? = {
        guard let url = Bundle.module.url(forResource: "Panasonic_VLog_ACES2_Rec709_65", withExtension: "cube") else {
            return nil
        }
        return loadCubeData(from: url)
    }()

    private static let customLUTsDefaultsKey = "com.vision.customLUTLinks.v1"
    private static let lutStateDefaultsKey = "com.vision.lutState.v1"

    private struct PersistedLUTState: Codable {
        var isEnabled: Bool
        var presetRaw: String
        var customPath: String?
        var matchQuickTimeRec709Viewer: Bool?
        var autoSatBoostOnWB: Bool?
        var isColorGradeEnabled: Bool?
    }

    private let stateLock = NSLock()
    private var suppressNotifications = false
    private var liveClipGrades: [UUID: ClipColorGrade] = [:]
    private var temporarySatBoostClipIDs: Set<UUID> = []
    private let temporarySatBoostFactor: Double = 5.0

    /// Se attivo, applica in preview le correzioni Color Grade (EXP/Ombre/Luci/WB/SAT/CON) oltre la LUT di base.
    public var isColorGradeEnabled: Bool = true {
        didSet {
            if !suppressNotifications {
                persistStateToDefaults()
                notifyStateChanged()
            }
        }
    }

    /// Se attivo, porta temporaneamente la saturazione HSV (Nodo 6) a 5.0 durante lo sliding di Temp/Tinta WB.
    public var autoSatBoostOnWB: Bool = true {
        didSet {
            if !suppressNotifications {
                persistStateToDefaults()
            }
        }
    }

    /// Allinea i viewer macOS di Vision all'opzione DaVinci Resolve:
    /// "Viewers match QuickTime player when using Rec.709 Scene" (1-1-1 / ITU_R_709_2).
    public var matchQuickTimeRec709Viewer: Bool = true {
        didSet {
            if !suppressNotifications {
                persistStateToDefaults()
                notifyStateChanged()
            }
        }
    }

    public static var displayOutputColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    public static func makeUnColorManagedImage(cvPixelBuffer: CVPixelBuffer) -> CIImage {
        CIImage(cvPixelBuffer: cvPixelBuffer, options: [.colorSpace: NSNull()])
    }

    public static func makeUnColorManagedImage(cgImage: CGImage) -> CIImage {
        CIImage(cgImage: cgImage, options: [.colorSpace: NSNull()])
    }

    /// Transfer function unificata per preview ed export web/macOS (`1-13-1`: Primaries Rec.709 + Transfer IEC_sRGB gamma 2.2 + Matrix Rec.709).
    /// Evita il gamma shift `1.96` di QuickTime Player su `1-1-1` mantenendo contrasto e densità identici tra Vision, QuickTime, Safari, YouTube, Instagram e VLC.
    public static var unifiedTransferFunctionString: String {
        kCVImageBufferTransferFunction_sRGB as String
    }

    public static func applyOutputColorAttachments(to pixelBuffer: CVPixelBuffer) {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
    }

    public static func applyRec709ExportColorAttachments(to pixelBuffer: CVPixelBuffer) {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
    }

    public var isEnabled: Bool = false {
        didSet {
            if !suppressNotifications {
                persistStateToDefaults()
                notifyStateChanged()
            }
        }
    }

    public var currentPreset: LUTPreset = .panasonicVLog {
        didSet {
            rebuildFilter()
            if !suppressNotifications {
                if currentPreset != .custom {
                    activeCustomLUTPath = nil
                }
                persistStateToDefaults()
                notifyStateChanged()
            }
        }
    }

    public private(set) var customLUTs: [SavedCustomLUT] = []
    public private(set) var activeCustomLUTPath: String? = nil

    public var onLUTStateChanged: (() -> Void)?

    private var cachedFilter: CIFilter?
    private var customCubeData: Data?
    private var customCubeDimension: Int = 33

    public init() {
        validateAndRestoreSavedState()
    }

    private func notifyStateChanged() {
        onLUTStateChanged?()
        let post = {
            NotificationCenter.default.post(name: Self.stateChangedNotification, object: nil)
        }
        if Thread.isMainThread {
            post()
        } else {
            DispatchQueue.main.async(execute: post)
        }
    }

    // MARK: - Persistence & Missing-Link Validation

    private func persistCustomLUTList() {
        stateLock.lock()
        let snapshot = customLUTs
        stateLock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.customLUTsDefaultsKey)
        }
    }

    private func persistStateToDefaults() {
        let st = PersistedLUTState(
            isEnabled: isEnabled,
            presetRaw: currentPreset.rawValue,
            customPath: activeCustomLUTPath,
            matchQuickTimeRec709Viewer: matchQuickTimeRec709Viewer,
            autoSatBoostOnWB: autoSatBoostOnWB,
            isColorGradeEnabled: isColorGradeEnabled
        )
        if let data = try? JSONEncoder().encode(st) {
            UserDefaults.standard.set(data, forKey: Self.lutStateDefaultsKey)
        }
    }

    /// Carica i link alle LUT personalizzate salvate, rimuove eventuali file non più presenti su disco
    /// e ripristina stato ON/OFF e preset (tornando a OFF se la LUT custom attiva è mancante).
    public func validateAndRestoreSavedState() {
        suppressNotifications = true
        defer { suppressNotifications = false }

        let fm = FileManager.default
        var loadedList: [SavedCustomLUT] = []
        if let raw = UserDefaults.standard.data(forKey: Self.customLUTsDefaultsKey),
           let decoded = try? JSONDecoder().decode([SavedCustomLUT].self, from: raw) {
            loadedList = decoded
        }

        let validList = loadedList.filter { fm.fileExists(atPath: $0.path) }
        let prunedAny = validList.count != loadedList.count
        stateLock.lock()
        self.customLUTs = validList
        stateLock.unlock()
        if prunedAny {
            persistCustomLUTList()
        }

        if let rawState = UserDefaults.standard.data(forKey: Self.lutStateDefaultsKey),
           let st = try? JSONDecoder().decode(PersistedLUTState.self, from: rawState) {
            self.matchQuickTimeRec709Viewer = st.matchQuickTimeRec709Viewer ?? true
            self.autoSatBoostOnWB = st.autoSatBoostOnWB ?? true
            self.isColorGradeEnabled = st.isColorGradeEnabled ?? true
            let preset = LUTPreset(rawValue: st.presetRaw) ?? .panasonicVLog
            if preset == .custom || st.customPath != nil {
                if let path = st.customPath, fm.fileExists(atPath: path),
                   parseCubeFile(at: URL(fileURLWithPath: path)) {
                    self.activeCustomLUTPath = path
                    self.currentPreset = .custom
                    self.isEnabled = st.isEnabled
                } else {
                    if let missingPath = st.customPath {
                        removeCustomLUT(path: missingPath, notify: false)
                        DebugLogger.shared.log("LUT personalizzata mancante su disco ('\(URL(fileURLWithPath: missingPath).lastPathComponent)'): rimossa dalla lista e LUT disattivata.", level: .warning)
                    }
                    self.activeCustomLUTPath = nil
                    self.currentPreset = .panasonicVLog
                    self.isEnabled = false
                    persistStateToDefaults()
                }
            } else {
                self.activeCustomLUTPath = nil
                self.currentPreset = preset
                self.isEnabled = st.isEnabled
            }
        } else {
            rebuildFilter()
        }
    }

    /// Ripristina lo stato LUT salvato nel documento del progetto, verificando l'esistenza del file `.cube` su disco.
    public func applySavedProjectState(enabled: Bool?, presetRaw: String?, customPath: String?) {
        // Re-prune list on disk whenever switching/opening projects
        let fm = FileManager.default
        stateLock.lock()
        let beforeCount = customLUTs.count
        customLUTs = customLUTs.filter { fm.fileExists(atPath: $0.path) }
        let didPrune = customLUTs.count != beforeCount
        stateLock.unlock()
        if didPrune {
            persistCustomLUTList()
        }

        guard let enabled = enabled, let presetRaw = presetRaw else {
            return
        }

        suppressNotifications = true
        let preset = LUTPreset(rawValue: presetRaw) ?? .panasonicVLog
        if preset == .custom || customPath != nil {
            if let path = customPath, fm.fileExists(atPath: path),
               parseCubeFile(at: URL(fileURLWithPath: path)) {
                registerCustomLUTLink(url: URL(fileURLWithPath: path))
                self.activeCustomLUTPath = path
                self.currentPreset = .custom
                self.isEnabled = enabled
            } else {
                if let missingPath = customPath {
                    removeCustomLUT(path: missingPath, notify: false)
                    DebugLogger.shared.log("LUT del progetto non trovata su disco ('\(URL(fileURLWithPath: missingPath).lastPathComponent)'): rimossa dalla lista e impostata su OFF.", level: .warning)
                }
                self.activeCustomLUTPath = nil
                self.currentPreset = .panasonicVLog
                self.isEnabled = false
            }
        } else {
            self.activeCustomLUTPath = nil
            self.currentPreset = preset
            self.isEnabled = enabled
        }
        suppressNotifications = false
        persistStateToDefaults()
        notifyStateChanged()
    }

    private func registerCustomLUTLink(url: URL) {
        let cleanName = url.deletingPathExtension().lastPathComponent
        let path = url.path
        stateLock.lock()
        if !customLUTs.contains(where: { $0.path == path }) {
            customLUTs.append(SavedCustomLUT(name: cleanName, path: path))
        }
        stateLock.unlock()
        persistCustomLUTList()
    }

    @discardableResult
    public func selectCustomLUT(path: String) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            removeCustomLUT(path: path, notify: false)
            suppressNotifications = true
            activeCustomLUTPath = nil
            currentPreset = .panasonicVLog
            isEnabled = false
            suppressNotifications = false
            persistStateToDefaults()
            notifyStateChanged()
            return false
        }
        let url = URL(fileURLWithPath: path)
        return loadCustomCubeFile(from: url)
    }

    public func removeCustomLUT(path: String, notify: Bool = true) {
        stateLock.lock()
        customLUTs.removeAll(where: { $0.path == path })
        stateLock.unlock()
        persistCustomLUTList()

        if activeCustomLUTPath == path {
            suppressNotifications = true
            activeCustomLUTPath = nil
            customCubeData = nil
            currentPreset = .panasonicVLog
            isEnabled = false
            suppressNotifications = false
            persistStateToDefaults()
        }
        if notify {
            notifyStateChanged()
        }
    }

    public func activeFilter() -> CIFilter? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isEnabled else { return nil }
        return cachedFilter
    }

    /// Chiave univoca per la cache miniature quando una LUT è attiva (`"off"` se disattivata).
    public var cacheSignature: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isEnabled else { return "off" }
        let qtTag = matchQuickTimeRec709Viewer ? "qt709" : "srgb"
        return "\(currentPreset.rawValue)|\(activeCustomLUTPath ?? "")|\(qtTag)"
    }

    public func updateLiveColorGrade(_ grade: ClipColorGrade, for clipID: UUID) {
        stateLock.lock()
        liveClipGrades[clipID] = grade
        stateLock.unlock()
    }

    public func syncLiveColorGrades(from tracks: [TimelineTrack]) {
        var next: [UUID: ClipColorGrade] = [:]
        for track in tracks {
            for clip in track.clips {
                next[clip.id] = clip.colorGrade
            }
        }
        stateLock.lock()
        liveClipGrades = next
        stateLock.unlock()
    }

    public func beginTemporaryWBSatBoost(for clipIDs: [UUID]) {
        stateLock.lock()
        temporarySatBoostClipIDs = autoSatBoostOnWB ? Set(clipIDs) : []
        stateLock.unlock()
    }

    public func endTemporaryWBSatBoost() {
        stateLock.lock()
        temporarySatBoostClipIDs.removeAll()
        stateLock.unlock()
    }

    public var isTemporaryWBSatBoostActive: Bool {
        stateLock.lock()
        let active = !temporarySatBoostClipIDs.isEmpty
        stateLock.unlock()
        return active
    }

    public func resolvedColorGrade(for clipID: UUID, fallback: ClipColorGrade) -> ClipColorGrade {
        guard isColorGradeEnabled else { return .identity }
        stateLock.lock()
        var grade = liveClipGrades[clipID] ?? fallback
        if temporarySatBoostClipIDs.contains(clipID) {
            grade.hsvSaturation = max(grade.hsvSaturation, temporarySatBoostFactor)
        }
        stateLock.unlock()
        return grade
    }

    /// Nome leggibile della LUT configurata (anche se attualmente disattivata).
    public var activeLUTDisplayName: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        if currentPreset == .custom, let path = activeCustomLUTPath, !path.isEmpty {
            return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        return currentPreset.rawValue
    }

    /// Snapshot thread-safe e immutabile dei parametri LUT per l'esecuzione hardware Metal su `AVVideoCompositing`.
    public func currentLUTParameters() -> LUTParameters? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isEnabled else { return nil }
        return resolveLUTParametersLocked()
    }

    /// Restituisce i parametri della LUT integrata `Panasonic V-Log -> Rec.709` (`65³` se presente nel bundle).
    public static func panasonicVLogCubeParameters() -> LUTParameters {
        if let cube = cachedPanasonicVLogCube {
            return .cube(dimension: cube.dimension, data: cube.data)
        }
        return .colorControls(saturation: 1.35, contrast: 1.15, brightness: 0.02)
    }

    /// Restituisce i parametri della LUT selezionata ignorando lo stato ON/OFF del viewer (usato dall'export "Applica LUT").
    public func configuredLUTParameters() -> LUTParameters {
        stateLock.lock()
        defer { stateLock.unlock() }
        return resolveLUTParametersLocked()
    }

    private func resolveLUTParametersLocked() -> LUTParameters {
        switch currentPreset {
        case .panasonicVLog:
            if let cube = Self.cachedPanasonicVLogCube {
                return .cube(dimension: cube.dimension, data: cube.data)
            }
            return .colorControls(saturation: 1.35, contrast: 1.15, brightness: 0.02)
        case .sonySLog3:
            return .colorControls(saturation: 1.40, contrast: 1.22, brightness: -0.01)
        case .cinematicWarm:
            return .colorControls(saturation: 1.25, contrast: 1.18, brightness: 0.0)
        case .highContrast:
            return .colorControls(saturation: 1.15, contrast: 1.30, brightness: 0.0)
        case .custom:
            if let data = customCubeData {
                return .cube(dimension: customCubeDimension, data: data)
            }
            if let cube = Self.cachedPanasonicVLogCube {
                return .cube(dimension: cube.dimension, data: cube.data)
            }
            return .colorControls(saturation: 1.35, contrast: 1.15, brightness: 0.02)
        }
    }

    public static func applyGrade(_ grade: ClipColorGrade?, to image: CIImage) -> CIImage {
        guard let grade = grade, !grade.isIdentity else { return image }
        let n1 = grade.node1CDL
        let slope = grade.wbLinearSlope
        if let graded = try? ACEScctGradeProcessor.apply(
            withExtent: image.extent,
            inputs: [image],
            arguments: [
                "node1Slope": Float(n1.slope),
                "offset": Float(n1.offset),
                "node1Power": Float(n1.power),
                "slopeR": Float(slope.r),
                "slopeG": Float(slope.g),
                "slopeB": Float(slope.b),
                "contrastLum": Float(grade.contrastLum),
                "contrastNorm": Float(grade.contrastNorm),
                "hsvSat": Float(grade.hsvSaturation)
            ]
        ) {
            return graded
        }
        return image
    }

    public static func apply(_ params: LUTParameters, to image: CIImage) -> CIImage {
        switch params {
        case .colorControls(let sat, let contrast, let brightness):
            return image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: sat,
                kCIInputContrastKey: contrast,
                kCIInputBrightnessKey: brightness
            ])
        case .cube(let dimension, let data):
            return image.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": dimension,
                "inputCubeData": data
            ])
        }
    }

    public static func applyGradeAndLUT(_ grade: ClipColorGrade?, lut: LUTParameters?, to image: CIImage) -> CIImage {
        let graded = applyGrade(grade, to: image)
        guard let lut = lut else { return graded }
        return apply(lut, to: graded)
    }

    public func loadCustomCubeFile(from url: URL) -> Bool {
        guard parseCubeFile(at: url) else {
            return false
        }
        registerCustomLUTLink(url: url)
        suppressNotifications = true
        self.activeCustomLUTPath = url.path
        self.currentPreset = .custom
        suppressNotifications = false
        persistStateToDefaults()
        notifyStateChanged()
        return true
    }

    private static func loadCubeData(from url: URL) -> (dimension: Int, data: Data)? {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }

        var dimension = 33
        var floatValues: [Float] = []

        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("TITLE") || trimmed.hasPrefix("DOMAIN_") {
                continue
            }

            if trimmed.hasPrefix("LUT_3D_SIZE") {
                let parts = trimmed.components(separatedBy: .whitespaces)
                if parts.count >= 2, let dim = Int(parts[1]) {
                    dimension = dim
                    floatValues.reserveCapacity(dim * dim * dim * 4)
                }
                continue
            }

            let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count == 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                floatValues.append(r)
                floatValues.append(g)
                floatValues.append(b)
                floatValues.append(1.0) // Alpha
            }
        }

        let expectedCount = dimension * dimension * dimension * 4
        guard floatValues.count == expectedCount else {
            return nil
        }
        let data = floatValues.withUnsafeBufferPointer { buffer in
            Data(buffer: buffer)
        }
        return (dimension, data)
    }

    private func parseCubeFile(at url: URL) -> Bool {
        guard let parsed = Self.loadCubeData(from: url) else {
            return false
        }
        stateLock.lock()
        self.customCubeData = parsed.data
        self.customCubeDimension = parsed.dimension
        stateLock.unlock()
        return true
    }

    private func rebuildFilter() {
        switch currentPreset {
        case .panasonicVLog:
            if let cube = Self.cachedPanasonicVLogCube {
                let filter = CIFilter(name: "CIColorCube")
                filter?.setValue(cube.dimension, forKey: "inputCubeDimension")
                filter?.setValue(cube.data, forKey: "inputCubeData")
                cachedFilter = filter
            } else {
                cachedFilter = makeVLogConversionFilter()
            }

        case .sonySLog3:
            cachedFilter = makeSLog3ConversionFilter()

        case .cinematicWarm:
            cachedFilter = makeCinematicFilter()

        case .highContrast:
            cachedFilter = makeHighContrastFilter()

        case .custom:
            if let data = customCubeData {
                let filter = CIFilter(name: "CIColorCube")
                filter?.setValue(customCubeDimension, forKey: "inputCubeDimension")
                filter?.setValue(data, forKey: "inputCubeData")
                cachedFilter = filter
            } else {
                cachedFilter = makeVLogConversionFilter()
            }
        }
    }

    // Hardware Apple Metal Tone Curves & Color Matrix for V-Log -> Rec.709
    private func makeVLogConversionFilter() -> CIFilter? {
        let colorControls = CIFilter(name: "CIColorControls")
        colorControls?.setValue(1.35, forKey: kCIInputSaturationKey)
        colorControls?.setValue(1.15, forKey: kCIInputContrastKey)
        colorControls?.setValue(0.02, forKey: kCIInputBrightnessKey)
        return colorControls
    }

    private func makeSLog3ConversionFilter() -> CIFilter? {
        let colorControls = CIFilter(name: "CIColorControls")
        colorControls?.setValue(1.40, forKey: kCIInputSaturationKey)
        colorControls?.setValue(1.22, forKey: kCIInputContrastKey)
        colorControls?.setValue(-0.01, forKey: kCIInputBrightnessKey)
        return colorControls
    }

    private func makeCinematicFilter() -> CIFilter? {
        let colorControls = CIFilter(name: "CIColorControls")
        colorControls?.setValue(1.25, forKey: kCIInputSaturationKey)
        colorControls?.setValue(1.18, forKey: kCIInputContrastKey)
        return colorControls
    }

    private func makeHighContrastFilter() -> CIFilter? {
        let colorControls = CIFilter(name: "CIColorControls")
        colorControls?.setValue(1.15, forKey: kCIInputSaturationKey)
        colorControls?.setValue(1.30, forKey: kCIInputContrastKey)
        return colorControls
    }
}
