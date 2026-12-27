import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Vision

let acuVersion = "0.4.2"

struct CommandError: Error {
    let message: String
    let code: String
    init(_ message: String, code: String = "runtime_error") {
        self.message = message
        self.code = code
    }
}

func emit(_ value: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

struct Window {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let title: String
    let bounds: CGRect

    var json: [String: Any] {
        ["id": id, "pid": pid, "app": app, "title": title,
         "rect": [bounds.minX, bounds.minY, bounds.width, bounds.height]]
    }
}

func windows() -> [Window] {
    let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
    let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    return entries.compactMap { entry in
        guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              let number = entry[kCGWindowNumber as String] as? NSNumber,
              let pid = entry[kCGWindowOwnerPID as String] as? NSNumber,
              let dictionary = entry[kCGWindowBounds as String] as? [String: Any],
              let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
              bounds.width > 0, bounds.height > 0 else { return nil }
        return Window(id: number.uint32Value, pid: pid.int32Value,
                      app: entry[kCGWindowOwnerName as String] as? String ?? "",
                      title: entry[kCGWindowName as String] as? String ?? "", bounds: bounds)
    }
}

func targetWindow(_ options: [String: String]) throws -> Window {
    let visible = windows()
    let found: Window?
    if let text = options["window"] {
        found = CGWindowID(text).flatMap { id in visible.first { $0.id == id } }
    } else {
        found = visible.first { $0.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }
    guard let window = found else {
        throw CommandError("Choose a visible window with --window <ID>.")
    }
    return window
}

func ensureForeground(_ window: Window) throws {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
          let top = windows().first(where: { $0.pid == window.pid }),
          top.id == window.id, top.bounds == window.bounds else {
        throw CommandError("The target window must be in the foreground.", code: "activation_failed")
    }
}

func point(_ options: [String: String], prefix: String = "", window: Window) throws -> CGPoint {
    guard let x = options[prefix + "x"].flatMap(Double.init),
          let y = options[prefix + "y"].flatMap(Double.init),
          x.isFinite, y.isFinite else {
        throw CommandError("Provide finite coordinates in window points.")
    }
    let location = CGPoint(x: window.bounds.minX + x, y: window.bounds.minY + y)
    guard window.bounds.contains(location),
          windows().first(where: { $0.bounds.contains(location) })?.id == window.id else {
        throw CommandError("The target point is outside or obscured.")
    }
    return location
}

func screenshot(_ options: [String: String], window: Window, folder: URL,
                expectedText: String? = nil) throws -> [String: Any] {
    guard CGPreflightScreenCaptureAccess() else {
        throw CommandError("Grant Screen Recording permission to the terminal or host app.")
    }
    let managed = folder.appendingPathComponent("window-\(window.id).png")
    let file = options["save-screenshot"].map { URL(fileURLWithPath: $0).standardizedFileURL } ?? managed
    guard file.pathExtension.lowercased() == "png" else {
        throw CommandError("Use a .png path for --save-screenshot.")
    }
    try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let staged = folder.appendingPathComponent(".snapshot-\(UUID().uuidString).png")
    defer { try? fileManager.removeItem(at: staged) }
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-x", "-o", "-t", "png", "-l", String(window.id), staged.path]
    try capture.run()
    capture.waitUntilExit()
    guard capture.terminationStatus == 0,
          let source = CGImageSourceCreateWithURL(staged as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw CommandError("Could not capture the selected window.")
    }
    guard windows().contains(where: { $0.id == window.id && $0.pid == window.pid && $0.bounds == window.bounds }) else {
        throw CommandError("The window moved or closed during capture.", code: "stale_observation")
    }
    try keepSnapshot(staged, target: managed)
    if options["save-screenshot"] != nil && file.path != managed.path {
        try Data(contentsOf: managed).write(to: file, options: .atomic)
    }

    let compact = options["compact"] == "true"
    let skipOCR = options["no-ocr"] == "true" || options["no-vision"] == "true" || options["no-text"] == "true"
    let cacheFile = folder.appendingPathComponent("vision-\(window.id).json")
    let digest = skipOCR ? nil : (try? Data(contentsOf: managed, options: .mappedIfSafe)).map {
        SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
    }
    let scan = skipOCR ? nil : localOCR(image: image, digest: digest, cacheFile: cacheFile,
                                       find: options["find"], expected: expectedText, local: options["local-ocr"] == "true")
    let ocr = skipOCR ? "disabled" : (scan?.mode != nil ? "ok" : "unavailable")
    let rows = scan?.rows ?? []
    let pixels = rows.isEmpty ? nil : ScreenshotPixels(image)
    var text: [[String: Any]] = []
    var buttons: [[String: Any]] = []
    for row in rows.prefix(24) {
        text.append(candidateJSON(topLeft(row.box), window: window, text: row.text))
        if let candidate = buttonCandidate(pixels: pixels, box: row.box, window: window, text: row.text) {
            buttons.append(candidate)
        }
    }
    let dialogs = dialogCandidates(pixels: pixels, window: window, text: scan?.allRows ?? [])
    let observedWindow: [String: Any] = compact
        ? ["id": window.id, "title": window.title, "rect": window.json["rect"] ?? []]
        : window.json
    var vision: [String: Any] = [
        "ocr": ocr, "coordinates": "window_points", "text": text, "buttons": buttons,
        "dialog_candidates": dialogs,
        "review_image": rows.isEmpty || buttons.contains(where: { $0["low_contrast"] as? Bool == true })
            || Set(buttons.compactMap { ($0["text"] as? String)?.lowercased() }).count < buttons.count,
        "truncated": rows.count > 24
    ]
    if let mode = scan?.mode { vision["ocr_mode"] = mode }
    if scan?.mode == "partial" {
        vision["partial"] = true
        vision["review_image"] = true
    }
    if compact, let rows = vision["text"] as? [[String: Any]] {
        if rows.count > 8 { vision["truncated"] = true }
        vision["text"] = rows.prefix(8).map { row in row.filter { $0.key != "rect" } }
    }
    return ["state": [
        "window": observedWindow,
        "screenshot": ["path": file.path, "width": image.width, "height": image.height],
        "vision": vision
    ]]
}

func milliseconds(_ options: [String: String], _ name: String, default fallback: Int,
                  range: ClosedRange<Int>) throws -> Int {
    guard let value = options[name] else { return fallback }
    guard let number = Int(value), range.contains(number) else {
        throw CommandError("--\(name) must be in \(range).")
    }
    return number
}

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
    "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "esc": 53, "escape": 53,
    "delete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "left": 123, "right": 124, "down": 125, "up": 126
]

func postKey(_ code: CGKeyCode, flags: CGEventFlags = [], unicode: String? = nil) throws {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
        throw CommandError("Could not create a keyboard event.")
    }
    for event in [down, up] {
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
        if let unicode {
            let units = Array(unicode.utf16)
            units.withUnsafeBufferPointer { buffer in
                event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            }
        }
        event.post(tap: .cghidEventTap)
    }
}

