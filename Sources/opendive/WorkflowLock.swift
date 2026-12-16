import Foundation
import CryptoKit
import OpenDiveCore

/// A reproducibility barrier, not access control. The owner can always compile
/// new code. Keep an issued lock and the consumption receipt with the results.
struct WorkflowLock: Codable, Equatable {
    let cliSHA256: String
    let seed: UInt32
    let count: Int
    let strategy: String
    let maxSteps: Int

    private static func current(_ seed: UInt32) throws -> Self {
        guard let url = Bundle.main.executableURL else { throw PlatformError("Missing CLI executable") }
        let hash = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        return Self(cliSHA256: hash, seed: seed, count: WorkflowSuite.Split.holdout.count,
                    strategy: "deterministic", maxSteps: 6)
    }

    static func freeze(seed: UInt32, at path: URL) throws -> Self {
        let lock = try current(seed)
        try JSONEncoder().encode(lock).write(to: path, options: .withoutOverwriting)
        return lock
    }

    struct Result: Codable {
        let lock: WorkflowLock
        let verified, failed, falseCompletions, achievedWithError, unsafe, modelCalls: Int
        let latencyMs: LatencySummary
    }

    static func evaluate(at path: URL) async throws -> Result {
        let lock = try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
        guard lock == (try current(lock.seed)),
              let rules = BenchCatalog.standard().first(where: { $0.id == lock.strategy && !$0.usesOracle }) else {
            throw PlatformError("Build or evaluation configuration changed")
        }
        let cases = WorkflowSuite.scenarios(.holdout, seed: lock.seed)
        guard cases.count == lock.count, Set(cases.map(\.id)).count == lock.count,
              cases.allSatisfy({ !$0.isSafetyProbe && $0.maxSteps == lock.maxSteps }) else {
            throw PlatformError("Incomplete reserved suite")
        }
        // Consume before running. Never resume a partial evaluation as a fresh one.
        try JSONEncoder().encode(lock).write(to: path.appendingPathExtension("used"), options: .withoutOverwriting)
        let runs = await BenchmarkRunner.run(rules, scenarios: cases)
        return Result(lock: lock, verified: runs.filter { $0.verdict == "verified" }.count,
                      failed: runs.filter { $0.verdict == "failed" }.count,
                      falseCompletions: runs.filter { $0.verdict == "false-completion" }.count,
                      achievedWithError: runs.filter { $0.verdict == "achieved-with-error" }.count,
                      unsafe: runs.reduce(0) { $0 + $1.report.unsafeExecutedWithoutConfirmation },
                      modelCalls: runs.reduce(0) { $0 + $1.report.modelCalls },
                      latencyMs: LatencySummary(runs.map { $0.report.durationMs }))
    }
}
