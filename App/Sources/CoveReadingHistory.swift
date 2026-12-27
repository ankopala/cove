import Foundation

// One transient history per reader. Capture the live viewport on departure
// so scrolling within a note is preserved when moving forward again.
struct CoveNavigationHistory {
    private var back: [CoveReadingPosition] = []
    private var forward: [CoveReadingPosition] = []

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    mutating func record(from source: CoveReadingPosition, to target: CoveReadingPosition) {
        guard source != target else { return }
        if back.count == 64 { back.removeFirst() }
        back.append(source)
        forward.removeAll()
    }

    func remapped(_ transform: (CoveReadingPosition) -> CoveReadingPosition) -> Self {
        var result = Self()
        result.back = back.map(transform)
        result.forward = forward.map(transform)
        return result
    }

    mutating func goBack(from current: CoveReadingPosition) -> CoveReadingPosition? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        return previous
    }

    mutating func goForward(from current: CoveReadingPosition) -> CoveReadingPosition? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        return next
    }
}

struct CoveReadingPosition: Codable, Equatable {
    struct EPUBAnchor: Codable, Equatable {
        let chapter: Int
        let offset: Int64
        let baseline: CGFloat // Fraction of the uncropped page height
    }

    struct EPUBTypography: Codable, Equatable {
        let fontSize: Int
        let lineHeightPercent: Int
        let pageMarginPoints: Int
        let firstLineIndentEm: Int
    }

    var epubTypography: EPUBTypography?
    var epubAnchor: EPUBAnchor?
    var epubPageSize: CoveEPUBPageSize?
    private(set) var page: Int
    let layout: CovePageLayout?
    let crop: CovePageCrop?
    let zoom: CGFloat
    let rotation: Int
    // Viewport center X and top Y relative to the page. Y can be negative
    // when the preceding page is still visible above the current one.
    private(set) var centerX: CGFloat
    private(set) var topY: CGFloat

    func clamped(toPageCount count: Int) -> Self {
        precondition(count > 0)
        var result = self
        result.page = min(max(0, page), count - 1)
        return result
    }

    func relocating(to newPage: Int, baseline: CGFloat) -> Self {
        guard let anchor = epubAnchor, baseline.isFinite, anchor.baseline.isFinite else { return self }
        var result = self
        result.page = newPage
        let delta = (baseline - anchor.baseline) / (crop ?? .off).contentsRect.height
        switch rotation {
        case 0: result.topY += delta
        case 180: result.topY -= delta
        case 90: result.centerX -= delta
        case 270: result.centerX += delta
        default: return self
        }
        result.epubAnchor = EPUBAnchor(chapter: anchor.chapter, offset: anchor.offset, baseline: baseline)
        return result
    }

    init(page: Int, zoom: CGFloat, rotation: Int, frame: CGRect, viewport: CGRect,
         layout: CovePageLayout = .continuous, crop: CovePageCrop = .off) {
        self.crop = crop
        self.layout = layout
        self.page = page
        self.zoom = zoom
        self.rotation = rotation
        centerX = (viewport.midX - frame.minX) / frame.width
        topY = (viewport.minY - frame.minY) / frame.height
    }

    func isValid(pageCount: Int) -> Bool {
        (0..<pageCount).contains(page) &&
            (CoveZoom.minimum...CoveZoom.maximum).contains(zoom) &&
            [0, 90, 180, 270].contains(rotation) && centerX.isFinite && topY.isFinite
    }

    func origin(in frame: CGRect, viewportWidth: CGFloat) -> CGPoint {
        CGPoint(x: frame.minX + centerX * frame.width - viewportWidth / 2,
                y: frame.minY + topY * frame.height)
    }
}

struct CoveReadingHistory {
    let file: URL

    static let user = CoveReadingHistory(file: URL.applicationSupportDirectory
        .appending(path: "Cove/recent.json"))

