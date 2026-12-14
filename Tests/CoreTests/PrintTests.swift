import Foundation
import CoreGraphics
import CoveCore

@main
enum PrintTests {
    static func pixels(_ paper: CGRect, draw: (CGContext) -> Void) -> [UInt8] {
        let width = Int(paper.width), height = Int(paper.height)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            draw(context)
        }
        return bytes
    }

    static func main() throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let document = try CoveDocument(contentsOf: input)
        precondition(document.pageCount == 3)
        let paper = CGRect(x: 0, y: 0, width: 480, height: 600)
        let area = CGRect(x: 24, y: 48, width: 396, height: 504)
        precondition(CovePrintRenderer.printableArea(paper: paper.size, imageable: area) == area)
        let bleed = paper.insetBy(dx: -12, dy: -18)
        precondition(CovePrintRenderer.printableArea(paper: paper.size, imageable: bleed) == paper)
        precondition(CovePrintRenderer.printableArea(paper: paper.size, imageable: .zero) == paper)
        let output = NSMutableData()
        var box = paper
        let pdf = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &box, nil)!
        // Exercise a range starting after page 1 and out-of-order preview requests.
        let requests = [(2, 0), (3, 90), (1, 180), (2, 270)]
        for (number, rotation) in requests {
            let renderer = CovePrintRenderer(document: document, rotation: rotation)
            pdf.beginPDFPage(nil)
            try renderer.draw(page: number, in: area, context: pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let result = CGPDFDocument(CGDataProvider(data: output)!)!
        precondition(result.numberOfPages == requests.count)
        for (index, request) in requests.enumerated() {
            let page = result.page(at: index + 1)!
            precondition(page.getBoxRect(.mediaBox) == paper)
            let actual = pixels(paper) { $0.drawPDFPage(page) }
            let rotated = request.1 % 180 != 0
            let size = rotated ? CGSize(width: 220, height: 360) : CGSize(width: 360, height: 220)
            let layout = try CovePrintRenderer.placement(size: size, in: area)
            precondition(abs(layout.rect.midX - area.midX) < 0.01 && abs(layout.rect.midY - area.midY) < 0.01)
            precondition(area.insetBy(dx: -0.01, dy: -0.01).contains(layout.rect))
            precondition(abs(layout.rect.width / layout.rect.height - size.width / size.height) < 0.001)
            let image = try document.renderPage(at: request.0 - 1, scale: layout.scale, rotation: request.1)
            let reference = pixels(paper) {
                $0.interpolationQuality = .high
                $0.draw(image, in: layout.rect)
            }
            let error = zip(actual, reference).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            let mean = Double(error) / Double(actual.count)
            print("Source page \(request.0), rotation \(request.1), mean channel difference \(mean)")
            // A wrong page can differ only in a few words. Compare against
            // the neighboring page too, so a repeated first page cannot pass.
            let neighbor = try document.renderPage(at: request.0 % 3, scale: layout.scale, rotation: request.1)
            let wrong = pixels(paper) {
                $0.interpolationQuality = .high
                $0.draw(neighbor, in: layout.rect)
            }
            let otherError = zip(actual, wrong).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            precondition(mean < 2 && error < otherError && actual.contains(where: { $0 < 70 }))
        }
        let huge = try CovePrintRenderer.placement(size: CGSize(width: 500, height: 800),
                                                   in: CGRect(x: 0, y: 0, width: 8000, height: 12000))
        precondition(500 * 800 * huge.scale * huge.scale <= 16_000_001)
        let renderer = CovePrintRenderer(document: document, rotation: 0)
        for invalid in [0, 4] {
            do {
                try renderer.draw(page: invalid, in: area, context: pdf)
                preconditionFailure("Accepted an out-of-range page")
            } catch CovePrintRenderer.Failure.invalidPage { }
        }
        print("Print rendering, rotation, page range and size limits passed.")
    }
}
