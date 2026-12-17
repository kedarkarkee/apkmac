import Foundation
import Darwin

/// Splits a byte stream into lines on `\n` *and* `\r`, so carriage-return
/// progress bars (`[####] 42%`) arrive as separate updates.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let onLine: (String) -> Void
    private let lock = NSLock()

    init(onLine: @escaping (String) -> Void) { self.onLine = onLine }

    func feed(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        while let idx = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer[buffer.startIndex..<idx]
            buffer.removeSubrange(buffer.startIndex...idx)
            emit(lineData)
        }
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        if !buffer.isEmpty { emit(buffer); buffer.removeAll() }
    }

    private func emit(_ data: Data) {
        let line = String(decoding: data, as: UTF8.self)
        if !line.trimmingCharacters(in: .whitespaces).isEmpty { onLine(line) }
    }
}

enum Shell {
    /// Environment for every Android CLI invocation. GUI apps launched from
    /// Finder get a minimal environment, so make sure the essentials exist.
    static func androidEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = Toolchain.homeDirectory
        let basePath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = [env["PATH"], basePath].compactMap { $0 }.joined(separator: ":")
        env["ANDROID_CLI_APKSIM"] = "1"   // apksim is still behind a flag in the Android CLI
        env["TERM"] = env["TERM"] ?? "dumb"
        for (k, v) in extra { env[k] = v }
        return env
    }

    struct Result {
        let status: Int32
        let output: String
    }

    /// Runs a process to completion, streaming merged stdout/stderr lines.
    static func run(_ executable: URL,
                    _ arguments: [String],
                    environment: [String: String] = androidEnvironment(),
                    timeout: TimeInterval? = nil,
                    onLine: ((String) -> Void)? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let collected = Collected()
        let splitter = LineSplitter { line in
            collected.append(line)
            onLine?(line)
        }
        let eof = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                eof.signal()
            } else {
                splitter.feed(data)
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
                process.terminationHandler = { p in
                    // Give the reader a moment to drain; a grandchild that inherited
                    // the pipe must not be able to hang us forever.
                    _ = eof.wait(timeout: .now() + 2)
                    splitter.flush()
                    cont.resume(returning: Result(status: p.terminationStatus, output: collected.text))
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    pipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                    return
                }
                if let timeout {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { ProcessTree.terminateTree(root: process.processIdentifier) }
                    }
                }
            }
        } onCancel: {
            if process.isRunning { ProcessTree.terminateTree(root: process.processIdentifier) }
        }
    }

    private final class Collected: @unchecked Sendable {
        private var lines: [String] = []
        private let lock = NSLock()
        func append(_ l: String) { lock.lock(); lines.append(l); if lines.count > 2000 { lines.removeFirst(500) }; lock.unlock() }
        var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }
    }
}

/// Minimal process-table helpers (the Android CLI launcher spawns
/// `android-cli`, which spawns `apksim_engine`, the process that owns the window).
enum ProcessTree {
    static func allProcesses() -> [(pid: pid_t, ppid: pid_t)] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [] }
        let n = size / MemoryLayout<kinfo_proc>.stride
        return procs.prefix(n).map { ($0.kp_proc.p_pid, $0.kp_eproc.e_ppid) }
    }

    /// All descendants of `root`, deepest first.
    static func descendants(of root: pid_t) -> [pid_t] {
        let table = allProcesses()
        var result: [pid_t] = []
        var frontier = [root]
        while let current = frontier.popLast() {
            let kids = table.filter { $0.ppid == current }.map(\.pid)
            result.append(contentsOf: kids)
            frontier.append(contentsOf: kids)
        }
        return result.reversed()
    }

    static func terminateTree(root: pid_t, signal sig: Int32 = SIGTERM) {
        for pid in descendants(of: root) { kill(pid, sig) }
        kill(root, sig)
    }
}
