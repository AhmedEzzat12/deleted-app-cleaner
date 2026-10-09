import Foundation
import Testing
@testable import CleanerCore

/// The evidence-scoring signals: ownership proofs, positive history, and thresholds.
struct EvidenceScoringTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let home = "/Users/test"

    let index = InstalledAppIndex(apps: [
        InstalledApp(bundleID: "com.teamviewer.TeamViewer", name: "TeamViewer", teamID: "H7UGFBUGV6", path: "/Applications/TeamViewer.app"),
        InstalledApp(bundleID: "com.raycast.macos", name: "Raycast", teamID: "SY64MV22J9", path: "/Applications/Raycast.app",
                     claimedContainers: ["SY64MV22J9.com.raycast.shared", "group.com.raycast.widgets"]),
        InstalledApp(bundleID: "us.zoom.xos", name: "zoom.us", path: "/Applications/zoom.us.app"),
        InstalledApp(bundleID: "com.microsoft.Word", name: "Microsoft Word", teamID: "UBF8T346G9", path: "/Applications/Microsoft Word.app"),
    ])

    func matcher(_ sources: EvidenceSources = EvidenceSources(), vocabulary: Set<String> = []) -> OrphanMatcher {
        OrphanMatcher(index: index, safety: SafetyRules(systemVocabulary: vocabulary), sources: sources, now: now)
    }

    func item(_ name: String, _ kind: LeftoverKind = .applicationSupport, in folder: String = "/Users/test/Library/Application Support",
              modified: Date? = nil) -> ScannedItem {
        ScannedItem(path: "\(folder)/\(name)", kind: kind, scope: .user, lastModified: modified)
    }

    // MARK: Thresholds

    @Test func scoreThresholds() {
        #expect(Evidence.confidence(forScore: 7) == .high)
        #expect(Evidence.confidence(forScore: 4) == .high)
        #expect(Evidence.confidence(forScore: 3) == .medium)
        #expect(Evidence.confidence(forScore: 2) == .medium)
        #expect(Evidence.confidence(forScore: 1) == .low)
        #expect(Evidence.confidence(forScore: 0) == nil)
        #expect(Evidence.confidence(forScore: -3) == nil)
    }

    @Test func reasonListsSignedEvidence() throws {
        let leftover = try #require(matcher().evaluate(item("com.gone.App")))
        #expect(leftover.reason == "+2 No installed app has the ID com.gone.App")
    }

    // MARK: Ownership proofs

    @Test func systemVocabularyHidesMacOSNames() {
        #expect(matcher(vocabulary: ["windowserver"]).evaluate(item("WindowServer", .logs, in: "/Library/Logs")) == nil)
        #expect(matcher(vocabulary: ["windowserver"]).evaluate(item("SomeVendorThing")) != nil)
    }

    @Test func helperSignedByInstalledTeamIsOwned() {
        var helper = ScannedItem(path: "/Library/PrivilegedHelperTools/com.teamviewer.Helper", kind: .privilegedHelper, scope: .system)
        #expect(matcher().evaluate(helper) == nil)  // vendor rule already cancels it out
        helper = ScannedItem(path: "/Library/PrivilegedHelperTools/com.other.Helper", kind: .privilegedHelper, scope: .system,
                             signingTeamID: "H7UGFBUGV6")
        #expect(matcher().evaluate(helper) == nil)  // unrelated ID, but signed by TeamViewer's team
    }

    @Test func entitlementClaimedContainersAreOwned() {
        let folder = "/Users/test/Library/Group Containers"
        #expect(matcher().evaluate(item("SY64MV22J9.com.raycast.shared", .groupContainers, in: folder)) == nil)
        #expect(matcher().evaluate(item("com.raycast.widgets", .applicationScripts, in: "/Users/test/Library/Application Scripts")) == nil)
        #expect(matcher().evaluate(item("ABCDE12345.com.other.shared", .groupContainers, in: folder)) != nil)
    }

    @Test func nameStartingWithInstalledAppIsHidden() {
        // "ZoomChat" starts with "zoomus"? No — but "TeamViewer QuickSupport" starts with "TeamViewer".
        #expect(matcher().evaluate(item("TeamViewer QuickSupport", .caches, in: "/Users/test/Library/Caches")) == nil)
        // Prefix matching needs ≥ 5 characters on both sides.
        #expect(index.installedApp(prefixing: "Zoomies") == nil)
    }

    // MARK: Receipts

    @Test func receiptOfInstalledAppBundleIsNotReported() {
        // Microsoft AutoUpdate replaced the sampled files, but Word.app is still there.
        let receipt = ScannedItem(path: "/private/var/db/receipts/com.microsoft.package.Microsoft_Word.app.plist", kind: .packageReceipt,
                                  scope: .system, receipt: ReceiptInfo(packageID: "com.microsoft.package.Microsoft_Word.app",
                                                                       filesChecked: 25, filesRemaining: 0,
                                                                       appBundles: ["/Applications/Microsoft Word.app"], appBundlesRemaining: 1))
        #expect(matcher().evaluate(receipt) == nil)
    }

    @Test func receiptWhoseAppIsGoneIsHigh() throws {
        let receipt = ScannedItem(path: "/private/var/db/receipts/com.gone.pkg.plist", kind: .packageReceipt, scope: .system,
                                  receipt: ReceiptInfo(packageID: "com.gone.pkg", filesChecked: 25, filesRemaining: 0,
                                                       appBundles: ["/Applications/Gone.app"], appBundlesRemaining: 0))
        let leftover = try #require(matcher().evaluate(receipt))
        #expect(leftover.score == 5)  // +3 app gone, +2 owner not installed
        #expect(leftover.confidence == .high)
    }

    // MARK: Positive evidence

    @Test func installHistoryCorroboratesAndNames() throws {
        let history = InstallHistory(records: [
            InstallRecord(displayName: "Slack", identifiers: ["com.tinyspeck.slackmacgap"], date: now.addingTimeInterval(-300 * 86_400), source: "appstoreagent"),
        ])
        let leftover = try #require(matcher(EvidenceSources(installHistory: history))
            .evaluate(item("com.tinyspeck.slackmacgap.ShipIt", .caches, in: "/Users/test/Library/Caches")))
        #expect(leftover.score == 4)  // +2 not installed, +2 installed from the App Store once
        #expect(leftover.confidence == .high)
        #expect(leftover.item.displayNameHint == "Slack")
    }

    @Test func caskLeftoverCorroboratesPlainNames() throws {
        let casks = CaskIndex(entries: [
            CaskEntry(token: "spotify", name: "Spotify", bundleIDs: ["com.spotify.client"], apps: ["Spotify"],
                      paths: ["~/Library/Application Support/Spotify", "~/Library/Caches/com.spotify.client*"]),
        ], home: home)
        let sources = EvidenceSources(casks: casks)
        let folder = try #require(matcher(sources).evaluate(item("Spotify")))
        #expect(folder.score == 4)  // +1 name unmatched, +3 Homebrew says it's Spotify's
        #expect(folder.confidence == .high)
        let cache = try #require(matcher(sources).evaluate(item("com.spotify.client.helper", .caches, in: "/Users/test/Library/Caches")))
        #expect(cache.evidence.contains { $0.kind == .caskLeftover })
    }

    @Test func caskOfInstalledAppClaimsItsPaths() {
        let casks = CaskIndex(entries: [
            CaskEntry(token: "zoom", name: "Zoom", bundleIDs: ["us.zoom.xos"], apps: ["zoom.us"], paths: ["~/Library/Preferences/ZoomChat.plist"]),
        ], home: home)
        #expect(matcher(EvidenceSources(casks: casks)).evaluate(item("ZoomChat.plist", .preferences, in: "/Users/test/Library/Preferences")) == nil)
    }

    @Test func caskIgnoresVagueAndDeepPatterns() {
        let casks = CaskIndex(entries: [
            CaskEntry(token: "vague", name: "Vague", paths: ["~/Library/Caches/*", "~/Library/Application Support/*/Thing", "~/Library/Caches/a*"]),
        ], home: home)
        #expect(casks.casks(for: item("Anything", .caches, in: "/Users/test/Library/Caches")).isEmpty)
    }

    @Test func confirmedDeletionWinsOverRecentActivity() throws {
        let log = DeletionLog(records: [
            DeletedAppRecord(bundleID: "com.postmanlabs.mac", name: "Postman", path: "/Applications/Postman.app", noticedOn: now.addingTimeInterval(-86_400)),
        ])
        let leftover = try #require(matcher(EvidenceSources(deletionLog: log))
            .evaluate(item("com.postmanlabs.mac.ShipIt", .caches, in: "/Users/test/Library/Caches", modified: now.addingTimeInterval(-3_600))))
        #expect(leftover.score == 6)  // +4 watched it go, +2 not installed; recency ignored
        #expect(leftover.item.displayNameHint == "Postman")
    }

    // MARK: Deletion log

    @Test func deletionLogRecordsVanishedAppsOnly() {
        let previous = [
            SnapshotApp(bundleID: "com.postmanlabs.mac", name: "Postman", path: "/Applications/Postman.app"),
            SnapshotApp(bundleID: "com.raycast.macos", name: "Raycast", path: "/Applications/Raycast.app"),
            SnapshotApp(bundleID: "com.external.Tool", name: "Tool", path: "/Volumes/Work/Tool.app"),
        ]
        let log = DeletionLog(records: []).updated(previous: previous, index: index, now: now)
        #expect(log.records.map(\.bundleID) == ["com.postmanlabs.mac"])
        // Reinstalling removes it again.
        let reinstalled = InstalledAppIndex(apps: [InstalledApp(bundleID: "com.postmanlabs.mac", name: "Postman", path: "/Applications/Postman.app")])
        #expect(log.updated(previous: [], index: reinstalled, now: now).records.isEmpty)
    }
}

