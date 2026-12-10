import AppKit
import Combine
import ProcopticonCore
import ProcopticonExpressions
import SwiftUI

@main
struct ProcopticonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var settings = AppSettings.shared

    init() {
        ExceptionNotes.install()
        // Ahead of the window, not after it: the first sample takes a few hundred milliseconds,
        // and started from applicationDidFinishLaunching it only began once the window had been
        // built, which then stood empty for that long.
        AppDelegate.startSampling()
    }

    var body: some Scene {
        Window("Procopticon", id: "main") {
            MainView()
                .environmentObject(settings)
        }
        .defaultSize(width: 1180, height: 760)
        // The window keeps its frame itself (see MainView), and nothing else of it needs restoring.
        // Restoring it, as macOS does when the app is reopened after it crashed or was killed, lays
        // the window out from inside AppKit's restoration; the toolbar was then attached there
        // (see MainToolbar.install), where NSToolbar throws loading its items, and the app
        // crashed at every reopening.
        .restorationBehavior(.disabled)
        .commands { AppCommands() }

        MenuBarExtra(isInserted: Binding(
            get: { settings.showMenuBarExtra },
            set: { if settings.showMenuBarExtra != $0 { settings.showMenuBarExtra = $0 } })) {
            MenuBarContent()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Gives the process store what it needs from the app and its settings, and starts it. Called
    /// as the app starts (see `ProcopticonApp.init`); calling it again does nothing more.
    static func startSampling() {
        let store = ProcessStore.shared
        guard store.expressionEngine == nil else { return }
        store.expressionEngine = ProcessExpressionEngine()
        store.applicationPids = ApplicationPids.current
        store.applicationResponsiveness = ApplicationResponsiveness.current
        // Mach ports are only counted while their column is showing; see OutlineTable's visibility keys.
        store.wantsPortCounts = {
            UserDefaults.standard.stringArray(forKey: "ProcessTree.shownColumns")?.contains("ports") == true
        }
        AppSettings.shared.apply()
        store.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // As root, scans run a copy of the helper that only root can change (or run in-process).
        IsolatedScanner.executablePath = geteuid() == 0
            ? TrustedHelper.installCopy(of: Elevation.helperURL.path)
            : Elevation.helperURL.path
        AppSettings.shared.applyAppearance()
        AppSettings.shared.applyAccentColor()
        Self.startSampling()
        AlertMonitor.shared.start()
        SensorMonitor.shared.start()
        // Prefetch launchd jobs in the background so the Services tab opens instantly.
        ServiceStore.shared.refresh()
        if AppSettings.shared.elevateAtLaunch, Elevation.shared.mode == .standard {
            Task { @MainActor in
                try? await Elevation.shared.startHelper()
            }
        }
        ResourceHistoryWindow.restore()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { LaunchArguments.apply() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ResourceHistoryWindow.saveState()
        Elevation.shared.stopLocalStreams()
        Elevation.shared.stopHelper()
        TrustedHelper.removeOwnCopy()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppSettings.shared.showMenuBarExtra && !ResourceHistoryWindow.isOpen
    }
}

struct AppCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Procopticon") { AboutPanel.show() }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsWindow.open() }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) { FileMenuItems() }
        CommandGroup(after: .toolbar) {
            ViewMenuUpdateItems()
            Divider()
            ViewMenuFilterItems()
            Divider()
            ViewMenuWindowItems()
        }
        ToolbarCommands()
        CommandGroup(after: .toolbar) {
            Menu("Saved Filters") { SavedFiltersMenuItems(shortcuts: true) }
        }
        CommandMenu("Process") { ProcessMenuItems() }
        CommandMenu("Tools") { ToolsMenuItems() }
    }
}

private func elevateFromMenu() {
    Task { @MainActor in
        do { try await Elevation.shared.startHelper() } catch let e as PrivilegedError where e == .cancelled {
        } catch { Alerts.error("Unable to elevate", error.localizedDescription) }
    }
}

@MainActor
private func relaunchAsRootFromMenu() {
    do {
        try Elevation.relaunchAsRoot()
        NSApp.terminate(nil)
    } catch let e as PrivilegedError where e == .cancelled {
    } catch {
        Alerts.error("Unable to relaunch", error.localizedDescription)
    }
}

