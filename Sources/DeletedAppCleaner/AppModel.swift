import AppKit
import CleanerCore
import Foundation
import Observation

enum PermissionChecker {
    /// Files that exist on every Mac but can only be opened with Full Disk Access. The per-user TCC.db is gone on
    /// recent macOS, so several probes are tried; a missing file is skipped rather than read as "denied".
    static func probePaths(home: String) -> [String] {
        [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            (home as NSString).appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
            (home as NSString).appendingPathComponent("Library/Safari/Bookmarks.plist"),
            (home as NSString).appendingPathComponent("Library/Safari/CloudTabs.db"),
        ]
    }

    /// True when access is granted, or when no probe exists to tell (never nag on an unknown).
    static func hasFullDiskAccess(home: String) -> Bool {
        var sawDenied = false
        for path in probePaths(home: home) {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno == EPERM || errno == EACCES { sawDenied = true }
        }
        return !sawDenied
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

@Observable
@MainActor
final class AppModel {
    enum Phase: Equatable {
        case idle
        case scanning(String)
        case ready
        case cleaning
    }

    private(set) var phase: Phase = .idle
    private(set) var apps: [DeletedApp] = []
    private(set) var installedAppCount = 0
    private(set) var hasFullDiskAccess = true
    private(set) var scannedAt: Date?

    /// Results older than this must be rescanned before cleaning: an app may have been reinstalled meanwhile.
    static let resultLifetime: TimeInterval = 15 * 60

    var resultsAreStale: Bool {
        guard let scannedAt else { return true }
        return Date().timeIntervalSince(scannedAt) > Self.resultLifetime
    }

    enum Mode: Hashable { case leftovers, localBuilds, installed }
    var mode: Mode = .leftovers
    /// Locally built `.app` copies and archives, grouped by app.
    private(set) var localBuildGroups: [LocalBuildGroup] = []
    var selectedBuildGroupID: LocalBuildGroup.ID?
    /// False (default): remove `.app` copies only. True: remove enclosing derived-data/xcodebuild folders too.
    var removeBuildFolders = false {
        didSet { if removeBuildFolders != oldValue { migrateBuildChecks(toFolders: removeBuildFolders) } }
    }
    /// Third-party apps that can be uninstalled.
    private(set) var installedApps: [SnapshotApp] = []
    private var inventory: ScanInventory?
    /// Path of the installed app being looked at.
    var selectedInstalledPath: String? {
        didSet { if selectedInstalledPath != oldValue { planUninstall() } }
    }
    /// The selected app and everything it would leave behind.
    private(set) var uninstallPlan: DeletedApp?

    var selectedAppID: DeletedApp.ID?
    /// Paths of leftovers checked for cleaning.
    var checked: Set<String> = []
    /// Review items (weak evidence only) are hidden until the user asks for them.
    var minimumConfidence: Confidence = .medium
    var searchText = ""
    var permanentDelete = false
    /// Drives the clean confirmation dialog (kept here because @State needs an Xcode-only macro plugin).
    var isConfirmingClean = false
    var lastOutcome: DeletionOutcome?
    /// Why the current results deserve extra care (nothing is pre-checked then).
    private(set) var scanWarning: String?

    var isShowingHistory = false {
        didSet { if isShowingHistory { restoreMessage = nil } }
    }
    private(set) var history = CleanHistory()
    private(set) var isRestoring = false
    private(set) var restoreMessage: String?

    private let home = NSHomeDirectory()
    private static let ignoredKeysDefaultsKey = "ignoredOwnerKeys"

    private var ignoredKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.ignoredKeysDefaultsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.ignoredKeysDefaultsKey) }
    }

    init() {
        refreshPermissions()
        history = HistoryStore(home: home).load()
    }

    // MARK: - Derived state

    var visibleApps: [DeletedApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return apps.compactMap { app in
            var app = app
            app.leftovers = app.leftovers.filter { $0.confidence >= minimumConfidence }
            guard !app.leftovers.isEmpty else { return nil }
            if !query.isEmpty,
               !app.displayName.localizedCaseInsensitiveContains(query),
               !app.ownerKeys.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                return nil
            }
            return app
        }
    }

    var selectedApp: DeletedApp? {
        visibleApps.first { $0.id == selectedAppID }
    }

    var visibleLocalBuilds: [DeletedApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return localBuildGroups.compactMap { group in
            let app = group.asDeletedApp(includeBuildFolders: removeBuildFolders)
            guard !app.leftovers.isEmpty else { return nil }
            if !query.isEmpty,
               !app.displayName.localizedCaseInsensitiveContains(query),
               !app.ownerKeys.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
                return nil
            }
            return app
        }
    }

    var selectedLocalBuildGroup: LocalBuildGroup? {
        localBuildGroups.first { $0.id == selectedBuildGroupID }
    }

    var selectedLocalBuildApp: DeletedApp? {
        visibleLocalBuilds.first { $0.id == selectedBuildGroupID }
    }

    /// Keeps the detail pane populated when filtering hides the selected app.
    func ensureVisibleSelection() {
        let visible = visibleApps
        if !visible.contains(where: { $0.id == selectedAppID }) {
            selectedAppID = visible.first?.id
        }
        let builds = visibleLocalBuilds
        if !builds.contains(where: { $0.id == selectedBuildGroupID }) {
            selectedBuildGroupID = builds.first?.id
        }
    }

    /// Checked leftovers that are currently visible (filters hide, never silently clean).
    var checkedLeftovers: [Leftover] {
        let candidates: [Leftover]
        switch mode {
        case .leftovers: candidates = visibleApps.flatMap(\.leftovers)
        case .localBuilds: candidates = visibleLocalBuilds.flatMap(\.leftovers)
        case .installed: candidates = uninstallPlan?.leftovers ?? []
        }
        return candidates.filter { checked.contains($0.id) }
    }

    var checkedArchiveCount: Int { checkedLeftovers.filter { $0.item.kind == .xcodeArchive }.count }

    var visibleInstalledApps: [SnapshotApp] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? installedApps : installedApps.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID.localizedCaseInsensitiveContains(query)
        }
    }

    var checkedSize: Int64 { checkedLeftovers.reduce(0) { $0 + ($1.item.size ?? 0) } }

    var checkedNeedsAdmin: Bool {
        checkedLeftovers.contains { $0.item.scope == .system || $0.item.kind == .packageReceipt }
    }

    /// Checked items from folders that can hold things the user made, not just caches.
    var checkedPersonalCount: Int { checkedLeftovers.filter(\.item.kind.mayHoldPersonalData).count }

    enum CheckState { case none, some, all }

    func checkState(of app: DeletedApp) -> CheckState {
        let count = app.leftovers.filter { checked.contains($0.id) }.count
        return count == 0 ? .none : (count == app.leftovers.count ? .all : .some)
    }

    // MARK: - Actions

    func refreshPermissions() {
        hasFullDiskAccess = PermissionChecker.hasFullDiskAccess(home: home)
    }

    func scan() {
        guard phase != .cleaning, !isScanning else { return }
        refreshPermissions()
        phase = .scanning("Finding installed apps")
        lastOutcome = nil

        let home = self.home
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let ignored = ignoredKeys
        let relay = ProgressRelay(model: self)

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                await ScanPipeline.run(home: home, runningBundleIDs: running, ignoredKeys: ignored, persist: true) { message in
                    Task { @MainActor in relay.report(message) }
                }
            }.value
            let index = result.index, found = result.apps

            installedAppCount = index.appCount
            scannedAt = Date()
            apps = found
            localBuildGroups = result.localBuilds
            installedApps = result.installed
            inventory = result.inventory
            if installedApps.contains(where: { $0.path == selectedInstalledPath }) { planUninstall() } else { selectedInstalledPath = nil }
            // Pre-check only High confidence items (score ≥ 4) and safe local build products (never archives or dev app data).
            scanWarning = result.warning
            var initialChecks: Set<String> = result.warning == nil
                ? Set(found.flatMap(\.leftovers).filter { $0.confidence == .high }.map(\.id))
                : []
            let buildApps = result.localBuilds.map { $0.asDeletedApp(includeBuildFolders: removeBuildFolders) }
            initialChecks.formUnion(buildApps.flatMap(\.leftovers).filter { $0.item.kind == .localBuild }.map(\.id))
            checked = initialChecks
            if selectedAppID == nil || !found.contains(where: { $0.id == selectedAppID }) {
                selectedAppID = found.first?.id
            }
            if selectedBuildGroupID == nil || !result.localBuilds.contains(where: { $0.id == selectedBuildGroupID }) {
                selectedBuildGroupID = result.localBuilds.first?.id
            }
            phase = .ready
        }
    }

    fileprivate func updateScanMessage(_ message: String) {
        phase = .scanning(message)
    }

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    func toggle(_ leftover: Leftover) {
        guard leftover.item.kind != .application else { return }  // uninstalling always includes the app
        if checked.contains(leftover.id) { checked.remove(leftover.id) } else { checked.insert(leftover.id) }
    }

    func toggle(_ app: DeletedApp) {
        let ids = app.leftovers.map(\.id)
        if checkState(of: app) == .all { checked.subtract(ids) } else { checked.formUnion(ids) }
    }

    func checkAllHighConfidence() {
        switch mode {
        case .leftovers:
            checked.formUnion(visibleApps.flatMap(\.leftovers).filter { $0.confidence == .high }.map(\.id))
        case .localBuilds:
            checked.formUnion(visibleLocalBuilds.flatMap(\.leftovers).filter { $0.item.kind == .localBuild }.map(\.id))
        case .installed:
            break
        }
    }

    func uncheckAll() {
        switch mode {
        case .leftovers: checked.subtract(visibleApps.flatMap(\.leftovers).map(\.id))
        case .localBuilds: checked.subtract(visibleLocalBuilds.flatMap(\.leftovers).map(\.id))
        case .installed: checked.removeAll()
        }
    }

    private func migrateBuildChecks(toFolders: Bool) {
        for group in localBuildGroups {
            for copy in group.copies where copy.kind == .product {
                guard let folder = copy.buildFolderItem?.path else { continue }
                if toFolders {
                    if checked.remove(copy.item.path) != nil { checked.insert(folder) }
                } else {
                    if checked.contains(folder) { checked.insert(copy.item.path) }
                }
            }
            if !toFolders {
                for copy in group.copies where copy.kind == .product {
                    if let folder = copy.buildFolderItem?.path { checked.remove(folder) }
                }
            }
        }
    }

    func ignore(ownerKey: String) {
        ignoredKeys.insert(ownerKey.lowercased())
        for index in apps.indices {
            apps[index].leftovers.removeAll { $0.owner.displayString.lowercased() == ownerKey.lowercased() }
        }
        apps.removeAll { $0.leftovers.isEmpty }
    }

    func clean() {
        guard !resultsAreStale else {
            scan()
            return
        }
        // Skip anything whose owner is running right now (reinstalled or relaunched since the scan).
        // Local builds are checked by exact path inside DeletionService, so a running installed copy doesn't block cleaning old builds.
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        let targets = checkedLeftovers.filter { leftover in
            if leftover.item.kind == .localBuild || leftover.item.kind == .xcodeArchive { return true }
            guard case .bundleID(let id) = leftover.owner else { return true }
            let key = id.lowercased()
            return !running.contains { $0 == key || $0.hasPrefix(key + ".") || key.hasPrefix($0 + ".") }
        }
        guard !targets.isEmpty, phase == .ready else { return }
        phase = .cleaning
        let permanent = permanentDelete
        let service = DeletionService(home: home)
        let allApps = apps + visibleLocalBuilds
        let appNames = Dictionary(allApps.flatMap { app in app.leftovers.map { ($0.id, app.displayName) } }, uniquingKeysWith: { first, _ in first })

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                service.delete(targets, appNames: appNames, permanent: permanent)
            }.value
            history.add(CleanRecord(date: Date(), items: outcome.items))
            HistoryStore(home: home).save(history)

            // A fast clean finishes while the confirmation dialog is still animating out, and SwiftUI drops a
            // sheet presented mid-dismissal. Give the dialog time to close first.
            try? await Task.sleep(for: .milliseconds(450))

            let removed = Set(outcome.removed)
            for index in apps.indices {
                apps[index].leftovers.removeAll { removed.contains($0.id) }
            }
            apps.removeAll { $0.leftovers.isEmpty }
            for index in localBuildGroups.indices {
                localBuildGroups[index].copies.removeAll { copy in
                    removed.contains(copy.item.path)
                        || (copy.buildFolderItem.map { removed.contains($0.path) } ?? false)
                }
                localBuildGroups[index].appData.removeAll { removed.contains($0.id) }
            }
            localBuildGroups.removeAll { $0.copies.isEmpty && $0.appData.isEmpty }
            checked.subtract(removed)
            if let selectedAppID, !apps.contains(where: { $0.id == selectedAppID }) {
                self.selectedAppID = apps.first?.id
            }
            if let selectedBuildGroupID, !localBuildGroups.contains(where: { $0.id == selectedBuildGroupID }) {
                self.selectedBuildGroupID = localBuildGroups.first?.id
            }
            lastOutcome = outcome
            phase = .ready
        }
    }

    // MARK: - Uninstall

    private func planUninstall() {
        uninstallPlan = nil
        guard let inventory, let app = installedApps.first(where: { $0.path == selectedInstalledPath }) else { return }
        let home = self.home
        Task {
            let plan = await Task.detached(priority: .userInitiated) {
                await ScanPipeline.uninstallPlan(for: app, inventory: inventory, home: home)
            }.value
            guard selectedInstalledPath == app.path else { return }  // the user moved on
            uninstallPlan = plan
            let ids = plan.leftovers.map(\.id)
            checked.subtract(ids)
            checked.formUnion(plan.leftovers.filter { $0.confidence == .high }.map(\.id))
        }
    }

    var selectedInstalledApp: SnapshotApp? { installedApps.first { $0.path == selectedInstalledPath } }

    /// Things worth knowing before uninstalling this app here.
    func uninstallNote(for app: SnapshotApp) -> String? {
        if UninstallPlanner.needsVendorUninstaller(bundleID: app.bundleID) {
            return "This product installs system services that only its own uninstaller removes cleanly. Use that instead if it has one."
        }
        if let token = inventory?.sources.casks.token(forApp: app.name, bundleID: app.bundleID),
           ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"].contains(where: { FileManager.default.fileExists(atPath: "\($0)/\(token)") }) {
            return "Installed with Homebrew. Afterwards, run “brew uninstall --cask --force \(token)” so Homebrew forgets it too."
        }
        return nil
    }

    func uninstall() {
        guard !resultsAreStale else {
            scan()
            return
        }
        let targets = checkedLeftovers
        guard let app = selectedInstalledApp, phase == .ready, targets.first?.item.kind == .application else { return }
        phase = .cleaning
        let service = DeletionService(home: home)
        let permanent = permanentDelete
        Task {
            var outcome = DeletionOutcome(permanent: permanent)
            if await Self.quit(bundleID: app.bundleID) {
                outcome = await Task.detached(priority: .userInitiated) {
                    service.uninstall(targets, name: app.name, permanent: permanent)
                }.value
            } else {
                outcome.failures = [.init(path: app.path, message: "\(app.name) is still running. Quit it and try again")]
            }
            history.add(CleanRecord(date: Date(), items: outcome.items))
            HistoryStore(home: home).save(history)
            try? await Task.sleep(for: .milliseconds(450))  // see clean()
            if outcome.removed.contains(app.path) {
                installedApps.removeAll { $0.path == app.path }
                inventory?.apps.removeAll { $0.path == app.path || $0.path.hasPrefix(app.path + "/") }
                selectedInstalledPath = nil
            }
            checked.subtract(outcome.removed)
            lastOutcome = outcome
            phase = .ready
        }
    }

    /// Asks the app to quit, as ⌘Q would, so it can save. Returns false if it's still running after a few seconds.
    private static func quit(bundleID: String) async -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        running.forEach { $0.terminate() }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return running.allSatisfy(\.isTerminated)
    }

    // MARK: - Restore

    func restorableItems(in record: CleanRecord) -> [CleanedItem] { record.restorableItems(home: home) }

    /// Whether the clean that just finished can be undone.
    var canUndoLastClean: Bool {
        guard let outcome = lastOutcome, !outcome.permanent, !outcome.items.isEmpty, let record = history.records.first else { return false }
        return !restorableItems(in: record).isEmpty
    }

    func undoLastClean() {
        guard let record = history.records.first else { return }
        lastOutcome = nil
        restore(record)
        // The result belongs somewhere visible; same dismissal race as in clean().
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            let message = restoreMessage
            isShowingHistory = true
            restoreMessage = message
        }
    }

    func restore(_ record: CleanRecord) {
        guard !isRestoring else { return }
        isRestoring = true
        restoreMessage = nil
        let service = RestoreService(home: home)
        let items = restorableItems(in: record)
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { service.restore(items) }.value
            history.markRestored(outcome.restored, in: record.id)
            HistoryStore(home: home).save(history)
            isRestoring = false
            restoreMessage = Self.describe(outcome, items: items)
            // Restored items are leftovers again.
            if !outcome.restored.isEmpty { scan() }
        }
    }

    private static func describe(_ outcome: RestoreOutcome, items: [CleanedItem]) -> String {
        var parts = ["Restored \(outcome.restored.count.counted("item"))."]
        if let failure = outcome.failures.first {
            parts.append("\(outcome.failures.count.counted("item")) not restored: \(failure.message.lowercasedFirst).")
        }
        if items.contains(where: { $0.kind.isLaunchJob && outcome.restored.contains($0.originalPath) }) {
            parts.append("Background jobs start again after you log in or restart.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Finder helpers

    func reveal(_ leftover: Leftover) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: leftover.item.path)])
    }

    func copyPath(_ leftover: Leftover) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(leftover.item.path, forType: .string)
    }
}

/// Forwards scan progress to the model without a strong capture from the background task.
@MainActor
private final class ProgressRelay {
    weak var model: AppModel?
    init(model: AppModel) { self.model = model }

    func report(_ message: String) {
        guard let model, model.isScanning else { return }
        model.updateScanMessage(message)
    }
}
