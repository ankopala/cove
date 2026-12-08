import AppKit

enum CoveKeyHandler {
    static func handle(event: NSEvent, owner: CoveWindowController) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !modifiers.contains(.command),
              !modifiers.contains(.control),
              !modifiers.contains(.option) else {
            return false
        }

        switch event.charactersIgnoringModifiers {
        case " ":
            owner.scrollByScreen(modifiers.contains(.shift) ? -1 : 1)
        case "j":
            owner.scrollBySmall(1)
        case "k":
            owner.scrollBySmall(-1)
        case "n":
            owner.scrollToRelativePage(1)
        case "p":
            owner.scrollToRelativePage(-1)
        case "g":
            owner.scrollToPage(0)
        case "G":
            owner.scrollToPage(Int(owner.coreDocument.pageCount - 1))
        default:
            switch event.keyCode {
            case 121: // Page Down
                owner.scrollByScreen(1)
            case 116: // Page Up
                owner.scrollByScreen(-1)
            case 125: // Down
                owner.scrollBySmall(1)
            case 126: // Up
                owner.scrollBySmall(-1)
            case 115: // Home
                owner.scrollToPage(0)
            case 119: // End
                owner.scrollToPage(Int(owner.coreDocument.pageCount - 1))
            default:
                return false
            }
        }
        return true
    }
}
