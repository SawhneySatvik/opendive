import Foundation

/// Which agent architecture handles a task.
public enum Architecture: String, Codable, Sendable, CaseIterable, Identifiable {
    /// E: route every step among rules, semantic models and visual models.
    case adaptive
    /// Rules only: intent parser + accessibility matching; no model calls.
    case deterministic
    /// B: accessibility/OCR text state → structured model → element actions.
    case semantic
    /// C: a planner model decomposes; steps are grounded by rules or an executor model.
    case plannerExecutor
    /// A/D: screenshot-driven native computer-use model.
    case computerUse

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .adaptive: return "Adaptive"
        case .deterministic: return "Rules only"
        case .semantic: return "Semantic"
        case .plannerExecutor: return "Planner + executor"
        case .computerUse: return "Computer use (vision)"
        }
    }
    public var summary: String {
        switch self {
        case .adaptive: return "Picks the fastest reliable route per step: rules, a text model over the accessibility tree, or a vision model."
        case .deterministic: return "Parses simple commands and acts through accessibility. Instant, free, no model."
        case .semantic: return "Sends a compact text description of the interface to a model that names elements to act on."
        case .plannerExecutor: return "A planner breaks the task into steps; each step is grounded by rules or an executor model."
        case .computerUse: return "Sends screenshots to a native computer-use model that acts with coordinates."
        }
    }
}

/// Where actions land. The sandbox is a simulated desktop with sample files. The user’s own apps are unaffected.
public enum ControlTarget: String, Codable, Sendable, CaseIterable { case sandbox, live }

public struct ModelRef: Codable, Sendable, Hashable, CustomStringConvertible {
    public var provider: String
    public var model: String
    public init(provider: String, model: String) { self.provider = provider; self.model = model }
    public var description: String { "\(provider)/\(model)" }
}

public enum ModelRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case computerUse, semantic, planner, localVision
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .computerUse: return "Computer use"
        case .semantic: return "Semantic actions"
        case .planner: return "Planner"
        case .localVision: return "Local vision"
        }
    }
    public var help: String {
        switch self {
        case .computerUse: return "A native computer-use model that sees screenshots and acts with coordinates (Claude or OpenAI)."
        case .semantic: return "Any model with structured output. Reads the accessibility tree and names elements to act on."
        case .planner: return "Breaks multi-step tasks into short steps. Can be a small, fast model."
        case .localVision: return "A vision-capable model on a local server (e.g. Ollama) for apps without accessibility."
        }
    }
}

public struct RoleAssignments: Codable, Sendable, Hashable {
    public var computerUse: ModelRef?
    public var semantic: ModelRef?
    public var planner: ModelRef?
    public var localVision: ModelRef?
    public init() {}

    enum CodingKeys: String, CodingKey { case computerUse, semantic, planner, localVision }
    /// Encodes unassigned roles as explicit nulls so "cleared" survives the defaults merge.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(computerUse, forKey: .computerUse)
        try c.encode(semantic, forKey: .semantic)
        try c.encode(planner, forKey: .planner)
        try c.encode(localVision, forKey: .localVision)
    }

    public subscript(_ r: ModelRole) -> ModelRef? {
        get {
            switch r {
            case .computerUse: return computerUse
            case .semantic: return semantic
            case .planner: return planner
            case .localVision: return localVision
            }
        }
        set {
            switch r {
            case .computerUse: computerUse = newValue
            case .semantic: semantic = newValue
            case .planner: planner = newValue
            case .localVision: localVision = newValue
            }
        }
    }
}

public struct PrivacySettings: Codable, Sendable, Hashable {
    /// Never send anything off this Mac: remote providers are disabled.
    public var localOnly = false
    /// Allow screenshots to be sent to remote providers (otherwise vision routes run locally or not at all).
    public var allowRemoteScreenshots = true
    public var tracePrivacy: TracePrivacy = .redacted
    /// Persist task traces (structure/timings; redacted by default). Off by default.
    public var keepTraces = false
    /// Opt in to saving recent instructions in the user's login Keychain.
    public var keepHistory = false
    public var traceRetentionDays = 7
    public init() {}
}

