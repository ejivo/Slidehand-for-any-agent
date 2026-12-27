import AppKit
import ApplicationServices
import Foundation

struct Element: Codable {
    let index: Int
    let path: [Int]
    let role: String
    let name: String
    let identifier: String
    let enabled: Bool
    let focused: Bool
    let password: Bool
    let rect: [Double]?
    let value: String?
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

private func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, "AXChildren") as? [AXUIElement] ?? []
}

private func stringAttribute(_ element: AXUIElement, _ name: String) -> String {
    attribute(element, name) as? String ?? ""
}

private func frame(_ element: AXUIElement) -> CGRect? {
    guard let value = attribute(element, "AXPosition"), CFGetTypeID(value) == AXValueGetTypeID(),
          let sizeValue = attribute(element, "AXSize"), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetValue(value as! AXValue, .cgPoint, &point),
          AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}

func accessibilityWindow(_ window: Window) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(window.pid)
    AXUIElementSetMessagingTimeout(app, 1)
    let list = attribute(app, "AXWindows") as? [AXUIElement] ?? []
    let matching = list.filter { element in
        guard let rect = frame(element) else { return false }
        return abs(rect.minX - window.bounds.minX) <= 4 && abs(rect.minY - window.bounds.minY) <= 4
            && abs(rect.width - window.bounds.width) <= 6 && abs(rect.height - window.bounds.height) <= 24
    }
    if matching.count == 1, let found = matching.first { return found }
    let titled = matching.filter { !window.title.isEmpty && stringAttribute($0, "AXTitle") == window.title }
    guard titled.count == 1 else { throw CommandError("No unique Accessibility window.", code: "ax_unavailable") }
    return titled[0]
}

@discardableResult
func activateWindow(_ window: Window, record: SessionRecord) throws -> String {
    try checkSession(record)
    if (try? ensureForeground(window)) != nil { return "foreground" }
    guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else {
        throw CommandError("Target application closed.", code: "stale_observation")
    }
    _ = app.activate(options: [.activateIgnoringOtherApps])
    for attempt in 0..<20 {
        try checkSession(record)
        guard windows().contains(where: { $0.id == window.id && $0.pid == window.pid && $0.bounds == window.bounds }) else {
            throw CommandError("The window moved or closed.", code: "stale_observation")
        }
        if (try? ensureForeground(window)) != nil { return attempt <= 3 ? "appkit" : "ax_raise" }
        if attempt == 3, let element = try? accessibilityWindow(window) {
            try checkSession(record)
            _ = AXUIElementPerformAction(element, "AXRaise" as CFString)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.035))
    }
    throw CommandError("macOS could not bring the target window to the foreground.", code: "activation_failed")
}

private func describe(_ element: AXUIElement, index: Int, path: [Int], window: Window) -> Element {
    let title = stringAttribute(element, "AXTitle")
    let role = stringAttribute(element, "AXRole")
    let subrole = stringAttribute(element, "AXSubrole")
    let password = subrole == "AXSecureTextField"
    let origin = window.bounds.origin
    let rect = frame(element).map { [Double($0.minX - origin.x), Double($0.minY - origin.y),
                                     Double($0.width), Double($0.height)] }
    return Element(index: index, path: path, role: role,
                   name: String((title.isEmpty ? stringAttribute(element, "AXDescription") : title).prefix(200)),
                   identifier: stringAttribute(element, "AXIdentifier"),
                   enabled: attribute(element, "AXEnabled") as? Bool ?? true,
                   focused: attribute(element, "AXFocused") as? Bool ?? false,
                   password: password, rect: rect,
                   value: password ? nil : (attribute(element, "AXValue") as? String).map { String($0.prefix(250)) })
}

func listElements(_ window: Window, depth: Int, limit: Int) throws -> [Element] {
    let root = try accessibilityWindow(window)
    var result: [Element] = []
    let deadline = Date().addingTimeInterval(5)
    func walk(_ element: AXUIElement, path: [Int]) {
        guard result.count < limit, Date() < deadline else { return }
        result.append(describe(element, index: result.count, path: path, window: window))
        if path.count < depth {
            for (index, child) in children(element).enumerated() {
                if result.count >= limit || Date() >= deadline { break }
                walk(child, path: path + [index])
            }
        }
    }
    walk(root, path: [])
    return result
}