func keyboard(_ command: String, _ options: [String: String], _ window: Window,
              held: (codes: Set<CGKeyCode>, flags: CGEventFlags),
              check: () throws -> Void) throws {
    try check()
    if command == "key" {
        let modifiers: [String: CGEventFlags] = [
            "cmd": .maskCommand, "command": .maskCommand, "ctrl": .maskControl, "control": .maskControl,
            "alt": .maskAlternate, "option": .maskAlternate, "shift": .maskShift
        ]
        let parts = (options["key"] ?? "").lowercased().components(separatedBy: "+")
        guard let key = parts.last, let code = keyCodes[key] else {
            throw CommandError("Use a named key or a chord such as cmd+a.")
        }
        guard !held.codes.contains(code) else {
            throw CommandError("Release the held key before tapping it.", code: "key_held")
        }
        var flags = held.flags
        for modifier in parts.dropLast() {
            guard let flag = modifiers[modifier] else { throw CommandError("Unknown modifier \(modifier).") }
            flags.insert(flag)
        }
        try postKey(code, flags: flags)
        return
    }
    let text: String
    if let literal = options["text"], options["text-file"] == nil {
        text = literal
    } else if let file = options["text-file"], options["text"] == nil {
        text = try String(contentsOfFile: file, encoding: .utf8)
    } else {
        throw CommandError("Choose --text or --text-file.")
    }
    let interval = try milliseconds(options, "interval-ms", default: 0, range: 0...2000)
    let characters = text.replacingOccurrences(of: "\r\n", with: "\n")
    if (held.codes.contains(0) && !characters.isEmpty)
        || (held.codes.contains(48) && characters.contains("\t"))
        || (held.codes.contains(36) && (characters.contains("\n") || characters.contains("\r"))) {
        throw CommandError("Release the held key before typing text with this key.", code: "key_held")
    }
    for character in characters {
        try check()
        try ensureForeground(window)
        switch character {
        case "\n", "\r": try postKey(36)
        case "\t": try postKey(48)
        default: try postKey(0, unicode: String(character))
        }
        if interval > 0 { Thread.sleep(forTimeInterval: Double(interval) / 1000) }
    }
}

struct MouseButton {
    let button: CGMouseButton
    let down: CGEventType
    let up: CGEventType
    let drag: CGEventType
}

let mouseButtons: [String: MouseButton] = [
    "left": MouseButton(button: .left, down: .leftMouseDown, up: .leftMouseUp, drag: .leftMouseDragged),
    "right": MouseButton(button: .right, down: .rightMouseDown, up: .rightMouseUp, drag: .rightMouseDragged),
    "middle": MouseButton(button: .center, down: .otherMouseDown, up: .otherMouseUp, drag: .otherMouseDragged)
]

func mouseEvent(_ kind: CGEventType, _ at: CGPoint, _ button: CGMouseButton, clicks: Int? = nil,
                modifiers: CGEventFlags = []) throws -> CGEvent {
    guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: at, mouseButton: button) else {
        throw CommandError("Could not create a mouse event.")
    }
    if let clicks { event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
    event.flags.formUnion(modifiers)
    return event
}

