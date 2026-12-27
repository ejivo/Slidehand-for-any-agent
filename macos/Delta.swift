import Foundation

func deltaView(_ current: [String: Any], window: Window, folder: URL,
               options: [String: String]) throws -> [String: Any] {
    let url = folder.appendingPathComponent("delta-\(window.id).json")
    let fields = ["find", "fast", "no-screenshot", "no-vision", "no-ocr", "no-text", "max-depth", "max-nodes"]
    let descriptor: [String: Any] = ["window": window.json, "mode": fields.map { options[$0] ?? "" }]
    let signature = try JSONSerialization.data(withJSONObject: descriptor, options: [.sortedKeys]).base64EncodedString()
    var result = current
    var baseline = true
    if let data = try? Data(contentsOf: url),
       let previous = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       previous["signature"] as? String == signature,
       let old = previous["state"] as? [String: Any], let id = old["observation_id"] as? String,
       options["base-id"] == nil || options["base-id"] == id {
        baseline = false
        var removed: [String: Any] = [:]
        var changed = false
        for key in ["text", "buttons", "dialogs", "controls"] {
            var before = old[key] as? [[Any]] ?? []
            let rows = current[key] as? [[Any]] ?? []
            let added = rows.filter { row in
                if let index = before.firstIndex(where: { ($0 as NSArray).isEqual(to: row) }) {
                    before.remove(at: index)
                    return false
                }
                return true
            }
            if !before.isEmpty { removed[key] = before }
            if added.isEmpty { result.removeValue(forKey: key) } else { result[key] = added }
            changed = changed || !added.isEmpty || !before.isEmpty
        }
        if !removed.isEmpty { result["removed"] = removed }
        result["base_id"] = id
        result["rows_changed"] = changed
    }
    if baseline { result["baseline"] = true }
    let saved: [String: Any] = ["signature": signature, "state": current]
    let bytes = try JSONSerialization.data(withJSONObject: saved)
    do {
        try reserveCacheSpace(for: url, size: bytes.count)
        try bytes.write(to: url, options: .atomic)
    } catch {
        try? fileManager.removeItem(at: url)
        var fallback = current
        fallback["baseline"] = true
        return fallback
    }
    return result
}
