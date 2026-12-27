import AppKit

extension CovePreferences.Background {
    var color: NSColor {
        switch self {
        case .system: return .underPageBackgroundColor
        case .white: return .white
        case .cream: return NSColor(srgbRed: 0.96, green: 0.93, blue: 0.84, alpha: 1)
        case .darkGray: return NSColor(white: 0.16, alpha: 1)
        }
    }
}

final class CoveSettingsWindow: NSWindowController {
    private let layoutPicker = NSPopUpButton()
    private let zoom = NSPopUpButton()
    private let background = NSPopUpButton()
    private let appearancePicker = NSPopUpButton()
    private let night = NSButton(checkboxWithTitle: "Night reading", target: nil, action: nil)
    private let status = NSButton(checkboxWithTitle: "Show status bar", target: nil, action: nil)
    private let positions = NSButton(checkboxWithTitle: "Remember reading position and zoom", target: nil, action: nil)
    private let session = NSButton(checkboxWithTitle: "Reopen tabs and windows on launch", target: nil, action: nil)
    private let changed: (CovePreferences) -> Void

    init(preferences: CovePreferences, changed: @escaping (CovePreferences) -> Void) {
        self.changed = changed
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Settings"
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false

        for option in CovePreferences.Appearance.allCases {
            switch option {
            case .system: appearancePicker.addItem(withTitle: "System")
            case .light: appearancePicker.addItem(withTitle: "Light")
            case .dark: appearancePicker.addItem(withTitle: "Dark")
            }
        }
        appearancePicker.setAccessibilityLabel("Interface appearance")
        night.toolTip = "Darken pages and lighten text. Images and comics also change color."
        layoutPicker.addItems(withTitles: CovePageLayout.allCases.map(\.title))
        layoutPicker.setAccessibilityLabel("Default layout")
        for option in CovePreferences.Zoom.allCases {
            switch option {
            case .fitWidth: zoom.addItem(withTitle: "Fit Width")
            case .fitPage: zoom.addItem(withTitle: "Fit Page")
            case .actualSize: zoom.addItem(withTitle: "Actual Size (100%)")
            }
        }
        for option in CovePreferences.Background.allCases {
            switch option {
            case .system: background.addItem(withTitle: "System")
            case .white: background.addItem(withTitle: "White")
            case .cream: background.addItem(withTitle: "Cream")
            case .darkGray: background.addItem(withTitle: "Dark Gray")
            }
        }
        zoom.setAccessibilityLabel("Default zoom")
        background.setAccessibilityLabel("Page surroundings")
        positions.toolTip = "Also remembers page size and typography for each EPUB."
        for control: NSControl in [layoutPicker, zoom, background, appearancePicker, night, status, positions, session] {
            control.target = self
            control.action = #selector(updatePreferences)
        }
        let reset = NSButton(title: "Restore Defaults", target: self, action: #selector(resetPreferences))
        let note = NSTextField(labelWithString: "Saved zoom takes precedence over the default.")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Default layout:"), layoutPicker],
            [NSTextField(labelWithString: "Default zoom:"), zoom],
            [NSGridCell.emptyContentView, note],
            [NSTextField(labelWithString: "Appearance:"), appearancePicker],
            [NSTextField(labelWithString: "Page surroundings:"), background],
            [NSGridCell.emptyContentView, night],
            [NSGridCell.emptyContentView, status],
            [NSGridCell.emptyContentView, positions],
            [NSGridCell.emptyContentView, session],
            [NSGridCell.emptyContentView, reset]
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 12
        grid.row(at: 9).topPadding = 8
        let content = NSView()
        window.contentView = content
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            appearancePicker.widthAnchor.constraint(equalTo: zoom.widthAnchor),
            layoutPicker.widthAnchor.constraint(equalTo: zoom.widthAnchor),
            zoom.widthAnchor.constraint(equalToConstant: 188),
            background.widthAnchor.constraint(equalTo: zoom.widthAnchor)
        ])
        display(preferences)
        window.setContentSize(content.fittingSize)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func display(_ preferences: CovePreferences) {
        appearancePicker.selectItem(at: CovePreferences.Appearance.allCases.firstIndex(of: preferences.appearance)!)
        night.state = preferences.nightReading ? .on : .off
        background.isEnabled = !preferences.nightReading
        status.state = preferences.showStatusBar ? .on : .off
        layoutPicker.selectItem(at: CovePageLayout.allCases.firstIndex(of: preferences.layout)!)
        zoom.selectItem(at: CovePreferences.Zoom.allCases.firstIndex(of: preferences.zoom)!)
        background.selectItem(at: CovePreferences.Background.allCases.firstIndex(of: preferences.background)!)
        positions.state = preferences.rememberPositions ? .on : .off
        session.state = preferences.restoreSession ? .on : .off
    }

    @objc private func updatePreferences() {
        changed(CovePreferences(layout: CovePageLayout.allCases[layoutPicker.indexOfSelectedItem],
                                zoom: CovePreferences.Zoom.allCases[zoom.indexOfSelectedItem],
                                background: CovePreferences.Background.allCases[background.indexOfSelectedItem],
                                appearance: CovePreferences.Appearance.allCases[appearancePicker.indexOfSelectedItem],
                                nightReading: night.state == .on,
                                showStatusBar: status.state == .on,
                                rememberPositions: positions.state == .on,
                                restoreSession: session.state == .on))
    }

    @objc private func resetPreferences() {
        display(CovePreferences())
        updatePreferences()
    }
}
