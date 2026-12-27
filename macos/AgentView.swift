import Foundation

func llmView(_ state: [String: Any], window: Window, elements: [Element],
             limit: Int, find: String?) -> [String: Any] {
    var result: [String: Any] = [
        "window": ["id": window.id, "title": String(window.title.prefix(120))] as [String: Any],
        "observation_id": state["observation_id"] ?? ""
    ]
    if let screenshot = state["screenshot"] {
        result["screenshot"] = screenshot
        result["coordinates"] = "window_points"
        result["window_size"] = [window.bounds.width, window.bounds.height]
    }
    let query = (find ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let vision = state["vision"] as? [String: Any] ?? [:]
    var truncated = (vision["truncated"] as? Bool == true) || elements.count >= limit
    var review = vision["review_image"] as? Bool == true
    var matches = 0
    if let ocr = vision["ocr"] { result["ocr"] = ocr }
    if let method = state["activation"] { result["activation"] = method }
    if vision["partial"] as? Bool == true { result["partial"] = true }
    let dialogs = vision["dialog_candidates"] as? [[String: Any]] ?? []
    if !dialogs.isEmpty {
        result["dialogs"] = dialogs.map { item -> [Any] in
            var row: [Any] = [item["text"] as? String ?? ""]
            let rect = item["rect"] as? [NSNumber] ?? []
            row.append(contentsOf: rect.map { Int($0.doubleValue.rounded()) })
            return row
        }
    }
    let buttons = vision["buttons"] as? [[String: Any]] ?? []
    for section in ["buttons", "text"] {
        var rows: [[Any]] = []
        for item in vision[section] as? [[String: Any]] ?? [] {
            guard let text = item["text"] as? String, query.isEmpty || text.lowercased().contains(query),
                  let point = item["center"] as? [NSNumber], point.count == 2 else { continue }
            let x = point[0].doubleValue
            let y = point[1].doubleValue
            if section == "text" && buttons.contains(where: { button in
                guard button["text"] as? String == text,
                      let rect = button["rect"] as? [NSNumber], rect.count == 4 else { return false }
                return x >= rect[0].doubleValue && x < rect[0].doubleValue + rect[2].doubleValue
                    && y >= rect[1].doubleValue && y < rect[1].doubleValue + rect[3].doubleValue
            }) { continue }
            rows.append([text, Int(x.rounded()), Int(y.rounded())])
        }
        let cap = section == "buttons" ? 16 : 8
        if !rows.isEmpty { result[section] = Array(rows.prefix(cap)) }
        if rows.count > cap { truncated = true }
        matches += rows.count
    }
    var controls: [[Any]] = []
    for item in elements {
        let value = item.password ? "" : (item.value ?? "")
        if !query.isEmpty && !item.name.lowercased().contains(query) && !value.lowercased().contains(query) {
            continue
        }
        if !item.focused && item.name.isEmpty && value.isEmpty && ["AXGroup", "AXWindow"].contains(item.role) {
            continue
        }
        var flags: [String] = []
        if item.focused { flags.append("focused") }
        if item.password { flags.append("password") }
        if !item.enabled { flags.append("disabled") }
        var row: [Any] = [item.index, item.role, String(item.name.prefix(120))]
        let showValue = !value.isEmpty && value != item.name
        if !flags.isEmpty || showValue { row.append(flags.joined(separator: " ")) }
        if showValue { row.append(String(value.prefix(100))) }
        if item.name.count > 120 || value.count > 100 { truncated = true }
        if item.focused { controls.insert(row, at: 0) } else { controls.append(row) }
    }
    if !controls.isEmpty { result["controls"] = Array(controls.prefix(24)) }
    if controls.count > 24 { truncated = true }
    if !query.isEmpty {
        matches += controls.count
        result["matches"] = matches
        review = review || matches != 1 || truncated
    }
    if truncated { result["truncated"] = true }
    if review { result["review_image"] = true }
    return result
}
