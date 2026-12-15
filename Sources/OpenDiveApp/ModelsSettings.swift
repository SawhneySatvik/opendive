import SwiftUI
import OpenDiveCore
import OpenDiveMac

struct ModelsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: model.settings.privacy.localOnly ? "lock.shield.fill" : "network")
                        .font(.system(size: 26)).foregroundStyle(model.theme.gradient).frame(width: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $model.settings.privacy.localOnly) {
                            Text("Local only").font(.system(size: 14, weight: .semibold))
                        }
                        .toggleStyle(.switch)
                        Text("Nothing leaves this Mac: only models served locally (Ollama, LM Studio, llama.cpp, Apple's on-device model) are used. Cloud providers are switched off.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Roles") {
                ForEach(ModelRole.allCases) { role in RoleRow(role: role) }
                if !model.suiteIssues.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.suiteIssues, id: \.self) { Label($0, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                }
            }

            Section {
                ForEach(model.settings.providers) { p in ProviderCard(entryID: p.id) }
                Button {
                    var n = 1
                    while model.settings.provider("custom-\(n)") != nil { n += 1 }
                    model.settings.providers.append(ProviderEntry(id: "custom-\(n)", kind: .openaiCompatible, name: "Custom endpoint \(n)",
                                                                  baseURL: "http://127.0.0.1:8000/v1", isLocal: true, enabled: true, credentialKey: nil,
                                                                  note: "Any OpenAI-compatible /v1/chat/completions server."))
                } label: { Label("Add OpenAI-compatible endpoint", systemImage: "plus.circle") }
                .buttonStyle(.borderless)
            } header: {
                Text("Providers")
            } footer: {
                Text("API keys are stored only in your login Keychain. OpenDive never downloads model weights; install local models yourself (e.g. `ollama pull qwen2.5vl:7b`).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }

            BudgetSection()
        }
        .formStyle(.grouped)
        .task { await model.refreshProviders(probe: true) }
    }
}

struct RoleRow: View {
    var role: ModelRole
    @Environment(AppModel.self) private var model

    var options: [(ProviderEntry, String)] {
        model.settings.providers.filter { $0.enabled && $0.connectionIssue(model.settings.privacy, images: role == .localVision || role == .computerUse) == nil }.flatMap { e in
            e.models.filter { CapabilityNegotiation.eligible(e, $0, for: role) }.map { (e, $0) }
        }
    }

