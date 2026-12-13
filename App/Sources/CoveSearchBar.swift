import AppKit

final class CoveSearchBar: NSView {
    let searchField = NSSearchField(frame: .zero)
    let previousButton = NSButton(frame: .zero)
    let nextButton = NSButton(frame: .zero)
    let resultPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let statusLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5

        searchField.placeholderString = "Find in document"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = .systemFont(ofSize: 13)

        configure(button: previousButton, symbol: "chevron.up", tooltip: "Previous match (⇧⌘G)")
        configure(button: nextButton, symbol: "chevron.down", tooltip: "Next match (⌘G)")

        resultPopup.translatesAutoresizingMaskIntoConstraints = false
        resultPopup.font = .systemFont(ofSize: 11)
        resultPopup.toolTip = "Jump to a search result"
        resultPopup.isEnabled = false

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail

        [searchField, previousButton, nextButton, resultPopup, statusLabel].forEach(addSubview)

        let fieldWidth = searchField.widthAnchor.constraint(equalToConstant: 220)
        fieldWidth.priority = .defaultLow
        let statusWidth = statusLabel.widthAnchor.constraint(equalToConstant: 130)
        statusWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            searchField.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            fieldWidth,

            previousButton.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 6),
            previousButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            previousButton.widthAnchor.constraint(equalToConstant: 28),
            nextButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 4),
            nextButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 28),

            resultPopup.leadingAnchor.constraint(equalTo: nextButton.trailingAnchor, constant: 8),
            resultPopup.centerYAnchor.constraint(equalTo: centerYAnchor),
            resultPopup.widthAnchor.constraint(equalToConstant: 112),

            statusLabel.leadingAnchor.constraint(equalTo: resultPopup.trailingAnchor, constant: 8),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
            statusWidth
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveSearchBar is created programmatically")
    }

    private func configure(button: NSButton, symbol: String, tooltip: String) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .texturedRounded
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.isEnabled = false
    }
}
