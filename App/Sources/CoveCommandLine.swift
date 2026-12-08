import AppKit
import CoveCore
import Darwin

enum CoveCommandLine {
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard arguments.count > 1 else { return nil }
        switch arguments[1] {
        case "--core-smoke-test":
            return coreSmokeTest(arguments: arguments)
        case "--core-render-test":
            return coreRenderTest(arguments: arguments)
        case "--scheduler-smoke-test":
            return schedulerSmokeTest(arguments: arguments)
        case "--benchmark":
            return benchmark(arguments: arguments)
        default:
            return nil
        }
    }

    private static func path(from arguments: [String], at index: Int) -> String? {
        guard arguments.indices.contains(index) else {
            FileHandle.standardError.write(Data("\(arguments[1]) requires a PDF path.\n".utf8))
            return nil
        }
        return arguments[index]
    }

    private static func coreSmokeTest(arguments: [String]) -> Int32 {
        guard let path = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: path)
        do {
            let document = try CoveDocument(contentsOf: url)
            var sizeError: NSError?
            let size = document.pageSize(at: 0, rotation: 0, error: &sizeError)
            if let sizeError { throw sizeError }
            print("CoveCore opened \(url.lastPathComponent): \(document.pageCount) page(s); first page \(size.width)×\(size.height) pt.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("CoveCore failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func coreRenderTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        guard arguments.indices.contains(3) else {
            FileHandle.standardError.write(Data("--core-render-test requires an output PNG path.\n".utf8))
            return EXIT_FAILURE
        }
        let scale = arguments.indices.contains(4) ? Double(arguments[4]) ?? 1 : 1
        let rotation = arguments.indices.contains(5) ? Int(arguments[5]) ?? 0 : 0

        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let image = try document.renderPage(at: 0, scale: scale, rotation: rotation)
            let output = URL(fileURLWithPath: arguments[3])
            try writePNG(image, to: output)
            print("CoveCore rendered \(image.width)×\(image.height) pixels to \(output.path)")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("CoveCore render failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func schedulerSmokeTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: input)
        do {
            let document = try CoveDocument(contentsOf: url)
            let pageCount = Int(document.pageCount)
            let expected = min(4, pageCount)
            document.close()
            guard expected > 0 else { return EXIT_FAILURE }

            let scheduler = CoveRenderScheduler(documentURL: url, workerCount: 2)
            let staleGeneration = scheduler.beginNewGeneration()
            var staleDelivered = false
            for page in 0..<min(20, pageCount) {
                scheduler.requestPage(
                    at: page,
                    scale: 1,
                    rotation: 0,
                    generation: staleGeneration,
                    visiblePriority: false,
                    distance: page
                ) { _, _, _, _ in
                    staleDelivered = true
                }
            }

            let generation = scheduler.beginNewGeneration()
            let start = Date()
            var completed = 0
            var failed = false

            for page in 0..<expected {
                scheduler.requestPage(
                    at: page,
                    scale: 1,
                    rotation: 0,
                    generation: generation,
                    visiblePriority: true,
                    distance: page
                ) { pageIndex, _, image, error in
                    if image == nil || error != nil {
                        failed = true
                        FileHandle.standardError.write(Data("Scheduler page \(pageIndex + 1) failed: \(error?.localizedDescription ?? "no image")\n".utf8))
                    }
                    completed += 1
                    if completed == expected {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            CFRunLoopStop(CFRunLoopGetMain())
                        }
                    }
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                FileHandle.standardError.write(Data("Scheduler smoke test timed out.\n".utf8))
                failed = true
                CFRunLoopStop(CFRunLoopGetMain())
            }
            CFRunLoopRun()
            scheduler.invalidate()

            if staleDelivered {
                FileHandle.standardError.write(Data("A stale generation was delivered after cancellation.\n".utf8))
                return EXIT_FAILURE
            }
            if failed { return EXIT_FAILURE }
            let milliseconds = Date().timeIntervalSince(start) * 1000
            print("CoveRenderScheduler rendered \(expected) pages with 2 workers in \(String(format: "%.1f", milliseconds)) ms.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("Scheduler setup failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func benchmark(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let openStart = Date()
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let openMilliseconds = Date().timeIntervalSince(openStart) * 1000
            let renderStart = Date()
            let image = try document.renderPage(at: 0, scale: 1, rotation: 0)
            let renderMilliseconds = Date().timeIntervalSince(renderStart) * 1000
            print("Document: \(document.pageCount) pages; open \(String(format: "%.1f", openMilliseconds)) ms; first render \(String(format: "%.1f", renderMilliseconds)) ms; \(image.width)×\(image.height) px.")
            return renderMilliseconds < 500 ? EXIT_SUCCESS : EXIT_FAILURE
        } catch {
            FileHandle.standardError.write(Data("Benchmark failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "com.ankopala.cove.command-line", code: 1)
        }
        try data.write(to: url)
    }
}
