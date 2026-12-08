import AppKit
import Darwin
import UniformTypeIdentifiers

final class CoveAppDelegate: NSObject, NSApplicationDelegate {
    private var windowControllers: [CoveWindowController] = []
    private var welcomeWindow: CoveWindow?
    private var readerStressTestTimer: Timer?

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
            startReaderStressTest()
        }
    }

    private func startReaderStressTest() {
        guard let controller = windowControllers.last, let window = controller.window else {
            FileHandle.standardError.write(Data("Reader stress test requires an open document.\n".utf8))
            exit(EXIT_FAILURE)
        }

        let origin = window.frame.origin
        var iteration = 0
        readerStressTestTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) {
            [weak self, weak controller, weak window] timer in
            guard let self, let controller, let window else {
                timer.invalidate()
                exit(EXIT_FAILURE)
            }
            iteration += 1
            if iteration > 120 {
                timer.invalidate()
                self.readerStressTestTimer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    print("Reader stress test passed: 120 animated window resizes with rendering.")
                    NSApp.terminate(nil)
                }
                return
            }

            let width = 640 + CGFloat((iteration * 37) % 560)
            let height = 480 + CGFloat((iteration * 53) % 440)
            window.setFrame(
                NSRect(x: origin.x, y: origin.y, width: width, height: height),
                display: true,
                animate: true
            )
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

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        addViewItem(to: viewMenu, title: "Zoom In", action: #selector(zoomIn(_:)), key: "=")
        addViewItem(to: viewMenu, title: "Zoom Out", action: #selector(zoomOut(_:)), key: "-")
        addViewItem(to: viewMenu, title: "Actual Size", action: #selector(actualSize(_:)), key: "0")
        addViewItem(to: viewMenu, title: "Fit Width", action: #selector(fitWidth(_:)), key: "9")
        addViewItem(to: viewMenu, title: "Fit Page", action: #selector(fitPage(_:)), key: "8")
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
