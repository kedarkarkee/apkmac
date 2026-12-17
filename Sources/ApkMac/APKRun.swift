import AppKit
import Foundation

/// User-adjustable launch options (persisted).
enum LaunchOptions {
    static let profiles = ["phone", "phone-small", "foldable", "tablet", "tv", "wear", "auto"]

    static var profile: String {
        get { UserDefaults.standard.string(forKey: "profile") ?? "phone" }
        set { UserDefaults.standard.set(newValue, forKey: "profile") }
    }
    static var systemBars: Bool {
        get { UserDefaults.standard.bool(forKey: "systemBars") }
        set { UserDefaults.standard.set(newValue, forKey: "systemBars") }
    }
}

/// One APK being launched / running in apksim.
@MainActor
final class APKRun: ObservableObject, Identifiable {
    enum State: Equatable {
        case preparingToolchain
        case starting
        case running
        case finished
        case failed
    }

    let id = UUID()
    let apk: URL
    let fresh: Bool
    @Published private(set) var state: State = .preparingToolchain
    @Published private(set) var status = "Preparing…"
    @Published private(set) var title: String
    @Published private(set) var packageName: String?

    private(set) var logURL: URL?
    private(set) var crashReportURL: URL?
    private var process: Process?
    private var tail: [String] = []
    private var signatureMismatch = false
    /// apksim prints `DROIDSIM-RUN quit source=…` when the user closes the window
    /// (`source=window-window-close`) or runs `droidsim ctl … quit` (`source=ctl-quit`).
    /// Anything that goes wrong after that is shutdown noise.
    private var windowClosedByUser = false
    private var logHandle: FileHandle?
    private var stopRequested = false
    private var setupTask: Task<Void, Never>?

    var onFinish: ((APKRun, Outcome) -> Void)?

    enum Outcome {
        case ok
        case cancelled
        case signatureMismatch
        case error(title: String, message: String)
    }

    init(apk: URL, fresh: Bool = false) {
        self.apk = apk
        self.fresh = fresh
        self.title = apk.deletingPathExtension().lastPathComponent
    }

    var isActive: Bool { state != .finished && state != .failed }

    func start() {
        setupTask = Task { [weak self] in
            guard let self else { return }
            let cli: URL
            do {
                cli = try await Toolchain.shared.cli()
            } catch {
                guard !self.stopRequested else { return self.finish(.cancelled) }
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return self.finish(.error(title: "Couldn't set up apksim", message: msg))
            }
            guard !self.stopRequested else { return self.finish(.cancelled) }
            self.launch(cli: cli)
        }
    }

    func stop() {
        stopRequested = true
        if let process, process.isRunning {
            ProcessTree.terminateTree(root: process.processIdentifier)
        } else if state == .preparingToolchain {
            finish(.cancelled)
        }
    }

    // MARK: - Launch

