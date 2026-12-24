import Foundation
import Testing
@testable import CleanerCore

struct UninstallPlannerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let slack = SnapshotApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", path: "/Applications/Slack.app",
                            teamID: "BQR82RBBHL", containers: ["BQR82RBBHL.slack"])

    func item(_ path: String, _ kind: LeftoverKind) -> ScannedItem {
        // Modified today: the app is in daily use, which must not hide its data from its own uninstall.
        ScannedItem(path: "/Users/test/Library/\(path)", kind: kind, scope: .user, lastModified: now)
    }

    func plan(_ app: SnapshotApp, others: [InstalledApp] = [], items: [ScannedItem], casks: [CaskEntry] = []) -> [String] {
        let inventory = ScanInventory(
            apps: [InstalledApp(bundleID: app.bundleID, name: app.name, teamID: app.teamID, path: app.path, claimedContainers: app.containers ?? []),
                   InstalledApp(bundleID: app.bundleID + ".helper", name: "Helper", path: app.path + "/Contents/Helper.app")] + others,
            extraBundleIDs: [app.bundleID, "application.\(app.bundleID).123.456"], extraNames: ["slack"], candidates: items,
            safety: SafetyRules(), sources: EvidenceSources(casks: CaskIndex(entries: casks, home: "/Users/test")))
        let matcher = UninstallPlanner.matcher(removing: app, from: inventory, home: "/Users/test", now: now)
        return UninstallPlanner.leftovers(of: app, in: items, matcher: matcher).map(\.item.name).sorted()
    }

    @Test func findsEverythingTheAppOwnsAndNothingElse() {
        let found = plan(slack, items: [
            item("Caches/com.tinyspeck.slackmacgap", .caches), item("Caches/com.tinyspeck.slackmacgap.ShipIt", .caches),
            item("Application Support/Slack", .applicationSupport), item("Group Containers/BQR82RBBHL.slack", .groupContainers),
            item("Caches/com.unrelated.gone", .caches), item("Application Support/Whatever", .applicationSupport),
        ], casks: [CaskEntry(token: "slack", name: "Slack", bundleIDs: ["com.tinyspeck.slackmacgap"], apps: ["Slack"])])
        #expect(found == ["BQR82RBBHL.slack", "Slack", "com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap.ShipIt"])
    }

    @Test func dataSharedWithAnotherInstalledAppStays() {
        let word = SnapshotApp(bundleID: "com.microsoft.Word", name: "Microsoft Word", path: "/Applications/Microsoft Word.app",
                               teamID: "UBF8T346G9", containers: ["UBF8T346G9.Office"])
        let excel = InstalledApp(bundleID: "com.microsoft.Excel", name: "Microsoft Excel", teamID: "UBF8T346G9",
                                 path: "/Applications/Microsoft Excel.app", claimedContainers: ["UBF8T346G9.Office"])
        #expect(plan(word, others: [excel], items: [
            item("Group Containers/UBF8T346G9.Office", .groupContainers), item("Containers/com.microsoft.Word", .containers),
        ]) == ["com.microsoft.Word"])
    }

    @Test func secondCopyKeepsTheData() {
        let copy = InstalledApp(bundleID: slack.bundleID, name: "Slack", path: "/Users/test/Applications/Slack.app")
        #expect(plan(slack, others: [copy], items: [item("Caches/com.tinyspeck.slackmacgap", .caches)]).isEmpty)
    }

    @Test func onlyThirdPartyAppsInApplicationsAreUninstallable() {
        func allowed(_ path: String, _ id: String = "com.a.b") -> Bool {
            UninstallPlanner.isUninstallable(path: path, bundleID: id, home: "/Users/test")
        }
        #expect(allowed("/Applications/A.app"))
        #expect(allowed("/Applications/Vendor/A.app"))
        #expect(allowed("/Users/test/Applications/A.app"))
        #expect(!allowed("/Applications/Safari.app", "com.apple.Safari"))
        #expect(!allowed("/System/Applications/Notes.app"))
        #expect(!allowed("/Applications/A.app/Contents/B.app"))
        #expect(!allowed("/Applications/../etc/A.app"))
        #expect(!allowed("/Applications"))
    }
}