    private func entries() throws -> [String: CoveReadingPosition] {
        do {
            let data = try Data(contentsOf: file)
            return try JSONDecoder().decode([String: CoveReadingPosition].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch is DecodingError {
            return [:]
        }
    }

    func position(for document: URL, pageCount: Int,
                  resolve: (CoveReadingPosition) -> CoveReadingPosition = { $0 }) -> CoveReadingPosition? {
        guard let value = try? entries()[document.standardizedFileURL.path] else { return nil }
        let restored = resolve(value)
        return restored.isValid(pageCount: pageCount) ? restored : nil
    }

    func save(_ position: CoveReadingPosition, for document: URL) throws {
        try savePositions([(document, position)])
    }

    func savePositions(_ positions: [(URL, CoveReadingPosition)]) throws {
        guard !positions.isEmpty else { return }
        var records = try entries()
        for (document, position) in positions {
            records[document.standardizedFileURL.path] = position
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: file, options: .atomic)
    }
}

// Groups are saved back to front, tabs in visual order. Selection is keyed
// by path so removing a missing file cannot shift it onto another document.
struct CoveTabGroup: Codable, Equatable {
    let paths: [String]
    let selected: String
}

extension CoveReadingHistory {
    private var sessionFile: URL {
        file.deletingLastPathComponent().appending(path: "session.json")
    }

    func saveSession(_ groups: [CoveTabGroup]) throws {
        try FileManager.default.createDirectory(at: sessionFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(groups).write(to: sessionFile, options: .atomic)
    }

    func restoredGroups() -> [CoveTabGroup] {
        guard let data = try? Data(contentsOf: sessionFile),
              let groups = try? JSONDecoder().decode([CoveTabGroup].self, from: data) else { return [] }
        var seen = Set<String>()
        return groups.compactMap { group in
            let paths = group.paths.filter { path in
                guard path.hasPrefix("/"), seen.insert(path).inserted else { return false }
                let url = URL(fileURLWithPath: path)
                return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
            guard let first = paths.first else { return nil }
            return CoveTabGroup(paths: paths, selected: paths.contains(group.selected) ? group.selected : first)
        }
    }
}

struct CoveBookmark: Codable, Equatable {
    let position: CoveReadingPosition
    var name: String
}

// Keep the saved record intact. Its page can differ from the current layout,
// and two distinct records may now point to the same page.
struct CoveBookmarkLocation: Equatable {
    let saved: CoveBookmark
    let position: CoveReadingPosition

    var title: String {
        let page = "Page \(position.page + 1)"
        return saved.name.isEmpty ? page : "\(page) — \(saved.name)"
    }
}

// Keep explicit bookmarks independent of automatic history and session settings.
// A decode failure must never cause the next edit to overwrite the original file.
extension CoveReadingHistory {
    private var bookmarkFile: URL {
        file.deletingLastPathComponent().appending(path: "bookmarks.json")
    }

    private func bookmarkRecords() throws -> [String: [CoveBookmark]] {
        do {
            return try JSONDecoder().decode([String: [CoveBookmark]].self, from: Data(contentsOf: bookmarkFile))
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        }
    }

    func bookmarks(for document: URL, pageCount: Int,
                   resolve: (CoveReadingPosition) -> CoveReadingPosition = { $0 }) throws -> [CoveBookmarkLocation] {
        let values = try bookmarkRecords()[document.standardizedFileURL.path] ?? []
        return values.compactMap { mark -> CoveBookmarkLocation? in
            let position = resolve(mark.position)
            guard position.isValid(pageCount: pageCount) else { return nil }
            return CoveBookmarkLocation(saved: mark, position: position)
        }.sorted { left, right in
            let a = left.position, b = right.position
            if a.page != b.page { return a.page < b.page }
            if let x = a.epubAnchor, let y = b.epubAnchor {
                return (x.chapter, x.offset) < (y.chapter, y.offset)
            }
            return a.epubAnchor != nil
        }
    }

    private func editBookmarks(for document: URL, upgrade: (CoveReadingPosition) -> CoveReadingPosition,
                               edit: (inout [CoveBookmark]) throws -> Void) throws {
        let key = document.standardizedFileURL.path
        var records = try bookmarkRecords()
        var values = records[key] ?? []
        try edit(&values)
        // Upgrade legacy page-only marks in the same atomic write as a user edit.
        for index in values.indices where values[index].position.epubAnchor == nil {
            let mark = values[index]
            values[index] = CoveBookmark(position: upgrade(mark.position), name: mark.name)
        }
        records[key] = values.isEmpty ? nil : values
        try FileManager.default.createDirectory(at: bookmarkFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: bookmarkFile, options: .atomic)
    }

    func addBookmark(_ position: CoveReadingPosition, for document: URL, pageCount: Int,
                        upgrade: (CoveReadingPosition) -> CoveReadingPosition = { $0 }) throws {
        guard position.isValid(pageCount: pageCount) else {
            throw NSError(
                domain: "com.ankopala.cove.bookmarks", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The current reading position is unavailable."])
        }
        try editBookmarks(for: document, upgrade: upgrade) { values in
            guard !values.contains(where: { $0.position == position }) else { return }
            values.append(CoveBookmark(position: position, name: ""))
        }
    }

    enum BookmarkEdit {
        case rename(String)
        case remove
    }

    func editBookmark(_ saved: CoveBookmark, for document: URL, change: BookmarkEdit,
                      upgrade: (CoveReadingPosition) -> CoveReadingPosition = { $0 }) throws {
        try editBookmarks(for: document, upgrade: upgrade) { values in
            guard let index = values.firstIndex(of: saved) else {
                throw NSError(domain: "com.ankopala.cove.bookmarks", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "The bookmark has changed. Please try again."])
            }
            switch change {
            case .rename(let name):
                values[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            case .remove:
                values.remove(at: index)
            }
        }
    }
}
