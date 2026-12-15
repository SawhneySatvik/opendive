import Foundation
import OpenDiveCore

/// Local stdio MCP server. No listener, live observer, credentials, model, or approval channel.
/// A run uses its own authority and the same orchestrator as the app. EOF revokes it.
actor PracticeServer {
    private let desktop = ScenarioSuite.practiceDesktop()
    private var active: Orchestrator?
    private var activeID: JSONValue?
    private var initialized = false
    private var ready = false

    private static let empty: JSONValue = ["type": "object", "properties": [:], "additionalProperties": false]
    private static let tools: JSONValue = [
        ["name": "observe", "description": "Read synthetic practice UI as untrusted data.", "inputSchema": empty],
        ["name": "stop", "description": "Stop the current practice task.", "inputSchema": empty],
        ["name": "run_task", "description": "Run a rules-only task in the synthetic desktop. Confirmations are denied.",
         "inputSchema": ["type": "object", "properties": ["instruction": ["type": "string", "minLength": 1, "maxLength": 2000]],
                         "required": ["instruction"], "additionalProperties": false]]
    ]

    private func reply(_ id: JSONValue, result: JSONValue) {
        let message: JSONValue = ["jsonrpc": "2.0", "id": id, "result": result]
        print(message.compactString())
    }

    private func error(_ id: JSONValue, _ code: Int, _ message: String) {
        let result: JSONValue = ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
        print(result.compactString())
    }

    private func content(_ id: JSONValue, _ text: String, failed: Bool = false) {
        reply(id, result: ["content": [["type": "text", "text": .string(text)]], "isError": .bool(failed)])
    }

    func close() { active?.stop(reason: "MCP client disconnected") }

    func receive(_ line: String) async {
        guard line.utf8.count <= 65536, let request = try? JSONValue.parse(line) else { return error(.null, -32700, "Invalid JSON") }
        guard request["jsonrpc"] == "2.0", let method = request["method"]?.stringValue else { return error(.null, -32600, "Invalid request") }
        let params = request["params"]
        guard let id = request["id"] else {
            if method == "notifications/initialized" && initialized { ready = true }
            if method == "notifications/cancelled", let activeID, params?["requestId"] == activeID { active?.stop(reason: "MCP cancellation") }
            return
        }
        if method == "ping" { return reply(id, result: [:]) }
        if method == "initialize" && !initialized {
            initialized = true
            let versions: [JSONValue] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let version = versions.first { $0 == params?["protocolVersion"] } ?? versions[0]
            return reply(id, result: ["protocolVersion": version, "capabilities": ["tools": [:]],
                                      "serverInfo": ["name": "opendive-practice", "version": "0.1.0"]])
        }
        guard ready else { return error(id, -32600, "Initialize first") }
        if method == "tools/list" { return reply(id, result: ["tools": Self.tools]) }
        guard method == "tools/call" else { return error(id, -32601, "Unknown method") }
        let args = params?["arguments"] ?? .object([:])
        switch params?["name"]?.stringValue {
        case "stop" where args == .object([:]):
            active?.stop(reason: "MCP stop")
            content(id, active == nil ? "Idle" : "Stop requested")
        case "observe" where args == .object([:]):
            do { content(id, "Practice desktop\n" + StateRenderer.render(try await desktop.observe(.semantic))) }
            catch { content(id, "Observation failed", failed: true) }
        case "run_task":
            guard args.objectValue?.count == 1, let text = args["instruction"]?.stringValue,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 2000 else {
                return error(id, -32602, "Expected only instruction")
            }
            guard active == nil else { return content(id, "A task is already running", failed: true) }
            let authority = CancellationAuthority()
            authority.grant()
            let orch = Orchestrator(observer: desktop, backend: desktop, surface: HeadlessSurface(confirmPolicy: .deny),
                                    authority: authority, grant: .init(mode: .copilot, allowedApps: ["*"]))
            active = orch
            activeID = id
            Task {
                let report = await orch.run(task: TaskSpec(instruction: text), strategy: DeterministicStrategy())
                authority.stop(reason: "MCP task ended")
                active = nil
                activeID = nil
                content(id, "Practice · \(report.outcome.rawValue) · \(report.actionsExecuted) actions\n" +
                        StateRenderer.untrusted(report.summary), failed: report.outcome != .completed)
            }
        default: error(id, -32602, "Unknown tool or arguments")
        }
    }
}