func resolveElement(_ index: Int, observation: Observation, window: Window) throws -> (AXUIElement, Element) {
    guard observation.elements.indices.contains(index) else {
        throw CommandError("Choose an element from the current observation.", code: "element_not_found")
    }
    let previous = observation.elements[index]
    var element = try accessibilityWindow(window)
    for index in previous.path {
        let list = children(element)
        guard list.indices.contains(index) else {
            throw CommandError("The accessibility tree changed.", code: "stale_observation")
        }
        element = list[index]
    }
    let fresh = describe(element, index: previous.index, path: previous.path, window: window)
    guard fresh.role == previous.role, fresh.name == previous.name,
          fresh.identifier == previous.identifier, fresh.rect == previous.rect else {
        throw CommandError("The observed element changed.", code: "stale_observation")
    }
    guard fresh.enabled, !fresh.password else {
        throw CommandError("The selected element is disabled or a password field.")
    }
    return (element, fresh)
}

func selectItems(_ names: [String], window: Window, check: () throws -> Void) throws {
    let requested = Set(names)
    var targets: [String: AXUIElement] = [:]
    var container: AXUIElement?
    var selectionAttribute = ""
    let deadline = Date().addingTimeInterval(5)
    var visited = 0

    func collect(_ element: AXUIElement, depth: Int) throws {
        visited += 1
        guard visited <= 2000, depth <= 30, Date() < deadline else {
            throw CommandError("Cannot check all visible list items.", code: "selection_incomplete")
        }
        let role = stringAttribute(element, "AXRole")
        if ["AXTable", "AXOutline", "AXList"].contains(role) {
            let rows = attribute(element, "AXVisibleRows") as? [AXUIElement]
            let items = rows ?? (attribute(element, "AXVisibleChildren") as? [AXUIElement]) ?? children(element)
            for item in items {
                guard Date() < deadline else { throw CommandError("Selection lookup timed out.") }
                guard let bounds = frame(item), bounds.intersects(window.bounds) else { continue }
                var labels = Set<String>()
                let cells = children(item)
                let fields = [item] + cells + cells.flatMap { children($0) }
                for field in fields {
                    if stringAttribute(field, "AXSubrole") == "AXSecureTextField" { continue }
                    for key in ["AXTitle", "AXDescription", "AXValue"] {
                        let label = stringAttribute(field, key)
                        if requested.contains(label) { labels.insert(label) }
                    }
                }
                guard let name = labels.first else { continue }
                guard labels.count == 1, targets[name] == nil,
                      container.map({ CFEqual($0, element) }) ?? true else {
                    throw CommandError("Choose unique items in one list.", code: "ambiguous_target")
                }
                guard attribute(item, "AXEnabled") as? Bool != false else {
                    throw CommandError("A matching item is disabled.", code: "unsupported_selection")
                }
                container = element
                selectionAttribute = rows == nil ? "AXSelectedChildren" : "AXSelectedRows"
                targets[name] = item
            }
            return
        }
        for child in children(element) { try collect(child, depth: depth + 1) }
    }
    try collect(accessibilityWindow(window), depth: 0)
    guard let container, targets.count == names.count else {
        throw CommandError("Some visible list items could not be found.", code: "element_not_found")
    }
    let selected = names.compactMap { targets[$0] }
    try check()
    guard AXUIElementSetAttributeValue(container, selectionAttribute as CFString, selected as CFArray) == .success else {
        throw CommandError("This list does not support direct selection.", code: "unsupported_selection")
    }
    guard let actual = attribute(container, selectionAttribute) as? [AXUIElement],
          actual.count == selected.count, selected.allSatisfy({ item in actual.contains { CFEqual(item, $0) } }) else {
        throw CommandError("Recheck the current selection.", code: "selection_changed")
    }
}

func performAX(_ command: String, options: [String: String], element: AXUIElement) throws {
    let result: AXError
    if command == "set-value" {
        let value: String
        if let text = options["value"] { value = text }
        else if let file = options["value-file"] { value = try String(contentsOfFile: file, encoding: .utf8) }
        else { throw CommandError("Provide --value or --value-file.") }
        result = AXUIElementSetAttributeValue(element, "AXValue" as CFString, value as CFString)
    } else {
        let actions = ["invoke": "AXPress", "toggle": "AXPress", "scroll_into_view": "AXScrollToVisible"]
        switch options["action"] ?? "" {
        case "focus":
            result = AXUIElementSetAttributeValue(element, "AXFocused" as CFString, kCFBooleanTrue)
        case "select":
            result = AXUIElementSetAttributeValue(element, "AXSelected" as CFString, kCFBooleanTrue)
        case "expand", "collapse":
            let expanded = options["action"] == "expand"
                ? kCFBooleanTrue as CFTypeRef
                : kCFBooleanFalse as CFTypeRef
            result = AXUIElementSetAttributeValue(element, "AXExpanded" as CFString, expanded)
        case let action:
            guard let mapped = actions[action] else { throw CommandError("Unknown accessibility action.") }
            result = AXUIElementPerformAction(element, mapped as CFString)
        }
    }
    guard result == .success else {
        throw CommandError("The target app declined this accessibility operation (\(result.rawValue)).",
                           code: "unsupported_ax_action")
    }
}

