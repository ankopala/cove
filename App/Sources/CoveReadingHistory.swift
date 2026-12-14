import Foundation

struct CoveReadingPosition: Codable, Equatable {
    let page: Int
    let layout: CovePageLayout?
    let zoom: CGFloat
    let rotation: Int
    // Viewport center X and top Y relative to the page. Y can be negative
    // when the preceding page is still visible above the current one.
    let centerX: CGFloat
    let topY: CGFloat

    init(page: Int, zoom: CGFloat, rotation: Int, frame: CGRect, viewport: CGRect,
         layout: CovePageLayout = .continuous) {
        self.layout = layout
        self.page = page
        self.zoom = zoom
        self.rotation = rotation
        centerX = (viewport.midX - frame.minX) / frame.width
        topY = (viewport.minY - frame.minY) / frame.height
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
              (0..<pageCount).contains(value.page),
              (CoveZoom.minimum...CoveZoom.maximum).contains(value.zoom),
              [0, 90, 180, 270].contains(value.rotation),
              value.centerX.isFinite, value.topY.isFinite else { return nil }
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
