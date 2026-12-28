import AppKit
import Darwin
import UniformTypeIdentifiers

final class CoveAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let recentMenu = NSMenu(title: "Open Recent")
    private let bookmarkMenu = NSMenu(title: "Bookmarks")
    private let opener = CoveEPUBOpener()
    private var opening: [URL: CoveWindow] = [:]
    private var afterOpening: (() -> Void)?
    private var windowControllers: [CoveWindowController] = []
    private var history: CoveReadingHistory? = .user
    private let nightItem = NSMenuItem(title: "Night Reading", action: #selector(toggleNight(_:)), keyEquivalent: "n")
    private let statusItem = NSMenuItem(title: "Show Status Bar", action: #selector(toggleStatus(_:)), keyEquivalent: "/")
    private var settingsWindow: CoveSettingsWindow?
    private var preferences = CovePreferences()
    private var welcomeWindow: CoveWindow?
    private var readerStressTestTimer: Timer?
    private var readerSearchTestTimer: Timer?
    private var readerPinchTestTimer: Timer?
    private var readerNavigationTestTimer: Timer?

    private let isReaderTest = CommandLine.arguments.contains { $0.hasPrefix("--reader-") }

    private var usesTemporaryHistory: Bool {
        CommandLine.arguments.contains("--reader-position-test") ||
            CommandLine.arguments.contains("--reader-tabs-test")
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Multiple local builds share a bundle identifier. Load this build's
        // Dock icon directly instead of relying on the registered app icon.
        if let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           let url = Bundle.main.url(forResource: file, withExtension: nil),
           let icon = NSImage(contentsOf: url), icon.isValid {
            NSApp.applicationIconImage = icon
        }
        NSWindow.allowsAutomaticWindowTabbing = false
        installMainMenu()
        if isReaderTest {
            history = nil
        } else {
            if Bundle.main.bundleIdentifier == "com.ankopala.cove.reader" {
                CovePreferences.importIfNeeded(into: .standard, from: "com.ankopala.cove")
            }
            preferences = .load(from: .standard)
        }
        applyPreferences(preferences)
        if usesTemporaryHistory {
            history = CoveReadingHistory(file: FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString).appending(path: "recent.json"))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--reader-benchmark") {
            benchmarkWindow()
            return
        }
        let paths = CommandLine.arguments.dropFirst().filter { argument in
            !argument.hasPrefix("-") && FileManager.default.fileExists(atPath: argument)
        }
        for path in paths {
            open(url: URL(fileURLWithPath: path))
        }
        if paths.isEmpty && windowControllers.isEmpty && opening.isEmpty {
            restoreSession()
        }
        if windowControllers.isEmpty && opening.isEmpty {
            showWelcomeWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        guard isReaderTest else { return }
        if opening.isEmpty { runReaderTests(paths: paths) }
        else { afterOpening = { [weak self] in self?.runReaderTests(paths: paths) } }
    }

    private func runReaderTests(paths: [String]) {
        if CommandLine.arguments.contains("--reader-layout-test") {
            let passed = runLayoutTest()
            print(passed ? "Layout test passed." : "Layout test failed.")
            exit(passed ? EXIT_SUCCESS : EXIT_FAILURE)
        } else if CommandLine.arguments.contains("--reader-tabs-test") {
            let passed = runTabsTest()
            print(passed ? "Reader tabs test passed." : "Reader tabs test failed.")
            exit(passed ? EXIT_SUCCESS : EXIT_FAILURE)
        } else if CommandLine.arguments.contains("--reader-position-test") {
            guard let path = paths.first, runPositionTest(URL(fileURLWithPath: path)) else {
                FileHandle.standardError.write(Data("Reading position regression failed.\n".utf8))
                exit(EXIT_FAILURE)
            }
            print("Reading position test passed.")
            exit(EXIT_SUCCESS)
        } else if CommandLine.arguments.contains("--reader-stress-test") {
            startReaderStressTest(scrolling: false)
        } else if CommandLine.arguments.contains("--reader-scroll-stress-test") {
            startReaderStressTest(scrolling: true)
        } else if CommandLine.arguments.contains("--reader-search-stress-test") {
            startReaderSearchStressTest()
        } else if CommandLine.arguments.contains("--reader-pinch-stress-test") {
            startReaderPinchStressTest()
        } else if CommandLine.arguments.contains("--reader-navigation-stress-test") {
            startReaderNavigationStressTest()
        }
    }

    private func benchmarkWindow() {
        let launched = DispatchTime.now()
        guard CommandLine.arguments.count == 3,
              let start = CoveCommandLine.benchmarkStart, start <= launched else {
            fputs("Use scripts/benchmark.py --desktop to measure launch.\n", stderr)
            exit(EXIT_FAILURE)
        }
        let opening = DispatchTime.now()
        guard let window = openReader(url: URL(fileURLWithPath: CommandLine.arguments[2]), beside: nil),
              let reader = windowControllers.first else { exit(EXIT_FAILURE) }
        NSApp.activate(ignoringOtherApps: true)
        Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { timer in
            if CoveCommandLine.elapsed(opening, .now()) > 30_000 {
                fputs("First screen timed out.\n", stderr)
                exit(EXIT_FAILURE)
            }
            guard window.isVisible, reader.visibleImagesReady else { return }
            timer.invalidate()
            window.displayIfNeeded()
            CATransaction.flush()
            let ready = DispatchTime.now()
            CoveCommandLine.reportPerformance([
                "launch_callback_ms": CoveCommandLine.elapsed(start, launched),
                "open_to_screen_ms": CoveCommandLine.elapsed(opening, ready),
                "launch_to_screen_ms": CoveCommandLine.elapsed(start, ready)
            ])
            NSApp.terminate(nil)
        }
    }

    private func runLayoutTest() -> Bool {
        guard let reader = windowControllers.first, reader.coreDocument.pageCount >= 10 else { return false }
        guard reader.verifySearchFocusForTesting() else {
            fputs("Search focus or accessibility label check failed.\n", stderr)
            return false
        }
        reader.setLayout(.single)
        reader.scrollToPage(3)
        guard reader.visiblePagesForTesting == [3] else { return false }
        reader.toggleThumbnails()
        guard reader.thumbnailSelectionForTesting == 3 else { return false }
        reader.selectThumbnailForTesting(7)
        guard reader.currentPageForTesting == 7 else { return false }
        reader.scrollToPage(3)
        guard reader.thumbnailSelectionForTesting == 3 else { return false }
        reader.toggleOutline(nil)
        guard !reader.thumbnailsVisible, reader.outlineVisible else { return false }
        reader.toggleThumbnails()
        guard !reader.outlineVisible, reader.thumbnailSelectionForTesting == 3 else { return false }
        reader.toggleThumbnails()
        guard !reader.thumbnailsVisible, reader.currentPageForTesting == 3 else { return false }
        reader.setLayout(.facing)
        guard reader.visiblePagesForTesting == [2, 3], reader.currentPageForTesting == 3 else { return false }
        reader.scrollToRelativePage(1)
        guard reader.visiblePagesForTesting == [4, 5] else { return false }
        reader.scrollToPage(9)
        guard reader.visiblePagesForTesting == [8, 9], reader.readingPosition.page == 9 else { return false }
        let generation = reader.renderGenerationForTesting
        toggleNight(nil)
        guard reader.renderGenerationForTesting == generation, reader.currentPageForTesting == 9 else { return false }
        toggleStatus(nil)
        guard reader.window?.title.contains("9–10/") == true, reader.currentPageForTesting == 9 else { return false }
        toggleStatus(nil)
        toggleNight(nil)
        guard reader.window?.title == reader.documentURL.lastPathComponent else { return false }
        reader.setLayout(.facingRTL)
        reader.setCrop(.medium)
        guard reader.visiblePagesForTesting == [8, 9], reader.readingPosition.crop == .medium,
              reader.readingPosition.layout == .facingRTL else { return false }
        reader.setCrop(.off)
        reader.setLayout(.continuous)
        return reader.visiblePagesForTesting.contains(9)
    }

    private func runTabsTest() -> Bool {
        guard let history, windowControllers.count == 2 else { return false }
        defer { try? FileManager.default.removeItem(at: history.file.deletingLastPathComponent()) }
        let first = windowControllers[0]
        let second = windowControllers[1]
        guard let window = first.window, let next = second.window,
              window.tabbedWindows == [window, next],
              window.tabGroup?.selectedWindow === next,
              first.coreDocument.pageCount > 6 else { return false }
        guard open(url: first.documentURL), windowControllers.count == 2,
              window.tabGroup?.selectedWindow === window else { return false }
        first.scrollToPage(5)
        first.scrollBySmall(1)
        let expected = first.readingPosition
        window.selectNextTab(nil)
        guard window.tabGroup?.selectedWindow === next else { return false }
        next.selectPreviousTab(nil)
        guard window.tabGroup?.selectedWindow === window else { return false }
        let group = CoveTabGroup(paths: [first.documentURL.path, second.documentURL.path],
                                 selected: first.documentURL.path)
        saveSession()
        guard history.restoredGroups() == [group] else { return false }
        second.close()
        guard sessionGroups().first?.paths == [first.documentURL.path] else { return false }
        first.close()
        guard windowControllers.isEmpty else { return false }
        restoreSession()
        guard sessionGroups() == [group], let actual = windowControllers.first?.readingPosition else {
            return false
        }
        return actual.page == expected.page && abs(actual.topY - expected.topY) < 0.002
    }

    private func runPositionTest(_ url: URL) -> Bool {
        guard let history, let reader = windowControllers.first,
              reader.coreDocument.pageCount >= 10 else { return false }
        defer { try? FileManager.default.removeItem(at: history.file.deletingLastPathComponent()) }
        reader.rotateRight(nil)
        reader.zoomIn(nil)
        reader.scrollToPage(6)
        reader.scrollBySmall(1)
        let expected = reader.readingPosition
        toggleBookmark(nil)
        guard reader.bookmarks?[expected.page]?.first?.position == expected else { return false }
        reader.close()
        guard windowControllers.isEmpty, expected.page == 6, expected.topY > 0,
              open(url: url), let reopened = windowControllers.first else { return false }
        let actual = reopened.readingPosition
        guard actual.page == expected.page, actual.rotation == 90, actual.zoom == expected.zoom,
              abs(actual.topY - expected.topY) < 0.001,
              abs(actual.centerX - expected.centerX) < 0.001 else { return false }

        reopened.scrollToPage(4)
        reopened.scrollBySmall(-1)
        let overlap = reopened.readingPosition
        saveSession()
        guard overlap.topY < 0, history.position(for: url, pageCount: 10) == overlap,
              history.position(for: url, pageCount: 2) == nil else { return false }
        reopened.close()
        guard open(url: url), let finalReader = windowControllers.first else { return false }
        let restored = finalReader.readingPosition
        guard restored.page == overlap.page, abs(restored.topY - overlap.topY) < 0.001 else { return false }
        menuNeedsUpdate(bookmarkMenu)
        guard let item = bookmarkMenu.items.first(where: { $0.action == #selector(jumpToBookmark(_:)) }) else {
            return false
        }
        jumpToBookmark(item)
        let jumped = finalReader.readingPosition
        guard jumped.page == expected.page, abs(jumped.topY - expected.topY) < 0.001 else { return false }
        toggleBookmark(nil)
        return finalReader.bookmarks?.isEmpty == true
    }

    private func startReaderNavigationStressTest() {
        guard let controller = windowControllers.last else {
            FileHandle.standardError.write(Data("Reader navigation stress test requires an open document.\n".utf8))
            exit(EXIT_FAILURE)
        }
        readerNavigationTestTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) {
            [weak self, weak controller] timer in
            guard let self, let controller else { exit(EXIT_FAILURE) }
            self.readerNavigationTestTimer = nil
            guard controller.openFirstOutlineDestinationForTesting(),
                  controller.outlineVisibleForTesting,
                  controller.currentPageForTesting == 1 else {
                FileHandle.standardError.write(Data("Outline sidebar or destination navigation failed: visible \(controller.outlineVisibleForTesting), page \(controller.currentPageForTesting + 1).\n".utf8))
                exit(EXIT_FAILURE)
            }

            controller.scrollToPage(0)
            guard controller.hitTestFirstInternalLinkForTesting(),
                  controller.openFirstInternalLinkForTesting(),
                  controller.currentPageForTesting == 2 else {
                FileHandle.standardError.write(Data("Internal-link hit testing or navigation failed.\n".utf8))
                exit(EXIT_FAILURE)
            }

            controller.goBack(nil)
            guard controller.currentPageForTesting == 0 else {
                FileHandle.standardError.write(Data("Back from internal link failed.\n".utf8))
                exit(EXIT_FAILURE)
            }
            controller.goForward(nil)
            guard controller.currentPageForTesting == 2 else {
                FileHandle.standardError.write(Data("Forward to internal link failed.\n".utf8))
                exit(EXIT_FAILURE)
            }

            controller.rotateRight(nil)
            guard controller.selectFirstMatchForTesting("MuPDF"),
                  controller.selectedTextForTesting.trimmingCharacters(in: .whitespacesAndNewlines) == "MuPDF",
                  controller.selectionQuadCountForTesting > 0 else {
                FileHandle.standardError.write(Data("Rotated text selection failed.\n".utf8))
                exit(EXIT_FAILURE)
            }
            controller.copy(nil)
            guard NSPasteboard.general.string(forType: .string)?.contains("MuPDF") == true else {
                FileHandle.standardError.write(Data("Copy did not put the selected text on the pasteboard.\n".utf8))
                exit(EXIT_FAILURE)
            }

            controller.selectAll(nil)
            guard controller.selectedTextForTesting.contains("Cove + MuPDF"),
                  controller.selectedTextForTesting.contains("page 3") else {
                FileHandle.standardError.write(Data("Select-all did not include the expected page text on page \(controller.currentPageForTesting + 1): \(controller.selectedTextForTesting)\n".utf8))
                exit(EXIT_FAILURE)
            }
            controller.window?.setFrame(
                NSRect(x: 100, y: 100, width: 900, height: 680),
                display: true,
                animate: true
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("Reader navigation stress test passed: outline, link hit testing, internal navigation, rotated selection, copy, select-all, and resize.")
                NSApp.terminate(nil)
            }
        }
    }

    private func startReaderPinchStressTest() {
        guard let controller = windowControllers.last else {
            FileHandle.standardError.write(Data("Reader pinch stress test requires an open document.\n".utf8))
            exit(EXIT_FAILURE)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak controller] in
            guard let self, let controller else { exit(EXIT_FAILURE) }
            guard controller.hasVisiblePageImageForTesting else {
                FileHandle.standardError.write(Data("Pinch test did not get an initial page image.\n".utf8))
                exit(EXIT_FAILURE)
            }

            let initialZoom = controller.zoomForTesting
            let initialGeneration = controller.renderGenerationForTesting
            let initialAnchor = controller.zoomAnchorForTesting()
            var iteration = 0
            controller.pinchForTesting(.began)

            self.readerPinchTestTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) {
                [weak self, weak controller] timer in
                guard let self, let controller else {
                    timer.invalidate()
                    exit(EXIT_FAILURE)
                }
                iteration += 1
                let factor = 1 + CGFloat(iteration) * 0.01
                controller.pinchForTesting(.changed, delta: factor / (factor - 0.01) - 1)

                guard abs(controller.zoomForTesting - initialZoom * factor) < 0.00001,
                      controller.renderGenerationForTesting == initialGeneration,
                      controller.hasVisiblePageImageForTesting else {
                    timer.invalidate()
                    FileHandle.standardError.write(Data("Pinch preview cleared images or triggered a render at iteration \(iteration).\n".utf8))
                    exit(EXIT_FAILURE)
                }

                guard iteration >= 60 else { return }
                timer.invalidate()
                self.readerPinchTestTimer = nil
                controller.pinchForTesting(.ended)

                let finalAnchor = controller.zoomAnchorForTesting()
                let anchorError = abs(finalAnchor.unitX - initialAnchor.unitX)
                    + abs(finalAnchor.unitY - initialAnchor.unitY)
                guard controller.nativeMagnificationForTesting == 1,
                      controller.zoomForTesting > initialZoom,
                      controller.renderGenerationForTesting == initialGeneration + 1,
                      controller.hasVisiblePageImageForTesting,
                      finalAnchor.pageIndex == initialAnchor.pageIndex,
                      anchorError < 0.03 else {
                    FileHandle.standardError.write(Data("Pinch commit failed: zoom \(controller.zoomForTesting), generation \(controller.renderGenerationForTesting), anchor error \(anchorError).\n".utf8))
                    exit(EXIT_FAILURE)
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    guard controller.renderGenerationForTesting == initialGeneration + 1,
                          controller.hasVisiblePageImageForTesting else {
                        FileHandle.standardError.write(Data("Pinch commit caused extra renders or lost the final image.\n".utf8))
                        exit(EXIT_FAILURE)
                    }

                    let zoomedInGeneration = controller.renderGenerationForTesting
                    controller.pinchForTesting(.began)
                    controller.pinchForTesting(.changed, delta: -0.375)
                    guard controller.renderGenerationForTesting == zoomedInGeneration,
                          controller.hasVisiblePageImageForTesting else {
                        FileHandle.standardError.write(Data("Zoom-out preview triggered a render or cleared images.\n".utf8))
                        exit(EXIT_FAILURE)
                    }
                    controller.pinchForTesting(.ended)
                    guard abs(controller.zoomForTesting - initialZoom) < 0.00001,
                          controller.renderGenerationForTesting == zoomedInGeneration + 1,
                          controller.nativeMagnificationForTesting == 1 else {
                        FileHandle.standardError.write(Data("Zoom-out commit did not restore the initial zoom with one render.\n".utf8))
                        exit(EXIT_FAILURE)
                    }

                    let zoomedOutGeneration = controller.renderGenerationForTesting
                    controller.pinchForTesting(.began)
                    controller.pinchForTesting(.changed, delta: 0.02)
                    controller.pinchForTesting(.ended)
                    let precise = initialZoom * 1.02
                    guard abs(controller.zoomForTesting - precise) < 0.00001,
                          controller.renderGenerationForTesting == zoomedOutGeneration else {
                        FileHandle.standardError.write(Data("A sub-quantization pinch unexpectedly triggered a render.\n".utf8))
                        exit(EXIT_FAILURE)
                    }

                    controller.pinchForTesting(.began)
                    guard abs(controller.zoomForTesting - precise) < 0.00001 else { exit(EXIT_FAILURE) }
                    controller.pinchForTesting(.changed, delta: 0.003)
                    controller.pinchForTesting(.cancelled)
                    guard abs(controller.zoomForTesting - precise * 1.003) < 0.00001,
                          controller.nativeMagnificationForTesting == 1 else { exit(EXIT_FAILURE) }
                    print("Reader pinch stress test passed: 60 preview frames without rendering, one commit, anchor error \(String(format: "%.4f", anchorError)); zoom-out and sub-quantization cases passed.")
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func startReaderSearchStressTest() {
        guard let controller = windowControllers.last,
              let query = ProcessInfo.processInfo.environment["COVE_SEARCH_TEST_QUERY"],
              !query.isEmpty else {
            FileHandle.standardError.write(Data("Reader search stress test requires a document and COVE_SEARCH_TEST_QUERY.\n".utf8))
            exit(EXIT_FAILURE)
        }
        controller.performSearchForTesting(query)
        let start = Date()
        readerSearchTestTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) {
            [weak self, weak controller] timer in
            guard let self, let controller else {
                timer.invalidate()
                exit(EXIT_FAILURE)
            }
            if Date().timeIntervalSince(start) > 20 {
                timer.invalidate()
                FileHandle.standardError.write(Data("Reader search stress test timed out.\n".utf8))
                exit(EXIT_FAILURE)
            }
            guard controller.isSearchFinishedForTesting else { return }
            timer.invalidate()
            self.readerSearchTestTimer = nil
            let count = controller.searchResultCountForTesting
            guard count > 0 else {
                FileHandle.standardError.write(Data("Reader search stress test found no results.\n".utf8))
                exit(EXIT_FAILURE)
            }

            controller.findNext(nil)
            controller.rotateRight(nil)
            controller.zoomIn(nil)
            controller.window?.setFrame(
                NSRect(x: 120, y: 120, width: 900, height: 680),
                display: true,
                animate: true
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let page = (controller.selectedSearchPageForTesting ?? -1) + 1
                print("Reader search stress test passed: \(count) result(s), selected page \(page), navigation/rotation/zoom completed.")
                NSApp.terminate(nil)
            }
        }
    }

    private func startReaderStressTest(scrolling: Bool) {
        guard let controller = windowControllers.last, let window = controller.window else {
            FileHandle.standardError.write(Data("Reader stress test requires an open document.\n".utf8))
            exit(EXIT_FAILURE)
        }

        let origin = window.frame.origin
        var iteration = 0
        var peakPages = 0
        let iterationLimit = scrolling ? 140 : 120
        readerStressTestTimer = Timer.scheduledTimer(withTimeInterval: scrolling ? 0.1 : 0.05, repeats: true) {
            [weak self, weak controller, weak window] timer in
            guard let self, let controller, let window else {
                timer.invalidate()
                exit(EXIT_FAILURE)
            }
            if scrolling {
                let pages = controller.mountedPagesForTesting
                guard pages.valid else {
                    FileHandle.standardError.write(Data("Unexpected page views at step \(iteration).\n".utf8))
                    exit(EXIT_FAILURE)
                }
                peakPages = max(peakPages, pages.count)
            }
            iteration += 1
            if iteration > iterationLimit {
                timer.invalidate()
                self.readerStressTestTimer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if scrolling { print("Peak mounted pages: \(peakPages)") }
                    let mode = scrolling ? "scrolling" : "window resizes"
                    print("Reader stress test passed: \(iterationLimit) \(mode) with rendering.")
                    NSApp.terminate(nil)
                }
                return
            }

            if scrolling {
                controller.scrollToRelativePage(8)
            } else {
                let width = 640 + CGFloat((iteration * 37) % 560)
                let height = 480 + CGFloat((iteration * 53) % 440)
                window.setFrame(
                    NSRect(x: origin.x, y: origin.y, width: width, height: height),
                    display: true,
                    animate: true
                )
            }
            if iteration % 12 == 0 {
                controller.zoomIn(nil)
            } else if iteration % 12 == 6 {
                controller.zoomOut(nil)
            }
        }
    }

    private func sessionGroups() -> [CoveTabGroup] {
        var seen = Set<ObjectIdentifier>()
        var groups: [CoveTabGroup] = []
        let windows = windowControllers.compactMap { $0.window } + Array(opening.values)
        func path(for window: NSWindow) -> String? {
            (window.windowController as? CoveWindowController)?.documentURL.path ??
                opening.first(where: { $0.value === window })?.key.path
        }
        // orderedWindows can omit hidden tabs and minimized windows.
        for window in NSApp.orderedWindows + windows {
            guard path(for: window) != nil,
                  !seen.contains(ObjectIdentifier(window)) else { continue }
            let tabs = window.tabbedWindows ?? [window]
            let paths = tabs.compactMap { tab -> String? in
                guard let path = path(for: tab),
                      seen.insert(ObjectIdentifier(tab)).inserted else { return nil }
                return path
            }
            guard let first = paths.first else { continue }
            let selected = path(for: window.tabGroup?.selectedWindow ?? window)
            groups.append(CoveTabGroup(paths: paths, selected: selected ?? first))
        }
        return groups.reversed()
    }

    private func restoreSession() {
        guard preferences.restoreSession else { return }
        for group in history?.restoredGroups() ?? [] {
            var anchor: NSWindow?
            var selected: NSWindow?
            for path in group.paths {
                let url = URL(fileURLWithPath: path)
                guard let window = openReader(url: url, beside: anchor, restoring: true) else { continue }
                anchor = window
                if path == group.selected { selected = window }
            }
            (selected ?? anchor)?.makeKeyAndOrderFront(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for url in opening.keys { opener.cancel(url) }
        saveSession()
    }

    private func saveSession() {
        do {
            if preferences.restoreSession {
                try history?.saveSession(sessionGroups())
            }
        } catch {
            NSLog("Cove could not save session: %@", error.localizedDescription)
        }
        do {
            guard preferences.rememberPositions else { return }
            try history?.savePositions(windowControllers.map { ($0.documentURL, $0.persistentPosition) })
        } catch {
            NSLog("Cove could not save reading positions: %@", error.localizedDescription)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !usesTemporaryHistory
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        open(url: URL(fileURLWithPath: filename))
    }

    private var activeReaderWindow: NSWindow? {
        for window in [NSApp.keyWindow, NSApp.mainWindow].compactMap({ $0 }) {
            if window.windowController is CoveWindowController || opening.values.contains(where: { $0 === window }) {
                return window
            }
        }
        return windowControllers.last?.window ?? opening.values.first
    }

    private var activeReader: CoveWindowController? {
        activeReaderWindow?.windowController as? CoveWindowController
    }

    @discardableResult
    private func open(url: URL) -> Bool {
        openReader(url: url, beside: activeReaderWindow) != nil
    }

    @discardableResult
    private func openReader(url: URL, beside anchor: NSWindow?, restoring: Bool = false) -> NSWindow? {
        let url = url.standardizedFileURL
        if let existing = windowControllers.first(where: { $0.documentURL.path == url.path })?.window {
            existing.makeKeyAndOrderFront(nil)
            if !restoring && !isReaderTest { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
            return existing
        }
        if let window = opening[url] {
            window.makeKeyAndOrderFront(nil)
            return window
        }
        if url.pathExtension.lowercased() == "epub" && !usesTemporaryHistory &&
            !CommandLine.arguments.contains("--reader-benchmark") {
            let window = CoveWindowController.makeWindow(for: url)
            opening[url] = window
            window.delegate = self
            window.title = url.lastPathComponent
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.startAnimation(nil)
            let label = NSTextField(labelWithString: "Opening EPUB…")
            let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelOpen(_:)))
            cancel.keyEquivalent = "\u{1b}"
            let stack = NSStackView(views: [spinner, label, cancel])
            stack.orientation = .vertical
            stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            let content = NSView()
            window.contentView = content
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
            show(window, beside: anchor)
            opener.open(url) { [weak self, weak window] result in
                guard let self, let window, self.opening[url] === window else { return }
                self.opening[url] = nil
                defer { self.finishOpeningIfIdle() }
                switch result {
                case .success(let pagination):
                    self.install(pagination, url: url, window: window, restoring: restoring).start()
                case .failure(let error):
                    window.delegate = nil
                    if self.opening.isEmpty && self.windowControllers.isEmpty { self.showWelcomeWindow() }
                    window.close()
                    self.reportOpenError(error, url: url, restoring: restoring)
                }
            }
            return window
        }
        do {
            let pagination = try CovePagination(url: url)
            let window = CoveWindowController.makeWindow(for: url)
            let controller = install(pagination, url: url, window: window, restoring: restoring)
            show(window, beside: anchor)
            controller.start()
            return window
        } catch {
            reportOpenError(error, url: url, restoring: restoring)
            return nil
        }
    }

    @objc private func cancelOpen(_ sender: NSButton) {
        guard let window = sender.window, opening.values.contains(where: { $0 === window }) else { return }
        if opening.count == 1 && windowControllers.isEmpty { showWelcomeWindow() }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? CoveWindow,
              let url = opening.first(where: { $0.value === window })?.key else { return }
        opening[url] = nil
        opener.cancel(url)
        finishOpeningIfIdle()
    }

    private func finishOpeningIfIdle() {
        guard opening.isEmpty, let action = afterOpening else { return }
        afterOpening = nil
        action()
    }

    private func show(_ window: CoveWindow, beside anchor: NSWindow?) {
        anchor?.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        welcomeWindow?.close()
        welcomeWindow = nil
    }

    private func install(_ pagination: CovePagination, url: URL, window: CoveWindow,
                         restoring: Bool) -> CoveWindowController {
        let controller = CoveWindowController(documentURL: url, history: history, window: window, pagination: pagination)
        controller.applyPreferences(preferences)
        controller.onNewTab = { [weak self] in self?.openPanel(nil) }
        controller.onOpenFile = { [weak self, weak window] url in
            self?.openReader(url: url, beside: window)
        }
        controller.onClose = { [weak self] closed in
            self?.windowControllers.removeAll { $0 === closed }
        }
        windowControllers.append(controller)
        if !restoring && !isReaderTest { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        return controller
    }

    private func reportOpenError(_ error: Error, url: URL, restoring: Bool) {
        if isReaderTest {
            fputs("Reader test open failed: \(error.localizedDescription)\n", stderr)
        } else if restoring {
            NSLog("Cove skipped an unavailable tab: %@", error.localizedDescription)
        } else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Cove could not open \(url.lastPathComponent)"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func showWelcomeWindow() {
        guard welcomeWindow == nil else {
            welcomeWindow?.makeKeyAndOrderFront(nil)
            return
        }

        let window = CoveWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Cove"
        window.center()

        let dropView = CoveDropView(frame: window.contentView?.bounds ?? .zero)
        dropView.openFile = { [weak self] url in
            self?.open(url: url)
        }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "Cove")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let hint = NSTextField(labelWithString: "Drop a document here or press ⌘O")
        hint.textColor = .secondaryLabelColor
        let button = NSButton(title: "Open Document…", target: self, action: #selector(openPanel(_:)))
        button.bezelStyle = .rounded
        let stack = NSStackView(views: [icon, title, hint, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(18, after: hint)
        stack.translatesAutoresizingMaskIntoConstraints = false
        dropView.addSubview(stack)
        window.contentMinSize = NSSize(width: 320, height: 270)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 112),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            stack.centerXAnchor.constraint(equalTo: dropView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: dropView.centerYAnchor)
        ])

        window.contentView = dropView
        window.makeKeyAndOrderFront(nil)
        welcomeWindow = window
    }

    @objc private func openPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "Open Document"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let extensions = [
            "pdf", "djvu", "djv", "xps", "oxps", "cbz", "epub", "fb2",
            "jpg", "jpeg", "png", "tiff", "tif", "gif", "bmp", "webp"
        ]
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        var anchor = activeReaderWindow
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let window = openReader(url: url, beside: anchor) { anchor = window }
        }
    }

    private func applyPreferences(_ value: CovePreferences) {
        if preferences != value && !isReaderTest { value.save(to: .standard) }
        preferences = value
        NSApp.appearance = value.appearance.native
        nightItem.state = value.nightReading ? .on : .off
        statusItem.state = value.showStatusBar ? .on : .off
        settingsWindow?.display(value)
        for reader in windowControllers { reader.applyPreferences(value) }
    }

    @objc private func toggleNight(_ sender: Any?) {
        var next = preferences
        next.nightReading.toggle()
        applyPreferences(next)
    }

    @objc private func toggleStatus(_ sender: Any?) {
        var next = preferences
        next.showStatusBar.toggle()
        applyPreferences(next)
    }

    @objc private func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            settingsWindow = CoveSettingsWindow(preferences: preferences) { [weak self] value in
                self?.applyPreferences(value)
            }
        }
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func zoomIn(_ sender: Any?) { activeReader?.zoomIn(sender) }
    @objc private func zoomOut(_ sender: Any?) { activeReader?.zoomOut(sender) }
    @objc private func actualSize(_ sender: Any?) { activeReader?.actualSize(sender) }
    @objc private func fitWidth(_ sender: Any?) { activeReader?.fitWidth(sender) }
    @objc private func fitPage(_ sender: Any?) { activeReader?.fitPage(sender) }
    @objc private func rotateLeft(_ sender: Any?) { activeReader?.rotateLeft(sender) }
    @objc private func rotateRight(_ sender: Any?) { activeReader?.rotateRight(sender) }
    @objc private func toggleThumbnails(_ sender: Any?) { activeReader?.toggleThumbnails() }
    @objc private func toggleOutline(_ sender: Any?) { activeReader?.toggleOutline(sender) }
    @objc private func showSearch(_ sender: Any?) { activeReader?.showSearch(sender) }
    @objc private func findNext(_ sender: Any?) { activeReader?.findNext(sender) }
    @objc private func findPrevious(_ sender: Any?) { activeReader?.findPrevious(sender) }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "Cove")
        appMenu.addItem(withTitle: "About Cove", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        addViewItem(to: appMenu, title: "Settings…", action: #selector(showSettings(_:)), key: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Cove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let openItem = fileMenu.addItem(withTitle: "Open…", action: #selector(openPanel(_:)), keyEquivalent: "o")
        openItem.target = self
        recentMenu.delegate = self
        fileMenu.addItem(withTitle: recentMenu.title, action: nil, keyEquivalent: "").submenu = recentMenu
        addViewItem(to: fileMenu, title: "New Tab…", action: #selector(openPanel(_:)), key: "t")
        fileMenu.addItem(withTitle: "Close Tab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Print…", action: #selector(CoveWindowController.printReader(_:)),
                         keyEquivalent: "p")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        let copyItem = editMenu.addItem(withTitle: "Copy", action: #selector(CovePageLayerView.copy(_:)), keyEquivalent: "c")
        copyItem.target = nil
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let selectAllItem = editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        selectAllItem.target = nil
        editMenu.addItem(.separator())
        addViewItem(to: editMenu, title: "Find…", action: #selector(showSearch(_:)), key: "f")
        addViewItem(to: editMenu, title: "Find Next", action: #selector(findNext(_:)), key: "g")
        addViewItem(to: editMenu, title: "Find Previous", action: #selector(findPrevious(_:)), key: "g", modifiers: [.command, .shift])
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        addViewItem(to: viewMenu, title: "Zoom In", action: #selector(zoomIn(_:)), key: "=")
        addViewItem(to: viewMenu, title: "Zoom Out", action: #selector(zoomOut(_:)), key: "-")
        addViewItem(to: viewMenu, title: "Actual Size", action: #selector(actualSize(_:)), key: "0")
        addViewItem(to: viewMenu, title: "Fit Width", action: #selector(fitWidth(_:)), key: "9")
        addViewItem(to: viewMenu, title: "Fit Page", action: #selector(fitPage(_:)), key: "8")
        viewMenu.addItem(.separator())
        let pageSizes = NSMenu(title: "EPUB Page Size")
        for rule in CoveEPUBPageSize.presets {
            if rule == .a4 { pageSizes.addItem(.separator()) }
            let item = pageSizes.addItem(withTitle: rule.title,
                                         action: #selector(CoveWindowController.changeEPUBPageSize(_:)),
                                         keyEquivalent: "")
            item.representedObject = rule
        }
        pageSizes.addItem(withTitle: "Custom…", action: #selector(CoveWindowController.customEPUBPageSize(_:)),
                          keyEquivalent: "")
        viewMenu.addItem(withTitle: pageSizes.title, action: nil, keyEquivalent: "").submenu = pageSizes
        for (title, styles) in CoveEPUBStyle.menus {
            let menu = NSMenu(title: title)
            for style in styles {
                let item = menu.addItem(withTitle: style.title, action: #selector(CoveWindowController.changeEPUBStyle(_:)),
                                        keyEquivalent: "")
                item.representedObject = style
            }
            viewMenu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        }
        viewMenu.addItem(withTitle: "Reset EPUB Typography",
                         action: #selector(CoveWindowController.resetEPUBTypography(_:)), keyEquivalent: "")
        viewMenu.addItem(.separator())
        addViewItem(to: viewMenu, title: "Page Thumbnails", action: #selector(toggleThumbnails(_:)), key: "t", modifiers: [.command, .shift])
        addViewItem(to: viewMenu, title: "Table of Contents", action: #selector(toggleOutline(_:)), key: "d", modifiers: [.command, .shift])
        viewMenu.addItem(.separator())
        addViewItem(to: viewMenu, title: "Rotate Left", action: #selector(rotateLeft(_:)), key: "\u{f702}", modifiers: [.command, .shift])
        addViewItem(to: viewMenu, title: "Rotate Right", action: #selector(rotateRight(_:)), key: "\u{f703}", modifiers: [.command, .shift])
        viewMenu.addItem(.separator())
        for (index, mode) in CovePageLayout.allCases.enumerated() {
            let item = viewMenu.addItem(withTitle: mode.title, action: #selector(CoveWindowController.changeLayout(_:)),
                                        keyEquivalent: String(index + 1))
            item.representedObject = mode.rawValue
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Start Auto Scroll", action: #selector(CoveWindowController.toggleAutoScroll(_:)),
                         keyEquivalent: "a").keyEquivalentModifierMask = [.command, .shift]
        let speedMenu = NSMenu(title: "Auto Scroll Speed")
        for speed in CoveAutoScroll.Speed.allCases {
            let item = speedMenu.addItem(withTitle: "\(speed.rawValue) pt/s",
                                         action: #selector(CoveWindowController.chooseScrollSpeed(_:)), keyEquivalent: "")
            item.tag = speed.rawValue
        }
        viewMenu.addItem(withTitle: speedMenu.title, action: nil, keyEquivalent: "").submenu = speedMenu
        viewMenu.addItem(.separator())
        let cropMenu = NSMenu(title: "Crop Margins")
        for crop in CovePageCrop.allCases {
            let item = cropMenu.addItem(withTitle: crop.title, action: #selector(CoveWindowController.changeCrop(_:)),
                                        keyEquivalent: "")
            item.tag = crop.rawValue
        }
        viewMenu.addItem(withTitle: cropMenu.title, action: nil, keyEquivalent: "").submenu = cropMenu
        viewMenu.addItem(.separator())
        nightItem.target = self
        nightItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(nightItem)
        statusItem.target = self
        statusItem.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(statusItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Presentation", action: #selector(CoveWindowController.presentSlides(_:)),
                         keyEquivalent: "p").keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(withTitle: "Back", action: #selector(CoveWindowController.goBack(_:)), keyEquivalent: "[")
        viewMenu.addItem(withTitle: "Forward", action: #selector(CoveWindowController.goForward(_:)), keyEquivalent: "]")
        viewMenu.addItem(withTitle: "Go to Page…", action: #selector(CoveWindowController.goToPage(_:)),
                         keyEquivalent: "l")
        viewMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                         keyEquivalent: "f").keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = viewMenu

        bookmarkMenu.delegate = self
        addViewItem(to: bookmarkMenu, title: "Add Bookmark", action: #selector(toggleBookmark(_:)), key: "d")
        mainMenu.addItem(withTitle: bookmarkMenu.title, action: nil, keyEquivalent: "").submenu = bookmarkMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowItem.submenu = windowMenu
        windowMenu.addItem(withTitle: "Show Previous Tab", action: #selector(NSWindow.selectPreviousTab(_:)),
                           keyEquivalent: "[").keyEquivalentModifierMask = [.command, .shift]
        windowMenu.addItem(withTitle: "Show Next Tab", action: #selector(NSWindow.selectNextTab(_:)),
                           keyEquivalent: "]").keyEquivalentModifierMask = [.command, .shift]
        windowMenu.addItem(withTitle: "Move Tab to New Window", action: #selector(NSWindow.moveTabToNewWindow(_:)),
                           keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = mainMenu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu {
            menu.removeAllItems()
            let urls = isReaderTest ? [] : NSDocumentController.shared.recentDocumentURLs
            let names = Dictionary(grouping: urls, by: \.lastPathComponent)
            for url in urls {
                let name = url.lastPathComponent
                let title = names[name]?.count == 1 ? name : "\(name) — \(url.deletingLastPathComponent().path)"
                let item = menu.addItem(withTitle: title, action: #selector(openRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                item.toolTip = url.path
            }
            if urls.isEmpty {
                menu.addItem(withTitle: "No Recent Documents", action: nil, keyEquivalent: "")
            } else {
                menu.addItem(.separator())
                addViewItem(to: menu, title: "Clear Menu", action: #selector(clearRecent(_:)), key: "")
            }
            return
        }
        guard menu === bookmarkMenu, let toggle = menu.items.first else { return }
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        toggle.title = "Add Bookmark"
        guard let reader = activeReader else { return }
        guard let marks = reader.bookmarks else {
            menu.addItem(withTitle: "Bookmarks Unavailable", action: nil, keyEquivalent: "")
            return
        }
        let page = reader.readingPosition.page
        if let current = marks[page] {
            toggle.title = current.count == 1 ? "Remove Bookmark" : "Remove Bookmark…"
            addViewItem(to: menu, title: "Rename Bookmark…", action: #selector(renameBookmark(_:)), key: "")
        }
        if !marks.isEmpty { menu.addItem(.separator()) }
        for index in marks.keys.sorted() {
            guard let group = marks[index] else { continue }
            for (offset, mark) in group.enumerated() {
                let item = menu.addItem(withTitle: bookmarkTitle(group, at: offset),
                                        action: #selector(jumpToBookmark(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = BookmarkTarget(url: reader.documentURL, saved: mark.saved)
                item.state = page == index ? .on : .off
            }
        }
    }

    private struct BookmarkTarget {
        let url: URL
        let saved: CoveBookmark
    }

    private func bookmarkTitle(_ group: [CoveBookmarkLocation], at index: Int) -> String {
        let title = group[index].title
        return group.count == 1 ? title : "\(title) (\(index + 1)/\(group.count))"
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        open(url: url)
    }

    @objc private func clearRecent(_ sender: Any?) {
        if !isReaderTest { NSDocumentController.shared.clearRecentDocuments(sender) }
    }

    @objc private func toggleBookmark(_ sender: Any?) {
        guard let reader = activeReader, let history, let marks = reader.bookmarks else { return }
        reader.stopAutoScroll()
        if let group = marks[reader.readingPosition.page] {
            chooseBookmark(group, in: reader, action: "Remove") { mark in
                self.applyBookmarkEdit(.remove, to: mark.saved, in: reader)
            }
            return
        }
        do {
            try history.addBookmark(reader.persistentPosition, for: reader.documentURL,
                                    pageCount: reader.coreDocument.pageCount, upgrade: reader.upgradeLegacyBookmark)
            reader.reloadBookmarks()
        } catch { NSApp.presentError(error) }
    }

    private func chooseBookmark(_ group: [CoveBookmarkLocation], in reader: CoveWindowController,
                                action: String, completion: @escaping (CoveBookmarkLocation) -> Void) {
        guard let first = group.first, let window = reader.window else { return }
        guard group.count > 1 else { completion(first); return }
        let alert = NSAlert()
        alert.messageText = "\(action) Bookmark"
        alert.informativeText = "Several bookmarks are on this page. Choose one to \(action.lowercased())."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        picker.addItems(withTitles: group.indices.map { bookmarkTitle(group, at: $0) })
        alert.accessoryView = picker
        alert.addButton(withTitle: action == "Remove" ? "Remove" : "Continue")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { result in
            guard result == .alertFirstButtonReturn, group.indices.contains(picker.indexOfSelectedItem) else { return }
            completion(group[picker.indexOfSelectedItem])
        }
    }

    private func applyBookmarkEdit(_ edit: CoveReadingHistory.BookmarkEdit, to saved: CoveBookmark,
                                   in reader: CoveWindowController) {
        do {
            try history?.editBookmark(saved, for: reader.documentURL, change: edit, upgrade: reader.upgradeLegacyBookmark)
        } catch { NSApp.presentError(error) }
        reader.reloadBookmarks()
    }

    @objc private func jumpToBookmark(_ sender: NSMenuItem) {
        guard let reader = activeReader, let target = sender.representedObject as? BookmarkTarget,
              target.url == reader.documentURL,
              let mark = reader.bookmarks?.values.joined().first(where: { $0.saved == target.saved }) else { return }
        reader.jumpToBookmark(mark.position)
    }

    @objc private func renameBookmark(_ sender: Any?) {
        guard let reader = activeReader, let window = reader.window,
              let group = reader.bookmarks?[reader.readingPosition.page] else { return }
        reader.stopAutoScroll()
        chooseBookmark(group, in: reader, action: "Rename") { mark in
            let alert = NSAlert()
            alert.messageText = "Rename Bookmark"
            let field = NSTextField(string: mark.saved.name)
            field.placeholderString = "Page \(mark.position.page + 1)"
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { result in
                guard result == .alertFirstButtonReturn else { return }
                self.applyBookmarkEdit(.rename(field.stringValue), to: mark.saved, in: reader)
            }
            field.selectText(nil)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleBookmark(_:)) || item.action == #selector(renameBookmark(_:))
            || item.action == #selector(jumpToBookmark(_:)) {
            return history != nil && activeReader?.bookmarks != nil && activeReader?.window?.isKeyWindow == true
        }
        if item.action == #selector(toggleThumbnails(_:)) || item.action == #selector(toggleOutline(_:)) {
            let reader = activeReader
            let shown = item.action == #selector(toggleThumbnails(_:)) ? reader?.thumbnailsVisible : reader?.outlineVisible
            item.state = shown == true ? .on : .off
            return reader != nil
        }
        if item.action == #selector(showSearch(_:)) || item.action == #selector(findNext(_:))
            || item.action == #selector(findPrevious(_:)) {
            return activeReader?.coreDocument.supportsTextSelection == true
        }
        return true
    }

    private func addViewItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags = [.command]
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }
}
