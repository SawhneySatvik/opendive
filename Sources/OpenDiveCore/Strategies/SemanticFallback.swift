import Foundation

/// Short wire format for small, fully observed forms in Adaptive mode.
/// The full rendered state, task, corrections, results and safety rules stay intact.
/// No ungrounded coordinates, free-form reasoning or unused geometry fields.
enum SemanticFallback {
    private static let roles: Set<String> = [
        "AXStaticText", "AXTextField", "AXTextArea", "AXButton", "AXCheckBox", "AXSwitch",
        "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXSearchField", "AXCell"
    ]
    static func eligible(_ input: StrategyInput, task: String) -> Bool {
        let s = input.state
        guard task.utf8.count <= 512, input.corrections.isEmpty, input.notes.isEmpty,
              s.accessibilityComplete, s.ocr.isEmpty, s.windows.count == 1,
              let window = s.focusedWindow, window.isFocused, !window.isModal, window.appPID == s.frontmostApp?.pid,
              (1...24).contains(s.elements.count), s.elements.contains(where: { $0.isActionable }),
              !input.outcomes.contains(where: { !$0.succeeded }),
              IntentParser.match(task, #"\b(drag|drop|scroll|swipe|zoom|annotate|coordinate|wait)\b"#) == nil else { return false }
        return s.elements.allSatisfy {
            $0.window == 0 && $0.pid == window.appPID && roles.contains($0.role) && !$0.isSecure &&
            !$0.displayName.isEmpty && $0.displayName.count <= 70 && ($0.value?.count ?? 0) <= 80
        }
    }

    static let system = Prompts.platformRules + """

    JSON only. For actions ALWAYS use "continue", even for the final click. For example, if a button has ID 9999, \
    {"status":"continue","message":"","actions":[{"action":"press","element":9999,"text":null}]}
    Use current numeric IDs. Press toggles and buttons. Use set_value with element and text for fields and popups. \
    Batch independent edits. Inspect after navigation. Never repeat completed actions. Use text for key, open_app or type. \
    With actions:[] use "done" after checking the result, "ask" for missing details, or "fail" if blocked.
    """

    static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["status", "message", "actions"],
        "properties": [
            "status": ["type": "string", "enum": ["continue", "done", "ask", "fail"]],
            "message": ["type": "string"],
            "actions": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["action", "element", "text"],
                "properties": [
                    "action": ["type": "string", "enum": ["press", "click", "double_click", "right_click", "focus",
                                                          "set_value", "type", "key", "open_app"]],
                    "element": ["type": ["integer", "null"]], "text": ["type": ["string", "null"]]
                ]
            ]]
        ]
    ]

    /// Some JSON-object providers omit unused null slots or quote integer IDs.
    /// Canonicalize representation only. Never invent a target, action or status.
    static func canonical(_ raw: JSONValue, state: DesktopState) -> JSONValue? {
        guard case .object(var reply) = raw, Set(reply.keys).isSubset(of: ["status", "message", "actions"]),
              let actions = reply["actions"]?.arrayValue, actions.count <= 5 else { return nil }
        if (reply["message"] == nil || reply["message"] == .null) && reply["status"] == .string("continue") { reply["message"] = .string("") }
        var batch: [JSONValue] = []
        for item in actions {
            guard case .object(var action) = item else { return nil }
            if case .string(let id) = action["element"] {
                guard let n = Int(id), String(n) == id, state.element(ordinal: n) != nil else { return nil }
                action["element"] = .number(Double(n))
            }
            if action["element"] == nil, ["open_app", "key"].contains(action["action"]?.stringValue ?? "") {
                action["element"] = .null
            }
            if action["text"] == nil { action["text"] = .null }
            batch.append(.object(action))
        }
        reply["actions"] = .array(batch)
        let normalized = JSONValue.object(reply)
        guard valid(normalized, state: state) else { return nil }
        return normalized
    }

    /// JSON-object endpoints need the same validation as schema endpoints.
    /// Reject the entire batch before translating any part of it.
    static func valid(_ reply: JSONValue, state: DesktopState) -> Bool {
        guard let status = reply["status"]?.stringValue, reply["message"]?.stringValue != nil,
              let actions = reply["actions"]?.arrayValue else { return false }
        if status != "continue" { return ["ask", "fail", "done"].contains(status) && actions.isEmpty }
        guard (1...5).contains(actions.count) else { return false }
        return actions.allSatisfy { item in
            guard case .object(let fields) = item, Set(fields.keys) == ["action", "element", "text"],
                  let kind = item["action"]?.stringValue else { return false }
            let e: UIElementSnapshot?
            if item["element"] == .null { e = nil }
            else {
                guard case .number(let ordinal) = item["element"], let id = Int(exactly: ordinal),
                      let target = state.element(ordinal: id), target.isEnabled, !target.isSecure else { return false }
                e = target
            }
            let text = item["text"]?.stringValue
            switch kind {
            case "press", "click", "double_click", "right_click", "focus":
                return e?.isActionable == true && (item["text"] == .null || text == "")
            case "set_value": return e?.actions.contains("AXSetValue") == true && text != nil
            case "type": return (e ?? state.focusedElement)?.isEditableText == true && text?.isEmpty == false
            case "key": return e == nil && KeyCombo.parse(text ?? "")?.isValid == true
            case "open_app": return e == nil && text?.isEmpty == false
            default: return false
            }
        }
    }
}
