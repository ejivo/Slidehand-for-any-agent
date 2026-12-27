import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Foundation

struct Observation: Codable {
    let id: String
    let windowID: CGWindowID
    let pid: pid_t
    let bounds: CGRect
    let elements: [Element]
    let screenshot: Bool
}

struct BatchFailure: Error {
    let step: Int
    let completed: Int
    let command: String
    let cause: CommandError
    var skipped: [Int] = []
    var releaseFailed: [String] = []
}

func commandFailure(_ error: Error) -> [String: Any] {
    let batch = error as? BatchFailure
    let cause = batch?.cause ?? (error as? CommandError) ?? CommandError(error.localizedDescription)
    var result: [String: Any] = ["ok": false, "error": ["code": cause.code, "message": cause.message]]
    if let batch {
        let detail: [String: Any] = ["step": batch.step, "completed": batch.completed, "command": batch.command,
                                     "skipped": batch.skipped, "release_failed": batch.releaseFailed]
        result["batch"] = detail
    }
    return result
}

func observationFile(_ window: Window, _ record: SessionRecord) -> URL {
    sessionFolder(record).appendingPathComponent("window-\(window.id).json")
}

func currentObservation(_ window: Window, _ record: SessionRecord, expected: String?) throws -> Observation {
    let file = observationFile(window, record)
    guard let data = try? Data(contentsOf: file),
          let item = try? JSONDecoder().decode(Observation.self, from: data) else {
        throw CommandError("Observe the window before sending input.", code: "no_observation")
    }
    guard item.windowID == window.id, item.pid == window.pid, item.bounds == window.bounds,
          expected == nil || expected == item.id else {
        throw CommandError("Take a fresh observation before sending input.", code: "stale_observation")
    }
    return item
}

func observeWindow(_ options: [String: String], record: SessionRecord,
                   activateByDefault: Bool = false, expectedText: String? = nil) throws -> [String: Any] {
    try checkSession(record)
    let window = try targetWindow(options)
    var activation: String?
    if options["activate"] == "true" || (activateByDefault && options["no-activate"] != "true") {
        activation = try activateWindow(window, record: record)
    }
    let folder = sessionFolder(record)
    let noScreenshot = options["no-screenshot"] == "true"
    let agentView = options["llm"] == "true" || options["find"] != nil || options["delta"] == "true"
    if let query = options["find"], query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        throw CommandError("Provide nonempty text for --find.", code: "invalid_argument")
    }
    let compact = !agentView && options["compact"] == "true"
    var result: [String: Any] = ["window": window.json]
    if !noScreenshot {
        var captureOptions = options
        if agentView { captureOptions.removeValue(forKey: "compact") }
        if let captured = try screenshot(captureOptions, window: window, folder: folder,
                                         expectedText: expectedText)["state"] as? [String: Any] {
            result = captured
        }
    }
    let depth = try milliseconds(options, "max-depth", default: 10, range: 0...30)
    let limit = try milliseconds(options, "max-nodes", default: 200, range: 1...2000)
    var elements: [Element] = []
    if options["fast"] != "true" && options["no-text"] != "true" && AXIsProcessTrusted() {
        elements = (try? listElements(window, depth: depth, limit: limit)) ?? []
    }
    let item = Observation(id: UUID().uuidString.lowercased(), windowID: window.id,
                           pid: window.pid, bounds: window.bounds, elements: elements, screenshot: !noScreenshot)
    try checkSession(record)
    if let activation {
        try ensureForeground(window)
        result["activation"] = activation
    }
    if options["condition-probe"] != "true" {
        try JSONEncoder().encode(item).write(to: observationFile(window, record), options: .atomic)
    }
    result["observation_id"] = item.id
    if agentView {
        var view = llmView(result, window: window, elements: elements, limit: limit, find: options["find"])
        let empty = view["buttons"] == nil && view["text"] == nil
        let next: String
        if empty, view["controls"] != nil,
           options["find"] == nil || view["matches"] as? Int == 1 {
            next = "report"
            if view["truncated"] as? Bool != true {
                view.removeValue(forKey: "review_image")
            }
        } else if view["truncated"] as? Bool == true {
            next = "find"
        } else if view["review_image"] as? Bool == true {
            next = options["fast"] == "true" && (!empty || options["find"] != nil) ? "controls" : "image"
        } else {
            next = empty ? "controls" : "report"
        }
        view["next"] = next
        if next != "image", options["include-image"] != "true", options["save-screenshot"] == nil,
           var meta = view["screenshot"] as? [String: Any] {
            meta.removeValue(forKey: "path")
            view["screenshot"] = meta
        }
        if options["delta"] == "true" {
            return ["state": try deltaView(view, window: window, folder: folder, options: options)]
        }
        return ["state": view]
    }
    let rendered = elements.prefix(compact ? 32 : limit).map { element -> [String: Any] in
        var row: [String: Any] = ["index": element.index, "control_type": element.role,
                                 "name": element.name, "focused": element.focused, "is_password": element.password]
        if let value = element.value { row["value"] = value }
        if !compact, let rect = element.rect { row["rect"] = rect }
        return row
    }
    if !rendered.isEmpty {
        result["uia"] = ["available": true, "elements": rendered, "node_count": elements.count,
                         "truncated": elements.count >= limit || rendered.count < elements.count]
    }
    return ["state": result]
}

