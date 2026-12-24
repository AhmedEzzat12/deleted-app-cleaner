import AppKit
import CleanerCore
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        guard CommandLine.arguments.contains(where: ["--list", "--plan", "--builds"].contains) else {
            DeletedAppCleanerApp.main()
            return
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await DryRun.run(runningBundleIDs: running)
            done.signal()
        }
        done.wait()
    }
}

/// Read-only output for checking results without the UI: `--list` prints the leftovers, `--plan [name]` what
/// uninstalling an app (or, without a name, each app) would remove.
enum DryRun {
    static func run(runningBundleIDs: Set<String>) async {
        let home = NSHomeDirectory()
        let ignored = Set(UserDefaults(suiteName: AppStorage.bundleID)?.stringArray(forKey: "ignoredOwnerKeys") ?? [])
        let result = await ScanPipeline.run(home: home, runningBundleIDs: runningBundleIDs, ignoredKeys: ignored, persist: false) {
            FileHandle.standardError.write(Data("\($0)\n".utf8))
        }
        let index = result.index
        var apps = result.apps
        if let flag = CommandLine.arguments.firstIndex(of: "--plan") {
            let name = CommandLine.arguments.dropFirst(flag + 1).first
            apps = []
            for app in result.installed where name == nil || app.name.localizedCaseInsensitiveContains(name!) {
                apps.append(await ScanPipeline.uninstallPlan(for: app, inventory: result.inventory, home: home))
            }
        } else if CommandLine.arguments.contains("--builds") {
            let folders = CommandLine.arguments.contains("--folders")
            apps = result.localBuilds.map { $0.asDeletedApp(includeBuildFolders: folders) }
        }
        print("Installed bundles indexed: \(index.appCount)")
        print("Full Disk Access: \(PermissionChecker.hasFullDiskAccess(home: home))")
        if let warning = result.warning { print("Warning: \(warning)") }
        print("Deleted apps: \(apps.count)\n")
        for app in apps {
            print("■ \(app.displayName)  [\(app.confidence.displayName)]  \(ByteCountFormatter.string(fromByteCount: app.totalSize, countStyle: .file))")
            for leftover in app.leftovers {
                let size = leftover.item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unknown"
                print("   \(leftover.confidence.displayName.padding(toLength: 6, withPad: " ", startingAt: 0)) \(size.padding(toLength: 10, withPad: " ", startingAt: 0)) \((leftover.item.path as NSString).abbreviatingWithTildeInPath)")
                for evidence in leftover.evidence { print("          \(evidence.summary)") }
            }
        }
    }
}

struct DeletedAppCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Not @State: in the macOS 27 SDK @State is a macro whose plugin ships only with Xcode, and this project builds
    // with Command Line Tools. The App value is created once, so plain stored objects are equivalent here.
    private let model = AppModel()
    private let updater = UpdaterService()

    var body: some Scene {
        Window("Deleted App Cleaner", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 920, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.isEnabled)
                Toggle("Check for Updates Automatically",
                       isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.automaticallyChecks = $0 }))
                    .disabled(!updater.isEnabled)
            }
            CommandGroup(after: .newItem) {
                Button("Scan Again") { model.scan() }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning || model.phase == .cleaning)
                Button("Clean History…") { model.isShowingHistory = true }
                    .keyboardShortcut("y")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
