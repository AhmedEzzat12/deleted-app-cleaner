import CleanerCore
import SwiftUI

struct LocalBuildsList: View {
    @Bindable var model: AppModel

    private var totalBuildSize: Int64 {
        model.visibleLocalBuilds.reduce(0) { $0 + $1.totalSize }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Whole build folders", isOn: $model.removeBuildFolders)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Remove the enclosing DerivedData or xcodebuild folder instead of just the .app copy. Frees more space, but your next build will be slower.")
                Text(model.removeBuildFolders ? "Frees intermediate artifacts; next build is slower." : "Removes .app copies only.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            List(selection: $model.selectedBuildGroupID) {
                Section {
                    ForEach(model.visibleLocalBuilds) { app in
                        let installed = model.localBuildGroups.first { $0.id == app.id }?.hasInstalledCopy ?? false
                        LocalBuildAppRow(app: app, hasInstalledCopy: installed, state: model.checkState(of: app)) {
                            model.toggle(app)
                        }
                        .tag(app.id)
                    }
                } header: {
                    if model.phase == .ready {
                        Text("\(model.visibleLocalBuilds.count.counted("app")) · \(Format.bytes(totalBuildSize))")
                    }
                }
            }
            .overlay {
                if model.phase == .ready, model.visibleLocalBuilds.isEmpty {
                    if model.localBuildGroups.isEmpty {
                        ContentUnavailableView("No Local Builds Found", systemImage: "hammer",
                                               description: Text("No locally built .app copies or Xcode archives were found."))
                    } else {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                }
            }
        }
    }
}

private struct LocalBuildAppRow: View {
    let app: DeletedApp
    let hasInstalledCopy: Bool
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
            if hasInstalledCopy {
                Text("Installed")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                    .foregroundStyle(.secondary)
                    .help("A real copy is installed; its app data is untouched")
            }
        }
        .padding(.vertical, 2)
    }
}

struct LocalBuildDetailView: View {
    let model: AppModel

    var body: some View {
        if let app = model.selectedLocalBuildApp, let group = model.selectedLocalBuildGroup {
            VStack(spacing: 0) {
                if let banner = bannerText(for: group) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(banner)
                            .font(.callout)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.quaternary)
                }
                LeftoverListView(app: app, model: model)
            }
        } else {
            ContentUnavailableView("Select a Local Build", systemImage: "hammer",
                                   description: Text("Clean locally built .app copies or enclosing build folders. Xcode archives are kept separate and never pre-selected."))
        }
    }

    private func bannerText(for group: LocalBuildGroup) -> String? {
        if group.hasInstalledCopy {
            return "Installed on this Mac — only local build copies are listed here; the installed app and its data are untouched."
        }
        if !group.appData.isEmpty {
            return "No installed copy found — data left behind by local builds is listed below (unchecked by default)."
        }
        return nil
    }
}
