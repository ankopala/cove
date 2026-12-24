import AppKit

// A separate full-screen surface leaves the tab group and reader UI intact.
final class CovePresentationView: NSView {
    var rtl = false
    var move: ((Int) -> Void)?
    var finish: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }

    func present(on screen: NSScreen) -> Bool {
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        guard enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false]) else {
            return false
        }
        window?.makeFirstResponder(self)
        return true
    }

    func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }

    override func keyDown(with event: NSEvent) {
        switch CoveKeyHandler.presentationKey(code: event.keyCode,
                                               characters: event.charactersIgnoringModifiers,
                                               flags: event.modifierFlags, rtl: rtl) {
        case .exit: finish?()
        case .next: move?(1)
        case .previous: move?(-1)
        case nil: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { finish?() }
    override func mouseDown(with event: NSEvent) { move?(1) }
    override func rightMouseDown(with event: NSEvent) { move?(-1) }
}
