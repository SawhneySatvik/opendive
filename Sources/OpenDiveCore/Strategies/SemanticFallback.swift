import Foundation

/// Short wire format for small, fully observed forms in Adaptive mode.
/// The full rendered state, task, corrections, results and safety rules stay intact.
/// No ungrounded coordinates, free-form reasoning or unused geometry fields.
enum SemanticFallback {
    static let editHint = "Use open_app to open apps, press for buttons and set_value for fields and popups. Follow the requested order and recheck every requested value."
    private static let roles: Set<String> = [
        "AXStaticText", "AXTextField", "AXTextArea", "AXButton", "AXCheckBox", "AXSwitch",
        "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXSearchField", "AXCell"
    ]
    static func eligible(_ input: StrategyInput, task: String) -> Bool {
        let s = input.state
        guard task.utf8.count <= 512, input.corrections.isEmpty,
              input.notes.isEmpty || (input.editStep != nil && input.notes == [editHint]),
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

    static let fullHint = """

    Every action requires status "continue". Return "done" only with an empty actions array. \
    Moving an item to a group needs a single drag with element = source row ID, to_element = destination group ID. \
    Each ID comes from the current screen. Use null for unused slots. Keep the response short.
    """

    static let system = Prompts.platformRules + """

    JSON only. For actions ALWAYS use "continue", even for the final click. For example, if a button has ID 9999, \
    {"status":"continue","message":"","actions":[{"action":"press","element":9999,"text":null}]}
    Use current numeric IDs. For a checkbox or switch compare [on] or [off] to the goal. \
    Press once to change it, with text=null. Use set_value only on fields and popups, with a string even for numbers. \
    Follow the user's order even if the IDs are out of order. Keep the response short. \
    Batch independent edits in request order. Skip unchanged controls. Inspect after navigation. Never repeat completed actions. Use text for key, open_app or type. \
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

    /// The full semantic schema is used for navigation and complex states.
    /// Validate all IDs and argument types before translation. In particular,
    /// a fractional ID must never become a coordinate or a focused-field write.
    static func fullBatchValid(_ reply: JSONValue, state: DesktopState) -> Bool {
        guard case .object(let fields) = reply,
              Set(fields.keys).isSubset(of: ["thought", "status", "message", "actions"]),
              let status = reply["status"]?.stringValue, let actions = reply["actions"]?.arrayValue else { return false }
        if status != "continue" { return ["ask", "fail", "done"].contains(status) && actions.isEmpty }
        guard (1...5).contains(actions.count) else { return false }
        return actions.allSatisfy { action in
            guard case .object(let item) = action, let kind = item["action"]?.stringValue else { return false }
            let present = Set(item.compactMap { $0.value == .null ? nil : $0.key })
            let args = present.subtracting(["action"])
            for key in ["element", "to_element"] where present.contains(key) {
                guard case .number(let raw) = item[key], let id = Int(exactly: raw),
                      let e = state.element(ordinal: id), e.isEnabled, !e.isSecure else { return false }
            }
            for key in ["x", "y", "amount"] where present.contains(key) {
                guard case .number(let n) = item[key], n.isFinite else { return false }
            }
            for key in ["text", "key", "direction", "app"] where present.contains(key) {
                guard case .string = item[key] else { return false }
            }
            if present.contains("x") || present.contains("y") {
                guard let x = item["x"]?.doubleValue, let y = item["y"]?.doubleValue,
                      CoordinateConversion.display(containing: CGPoint(x: x, y: y), in: state.displays) != nil else { return false }
            }
            let element = item["element"]?.intValue.flatMap { state.element(ordinal: $0) }
            let positioned = args == ["element"] || args == ["x", "y"]
            switch kind {
            case "click", "double_click", "right_click": return positioned
            case "press", "focus": return args == ["element"]
            case "set_value": return args == ["element", "text"] && element?.actions.contains("AXSetValue") == true
            case "type":
                guard args == ["text"] || args == ["text", "element"] else { return false }
                let target = element ?? state.focusedElement
                return target?.isEditableText == true && target?.isEnabled == true && item["text"]?.stringValue?.isEmpty == false
            case "open_app":
                guard args == ["app"] || args == ["text"] else { return false }
                let name = item["app"]?.stringValue ?? item["text"]?.stringValue
                return name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            case "key":
                let key = args.subtracting(["amount"])
                guard key == ["key"] || key == ["text"] else { return false }
                return !present.contains("amount") || (1...20).contains(item["amount"]?.intValue ?? 0)
            case "drag": return args == ["element", "to_element"]
            case "wait":
                guard args.isSubset(of: ["amount"]) else { return false }
                let seconds = item["amount"]?.doubleValue ?? 1
                return (0.2...10).contains(seconds)
            case "scroll":
                let location = args.subtracting(["direction", "amount"])
                return (location.isEmpty || location == ["element"] || location == ["x", "y"]) &&
                    ["up", "down", "left", "right"].contains(item["direction"]?.stringValue ?? "") &&
                    (!present.contains("amount") || (1...20).contains(item["amount"]?.intValue ?? 0))
            default: return false
            }
        }
    }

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