    var body: some View {
        @Bindable var model = model
        let current = model.settings.roles[role]
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(role.title).font(.system(size: 13, weight: .medium))
                    Text(role.help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("", selection: Binding(get: { current?.description ?? "" }, set: { v in
                    if v.isEmpty { model.settings.roles[role] = nil; return }
                    let parts = v.split(separator: "/", maxSplits: 1).map(String.init)
                    if parts.count == 2 { model.settings.roles[role] = ModelRef(provider: parts[0], model: parts[1]) }
                })) {
                    Text("None").tag("")
                    if let c = current, !options.contains(where: { $0.0.id == c.provider && $0.1 == c.model }) {
                        Text("\(c.model) (unavailable)").tag(c.description)
                    }
                    ForEach(Array(model.settings.providers.enumerated()), id: \.element.id) { _, e in
                        let ms = options.filter { $0.0.id == e.id }
                        if !ms.isEmpty {
                            Section(e.name) {
                                ForEach(ms, id: \.1) { (_, m) in
                                    Text("\(m)\(e.isOnDevice ? "  · local" : "")").tag("\(e.id)/\(m)")
                                }
                            }
                        }
                    }
                }
                .labelsHidden()
                .frame(width: 250)
                if role != .computerUse {
                    Button("Test") { Task { await model.test(role: role) } }
                        .disabled(current == nil)
                        .help("Sends one tiny request (a few dozen tokens)")
                }
            }
            if let c = current, let t = model.providerStatus[c.provider]?.test {
                Text(t).font(.system(size: 11, design: .monospaced)).foregroundStyle(t.hasPrefix("✓") ? Theme.success : .secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ProviderCard: View {
    var entryID: String
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var keyDraft = ""

    var body: some View {
        @Bindable var model = model
        if let idx = model.settings.providers.firstIndex(where: { $0.id == entryID }) {
            let e = model.settings.providers[idx]
            let st = model.providerStatus[e.id] ?? ProviderStatus()
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if !e.note.isEmpty { Text(e.note).font(.system(size: 11)).foregroundStyle(.secondary) }
                    if e.kind != .appleOnDevice {
                        LabeledContent("Endpoint") {
                            TextField("https://…/v1", text: $model.settings.providers[idx].baseURL).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                        }
                    }
                    if e.kind == .openaiCompatible {
                        if e.isPrivateServer {
                            Toggle("Trust this server on my network", isOn: Binding(get: {
                                e.isLocal && e.trustedServerURL == e.baseURL
                            }, set: { trusted in
                                model.settings.providers[idx].isLocal = true
                                model.settings.providers[idx].trustedServerURL = trusted ? e.baseURL : nil
                            }))
                            Text("Prompts leave this Mac. HTTP is unencrypted. Local-only blocks this server.").font(.caption)
                        } else {
                            Toggle("Self-hosted on this Mac", isOn: $model.settings.providers[idx].isLocal)
                        }
                        Toggle("Supports JSON-schema output", isOn: $model.settings.providers[idx].jsonSchemaMode)
                    }
                    if let issue = e.connectionIssue(model.settings.privacy) { Text(issue).font(.caption).foregroundStyle(Theme.warning) }
                    if e.credentialKey != nil {
                        LabeledContent("API key") {
                            HStack {
                                SecureField(st.hasKey ? "Saved in Keychain" : "Paste key", text: $keyDraft).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                                Button("Save") { model.saveKey(keyDraft, for: e); keyDraft = "" }.disabled(keyDraft.isEmpty)
                                if st.hasKey { Button("Remove", role: .destructive) { model.removeKey(for: e) } }
                            }
                        }
                    }
                    HStack {
                        Button {
                            Task { await model.discover(e.id) }
                        } label: { Label("Discover models", systemImage: "magnifyingglass") }
                        .disabled(st.checking || (e.needsKey && !st.hasKey))
                        if st.checking { ProgressView().controlSize(.small) }
                        Spacer()
                    }
                    if !e.models.isEmpty {
                        FlowLayout(spacing: 5) {
                            ForEach(e.models, id: \.self) { m in
                                HStack(spacing: 4) {
                                    Text(m).font(.system(size: 11, design: .monospaced))
                                    if e.computerUseModels.contains(m) { Image(systemName: "cursorarrow.rays").font(.system(size: 9)).help("Native computer use") }
                                    if e.visionModels.contains(m) || (e.kind == .openaiCompatible && ModelHints.looksVisual(m)) {
                                        Image(systemName: "eye").font(.system(size: 9)).help("Accepts images")
                                    }
                                }
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                            }
                        }
                    }
                    if e.id.hasPrefix("custom-") {
                        Button("Remove endpoint", role: .destructive) { model.settings.providers.removeAll { $0.id == e.id } }
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 10) {
                    Circle().fill(dotColor(e, st)).frame(width: 8, height: 8)
                    Text(e.name).font(.system(size: 13, weight: .medium))
                    Chip(text: e.isOnDevice ? "Local" : (e.isPrivateServer ? "Network" : "Cloud"), tint: e.isLocal ? Theme.success : .secondary)
                    Spacer()
                    Text(st.message).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Toggle("", isOn: $model.settings.providers[idx].enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
        }
    }

    func dotColor(_ e: ProviderEntry, _ st: ProviderStatus) -> Color {
        if !e.enabled || (model.settings.privacy.localOnly && !e.isLocal) { return .secondary.opacity(0.4) }
        if e.isLocal { return st.reachable == true ? Theme.success : (st.reachable == false ? Theme.warning : .secondary) }
        return st.hasKey ? Theme.success : Theme.warning
    }
}

struct BudgetSection: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        let s = model.spend
        Section {
            BudgetRow(title: "Per task", value: $model.settings.budget.perTaskUSD, spent: s.taskUSD, range: 0.05...10)
            BudgetRow(title: "Per day", value: $model.settings.budget.dailyUSD, spent: s.dayUSD, range: 0.5...100)
            BudgetRow(title: "Per month", value: $model.settings.budget.monthlyUSD, spent: s.monthUSD, range: 1...1000)
            LabeledContent("Unknown-price estimate") {
                TextField("", value: $model.settings.budget.unknownPriceEstimateUSD, format: .currency(code: "USD")).frame(width: 90)
            }
        } header: {
            Text("Spending limits")
        } footer: {
            Text("Checked before every cloud call; local models are free and never blocked. Calls whose price is unknown are charged at the estimate.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct BudgetRow: View {
    var title: String
    @Binding var value: Double
    var spent: Double
    var range: ClosedRange<Double>
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "$%.2f of", spent)).foregroundStyle(.secondary).font(.system(size: 12))
                TextField("", value: $value, format: .currency(code: "USD")).frame(width: 80).multilineTextAlignment(.trailing)
            }
            ProgressView(value: min(1, spent / max(0.0001, value))).tint(spent >= value ? Theme.danger : theme.primary)
        }
    }
}
