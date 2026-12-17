import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()
    @Published var runs: [APKRun] = []
    @Published var isDefaultHandler = false
    @Published var profile = LaunchOptions.profile { didSet { LaunchOptions.profile = profile } }
    @Published var systemBars = LaunchOptions.systemBars { didSet { LaunchOptions.systemBars = systemBars } }
}

// MARK: - Main window

struct MainView: View {
    @ObservedObject var model = AppModel.shared
    @ObservedObject var setup = SetupStatus.shared
    @State private var dropTargeted = false
    let openPanel: () -> Void
    let open: ([URL]) -> Void
    let makeDefault: () -> Void
    let retrySetup: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dropZone
            options
            Divider()
            runtimeStatus
            if !model.runs.isEmpty {
                Divider()
                runningList
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 440)
    }

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 40))
                .foregroundStyle(.green)
            Text("Drop an APK here").font(.title3.weight(.semibold))
            Text("or double-click any .apk in Finder").foregroundStyle(.secondary).font(.callout)
            Button("Choose APK…", action: openPanel).keyboardShortcut("o")
        }
        .frame(maxWidth: .infinity, minHeight: 170)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.4))
        )
        .background(RoundedRectangle(cornerRadius: 14).fill(dropTargeted ? Color.accentColor.opacity(0.08) : .clear))
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { open([url]) } }
                }
            }
            return true
        }
    }

    private var options: some View {
        HStack(spacing: 20) {
            Picker("Device", selection: $model.profile) {
                ForEach(LaunchOptions.profiles, id: \.self) { Text($0.capitalized).tag($0) }
            }
            .frame(maxWidth: 220)
            Toggle("Show system bars", isOn: $model.systemBars)
        }
    }

    private var runtimeStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                statusIcon
                Text(setup.headline).font(.callout.weight(.medium))
                Spacer()
                if case .failed = setup.phase { Button("Retry", action: retrySetup) }
            }
            if setup.isBusy {
                if let p = setup.progress { ProgressView(value: p) } else { ProgressView().progressViewStyle(.linear) }
                if !setup.detail.isEmpty { Text(setup.detail).font(.caption).foregroundStyle(.secondary) }
            } else if setup.phase == .ready {
                Text([setup.runtimeVersion, setup.cliPath.map { "via \(($0 as NSString).abbreviatingWithTildeInPath)" }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch setup.phase {
        case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unknown: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        default: ProgressView().controlSize(.small)
        }
    }

    private var runningList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Apps").font(.headline)
            ForEach(model.runs) { run in RunRow(run: run) }
        }
    }

    private var footer: some View {
        HStack {
            if model.isDefaultHandler {
                Label("Default app for .apk files", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Make ApkMac the default for .apk files", action: makeDefault).controlSize(.small)
            }
            Spacer()
            Link("Android SDK Terms", destination: URL(string: "https://developer.android.com/studio/terms")!)
                .font(.caption)
        }
    }
}

struct RunRow: View {
    @ObservedObject var run: APKRun
    var body: some View {
        HStack {
            Image(systemName: run.state == .running ? "app.badge.checkmark" : "hourglass")
                .foregroundStyle(run.state == .running ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(run.title).lineLimit(1)
                Text(run.packageName ?? run.apk.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(run.status).font(.caption).foregroundStyle(.secondary)
            Button("Stop") { run.stop() }.controlSize(.small)
        }
    }
}

// MARK: - Launch progress panel (shown while an APK is starting)

struct LaunchPanelView: View {
    @ObservedObject var run: APKRun
    @ObservedObject var setup = SetupStatus.shared

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: run.apk.path))
                .resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                Text(run.apk.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(statusText).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if run.state == .preparingToolchain, let p = setup.progress {
                    ProgressView(value: p)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack {
                    if run.state == .preparingToolchain, !setup.detail.isEmpty {
                        Text(setup.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { run.stop() }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private var statusText: String {
        if run.state == .preparingToolchain {
            return setup.phase == .ready || setup.phase == .unknown ? "Preparing…" : setup.headline
        }
        return run.status
    }
}