struct FileMenuItems: View {
    var body: some View {
        Button("Run Program…") { RunWindow.open(asRoot: false) }
            .keyboardShortcut("n")
        Button("Run Program as Root…") { RunWindow.open(asRoot: true) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        Divider()
        Button("Show Details for All Processes") { elevateFromMenu() }
            .disabled(Elevation.shared.mode != .standard)
        Button("Relaunch as Root…") { relaunchAsRootFromMenu() }
            .disabled(Elevation.shared.mode == .root)
        Divider()
        Button("Export Process List…") { TableExport.saveProcessList() }
        .keyboardShortcut("s")
        Button("Inspect Executable…") { InspectorWindow.choose() }
            .keyboardShortcut("o")
    }
}

struct ViewMenuUpdateItems: View {
    @ObservedObject private var settings = AppSettings.shared
    // Not ProcessStore itself: its revision changes on every sample, and menu content that
    // observes it is rebuilt each time, so open menus flicker and submenus close.
    @ObservedObject private var pause = PauseState.shared

    var body: some View {
        Button("System Information") { SystemInfoWindow.open() }
            .keyboardShortcut("i")
        Button("Resource History") { ResourceHistoryWindow.open() }
            .keyboardShortcut("g", modifiers: [.command, .option])
        Button("Refresh") { ProcessStore.shared.refreshNow() }
            .keyboardShortcut("r")
        Toggle("Pause Updates", isOn: Binding(get: { pause.paused }, set: { ProcessStore.shared.paused = $0 }))
            .keyboardShortcut("p", modifiers: [.command, .option])
        Picker("Update Interval", selection: $settings.refreshInterval) {
            ForEach([0.5, 1, 2, 3, 5, 10], id: \.self) { v in
                Text(v < 1 ? "\(Int(v * 1000)) ms" : "\(Int(v)) s").tag(v)
            }
        }
    }
}

/// `ProcessStore.paused` alone, for menus; see `ViewMenuUpdateItems`.
@MainActor
final class PauseState: ObservableObject {
    static let shared = PauseState()
    @Published private(set) var paused = ProcessStore.shared.paused
    private var subscription: AnyCancellable?

    private init() {
        subscription = ProcessStore.shared.$paused
            .removeDuplicates()
            .sink { [weak self] in self?.paused = $0 }
    }
}

struct ViewMenuFilterItems: View {
    @ObservedObject private var settings = AppSettings.shared
    /// Observed so Reset Process Filters updates when a process is focused.
    @ObservedObject private var selection = ProcessSelection.shared

    var body: some View {
        Toggle("Show Processes as Tree", isOn: $settings.treeView)
            .keyboardShortcut("t", modifiers: [.command, .option])
        Toggle("Show Totals for Collapsed Rows", isOn: $settings.aggregateCollapsedStats)
            .disabled(!settings.treeView)
        Toggle("Show Only Applications", isOn: $settings.onlyApplications)
            .keyboardShortcut("a", modifiers: [.command, .option])
        Toggle("Show Only My Processes", isOn: $settings.hideOtherUsers)
            .keyboardShortcut("u", modifiers: [.command, .option])
        Toggle("Hide System Processes", isOn: $settings.hideSystemProcesses)
        Menu(AppleProcessFilter.menuTitle) {
            ForEach(AppleProcessFilter.allCases, id: \.self) { choice in
                Toggle(choice.title, isOn: Binding(
                    get: { settings.appleProcessFilter == choice },
                    set: { if $0 { settings.appleProcessFilter = choice } }))
                    .help(choice.help)
            }
        }
        Toggle("Hide Zombie Processes", isOn: $settings.hideZombies)
        Toggle("Show Only Applications Not Responding", isOn: $settings.onlyNotResponding)
        Button("Reset Process Filters") { settings.resetProcessFilters() }
            .disabled(!settings.hasProcessFilters)
        Divider()
        Toggle("Use Regular Expressions in Search", isOn: $settings.searchUsesRegex)
            .keyboardShortcut("r", modifiers: [.command, .option])
        Toggle("Use JavaScript in Process Search", isOn: $settings.searchUsesJavaScript)
            .keyboardShortcut("j", modifiers: [.command, .option])
        Button("Expression Reference") { ExpressionReferenceWindow.open() }
    }
}

struct ViewMenuWindowItems: View {
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Picker("Appearance", selection: $settings.appearance) {
            ForEach(AppSettings.AppearanceMode.allCases) { Text($0.rawValue).tag($0) }
        }
        Toggle("Fixed-Width Font in Process List", isOn: $settings.processListMonospaced)
        Toggle("Show Status Bar", isOn: $settings.showStatusBar)
        Toggle("Show in Menu Bar", isOn: $settings.showMenuBarExtra)
        Toggle("Always on Top", isOn: $settings.alwaysOnTop)
        Divider()
        Button("Find") { NotificationCenter.default.post(name: .focusSearch, object: nil) }
            .keyboardShortcut("f")
    }
}

