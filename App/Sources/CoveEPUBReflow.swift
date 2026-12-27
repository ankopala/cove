import Foundation
import CoveCore

// The preparing thread owns this MuPDF context until it hands it to the
// reader. It never accesses the document already used by the window.
struct CovePagination {
    let document: CoveDocument
    let sizes: [CGSize]

    init(url: URL, layout: CoveReflowLayout = CoveDefaultReflowLayout,
         cancelled: (() -> Bool)? = nil) throws {
        let opened: CoveDocument
        do {
            opened = try CoveDocument(contentsOf: url, reflowLayout: layout, cancelled: cancelled)
        } catch CocoaError.userCancelled {
            throw CancellationError()
        }
        try self.init(document: opened, cancelled: cancelled)
    }

    init(document opened: CoveDocument, cancelled: (() -> Bool)? = nil) throws {
        guard opened.pageCount > 0 else {
            throw NSError(domain: "com.ankopala.cove.reader", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The document has no pages."])
        }
        sizes = try (0..<opened.pageCount).map { index in
            if cancelled?() == true { throw CancellationError() }
            var error: NSError?
            let size = opened.pageSize(at: index, rotation: 0, error: &error)
            if let error { throw error }
            return size
        }
        document = opened
    }
}

// Bound concurrent first opens across tabs, independently of each reader's reflow queue.
final class CoveEPUBOpener {
    private var pending: [URL: BlockOperation] = [:]
    private let queue: OperationQueue

    init(queue: OperationQueue = OperationQueue()) {
        self.queue = queue
        queue.name = "CoveEPUBOpener"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
    }

    func cancel(_ url: URL) {
        dispatchPrecondition(condition: .onQueue(.main))
        pending.removeValue(forKey: url)?.cancel()
    }

    func open(_ url: URL, completion: @escaping (Result<CovePagination, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        cancel(url)
        let work = BlockOperation()
        pending[url] = work
        work.addExecutionBlock { [weak self, weak work] in
            guard let work, !work.isCancelled else { return }
            let result = Result { try CovePagination(url: url) { work.isCancelled } }
            guard !work.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pending[url] === work else { return }
                self.pending[url] = nil
                completion(result)
            }
        }
        queue.addOperation(work)
    }
}

extension CoveReflowLayout {
    func matches(_ other: Self) -> Bool {
        pageSize == other.pageSize && matchesStyle(other)
    }

    func matchesStyle(_ other: Self) -> Bool {
        fontSize == other.fontSize && lineHeightPercent == other.lineHeightPercent &&
            pageMarginPoints == other.pageMarginPoints && firstLineIndentEm == other.firstLineIndentEm
    }

    func sized(_ rule: CoveEPUBPageSize, viewport: CGSize, zoom: CGFloat, margin: CGFloat,
               gap: CGFloat, spread: Bool, crop: CovePageCrop, rotation: Int) -> Self {
        var result = self
        if let fixed = rule.fixedSize {
            result.pageSize = fixed
            return result
        }
        // Keep the current pagination while the page is sideways.
        let width = viewport.width - 2 * margin - (spread ? gap : 0)
        guard rotation % 180 == 0, width.isFinite, width > 0, zoom.isFinite, zoom > 0 else { return self }
        // Round down so a fractional pixel doesn't trigger a scrollbar.
        func points(_ extent: CGFloat, visibleFraction: CGFloat) -> CGFloat {
            min(4096, max(120, (extent / zoom / visibleFraction).rounded(.down)))
        }
        result.pageSize.width = points(width / (spread ? 2 : 1), visibleFraction: crop.contentsRect.width)
        if rule == .adaptivePage {
            let available = viewport.height - 2 * margin
            guard available.isFinite, available > 0 else { return self }
            result.pageSize.height = points(available, visibleFraction: crop.contentsRect.height)
        } else {
            result.pageSize.height = CoveDefaultReflowLayout.pageSize.height
        }
        return result
    }
}

extension CoveReflowLayout {
    var savedTypography: CoveReadingPosition.EPUBTypography? {
        guard !matchesStyle(CoveDefaultReflowLayout) else { return nil }
        return .init(fontSize: Int(fontSize), lineHeightPercent: lineHeightPercent,
                     pageMarginPoints: pageMarginPoints, firstLineIndentEm: firstLineIndentEm)
    }