public struct SafetySettings: Codable, Sendable, Hashable {
    public var defaultMode: InteractionMode = .copilot
    /// Sandbox until the user explicitly switches to live control.
    public var target: ControlTarget = .sandbox
    /// Apps the agent may act in when live. Empty + `allowAllApps == false` means "ask per task".
    public var allowedApps: [String] = ["TextEdit", "Notes", "Finder", "Calculator", "Reminders", "Preview"]
    public var allowAllApps = false
    /// Terminal-like apps stay blocked unless explicitly enabled (no shell by default).
    public var allowShellApps = false
    public var confirmationThreshold: RiskLevel = .high
    public var confirmationTimeoutSeconds: Double = 60
    public var maxActionsPerTask = 60
    public var maxStepsPerTask = 25
    /// The user's own mouse/keyboard input pauses the agent.
    public var pauseOnUserInput = true
    public var pointerTolerance = 6.0
    public var previewForms = false
    /// Pressing Escape twice within a second stops the agent.
    public var doubleEscapeStops = true
    public init() {}
}

public struct BudgetSettings: Codable, Sendable, Hashable {
    public var perTaskUSD = 0.50
    public var dailyUSD = 5.0
    public var monthlyUSD = 50.0
    /// Charged against limits for remote calls whose price is unknown (conservative).
    public var unknownPriceEstimateUSD = 0.02
    public init() {}
    public var limits: SpendLimits {
        SpendLimits(perTaskUSD: perTaskUSD, dailyUSD: dailyUSD, monthlyUSD: monthlyUSD, unknownPriceEstimateUSD: unknownPriceEstimateUSD)
    }
}

public struct VoiceSettings: Codable, Sendable, Hashable {
    public var enabled = true
    public var locale = "en-US"
    /// Hold the talk key to speak (true) or toggle (false).
    public var holdToTalk = true
    /// Show the parsed plan from a stable partial transcript while you are still speaking
    /// (speculative interpretation; nothing executes until the utterance is final).
    public var liveInterpretation = true
    /// Speaking while the agent acts interrupts it ("stop", "wait", or a correction).
    public var bargeIn = true
    public var handsFreeSeconds = 120
    public var speakReplies = false
    /// Who transcribes push-to-talk speech and speaks replies. `.onDevice` never leaves the Mac;
    /// `.sarvam` sends each clip (at most 29 s, from memory) to Sarvam AI and is refused under Local-only.
    public var provider: VoiceProvider = .onDevice
    /// Saaras language code; "unknown" detects the language automatically.
    public var sarvamLanguage = "unknown"
    /// Bulbul v3 voice and language for spoken replies.
    public var sarvamSpeaker = "shubh"
    public var sarvamReplyLanguage = "en-IN"
    public init() {}
}

public enum VoiceProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case onDevice, sarvam
    public var id: String { rawValue }
    public var title: String { self == .onDevice ? "On this Mac" : "Sarvam AI" }
}

public struct HotkeySettings: Codable, Sendable, Hashable {
    public var summon = "option+space"
    public var pushToTalk = "option+shift+space"
    public var emergencyStop = "control+option+command+period"
    public init() {}
}

