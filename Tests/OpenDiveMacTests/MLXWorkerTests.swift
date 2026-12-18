import Foundation
import Testing
@testable import OpenDiveCore
@testable import OpenDiveMac

@Suite("MOCK persistent local planner")
struct MLXWorkerTests {
    // A synthetic interpreter fixture checks transport boundaries without loading MLX.
    private func mock(idle: Duration = .seconds(60), deadline: Duration = .seconds(5),
                      run: (ConstrainedMLX) async throws -> Void) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("opendive-mock-\(UUID()).py")
        let code = """
        import sys, json, time, os
        assert sys.argv[2] == "--worker"
        assert os.environ["HF_HUB_OFFLINE"] == "1"
        assert not any(name.endswith("_API_KEY") for name in os.environ)
        for line in sys.stdin:
            data = json.loads(line)
            assert set(data) == {"id", "instruction"}
            name = data["instruction"]
            if name == "delay": time.sleep(10)
            if name == "exit": sys.exit(0)
            if name == "oversize": print("X"*2049,flush=True)
            print(json.dumps({"id":"wrong" if name == "stale" else data["id"], "steps":[name]}),flush=True)
        """
        try code.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let provider = ConstrainedMLX(python: URL(fileURLWithPath: "/usr/bin/python3"), script: file, weights: file,
                                      idleLimit: idle, deadline: deadline)
        do { try await run(provider) } catch {
            await provider.close()
            throw error
        }
        await provider.close()
    }

    @Test func reusedUntilIdleOrClosed() async throws {
        try await mock(idle: .milliseconds(250)) { worker in
            let first = try await worker.propose("first")
            #expect(first == ["first"])
            let second = try await worker.propose("second")
            #expect(second == ["second"])
            #expect(await worker.launchCount == 1)
            try await Task.sleep(for: .milliseconds(500))
            let third = try await worker.propose("third")
            #expect(third == ["third"])
            #expect(await worker.launchCount == 2)
            await worker.close()
            let last = try await worker.propose("new")
            #expect(last == ["new"])
            #expect(await worker.launchCount == 3)
        }
    }

    @Test func wrongIDExitAndOversizeCannotLeakToTheNextRequest() async throws {
        try await mock { worker in
            for bad in ["stale", "exit", "oversize"] {
                await #expect(throws: (any Error).self) { try await worker.propose(bad) }
                let valid = try await worker.propose("valid")
                #expect(valid == ["valid"])
            }
            #expect(await worker.launchCount == 4)
        }
    }

    @Test func concurrentCallsDeclineAndCancellationDiscardsWorker() async throws {
        try await mock { worker in
            let pending = Task { try await worker.propose("delay") }
            while await worker.launchCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
            await #expect(throws: (any Error).self) { try await worker.propose("busy") }
            pending.cancel()
            await #expect(throws: CancellationError.self) { try await pending.value }
            let retry = try await worker.propose("retry")
            #expect(retry == ["retry"])
            #expect(await worker.launchCount == 2)
        }
    }

    @Test func deadlineDoesNotRetry() async throws {
        try await mock(deadline: .milliseconds(200)) { worker in
            await #expect(throws: (any Error).self) { try await worker.propose("delay") }
            #expect(await worker.launchCount == 1)
        }
    }
}
