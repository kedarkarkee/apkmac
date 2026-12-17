import Foundation

/// What the UI shows while the toolchain is being prepared.
@MainActor
final class SetupStatus: ObservableObject {
    static let shared = SetupStatus()

    enum Phase: Equatable {
        case unknown
        case checking
        case downloadingCLI
        case bootstrappingCLI
        case downloadingRuntime
        case updatingCLI
        case ready
        case failed(String)
    }

    @Published var phase: Phase = .unknown
    @Published var progress: Double?          // 0...1, nil = indeterminate
    @Published var detail: String = ""
    @Published var cliPath: String?
    @Published var runtimeVersion: String?

    var isBusy: Bool {
        switch phase {
        case .checking, .downloadingCLI, .bootstrappingCLI, .downloadingRuntime, .updatingCLI: return true
        default: return false
        }
    }

    var headline: String {
        switch phase {
        case .unknown: return "apksim not checked yet"
        case .checking: return "Checking for apksim…"
        case .downloadingCLI: return "Downloading Android CLI…"
        case .bootstrappingCLI: return "Setting up Android CLI…"
        case .downloadingRuntime: return "Downloading apksim runtime (≈280 MB, first run only)…"
        case .updatingCLI: return "Updating Android CLI…"
        case .ready: return "apksim ready"
        case .failed(let msg): return "Setup failed: \(msg)"
        }
    }

    func set(_ phase: Phase, progress: Double? = nil, detail: String = "") {
        self.phase = phase
        self.progress = progress
        self.detail = detail
    }
}

enum ToolchainError: LocalizedError {
    case unsupportedMachine
    case downloadFailed(String)
    case bootstrapFailed(String)
    case apksimUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedMachine:
            return "apksim only runs on Apple silicon Macs."
        case .downloadFailed(let m):
            return "Couldn't download the Android CLI. Check your internet connection.\n\n\(m)"
        case .bootstrapFailed(let m):
            return "The Android CLI was downloaded but failed to initialise.\n\n\(m)"
        case .apksimUnavailable(let m):
            return "The Android CLI is installed but apksim couldn't be started.\n\n\(m)"
        }
    }
}

