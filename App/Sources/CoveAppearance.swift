import AppKit
import CoreImage

extension CovePreferences.Appearance {
    var native: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

enum CoveNightMode {
    // Reverse luminance but retain part of each channel's difference from
    // luminance, so a red annotation stays red. Leave alpha unchanged.
    static func filter() -> CIFilter? {
        let filter = CIFilter(name: "CIColorMatrix")
        let r: CGFloat = -1.25 * 0.2126
        let g: CGFloat = -1.25 * 0.7152
        let b: CGFloat = -1.25 * 0.0722
        filter?.setValue(CIVector(x: r + 0.45, y: g, z: b, w: 0), forKey: "inputRVector")
        filter?.setValue(CIVector(x: r, y: g + 0.45, z: b, w: 0), forKey: "inputGVector")
        filter?.setValue(CIVector(x: r, y: g, z: b + 0.45, w: 0), forKey: "inputBVector")
        filter?.setValue(CIVector(x: 0.82, y: 0.82, z: 0.82, w: 0), forKey: "inputBiasVector")
        return filter
    }
}

final class CoveStatusBar: NSView {
    private let mode = NSTextField(labelWithString: "")
    private let pages = NSTextField(labelWithString: "")
    private let zoom = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        for label in [mode, pages, zoom] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        pages.textColor = .labelColor
        mode.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            mode.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            mode.trailingAnchor.constraint(lessThanOrEqualTo: pages.leadingAnchor, constant: -6),
            pages.centerXAnchor.constraint(equalTo: centerXAnchor),
            pages.trailingAnchor.constraint(lessThanOrEqualTo: zoom.leadingAnchor, constant: -6),
            zoom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(layout: CovePageLayout, page: String, total: Int, percent: Int, speed: Int? = nil,
                notice: String? = nil, activity: String? = nil) {
        let position = "\(page) / \(total)"
        let magnification = "\(percent)%"
        let label = speed.map { "Auto · \($0) pt/s" } ?? layout.title
        let description = activity ?? (notice == nil ? label : "Static EPUB · " + label)
        if mode.stringValue != description { mode.stringValue = description }
        if mode.toolTip != notice {
            mode.toolTip = notice
            mode.setAccessibilityHelp(notice)
        }
        if pages.stringValue != position { pages.stringValue = position }
        if zoom.stringValue != magnification { zoom.stringValue = magnification }
    }
}
