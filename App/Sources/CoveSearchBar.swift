import AppKit

final class CoveSearchBar: NSView {
    let searchField = NSSearchField(frame: .zero)
    let previousButton = NSButton(frame: .zero)
    let nextButton = NSButton(frame: .zero)
    let closeButton = NSButton(frame: .zero)
    let resultPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let statusLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        updateColors()
        layer?.borderWidth = 0.5

        searchField.setAccessibilityLabel("Find in document")
        searchField.placeholderString = "Find in document"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = .systemFont(ofSize: 13)

        configure(button: previousButton, symbol: "chevron.up", label: "Previous match", shortcut: "⇧⌘G")
        configure(button: nextButton, symbol: "chevron.down", label: "Next match", shortcut: "⌘G")
        configure(button: closeButton, symbol: "xmark", label: "Close search", shortcut: "Esc")
        previousButton.isEnabled = false
        nextButton.isEnabled = false

        resultPopup.translatesAutoresizingMaskIntoConstraints = false
        resultPopup.font = .systemFont(ofSize: 11)
        resultPopup.setAccessibilityLabel("Search results")
        resultPopup.toolTip = "Jump to a search result"
        resultPopup.isEnabled = false

        statusLabel.setAccessibilityLabel("Search status")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail

        [searchField, previousButton, nextButton, resultPopup, statusLabel, closeButton].forEach(addSubview)

        let fieldWidth = searchField.widthAnchor.constraint(equalToConstant: 220)
        fieldWidth.priority = .defaultLow
        let statusWidth = statusLabel.widthAnchor.constraint(equalToConstant: 130)
        statusWidth.priority = .defaultLow
        let popupWidth = resultPopup.widthAnchor.constraint(equalToConstant: 112)
        popupWidth.priority = NSLayoutConstraint.Priority(749)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(500), for: .horizontal)
        resultPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            searchField.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            fieldWidth,

            previousButton.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 6),
            previousButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            previousButton.widthAnchor.constraint(equalToConstant: 28),
            nextButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 4),
            nextButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 28),

            resultPopup.leadingAnchor.constraint(equalTo: nextButton.trailingAnchor, constant: 8),
            resultPopup.centerYAnchor.constraint(equalTo: centerYAnchor),
            popupWidth,
            resultPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 38),

            statusLabel.leadingAnchor.constraint(equalTo: resultPopup.trailingAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 28),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            statusWidth
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveSearchBar is created programmatically")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private func configure(button: NSButton, symbol: String, label: String, shortcut: String) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .texturedRounded
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        button.toolTip = "\(label) (\(shortcut))"
    }
}