/// Locates (or silently installs) the Android CLI and makes sure its apksim
/// pack is downloaded. All callers share one in-flight setup.
actor Toolchain {
    static let shared = Toolchain()

    /// Official per-user install location used by Google's `install.sh`.
    static let managedCLI = URL(fileURLWithPath: homeDirectory)
        .appendingPathComponent(".local/bin/android")

    /// `$HOME` first (that's what the Android CLI itself uses), then the account's home.
    nonisolated static var homeDirectory: String {
        ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
    }
    static let cliDownloadURL = URL(string: "https://dl.google.com/android/cli/latest/darwin_arm64/android")!

    private static let cachedPathKey = "AndroidCLIPath"

    private var verifiedCLI: URL?
    private var inFlight: Task<URL, Error>?

    /// Returns a verified Android CLI executable, installing it if needed.
    func cli() async throws -> URL {
        if let verifiedCLI, FileManager.default.isExecutableFile(atPath: verifiedCLI.path) {
            return verifiedCLI
        }
        if let inFlight { return try await inFlight.value }

        let task = Task { try await self.setUp() }
        inFlight = task
        defer { inFlight = nil }
        do {
            let url = try await task.value
            verifiedCLI = url
            UserDefaults.standard.set(url.path, forKey: Self.cachedPathKey)
            return url
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            await status(.failed(msg.components(separatedBy: "\n").first ?? msg))
            throw error
        }
    }

    /// Forget the cached CLI (e.g. after it vanished or apksim stopped working).
    func invalidate() {
        verifiedCLI = nil
        UserDefaults.standard.removeObject(forKey: Self.cachedPathKey)
    }

    // MARK: - Setup

    private func setUp() async throws -> URL {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        guard machine == "arm64" else { throw ToolchainError.unsupportedMachine }

        await status(.checking)

        // 1. Reuse any Android CLI that already has working apksim support.
        var lastFailure = ""
        let candidates = Self.candidates()
        NSLog("ApkMac: Android CLI candidates: %@", candidates.map(\.path).joined(separator: ", "))
        for candidate in candidates {
            switch await verify(candidate) {
            case .ok:
                NSLog("ApkMac: using Android CLI at %@", candidate.path)
                return candidate
            case .failed(let out):
                NSLog("ApkMac: %@ has no working apksim: %@", candidate.path, Self.tail(out, lines: 3))
                lastFailure = out
            }
        }

        // 2. An existing CLI that's just too old? Let it self-update once.
        if let existing = Self.candidates().first {
            await status(.updatingCLI)
            _ = try? await Shell.run(existing, ["update"], timeout: 600)
            if case .ok = await verify(existing) { return existing }
        }

        // 3. Nothing usable: install the official standalone CLI ourselves,
        //    mirroring Google's install.sh (minus editing shell profiles).
        NSLog("ApkMac: no usable Android CLI found; installing to %@", Self.managedCLI.path)
        try await installManagedCLI()
        switch await verify(Self.managedCLI) {
        case .ok: return Self.managedCLI
        case .failed(let out):
            throw ToolchainError.apksimUnavailable(Self.tail(out.isEmpty ? lastFailure : out))
        }
    }

    /// Possible Android CLI locations, most preferred first, existing files only.
    static func candidates() -> [URL] {
        let fm = FileManager.default
        let home = homeDirectory
        let env = ProcessInfo.processInfo.environment
        var paths: [String] = []
        if let cached = UserDefaults.standard.string(forKey: cachedPathKey) { paths.append(cached) }
        paths.append(managedCLI.path)
        paths += ["/opt/homebrew/bin/android", "/usr/local/bin/android"]
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = env[key] { paths.append("\(sdk)/cmdline-tools/latest/bin/android") }
        }
        paths.append("\(home)/Library/Android/sdk/cmdline-tools/latest/bin/android")
        for dir in (env["PATH"] ?? "").split(separator: ":") { paths.append("\(dir)/android") }

        var seen = Set<String>()
        return paths
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            .filter { seen.insert($0.path).inserted }
            .filter { fm.isExecutableFile(atPath: $0.path) }
            .filter { !$0.path.contains("/tools/bin/") || $0.path.contains("cmdline-tools") } // skip the legacy SDK `android` script
    }

    private enum Verification { case ok, failed(String) }

    /// `android apksim -- version` both proves apksim works and, on first use,
    /// downloads the apksim pack (with a progress bar we parse).
    private func verify(_ cli: URL) async -> Verification {
        await MainActor.run { SetupStatus.shared.cliPath = cli.path }
        do {
            let result = try await Shell.run(cli, ["apksim", "--", "version"], timeout: 1800) { line in
                Task { await Toolchain.handleSetupLine(line) }
            }
            if result.status == 0, let line = result.output
                .components(separatedBy: "\n").last(where: { $0.hasPrefix("droidsim ") }) {
                let version = line.components(separatedBy: " (").first ?? line
                await MainActor.run {
                    SetupStatus.shared.runtimeVersion = version
                    SetupStatus.shared.set(.ready, detail: cli.path)
                }
                return .ok
            }
            return .failed(result.output)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @MainActor
    private static func handleSetupLine(_ line: String) {
        let status = SetupStatus.shared
        if line.contains("Downloading apksim pack") || (status.phase == .downloadingRuntime && line.contains("%")) {
            status.set(.downloadingRuntime, progress: percent(in: line), detail: sizeInfo(in: line))
        } else if line.contains("Unpacking embedded installation") {
            status.set(.bootstrappingCLI)
        }
    }

    private func installManagedCLI() async throws {
        await status(.downloadingCLI, progress: 0)
        let fm = FileManager.default
        let dest = Self.managedCLI
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

        let tmp: URL
        do {
            tmp = try await Downloader.download(Self.cliDownloadURL) { fraction in
                Task { @MainActor in SetupStatus.shared.progress = fraction }
            }
        } catch {
            throw ToolchainError.downloadFailed(error.localizedDescription)
        }

        // Sanity check: must be an arm64 Mach-O, not an error page.
        let head = (try? FileHandle(forReadingFrom: tmp).read(upToCount: 4)) ?? Data()
        guard head == Data([0xCF, 0xFA, 0xED, 0xFE]) else {
            try? fm.removeItem(at: tmp)
            throw ToolchainError.downloadFailed("Unexpected file received from \(Self.cliDownloadURL.host ?? "Google").")
        }

        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        try fm.moveItem(at: tmp, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        removexattr(dest.path, "com.apple.quarantine", 0)

        // Same "force first download" step Google's installer performs.
        await status(.bootstrappingCLI)
        let env = Shell.androidEnvironment(extra: ["ANDROID_CLI_FRESH_INSTALL": "1", "ANDROID_CLI_INSTALL_SOURCE": ""])
        let result = try await Shell.run(dest, [], environment: env, timeout: 900) { line in
            Task { await Toolchain.handleSetupLine(line) }
        }
        guard result.status == 0 else { throw ToolchainError.bootstrapFailed(Self.tail(result.output)) }
    }

    private func status(_ phase: SetupStatus.Phase, progress: Double? = nil) async {
        await MainActor.run { SetupStatus.shared.set(phase, progress: progress) }
    }

    // MARK: - Parsing helpers

    nonisolated static func percent(in line: String) -> Double? {
        guard let r = line.range(of: #"(\d{1,3})%"#, options: .regularExpression) else { return nil }
        return Double(line[r].dropLast()).map { min($0, 100) / 100 }
    }

    nonisolated static func sizeInfo(in line: String) -> String {
        guard let r = line.range(of: #"\(\s*[\d.]+ \w+/\s*[\d.]+ \w+\)"#, options: .regularExpression) else { return "" }
        return String(line[r]).replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: "/ ", with: " / ")
    }

    nonisolated static func tail(_ text: String, lines: Int = 12) -> String {
        text.components(separatedBy: "\n").suffix(lines).joined(separator: "\n")
    }
}

/// URLSession download with progress reporting.
enum Downloader {
    static func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let delegate = Delegate(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { cont in
            delegate.continuation = cont
            session.downloadTask(with: url).resume()
        }
    }

    private final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let progress: @Sendable (Double) -> Void
        var continuation: CheckedContinuation<URL, Error>?

        init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                continuation?.resume(throwing: URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
                continuation = nil
                return
            }
            // The temp file is deleted when this method returns, so move it now.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("android-cli-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: location, to: kept)
                continuation?.resume(returning: kept)
            } catch {
                continuation?.resume(throwing: error)
            }
            continuation = nil
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { continuation?.resume(throwing: error); continuation = nil }
        }
    }
}
