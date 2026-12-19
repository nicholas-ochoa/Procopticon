import AppKit
import SwiftUI

extension AppSettings {
    /// Light, dark, or AMOLED black for every window, or System to follow macOS.
    enum AppearanceMode: String, CaseIterable, Identifiable {
        private static let titlebarTransparencyBaselines = NSMapTable<NSWindow, NSNumber>(
            keyOptions: .weakMemory, valueOptions: .strongMemory
        )

        case system = "System"
        case light = "Light"
        case dark = "Dark"
        case amoled = "AMOLED"

        var id: String { rawValue }

        /// nil follows the system appearance.
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark, .amoled: return NSAppearance(named: .darkAqua)
            }
        }

        var windowBackgroundColor: NSColor {
            self == .amoled ? .black : .windowBackgroundColor
        }

        func rowBackgroundColor(isOdd: Bool) -> NSColor {
            guard self != .amoled else { return .black }
            let stripes = NSColor.alternatingContentBackgroundColors
            return stripes[isOdd ? 1 % stripes.count : 0]
        }

        func apply() {
            NSApp.appearance = nsAppearance
            for window in NSApp.windows {
                apply(to: window)
            }
            NotificationCenter.default.post(name: .appearanceModeDidChange, object: nil)
        }

        func apply(to window: NSWindow) {
            let baseline = Self.titlebarTransparencyBaselines.object(forKey: window)
                ?? NSNumber(value: window.titlebarAppearsTransparent)
            Self.titlebarTransparencyBaselines.setObject(baseline, forKey: window)
            window.appearance = nsAppearance
            window.backgroundColor = windowBackgroundColor
            window.titlebarAppearsTransparent = self == .amoled ? true : baseline.boolValue
        }
    }

    func applyAppearance() {
        appearance.apply()
    }
}

extension Notification.Name {
    static let appearanceModeDidChange = Notification.Name("Procopticon.AppearanceModeDidChange")
}

/// Makes the native toolbar background solid black in AMOLED instead of AppKit vibrancy.
struct AMOLEDToolbarBackground: ViewModifier {
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .toolbarBackground(Color.black, for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
        } else {
            content
        }
    }
}
