import Foundation

func clickLabel(_ options: [String: String], record: SessionRecord, deadline: Date?) throws -> [String: Any] {
    let allowed: Set<String> = ["window", "text", "wait-ms", "dry-run", "no-refresh", "compact"]
    guard Set(options.keys).isSubset(of: allowed), let id = options["window"],
          let label = options["text"], !normalizedLabel(label).isEmpty,
          ["true", "false"].contains(options["dry-run"] ?? "false") else {
        throw CommandError("Use click-label --window ID --text LABEL [--wait-ms N] [--dry-run].",
                           code: "invalid_argument")
    }
    let dry = options["dry-run"] == "true"
    let wait = try milliseconds(options, "wait-ms", default: 1500, range: 0...5000)
    let limit = Date().addingTimeInterval(Double(wait) / 1000)
    let window = try targetWindow(options)
    let scan = ["window": id, "fast": "true"]
    var previous: [Double]?
    let watch = WindowChanges(window)
    func check() throws {
        try checkSession(record)
        if let deadline, Date() >= deadline {
            throw CommandError("Batch expired.", code: "batch_timeout")
        }
        try ensureForeground(window)
    }
    while true {
        try check()
        let frame = try observeWindow(scan, record: record, expectedText: label)
        try check()
        guard let state = frame["state"] as? [String: Any],
              let observation = state["observation_id"] as? String,
              let vision = state["vision"] as? [String: Any], vision["ocr"] as? String == "ok",
              let rows = vision["text"] as? [[String: Any]],
              let buttons = vision["buttons"] as? [[String: Any]] else {
            throw CommandError("OCR unavailable.", code: "ocr_unavailable")
        }
        // Vision returns exact matching lines, including each button's own text.
        guard rows.count <= 1 && buttons.count <= 1 else {
            throw CommandError("Multiple labels match.", code: "ambiguous_label")
        }
        if rows.count == 1, let hit = buttons.first,
           let rect = hit["rect"] as? [NSNumber], rect.count == 4,
           let center = hit["center"] as? [NSNumber], center.count == 2 {
            let box = rect.map { $0.doubleValue }
            if hit["low_contrast"] as? Bool == true {
                throw CommandError("Verify the low-contrast button using Accessibility.", code: "ocr_unconfirmed")
            }
            if previous == box {
                let args = ["window": id, "x": center[0].stringValue, "y": center[1].stringValue,
                            "observation-id": observation, "no-refresh": "true", "foreground-only": "true"]
                _ = try point(args, window: window)
                if !dry { _ = try applyInput("click", args, record: record, deadline: deadline) }
                return ["action": "click-label", "window": window.id, "clicked": !dry,
                        "matched": hit, "observation_id": observation]
            }
            guard previous == nil else { throw CommandError("Button moved.", code: "unstable_label") }
            previous = box
            Thread.sleep(forTimeInterval: 0.06)
        } else {
            guard previous == nil else { throw CommandError("Button disappeared.", code: "unstable_label") }
            guard Date() < limit else { throw CommandError("Button not found.", code: "text_not_found") }
            watch.wait(until: limit)
        }
    }
}
