import AppKit
import CoveCore

final class CoveOutlineView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onSelect: ((CoveOutlineItem) -> Void)?

    private let outlineView = NSOutlineView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: "No table of contents")
    private var items: [CoveOutlineItem] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        let title = NSTextField(labelWithString: "Contents")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)

        outlineView.headerView = nil
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.indentationPerLevel = 14
        outlineView.rowSizeStyle = .default
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.setAccessibilityLabel("Table of contents")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveOutlineView is created programmatically")
    }

    func configure(items: [CoveOutlineItem]) {
        self.items = items
        emptyLabel.isHidden = !items.isEmpty
        outlineView.reloadData()
        expandInitiallyOpen(items, parent: nil)
    }

    private func expandInitiallyOpen(_ values: [CoveOutlineItem], parent: Any?) {
        for item in values where item.isOpen {
            outlineView.expandItem(item)
            expandInitiallyOpen(item.children, parent: item)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return items.count }
        return (item as? CoveOutlineItem)?.children.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item else { return items[index] }
        guard let outlineItem = item as? CoveOutlineItem else {
            fatalError("Unexpected outline item type")
        }
        return outlineItem.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? CoveOutlineItem)?.children.isEmpty == false
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        viewFor tableColumn: NSTableColumn?,
        item: Any
    ) -> NSView? {
        guard let item = item as? CoveOutlineItem else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("CoveOutlineCell")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        cell.identifier = identifier
        cell.stringValue = item.title.isEmpty ? "Untitled" : item.title
        cell.lineBreakMode = .byTruncatingTail
        cell.toolTip = item.pageIndex >= 0 ? "Page \(item.pageIndex + 1)" : item.uri
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outlineView.selectedRow
        guard row >= 0, let item = outlineView.item(atRow: row) as? CoveOutlineItem else { return }
        if item.uri.isEmpty {
            if outlineView.isItemExpanded(item) { outlineView.collapseItem(item) }
            else { outlineView.expandItem(item) }
            outlineView.deselectRow(row)
            return
        }
        onSelect?(item)
    }
}
