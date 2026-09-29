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

    var selectedAppID: DeletedApp.ID?
    /// Paths of leftovers checked for cleaning.
    var checked: Set<String> = []
    var minimumConfidence: Confidence = .low
    var searchText = ""
    var permanentDelete = false
    /// Drives the clean confirmation dialog (kept here because @State needs an Xcode-only macro plugin).
    var isConfirmingClean = false
    var lastOutcome: DeletionOutcome?

    private let home = NSHomeDirectory()
    private static let ignoredKeysDefaultsKey = "ignoredOwnerKeys"

    private var ignoredKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.ignoredKeysDefaultsKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: Self.ignoredKeysDefaultsKey) }
    }

    init() {
        refreshPermissions()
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

    /// Keeps the detail pane populated when filtering hides the selected app.
    func ensureVisibleSelection() {
        let visible = visibleApps
        if !visible.contains(where: { $0.id == selectedAppID }) {
            selectedAppID = visible.first?.id
        }
    }

    /// Checked leftovers that are currently visible (filters hide, never silently clean).
    var checkedLeftovers: [Leftover] {
        visibleApps.flatMap(\.leftovers).filter { checked.contains($0.id) }
    }

    var checkedSize: Int64 { checkedLeftovers.reduce(0) { $0 + ($1.item.size ?? 0) } }

    var checkedNeedsAdmin: Bool {
        checkedLeftovers.contains { $0.item.scope == .system || $0.item.kind == .packageReceipt }
    }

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
        let safety = SafetyRules(ignoredKeys: ignoredKeys)
        let relay = ProgressRelay(model: self)

        Task {
            let (index, found) = await Task.detached(priority: .userInitiated) { () -> (InstalledAppIndex, [DeletedApp]) in
                let index = InstalledAppCollector(home: home, runningBundleIDs: running).collect()
                let matcher = OrphanMatcher(index: index, safety: safety, now: Date())
                let found = await FileSystemScanner(home: home).scan(matcher: matcher) { message in
                    Task { @MainActor in relay.report(message) }
                }
                return (index, found)
            }.value

            installedAppCount = index.appCount
            scannedAt = Date()
            apps = found
            // Pre-check only High confidence items (spec §6).
            checked = Set(found.flatMap(\.leftovers).filter { $0.confidence == .high }.map(\.id))
            if selectedAppID == nil || !found.contains(where: { $0.id == selectedAppID }) {
                selectedAppID = found.first?.id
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
        if checked.contains(leftover.id) { checked.remove(leftover.id) } else { checked.insert(leftover.id) }
    }

    func toggle(_ app: DeletedApp) {
        let ids = app.leftovers.map(\.id)
        if checkState(of: app) == .all { checked.subtract(ids) } else { checked.formUnion(ids) }
    }

    func checkAllHighConfidence() {
        checked.formUnion(visibleApps.flatMap(\.leftovers).filter { $0.confidence == .high }.map(\.id))
    }

    func uncheckAll() { checked.removeAll() }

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
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        let targets = checkedLeftovers.filter { leftover in
            guard case .bundleID(let id) = leftover.owner else { return true }
            let key = id.lowercased()
            return !running.contains { $0 == key || $0.hasPrefix(key + ".") || key.hasPrefix($0 + ".") }
        }
        guard !targets.isEmpty, phase == .ready else { return }
        phase = .cleaning
        let permanent = permanentDelete
        let service = DeletionService(home: home)

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                service.delete(targets, permanent: permanent)
            }.value

            // A fast clean finishes while the confirmation dialog is still animating out, and SwiftUI drops a
            // sheet presented mid-dismissal. Give the dialog time to close first.
            try? await Task.sleep(for: .milliseconds(450))

            let removed = Set(outcome.removed)
            for index in apps.indices {
                apps[index].leftovers.removeAll { removed.contains($0.id) }
            }
            apps.removeAll { $0.leftovers.isEmpty }
            checked.subtract(removed)
            if let selectedAppID, !apps.contains(where: { $0.id == selectedAppID }) {
                self.selectedAppID = apps.first?.id
            }
            lastOutcome = outcome
            phase = .ready
        }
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
