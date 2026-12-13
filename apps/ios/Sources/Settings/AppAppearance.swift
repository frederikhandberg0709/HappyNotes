import UIKit

/// Translates `AppearanceSettingsDto` (`theme`, `primaryColor`) into live UIKit
/// window styling (`overrideUserInterfaceStyle` and dynamic contrast-checked `tintColor`).
@MainActor
enum AppAppearance {
    static func userInterfaceStyle(for theme: ThemeModeDto) -> UIUserInterfaceStyle {
        switch theme {
        case .system:
            return .unspecified
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    /// Parses `#RRGGBB` or `#AARRGGBB` into an sRGB `UIColor`.
    static func rawColor(hex: String) -> UIColor? {
        var trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            trimmed.removeFirst()
        }
        if trimmed.count == 8 {
            trimmed = String(trimmed.dropFirst(2))
        }
        guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else {
            return nil
        }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return UIColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    /// Dynamic accent color for `hex` that guarantees readable contrast on both light
    /// and dark iOS surfaces, using the same WCAG luminance stepping desktop uses
    /// (`contrastingAccent` in `apps/desktop/src/appearance_settings.cpp`).
    static func accentColor(for hex: String) -> UIColor {
        let base = rawColor(hex: hex) ?? rawColor(hex: settingsConstants().defaultPrimaryColorHex) ?? .systemBlue
        let lightVariant = contrastingAccent(base, against: UIColor(white: 1.0, alpha: 1.0))
        let darkVariant = contrastingAccent(base, against: UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1.0))
        return UIColor { traits in
            traits.userInterfaceStyle == .dark ? darkVariant : lightVariant
        }
    }

    /// Applies theme and accent color to `window`.
    static func apply(_ settings: SettingsDto, to window: UIWindow) {
        let style = userInterfaceStyle(for: settings.appearance.theme)
        if window.overrideUserInterfaceStyle != style {
            window.overrideUserInterfaceStyle = style
        }
        window.tintColor = accentColor(for: settings.appearance.primaryColor)
    }

    /// Applies theme and accent color to every window across all connected scenes.
    static func applyToAllWindows(_ settings: SettingsDto, application: UIApplication = .shared) {
        for scene in application.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                apply(settings, to: window)
            }
        }
    }

    /// Returns black or white for crisp contrast on top of `background`.
    static func contrastingForeground(on background: UIColor, traitCollection: UITraitCollection) -> UIColor {
        let resolved = background.resolvedColor(with: traitCollection)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return .white
        }
        return relativeLuminance(r: r, g: g, b: b) > 0.179 ? .black : .white
    }

    // MARK: - WCAG Contrast Stepping (matches desktop's contrastingAccent)

    private static func linearChannel(_ channel: CGFloat) -> CGFloat {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    private static func relativeLuminance(r: CGFloat, g: CGFloat, b: CGFloat) -> CGFloat {
        0.2126 * linearChannel(r) + 0.7152 * linearChannel(g) + 0.0722 * linearChannel(b)
    }

    private static func contrastingAccent(_ color: UIColor, against background: UIColor) -> UIColor {
        var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, ca: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        guard color.getRed(&cr, green: &cg, blue: &cb, alpha: &ca),
              background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        else {
            return color
        }

        let backdrop = relativeLuminance(r: br, g: bg, b: bb)
        let toward: CGFloat = (backdrop + 0.05) / 0.05 >= 1.05 / (backdrop + 0.05) ? 0.0 : 1.0
        for step in 0..<20 {
            let mix = CGFloat(step) / 20.0
            let r = cr * (1 - mix) + toward * mix
            let g = cg * (1 - mix) + toward * mix
            let b = cb * (1 - mix) + toward * mix
            let fg = relativeLuminance(r: r, g: g, b: b)
            let contrast = (max(fg, backdrop) + 0.05) / (min(fg, backdrop) + 0.05)
            if contrast >= 5.0 {
                return UIColor(red: r, green: g, blue: b, alpha: 1.0)
            }
        }
        return toward == 0 ? .black : .white
    }
}
