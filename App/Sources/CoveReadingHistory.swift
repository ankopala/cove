import Foundation

struct CoveReadingPosition: Codable, Equatable {
    let page: Int
    let layout: CovePageLayout?
    let crop: CovePageCrop?
    let zoom: CGFloat
    let rotation: Int
    // Viewport center X and top Y relative to the page. Y can be negative
    // when the preceding page is still visible above the current one.
    let centerX: CGFloat
    let topY: CGFloat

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

    func position(for document: URL, pageCount: Int) -> CoveReadingPosition? {
        guard let value = try? entries()[document.standardizedFileURL.path],
              value.isValid(pageCount: pageCount) else { return nil }
        return value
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

    var title: String {
        let page = "Page \(position.page + 1)"
        return name.isEmpty ? page : "\(page) — \(name)"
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

    func bookmarks(for document: URL, pageCount: Int) throws -> [CoveBookmark] {
        let values = try bookmarkRecords()[document.standardizedFileURL.path] ?? []
        return values.filter { $0.position.isValid(pageCount: pageCount) }
            .sorted { $0.position.page < $1.position.page }
    }

    private func editBookmarks(for document: URL, edit: (inout [CoveBookmark]) -> Void) throws {
        let key = document.standardizedFileURL.path
        var records = try bookmarkRecords()
        var values = records[key] ?? []
        edit(&values)
        records[key] = values.isEmpty ? nil : values
        try FileManager.default.createDirectory(at: bookmarkFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: bookmarkFile, options: .atomic)
    }

    func toggleBookmark(_ position: CoveReadingPosition, for document: URL, pageCount: Int) throws {
        guard position.isValid(pageCount: pageCount) else {
            throw NSError(
                domain: "com.ankopala.cove.bookmarks", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The current reading position is unavailable."])
        }
        try editBookmarks(for: document) { values in
            let exists = values.contains { $0.position.page == position.page && $0.position.isValid(pageCount: pageCount) }
            values.removeAll { $0.position.page == position.page }
            if !exists { values.append(CoveBookmark(position: position, name: "")) }
        }
    }

    func renameBookmark(page: Int, for document: URL, name: String) throws {
        try editBookmarks(for: document) { values in
            guard let index = values.firstIndex(where: { $0.position.page == page }) else { return }
            values[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
