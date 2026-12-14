import CoreImage
import Foundation

@main
enum AppearanceTests {
    static func main() {
        let samples: [UInt8] = [
            0, 0, 0, 255, 255, 255, 255, 255,
            255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 0, 128
        ]
        let filter = CoveNightMode.filter()!
        let rows = ["R", "G", "B", "A"].map { filter.value(forKey: "input\($0)Vector") as! CIVector }
        let bias = filter.value(forKey: "inputBiasVector") as! CIVector
        for offset in stride(from: 0, to: samples.count, by: 4) {
            var result = [CGFloat]()
            for (channel, row) in rows.enumerated() {
                var value = bias.value(at: channel)
                for component in 0..<4 {
                    value += row.value(at: component) * CGFloat(samples[offset + component]) / 255
                }
                result.append(value)
            }
            validate(result, offset: offset, alpha: CGFloat(samples[offset + 3]) / 255)
        }
        print("Night reading matrix passed for black, white, red, blue and partial alpha.")

        let source = CIImage(bitmapData: Data(samples), bytesPerRow: samples.count,
                             size: CGSize(width: 5, height: 1), format: .RGBA8, colorSpace: nil)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func render(_ image: CIImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: samples.count)
            pixels.withUnsafeMutableBytes { buffer in
                context.render(image, toBitmap: buffer.baseAddress!, rowBytes: buffer.count,
                               bounds: source.extent, format: .RGBA8, colorSpace: nil)
            }
            return pixels
        }
        let control = render(source)
        if control.allSatisfy({ $0 == 0 }) && context.createCGImage(source, from: source.extent) == nil {
            print("SKIP: Core Image cannot render the unfiltered control in this environment.")
            return
        }
        precondition(control == samples)
        filter.setValue(source, forKey: kCIInputImageKey)
        let pixels = render(filter.outputImage!)
        for offset in stride(from: 0, to: samples.count, by: 4) {
            validate(pixels[offset..<(offset + 4)].map { CGFloat($0) / 255 },
                     offset: offset, alpha: CGFloat(samples[offset + 3]) / 255)
        }
        print("Core Image pixel checks passed.")
    }

    static func validate(_ rgba: [CGFloat], offset: Int, alpha: CGFloat) {
        precondition(abs(rgba[3] - alpha) < 0.005)
        switch offset {
        case 0: precondition(rgba.prefix(3).allSatisfy { $0 > 0.75 })
        case 4: precondition(rgba.prefix(3).allSatisfy { $0 < 0.1 })
        case 8: precondition(rgba[0] > max(rgba[1], rgba[2]))
        case 12: precondition(rgba[2] > max(rgba[0], rgba[1]))
        default: break
        }
    }
}