func applyInput(_ command: String, _ options: [String: String], record: SessionRecord,
                deadline: Date?) throws -> [String: Any] {
    try checkSession(record)
    guard AXIsProcessTrusted() else { throw CommandError("Grant Accessibility permission to acu-mac.") }
    let window = try targetWindow(options)
    let prior = try currentObservation(window, record, expected: options["observation-id"])
    let keyboardAction = ["type", "key", "key-down"].contains(command)
    if options["foreground-only"] == "true" {
        try ensureForeground(window)
    } else {
        try activateWindow(window, record: record)
    }
    var expectedFocus: AXUIElement?
    var args = options
    if let indexArgument = options["element"] {
        guard let index = Int(indexArgument) else { throw CommandError("Invalid element index.") }
        let (element, detail) = try resolveElement(index, observation: prior, window: window)
        if command == "set-value" || command == "perform" {
            try checkSession(record)
            try ensureForeground(window)
            try performAX(command, options: options, element: element)
            return try refreshed(command, window: window, options: options, record: record)
        }
        if keyboardAction {
            try checkSession(record)
            try performAX("perform", options: ["action": "focus"], element: element)
            expectedFocus = element
        } else {
            guard let rect = detail.rect else { throw CommandError("The element has no visible bounds.") }
            args["x"] = String(rect[0] + rect[2] / 2)
            args["y"] = String(rect[1] + rect[3] / 2)
        }
    } else if command == "perform" || command == "set-value" {
        throw CommandError("Supply --element from a recent observation.")
    } else if !keyboardAction && !prior.screenshot {
        throw CommandError("Take a snapshot before using coordinates.", code: "no_screenshot")
    }
    try ensureForeground(window)
    func check() throws {
        try checkSession(record)
        try ensureForeground(window)
        if let expectedFocus, attribute(expectedFocus, "AXFocused") as? Bool != true {
            throw CommandError("The control lost focus.", code: "focus_changed")
        }
        if let deadline, Date() >= deadline { throw CommandError("Batch execution timed out.", code: "batch_timeout") }
    }
    if keyboardAction {
        try check()
        let app = AXUIElementCreateApplication(window.pid)
        if let focus = attribute(app, "AXFocusedUIElement"), CFGetTypeID(focus) == AXUIElementGetTypeID(),
           attribute(focus as! AXUIElement, "AXSubrole") as? String == "AXSecureTextField" {
            throw CommandError("The focused field is a password field.")
        }
        let folder = sessionFolder(record)
        if command == "key-down" {
            try holdKey(options["key"], in: folder, window: window, check: check)
        } else {
            try keyboard(command, args, window, held: heldKeyboardState(folder), check: check)
        }
    } else {
        try mouse(command, args, window, modifiers: heldKeyboardState(sessionFolder(record)).flags, check: check)
    }
    return try refreshed(command, window: window, options: options, record: record)
}

func refreshed(_ command: String, window: Window, options: [String: String],
               record: SessionRecord) throws -> [String: Any] {
    var result: [String: Any] = ["action": command, "window": window.id]
    let llm = options["refresh-llm"] == "true"
    if (llm || options["refresh-fast"] == "true"), options["no-refresh"] != "true" {
        do {
            result["state"] = try observeWindow(["window": String(window.id), "fast": "true", "compact": "true",
                                                "llm": llm ? "true" : "false"],
                                                record: record)["state"]
        } catch {
            result["refresh_error"] = ["message": (error as? CommandError)?.message ?? error.localizedDescription]
        }
    }
    return result
}

let desktopActions: Set<String> = ["type", "key", "key-down", "key-up", "move", "click", "hold", "drag", "scroll", "set-value", "perform"]