struct ProcessMenuItems: View {
    @ObservedObject private var selection = ProcessSelection.shared

    var body: some View {
        let items = selection.items.filter { !$0.isRemoved }
        ProcessMenuSignalItems(items: items)
        Divider()
        ProcessMenuInfoItems(items: items)
    }
}

struct ProcessMenuSignalItems: View {
    let items: [ProcessItem]

    var body: some View {
        Button("Terminate") { ProcessActions.terminate(items) }
            .keyboardShortcut(.delete)
            .disabled(items.isEmpty)
        Button("Terminate Tree") { ProcessActions.terminateTree(items) }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(items.isEmpty)
        Button("Force Kill") { ProcessActions.forceKill(items) }
            .keyboardShortcut(.delete, modifiers: [.command, .option])
            .disabled(items.isEmpty)
        Divider()
        Button("Suspend") { ProcessActions.suspend(items) }.disabled(items.isEmpty)
        Button("Resume") { ProcessActions.resume(items) }.disabled(items.isEmpty)
        Button("Restart") { if let f = items.first { ProcessActions.restart(f) } }.disabled(items.count != 1)
        Menu("Priority") {
            ForEach(ProcessActions.priorities, id: \.0) { value, title in
                Button(title) { ProcessActions.setNice(items, value) }
            }
        }
        .disabled(items.isEmpty)
    }
}

struct ProcessMenuInfoItems: View {
    let items: [ProcessItem]

    var body: some View {
        Button("Sample Process…") { if let f = items.first { ProcessActions.sample(f) } }
            .disabled(items.count != 1)
        Button("Reveal in Finder") { if let f = items.first { ProcessActions.revealInFinder(f) } }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(items.count != 1)
        Button("Properties") { if let f = items.first { PropertiesWindow.open(f) } }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(items.count != 1)
    }
}