public enum AccentTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case aurora, ocean, ember, mono
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum CursorStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case comet, orb, arrow
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum PanelPlacement: String, Codable, Sendable, CaseIterable, Identifiable {
    case top, center, bottom
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum AppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public struct AppearanceSettings: Codable, Sendable, Hashable {
    /// Keep OpenDive reachable from the Dock when its menu extra is hidden.
    public var showInMenuBar = true
    public var theme: AccentTheme = .aurora
    public var mode: AppearanceMode = .system
    public var cursorStyle: CursorStyle = .comet
    /// Multiplier for UI animation durations (0.5 = snappier, 1.5 = calmer).
    public var animationSpeed = 1.0
    /// Reduce motion even if the system setting is off.
    public var reduceMotion = false
    /// Soft animated glow around the screen edge while the agent is in control.
    public var screenGlow = true
    public var showReasoning = true
    public var showLatencyChips = true
    public var panelPlacement: PanelPlacement = .top
    public var panelWidth = 680.0
    public init() {}
}

public struct ExecutionSettings: Codable, Sendable, Hashable {
    public var architecture: Architecture = .adaptive
    public var cursorSpeed: CursorMotion.Speed = .balanced
    public var maxBatchSize = 4
    public var settleDetection = true
    /// Revalidate targets before each action. Can be disabled only for research ablations.
    public var revalidateFreshness = true
    /// Router exchange rate: milliseconds a user would wait to save one dollar.
    public var msPerUSD = 300_000.0
    public var screenshotLongEdge = 1440
    public var autoAttachFrame = true
    /// Run OCR when the accessibility tree is sparse.
    public var ocrFallback = true
    public var compactActions = false
    public init() {}
}

public struct ResearchSettings: Codable, Sendable, Hashable {
    public var inspector = false
    public var showRouteScores = true
    public var captureFPS = 30
    public init() {}
}

/// All user settings. Stored as JSON (no secrets: API keys live only in the Keychain).
public struct OpenDiveSettings: Codable, Sendable, Hashable {
    public var schemaVersion = 1
    public var onboardingComplete = false
    public var providers: [ProviderEntry] = ProviderEntry.presets
    public var roles = RoleAssignments.defaults
    public var privacy = PrivacySettings()
    public var safety = SafetySettings()
    public var budget = BudgetSettings()
    public var voice = VoiceSettings()

    /// A pending voice request must never cross a provider or privacy boundary.
    public func cancelsVoiceSession(comparedTo old: Self) -> Bool {
        (!voice.enabled && old.voice.enabled) || voice.provider != old.voice.provider
            || (privacy.localOnly && !old.privacy.localOnly && old.voice.provider == .sarvam)
    }
    public var hotkeys = HotkeySettings()
    public var appearance = AppearanceSettings()
    public var execution = ExecutionSettings()
    public var research = ResearchSettings()
    public init() {}

    public func provider(_ id: String) -> ProviderEntry? { providers.first { $0.id == id } }

    /// Decodes settings written by any earlier version: missing keys take defaults, unknown keys
    /// are ignored (the file is deep-merged over the defaults before decoding).
    public static func decode(_ data: Data) throws -> OpenDiveSettings {
        let defaults = try JSONValue.parse(JSONEncoder().encode(OpenDiveSettings()))
        let stored = try JSONValue.parse(data)
        // A role the user cleared is stored as an explicit null, which replaces the default.
        var merged = defaults.merging(stored)
        // Provider list: keep stored entries, add any new presets by id.
        if case .array(let stored)? = stored["providers"], case .array(let presets)? = defaults["providers"] {
            let ids = Set(stored.compactMap { $0["id"]?.stringValue })
            let presetsByID = Dictionary(presets.compactMap { p in p["id"]?.stringValue.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
            let upgraded = stored.map { s -> JSONValue in
                guard let id = s["id"]?.stringValue, let p = presetsByID[id] else { return s }
                return p.merging(s)
            }
            merged = merged.setting("providers", .array(upgraded + presets.filter { !ids.contains($0["id"]?.stringValue ?? "") }))
        }
        return try JSONDecoder().decode(OpenDiveSettings.self, from: merged.serialized())
    }

    public func encoded() throws -> Data {
        for p in providers where p.kind != .appleOnDevice {
            for value in [p.baseURL, p.trustedServerURL].compactMap({ $0 }) where !value.isEmpty {
                guard let u = URLComponents(string: value), u.user == nil, u.password == nil,
                      u.query == nil, u.fragment == nil else {
                    throw PlatformError("Remove credentials and query parameters from the provider URL before saving.")
                }
            }
        }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }
}

extension JSONValue {
    /// Deep merge: objects merge recursively; any other value in `other` replaces this one.
    func merging(_ other: JSONValue) -> JSONValue {
        guard case .object(var a) = self, case .object(let b) = other else { return other }
        for (k, v) in b { a[k] = a[k].map { $0.merging(v) } ?? v }
        return .object(a)
    }

    func setting(_ key: String, _ value: JSONValue) -> JSONValue {
        guard case .object(var o) = self else { return self }
        o[key] = value
        return .object(o)
    }
}

/// Reads and writes settings atomically with owner-only permissions.
public final class SettingsStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL = SettingsStore.defaultDirectory.appendingPathComponent("settings.json")) { self.url = url }

    /// `~/Library/Application Support/OpenDive`, or `$OPENDIVE_HOME` (tests, snapshots, isolated runs).
    public static var defaultDirectory: URL {
        if let h = ProcessInfo.processInfo.environment["OPENDIVE_HOME"], !h.isEmpty { return URL(fileURLWithPath: h, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("OpenDive", isDirectory: true)
    }

    public func load() -> OpenDiveSettings {
        lock.withLock {
            guard let d = try? Data(contentsOf: url) else { return OpenDiveSettings() }
            return (try? OpenDiveSettings.decode(d)) ?? OpenDiveSettings()
        }
    }

    public func save(_ s: OpenDiveSettings) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try s.encoded().write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
