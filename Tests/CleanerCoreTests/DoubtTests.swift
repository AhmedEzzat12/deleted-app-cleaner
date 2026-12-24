import Foundation
import Testing
@testable import CleanerCore

/// When something can't be verified, the answer is "keep it": doubt never raises confidence.
struct DoubtTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let index = InstalledAppIndex(apps: [InstalledApp(bundleID: "com.live.App", name: "Live", path: "/Applications/Live.app")])

    /// Enough evidence for High: +2 not installed, +2 install history.
    func matcher(_ sources: EvidenceSources? = nil) -> OrphanMatcher {
        let history = InstallHistory(records: ["com.gone.App", "com.bitwarden.desktop"].map {
            InstallRecord(displayName: $0, identifiers: [$0], date: now.addingTimeInterval(-1e7), source: "appstoreagent")
        })
        return OrphanMatcher(index: index, sources: sources ?? EvidenceSources(installHistory: history), now: now)
    }

    func item(_ name: String, _ kind: LeftoverKind = .caches, unknown: Bool = false) -> ScannedItem {
        ScannedItem(path: "/Users/test/Library/Caches/\(name)", kind: kind, scope: .user, activityUnknown: unknown)
    }

    @Test func unreadableItemIsNeverHigh() throws {
        #expect(matcher().evaluate(item("com.gone.App"))?.confidence == .high)
        let unknown = try #require(matcher().evaluate(item("com.gone.App", unknown: true)))
        #expect(unknown.confidence == .medium)
        #expect(unknown.evidence.contains { $0.kind == .activityUnknown })
    }

    @Test func credentialsAreNeverPreChecked() throws {
        let vault = try #require(matcher().evaluate(item("com.bitwarden.desktop")))
        #expect(vault.confidence == .medium)
        #expect(vault.evidence.contains { $0.kind == .sensitiveData })
    }

    @Test func securityAndVPNServicesAreHidden() {
        for id in ["com.crowdstrike.falcond", "com.jamf.management.daemon", "io.tailscale.ipn.macsys", "com.corp.mdm.agent"] {
            var job = ScannedItem(path: "/Library/LaunchDaemons/\(id).plist", kind: .launchDaemon, scope: .system)
            job.launchJob = LaunchJobInfo(label: id, program: "/Library/Gone/x", programExists: false)
            #expect(matcher().evaluate(job) == nil, "\(id)")
        }
        // Ordinary data of such an app is still an ordinary leftover.
        #expect(matcher().evaluate(item("io.tailscale.ipn.macsys")) != nil)
    }

    @Test func selfBuiltHelperIsHidden() {
        func helper(_ developerID: Bool?) -> ScannedItem {
            ScannedItem(path: "/Library/PrivilegedHelperTools/com.gone.App", kind: .privilegedHelper, scope: .system,
                        hasDeveloperIDSignature: developerID)
        }
        #expect(matcher().evaluate(helper(true)) != nil)
        #expect(matcher().evaluate(helper(false)) == nil)
    }

    @Test func appStillOnDiskIsNotLoggedAsDeleted() {
        // Mid-update the bundle can't be read, but its folder is still there.
        let previous = [SnapshotApp(bundleID: "com.gone.App", name: "Gone", path: "/Applications/Gone.app")]
        let log = DeletionLog(records: [])
        #expect(log.updated(previous: previous, index: index, now: now, pathExists: { _ in true }).records.isEmpty)
        #expect(log.updated(previous: previous, index: index, now: now, pathExists: { _ in false }).records.count == 1)
    }

    @Test func appsOnUnpluggedDrivesStayInstalled() {
        let previous = [SnapshotApp(bundleID: "com.ext.Tool", name: "Tool", path: "/Volumes/Work/Apps/Tool.app"),
                        SnapshotApp(bundleID: "com.ext.Other", name: "Other", path: "/Volumes/Here/Other.app"),
                        SnapshotApp(bundleID: "com.gone.App", name: "Gone", path: "/Applications/Gone.app")]
        let kept = SnapshotApp.onUnmountedVolumes(previous) { $0 == "/Volumes/Here" }
        #expect(kept.map(\.bundleID) == ["com.ext.Tool"])
    }
}

struct LaunchTargetTests {
    @Test func plainProgramIsItsOwnTarget() {
        #expect(LaunchTarget.resolve(program: nil, arguments: ["/Applications/A.app/Contents/MacOS/a", "/x"]) == "/Applications/A.app/Contents/MacOS/a")
        #expect(LaunchTarget.resolve(program: "/usr/local/bin/tool", arguments: ["tool"]) == "/usr/local/bin/tool")
    }

    @Test func interpretersAreJudgedByTheirScript() {
        #expect(LaunchTarget.resolve(program: nil, arguments: ["/bin/bash", "/Library/Gone/run.sh"]) == "/Library/Gone/run.sh")
        #expect(LaunchTarget.resolve(program: nil, arguments: ["/usr/bin/open", "-g", "-a", "/Applications/Gone.app"]) == "/Applications/Gone.app")
        #expect(LaunchTarget.resolve(program: "/usr/bin/python3", arguments: ["python3", "/opt/x.py"]) == "/opt/x.py")
    }

    @Test func anythingUnclearFallsBackToTheInterpreter() {
        #expect(LaunchTarget.resolve(program: nil, arguments: ["/bin/sh", "-c", "/Library/Gone/run.sh"]) == "/bin/sh")
        #expect(LaunchTarget.resolve(program: nil, arguments: ["/usr/bin/open", "-b", "com.foo"]) == "/usr/bin/open")
        #expect(LaunchTarget.resolve(program: nil, arguments: []) == nil)
    }
}
