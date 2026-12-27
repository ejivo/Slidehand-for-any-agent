import CoreGraphics
import Foundation
import Vision

struct ScreenshotPixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        let scale = min(1, 720.0 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { data -> Bool in
            guard let context = CGContext(data: data.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }
        self.width = width
        self.height = height
        bytes = pixels
    }

    func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let offset = 4 * (min(height - 1, max(0, y)) * width + min(width - 1, max(0, x)))
        return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))
    }

    func area(_ x: Int, _ y: Int, threshold: Int = 50) -> CGRect? {
        guard (1..<max(1, width - 1)).contains(x), (1..<max(1, height - 1)).contains(y) else { return nil }
        let reference = color(x, y)
        func same(_ dx: Int, _ dy: Int) -> Bool {
            let sample = color(dx, dy)
            return abs(sample.0 - reference.0) + abs(sample.1 - reference.1) + abs(sample.2 - reference.2) < threshold
        }
        var top = y
        var bottom = y
        var left = x
        var right = x
        while top > 0 && same(x, top - 1) { top -= 1 }
        while bottom < height - 1 && same(x, bottom + 1) { bottom += 1 }
        let scanY = min(bottom, top + max(2, (bottom - top) / 5))
        while left > 0 && same(left - 1, scanY) { left -= 1 }
        while right < width - 1 && same(right + 1, scanY) { right += 1 }
        guard left > 0, right < width - 1, top > 0, bottom < height - 1 else { return nil }
        if threshold < 50 {
            for i in [2,3,5,6] {
                let a = left + (right - left) * i / 8
                let b = top + (bottom - top) * i / 8
                guard !same(a, top - 1), !same(a, bottom + 1), !same(left - 1, b), !same(right + 1, b),
                      same(a, top), same(a, bottom), same(left, b), same(right, b) else { return nil }
            }
        }
        return CGRect(x: Double(left) / Double(width), y: Double(top) / Double(height),
                      width: Double(right - left) / Double(width), height: Double(bottom - top) / Double(height))
    }
}

func topLeft(_ box: CGRect) -> CGRect {
    CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
}

func candidateJSON(_ area: CGRect, window: Window, text: String) -> [String: Any] {
    let w = window.bounds.width
    let h = window.bounds.height
    return ["text": text, "rect": [area.minX * w, area.minY * h, area.width * w, area.height * h],
            "center": [area.midX * w, area.midY * h]]
}

func buttonCandidate(pixels: ScreenshotPixels?, box: CGRect, window: Window, text: String) -> [String: Any]? {
    guard let pixels, text.count <= 60 else { return nil }
    let box = topLeft(box)
    let x = Int((box.minX - 0.006) * Double(pixels.width))
    let y = Int(box.midY * Double(pixels.height))
    let solid = pixels.area(x, y)
    guard let area = solid ?? pixels.area(x, y, threshold: 12), area.contains(box),
          area.width < 0.48, area.height < 0.17, area.height > box.height * 1.2,
          abs(area.midX - box.midX) < area.width * 0.18,
          abs(area.midY - box.midY) < area.height * 0.22 else { return nil }
    var result = candidateJSON(area, window: window, text: text)
    if solid == nil { result["low_contrast"] = true }
    return result
}

func dialogCandidates(pixels: ScreenshotPixels?, window: Window, text: [OCRRow]) -> [[String: Any]] {
    guard let pixels,
          let area = pixels.area(pixels.width / 2, pixels.height / 2),
          (0.23...0.88).contains(area.width), (0.15...0.86).contains(area.height) else { return [] }
    let inside = text.filter { area.contains(topLeft($0.box)) }
    guard inside.count >= 2 else { return [] }
    return [candidateJSON(area, window: window, text: inside[0].text)]
}

