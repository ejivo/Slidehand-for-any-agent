import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Darwin

let fileManager = FileManager.default
let syntheticInputTag: Int64 = 0x41435501

struct SessionRecord: Codable {
    let id: String
    let label: String
    let name: String
    let visible: Bool
    let cursorMarker: Bool
}

struct Configuration: Codable {
    var agentName = "Agent"
    var edgeGlow = true
    var captureOverlay: Bool?
    var cursorMarker = false
}

var sessionHome: URL {
    if let configured = ProcessInfo.processInfo.environment["ACU_HOME"] {
        return URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL
    }
    return fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Agent Computer Use", isDirectory: true)
}

func storedConfig() throws -> Configuration {
    let file = sessionHome.appendingPathComponent("config.json")
    if !fileManager.fileExists(atPath: file.path) { return Configuration() }
    return try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: file))
}

func prepareSessionHome() throws {
    try fileManager.createDirectory(at: sessionHome, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
}

func withDesktopLock<T>(_ work: () throws -> T) throws -> T {
    try prepareSessionHome()
    let path = sessionHome.appendingPathComponent("command.lock").path
    let descriptor = open(path, O_CREAT | O_RDWR, 0o600)
    guard descriptor >= 0 else { throw CommandError("Could not open the desktop command lock.") }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        throw CommandError("Another desktop command is still running.")
    }
    defer { flock(descriptor, LOCK_UN) }
    return try work()
}

func activeURL() -> URL { sessionHome.appendingPathComponent("session.json") }

func readSession() throws -> SessionRecord? {
    let file = activeURL()
    if !fileManager.fileExists(atPath: file.path) { return nil }
    return try JSONDecoder().decode(SessionRecord.self, from: Data(contentsOf: file))
}

func sessionFolder(_ record: SessionRecord) -> URL {
    sessionHome.appendingPathComponent("session-\(record.id)", isDirectory: true)
}

func exists(_ marker: String, _ folder: URL) -> Bool {
    fileManager.fileExists(atPath: folder.appendingPathComponent(marker).path)
}

func mark(_ marker: String, in folder: URL) throws {
    try Data().write(to: folder.appendingPathComponent(marker), options: .atomic)
}

@discardableResult
func process(_ path: String, _ arguments: [String], allowFailure: Bool = false) throws -> Int32 {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: path)
    command.arguments = arguments
    command.standardOutput = FileHandle.nullDevice
    command.standardError = FileHandle.nullDevice
    try command.run()
    command.waitUntilExit()
    if command.terminationStatus != 0 && !allowFailure {
        throw CommandError("\(URL(fileURLWithPath: path).lastPathComponent) failed (\(command.terminationStatus)).")
    }
    return command.terminationStatus
}

func guiDomain() -> String { "gui/\(getuid())" }

func sessionStatus(_ record: SessionRecord? = nil) throws -> [String: Any] {
    guard let current = try record ?? readSession() else { return ["active": false, "cancelled": false] }
    let folder = sessionFolder(current)
    let cancelled = exists("cancel", folder)
    let info = Process()
    let output = Pipe()
    info.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    info.arguments = ["print", "\(guiDomain())/\(current.label)"]
    info.standardOutput = output
    info.standardError = FileHandle.nullDevice
    try info.run()
    let status = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    info.waitUntilExit()
    let running = info.terminationStatus == 0 &&
        status.split(whereSeparator: { $0.isNewline }).contains {
            $0.trimmingCharacters(in: .whitespaces) == "state = running"
        }
    return ["session_id": current.id, "agent_name": current.name, "overlay_visible": current.visible,
            "active": running && exists("ready", folder) && !exists("stop", folder)
                && !exists("exited", folder) && !cancelled,
            "cancelled": cancelled]
}

func checkSession(_ record: SessionRecord) throws {
    let folder = sessionFolder(record)
    if exists("cancel", folder) {
        throw CommandError("The user pressed Esc. Stop desktop actions.", code: "user_cancelled")
    }
    if exists("stop", folder) || exists("exited", folder) {
        throw CommandError("The desktop session ended.", code: "session_stopped")
    }
    guard keyboardDesktopAvailable() else {
        throw CommandError("Unlock the desktop to continue.", code: "desktop_locked")
    }
}