func desktopCommand(_ command: String, _ options: [String: String], record: SessionRecord,
                    deadline: Date? = nil) throws -> [String: Any] {
    try checkSession(record)
    switch command {
    case "select":
        guard let raw = options["names"], let names = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
              !names.isEmpty, Set(names).count == names.count,
              names.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw CommandError("Supply unique, nonempty names.", code: "invalid_argument")
        }
        let window = try targetWindow(options)
        _ = try currentObservation(window, record, expected: options["observation-id"])
        try ensureForeground(window)
        try selectItems(names, window: window) {
            try checkSession(record)
            try ensureForeground(window)
            if let deadline, Date() >= deadline { throw CommandError("Batch expired.", code: "batch_timeout") }
        }
        return ["action": command, "window": window.id, "selected": names.count]
    case "key-up":
        try releaseKey(options["key"], in: sessionFolder(record))
        return ["action": command, "key": options["key"] ?? ""]
    case "state", "snapshot":
        return try observeWindow(options, record: record, activateByDefault: command == "state")
    case "click-label":
        return try clickLabel(options, record: record, deadline: deadline)
    case "expect-text":
        guard let text = options["text"], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommandError("Provide an expected OCR label with --text.")
        }
        let duration = try milliseconds(options, "wait-ms", default: 1500, range: 0...5000)
        let limit = min(Date().addingTimeInterval(Double(duration) / 1000), deadline ?? .distantFuture)
        let target = try targetWindow(options)
        let scan = ["window": String(target.id), "fast": "true",
                    "condition-probe": options["condition-probe"] ?? "false"]
        let watch = WindowChanges(target)
        repeat {
            try ensureForeground(target)
            let value = try observeWindow(scan, record: record, expectedText: text)["state"] as? [String: Any] ?? [:]
            try ensureForeground(target)
            let vision = value["vision"] as? [String: Any] ?? [:]
            guard vision["ocr"] as? String == "ok" else { throw CommandError("Vision unavailable.", code: "ocr_unavailable") }
            let textRows = vision["text"] as? [[String: Any]] ?? []
            let buttonRows = vision["buttons"] as? [[String: Any]] ?? []
            if let found = (textRows + buttonRows).first(where: { normalizedLabel($0["text"] as? String ?? "") == normalizedLabel(text) }) {
                return ["matched": found, "observation_id": value["observation_id"] ?? ""]
            }
            if Date() >= limit { break }
            watch.wait(until: limit)
        } while Date() < limit
        throw CommandError("The expected OCR label did not appear.", code: "text_not_found")
    case "launch":
        guard let path = options["path"], fileManager.fileExists(atPath: path) else {
            throw CommandError("Provide the path of an app or document to open.")
        }
        var args = [URL(fileURLWithPath: path).standardizedFileURL.path]
        if let flags = options["args-json"] {
            guard let data = flags.data(using: .utf8), let values = try? JSONDecoder().decode([String].self, from: data) else {
                throw CommandError("--args-json must be a JSON array of strings.")
            }
            args += ["--args"] + values
        }
        _ = try process("/usr/bin/open", args)
        return ["launched": path]
    default:
        guard desktopActions.contains(command) else { throw CommandError("Unknown command \(command).") }
        return try applyInput(command, options, record: record, deadline: deadline)
    }
}

func runBatch(_ options: [String: String], record: SessionRecord) throws -> [String: Any] {
    if let json = options["steps"] {
        guard options["file"] == nil, json.utf8.count <= 1_048_576 else { throw CommandError("Invalid batch.") }
        return try executeBatch(JSONDecoder().decode([[String]].self, from: Data(json.utf8)), record: record)
    }
    guard let file = options["file"] else { throw CommandError("Provide a batch --file.") }
    let reader = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
    defer { try? reader.close() }
    let data = try reader.read(upToCount: 1_048_577) ?? Data()
    guard data.count <= 1_048_576, let raw = try? JSONDecoder().decode([[String]].self, from: data),
          (1...24).contains(raw.count) else { throw CommandError("Use a JSON array with 1 to 24 steps.") }
    return try executeBatch(raw, record: record)
}

