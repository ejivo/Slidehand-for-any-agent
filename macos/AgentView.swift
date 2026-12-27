import Foundation

private func matchingControls(_ rows: [[String: Any]], _ elements: [Element]) -> [(row: Int, index: Int)] {
    let actionable = Set(["AXButton", "AXCheckBox", "AXComboBox", "AXLink", "AXMenuItem",
                          "AXPopUpButton", "AXRadioButton", "AXTab", "AXRow"])
    let candidates = elements.filter {
        $0.enabled && !$0.password && actionable.contains($0.role)
            && !normalizedLabel($0.name).isEmpty && $0.rect?.count == 4
    }
    let byName = Dictionary(grouping: candidates) { normalizedLabel($0.name) }
    var proposals: [(row: Int, index: Int)] = []
    var occurrences: [Int: Int] = [:]
    for (offset, row) in rows.enumerated() {
        guard let text = row["text"] as? String,
              let point = row["center"] as? [NSNumber], point.count == 2 else { continue }
        let label = normalizedLabel(text)
        let x = point[0].doubleValue
        let y = point[1].doubleValue
        let matches = (byName[label] ?? []).filter { element in
            guard let rect = element.rect else { return false }
            return x >= rect[0] && x < rect[0] + rect[2] && y >= rect[1] && y < rect[1] + rect[3]
        }
        for target in matches { occurrences[target.index, default: 0] += 1 }
        if matches.count == 1, let target = matches.first { proposals.append((offset, target.index)) }
    }
    return proposals.filter { occurrences[$0.index] == 1 }
}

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
    let query = normalizedLabel(find ?? "")
    let vision = state["vision"] as? [String: Any] ?? [:]
    var truncated = (vision["truncated"] as? Bool == true) || elements.count >= limit
    var review = vision["review_image"] as? Bool == true
    var matchedRows: [[String: Any]] = []
    var matchedElements: [Element] = []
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
            guard let text = item["text"] as? String, query.isEmpty || normalizedLabel(text).contains(query),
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
            if !query.isEmpty { matchedRows.append(item) }
        }
        let cap = section == "buttons" ? 16 : 8
        if !rows.isEmpty { result[section] = Array(rows.prefix(cap)) }
        if rows.count > cap { truncated = true }
    }
    var controls: [[Any]] = []
    for item in elements {
        let value = item.password ? "" : (item.value ?? "")
        if !query.isEmpty && !normalizedLabel(item.name).contains(query) && !normalizedLabel(value).contains(query) {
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
        if !query.isEmpty { matchedElements.append(item) }
    }
    if !controls.isEmpty { result["controls"] = Array(controls.prefix(24)) }
    if controls.count > 24 { truncated = true }
    if !query.isEmpty {
        let paired = matchingControls(matchedRows, matchedElements)
        let matches = matchedRows.count + controls.count - paired.count
        let confirmedRows = Set(paired.map { $0.row })
        let uncertainContrast = matchedRows.enumerated().contains {
            $0.element["low_contrast"] as? Bool == true && !confirmedRows.contains($0.offset)
        }
        result["matches"] = matches
        review = matches != 1 || truncated || uncertainContrast || vision["partial"] as? Bool == true
        if !review, let pair = paired.first {
            result["matched_control"] = pair.index
            result.removeValue(forKey: "buttons")
            result.removeValue(forKey: "text")
        }
    }
    if truncated { result["truncated"] = true }
    if review { result["review_image"] = true }
    return result
}