    func restoringTypography(_ saved: CoveReadingPosition.EPUBTypography?) -> Self {
        var result = CoveDefaultReflowLayout
        result.pageSize = pageSize
        guard let saved else { return result }
        // Ignore unsupported values independently when reading older or newer histories.
        let choices: [CoveEPUBStyle] = [.textSize(saved.fontSize), .lineSpacing(saved.lineHeightPercent),
                                        .pageMargins(saved.pageMarginPoints), .firstLineIndent(saved.firstLineIndentEm)]
        for choice in choices where CoveEPUBStyle.menus.contains(where: { $0.1.contains(choice) }) {
            result = choice.applied(to: result)
        }
        return result
    }
}

enum CoveEPUBStyle: Equatable {
    case textSize(Int)
    case lineSpacing(Int)
    case pageMargins(Int)
    case firstLineIndent(Int)

    static let menus: [(String, [CoveEPUBStyle])] = [
        ("EPUB Text Size", [9, 11, 14, 18, 22].map(textSize)),
        ("EPUB Line Spacing", [0, 120, 150, 180, 200].map(lineSpacing)),
        ("EPUB Page Margins", [0, 8, 16, 24, 32].map(pageMargins)),
        ("EPUB First Line Indent", [-1, 0, 1, 2].map(firstLineIndent))
    ]

    var title: String {
        switch self {
        case .textSize(let size): return size == 11 ? "11 pt (Default)" : "\(size) pt"
        case .lineSpacing(0), .pageMargins(0), .firstLineIndent(-1): return "Book Default"
        case .firstLineIndent(0): return "None"
        case .firstLineIndent(let em): return "\(em) em"
        case .lineSpacing(let percent): return "\(Double(percent) / 100)×"
        case .pageMargins(let points): return "\(points) pt"
        }
    }

    func applied(to layout: CoveReflowLayout) -> CoveReflowLayout {
        var result = layout
        switch self {
        case .textSize(let size): result.fontSize = CGFloat(size)
        case .lineSpacing(let percent): result.lineHeightPercent = percent
        case .pageMargins(let points): result.pageMarginPoints = points
        case .firstLineIndent(let em): result.firstLineIndentEm = em
        }
        return result
    }
}

@MainActor
final class CoveEPUBReflow {
    private let queue: OperationQueue
    var activityChanged: (() -> Void)?
    private(set) var isReflowing = false {
        didSet { if isReflowing != oldValue { activityChanged?() } }
    }
    private var pending: BlockOperation?
    private(set) var requested: CoveReflowLayout?

    init(queue: OperationQueue = OperationQueue()) {
        self.queue = queue
        queue.name = "CoveEPUBReflow"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        requested = nil
        isReflowing = false
    }

    func request(url: URL, current: CoveReflowLayout, target: CoveReflowLayout,
                 delay: TimeInterval, completion: @escaping (Result<CovePagination, Error>) -> Void) {
        if requested?.matches(target) == true { return }
        cancel()
        guard !current.matches(target) else { return }

        let work = BlockOperation()
        pending = work
        requested = target
        work.addExecutionBlock { [weak self, weak work] in
            guard let work, !work.isCancelled else { return }
            let result = Result { try CovePagination(url: url, layout: target) { work.isCancelled } }
            guard !work.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                // Cancellation can also happen after the worker posted its result.
                guard let self, self.pending === work else { return }
                self.pending = nil
                self.requested = nil
                self.isReflowing = false
                completion(result)
            }
        }
        let enqueue: @MainActor @Sendable () -> Void = { [weak self, weak work] in
            guard let self, let work, self.pending === work else { return }
            self.queue.addOperation(work)
            // Skip the resize debounce and avoid flashing on fast reflows.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak work] in
                guard let self, let work, self.pending === work else { return }
                self.isReflowing = true
            }
        }
        if delay <= 0 { enqueue() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: enqueue) }
    }
}
