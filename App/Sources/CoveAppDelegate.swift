import AppKit
import Darwin
import UniformTypeIdentifiers

final class CoveAppDelegate: NSObject, NSApplicationDelegate {
    private var windowControllers: [CoveWindowController] = []
    private var welcomeWindow: CoveWindow?
    private var readerStressTestTimer: Timer?
    private var readerSearchTestTimer: Timer?
    private var readerPinchTestTimer: Timer?
    private var readerNavigationTestTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        let paths = CommandLine.arguments.dropFirst().filter { argument in
            !argument.hasPrefix("-") && FileManager.default.fileExists(atPath: argument)
        }
        for path in paths {
            open(url: URL(fileURLWithPath: path))
        }
        if paths.isEmpty {
            showWelcomeWindow()
        }
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--reader-stress-test") {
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
            controller.beginPinchPreviewForTesting()

            self.readerPinchTestTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) {
                [weak self, weak controller] timer in
                guard let self, let controller else {
                    timer.invalidate()
                    exit(EXIT_FAILURE)
                }
                iteration += 1
                controller.updatePinchPreviewForTesting(1 + CGFloat(iteration) * 0.01)

                guard controller.zoomForTesting == initialZoom,
                      controller.renderGenerationForTesting == initialGeneration,
                      controller.hasVisiblePageImageForTesting else {
                    timer.invalidate()
                    FileHandle.standardError.write(Data("Pinch preview cleared images or triggered a render at iteration \(iteration).\n".utf8))
                    exit(EXIT_FAILURE)
                }

                guard iteration >= 60 else { return }
                timer.invalidate()
                self.readerPinchTestTimer = nil
                controller.endPinchPreviewForTesting()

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
                    controller.beginPinchPreviewForTesting()
                    controller.updatePinchPreviewForTesting(0.625)
                    guard controller.renderGenerationForTesting == zoomedInGeneration,
                          controller.hasVisiblePageImageForTesting else {
                        FileHandle.standardError.write(Data("Zoom-out preview triggered a render or cleared images.\n".utf8))
                        exit(EXIT_FAILURE)
                    }
                    controller.endPinchPreviewForTesting()
                    guard controller.zoomForTesting == initialZoom,
                          controller.renderGenerationForTesting == zoomedInGeneration + 1,
                          controller.nativeMagnificationForTesting == 1 else {
                        FileHandle.standardError.write(Data("Zoom-out commit did not restore the initial zoom with one render.\n".utf8))
                        exit(EXIT_FAILURE)
                    }

                    let zoomedOutGeneration = controller.renderGenerationForTesting
                    controller.beginPinchPreviewForTesting()
                    controller.updatePinchPreviewForTesting(1.02)
                    controller.endPinchPreviewForTesting()
                    guard controller.renderGenerationForTesting == zoomedOutGeneration else {
                        FileHandle.standardError.write(Data("A sub-quantization pinch unexpectedly triggered a render.\n".utf8))
                        exit(EXIT_FAILURE)
                    }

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
        let iterationLimit = scrolling ? 140 : 120
        readerStressTestTimer = Timer.scheduledTimer(withTimeInterval: scrolling ? 0.1 : 0.05, repeats: true) {
            [weak self, weak controller, weak window] timer in
            guard let self, let controller, let window else {
                timer.invalidate()
                exit(EXIT_FAILURE)
            }
            iteration += 1
            if iteration > iterationLimit {
                timer.invalidate()
                self.readerStressTestTimer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        open(url: URL(fileURLWithPath: filename))
    }

    private var activeReader: CoveWindowController? {
        (NSApp.keyWindow?.windowController as? CoveWindowController) ?? windowControllers.last
    }

    @discardableResult
    private func open(url: URL) -> Bool {
        do {
            let controller = try CoveWindowController(documentURL: url)
            controller.onOpenFile = { [weak self] url in
                self?.open(url: url)
            }
            controller.onClose = { [weak self] closed in
                self?.windowControllers.removeAll { $0 === closed }
            }
            windowControllers.append(controller)
            welcomeWindow?.close()
            welcomeWindow = nil
            controller.showWindow(nil)
            controller.start()
            return true
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Cove could not open \(url.lastPathComponent)"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return false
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
        let label = NSTextField(labelWithString: "Cove\nDrop a PDF here, or press ⌘O")
        label.alignment = .center
        label.font = .systemFont(ofSize: 22, weight: .medium)
        label.frame = NSRect(x: 40, y: 130, width: 480, height: 90)
        label.autoresizingMask = [.width]
        dropView.addSubview(label)

        let button = NSButton(title: "Open Document…", target: self, action: #selector(openPanel(_:)))
        button.bezelStyle = .rounded
        button.frame = NSRect(x: 210, y: 70, width: 140, height: 32)
        button.autoresizingMask = [.minXMargin, .maxXMargin]
        dropView.addSubview(button)

        window.contentView = dropView
        window.makeKeyAndOrderFront(nil)
        welcomeWindow = window
    }

    @objc private func openPanel(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = "Open Document"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let extensions = [
            "pdf", "xps", "oxps",
            "jpg", "jpeg", "png", "tiff", "tif", "gif", "bmp", "webp"
        ]
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    @objc private func zoomIn(_ sender: Any?) { activeReader?.zoomIn(sender) }
    @objc private func zoomOut(_ sender: Any?) { activeReader?.zoomOut(sender) }
    @objc private func actualSize(_ sender: Any?) { activeReader?.actualSize(sender) }
    @objc private func fitWidth(_ sender: Any?) { activeReader?.fitWidth(sender) }
    @objc private func fitPage(_ sender: Any?) { activeReader?.fitPage(sender) }
    @objc private func rotateLeft(_ sender: Any?) { activeReader?.rotateLeft(sender) }
    @objc private func rotateRight(_ sender: Any?) { activeReader?.rotateRight(sender) }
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
        appMenu.addItem(withTitle: "Quit Cove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        let openItem = fileMenu.addItem(withTitle: "Open…", action: #selector(openPanel(_:)), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        let copyItem = editMenu.addItem(withTitle: "Copy", action: #selector(CovePageLayerView.copy(_:)), keyEquivalent: "c")
        copyItem.target = nil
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
        addViewItem(to: viewMenu, title: "Table of Contents", action: #selector(toggleOutline(_:)), key: "d", modifiers: [.command, .shift])
        viewMenu.addItem(.separator())
        addViewItem(to: viewMenu, title: "Rotate Left", action: #selector(rotateLeft(_:)), key: "\u{f702}", modifiers: [.command, .shift])
        addViewItem(to: viewMenu, title: "Rotate Right", action: #selector(rotateRight(_:)), key: "\u{f703}", modifiers: [.command, .shift])
        viewItem.submenu = viewMenu

        NSApp.mainMenu = mainMenu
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
