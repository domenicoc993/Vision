import AppKit
import CoreText

public enum VisionFont {
    private static var didRegisterFonts = false
    private static let fontFileNames: [String] = [
        "Inter-Regular.ttf",
        "Inter-Medium.ttf",
        "Inter-SemiBold.ttf",
        "Inter-Bold.ttf",
        "Inter-ExtraBold.ttf"
    ]

    public static func registerBundledFonts() {
        guard !didRegisterFonts else { return }
        didRegisterFonts = true

        var registeredCount = 0
        for name in fontFileNames {
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let url = Bundle.module.url(forResource: base, withExtension: ext)
                ?? Bundle.main.url(forResource: base, withExtension: ext)
            guard let fontURL = url else {
                continue
            }
            var error: Unmanaged<CFError>?
            let ok = CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, &error)
            if ok {
                registeredCount += 1
            } else if let err = error?.takeRetainedValue() {
                let code = CFErrorGetCode(err)
                // kCTFontManagerErrorAlreadyRegistered (105) is fine
                if code != 105 {
                    DebugLogger.shared.log("Font '\(name)' non registrato: \(err)", level: .warning)
                }
            }
        }
        if registeredCount > 0 {
            DebugLogger.shared.log("Registrati \(registeredCount) pesi font Inter.", level: .info)
        }
    }

    private static func interPostScriptName(for weight: NSFont.Weight) -> String {
        switch weight {
        case ..<NSFont.Weight.medium:
            return "Inter-Regular"
        case NSFont.Weight.medium..<NSFont.Weight.semibold:
            return "Inter-Medium"
        case NSFont.Weight.semibold..<NSFont.Weight.bold:
            return "Inter-SemiBold"
        case NSFont.Weight.bold..<NSFont.Weight.heavy:
            return "Inter-Bold"
        default:
            return "Inter-ExtraBold"
        }
    }

    public static func ui(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let psName = interPostScriptName(for: weight)
        if let f = NSFont(name: psName, size: size) {
            return f
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    public static func tabular(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let base = ui(size: size, weight: weight)
        guard base.fontName.hasPrefix("Inter") else {
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
        let featureSettings: [[NSFontDescriptor.FeatureKey: Any]] = [
            [
                .typeIdentifier: kNumberSpacingType,
                .selectorIdentifier: kMonospacedNumbersSelector
            ]
        ]
        let desc = base.fontDescriptor.addingAttributes([
            .featureSettings: featureSettings
        ])
        return NSFont(descriptor: desc, size: size) ?? base
    }
}