func mouse(_ command: String, _ options: [String: String], _ window: Window,
           modifiers: CGEventFlags,
           check: () throws -> Void) throws {
    try check()
    let location = try point(options, prefix: command == "drag" ? "from-" : "", window: window)
    if command == "move" || command == "scroll" {
        try mouseEvent(.mouseMoved, location, .left, modifiers: modifiers).post(tap: .cghidEventTap)
        if command == "move" { return }
        guard let dx = Int32(options["dx"] ?? "0"), let dy = Int32(options["dy"] ?? "0"),
              dx != Int32.min, dy != Int32.min,
              let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                  wheelCount: 2, wheel1: -dy, wheel2: -dx, wheel3: 0) else {
            throw CommandError("Invalid scroll amount.")
        }
        wheel.location = location
        wheel.flags.formUnion(modifiers)
        wheel.post(tap: .cghidEventTap)
        return
    }
    guard let button = mouseButtons[options["button"] ?? "left"] else {
        throw CommandError("Choose left, right or middle.")
    }
    let end = command == "drag" ? try point(options, prefix: "to-", window: window) : location
    let duration = try milliseconds(options, "duration-ms",
                                    default: command == "drag" ? 350 : command == "hold" ? 800 : 50,
                                    range: 1...30000)
    let count = try milliseconds(options, "count", default: 1, range: 1...2)
    for click in 1...count {
        try check()
        if click > 1 { Thread.sleep(forTimeInterval: 0.06) }
        try ensureForeground(window)
        let down = try mouseEvent(button.down, location, button.button, clicks: click, modifiers: modifiers)
        let up = try mouseEvent(button.up, location, button.button, clicks: click, modifiers: modifiers)
        down.post(tap: .cghidEventTap)
        defer { up.post(tap: .cghidEventTap) }
        let steps = max(1, (duration + 19) / 20)
        for step in 1...steps {
            Thread.sleep(forTimeInterval: Double(duration) / Double(steps) / 1000)
            try ensureForeground(window)
            try check()
            if command == "drag" {
                let ratio = CGFloat(step) / CGFloat(steps)
                let location = CGPoint(x: location.x + (end.x - location.x) * ratio,
                                       y: location.y + (end.y - location.y) * ratio)
                guard windows().first(where: { $0.bounds.contains(location) })?.id == window.id else {
                    throw CommandError("The drag path is obscured.")
                }
                try mouseEvent(button.drag, location, button.button, modifiers: modifiers).post(tap: .cghidEventTap)
                up.location = location
            }
        }
    }
}

func parseOptions(_ arguments: [String]) throws -> [String: String] {
    var result: [String: String] = [:]
    var tokens = ArraySlice(arguments)
    if let first = tokens.first, !first.hasPrefix("--") {
        result["operation"] = first
        tokens = tokens.dropFirst()
    }
    let flags: Set<String> = ["activate", "no-activate", "fast", "compact", "llm", "include-image", "refresh-llm", "no-screenshot",
        "no-text", "no-vision", "no-ocr", "no-overlay", "agent-managed", "refresh-fast", "no-refresh", "dry-run",
        "delta", "local-ocr", "foreground-only"]
    while let option = tokens.popFirst() {
        guard option.hasPrefix("--"), option.count > 2 else { throw CommandError("Expected a --option.") }
        let pieces = option.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let name = String(pieces[0])
        if name == "names" && pieces.count == 1 {
            var labels: [String] = []
            while let label = tokens.first, !label.hasPrefix("--") {
                labels.append(label)
                tokens = tokens.dropFirst()
            }
            result[name] = String(decoding: try JSONEncoder().encode(labels), as: UTF8.self)
        } else if pieces.count == 2 {
            result[name] = String(pieces[1])
        } else if flags.contains(name) {
            if let value = tokens.first, value == "true" || value == "false" {
                result[name] = tokens.popFirst()
            } else {
                result[name] = "true"
            }
        } else {
            guard let value = tokens.popFirst() else { throw CommandError("--\(name) requires a value.") }
            result[name] = value
        }
    }
    return result
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["mcp"] { try runMCP(); exit(0) }
    if arguments.isEmpty || arguments.contains("--help") && arguments.count == 1 {
        emit(["ok": true, "commands": ["mcp", "doctor", "windows", "apps", "session", "host", "config", "launch",
              "snapshot", "state", "expect-text", "click-label", "batch", "set-value", "perform", "type", "key",
              "key-down", "key-up", "select", "move", "click", "hold", "drag", "scroll"]])
        exit(0)
    }
    let command = arguments[0]
    let options = try parseOptions(Array(arguments.dropFirst()))
    if command == "_overlay" { try runOverlay(options); exit(0) }
    let result = try dispatch(command, options)
    emit(result.merging(["ok": true]) { _, new in new })
} catch {
    emit(commandFailure(error))
    exit(1)
}