/// False positives from the December scan.
struct SharedVendorTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let index = InstalledAppIndex(apps: [InstalledApp(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA", path: "/Applications/IntelliJ IDEA.app")])

    func item(_ name: String, _ kind: LeftoverKind = .preferences) -> ScannedItem {
        ScannedItem(path: "/Users/test/Library/Preferences/\(name)", kind: kind, scope: .user)
    }

    @Test func vendorIsRecognizedWithoutItsTopLevelDomain() {
        #expect(OrphanMatcher(index: index, now: now).evaluate(item("jetbrains.iu.261.plist")) == nil)
    }

    @Test func pathSeveralProductsLeaveBehindIsSharedWhileTheVendorIsInstalled() {
        let casks = CaskIndex(entries: ["PhpStorm", "PyCharm CE"].map {
            CaskEntry(token: $0, name: $0, bundleIDs: ["com.jetbrains.\($0.prefix(3))"], apps: [$0], paths: ["~/Library/Preferences/jetbrains.jetprofile.asset.plist"])
        }, home: "/Users/test")
        let sources = EvidenceSources(casks: casks)
        #expect(OrphanMatcher(index: index, sources: sources, now: now).evaluate(item("jetbrains.jetprofile.asset.plist")) == nil)
        let gone = InstalledAppIndex(apps: [])
        #expect(OrphanMatcher(index: gone, sources: sources, now: now).evaluate(item("jetbrains.jetprofile.asset.plist")) != nil)
    }

    @Test func caskTiesOddlyNamedFilesToTheDeletedApp() throws {
        let zoom = CaskEntry(token: "zoom", name: "Zoom", bundleIDs: ["us.zoom.xos"], paths: ["~/Library/Preferences/ZoomChat.plist"])
        let log = DeletionLog(records: [DeletedAppRecord(bundleID: "us.zoom.xos", name: "zoom.us", path: "/Applications/zoom.us.app", noticedOn: now)])
        let leftover = try #require(OrphanMatcher(index: index, sources: EvidenceSources(deletionLog: log, casks: CaskIndex(entries: [zoom], home: "/Users/test")),
                                                  now: now).evaluate(item("ZoomChat.plist")))
        #expect(leftover.evidence.contains { $0.kind == .confirmedDeleted })
        #expect(leftover.item.displayNameHint == "zoom.us")
    }

    @Test func plugInsNeedMoreThanAbsence() {
        // Many plug-ins are installed on their own and never had an app.
        let plugin = item("com.standalone.synth.component", .plugIn)
        #expect(OrphanMatcher(index: index, now: now).evaluate(plugin) == nil)
        let log = DeletionLog(records: [DeletedAppRecord(bundleID: "com.standalone.synth", name: "Synth", path: "/Applications/Synth.app", noticedOn: now)])
        #expect(OrphanMatcher(index: index, sources: EvidenceSources(deletionLog: log), now: now).evaluate(plugin)?.confidence == .high)
    }
}

extension UninstallPlannerTests {
    @Test func jobsAndReceiptsPointingIntoTheAppAreIncluded() {
        var job = item("LaunchAgents/com.vendor.updater.plist", .launchAgent)
        job.launchJob = LaunchJobInfo(label: "com.vendor.updater", program: "/Applications/Slack.app/Contents/MacOS/updater", programExists: true)
        job.signingTeamID = "BQR82RBBHL"
        var receipt = item("x/com.tinyspeck.slackmacgap.plist", .packageReceipt)
        receipt.receipt = ReceiptInfo(packageID: "com.tinyspeck.slackmacgap", filesChecked: 25, filesRemaining: 25,
                                      appBundles: ["/Applications/Slack.app"], appBundlesRemaining: 1)
        #expect(plan(slack, items: [job, receipt]) == ["com.tinyspeck.slackmacgap.plist", "com.vendor.updater.plist"])
    }
}

extension UninstallPlannerTests {
    @Test func companionAppUnderTheSameIDDoesNotClaimTheMainAppsData() {
        let iterm = SnapshotApp(bundleID: "com.googlecode.iterm2", name: "iTerm", path: "/Applications/iTerm.app")
        let plugin = InstalledApp(bundleID: "com.googlecode.iterm2.iTermBrowserPlugin", name: "iTermBrowserPlugin", path: "/Applications/iTermBrowserPlugin.app")
        #expect(plan(iterm, others: [plugin], items: [
            item("Caches/com.googlecode.iterm2", .caches), item("Containers/com.googlecode.iterm2.iTermBrowserPlugin", .containers),
        ]) == ["com.googlecode.iterm2"])
    }

    @Test func updaterStagingCopyIsNotASecondInstall() {
        let staged = InstalledApp(bundleID: slack.bundleID, name: "Slack", path: "/Users/test/Library/Application Support/Slack/temp/Slack.app")
        #expect(plan(slack, others: [staged], items: [item("Caches/com.tinyspeck.slackmacgap", .caches)]).count == 1)
    }
}
