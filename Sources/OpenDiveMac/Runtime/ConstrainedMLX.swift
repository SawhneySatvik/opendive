import Foundation
import OpenDiveCore

/// Explicit local Python environment and script, supplied by the CLI caller.
/// Single short-lived process. No shell, inherited credentials or screen data.
public struct ConstrainedMLX: LocalPlanProvider {
    let python, script, weights: URL

    public init(python: URL, script: URL, weights: URL) {
        self.python = python
        self.script = script
        self.weights = weights
    }

    public func propose(_ instruction: String) async throws -> JSONValue {
        guard instruction.utf8.count <= 320, instruction.rangeOfCharacter(from: .controlCharacters) == nil else { return .null }
        let process = Process()
        process.executableURL = python
        process.arguments = ["-I", "-B", script.path, weights.path, "--proposal"]
        process.environment = ["HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "TOKENIZERS_PARALLELISM": "false",
                               "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try input.fileHandleForWriting.write(contentsOf: Data((instruction + "\n").utf8))
        try input.fileHandleForWriting.close()
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while process.isRunning {
            guard clock.now < deadline else { return .null }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0,
              let bytes = try output.fileHandleForReading.read(upToCount: 2049), bytes.count <= 2048 else { return .null }
        return try JSONValue.parse(bytes)
    }
}
