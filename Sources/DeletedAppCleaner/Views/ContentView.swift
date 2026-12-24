import CleanerCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
        } detail: {
            VStack(spacing: 0) {
                DetailView(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.phase == .ready || model.phase == .cleaning, showCleanBar {
                    Divider()
                    CleanBar(model: model) { model.isConfirmingClean = true }
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Filter apps")
        .toolbar { toolbar }
        .confirmationDialog(confirmTitle, isPresented: $model.isConfirmingClean, titleVisibility: .visible) {
            Button(model.permanentDelete ? "Delete Permanently" : "Move to Trash", role: .destructive) {
                if model.mode == .installed { model.uninstall() } else { model.clean() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .sheet(isPresented: Binding(get: { model.lastOutcome != nil }, set: { if !$0 { model.lastOutcome = nil } })) {
            if let outcome = model.lastOutcome {
                OutcomeView(outcome: outcome, onUndo: model.canUndoLastClean ? { model.undoLastClean() } : nil) { model.lastOutcome = nil }
            }
        }
        .sheet(isPresented: $model.isShowingHistory) { HistoryView(model: model) }
        .task {
            if model.phase == .idle { model.scan() }
        }
        .onChange(of: model.visibleApps.map(\.id)) { model.ensureVisibleSelection() }
        .onChange(of: model.visibleLocalBuilds.map(\.id)) { model.ensureVisibleSelection() }
    }

    private var showCleanBar: Bool {
        switch model.mode {
        case .leftovers: !model.apps.isEmpty
        case .localBuilds: !model.localBuildGroups.isEmpty
        case .installed: model.uninstallPlan != nil
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Show", selection: $model.minimumConfidence) {
                Text("Include Review").tag(Confidence.low)
                Text("Medium & High").tag(Confidence.medium)
                Text("High Only").tag(Confidence.high)
            }
            .pickerStyle(.segmented)
            .help("Minimum confidence to show")
            .disabled(model.mode != .leftovers)

            Menu {
                Button(model.mode == .localBuilds ? "Check All Build Products" : "Check All High-Confidence Items") {
                    model.checkAllHighConfidence()
                }
                Button("Uncheck All") { model.uncheckAll() }
            } label: {
                Label("Selection", systemImage: "checklist")
            }
            .disabled(model.mode == .installed || (model.mode == .leftovers ? model.apps.isEmpty : model.localBuildGroups.isEmpty))

            Button {
                model.isShowingHistory = true
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .help("Past cleans, and restoring them (⌘Y)")

            Button {
                model.scan()
            } label: {
                Label("Scan", systemImage: "arrow.clockwise")
            }
            .help("Scan again (⌘R)")
            .disabled(model.isScanning || model.phase == .cleaning)
        }
    }

    private var confirmTitle: String {
        if model.mode == .installed, let app = model.selectedInstalledApp { return "Uninstall \(app.name)?" }
        let items = model.checkedLeftovers.count.counted("item")
        return model.permanentDelete ? "Permanently delete \(items)?" : "Move \(items) to the Trash?"
    }

    private var confirmMessage: String {
        let owners = Set(model.checkedLeftovers.map(\.owner.displayString)).count
        var parts = model.mode == .installed
            ? ["Removes the app and \((model.checkedLeftovers.count - 1).counted("related item")) (\(Format.bytes(model.checkedSize))). If it's running, it will be asked to quit."]
            : ["\(Format.bytes(model.checkedSize)) from \(owners.counted(model.mode == .localBuilds ? "app" : "owner"))."]
        let archives = model.checkedArchiveCount
        if archives > 0 {
            parts.append("Includes \(archives.counted("Xcode archive")) — rebuilding cannot recreate shipped binaries or crash symbols.")
        }
        let personal = model.checkedPersonalCount
        if personal > 0 {
            parts.append("\(personal.counted("item")) may hold data you created, such as documents, saves or accounts.")
        }
        parts.append(model.permanentDelete ? "This cannot be undone." : "You can put them back from History until you empty the Trash.")
        if model.checkedNeedsAdmin { parts.append("Some items are system-wide; macOS will ask for your administrator password.") }
        return parts.joined(separator: " ")
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Mode", selection: $model.mode) {
                Text("Leftovers").tag(AppModel.Mode.leftovers)
                Text("Builds").tag(AppModel.Mode.localBuilds)
                Text("Installed").tag(AppModel.Mode.installed)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            switch model.mode {
            case .leftovers: leftovers
            case .localBuilds: LocalBuildsList(model: model)
            case .installed: InstalledAppList(model: model)
            }
        }
    }

    private var leftovers: some View {
        List(selection: $model.selectedAppID) {
            if !model.hasFullDiskAccess {
                Section { FullDiskAccessBanner(model: model) }
            }
            if let warning = model.scanWarning, model.phase == .ready {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                ForEach(model.visibleApps) { app in
                    AppRow(app: app, state: model.checkState(of: app)) { model.toggle(app) }
                        .tag(app.id)
                }
            } header: {
                if model.phase == .ready {
                    Text(model.visibleApps.count.counted("deleted app"))
                        .help("Compared against \(model.installedAppCount) installed bundles")
                }
            }
        }
        .overlay {
            if model.phase == .ready, model.visibleApps.isEmpty {
                if model.apps.isEmpty {
                    ContentUnavailableView("No Leftovers Found", systemImage: "checkmark.seal",
                                           description: Text("No files from deleted apps were found."))
                } else if !model.searchText.isEmpty {
                    ContentUnavailableView.search(text: model.searchText)
                } else {
                    ContentUnavailableView("Nothing Matches", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("Try a lower confidence filter."))
                }
            }
        }
    }
}

struct AppRow: View {
    let app: DeletedApp
    let state: AppModel.CheckState
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            CheckboxButton(state: state, action: onToggle)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName).lineLimit(1)
                Text("\(app.leftovers.count.counted("item")) · \(Format.size(of: app))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            ConfidenceBadge(confidence: app.confidence)
        }
        .padding(.vertical, 2)
    }
}

struct FullDiskAccessBanner: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Full Disk Access is off", systemImage: "lock.trianglebadge.exclamationmark")
                .font(.headline)
            Text("Containers and other protected app data can't be scanned. After enabling Deleted App Cleaner in System Settings, quit and reopen it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Settings") { PermissionChecker.openFullDiskAccessSettings() }
                Button("Check Again") { model.scan() }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Detail

struct DetailView: View {
    let model: AppModel

    var body: some View {
        switch model.phase {
        case .idle:
            ContentUnavailableView("Ready to Scan", systemImage: "magnifyingglass")
        case .scanning(let message):
            VStack(spacing: 12) {
                ProgressView()
                Text(message)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding()
        case .ready, .cleaning:
            switch model.mode {
            case .installed:
                UninstallView(model: model)
            case .localBuilds:
                LocalBuildDetailView(model: model)
            case .leftovers:
                if let app = model.selectedApp {
                    LeftoverListView(app: app, model: model)
                } else {
                    ContentUnavailableView("Select an App", systemImage: "sidebar.left")
                }
            }
        }
    }
}

struct LeftoverListView: View {
    let app: DeletedApp
    let model: AppModel

    private var kinds: [LeftoverKind] {
        LeftoverKind.allCases.filter { kind in app.leftovers.contains { $0.item.kind == kind } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayName).font(.title2.bold())
                    Text(app.ownerKeys.joined(separator: ", "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Format.size(of: app)).font(.title3.monospacedDigit())
                    if model.mode == .leftovers { ConfidenceBadge(confidence: app.confidence) }
                }
            }
            .padding()

            List {
                ForEach(kinds, id: \.self) { kind in
                    Section(kind.displayName) {
                        ForEach(app.leftovers.filter { $0.item.kind == kind }) { leftover in
                            LeftoverRow(leftover: leftover, isChecked: model.checked.contains(leftover.id), model: model)
                        }
                    }
                }
            }
        }
    }
}

struct LeftoverRow: View {
    let leftover: Leftover
    let isChecked: Bool
    let model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            CheckboxButton(state: isChecked ? .all : .none) { model.toggle(leftover) }
                .disabled(leftover.item.kind == .application)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if leftover.item.scope == .system {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .help("System-wide: requires administrator password")
                    }
                    Text((leftover.item.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(leftover.item.path)
                    if leftover.item.kind.mayHoldPersonalData {
                        Image(systemName: "person.crop.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("This folder can hold data you created, not just caches")
                    }
                    if leftover.item.kind == .xcodeArchive {
                        Image(systemName: "archivebox.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Xcode archive: holds shipped binary and crash symbols (rebuilding cannot recreate it)")
                    }
                }
                Text(leftover.reason)
                    .help(leftover.evidence.isEmpty ? leftover.reason : leftover.evidence.map(\.summary).joined(separator: "\n") + "\nScore \(leftover.score)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(leftover.item.size.map(Format.bytes) ?? "—").monospacedDigit()
                if let modified = leftover.item.lastModified {
                    Text(modified, format: .dateTime.year().month().day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if model.mode == .leftovers { ConfidenceBadge(confidence: leftover.confidence) }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.toggle(leftover) }
        .contextMenu {
            Button("Reveal in Finder") { model.reveal(leftover) }
            Button("Copy Path") { model.copyPath(leftover) }
            if leftover.item.kind != .application && leftover.item.kind != .localBuild && leftover.item.kind != .xcodeArchive {
                Divider()
                Button("Always Ignore “\(leftover.owner.displayString)”") { model.ignore(ownerKey: leftover.owner.displayString) }
            }
        }
    }
}

// MARK: - Bottom bar & outcome

struct CleanBar: View {
    @Bindable var model: AppModel
    let onClean: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            let count = model.checkedLeftovers.count
            Text("\(count.counted("item")) selected · \(Format.bytes(model.checkedSize))")
                .monospacedDigit()
            if model.checkedNeedsAdmin {
                Label("Needs admin", systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Delete permanently", isOn: $model.permanentDelete)
                .toggleStyle(.checkbox)
                .help("Skip the Trash. Deleted items cannot be recovered.")
            if model.phase == .cleaning {
                ProgressView().controlSize(.small)
            }
            if model.resultsAreStale {
                Label("Results are over 15 minutes old", systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Clean will rescan first, in case an app was reinstalled since.")
            }
            Button(model.resultsAreStale ? "Rescan" : (model.mode == .installed ? "Uninstall…" : model.permanentDelete ? "Delete…" : "Move to Trash…")) {
                if model.resultsAreStale { model.scan() } else { onClean() }
            }
                .buttonStyle(.borderedProminent)
                .tint(model.permanentDelete ? .red : .accentColor)
                .disabled(count == 0 || model.phase != .ready)
                .keyboardShortcut(.delete, modifiers: .command)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct OutcomeView: View {
    let outcome: DeletionOutcome
    let onUndo: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: outcome.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(outcome.failures.isEmpty ? Color.green : Color.orange)
            if !outcome.permanent, !outcome.removed.isEmpty {
                Text("Items are in the Trash. Empty it to free the space, or put them back with Undo or from History.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !outcome.failures.isEmpty {
                Text("\(outcome.failures.count) could not be removed:").font(.headline)
                List(outcome.failures) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text((failure.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Text(failure.message).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 120, maxHeight: 260)
            }
            HStack {
                if let onUndo { Button("Undo", action: onUndo) }
                Spacer()
                Button("OK", action: onDismiss).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var title: String {
        let verb = outcome.permanent ? "Deleted" : "Moved to Trash"
        return "\(verb): \(outcome.removed.count.counted("item")) (\(Format.bytes(outcome.freedBytes)))"
    }
}

// MARK: - Small components

struct CheckboxButton: View {
    let state: AppModel.CheckState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(state == .none ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state == .all ? "Checked" : state == .some ? "Partially checked" : "Unchecked")
    }

    private var symbol: String {
        switch state {
        case .none: "square"
        case .some: "minus.square.fill"
        case .all: "checkmark.square.fill"
        }
    }
}

struct ConfidenceBadge: View {
    let confidence: Confidence

    var body: some View {
        Text(confidence.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .help(help)
    }

    private var color: Color {
        switch confidence {
        case .high: .green
        case .medium: .orange
        case .low: .gray
        }
    }

    private var help: String {
        switch confidence {
        case .high: "High: strong evidence (score 4+) that the owning app is gone"
        case .medium: "Medium: some evidence (score 2–3); check before cleaning"
        case .low: "Review: weak evidence only (score 1); hidden by default"
        }
    }
}

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// Total of the known sizes; "—" when nothing could be measured, which is not the same as empty.
    static func size(of app: DeletedApp) -> String {
        app.leftovers.allSatisfy { $0.item.size == nil && $0.item.kind != .packageReceipt } ? "—" : bytes(app.totalSize)
    }
}

extension Int {
    /// "1 item", "3 items".
    func counted(_ noun: String) -> String { "\(self) \(noun)\(self == 1 ? "" : "s")" }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