struct ToolsMenuItems: View {
    var body: some View {
        Button("Find Files or Libraries…") { FindWindow.open() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("Inspect Executable…") { InspectorWindow.choose() }
        Button("Find Process by Window…") { WindowFinder.open() }
        Button("Event Log") { EventLogWindow.open() }
            .keyboardShortcut("l", modifiers: [.command, .option])
        Button("Crash Reports…") { CrashReportsWindow.open() }
        Button("Startup Items…") { StartupItemsWindow.open() }
        Button("Logged-in Users…") { UsersWindow.open() }
        Divider()
        Button("Purge Disk Cache…") {
            guard Alerts.confirm("Purge the disk cache?", message: "Flushes inactive file-backed memory (runs /usr/sbin/purge as root). The system may be slow briefly.", button: "Purge", destructive: false, kind: "Purge Disk Cache") else { return }
            Task { @MainActor in
                let out = await Reports.runTool("/usr/sbin/purge", [], requiresRoot: true)
                if !out.isEmpty { Alerts.info("Purge", out) }
            }
        }
        Button("Flush DNS Cache…") {
            Task { @MainActor in
                // Both steps have to succeed; the second isn't tried when the first was cancelled or failed.
                var failure: String?
                for (tool, arguments) in [("/usr/bin/dscacheutil", ["-flushcache"]), ("/usr/bin/killall", ["-HUP", "mDNSResponder"])] {
                    switch await Reports.toolResult(tool, arguments, requiresRoot: true) {
                    case .success(let out) where out.status == 0:
                        continue
                    case .success(let out):
                        let name = (tool as NSString).lastPathComponent
                        let detail = out.combined.trimmingCharacters(in: .whitespacesAndNewlines)
                        failure = "\(name) exited with status \(out.status)." + (detail.isEmpty ? "" : "\n\n" + detail)
                    case .failure(let error):
                        if error == .cancelled { return }
                        failure = error.message
                    }
                    break
                }
                if let failure {
                    Alerts.error("The DNS cache was not flushed", failure)
                } else {
                    Alerts.info("DNS cache flushed", "The DNS resolver cache was flushed.")
                }
            }
        }
        Divider()
        Button("Stop Privileged Helper") { Elevation.shared.stopHelper() }
            .disabled(Elevation.shared.mode != .helper)
    }
}

/// Optional command line switches, e.g. `--tab network`, `--show-properties 1 --properties-tab files`,
/// `--elevate`, `--search <text>`, `--show-sysinfo cpu`, `--show-history`, `--show-find dyld`, `--inspect /bin/ls`, `--show-service com.apple.Finder`.
@MainActor
enum LaunchArguments {
    static func value(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func apply() {
        if CommandLine.arguments.contains("--elevate"), Elevation.shared.mode == .standard {
            Task { @MainActor in try? await Elevation.shared.startHelper() }
        }
        if let tab = value("--tab"), let t = MainTab.allCases.first(where: { $0.rawValue.lowercased() == tab.lowercased() }) {
            NotificationCenter.default.post(name: .showTab, object: t)
        }
        if let section = value("--show-sysinfo") {
            UserDefaults.standard.set(section.prefix(1).uppercased() + section.dropFirst(), forKey: "sysinfoSection")
            if section.lowercased() == "cpu" || section.lowercased() == "gpu" {
                UserDefaults.standard.set(section.uppercased(), forKey: "sysinfoSection")
            }
            SystemInfoWindow.open()
        }
        if CommandLine.arguments.contains("--show-history") { ResourceHistoryWindow.open() }
        if let pidText = value("--show-properties"), let pid = Int32(pidText), let item = ProcessStore.shared.item(pid: pid) {
            let tab = value("--properties-tab").flatMap { name in
                ProcessPropertiesView.PropertyTab.allCases.first { $0.rawValue.lowercased() == name.lowercased() }
            }
            PropertiesWindow.open(item, tab: tab ?? .general)
        }
        if let q = value("--show-find") {
            UserDefaults.standard.set(q, forKey: "findQuery")
            FindWindow.open()
        }
        if let path = value("--inspect") {
            InspectorWindow.open(path: path)
        }
        if let label = value("--show-service") {
            ServiceStore.shared.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if let s = ServiceStore.shared.items.first(where: { $0.label == label }) {
                    ServicePropertiesWindow.open(s)
                }
            }
        }
        if CommandLine.arguments.contains("--relaunch-as-root"), Elevation.shared.mode != .root {
            do {
                try Elevation.relaunchAsRoot()
                NSApp.terminate(nil)
            } catch {}
        }
        if CommandLine.arguments.contains("--show-settings") {
            SettingsWindow.open()
        }
        if CommandLine.arguments.contains("--show-log") { EventLogWindow.open() }
        if CommandLine.arguments.contains("--show-crashes") { CrashReportsWindow.open() }
        if CommandLine.arguments.contains("--show-startup") { StartupItemsWindow.open() }
        if CommandLine.arguments.contains("--show-windows") { WindowFinder.open() }
        if let text = value("--search") {
            NotificationCenter.default.post(name: .showTab, object: MainTab.processes)
            ProcessStore.shared.filter.text = text
        }
        if let pidText = value("--select"), let pid = Int32(pidText) {
            ProcessSelection.shared.reveal(pid: pid)
        }
        if CommandLine.arguments.contains("--select-self") {
            ProcessSelection.shared.reveal(pid: getpid())
        }
    }
}
