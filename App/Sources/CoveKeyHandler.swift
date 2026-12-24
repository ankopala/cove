import AppKit

enum CoveKeyHandler {
    enum SlideAction { case next, previous, exit }

    static func presentationKey(code: UInt16, characters: String?,
                                flags: NSEvent.ModifierFlags, rtl: Bool = false) -> SlideAction? {
        guard flags.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch code {
        case 53: return .exit
        case 123: return rtl ? .next : .previous
        case 124: return rtl ? .previous : .next
        case 121, 125: return .next
        case 116, 126: return .previous
        default: break
        }
        switch characters {
        case " ": return flags.contains(.shift) ? .previous : .next
        case "n": return .next
        case "p": return .previous
        default: return nil
        }
    }

    enum Action: Equatable {
        case toggleScroll, stopScroll, adjustScroll(Int)
        case screen(Int), small(Int), page(Int), first, last
        case previousTab, nextTab, zoomIn, fullScreen, closeSearch
    }

    // Menu equivalents remain on the AppKit responder chain. Only handle
    // aliases and reading keys for which AppKit has different defaults.
    static func action(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags,
                       reading: Bool, hasTabs: Bool, searchVisible: Bool,
                       fullScreen: Bool, scrolling: Bool = false, epubRTL: Bool? = nil) -> Action? {
        let modifiers = flags.intersection([.command, .control, .option, .shift])
        if keyCode == 48, hasTabs {
            if modifiers == .control { return .nextTab }
            if modifiers == [.control, .shift] { return .previousTab }
        }
        if (modifiers == .command || modifiers == [.command, .shift]), characters == "+" {
            return .zoomIn
        }
        if keyCode == 103, modifiers.isEmpty { return .fullScreen } // F11
        guard reading else { return nil }
        if modifiers == .shift {
            switch characters {
            case " ": return .screen(-1)
            case "G", "g": return .last
            default: return nil
            }
        }
        guard modifiers.isEmpty else { return nil }
        if characters == "a" { return .toggleScroll }
        if scrolling {
            if keyCode == 53 || characters == " " { return .stopScroll }
            if characters == "[" { return .adjustScroll(-1) }
            if characters == "]" { return .adjustScroll(1) }
        }
        switch keyCode {
        case 53: // Escape
            if searchVisible { return .closeSearch }
            return fullScreen ? .fullScreen : nil
        case 123: return epubRTL.map { .page($0 ? 1 : -1) }
        case 124: return epubRTL.map { .page($0 ? -1 : 1) }
        case 121: return .page(1)
        case 116: return .page(-1)
        case 125: return .small(1)
        case 126: return .small(-1)
        case 115: return .first
        case 119: return .last
        default: break
        }
        switch characters {
        case " ": return .screen(1)
        case "j": return .small(1)
        case "k": return .small(-1)
        case "n": return .page(1)
        case "p": return .page(-1)
        case "g": return .first
        default: return nil
        }
    }

    static func pageIndex(_ input: String, count: Int) -> Int? {
        guard let page = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              page > 0, page <= count else { return nil }
        return page - 1
    }
}
