import AppKit
import CleanerCore
import SwiftUI

@main
enum Entry {
    @MainActor static func main() {
        guard CommandLine.arguments.contains("--list") else {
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

/// `DeletedAppCleaner --list`: read-only scan printed to stdout, for checking results without the UI.
enum DryRun {
    static func run(runningBundleIDs: Set<String>) async {
        let home = NSHomeDirectory()
        let ignored = Set(UserDefaults(suiteName: AppStorage.bundleID)?.stringArray(forKey: "ignoredOwnerKeys") ?? [])
        let result = await ScanPipeline.run(home: home, runningBundleIDs: runningBundleIDs, ignoredKeys: ignored, persist: false) {
            FileHandle.standardError.write(Data("\($0)\n".utf8))
        }
        let index = result.index, apps = result.apps
        print("Installed bundles indexed: \(index.appCount)")
        print("Full Disk Access: \(PermissionChecker.hasFullDiskAccess(home: home))")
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
    // with Command Line Tools. The App value is created once, so a plain stored model is equivalent here.
    private let model = AppModel()

    var body: some Scene {
        Window("Deleted App Cleaner", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 920, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Scan Again") { model.scan() }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning || model.phase == .cleaning)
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
