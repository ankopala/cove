import Foundation

@main
enum PreferencesTests {
    static func main() {
        let suite = "com.ankopala.cove.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = CovePreferences.load(from: defaults)
        precondition(initial.zoom == .fitWidth && initial.background == .system)
        precondition(initial.layout == .continuous)
        precondition(initial.appearance == .system && !initial.nightReading && initial.showStatusBar)
        precondition(initial.rememberPositions && initial.restoreSession)

        var custom = CovePreferences(layout: .facing, zoom: .fitPage, background: .cream,
                                     appearance: .dark, nightReading: true, showStatusBar: false,
                                     rememberPositions: false, restoreSession: true)
        custom.save(to: defaults)
        precondition(CovePreferences.load(from: UserDefaults(suiteName: suite)!) == custom)
        let newSuite = suite + ".reader"
        let migrated = UserDefaults(suiteName: newSuite)!
        defer { migrated.removePersistentDomain(forName: newSuite) }
        defaults.set("unrelated", forKey: "OtherKey")
        CovePreferences.importIfNeeded(into: migrated, from: suite)
        precondition(CovePreferences.load(from: migrated) == custom)
        precondition(migrated.object(forKey: "OtherKey") == nil)
        initial.save(to: migrated)
        CovePreferences.importIfNeeded(into: migrated, from: suite)
        precondition(CovePreferences.load(from: migrated) == initial)
        precondition(CovePreferences.load(from: defaults) == custom)
        custom.appearance = .light
        custom.nightReading = false
        custom.rememberPositions = true
        custom.restoreSession = false
        custom.save(to: defaults)
        precondition(CovePreferences.load(from: defaults) == custom)
        defaults.set(["zoom": "unknown", "background": "darkGray", "restoreSession": false],
                     forKey: "CoveReaderPreferences")
        let recovered = CovePreferences.load(from: defaults)
        precondition(recovered.zoom == .fitWidth && recovered.background == .darkGray)
        precondition(recovered.appearance == .system && !recovered.nightReading && recovered.showStatusBar)
        precondition(recovered.rememberPositions && !recovered.restoreSession)
        initial.save(to: defaults)
        precondition(CovePreferences.load(from: defaults) == initial)

        let viewport = CGSize(width: 948, height: 760)
        let portrait = CGSize(width: 612, height: 792)
        for page in [portrait, CGSize(width: portrait.height, height: portrait.width)] {
            let width = CovePreferences.Zoom.fitWidth.scale(page: page, viewport: viewport, margin: 16)
            let fit = CovePreferences.Zoom.fitPage.scale(page: page, viewport: viewport, margin: 16)
            precondition(width * page.width <= viewport.width - 32)
            precondition((width + CoveZoom.step) * page.width > viewport.width - 32)
            precondition(fit <= width && fit * page.height <= viewport.height - 32)
            precondition(CovePreferences.Zoom.actualSize.scale(page: page, viewport: viewport, margin: 16) == 1)
        }
        print("Preferences, independent history options and zoom tests passed.")
    }
}
