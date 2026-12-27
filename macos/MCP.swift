import Foundation
import CoreFoundation
import Darwin

private typealias Object = [String: Any]
private let tools: [Object] = {
    func tool(_ name: String, _ description: String, _ properties: Object,
              required: [String] = []) -> Object {
        let schema: Object = ["type": "object", "properties": properties,
                              "required": required, "additionalProperties": false]
        return ["name": name, "description": description, "inputSchema": schema]
    }
    let flag = ["type": "boolean"]
    let text = ["type": "string"]
    let action: Object = ["type": "string", "enum": ["start", "status", "stop"]]
    let window: Object = ["type": "integer", "minimum": 1]
    let row: Object = ["type": "array", "minItems": 1, "items": text]
    let steps: Object = ["type": "array", "minItems": 1, "maxItems": 24, "items": row]
    return [
        tool("acu_session", "Start or stop an authorized desktop task, or check status.",
             ["action": action], required: ["action"]),
        tool("acu_windows", "List visible windows in the active session.", [:]),
        tool("acu_snapshot", "Read Vision OCR rows first. Use find for labels, controls for Accessibility and delta for changes. Request include_image for visual or unresolved targets. Coordinates are window-local points.",
             ["window": window, "activate": flag, "controls": flag, "find": text,
              "delta": flag, "base_id": text, "local_ocr": flag, "include_image": flag]),
        tool("acu_batch", "Execute 1 to 24 CLI argument arrays. Use strings for every argument. Stops on error.",
             ["steps": steps], required: ["steps"])
    ]
}()

private let invalidArgs = CommandError("Invalid tool arguments.", code: "invalid_arguments")

private func snapshotArguments(_ values: Object) throws -> [String: String] {
    var result = ["llm": "true", "fast": "true"]
    for (key, value) in values {
        let name = key.replacingOccurrences(of: "_", with: "-")
        switch key {
        case "window":
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let id = UInt32(number.stringValue), id > 0 else { throw invalidArgs }
            result[name] = String(id)
        case "find", "base_id":
            guard let text = value as? String, !text.isEmpty else { throw invalidArgs }
            result[name] = text
        case "activate", "controls", "delta", "local_ocr", "include_image":
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw invalidArgs
            }
            if key == "controls" { result["fast"] = String(!number.boolValue) }
            else { result[name] = String(number.boolValue) }
        default: throw invalidArgs
        }
    }
    return result
}

private final class Connection {
    var initialized = false
    var owned: String?

    func stop() throws -> Object {
        clearOCRFrame()
        guard let id = owned, try readSession()?.id == id else {
            owned = nil
            return ["active": false]
        }
        let result = try stopSession()
        owned = nil
        return result
    }

    func call(_ name: String, _ args: Object) throws -> Object {
        try withDesktopLock {
            if name == "acu_session" {
                guard args.count == 1, let action = args["action"] as? String else { throw invalidArgs }
                switch action {
                case "status":
                    var state = try sessionStatus()
                    state["owned"] = owned != nil && owned == (state["session_id"] as? String)
                    return ["session": state]
                case "stop": return ["session": try stop()]
                case "start":
                    let state = try sessionStatus()
                    if state["active"] as? Bool == true {
                        guard let current = owned, current == (state["session_id"] as? String) else {
                            throw CommandError("Another client controls this session.", code: "session_in_use")
                        }
                        return ["session": state]
                    }
                    let started = try startSession([:])
                    owned = started["session_id"] as? String
                    return ["session": started]
                default: throw invalidArgs
                }
            }
            guard let id = owned, let active = try readSession(), active.id == id else {
                throw CommandError("Start a session on this connection.", code: "no_active_session")
            }
            let record = try requireSession()
            try mark("activity", in: sessionFolder(record))
            switch name {
            case "acu_windows" where args.isEmpty: return ["windows": windows().map(\.json)]
            case "acu_snapshot": return try observeWindow(snapshotArguments(args), record: record)
            case "acu_batch":
                guard args.count == 1, let rows = args["steps"] as? [[String]] else { throw invalidArgs }
                return try executeBatch(rows, record: record, fromMCP: true)
            default: throw invalidArgs
            }
        }
    }

    func reply(_ request: Object) throws -> Object? {
        let id: Any = request["id"] ?? NSNull()
        func failure(_ code: Int, _ message: String) -> Object {
            let error: Object = ["code": code, "message": message]
            return ["jsonrpc": "2.0", "id": id, "error": error]
        }
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String
            else { return failure(-32600, "Invalid request") }
        guard request["id"] != nil else { return nil }
        if !(id is String) {
            guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  Int64(number.stringValue) != nil else { return failure(-32600, "Invalid request ID") }
        }
        let params = request["params"] as? Object ?? [:]
        let result: Object
        switch method {
        case "initialize" where !initialized:
            guard let version = params["protocolVersion"] as? String else {
                return failure(-32602, "Missing protocolVersion")
            }
            let supported = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
            let capabilities: Object = ["tools": Object()]
            result = ["protocolVersion": supported.contains(version) ? version : "2025-11-25",
                      "serverInfo": ["name": "slidehand", "version": acuVersion],
                      "capabilities": capabilities]
            initialized = true
        case "ping": result = [:]
        case _ where !initialized: return failure(-32002, "Initialize first")
        case "tools/list": result = ["tools": tools]
        case "tools/call":
            guard let name = params["name"] as? String, tools.contains(where: { $0["name"] as? String == name }),
                  let args = (params["arguments"] ?? Object()) as? Object else {
                return failure(-32602, "Invalid tool call")
            }
            var payload: Object
            do {
                payload = try call(name, args)
                payload["ok"] = true
            } catch { payload = commandFailure(error) }
            let data = try JSONSerialization.data(withJSONObject: payload)
            result = ["isError": payload["ok"] as? Bool != true,
                      "content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
        default: return failure(-32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }
}

func runMCP() throws {
    signal(SIGPIPE, SIG_IGN)
    let connection = Connection()
    defer {
        if connection.owned != nil {
            _ = try? withDesktopLock { try connection.stop() }
        }
    }
    var line = Data()
    let input = FileHandle.standardInput
    while true {
        let chunk = input.availableData
        if chunk.isEmpty { return }
        for byte in chunk {
            if byte != 10 {
                guard line.count < 1_048_576 else { return }
                line.append(byte)
                continue
            }
            try autoreleasepool {
                defer { line.removeAll(keepingCapacity: true) }
                let reply: Object?
                if let request = (try? JSONSerialization.jsonObject(with: line)) as? Object {
                    reply = try connection.reply(request)
                } else {
                    let error: Object = ["code": -32700, "message": "Parse error"]
                    reply = ["jsonrpc": "2.0", "id": NSNull(), "error": error]
                }
                if let reply {
                    var data = try JSONSerialization.data(withJSONObject: reply)
                    data.append(10)
                    try FileHandle.standardOutput.write(contentsOf: data)
                }
            }
        }
    }
}
