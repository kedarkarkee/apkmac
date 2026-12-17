import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel.shared
    private var mainWindow: NSWindow?
    private var panels: [UUID: NSPanel] = [:]
    private var observers: [UUID: AnyCancellable] = [:]
    private var openedFilesAtLaunch = false

    static let apkType = UTType("com.android.package-archive") ?? UTType(filenameExtension: "apk") ?? .data

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.buildMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `ApkMac.app/Contents/MacOS/ApkMac some.apk` from a terminal.
        let cliFiles = CommandLine.arguments.dropFirst()
            .filter { $0.lowercased().hasSuffix(".apk") }
            .map { URL(fileURLWithPath: $0) }
        if !cliFiles.isEmpty { open(cliFiles) }

        refreshDefaultHandlerState()
        claimDefaultHandlerOnFirstLaunch()

        // Start (or verify) the toolchain right away so it's ready by the time it's needed.
        Task { _ = try? await Toolchain.shared.cli() }

        // Finder delivers documents just after launch; only show the main window
        // if the user opened the app itself.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            if !self.openedFilesAtLaunch && self.model.runs.isEmpty { self.showMainWindow() }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        open(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = model.runs.filter(\.isActive)
        if !active.isEmpty {
            let alert = NSAlert()
            alert.messageText = active.count == 1 ? "Quit and close \(active[0].title)?" : "Quit and close \(active.count) Android apps?"
            alert.informativeText = "Android apps launched by ApkMac will be stopped."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
            active.forEach { $0.stop() }
        }
        return .terminateNow
    }

    // MARK: Opening APKs

    func open(_ urls: [URL]) {
        openedFilesAtLaunch = true
        for url in urls {
            guard url.pathExtension.lowercased() == "apk" else {
                showError(title: "“\(url.lastPathComponent)” isn't an APK",
                          message: "apksim can run single .apk files. Split bundles (.apks, .xapk, .aab) aren't supported.")
                continue
            }
            launch(url, fresh: false)
        }
    }

    private func launch(_ apk: URL, fresh: Bool) {
        NSDocumentController.shared.noteNewRecentDocumentURL(apk)
        let run = APKRun(apk: apk, fresh: fresh)
        run.onFinish = { [weak self] run, outcome in self?.runFinished(run, outcome) }
        model.runs.append(run)
        showPanel(for: run)
        run.start()
    }

    private func runFinished(_ run: APKRun, _ outcome: APKRun.Outcome) {
        closePanel(for: run.id)
        model.runs.removeAll { $0.id == run.id }

        switch outcome {
        case .ok, .cancelled:
            break
        case .signatureMismatch:
            let alert = NSAlert()
            alert.messageText = "A different build of \(run.packageName ?? "this app") is already installed"
            alert.informativeText = "It was signed with a different key, so it can't be updated in place. Reset the app's apksim data and install this APK instead?"
            alert.addButton(withTitle: "Reset & Launch")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn {
                launch(run.apk, fresh: true)
                return
            }
        case .error(let title, let message):
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Try Again")
            let reveal = run.crashReportURL ?? run.logURL
            if reveal != nil { alert.addButton(withTitle: run.crashReportURL != nil ? "Show Crash Report" : "Show Log") }
            NSApp.activate()
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                launch(run.apk, fresh: false)
                return
            case .alertThirdButtonReturn:
                if let reveal { NSWorkspace.shared.activateFileViewerSelecting([reveal]) }
            default: break
            }
        }
        quitIfIdle()
    }

    /// When launched from Finder just to run an APK, don't linger once it's closed.
    private func quitIfIdle() {
        if model.runs.isEmpty && !(mainWindow?.isVisible ?? false) {
            NSApp.terminate(nil)
        }
    }

    // MARK: Windows

    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        if mainWindow == nil {
            let view = MainView(
                openPanel: { [weak self] in self?.chooseAPK() },
                open: { [weak self] urls in self?.open(urls) },
                makeDefault: { [weak self] in self?.makeDefaultHandler() },
                retrySetup: { Task { await Toolchain.shared.invalidate(); _ = try? await Toolchain.shared.cli() } }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "ApkMac"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 480, height: 470))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("MainWindow")
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        // Keep running quietly (no Dock icon) while Android apps are open.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.model.runs.isEmpty { NSApp.terminate(nil) } else { NSApp.setActivationPolicy(.accessory) }
        }
    }

    @objc func chooseAPK() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.apkType]
        panel.allowsMultipleSelection = true
        panel.message = "Choose an Android app to run"
        NSApp.activate()
        if panel.runModal() == .OK { open(panel.urls) }
    }

    private func showPanel(for run: APKRun) {
        if !(mainWindow?.isVisible ?? false) { NSApp.setActivationPolicy(.accessory) }
        let panel = NSPanel(contentViewController: NSHostingController(rootView: LaunchPanelView(run: run)))
        panel.styleMask = [.titled, .fullSizeContentView, .nonactivatingPanel]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.center()
        // Cascade simultaneous launches.
        if let frame = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            let offset = CGFloat(panels.count) * 30
            panel.setFrameTopLeftPoint(NSPoint(x: frame.midX - 200 + offset, y: frame.midY + 120 - offset))
        }
        panel.orderFrontRegardless()
        panels[run.id] = panel

        // Hide the panel as soon as the Android window is up.
        observers[run.id] = run.$state.sink { [weak self] state in
            if state == .running { DispatchQueue.main.async { self?.closePanel(for: run.id) } }
        }
    }

    private func closePanel(for id: UUID) {
        panels.removeValue(forKey: id)?.close()
        observers.removeValue(forKey: id)
    }

    private func showError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    // MARK: Default handler for .apk

    private func refreshDefaultHandlerState() {
        let current = NSWorkspace.shared.urlForApplication(toOpen: Self.apkType)
        model.isDefaultHandler = current?.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
    }

    private func claimDefaultHandlerOnFirstLaunch() {
        let key = "ClaimedDefaultHandler"
        guard !UserDefaults.standard.bool(forKey: key), Bundle.main.bundlePath.hasSuffix(".app") else { return }
        UserDefaults.standard.set(true, forKey: key)
        if !model.isDefaultHandler { makeDefaultHandler() }
    }

    func makeDefaultHandler() {
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: Self.apkType) { [weak self] error in
            DispatchQueue.main.async {
                if let error { NSLog("ApkMac: couldn't become default .apk handler: \(error)") }
                self?.refreshDefaultHandlerState()
            }
        }
    }

    // MARK: Menu

    private static func buildMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About ApkMac", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide ApkMac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit ApkMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open APK…", action: #selector(AppDelegate.chooseAPK), keyEquivalent: "o")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        return main
    }
}
