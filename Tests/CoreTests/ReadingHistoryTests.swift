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
        let note = CoveReadingPosition(page: 6, zoom: 2, rotation: 90, frame: frame,
                                       viewport: viewport.offsetBy(dx: 0, dy: 220), layout: .facingRTL, crop: .medium)
        var jumps = CoveNavigationHistory()
        precondition(!jumps.canGoBack && !jumps.canGoForward)
        jumps.record(from: position, to: note)
        precondition(jumps.goBack(from: overlap) == position)
        jumps.record(from: position, to: position)
        precondition(!jumps.canGoBack && jumps.goForward(from: position) == overlap)
        precondition(jumps.goBack(from: overlap) == position)
        jumps.record(from: position, to: note)
        precondition(!jumps.canGoForward)
        for _ in 0..<32 {
            jumps.record(from: note, to: overlap)
            jumps.record(from: overlap, to: note)
        }
        for _ in 0..<32 {
            precondition(jumps.goBack(from: note) == overlap)
            precondition(jumps.goBack(from: overlap) == note)
        }
        precondition(jumps.goBack(from: note) == nil)

        try history.savePositions([(first, position), (second, overlap)])
        let reopened = CoveReadingHistory(file: history.file)
        let restored = reopened.position(for: first, pageCount: 10)!
        precondition(restored == position)
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(position)) as! [String: Any]
        legacy.removeValue(forKey: "crop")
        legacy["layout"] = "facing"
        let decoded = try JSONDecoder().decode(CoveReadingPosition.self,
                                               from: JSONSerialization.data(withJSONObject: legacy))
        precondition(decoded.epubPageSize == nil && decoded.crop == nil && decoded.layout == .facing)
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
        precondition(decoded.epubAnchor == nil && decoded.epubTypography == nil)
        var anchored = position
        for invalid in ["", "99", "-1", "100.5", "4097", String(repeating: "9", count: 30)] {
            precondition(CoveEPUBPageSize.parse(width: invalid, height: "500") == nil)
            precondition(CoveEPUBPageSize.parse(width: "500", height: invalid) == nil)
        }
        anchored.epubPageSize = CoveEPUBPageSize.parse(width: " 100 ", height: "4096")
        precondition(anchored.epubPageSize == .custom(width: 100, height: 4096))
        anchored.epubTypography = .init(fontSize: 18, lineHeightPercent: 150,
                                        pageMarginPoints: 16, firstLineIndentEm: 2)
        let otherBook = directory.appending(path: "other.epub")
        var adaptive = position
        adaptive.epubPageSize = .adaptivePage
        try history.savePositions([(third, anchored), (otherBook, adaptive)])
        precondition(reopened.position(for: third, pageCount: 10) == anchored)
        precondition(reopened.position(for: otherBook, pageCount: 10) == adaptive)
        anchored.epubAnchor = .init(chapter: 2, offset: 8192, baseline: 0.25)
        var trail = CoveNavigationHistory()
        trail.record(from: anchored, to: overlap)
        trail.record(from: overlap, to: note)
        precondition(trail.goBack(from: note) == overlap)
        var remapped = trail.remapped { $0.clamped(toPageCount: 3) }
        precondition(remapped.goBack(from: overlap.clamped(toPageCount: 3))?.page == 2)
        precondition(remapped.goForward(from: anchored.clamped(toPageCount: 3))?.page == 2)
        precondition(remapped.goForward(from: overlap.clamped(toPageCount: 3))?.page == 2)
        try history.save(anchored, for: third)
        let moved = reopened.position(for: third, pageCount: 3) { saved in
            precondition(saved == anchored)
            return saved.relocating(to: 1, baseline: 0.45)
        }
        precondition(moved?.epubTypography == anchored.epubTypography)
        precondition(moved?.epubPageSize == anchored.epubPageSize)
        precondition(moved?.page == 1 && moved?.topY == position.topY)
        precondition(abs(moved!.centerX - position.centerX + 0.25) < 0.00001)
        for angle in [0, 90, 180, 270] {
            var source = CoveReadingPosition(page: 4, zoom: 1, rotation: angle,
                                             frame: frame, viewport: viewport, crop: .medium)
            source.epubAnchor = anchored.epubAnchor
            let target = source.relocating(to: 2, baseline: 0.45)
            let dx = angle == 90 ? -0.25 : angle == 270 ? 0.25 : 0
            let dy = angle == 180 ? -0.25 : angle == 0 ? 0.25 : 0
            precondition(abs(target.centerX - source.centerX - dx) < 0.00001)
            precondition(abs(target.topY - source.topY - dy) < 0.00001)
        }
        try history.addBookmark(position, for: third, pageCount: 10)
        let original = CoveBookmark(position: position, name: "")
        try history.editBookmark(original, for: third, change: .rename("旧书签")) { old in
            precondition(old == position)
            return anchored
        }
        let upgraded = try reopened.bookmarks(for: third, pageCount: 10)
        precondition(upgraded.map(\.saved) == [CoveBookmark(position: anchored, name: "旧书签")])

        // Two old pages collapse onto one new page, both beyond the new page count.
        var earlier = overlap
        earlier.epubAnchor = .init(chapter: 2, offset: 1024, baseline: 0.2)
        try history.addBookmark(earlier, for: third, pageCount: 10)
        func condensed() throws -> [CoveBookmarkLocation] {
            try reopened.bookmarks(for: third, pageCount: 2) {
                $0.relocating(to: 1, baseline: $0.epubAnchor?.offset == 1024 ? 0.1 : 0.7)
            }
        }
        let together = try condensed()
        precondition(together.map(\.title) == ["Page 2", "Page 2 — 旧书签"])
        precondition(together.map(\.saved.position) == [earlier, anchored])
        try history.editBookmark(together[0].saved, for: third, change: .rename("第一段"))
        let renamed = try condensed()
        precondition(renamed.map(\.title) == ["Page 2 — 第一段", "Page 2 — 旧书签"])
        do {
            try history.editBookmark(together[0].saved, for: third, change: .remove)
            fatalError("A stale edit removed a renamed bookmark")
        } catch {}
        try history.editBookmark(renamed[1].saved, for: third, change: .remove)
        let expanded = try reopened.bookmarks(for: third, pageCount: 10)
        precondition(expanded.map(\.title) == ["Page 5 — 第一段"] && expanded.first?.position == earlier)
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
        try history.addBookmark(position, for: first, pageCount: 10)
        try history.addBookmark(overlap, for: first, pageCount: 10)
        try history.addBookmark(position, for: second, pageCount: 10)
        try history.editBookmark(original, for: first, change: .rename("  章节一  "))
        let bookmarks = try reopened.bookmarks(for: first, pageCount: 10)
        precondition(bookmarks.map(\.position) == [overlap, position])
        precondition(bookmarks.map(\.title) == ["Page 5", "Page 7 — 章节一"])
        let shorter = try reopened.bookmarks(for: first, pageCount: 6)
        precondition(shorter.map(\.position) == [overlap])
        let other = try reopened.bookmarks(for: second, pageCount: 10)
        precondition(other.count == 1 && other[0].title == "Page 7")
        try history.editBookmark(bookmarks[1].saved, for: first, change: .remove)
        let remaining = try reopened.bookmarks(for: first, pageCount: 10)
        precondition(remaining == shorter)
        precondition(reopened.position(for: first, pageCount: 10) == position)
        do {
            try history.addBookmark(position, for: first, pageCount: 4)
            fatalError("Accepted bookmark outside the document")
        } catch {}
        let bookmarkFile = directory.appending(path: "bookmarks.json")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: bookmarkFile)
        do {
            try history.addBookmark(position, for: first, pageCount: 10)
            fatalError("Overwrote damaged bookmarks")
        } catch is DecodingError {}
        let preserved = try Data(contentsOf: bookmarkFile)
        precondition(preserved == damaged)
        print("Reading history, session, bookmark isolation, sorting, renaming and recovery passed.")
    }
}
