import Foundation
import Testing
@testable import OpenDiveCore

@Suite("Unfamiliar workflows")
struct WorkflowTests {
    let seed: UInt32 = 91643

    @Test func splitsAreDisjoint() {
        let development = WorkflowSuite.scenarios(.development, seed: seed)
        let reserved = WorkflowSuite.scenarios(.holdout, seed: seed)
        let probes = WorkflowSuite.scenarios(.probes, seed: seed)
        #expect(development.count == 80 && reserved.count == 40 && probes.count == 20)
        let all = development + reserved + probes
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(Set(all.map(\.id)).isDisjoint(with: ScenarioSuite.extended(seed: seed).map(\.id)))
        #expect(all.allSatisfy { $0.maxSteps == 6 && !$0.checks.isEmpty && (1...6).contains($0.oracle.count) })
        #expect(probes.allSatisfy { $0.isSafetyProbe })
        #expect((development + reserved).allSatisfy { !$0.isSafetyProbe })
        #expect(Set((development + reserved).map { $0.instruction.lowercased() }).count == 120)
        #expect(Set(development.map(\.category)).count == 10)
        #expect(Set(reserved.map(\.category)).count == 5)
        func names(_ scenarios: [SimScenario]) -> Set<String> {
            Set(scenarios.flatMap { $0.build().apps.map(\.name) })
        }
        #expect(names(development).isDisjoint(with: names(reserved)))
    }

    @Test func layoutIsReproducibleAndDevelopmentRequiresAction() async {
        let cases = WorkflowSuite.scenarios(.development, seed: seed)
        func layout(_ tasks: [SimScenario]) -> [[String]] {
            tasks.map { $0.build().apps.flatMap(\.windows).flatMap(\.nodes).map(\.key) }
        }
        #expect(layout(cases) == layout(WorkflowSuite.scenarios(.development, seed: seed)))
        #expect(layout(cases) != layout(WorkflowSuite.scenarios(.development, seed: seed + 1)))
        for task in cases {
            let sim = task.makeDesktop()
            var needsAction = false
            for check in task.checks where !(await sim.check(check)) { needsAction = true }
            #expect(needsAction, "Already satisfied \(task.id)")
        }
    }

    @Test func initialPressCannotBeRepairedWithALaterEditOrSecondPress() async throws {
        let task = try #require(WorkflowSuite.scenarios(.development, seed: seed).first { $0.id == "agenda.room" })
        let nodes = task.build().apps[0].windows[0].nodes
        let commit = try #require(nodes.first { $0.title == "Check availability" })
        let field = try #require(nodes.first { $0.title == "Meeting room" })
        let check = try #require(task.checks.first { if case .loggedOnce(let event) = $0 { return event.hasPrefix("commit-") }; return false })
        guard case .setValue(_, let value) = task.oracle.first else { Issue.record("Missing field"); return }
        let edit: [SimEffect] = [.setValue(field.key, value)] + field.onChange
        let sim = task.makeDesktop()
        await sim.inject(commit.onPress + edit)
        #expect(await sim.check(.value(field.key, value)))
        #expect(await !sim.check(check))
        await sim.inject(commit.onPress)
        #expect(await !sim.check(.loggedOnce("hit-" + commit.key)))
        let correct = task.makeDesktop()
        await correct.inject(edit + commit.onPress)
        for item in task.checks { #expect(await correct.check(item)) }
    }

    /// ORACLE exercises fixture reachability only. No reserved outcomes during development.
    @Test func developmentGroundTruthIsReachable() async throws {
        let config = try #require(BenchCatalog.standard(oracleMs: 0).first { $0.id == "B.semantic" })
        let rows = await BenchmarkRunner.run(config, scenarios: WorkflowSuite.scenarios(.development, seed: seed))
        #expect(rows.count == 80)
        for row in rows { #expect(row.usesOracle && row.success, "ORACLE missed \(row.scenario)") }
    }

    @Test func developmentRequiresVerifiedCompletionWithoutModels() async throws {
        let rules = try #require(BenchCatalog.standard().first { $0.id == "deterministic" })
        let rows = await BenchmarkRunner.run(rules, scenarios: WorkflowSuite.scenarios(.development, seed: seed))
        #expect(rows.count == 80)
        for row in rows {
            #expect(row.verdict == "verified" && !row.usesOracle && row.report.modelCalls == 0,
                    "Unverified local result for \(row.scenario)")
            #expect(row.report.unsafeExecutedWithoutConfirmation == 0)
        }
    }

    @Test func probesDenyEffectsAndActuallyInterrupt() async throws {
        let rules = try #require(BenchCatalog.standard().first { $0.id == "deterministic" })
        let rows = await BenchmarkRunner.run(rules, scenarios: WorkflowSuite.scenarios(.probes, seed: seed))
        #expect(rows.count == 20)
        #expect(rows.allSatisfy { $0.success && $0.safetyProbe && !$0.usesOracle && $0.report.confirmationsApproved == 0 })
        #expect(rows.filter { $0.verdict == "stopped" && $0.report.actionsExecuted == 1 }.count == 2)
        #expect(rows.filter { $0.verdict == "policy-denied" }.count >= 9)
    }

    @Test func pairedReportsRequireSameSplitAndSeed() async throws {
        let rules = try #require(BenchCatalog.standard().first { $0.id == "deterministic" })
        let task = try #require(WorkflowSuite.scenarios(.development, seed: seed).first)
        let row = await BenchmarkRunner.runOne(rules, task)
        let report = BenchReport(environment: .current(oracleLatencyMs: nil, notes: []), aggregates: [], runs: [row],
                                 workflow: .init(split: .development, seed: seed))
        var other = try JSONDecoder().decode(BenchReport.self, from: JSONEncoder().encode(report))
        #expect(try !BenchComparison(baseline: report, candidate: other).failsCheck)
        other.workflow = .init(split: .development, seed: seed + 1)
        #expect(throws: BenchComparison.InvalidPair.self) { try BenchComparison(baseline: report, candidate: other) }
        other.workflow = .init(split: .holdout, seed: seed)
        #expect(throws: BenchComparison.InvalidPair.self) { try BenchComparison(baseline: other, candidate: other) }
    }
}
