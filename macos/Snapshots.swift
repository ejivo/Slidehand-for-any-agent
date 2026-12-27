import Foundation

private let snapshotLimit = 1_200_000_000

private func managedSnapshots(in folder: URL) throws -> [(url: URL, size: Int, date: Date)] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
    let files = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
    return try files.compactMap { file in
        guard file.lastPathComponent.range(of: #"^(window-[0-9]+\.png|(vision|delta)-[0-9]+\.json)$"#, options: .regularExpression) != nil else { return nil }
        let values = try file.resourceValues(forKeys: keys)
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else { return nil }
        return (file, size, values.contentModificationDate ?? .distantPast)
    }
}

func reserveCacheSpace(for target: URL, size: Int) throws {
    guard size <= snapshotLimit else {
        throw CommandError("File exceeds the 1.2 GB cache limit.", code: "snapshot_limit")
    }
    let existing = try managedSnapshots(in: target.deletingLastPathComponent())
        .filter { $0.url.lastPathComponent != target.lastPathComponent }
        .sorted { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }
    var total = existing.reduce(size) { $0 + $1.size }
    let id = target.deletingPathExtension().lastPathComponent.split(separator: "-").last.map(String.init) ?? ""
    let keep = Set(["window-\(id).png", "vision-\(id).json"])
    for item in existing where total > snapshotLimit {
        if keep.contains(item.url.lastPathComponent) { continue }
        try fileManager.removeItem(at: item.url)
        total -= item.size
    }
    guard total <= snapshotLimit else {
        throw CommandError("The active snapshot exceeds the cache budget.", code: "snapshot_limit")
    }
}

func keepSnapshot(_ staged: URL, target: URL) throws {
    let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
    try reserveCacheSpace(for: target, size: size)
    if fileManager.fileExists(atPath: target.path) {
        _ = try fileManager.replaceItemAt(target, withItemAt: staged, options: .usingNewMetadataOnly)
    } else {
        try fileManager.moveItem(at: staged, to: target)
    }
}

func clearSnapshots(in folder: URL) throws {
    for item in try managedSnapshots(in: folder) {
        try fileManager.removeItem(at: item.url)
    }
}

