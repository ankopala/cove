import AppKit

@main
enum KeyboardTests {
    static func main() {
        func action(_ key: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16 = 0,
                    reading: Bool = true, tabs: Bool = false, search: Bool = false,
                    full: Bool = false, scrolling: Bool = false, rtl: Bool? = nil) -> CoveKeyHandler.Action? {
            CoveKeyHandler.action(keyCode: code, characters: key, flags: flags,
                                  reading: reading, hasTabs: tabs,
                                  searchVisible: search, fullScreen: full, scrolling: scrolling, epubRTL: rtl)
        }

        for key in ["a", "[", "]", "j", "k", "n", "p", "g", "G", " "] {
            precondition(action(key, reading: false) == nil)
            for flags: NSEvent.ModifierFlags in [.control, .option, .command, [.command, .shift]] {
                precondition(action(key, flags) == nil)
            }
        }
        precondition(action("", code: 123) == nil && action("", code: 124) == nil)
        for rtl in [false, true] {
            let forward: UInt16 = rtl ? 123 : 124
            let back: UInt16 = rtl ? 124 : 123
            precondition(action("", .function, code: forward, rtl: rtl) == .page(1))
            precondition(action("", .function, code: back, rtl: rtl) == .page(-1))
            precondition(action("", code: forward, reading: false, rtl: rtl) == nil)
            precondition(action("", [.command, .shift], code: back, rtl: rtl) == nil)
            precondition(action("n", rtl: rtl) == .page(1) && action("p", rtl: rtl) == .page(-1))
            precondition(action("", code: 121, rtl: rtl) == .page(1))
            precondition(CoveKeyHandler.presentationKey(code: forward, characters: "", flags: [], rtl: rtl) == .next)
            precondition(CoveKeyHandler.presentationKey(code: back, characters: "", flags: [], rtl: rtl) == .previous)
        }
        precondition(action("a") == .toggleScroll)
        precondition(action(" ", scrolling: true) == .stopScroll)
        precondition(action("", code: 53, search: true, full: true, scrolling: true) == .stopScroll)
        precondition(action("[", scrolling: true) == .adjustScroll(-1))
        precondition(action("]", scrolling: true) == .adjustScroll(1))
        precondition(action("[") == nil && action("]") == nil)
        precondition(action("]", reading: false, scrolling: true) == nil)
        precondition(action(" ") == .screen(1))
        precondition(action(" ", .shift) == .screen(-1))
        precondition(action("g") == .first && action("G", .shift) == .last)
        precondition(action("", [.function, .numericPad], code: 121) == .page(1))
        precondition(action("", .function, code: 116) == .page(-1))
        precondition(action("", .function, code: 125, reading: false) == nil)
        precondition(action("", .control, code: 48) == nil)
        precondition(action("", .control, code: 48, reading: false, tabs: true) == .nextTab)
        precondition(action("", [.control, .shift], code: 48, tabs: true) == .previousTab)
        precondition(action("+", [.command, .shift]) == .zoomIn)
        precondition(action("", .function, code: 103) == .fullScreen)
        precondition(action("", code: 53, search: true, full: true) == .closeSearch)
        precondition(action("", code: 53, full: true) == .fullScreen)
        precondition(action("", code: 53, reading: false, search: true) == nil)
        precondition(action("", code: 53) == nil)

        precondition(CoveKeyHandler.pageIndex(" 1 ", count: 25) == 0)
        precondition(CoveKeyHandler.pageIndex("25", count: 25) == 24)
        for input in ["", "0", "-1", "26", "1.5", "4a", String(repeating: "9", count: 40)] {
            precondition(CoveKeyHandler.pageIndex(input, count: 25) == nil)
        }
        precondition(CoveKeyHandler.presentationKey(code: 53, characters: "", flags: []) == .exit)
        precondition(CoveKeyHandler.presentationKey(code: 124, characters: "", flags: .function) == .next)
        precondition(CoveKeyHandler.presentationKey(code: 49, characters: " ", flags: .shift) == .previous)
        precondition(CoveKeyHandler.presentationKey(code: 0, characters: "p", flags: .command) == nil)
        print("Keyboard routing and page number tests passed.")
    }
}
