import AppKit
import CleanerCore
import SwiftUI

struct InstalledAppList: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.selectedInstalledPath) {
            Section {
                ForEach(model.visibleInstalledApps, id: \.path) { app in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                            .resizable()
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                        Text(app.name).lineLimit(1)
                    }
                    .padding(.vertical, 2)
                    .tag(app.path)
                }
            } header: {
                if model.phase == .ready { Text(model.visibleInstalledApps.count.counted("app")) }
            }
        }
        .overlay {
            if model.phase == .ready, model.visibleInstalledApps.isEmpty { ContentUnavailableView.search(text: model.searchText) }
        }
    }
}

struct UninstallView: View {
    let model: AppModel

    var body: some View {
        if let plan = model.uninstallPlan, let app = model.selectedInstalledApp {
            VStack(spacing: 0) {
                if let note = model.uninstallNote(for: app) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(note)
                            .font(.callout)
                            .textSelection(.enabled)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.quaternary)
                }
                LeftoverListView(app: plan, model: model)
            }
        } else if model.selectedInstalledPath != nil {
            ProgressView("Finding everything it uses")
        } else {
            ContentUnavailableView("Select an App to Uninstall", systemImage: "app.dashed",
                                   description: Text("See everything it would leave behind, and remove it all in one step."))
        }
    }
}
