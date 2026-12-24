import AppKit
import CoveCore

// A sidebar owns its worker only while open. Full-page requests have a
// separate generation and never compete for this small bitmap cache.
final class CoveThumbnailRenderer {
    private let scheduler: CoveRenderScheduler
    private let sizes: [CGSize]
    private let cache = CovePageCache(byteLimit: 8 * 1024 * 1024)
    private var visible = 0..<0
    private(set) var rotation = 0
    var onImage: ((Int, CGImage) -> Void)?

    init(url: URL, sizes: [CGSize], reflowLayout: CoveReflowLayout) {
        self.sizes = sizes
        scheduler = CoveRenderScheduler(documentURL: url, workerCount: 1, reflowLayout: reflowLayout)
    }

    deinit { scheduler.invalidate() }

    private func key(_ page: Int) -> CoveRenderKey {
        // The pixel budget is fixed per source page, independent of reader zoom.
        CoveRenderKey(pageIndex: page, zoom: 1, rotation: rotation, contentsScale: 2)
    }

    func image(at page: Int) -> CGImage? { cache.image(for: key(page)) }

    func request(_ rows: Range<Int>, rotation: Int) {
        let range = rows.clamped(to: sizes.indices)
        guard range != visible || self.rotation != rotation else { return }
        visible = range
        self.rotation = rotation
        let generation = scheduler.beginNewGeneration()
        guard !range.isEmpty else { return }
        let center = range.lowerBound + range.count / 2
        let neighbors = max(0, range.lowerBound - 1)..<min(sizes.count, range.upperBound + 1)
        for page in neighbors where image(at: page) == nil {
            let extent = max(sizes[page].width, sizes[page].height)
            guard extent.isFinite, extent > 0 else { continue }
            let renderKey = key(page)
            scheduler.requestPage(at: page, scale: min(64, 288 / extent), rotation: rotation,
                                  generation: generation, visiblePriority: range.contains(page),
                                  distance: abs(page - center)) { [weak self] index, _, image, error in
                guard let self else { return }
                guard let image else {
                    if let error { NSLog("Thumbnail %ld: %@", index + 1, error.localizedDescription) }
                    return
                }
                self.cache.insert(image, for: renderKey)
                self.onImage?(index, image)
            }
        }
    }
}

private final class CoveThumbnailCell: NSTableCellView {
    let preview = NSImageView()
    let number = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        preview.imageScaling = .scaleProportionallyUpOrDown
        number.alignment = .center
        number.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        for view in [preview, number] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            preview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            preview.heightAnchor.constraint(equalToConstant: 144),
            number.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 4),
            number.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: CGImage?) {
        preview.image = image.map { NSImage(cgImage: $0, size: .zero) }
    }
}

final class CoveThumbnailView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let renderer: CoveThumbnailRenderer
    private let count: Int
    private var angle = 0
    private var syncing = false
    var onSelect: ((Int) -> Void)?

    init(url: URL, sizes: [CGSize], reflowLayout: CoveReflowLayout) {
        count = sizes.count
        renderer = CoveThumbnailRenderer(url: url, sizes: sizes, reflowLayout: reflowLayout)
        super.init(frame: .zero)
        hasVerticalScroller = true
        autohidesScrollers = true
        table.headerView = nil
        table.autoresizingMask = [.width]
        table.rowHeight = 178
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Page thumbnails")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("thumbnail"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        documentView = table
        table.reloadData()
        renderer.onImage = { [weak self] row, image in
            let cell = self?.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? CoveThumbnailCell
            cell?.show(image)
        }
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        refresh()
    }

    @objc private func refresh() {
        let rows = table.rows(in: documentVisibleRect)
        guard rows.location != NSNotFound, rows.length > 0 else { return }
        renderer.request(rows.location..<NSMaxRange(rows), rotation: angle)
    }

    var selectedPage: Int { table.selectedRow }

    func selectPage(_ page: Int) {
        table.selectRowIndexes(IndexSet(integer: page), byExtendingSelection: false)
        table.scrollRowToVisible(page)
    }

    func follow(page: Int, rotation: Int) {
        guard (0..<count).contains(page), angle != rotation || table.selectedRow != page else { return }
        syncing = true
        defer { syncing = false }
        if angle != rotation {
            angle = rotation
            renderer.request(0..<0, rotation: rotation)
            table.reloadData()
        }
        selectPage(page)
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("pagePreview")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? CoveThumbnailCell
            ?? CoveThumbnailCell(frame: .zero)
        cell.identifier = id
        cell.number.stringValue = String(row + 1)
        cell.setAccessibilityLabel("Page \(row + 1)")
        cell.show(renderer.image(at: row))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, table.selectedRow >= 0 else { return }
        onSelect?(table.selectedRow)
    }
}
