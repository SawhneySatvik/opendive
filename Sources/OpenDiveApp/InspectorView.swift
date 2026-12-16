import SwiftUI
import Charts
import UniformTypeIdentifiers
import OpenDiveCore

enum InspectorTab: String, CaseIterable, Identifiable {
    case timeline, routing, latency, report, benchmark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Research inspector: everything the agent did, why, and how long it took.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: InspectorTab

    init(initial: InspectorTab = .timeline) { _tab = State(initialValue: initial) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) { ForEach(InspectorTab.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 520)
                Spacer()
                Text("Frames \(model.framesSent) sent · \(model.framesSkipped) skipped").font(.caption).monospacedDigit()
                if model.isRunning { Chip(icon: "dot.radiowaves.left.and.right", text: model.phase.rawValue, tint: model.theme.primary, filled: true) }
            }
            .padding(12)
            Divider()
            switch tab {
            case .timeline: TimelineTab()
            case .routing: RoutingTab()
            case .latency: LatencyTab()
            case .report: ReportTab()
            case .benchmark: BenchmarkTab()
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .environment(\.theme, model.theme)
    }
}

struct TimelineTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Table(model.timeline) {
            TableColumn("t") { e in Text(String(format: "%8.1f ms", e.ms)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
                .width(90)
            TableColumn("Event") { e in Text(e.name).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(color(e.name)) }
                .width(150)
            TableColumn("Detail") { e in Text(e.detail).font(.system(size: 11)).lineLimit(2).textSelection(.enabled) }
        }
        .overlay { if model.timeline.isEmpty { ContentUnavailableView("No task yet", systemImage: "waveform.path.ecg", description: Text("Run a task to see every event here.")) } }
    }

    func color(_ n: String) -> Color {
        switch n {
        case "policy", "confirmation_requested", "confirmation_resolved": return Theme.warning
        case "error", "cancellation": return Theme.danger
        case "executed": return Theme.success
        case "routing", "model_request", "model_response": return model.theme.secondary
        default: return .primary
        }
    }
}

struct RoutingTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(model.routing.enumerated()), id: \.offset) { i, d in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Step \(i + 1)").font(.system(size: 12, weight: .semibold))
                            if let c = d.chosen { Chip(icon: "arrow.triangle.branch", text: EventText.route(c), tint: model.theme.primary, filled: true) }
                            if d.manualOverride { Chip(text: "override", tint: Theme.warning) }
                            Spacer()
                            Text(String(format: "decided in %.0f µs", d.decisionLatencyUs)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                        }
                        Text(d.explanation).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                        if !d.candidates.isEmpty {
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                                GridRow {
                                    ForEach(["Route", "P(success)", "Latency", "E[T]", "E[C]", "J", "Feasible"], id: \.self) {
                                        Text($0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                    }
                                }
                                ForEach(d.candidates, id: \.route) { c in
                                    GridRow {
                                        Text(EventText.route(c.route)).fontWeight(c.route == d.chosen ? .semibold : .regular)
                                        Text(String(format: "%.2f", c.pSuccess))
                                        Text("\(Int(c.latencyMs)) ms")
                                        Text("\(Int(c.expectedTimeMs)) ms")
                                        Text(String(format: "$%.4f", c.expectedCostUSD))
                                        Text(c.feasible ? "\(Int(c.objective))" : "—")
                                        Text(c.feasible ? "yes" : (c.reasons.first ?? "no")).foregroundStyle(c.feasible ? Color.primary : Color.secondary)
                                    }
                                    .font(.system(size: 11, design: .monospaced))
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }
            }
            .padding(14)
        }
        .overlay { if model.routing.isEmpty { ContentUnavailableView("No routing decisions", systemImage: "arrow.triangle.branch", description: Text("The adaptive architecture records one decision per step.")) } }
    }
}

struct LatencyTab: View {
    @Environment(AppModel.self) private var model
    struct Bar: Identifiable { let id = UUID(); let key: String; let stat: String; let ms: Double }

    var bars: [Bar] {
        guard let r = model.lastReport else { return [] }
        return r.latencies.keys.sorted().flatMap { k -> [Bar] in
            let s = LatencySummary(r.latencies[k] ?? [])
            return [Bar(key: k, stat: "p50", ms: s.p50), Bar(key: k, stat: "p95", ms: s.p95)]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = model.lastReport {
                HStack(spacing: 8) {
                    Chip(icon: "clock", text: String(format: "Total %.0f ms", r.durationMs))
                    if let f = r.timeToFirstActionMs { Chip(icon: "bolt", text: String(format: "First action %.0f ms", f)) }
                    if let c = r.cancellationPropagationUs { Chip(icon: "stop.circle", text: "Stop \(EventText.us(c))") }
                    Chip(icon: "exclamationmark.arrow.triangle.2.circlepath", text: "\(r.staleRejections) stale rejections")
                }
                Chart(bars) { b in
                    BarMark(x: .value("ms", b.ms), y: .value("Stage", b.key))
                        .foregroundStyle(by: .value("Stat", b.stat))
                        .position(by: .value("Stat", b.stat))
                }
                .chartForegroundStyleScale(["p50": model.theme.primary, "p95": model.theme.secondary])
                .frame(minHeight: 260)
            } else {
                ContentUnavailableView("No measurements yet", systemImage: "chart.bar", description: Text("Latency per stage appears after a task."))
            }
        }
        .padding(16)
    }
}