func executeBatch(_ raw: [[String]], record: SessionRecord, fromMCP: Bool = false) throws -> [String: Any] {
    guard (1...24).contains(raw.count) else { throw CommandError("Use 1 to 24 steps.", code: "invalid_batch") }
    let allowed = desktopActions.union(["state", "snapshot", "expect-text", "click-label", "select"])
    let steps = try raw.enumerated().map { index, argv -> (String, [String: String]) in
        let name = argv.first ?? ""
        do {
            guard allowed.contains(name) else { throw CommandError("Unsupported batch command.") }
            var options = try parseOptions(Array(argv.dropFirst()))
            if fromMCP && options.keys.contains(where: { $0.hasSuffix("-file") || ["file", "path", "save-screenshot", "condition-probe"].contains($0) }) {
                throw CommandError("File options are CLI-only.", code: "invalid_option")
            }
            if let condition = options["if-text"] {
                guard !normalizedLabel(condition).isEmpty, name != "key-up", options["window"] != nil else {
                    throw CommandError("Invalid batch condition.", code: "invalid_condition")
                }
                _ = try milliseconds(options, "if-wait-ms", default: 0, range: 0...5000)
            }
            options["no-refresh"] = "true"
            options["compact"] = "true"
            return (name, options)
        } catch {
            throw batchError(error, index: index, command: name, completed: 0)
        }
    }
    var last: [String: Any] = [:]
    var skipped: [Int] = []
    var pressed: [(CGKeyCode, String)] = []
    let folder = sessionFolder(record)
    let deadline = Date().addingTimeInterval(60)
    for (index, step) in steps.enumerated() {
        do {
            guard Date() < deadline else { throw CommandError("Batch execution timed out.", code: "batch_timeout") }
            var args = step.1
            if let text = args.removeValue(forKey: "if-text") {
                let probe = ["window": args["window"] ?? "", "text": text, "condition-probe": "true",
                             "wait-ms": args.removeValue(forKey: "if-wait-ms") ?? "0"]
                do {
                    _ = try desktopCommand("expect-text", probe, record: record, deadline: deadline)
                } catch let e as CommandError where e.code == "text_not_found" {
                    skipped.append(index + 1)
                    last = ["skipped": true]
                    continue
                }
                guard Date() < deadline else { throw CommandError("Batch expired.", code: "batch_timeout") }
            }
            let key = args["key"] ?? ""
            let code = ["key-up", "key-down"].contains(step.0) ? try heldKeyCode(key) : nil
            let alreadyHeld = try code.map { try heldKeyboardState(folder).codes.contains($0) } ?? false
            last = try desktopCommand(step.0, args, record: record, deadline: deadline)
            if let code {
                if step.0 == "key-up" { pressed.removeAll { $0.0 == code } }
                else if !alreadyHeld { pressed.append((code, key)) }
            }
        } catch {
            var failure = batchError(error, index: index, command: step.0, completed: index - skipped.count)
            failure.skipped = skipped
            for (_, key) in pressed.reversed() {
                do { try releaseKey(key, in: folder) } catch { failure.releaseFailed.append(key) }
            }
            throw failure
        }
    }
    return ["batch": ["completed": steps.count - skipped.count, "skipped": skipped, "final": last]]
}

private func batchError(_ error: Error, index: Int, command: String, completed: Int) -> BatchFailure {
    BatchFailure(step: index + 1, completed: completed, command: command,
                 cause: error as? CommandError ?? CommandError(error.localizedDescription))
}

func dispatch(_ command: String, _ options: [String: String]) throws -> [String: Any] {
    switch command {
    case "doctor":
        return ["version": acuVersion, "platform": "macOS",
                "accessibility": AXIsProcessTrusted(), "screen_recording": CGPreflightScreenCaptureAccess(),
                "input_monitoring": CGPreflightListenEventAccess()]
    case "windows":
        return ["windows": windows().map(\.json)]
    case "apps":
        let groups = Dictionary(grouping: windows(), by: \.pid)
        let applications = groups.keys.sorted().compactMap { pid -> [String: Any]? in
            guard let group = groups[pid], let first = group.first else { return nil }
            return ["pid": pid, "name": first.app, "windows": group.map(\.json)]
        }
        return ["apps": applications]
    case "session", "host":
        let operation = options["operation"] ?? ""
        if operation == "stop", let record = try readSession(), fileManager.fileExists(atPath: sessionFolder(record).path) {
            try mark("stop", in: sessionFolder(record))
        }
        return try withDesktopLock {
            if command == "host" {
                if operation == "status" { return ["host": try sessionStatus()] }
                if operation == "stop" { return ["host": try stopSession()] }
                if operation == "provision" {
                    return ["host": ["on_demand": true, "domain": guiDomain()]]
                }
                throw CommandError("Use host status, stop or provision.")
            }
            switch operation {
            case "start": return ["session": try startSession(options)]
            case "status": return ["session": try sessionStatus()]
            case "stop": return ["session": try stopSession()]
            default: throw CommandError("Use session start, status or stop.")
            }
        }
    case "config":
        return try withDesktopLock { try configure(options["operation"] ?? "", options) }
    default:
        return try withDesktopLock {
            let record = try requireSession()
            try mark("activity", in: sessionFolder(record))
            if command == "batch" { return try runBatch(options, record: record) }
            return try desktopCommand(command, options, record: record)
        }
    }
}

