import SwiftUI
import UniformTypeIdentifiers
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
                        Text("Block remote model lists, inference and cloud speech. Local servers and on-device models remain available.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Choose a model for each task") {
                TaskModelSetup()
            }

            AdaptiveRoutingSection()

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

/// Shared by onboarding and Settings. Changing the picker previews a route.
struct TaskModelSetup: View {
    @Environment(AppModel.self) private var model
    @State private var role = ModelRole.semantic
    @State private var preferred = ""
    @State private var selection = ""
    @State private var manual = false

    private var providers: [ProviderEntry] {
        model.settings.providers.filter { e in
            switch role {
            case .computerUse: return !e.computerUseModels.isEmpty
            case .localVision: return e.kind == .openaiCompatible && e.isLocal
            default: return true
            }
        }
    }

    private var current: ModelRef? { model.settings.roles[role] }
    private var selected: ProviderEntry? {
        providers.first { $0.id == preferred } ?? providers.first { $0.id == current?.provider }
            ?? providers.first { $0.enabled && (!model.settings.privacy.localOnly || $0.isOnDevice) } ?? providers.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker("Task", selection: $role) {
                Text("Actions").tag(ModelRole.semantic)
                Text("Planning").tag(ModelRole.planner)
                Text("Screen reading").tag(ModelRole.localVision)
                Text("Computer use").tag(ModelRole.computerUse)
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Task type")
            .onChange(of: role) { _, _ in preferred = ""; selection = current?.model ?? ""; manual = false }
            Text(role.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let e = selected {
                providerControls(e)
            } else {
                Text("Add a compatible endpoint in Settings → Models.").font(.callout)
            }
            Divider()
            HStack {
                if let current {
                    let issue = model.roleIssue(role)
                    Label(current.description, systemImage: issue == nil ? "checkmark.circle" : "exclamationmark.circle")
                        .lineLimit(1).truncationMode(.middle)
                        .accessibilityLabel("Assigned to \(role.title), \(current.description)")
                    if let issue { Text(issue).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(issue) }
                    Spacer()
                    if role != .computerUse {
                        Button("Test") { Task { await model.test(role: role) } }
                            .disabled(issue != nil || selected?.id != current.provider || selection != current.model)
                            .help("Sends a small sample request. Provider charges may apply.")
                    }
                    Button("Clear") { model.settings.roles[role] = nil }
                } else {
                    Text("No model assigned to this task").foregroundStyle(.secondary)
                }
            }.font(.callout)
            if let current, let test = model.providerStatus[current.provider]?.test {
                Text(test).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5)
    }

    @ViewBuilder private func providerControls(_ e: ProviderEntry) -> some View {
        let st = model.providerStatus[e.id] ?? ProviderStatus()
        let issue = e.connectionIssue(model.settings.privacy, images: role == .computerUse || role == .localVision)
        let ids = e.choices(for: role, fetched: st.catalog)
        let ready = e.enabled && issue == nil && (!e.needsKey || st.hasKey) && (e.kind != .appleOnDevice || model.appleModel.available)
        HStack(spacing: 10) {
            Picker("Provider", selection: Binding(get: { e.id }, set: { preferred = $0 })) {
                ForEach(providers) { p in Text(p.name).tag(p.id) }
            }
            .onChange(of: e.id, initial: true) { _, _ in
                manual = false
                selection = current?.provider == e.id ? current?.model ?? "" : ""
            }
            if !e.enabled {
                Button("Enable") {
                    if let i = model.settings.providers.firstIndex(where: { $0.id == e.id }) {
                        model.settings.providers[i].enabled = true
                    }
                }.accessibilityLabel("Enable \(e.name)")
            } else if e.kind != .appleOnDevice {
                Button(st.checking ? "Fetching…" : "Fetch models") { Task { await model.discover(e.id) } }
                    .disabled(!ready || st.checking)
                    .help("Request the model list from \(e.baseURL). No task or screen is included.")
            }
        }
        if e.kind != .appleOnDevice {
            Text(e.baseURL).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        if e.needsKey {
            ProviderKeyRow(entry: e).id(e.id)
        }
        if let issue {
            Label(issue, systemImage: "lock.fill").font(.caption).foregroundStyle(Theme.warning)
        } else if !e.enabled {
            Text("Enable this provider to fetch its models or use it for tasks.").font(.caption)
        } else if !st.message.isEmpty && (st.reachable != nil || st.checking) {
            Text(st.message).font(.caption).foregroundStyle(.secondary)
        }
        HStack {
            if manual {
                TextField("Model ID", text: $selection).textFieldStyle(.roundedBorder).privacySensitive()
            } else {
                Picker("Model", selection: $selection) {
                    Text(ids.isEmpty ? "No compatible models" : "Choose a model").tag("")
                    if !selection.isEmpty && !ids.contains(selection) {
                        Text("\(selection) · unlisted").tag(selection)
                    }
                    Section(st.catalog == nil ? "Suggestions" : "From endpoint") {
                        ForEach(ids, id: \.self) { id in Text(id).tag(id) }
                    }
                }
            }
            if role != .computerUse && e.kind != .appleOnDevice {
                Button(manual ? "Use list" : "Enter ID") { manual.toggle(); selection = "" }
            }
            Button("Assign") {
                model.settings.roles[role] = ModelRef(provider: e.id, model: selection)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!ready || !ModelDiscovery.validID(selection) || !CapabilityNegotiation.eligible(e, selection, for: role)
                      || (!manual && !ids.contains(selection)) || st.checking ||
                      (current?.provider == e.id && current?.model == selection))
        }
        .onChange(of: e.baseURL) { _, _ in selection = "" }
        if role != .planner, let current, let primary = model.settings.provider(current.provider),
           primary.isLocal == e.isLocal, ModelDiscovery.validID(selection),
           (current.provider != e.id || current.model != selection) {
            let approval = ModelApproval(role: role, ref: ModelRef(provider: e.id, model: selection), endpoint: e.baseURL)
            if !model.settings.routing.approved.contains(approval) {
                Button("Allow \(selection) as an adaptive alternative") {
                    model.settings.routing.approved.append(approval)
                    model.settings.routing.mode = .shadow
                }
                .disabled(!ready || !CapabilityNegotiation.eligible(e, selection, for: role) || st.checking ||
                          (!manual && !ids.contains(selection)))
                .help("Starts in shadow mode. Reviewed mode may send tasks to this endpoint and incur charges.")
            }
        }
    }
}

private struct AdaptiveRoutingSection: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        @Bindable var model = model
        let settings = model.settings.routing
        Section("Adaptive routing") {
            Picker("Model choice", selection: $model.settings.routing.mode) {
                Text("Assigned only").tag(RoutingMode.assigned)
                Text("Shadow").tag(RoutingMode.shadow)
                Text("Reviewed").tag(RoutingMode.reviewed)
                    .disabled(settings.profile?.isValid != true || settings.approved.isEmpty)
            }.pickerStyle(.segmented)
            Text(settings.mode == .reviewed
                 ? "Approved alternatives can receive tasks and incur charges when a reviewed comparison shows repeated gains. High-risk tasks keep the assigned model."
                 : "Shadow mode shows recommendations in Inspector → Routing. It makes no extra model calls. Assigned only turns off comparisons.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if settings.approved.isEmpty {
                Text("Choose another model above for an assigned role to allow an alternative. The planner stays pinned.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(settings.approved, id: \.self) { entry in
                HStack {
                    VStack(alignment: .leading) {
                        Text(entry.ref.description).lineLimit(1).truncationMode(.middle)
                        Text(entry.role.title + " · " + entry.endpoint).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove") { model.settings.routing.approved.removeAll { $0 == entry } }
                }
            }
            if let profile = settings.profile {
                DisclosureGroup("Profile \(profile.revision) · \(profile.comparisons.count) comparisons") {
                    ForEach(Array(profile.comparisons.enumerated()), id: \.offset) { _, row in
                        VStack(alignment: .leading) {
                            Text("\(row.family.rawValue.capitalized) · \(row.role.title)").font(.callout.bold())
                            Text("\(row.baseline.description) → \(row.candidate.description)")
                            Text(row.holdReason ?? "Meets the evidence threshold").foregroundStyle(.secondary)
                        }.font(.caption)
                    }
                }
            }
            HStack {
                Button("Import profile…") { importing = true }
                if settings.profile != nil || settings.previous != nil {
                    Button(settings.previous == nil ? "Clear profile" : "Restore previous profile") {
                        model.settings.routing.rollback()
                        errorMessage = nil
                    }
                }
            }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(Theme.warning) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576 else {
                    throw PlatformError("Profile too large.")
                }
                let profile = try JSONDecoder().decode(RoutingProfile.self, from: Data(contentsOf: url))
                try model.settings.routing.review(profile)
                errorMessage = nil
            } catch {
                errorMessage = "Could not load a valid routing profile. The previous settings are unchanged."
            }
        }
    }
}

private struct ProviderKeyRow: View {
    @Environment(AppModel.self) private var model
    let entry: ProviderEntry
    @State private var key = ""
    @State private var confirmRemoval = false

    var body: some View {
        let status = model.providerStatus[entry.id] ?? ProviderStatus()
        HStack {
            SecureField(status.inKeychain ? "Saved in Keychain" : status.hasKey ? "Using environment key" : "Paste API key", text: $key)
                .textFieldStyle(.roundedBorder).privacySensitive()
                .accessibilityLabel("\(entry.name) API key")
            Button(status.inKeychain ? "Replace key" : "Save to Keychain") {
                model.saveKey(key, for: entry)
                key = ""
            }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if status.inKeychain {
                Button("Remove", role: .destructive) { confirmRemoval = true }
                    .confirmationDialog("Remove the \(entry.name) key from Keychain?", isPresented: $confirmRemoval) {
                        Button("Remove key", role: .destructive) { key = ""; model.removeKey(for: entry) }
                    }
            }
        }
        .onDisappear { key = "" }
        .onChange(of: entry.credentialKey) { _, _ in key = "" }
        if let error = status.keyError { Text(error).font(.caption).foregroundStyle(Theme.warning) }
    }
}

struct ProviderCard: View {
    var entryID: String
    @Environment(AppModel.self) private var model
    @State private var expanded = false

    var body: some View {
        @Bindable var model = model
        if let idx = model.settings.providers.firstIndex(where: { $0.id == entryID }) {
            let e = model.settings.providers[idx]
            let st = model.providerStatus[e.id] ?? ProviderStatus()
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if !e.note.isEmpty { Text(e.note).font(.system(size: 11)).foregroundStyle(.secondary) }
                    if e.kind != .appleOnDevice {
                        if e.needsKey {
                            LabeledContent("Endpoint", value: e.baseURL)
                        } else {
                            LabeledContent("Endpoint") {
                                TextField("https://…/v1", text: $model.settings.providers[idx].baseURL).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                            }
                        }
                        if e.id.hasPrefix("custom-") {
                            Toggle("Requires API key", isOn: Binding(get: { e.needsKey }, set: { required in
                                model.settings.providers[idx].credentialKey = required ? UUID().uuidString : nil
                            })).disabled(st.inKeychain)
                            if st.inKeychain { Text("Remove the saved key before changing this endpoint.").font(.caption) }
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
                        } else if e.id.hasPrefix("custom-") || !e.needsKey {
                            Toggle("Self-hosted on this Mac", isOn: $model.settings.providers[idx].isLocal)
                        }
                        Toggle("Supports JSON-schema output", isOn: $model.settings.providers[idx].jsonSchemaMode)
                    }
                    if let issue = e.connectionIssue(model.settings.privacy) { Text(issue).font(.caption).foregroundStyle(Theme.warning) }
                    if e.needsKey { ProviderKeyRow(entry: e).id(e.id) }
                    HStack {
                        Button {
                            Task { await model.discover(e.id) }
                        } label: { Label("Discover models", systemImage: "magnifyingglass") }
                        .disabled(!e.enabled || e.connectionIssue(model.settings.privacy) != nil || st.checking || (e.needsKey && !st.hasKey))
                        if st.checking { ProgressView().controlSize(.small) }
                        Spacer()
                    }
                    let available = st.catalog?.map(\.id) ?? e.models
                    if !available.isEmpty {
                        FlowLayout(spacing: 5) {
                            ForEach(available.prefix(20), id: \.self) { m in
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
                        Button("Remove endpoint", role: .destructive) {
                            for role in ModelRole.allCases where model.settings.roles[role]?.provider == e.id {
                                model.settings.roles[role] = nil
                            }
                            model.settings.providers.removeAll { $0.id == e.id }
                        }.disabled(st.inKeychain)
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