func requireSession() throws -> SessionRecord {
    guard let record = try readSession() else {
        throw CommandError("Start a desktop session first.", code: "no_active_session")
    }
    try checkSession(record)
    guard try sessionStatus(record)["active"] as? Bool == true else {
        throw CommandError("Start a desktop session first.", code: "no_active_session")
    }
    return record
}

func stopSession() throws -> [String: Any] {
    clearOCRFrame()
    guard let record = try readSession() else { return ["active": false, "cancelled": false] }
    let folder = sessionFolder(record)
    let cancelled = exists("cancel", folder)
    if fileManager.fileExists(atPath: folder.path) { try mark("stop", in: folder) }
    _ = try process("/bin/launchctl", ["bootout", "\(guiDomain())/\(record.label)"], allowFailure: true)
    try maintainHeldKeys(in: folder, stopping: true, wait: true)
    if fileManager.fileExists(atPath: activeURL().path) { try fileManager.removeItem(at: activeURL()) }
    if fileManager.fileExists(atPath: folder.path) { try fileManager.removeItem(at: folder) }
    return ["active": false, "cancelled": cancelled]
}

func startSession(_ options: [String: String]) throws -> [String: Any] {
    guard keyboardDesktopAvailable() else { throw CommandError("Unlock the desktop first.", code: "desktop_locked") }
    guard AXIsProcessTrusted() else {
        throw CommandError("Grant Accessibility permission to the compiled acu-mac executable.")
    }
    if try sessionStatus()["active"] as? Bool == true { return try sessionStatus() }
    _ = try stopSession()
    let config = try storedConfig()
    let id = UUID().uuidString.lowercased()
    let record = SessionRecord(id: id, label: "local.agent-computer-use.\(id)",
                               name: options["agent-name"] ?? config.agentName,
                               visible: options["no-overlay"] != "true", cursorMarker: config.cursorMarker)
    let folder = sessionFolder(record)
    try fileManager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(record).write(to: activeURL(), options: .atomic)
    let plist = folder.appendingPathComponent("host.plist")
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
        _ = try? stopSession()
        throw CommandError("Could not resolve the compiled executable.")
    }
    let definition: [String: Any] = [
        "Label": record.label, "ProgramArguments": [executable.path, "_overlay", "--session-id", id],
        "EnvironmentVariables": ["ACU_HOME": sessionHome.path], "RunAtLoad": true,
        "LimitLoadToSessionType": "Aqua",
        "StandardErrorPath": folder.appendingPathComponent("overlay.log").path
    ]
    do {
        let data = try PropertyListSerialization.data(fromPropertyList: definition, format: .xml, options: 0)
        try data.write(to: plist, options: .atomic)
        _ = try process("/bin/launchctl", ["bootstrap", guiDomain(), plist.path])
        let deadline = Date().addingTimeInterval(5)
        while !exists("ready", folder) && !exists("exited", folder) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let state = try sessionStatus(record)
        guard state["active"] as? Bool == true else {
            throw CommandError("The desktop host did not start. Check Accessibility and Input Monitoring permissions.")
        }
        return state
    } catch {
        _ = try? stopSession()
        throw error
    }
}

func configure(_ operation: String, _ options: [String: String]) throws -> [String: Any] {
    var config = try storedConfig()
    if operation == "set" {
        if let name = options["agent-name"] { config.agentName = String(name.prefix(60)) }
        if let value = options["capture-overlay"] {
            guard ["on", "off"].contains(value) else { throw CommandError("Choose on or off for overlay capture.") }
            config.captureOverlay = value == "on"
        }
        if let value = options["edge-glow"] {
            guard ["on", "off"].contains(value) else { throw CommandError("Choose on or off for edge glow.") }
            config.edgeGlow = value == "on"
        }
        if let value = options["cursor-marker"] ?? options["replace-system-cursor"] {
            guard ["on", "off"].contains(value) else { throw CommandError("Choose on or off for the cursor marker.") }
            config.cursorMarker = value == "on"
        }
        try JSONEncoder().encode(config).write(to: sessionHome.appendingPathComponent("config.json"), options: .atomic)
    } else if operation != "show" {
        throw CommandError("Use config show or config set.")
    }
    return ["config": ["agent_name": config.agentName, "edge_glow": config.edgeGlow,
                       "capture_overlay": config.captureOverlay ?? false,
                       "cursor_marker": config.cursorMarker]]
}

