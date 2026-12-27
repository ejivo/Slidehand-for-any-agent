import CoreGraphics
import Foundation
import Vision
import Darwin

struct OCRRow: Codable {
    let text: String
    let box: CGRect
}

private struct OCRCache: Codable {
    let digest: String
    var fast: [OCRRow]?
    var accurate: [OCRRow]?
}

struct OCRScan {
    let mode: String?
    let allRows: [OCRRow]
    let rows: [OCRRow]
}

func normalizedLabel(_ text: String) -> String {
    text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

private func recognize(_ image: CGImage, accurate: Bool) throws -> [OCRRow] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = accurate ? .accurate : .fast
    if accurate { request.automaticallyDetectsLanguage = true }
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).compactMap { observation in
        guard let reading = observation.topCandidates(1).first else { return nil }
        return OCRRow(text: reading.string, box: observation.boundingBox)
    }
}

private struct OCRFrame {
    let key: URL
    let width: Int
    let height: Int
    let bytes: Data
    let rows: [OCRRow]
    let age: Int
}

// The CLI and MCP dispatch each request synchronously on the main thread.
private var lastFrame: OCRFrame?
func clearOCRFrame() { lastFrame = nil }

private func pixels(_ image: CGImage) -> Data? {
    let w = image.width, h = image.height
    guard w > 0, h >= 256, w <= 16_777_216 / h else { return nil }
    var bytes = Data(count: w * h * 4)
    let success = bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
        guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return success ? bytes : nil
}

private func changedRows(_ old: OCRFrame, image: CGImage, bytes: Data) -> [OCRRow]? {
    let w = image.width, h = image.height
    guard old.width == w, old.height == h, old.age < 8 else { return nil }
    var top = h, bottom = 0
    old.bytes.withUnsafeBytes { (before: UnsafeRawBufferPointer) in
        bytes.withUnsafeBytes { (after: UnsafeRawBufferPointer) in
            guard let a = before.baseAddress, let b = after.baseAddress else { return }
            for y in 0..<h {
                let start = y * w * 4
                if memcmp(a.advanced(by: start), b.advanced(by: start), w * 4) != 0 {
                    top = min(top, y)
                    bottom = y + 1
                }
            }
        }
    }
    if bottom == 0 { return old.rows }
    top = max(0, top - 48)
    bottom = min(h, bottom + 48)
    guard (bottom - top) * 2 <= h else { return nil }
    var retained: [OCRRow] = []
    for row in old.rows {
        let box = topLeft(row.box)
        let first = Int(floor(box.minY * CGFloat(h)))
        let last = Int(ceil(box.maxY * CGFloat(h)))
        if last <= top || first >= bottom { retained.append(row) }
        else if first < top || last > bottom { return nil }
    }
    let crop = CGRect(x: 0, y: top, width: w, height: bottom - top)
    guard let part = image.cropping(to: crop), let fresh = try? recognize(part, accurate: false) else { return nil }
    for row in fresh {
        let box = row.box
        if (top > 0 && (1 - box.maxY) * crop.height <= 2) ||
            (bottom < h && box.minY * crop.height <= 2) { return nil }
        // Vision uses bottom-left normalized coordinates, CGImage crops from the top.
        let y = (CGFloat(h - bottom) + box.minY * crop.height) / CGFloat(h)
        let mapped = CGRect(x: box.minX, y: y, width: box.width, height: box.height * crop.height / CGFloat(h))
        retained.append(OCRRow(text: row.text, box: mapped))
    }
    return retained.sorted { $0.box.maxY == $1.box.maxY ? $0.box.minX < $1.box.minX : $0.box.maxY > $1.box.maxY }
}

func localOCR(image: CGImage, digest: String?, cacheFile: URL,
              find: String?, expected: String?, local: Bool) -> OCRScan {
    var cache = OCRCache(digest: digest ?? "")
    if let digest, let bytes = try? Data(contentsOf: cacheFile),
       let saved = try? JSONDecoder().decode(OCRCache.self, from: bytes), saved.digest == digest {
        cache = saved
    }
    let query = find.map(normalizedLabel)
    let exact = expected.map(normalizedLabel)
    func matches(_ rows: [OCRRow]) -> [OCRRow] {
        if let exact { return rows.filter { normalizedLabel($0.text) == exact } }
        if let query { return rows.filter { normalizedLabel($0.text).contains(query) } }
        return rows
    }

    var changed = false
    let frame = local && find == nil && expected == nil ? pixels(image) : nil
    if cache.fast == nil, let bytes = frame, let old = lastFrame, old.key == cacheFile,
       let rows = changedRows(old, image: image, bytes: bytes) {
        lastFrame = OCRFrame(key: cacheFile, width: image.width, height: image.height,
                             bytes: bytes, rows: rows, age: old.age + 1)
        return OCRScan(mode: "partial", allRows: rows, rows: rows)
    }
    if cache.fast == nil {
        cache.fast = try? recognize(image, accurate: false)
        changed = cache.fast != nil
    }
    if let bytes = frame, let rows = cache.fast {
        lastFrame = OCRFrame(key: cacheFile, width: image.width, height: image.height,
                             bytes: bytes, rows: rows, age: 0)
    }
    var scan = OCRScan(mode: cache.fast == nil ? nil : "fast", allRows: cache.fast ?? [],
                       rows: matches(cache.fast ?? []))
    let sparse = query == nil && exact == nil && scan.rows.count <= 1
    if sparse || scan.rows.isEmpty {
        if cache.accurate == nil {
            cache.accurate = try? recognize(image, accurate: true)
            changed = changed || cache.accurate != nil
        }
        if let accurate = cache.accurate, !sparse || accurate.count > scan.rows.count {
            scan = OCRScan(mode: "accurate", allRows: accurate, rows: matches(accurate))
        }
    }
    if changed, digest != nil, let bytes = try? JSONEncoder().encode(cache) {
        do {
            try reserveCacheSpace(for: cacheFile, size: bytes.count)
            try bytes.write(to: cacheFile, options: .atomic)
        } catch { return scan }
    }
    return scan
}
