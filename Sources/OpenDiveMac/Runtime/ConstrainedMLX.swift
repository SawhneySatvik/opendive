import Darwin
import Foundation
import OpenDiveCore

/// One local, serialized decoder per explicitly configured session. No shell,
/// inherited provider credentials, network listener, screen data or chat history.
public actor ConstrainedMLX: LocalPlanProvider {
    private let python, script, weights: URL
    private let idleLimit: Duration
    private let deadline: Duration
    private var worker: Worker?
    private var pending = false
    private var idle: Task<Void, Never>?
    public private(set) var launchCount = 0

    public init(python: URL, script: URL, weights: URL,
                idleLimit: Duration = .seconds(120), deadline: Duration = .seconds(15)) {
        self.python = python
        self.script = script
        self.weights = weights
        self.idleLimit = idleLimit
        self.deadline = deadline
    }

    private struct Request: Encodable { let id, instruction: String }

    /// File descriptors only travel to this child. No filesystem socket, no
    /// blocking reads and no SIGPIPE if the interpreter exits between calls.
    private final class Worker {
        let process = Process()
        let channel: FileHandle

        init(python: URL, script: URL, weights: URL) throws {
            var sockets = [Int32](repeating: -1, count: 2)
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw Failure.channel }
            channel = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
            let child = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
            defer { try? child.close() }
            var yes: Int32 = 1
            guard fcntl(sockets[0], F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
            else { throw Failure.channel }
            process.executableURL = python
            process.arguments = ["-I", "-B", script.path, weights.path, "--worker"]
            process.environment = ["HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "TOKENIZERS_PARALLELISM": "false",
                                   "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
            process.standardInput = child
            process.standardOutput = child
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func send(_ data: Data) throws {
            let sent = data.withUnsafeBytes { Darwin.send(channel.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            guard sent == data.count else { throw Failure.channel }
        }

        func receive(into data: inout Data) throws -> Bool {
            var bytes = [UInt8](repeating: 0, count: 2049)
            let n = recv(channel.fileDescriptor, &bytes, 2049, MSG_DONTWAIT)
            if n < 0 && (errno == EAGAIN || errno == EINTR) { return false }
            guard n > 0, data.count + n <= 2048 else { throw Failure.channel }
            data.append(contentsOf: bytes.prefix(n))
            guard let index = data.firstIndex(of: 10) else { return false }
            guard index == data.count - 1 else { throw Failure.frame }
            return true
        }

        func shutdown() {
            try? channel.close()
            if process.isRunning { process.terminate() }
        }
        deinit { shutdown() }
    }

    private enum Failure: Error { case channel, frame, timeout, busy }

    public func close() {
        idle?.cancel()
        idle = nil
        worker?.shutdown()
        worker = nil
    }

    private func expire(_ id: Int) {
        if id == launchCount && !pending && !Task.isCancelled { close() }
    }

    public func propose(_ instruction: String) async throws -> JSONValue {
        guard !pending else { throw Failure.busy }
        guard !instruction.isEmpty, instruction.utf8.count <= 320,
              instruction.rangeOfCharacter(from: .controlCharacters) == nil else { return .null }
        try Task.checkCancellation()
        pending = true
        defer { pending = false }
        idle?.cancel()
        let clock = ContinuousClock()
        let limit = clock.now + deadline
        do {
            if worker?.process.isRunning != true {
                worker = try Worker(python: python, script: script, weights: weights)
                launchCount += 1
            }
            guard let current = worker else { throw Failure.channel }
            let id = UUID().uuidString
            var frame = try JSONEncoder().encode(Request(id: id, instruction: instruction))
            frame.append(10)
            try current.send(frame)
            var data = Data()
            while true {
                try Task.checkCancellation()
                guard worker === current else { throw CancellationError() }
                guard clock.now < limit else { throw Failure.timeout }
                if try current.receive(into: &data) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard case .object(let reply) = try JSONValue.parse(data), reply.count == 2,
                  reply["id"] == .string(id), case .array(let steps) = reply["steps"], steps.count <= 4
            else { throw Failure.frame }
            let generation = launchCount
            idle = Task { [weak self, idleLimit] in
                do { try await Task.sleep(for: idleLimit) } catch { return }
                await self?.expire(generation)
            }
            return .array(steps)
        } catch {
            // A late response can never belong to a subsequent task.
            close()
            throw error
        }
    }
}