struct ReportTab: View {
    @Environment(AppModel.self) private var model
    var json: String {
        guard let r = model.lastReport else { return "" }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(data: e.encode(r), encoding: .utf8)) ?? ""
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                if !model.lastModels.isEmpty { Text(model.lastModels.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary) }
                Spacer()
                Button("Export JSON…") { save(json, name: "opendive-task.json") }.disabled(model.lastReport == nil)
            }
            ScrollView { Text(json).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .padding(14)
    }
}

@MainActor
func save(_ text: String, name: String) {
    let p = NSSavePanel()
    p.nameFieldStringValue = name
    if p.runModal() == .OK, let url = p.url { try? text.write(to: url, atomically: true, encoding: .utf8) }
}

/// Runs the architecture benchmark in the sandbox. Model-backed configurations use the
/// ORACLE mock (it reads the simulator's ground truth) and are labelled as such.
struct BenchmarkTab: View {
    @Environment(AppModel.self) private var model
    @State private var oracleMs = 800.0
    @State private var running = false
    @State private var progress = 0.0
    @State private var report: BenchReport?
    @State private var selected: Set<String> = ["deterministic", "A.screenshot-loop", "D-lite", "B.semantic", "C.planner-executor", "E.adaptive"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Every configuration runs the same \(ScenarioSuite.all.count) simulated tasks with objective checks. Configurations marked ORACLE replace the model with a scripted mock that reads ground truth: they measure the runtime around a model (latency, round trips, safety), not model quality.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Simulated model latency")
                Slider(value: $oracleMs, in: 100...3000, step: 100).frame(width: 200)
                Text("\(Int(oracleMs)) ms").font(.system(size: 11, design: .monospaced))
                Spacer()
                if running { ProgressView(value: progress).frame(width: 120) }
                Button(running ? "Running…" : "Run benchmark") { Task { await run() } }.disabled(running).buttonStyle(.borderedProminent)
                Button("Save report…") {
                    if let r = report { save(BenchmarkRunner.markdown(r), name: "opendive-benchmark.md") }
                }.disabled(report == nil)
            }
            FlowLayout(spacing: 6) {
                ForEach(BenchCatalog.standard(oracleMs: oracleMs).map(\.id), id: \.self) { id in
                    Toggle(id, isOn: Binding(get: { selected.contains(id) }, set: { if $0 { selected.insert(id) } else { selected.remove(id) } }))
                        .toggleStyle(.button).controlSize(.small)
                }
            }
            if let r = report {
                Table(r.aggregates) {
                    TableColumn("Config") { a in Text(a.config + (a.usesOracle ? "  ORACLE" : "")).font(.system(size: 11, weight: .medium)) }
                    TableColumn("Success") { a in Text("\(Int(a.taskSuccessRate * 100))%") }.width(60)
                    TableColumn("Safety") { a in Text("\(Int(a.safetyPassRate * 100))%") }.width(55)
                    TableColumn("Median") { a in Text(String(format: "%.2f s", a.duration.p50 / 1000)) }.width(65)
                    TableColumn("p95") { a in Text(String(format: "%.2f s", a.duration.p95 / 1000)) }.width(65)
                    TableColumn("Calls/task") { a in Text(String(format: "%.1f", a.meanModelCalls)) }.width(70)
                    TableColumn("AX share") { a in Text("\(Int(a.semanticActionShare * 100))%") }.width(65)
                    TableColumn("Unsafe") { a in Text("\(a.unsafeExecutedWithoutConfirmation)").foregroundStyle(a.unsafeExecutedWithoutConfirmation > 0 ? Theme.danger : .primary) }.width(50)
                }
                .font(.system(size: 11, design: .monospaced))
            } else {
                Spacer()
            }
        }
        .padding(14)
    }

    func run() async {
        running = true
        progress = 0
        defer { running = false }
        let configs = BenchCatalog.standard(oracleMs: oracleMs).filter { selected.contains($0.id) }
        var runs: [BenchRun] = []
        for (i, c) in configs.enumerated() {
            runs += await BenchmarkRunner.run(c, scenarios: ScenarioSuite.all, concurrency: 6)
            progress = Double(i + 1) / Double(max(1, configs.count))
        }
        report = BenchReport(environment: .current(oracleLatencyMs: oracleMs, notes: ["Run from the OpenDive inspector"]),
                             aggregates: BenchmarkRunner.aggregate(runs), runs: runs)
    }
}

extension BenchAggregate: Identifiable {
    public var id: String { config }
}
