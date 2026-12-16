import Testing
import Foundation
@testable import OpenDiveCore

@Suite("Settings, registry & spending")
struct ConfigurationTests {
    @Test func neverSaveCredentialsInEndpointFields() {
        var s = OpenDiveSettings()
        s.providers[0].baseURL = "https://user:pass@example.com"
        #expect(throws: PlatformError.self) { try s.encoded() }
        s.providers[0].baseURL = "https://example.com"
        s.providers[0].trustedServerURL = "https://example.com/v1?api_key=test"
        #expect(throws: PlatformError.self) { try s.encoded() }
    }

    @Test func menuBarPreferenceSurvivesAnUpgradeAndRelaunch() throws {
        var settings = try OpenDiveSettings.decode(Data(#"{"appearance":{"panelWidth":610}}"#.utf8))
        #expect(settings.appearance.showInMenuBar)
        #expect(settings.appearance.panelWidth == 610)
        settings.appearance.showInMenuBar = false
        let reopened = try OpenDiveSettings.decode(settings.encoded())
        #expect(!reopened.appearance.showInMenuBar)
    }

    @Test func safeDefaultsAndLANTrust() throws {
        var s = try OpenDiveSettings.decode(Data("{}".utf8))
        #expect(!s.voice.speakReplies && !s.privacy.keepHistory && !s.safety.previewForms && !s.execution.compactActions)
        #expect(s.voice.handsFreeSeconds == 120 && s.safety.pointerTolerance == 6)
        let i = try #require(s.providers.firstIndex { $0.id == "vllm" })
        #expect(!s.providers[i].enabled && s.providers[i].isOnDevice)
        s.providers[i].baseURL = "http://192.168.5.2:8000/v1"
        s.providers[i].enabled = true
        s.roles.semantic = ModelRef(provider: "vllm", model: "small")
        let factory = ProviderFactory(credentials: StaticCredentialStore([:]), ledger: SpendLedger(limits: SpendLimits()))
        #expect(factory.makeSuite(s).semantic == nil)
        s.providers[i].trustedServerURL = s.providers[i].baseURL
        #expect(factory.makeSuite(s).semantic != nil)
        s.privacy.allowRemoteScreenshots = false
        #expect(s.providers[i].connectionIssue(s.privacy, images: true) != nil)
        s.privacy.localOnly = true
        #expect(factory.makeSuite(s).semantic == nil)
        s.privacy.localOnly = false
        s.providers[i].baseURL = "http://192.168.5.3:8000/v1"
        #expect(factory.makeSuite(s).semantic == nil)
        s.providers[i].baseURL = "https://127.0.0.1.example.com"
        s.providers[i].trustedServerURL = s.providers[i].baseURL
        #expect(factory.makeSuite(s).semantic == nil)
        #expect(try OpenDiveSettings.decode(s.encoded()) == s)
    }
    @Test func settingsRoundTripAndPartialDecode() throws {
        var s = OpenDiveSettings()
        s.safety.maxStepsPerTask = 7
        s.appearance.theme = .ember
        s.roles[.planner] = nil
        let back = try OpenDiveSettings.decode(s.encoded())
        #expect(back.safety.maxStepsPerTask == 7)
        #expect(back.appearance.theme == .ember)
        #expect(back.roles[.planner] == nil, "a cleared role must survive the merge with defaults")
        #expect(back.roles[.semantic] == s.roles[.semantic])

        // Older/partial files: everything missing falls back to defaults.
        let partial = Data(#"{"safety":{"maxStepsPerTask":3},"unknownFutureKey":true}"#.utf8)
        let p = try OpenDiveSettings.decode(partial)
        #expect(p.safety.maxStepsPerTask == 3)
        #expect(p.safety.target == .sandbox, "sandbox is the default execution target")
        #expect(p.budget.dailyUSD == OpenDiveSettings().budget.dailyUSD)
        #expect(p.providers.count == ProviderEntry.presets.count)
    }

    @Test func storedProvidersMergeOverPresetsAndKeepCustom() throws {
        let json = #"""
        {"providers":[{"id":"ollama","baseURL":"http://10.0.0.5:11434/v1"},
                      {"id":"mybox","kind":"openaiCompatible","name":"My box","baseURL":"http://127.0.0.1:9999/v1"}]}
        """#
        let s = try OpenDiveSettings.decode(Data(json.utf8))
        let ollama = try #require(s.provider("ollama"))
        #expect(ollama.baseURL == "http://10.0.0.5:11434/v1")
        #expect(ollama.kind == .openaiCompatible && ollama.isLocal, "unspecified fields come from the preset")
        let custom = try #require(s.provider("mybox"))
        #expect(custom.name == "My box" && custom.isLocal && custom.enabled, "minimal custom entries get sensible defaults")
        #expect(s.provider("anthropic") != nil, "presets missing from the file are appended")
    }

    @Test func settingsStoreUsesPrivateFilePermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("od-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SettingsStore(url: dir.appendingPathComponent("settings.json"))
        var s = store.load()
        s.onboardingComplete = true
        try store.save(s)
        #expect(store.load().onboardingComplete)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let text = try String(contentsOf: store.url, encoding: .utf8)
        #expect(!text.lowercased().contains("sk-"), "settings never contain keys")
    }

    @Test func suiteReportsWhyRolesAreUnavailable() {
        let ledger = SpendLedger(limits: SpendLimits())
        var s = OpenDiveSettings()
        let none = ProviderFactory(credentials: StaticCredentialStore([:]), ledger: ledger).makeSuite(s)
        #expect(none.isEmpty)
        #expect(none.issues.contains { $0.contains("no API key") })

        let keyed = ProviderFactory(credentials: StaticCredentialStore(["anthropic": "test-key"]), ledger: ledger).makeSuite(s)
        #expect(keyed.computerUse != nil && keyed.semantic != nil && keyed.planner != nil)

        s.privacy.localOnly = true
        let local = ProviderFactory(credentials: StaticCredentialStore(["anthropic": "test-key"]), ledger: ledger).makeSuite(s)
        #expect(local.computerUse == nil && local.semantic == nil)
        #expect(local.issues.contains { $0.contains("Local-only") })

        s.privacy.localOnly = false
        s.privacy.allowRemoteScreenshots = false
        let noShots = ProviderFactory(credentials: StaticCredentialStore(["anthropic": "test-key"]), ledger: ledger).makeSuite(s)
        #expect(noShots.computerUse == nil && noShots.semantic != nil)

        s.roles[.semantic] = ModelRef(provider: "ollama", model: "qwen3:0.6b")
        let ollama = ProviderFactory(credentials: StaticCredentialStore([:]), ledger: ledger).makeSuite(s)
        #expect(ollama.semantic?.descriptor.isLocal == true)
        #expect(ollama.semantic?.descriptor.capabilities.visualInput == false, "a text-only local model is not offered images")
    }

    @Test func capabilityNegotiation() throws {
        let anthropic = try #require(ProviderEntry.presets.first { $0.id == "anthropic" })
        #expect(CapabilityNegotiation.eligible(anthropic, "claude-sonnet-5-5", for: .computerUse))
        #expect(!CapabilityNegotiation.eligible(anthropic, "claude-haiku-5-5", for: .computerUse))
        let ollama = try #require(ProviderEntry.presets.first { $0.id == "ollama" })
        #expect(!CapabilityNegotiation.eligible(ollama, "qwen3:0.6b", for: .computerUse))
        #expect(CapabilityNegotiation.eligible(ollama, "qwen3:0.6b", for: .semantic))
        #expect(CapabilityNegotiation.descriptor(ollama, "qwen2.5vl:7b").capabilities.visualInput)
        #expect(ModelHints.systemSuffix("qwen3:0.6b").contains("/no_think"))
        #expect(ModelHints.systemSuffix("llama3.2").isEmpty)
    }

    @Test func spendLedgerEnforcesLimitsAndIgnoresLocal() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spend-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let ledger = SpendLedger(limits: SpendLimits(perTaskUSD: 0.10, dailyUSD: 0.25, monthlyUSD: 10, unknownPriceEstimateUSD: 0.05), url: url)
        try ledger.authorize(isLocal: false)
        ledger.record(costUSD: 0.06, isLocal: false)
        ledger.record(costUSD: nil, isLocal: false)  // unknown price → estimate
        #expect(abs(ledger.snapshot.taskUSD - 0.11) < 1e-9)
        #expect(ledger.snapshot.estimatedCalls == 1)
        #expect(throws: ProviderError.self) { try ledger.authorize(isLocal: false) }
        try ledger.authorize(isLocal: true)  // local models are free and never blocked
        ledger.record(costUSD: 5, isLocal: true)
        #expect(abs(ledger.snapshot.dayUSD - 0.11) < 1e-9)

        ledger.beginTask()
        try ledger.authorize(isLocal: false)
        ledger.record(costUSD: 0.09, isLocal: false)
        ledger.record(costUSD: 0.06, isLocal: false)
        ledger.beginTask()
        #expect(throws: ProviderError.self) { try ledger.authorize(isLocal: false) }  // daily limit

        // Totals persist across instances.
        let again = SpendLedger(limits: SpendLimits(), url: url)
        #expect(abs(again.snapshot.dayUSD - 0.26) < 1e-9)
    }

    /// MOCK: a "remote" paid model, so the guard applies.
    struct PaidMock: StructuredModel {
        var descriptor: ModelDescriptor {
            ModelDescriptor(provider: "mock-remote", model: "paid", capabilities: ProviderCapabilities(), pricing: nil,
                            imageLimits: .generic, isLocal: false, notes: "test mock")
        }
        func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
            StructuredResponse(value: .object(["done": .bool(true)]), rawText: "{}", usage: ModelUsage(costUSD: 0.02),
                               latency: ModelLatency(totalMs: 1))
        }
    }

    @Test func guardedModelBlocksOverBudgetCalls() async throws {
        let ledger = SpendLedger(limits: SpendLimits(perTaskUSD: 0.01, dailyUSD: 1, monthlyUSD: 1))
        let guarded = GuardedStructuredModel(PaidMock(), ledger: ledger)
        let req = StructuredRequest(system: "s", messages: [ChatMessage(role: .user, text: "u")], schemaName: "x", schema: .object([:]))
        _ = try await guarded.generate(req)
        #expect(abs(ledger.snapshot.taskUSD - 0.02) < 1e-9)
        await #expect(throws: ProviderError.self) { _ = try await guarded.generate(req) }
    }

    @Test func routeCostsRespectLocalityAndConfiguredEstimate() {
        var suite = ModelSuite()
        suite.semantic = PaidMock()
        let cloud = ProviderFactory.routeProfiles(suite, unknownPriceEstimateUSD: 0.07)
        #expect(cloud.first { $0.route == .semanticRemote }?.costPerStepUSD == 0.07)
        suite.semantic = ScriptedStructuredModel { _, _ in [:] }
        let local = ProviderFactory.routeProfiles(suite)
        let decision = AdaptiveRouter(profiles: local).decide(
            RoutingFeatures(semanticCoverage: 1, elementCount: 6, localOnly: true, remainingBudgetUSD: 0)
        )
        #expect(decision.chosen == .semanticLocal)
    }

    @Test func strategyFactoryFallsBackHonestly() {
        let s = OpenDiveSettings()
        let built = StrategyFactory.make(.computerUse, suite: ModelSuite(), settings: s, remainingBudgetUSD: 1)
        #expect(built.architecture == .deterministic)
        #expect(!built.notes.isEmpty)
        let g = StrategyFactory.grant(s, mode: .copilot, target: .live)
        #expect(!g.allowedApps.contains("*"))
        #expect(StrategyFactory.grant(s, mode: .copilot, target: .sandbox).allowedApps.contains("*"))
    }

    @Test func parserRejectsMisparsesAndSplitsAppSuffix() {
        let dark = IntentParser.parse("Turn on Dark Mode in System Settings")
        #expect(dark.steps == [.openApp("System Settings"), .toggle(target: "Dark Mode", on: true)])
        #expect(IntentParser.parse("click Save in the dialog").steps.count == 1, "lowercase 'the dialog' is not an app")
        let vague = IntentParser.parse("Open Notes and create a new note")
        #expect(vague.confidence < 1, "unknown verbs are reported, not swallowed into an app name")
        #expect(IntentParser.parse("Fill in the signup form with name Ada and email ada@example.com").confidence < 1)
        #expect(IntentParser.parse("type \"hello and bye\" into Body").confidence == 1, "quoted text may contain 'and'")
        for e in ScenarioSuite.practiceExamples { #expect(IntentParser.parse(e).confidence == 1, "\(e)") }
    }
}

@Suite struct VoiceProviderSettingsTests {
    @Test func oldSettingsDecodeWithOnDeviceVoice() throws {
        let old = #"{"voice":{"enabled":true,"locale":"en-GB"}}"#
        let s = try OpenDiveSettings.decode(Data(old.utf8))
        #expect(s.voice.provider == .onDevice)
        #expect(s.voice.locale == "en-GB")
        #expect(s.voice.sarvamLanguage == "unknown")
        #expect(s.voice.sarvamSpeaker == "shubh")
    }

    @Test func sarvamVoiceRoundTrips() throws {
        var s = OpenDiveSettings()
        s.voice.provider = .sarvam
        s.voice.sarvamLanguage = "ta-IN"
        let back = try OpenDiveSettings.decode(try JSONEncoder().encode(s))
        #expect(back.voice.provider == .sarvam)
        #expect(back.voice.sarvamLanguage == "ta-IN")
    }
}

extension ConfigurationTests {
    @Test func routingDefaultsReviewAndRollback() throws {
        var settings = try OpenDiveSettings.decode(Data("{}".utf8))
        #expect(settings.routing.mode == .shadow && settings.routing.approved.isEmpty && settings.routing.profile == nil)
        var profile = RoutingProfile(version: 1, revision: "MOCK-v1", comparisons: [TaskRoutingTests().comparison()])
        try settings.routing.review(profile)
        settings.routing.mode = .reviewed
        profile.revision = "MOCK-v2"
        try settings.routing.review(profile)
        #expect(settings.routing.mode == .shadow)
        #expect(try OpenDiveSettings.decode(settings.encoded()).routing == settings.routing)
        settings.routing.rollback()
        #expect(settings.routing.profile?.revision == "MOCK-v1" && settings.routing.previous == profile)
        profile.version = 99
        #expect(throws: PlatformError.self) { try settings.routing.review(profile) }
        #expect(settings.routing.profile?.revision == "MOCK-v1")
    }

    @Test func onlyApprovedAvailableModelsAtTheApprovedEndpointCanCompete() throws {
        var settings = OpenDiveSettings()
        let index = try #require(settings.providers.firstIndex { $0.id == "nvidia" })
        settings.providers[index].enabled = true
        settings.roles.semantic = ModelRef(provider: "nvidia", model: "a")
        let approval = ModelApproval(role: .semantic, ref: ModelRef(provider: "nvidia", model: "b"),
                                     endpoint: settings.providers[index].baseURL)
        let factory = ProviderFactory(credentials: StaticCredentialStore(["nvidia": "MOCK"]), ledger: .inMemory())
        #expect(factory.makeSuite(settings).alternatives.isEmpty)
        settings.routing.approved = [approval, approval]
        #expect(try OpenDiveSettings.decode(settings.encoded()).routing == settings.routing)
        let options = factory.makeSuite(settings).alternatives
        #expect(options.count == 1 && options.first?.semantic is GuardedStructuredModel)
        #expect(options.first?.semantic?.descriptor.model == "b")
        let missingKey = ProviderFactory(credentials: StaticCredentialStore([:]), ledger: .inMemory())
        #expect(missingKey.makeSuite(settings).alternatives.isEmpty)
        settings.privacy.localOnly = true
        #expect(factory.makeSuite(settings).alternatives.isEmpty)
        settings.privacy.localOnly = false
        settings.routing.mode = .assigned
        #expect(factory.makeSuite(settings).alternatives.isEmpty)
        settings.routing.mode = .reviewed
        settings.providers[index].baseURL += "/new"
        #expect(factory.makeSuite(settings).alternatives.isEmpty)
        settings.routing.approved[0].endpoint = "https://user:password@example.test/v1"
        #expect(throws: PlatformError.self) { try settings.encoded() }
    }
}