    private func launch(cli: URL) {
        state = .starting
        status = "Starting \(apk.lastPathComponent)…"

        var args = ["apksim", "--", apk.path, "--profile", LaunchOptions.profile]
        if LaunchOptions.systemBars { args.append("--system-bars") }
        if fresh { args.append("--fresh") }

        let process = Process()
        process.executableURL = cli
        process.arguments = args
        process.environment = Shell.androidEnvironment()
        process.currentDirectoryURL = apk.deletingLastPathComponent()
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        openLog()
        // DispatchQueue.main is strictly FIFO, so lines are handled in order
        // and always before the exit handler below.
        let splitter = LineSplitter { [weak self] line in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(line) } }
        }
        let log = logHandle   // owned by the reader from here on; closed at EOF
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                try? log?.close()
                return
            }
            try? log?.write(contentsOf: data)
            splitter.feed(data)
        }
        process.terminationHandler = { [weak self] p in
            let code = p.terminationStatus
            let reason = p.terminationReason
            // Let trailing output land before evaluating it.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                splitter.flush()
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.processExited(code: code, reason: reason) } }
            }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            finish(.error(title: "Couldn't start apksim", message: error.localizedDescription))
        }
    }

    private func handle(_ line: String) {
        tail.append(line)
        if tail.count > 400 { tail.removeFirst(100) }

        if line.hasPrefix("droidsim: ") {
            // "droidsim: com.example: install skipped (…)"
            let body = line.dropFirst("droidsim: ".count)
            if let colon = body.range(of: ": ") {
                let pkg = String(body[..<colon.lowerBound])
                if pkg.contains("."), !pkg.contains(" ") { packageName = pkg }
                let message = String(body[colon.upperBound...])
                if state == .starting { status = Self.humanize(message) }
            }
        } else if line.hasPrefix("DROIDSIM-RUN window") {
            if let t = Self.field("title", in: line), !t.isEmpty { title = t }
            state = .running
            status = "Running"
            bringWindowToFront()
        } else if line.hasPrefix("DROIDSIM-RUN entry"), state == .starting {
            status = "Launching \(packageName ?? "app")…"
        }

        if line.hasPrefix("DROIDSIM-RUN quit ") || line.hasPrefix("DROIDSIM-RUN window-closed") {
            windowClosedByUser = true
        }

        if line.hasPrefix("droidsim_launcher: crash report: ") {
            crashReportURL = URL(fileURLWithPath: String(line.dropFirst("droidsim_launcher: crash report: ".count)))
        }

        if line.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") || line.contains("signatures do not match") {
            signatureMismatch = true
        }
    }

    private func processExited(code: Int32, reason: Process.TerminationReason) {
        logHandle = nil

        if stopRequested { return finish(.cancelled) }

        // Many apps crash in onDestroy/onDetachedFromEngine under apksim (e.g. a Bluetooth
        // plugin hitting the missing BluetoothAdapter). The user already closed the app, so
        // don't report a "crash" for it; it's still in the run log and last_crash.txt.
        if windowClosedByUser && code != 0 {
            NSLog("ApkMac: %@ exited with %d after its window was closed; treating as a normal close", title, code)
            return finish(.ok)
        }
        if reason == .uncaughtSignal { return finish(.cancelled) }

        switch code {
        case 0:
            finish(.ok)
        case 1:
            finish(.error(title: "\(title) crashed", message: crashSummary()))
        case 2 where signatureMismatch:
            finish(.signatureMismatch)
        case 2:
            finish(.error(title: "\(apk.lastPathComponent) couldn't start", message: droidsimMessages()))
        case 3:
            finish(.error(title: "\(title) stopped responding", message: "The app's main thread was blocked for too long (ANR)."))
        default:
            if tail.contains(where: { $0.contains("Unknown command") || $0.contains("Unmatched argument") }) {
                Task { await Toolchain.shared.invalidate() }
            }
            finish(.error(title: "apksim exited unexpectedly (code \(code))", message: droidsimMessages()))
        }
    }

    private func finish(_ outcome: Outcome) {
        guard isActive else { return }
        if case .ok = outcome { state = .finished } else if case .cancelled = outcome { state = .finished } else { state = .failed }
        onFinish?(self, outcome)
    }

    // MARK: - Helpers

    private func bringWindowToFront() {
        guard let root = process?.processIdentifier else { return }
        // The window belongs to `apksim_engine`, a grandchild of the launcher.
        let pids = Set(ProcessTree.descendants(of: root) + [root])
        for attempt in 0..<5 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(attempt)) {
                if let app = NSWorkspace.shared.runningApplications.first(where: { pids.contains($0.processIdentifier) }),
                   !app.isActive {
                    app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
                    _ = app.activate(options: [.activateAllWindows])
                }
            }
        }
    }

    private func openLog() {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ApkMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("\(apk.deletingPathExtension().lastPathComponent)-\(stamp).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        logURL = url
        logHandle = try? FileHandle(forWritingTo: url)
        Self.pruneLogs(in: dir)
    }

    private static func pruneLogs(in dir: URL, keep: Int = 30) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(keep) { try? fm.removeItem(at: old) }
    }

    private func droidsimMessages() -> String {
        let interesting = tail.filter {
            $0.hasPrefix("droidsim") || $0.hasPrefix("Failure") || $0.hasPrefix("error") || $0.hasPrefix("Error")
                || $0.contains(" E ") || $0.contains("Exception")
        }
        let lines = (interesting.isEmpty ? tail : interesting).suffix(8)
        return lines.map { Self.stripLogPrefix($0) }.joined(separator: "\n")
    }

    private func crashSummary() -> String {
        // apksim writes a tidy report: "reason: uncaught java.lang.Foo in thread …" + Java stack.
        if let url = crashReportURL, let report = try? String(contentsOf: url, encoding: .utf8) {
            let lines = report.components(separatedBy: "\n")
            let reason = lines.first { $0.hasPrefix("reason:") }
                .map { String($0.dropFirst("reason:".count)).trimmingCharacters(in: .whitespaces) }
            let frames = lines.filter { $0.hasPrefix("\tat ") }.prefix(4)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if let reason { return ([reason] + frames).joined(separator: "\n") }
        }
        if let idx = tail.lastIndex(where: { $0.contains("FATAL EXCEPTION") || $0.contains("AndroidRuntime") }) {
            return tail[idx...].prefix(10).map { Self.stripLogPrefix($0) }.joined(separator: "\n")
        }
        return droidsimMessages()
    }

    /// Drops the "12-17 15:10:01.653 53661 745039 I tag: " logcat prefix.
    static func stripLogPrefix(_ line: String) -> String {
        if let r = line.range(of: #"^\d\d-\d\d \d\d:\d\d:\d\d\.\d+\s+\d+\s+\d+\s+[VDIWEF]\s+"#, options: .regularExpression) {
            return String(line[r.upperBound...])
        }
        return line
    }

    static func field(_ name: String, in line: String) -> String? {
        guard let r = line.range(of: " \(name)=") else { return nil }
        return String(line[r.upperBound...])   // `title=` is always the last field
    }

    static func humanize(_ message: String) -> String {
        if message.hasPrefix("install skipped") { return "Already installed, launching…" }
        if message.hasPrefix("profile ") { return "Booting Android runtime…" }
        if message.hasPrefix("install") { return "Installing…" }
        return message.prefix(1).uppercased() + message.dropFirst()
    }
}
