import Foundation

@main
enum ReadingHistoryTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = CoveReadingHistory(file: directory.appending(path: "recent.json"))
        let first = directory.appending(path: "A/book.pdf")
        let second = directory.appending(path: "B/book.pdf")
        precondition(history.position(for: first, pageCount: 10) == nil)

        let frame = CGRect(x: 16, y: 5000, width: 1200, height: 900)
        let viewport = CGRect(x: 150, y: 5345, width: 800, height: 600)
        let position = CoveReadingPosition(page: 6, zoom: 2, rotation: 90,
                                           frame: frame, viewport: viewport, layout: .facingRTL, crop: .medium)
        let overlap = CoveReadingPosition(page: 4, zoom: 1, rotation: 0,
                                          frame: frame, viewport: viewport.offsetBy(dx: 0, dy: -400))
        try history.savePositions([(first, position), (second, overlap)])
        let reopened = CoveReadingHistory(file: history.file)
        let restored = reopened.position(for: first, pageCount: 10)!
        precondition(restored == position)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(position)) as! [String: Any]
        legacy.removeValue(forKey: "crop")
        legacy["layout"] = "facing"
        let decoded = try JSONDecoder().decode(CoveReadingPosition.self,
                                               from: JSONSerialization.data(withJSONObject: legacy))
        precondition(decoded.crop == nil && decoded.layout == .facing)
        precondition(restored.origin(in: frame, viewportWidth: 800) == viewport.origin)
        let resized = restored.origin(in: frame.offsetBy(dx: 20, dy: 100), viewportWidth: 600)
        precondition(resized == CGPoint(x: 270, y: 5445))
        precondition(reopened.position(for: first, pageCount: 6) == nil)
        precondition(reopened.position(for: second, pageCount: 10) == overlap)
        precondition(overlap.origin(in: frame, viewportWidth: 800).y == 4945)
        try history.save(overlap, for: first)
        precondition(reopened.position(for: first, pageCount: 10) == overlap)
        try Data("broken".utf8).write(to: history.file)
        precondition(reopened.position(for: first, pageCount: 10) == nil)
        try history.save(position, for: first)
        precondition(reopened.position(for: first, pageCount: 10) == position)
        let third = directory.appending(path: "third.epub")
        for url in [first, second, third] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let groups = [
            CoveTabGroup(paths: [second.path, first.path], selected: first.path),
            CoveTabGroup(paths: [third.path], selected: third.path)
        ]
        try history.saveSession(groups)
        precondition(reopened.restoredGroups() == groups)
        try FileManager.default.removeItem(at: first)
        precondition(reopened.restoredGroups() == [
            CoveTabGroup(paths: [second.path], selected: second.path), groups[1]
        ])
        try history.saveSession([groups[1], groups[1], CoveTabGroup(paths: [directory.path], selected: "")])
        precondition(reopened.restoredGroups() == [groups[1]])
        try history.saveSession([])
        precondition(reopened.restoredGroups().isEmpty)
        try Data("broken".utf8).write(to: directory.appending(path: "session.json"))
        precondition(reopened.restoredGroups().isEmpty)
        precondition(reopened.position(for: first, pageCount: 10) == position)
        try history.toggleBookmark(position, for: first, pageCount: 10)
        try history.toggleBookmark(overlap, for: first, pageCount: 10)
        try history.toggleBookmark(position, for: second, pageCount: 10)
        try history.renameBookmark(page: 6, for: first, name: "  章节一  ")
        let bookmarks = try reopened.bookmarks(for: first, pageCount: 10)
        precondition(bookmarks.map(\.position) == [overlap, position])
        precondition(bookmarks.map(\.title) == ["Page 5", "Page 7 — 章节一"])
        let shorter = try reopened.bookmarks(for: first, pageCount: 6)
        precondition(shorter.map(\.position) == [overlap])
        let other = try reopened.bookmarks(for: second, pageCount: 10)
        precondition(other.count == 1 && other[0].title == "Page 7")
        try history.toggleBookmark(position, for: first, pageCount: 10)
        let remaining = try reopened.bookmarks(for: first, pageCount: 10)
        precondition(remaining == shorter)
        precondition(reopened.position(for: first, pageCount: 10) == position)
        do {
            try history.toggleBookmark(position, for: first, pageCount: 4)
            fatalError("Accepted bookmark outside the document")
        } catch {}
        let bookmarkFile = directory.appending(path: "bookmarks.json")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: bookmarkFile)
        do {
            try history.toggleBookmark(position, for: first, pageCount: 10)
            fatalError("Overwrote damaged bookmarks")
        } catch is DecodingError {}
        let preserved = try Data(contentsOf: bookmarkFile)
        precondition(preserved == damaged)
        print("Reading history, session, bookmark isolation, sorting, renaming and recovery passed.")
    }
}
