#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p bin
xcrun swiftc -swift-version 5 -O -framework AppKit -framework ApplicationServices \
    -framework CoreGraphics -framework ImageIO -framework Vision -framework CryptoKit \
    ./*.swift -o bin/acu-mac
ACU_HOME=$(mktemp -d "${TMPDIR:-/tmp}/acu-verify.XXXXXXXX")
export ACU_HOME
trap 'rm -f "$ACU_HOME/command.lock" "$ACU_HOME/replies.jsonl"; rmdir "$ACU_HOME"' EXIT
./bin/acu-mac doctor
./bin/acu-mac config show | grep -Eq '"capture_overlay"[[:space:]]*:[[:space:]]*false'
./bin/acu-mac config set --capture-overlay on
./bin/acu-mac config show | grep -Eq '"capture_overlay"[[:space:]]*:[[:space:]]*true'
./bin/acu-mac config set --capture-overlay off
rm -f "$ACU_HOME/config.json"
./bin/acu-mac mcp > "$ACU_HOME/replies.jsonl" <<'REQUESTS'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"verify","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"acu_snapshot","arguments":{}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"acu_session","arguments":{"action":"status"}}}
REQUESTS
xcrun swift - <<'SWIFT'
import Foundation
let home = ProcessInfo.processInfo.environment["ACU_HOME"]!
let lines = try String(contentsOfFile: home + "/replies.jsonl", encoding: .utf8).split(separator: "\n")
typealias Object = [String: Any]
let results = try lines.enumerated().map { index, line -> Object in
    let json = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! Object
    precondition(json["id"] as? Int == index + 1)
    return json["result"] as! Object
}
precondition(results.count == 4)
let info = results[0]["serverInfo"] as! Object
precondition(info["name"] as? String == "slidehand")
precondition(info["version"] as? String == "0.4.1")
let names = (results[1]["tools"] as! [Object]).compactMap { $0["name"] as? String }
precondition(names == ["acu_session","acu_windows","acu_snapshot","acu_batch"])
func payload(_ index: Int) throws -> Object {
    let item = (results[index]["content"] as! [Object])[0]
    return try JSONSerialization.jsonObject(with: Data((item["text"] as! String).utf8)) as! Object
}
let error = try payload(2)["error"] as! Object
let session = try payload(3)["session"] as! Object
precondition(error["code"] as? String == "no_active_session")
precondition(session["active"] as? Bool == false)
precondition(!FileManager.default.fileExists(atPath: home + "/session.json"))
print("PASS macOS MCP handshake, tools, session guard and inactive status")
SWIFT
