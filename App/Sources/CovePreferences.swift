import Foundation

struct CovePreferences: Equatable {
    enum Zoom: String, CaseIterable {
        case fitWidth, fitPage, actualSize

        func scale(page: CGSize, viewport: CGSize, margin: CGFloat) -> CGFloat {
            guard self != .actualSize, page.width > 0, page.height > 0,
                  viewport.width > 2 * margin, viewport.height > 2 * margin else { return 1 }
            let width = (viewport.width - 2 * margin) / page.width
            let height = (viewport.height - 2 * margin) / page.height
            let limit = self == .fitWidth ? width : min(width, height)
            // Use a cacheable zoom without rounding above the available space.
            return CoveZoom.quantized((limit / CoveZoom.step).rounded(.down) * CoveZoom.step)
        }
    }

    enum Appearance: String, CaseIterable {
        case system, light, dark
    }

    enum Background: String, CaseIterable {
        case system, white, cream, darkGray
    }

    var layout: CovePageLayout = .continuous
    var zoom: Zoom = .fitWidth
    var background: Background = .system
    var appearance: Appearance = .system
    var nightReading = false
    var showStatusBar = true
    var rememberPositions = true
    var restoreSession = true

    private static let key = "CoveReaderPreferences"

    // Only copy Cove's reader settings. Leave system-managed defaults and the
    // original domain untouched so a previous build can still use them.
    static func importIfNeeded(into defaults: UserDefaults, from domain: String) {
        guard defaults.object(forKey: key) == nil,
              let previous = defaults.persistentDomain(forName: domain)?[key] as? [String: Any] else { return }
        defaults.set(previous, forKey: key)
    }

    static func load(from defaults: UserDefaults) -> Self {
        let values = defaults.dictionary(forKey: key) ?? [:]
        var result = Self()
        if let value = values["layout"] as? String, let layout = CovePageLayout(rawValue: value) {
            result.layout = layout
        }
        if let value = values["zoom"] as? String, let zoom = Zoom(rawValue: value) {
            result.zoom = zoom
        }
        if let value = values["background"] as? String, let background = Background(rawValue: value) {
            result.background = background
        }
        if let value = values["appearance"] as? String, let appearance = Appearance(rawValue: value) {
            result.appearance = appearance
        }
        result.nightReading = values["nightReading"] as? Bool ?? result.nightReading
        result.showStatusBar = values["showStatusBar"] as? Bool ?? result.showStatusBar
        result.rememberPositions = values["rememberPositions"] as? Bool ?? result.rememberPositions
        result.restoreSession = values["restoreSession"] as? Bool ?? result.restoreSession
        return result
    }

    func save(to defaults: UserDefaults) {
        defaults.set([
            "layout": layout.rawValue,
            "zoom": zoom.rawValue,
            "background": background.rawValue,
            "appearance": appearance.rawValue,
            "nightReading": nightReading,
            "showStatusBar": showStatusBar,
            "rememberPositions": rememberPositions,
            "restoreSession": restoreSession
        ], forKey: Self.key)
    }
}