/// False positives found on the first real scan with evidence scoring.
extension EvidenceScoringTests {
    @Test func caskWithoutIdentityGivesNoEvidence() {
        // Homebrew's `zoom` cask installs a pkg and names no bundle ID or app: we can't tell if it's installed.
        let casks = CaskIndex(entries: [CaskEntry(token: "zoom", name: "Zoom", paths: ["~/Library/Preferences/ZoomChat.plist"])], home: home)
        let leftover = matcher(EvidenceSources(casks: casks)).evaluate(item("ZoomChat.plist", .preferences, in: "/Users/test/Library/Preferences"))
        #expect(leftover?.evidence.contains { $0.kind == .caskLeftover } != true)
    }

    @Test func receiptInstalledIntoStagingFolderIsNoEvidence() {
        // Microsoft AutoUpdate installs into Clones.noindex and moves the app afterwards.
        let receipt = ScannedItem(path: "/private/var/db/receipts/com.microsoft.package.DFonts.plist", kind: .packageReceipt, scope: .system,
                                  receipt: ReceiptInfo(packageID: "com.microsoft.package.DFonts", filesChecked: 25, filesRemaining: 0,
                                                       installedToStagingLocation: true))
        #expect(matcher().evaluate(receipt) == nil)
    }

    @Test func receiptAppInstalledElsewhereByNameIsNotGone() {
        let receipt = ScannedItem(path: "/private/var/db/receipts/com.microsoft.package.Microsoft_Word.app.plist", kind: .packageReceipt,
                                  scope: .system, receipt: ReceiptInfo(packageID: "com.microsoft.package.Microsoft_Word.app",
                                                                       filesChecked: 25, filesRemaining: 0,
                                                                       appBundles: ["/Users/test/Library/Caches/x/Microsoft Word.app"],
                                                                       appBundlesRemaining: 0))
        #expect(matcher().evaluate(receipt) == nil)
    }
}

