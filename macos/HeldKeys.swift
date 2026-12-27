import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

private struct HeldKey: Codable {
    let code: CGKeyCode
    let window: CGWindowID
    let pid: pid_t
}

private let heldModifiers: [String: CGKeyCode] = [
    "cmd": 55, "command": 55, "shift": 56, "alt": 58, "option": 58, "ctrl": 59, "control": 59
]
private let modifierFlags: [CGKeyCode: CGEventFlags] = [
    55: .maskCommand, 56: .maskShift, 58: .maskAlternate, 59: .maskControl
]

func heldKeyCode(_ name: String?) throws -> CGKeyCode {
    let key = (name ?? "").trimmingCharacters(in: .whitespaces).lowercased()
    guard let code = heldModifiers[key] ?? keyCodes[key] else {
        throw CommandError("Use --key with one physical key name.", code: "invalid_argument")
    }
    return code
}

func keyboardDesktopAvailable() -> Bool {
    guard let desktop = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (desktop["CGSSessionScreenIsLocked"] as? Bool) != true
        && (desktop["CGSessionScreenIsLocked"] as? Bool) != true
        && (desktop[kCGSessionOnConsoleKey as String] as? Bool) == true
}

private func keyboardStateFile(_ folder: URL) -> URL { folder.appendingPathComponent("held-keys.json") }

private func readHeldKeys(_ folder: URL) throws -> [HeldKey] {
    let file = keyboardStateFile(folder)
    guard fileManager.fileExists(atPath: file.path) else { return [] }
    return try JSONDecoder().decode([HeldKey].self, from: Data(contentsOf: file))
}

private func writeHeldKeys(_ keys: [HeldKey], in folder: URL) throws {
    let file = keyboardStateFile(folder)
    if keys.isEmpty {
        if fileManager.fileExists(atPath: file.path) { try fileManager.removeItem(at: file) }
    } else {
        try JSONEncoder().encode(keys).write(to: file, options: .atomic)
    }
}

private func withKeyboardLock(_ folder: URL, wait: Bool = true, _ work: () throws -> Void) throws {
    let path = folder.appendingPathComponent("keyboard.lock").path
    let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw CommandError("Could not open the keyboard lock.") }
    defer { close(descriptor) }
    if flock(descriptor, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
        if !wait && errno == EWOULDBLOCK { return }
        throw CommandError("Could not lock the keyboard state.")
    }
    defer { flock(descriptor, LOCK_UN) }
    try work()
}

private func heldFlags(_ keys: [HeldKey]) -> CGEventFlags {
    keys.reduce(into: CGEventFlags()) { flags, key in
        if let flag = modifierFlags[key.code] { flags.insert(flag) }
    }
}

func heldKeyboardState(_ folder: URL) throws -> (codes: Set<CGKeyCode>, flags: CGEventFlags) {
    let keys = try readHeldKeys(folder)
    return (Set(keys.map(\.code)), heldFlags(keys))
}

private func heldEvent(_ code: CGKeyCode, down: Bool, remaining: [HeldKey]) throws -> CGEvent {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        throw CommandError("Could not create a held keyboard event.")
    }
    if modifierFlags[code] != nil { event.type = .flagsChanged }
    event.flags = heldFlags(remaining)
    event.setIntegerValueField(.eventSourceUserData, value: syntheticInputTag)
    return event
}

func holdKey(_ name: String?, in folder: URL, window: Window, check: () throws -> Void) throws {
    let code = try heldKeyCode(name)
    try withKeyboardLock(folder) {
        try check()
        guard keyboardDesktopAvailable() else {
            throw CommandError("An unlocked interactive desktop is required.", code: "desktop_locked")
        }
        try ensureForeground(window)
        var keys = try readHeldKeys(folder)
        if let existing = keys.first(where: { $0.code == code }) {
            guard existing.window == window.id, existing.pid == window.pid else {
                throw CommandError("Release the key from its previous window first.", code: "key_held")
            }
            return
        }
        guard !CGEventSource.keyState(.combinedSessionState, key: code) else {
            throw CommandError("The key is already down outside this session.", code: "key_already_down")
        }
        keys.append(HeldKey(code: code, window: window.id, pid: window.pid))
        let event = try heldEvent(code, down: true, remaining: keys)
        try writeHeldKeys(keys, in: folder)
        event.post(tap: .cghidEventTap)
    }
}

func releaseKey(_ name: String?, in folder: URL) throws {
    let code = try heldKeyCode(name)
    try releaseKeys(in: folder, wait: true) { $0.code == code }
}

func maintainHeldKeys(in folder: URL, stopping: Bool, wait: Bool = false) throws {
    guard fileManager.fileExists(atPath: keyboardStateFile(folder).path) else { return }
    if stopping || !keyboardDesktopAvailable() {
        try releaseKeys(in: folder, wait: wait) { _ in true }
    } else {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let window = windows().first { $0.pid == pid }
        try releaseKeys(in: folder, wait: wait) { $0.pid != pid || $0.window != window?.id }
    }
}

private func releaseKeys(in folder: URL, wait: Bool, where shouldRelease: (HeldKey) -> Bool) throws {
    try withKeyboardLock(folder, wait: wait) {
        var keys = try readHeldKeys(folder)
        for key in keys.reversed() where shouldRelease(key) {
            let remaining = keys.filter { $0.code != key.code }
            let event = try heldEvent(key.code, down: false, remaining: remaining)
            event.post(tap: .cghidEventTap)
            keys = remaining
            try writeHeldKeys(keys, in: folder)
        }
    }
}