extension EvidenceScoringTests {
    @Test func receiptWhoseComponentsMovedIsNotReported() {
        // A 2023 Office receipt put the licensing helper in Application Support; today it lives in PrivilegedHelperTools.
        let receipt = ScannedItem(path: "/private/var/db/receipts/com.microsoft.package.com.microsoft.office.licensingV2.helper.plist",
                                  kind: .packageReceipt, scope: .system,
                                  receipt: ReceiptInfo(packageID: "com.microsoft.package.com.microsoft.office.licensingV2.helper",
                                                       filesChecked: 2, filesRemaining: 0, componentsFoundElsewhere: true))
        #expect(matcher().evaluate(receipt) == nil)
    }
}

/// The deletion log remembers what each vanished app owned, not just its bundle ID.
extension EvidenceScoringTests {
    var bartenderLog: DeletionLog {
        DeletionLog(records: [DeletedAppRecord(bundleID: "com.surteesstudios.Bartender", name: "Bartender 5",
                                               path: "/Applications/Bartender 5.app", noticedOn: now.addingTimeInterval(-86_400),
                                               teamID: "8DD663WDX4", containers: ["8DD663WDX4.com.surteesstudios.shared"])])
    }

    @Test func containerOfDeletedAppIsConfirmedEvenIfNamedDifferently() throws {
        let leftover = try #require(matcher(EvidenceSources(deletionLog: bartenderLog))
            .evaluate(item("8DD663WDX4.com.surteesstudios.shared", .groupContainers, in: "/Users/test/Library/Group Containers")))
        #expect(leftover.evidence.contains { $0.kind == .confirmedDeleted })
        #expect(leftover.confidence == .high)
        #expect(leftover.item.displayNameHint == "Bartender 5")
    }

    @Test func helperSignedByDeletedAppsTeamIsConfirmed() throws {
        let helper = ScannedItem(path: "/Library/PrivilegedHelperTools/com.surteesstudios.unrelated-name", kind: .privilegedHelper,
                                 scope: .system, signingTeamID: "8DD663WDX4")
        let leftover = try #require(matcher(EvidenceSources(deletionLog: bartenderLog)).evaluate(helper))
        #expect(leftover.evidence.contains { $0.kind == .confirmedDeleted })
    }

    @Test func logCarriesTeamAndContainersFromSnapshot() {
        let previous = [SnapshotApp(bundleID: "com.gone.App", name: "Gone", path: "/Applications/Gone.app",
                                    teamID: "ABCDE12345", containers: ["group.com.gone.shared"])]
        let record = DeletionLog(records: []).updated(previous: previous, index: index, now: now).records.first
        #expect(record?.teamID == "ABCDE12345")
        #expect(record?.containers == ["group.com.gone.shared"])
    }

    @Test func oldSnapshotsWithoutTeamStillDecode() throws {
        let json = #"[{"bundleID":"com.a.b","name":"B","path":"/Applications/B.app"}]"#
        let apps = try JSONDecoder().decode([SnapshotApp].self, from: Data(json.utf8))
        #expect(apps.first?.teamID == nil)
        #expect(apps.first?.containers == nil)
    }
}
