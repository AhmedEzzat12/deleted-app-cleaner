import Foundation
import Testing
@testable import CleanerCore

/// Cases found by running `--list` on a real Mac; each one was a false positive or mis-parse.
struct RealWorldRegressionTests {
    let matcher = OrphanMatcher(
        index: InstalledAppIndex(apps: [
            InstalledApp(bundleID: "com.raycast.macos", name: "Raycast", teamID: "SY64MV22J9", path: "/Applications/Raycast.app"),
            InstalledApp(bundleID: "com.teamviewer.TeamViewer", name: "TeamViewer", path: "/Applications/TeamViewer.app"),
        ]),
        now: Date(timeIntervalSince1970: 1_800_000_000)
    )

    func item(_ name: String, _ kind: LeftoverKind, scope: Scope = .user, declared: String? = nil) -> ScannedItem {
        ScannedItem(path: "/x/\(name)", kind: kind, scope: scope, declaredOwnerID: declared)
    }

    @Test func teamPrefixedApplicationScriptsUseTeam() {
        #expect(CandidateExtractor.ownerKey(forName: "SY64MV22J9.com.raycast.macos.shared", kind: .applicationScripts)
            == .teamGroup(teamID: "SY64MV22J9", rest: "com.raycast.macos.shared"))
        #expect(matcher.evaluate(item("SY64MV22J9.com.raycast.macos.shared", .applicationScripts)) == nil)
    }

    @Test func groupPrefixedApplicationScriptsStripGroup() {
        #expect(CandidateExtractor.ownerKey(forName: "group.com.openai.chat", kind: .applicationScripts) == .bundleID("com.openai.chat"))
    }

    @Test func systemAndSDKIdentifiersAreExcluded() {
        for name in ["org.cups.printers.plist", "com.amplitude.storage.amplitude-swift-storage-default_instance.plist",
                     "com.segment.storage.oai.plist", "com.bugsnag.Bugsnag", "com.plausiblelabs.crashreporter.data",
                     "io.branch", "org.jcef.jcef.helper.renderer.plist", "org.swift.swiftpm"] {
            #expect(matcher.evaluate(item(name, .preferences)) == nil, "\(name) should be excluded")
        }
        for name in ["SiriTTS", "TrickPlay", "SharedImageCache", "PFSceneTaxonomyData_99.index", "iLifeMediaBrowser"] {
            #expect(matcher.evaluate(item(name, .caches)) == nil, "\(name) should be excluded")
        }
    }

    @Test func receiptFromInstalledVendorIsMedium() throws {
        var receipt = item("com.teamviewer.teamviewerEnforceUIVersion.plist", .packageReceipt, scope: .system)
        receipt.receipt = ReceiptInfo(packageID: "com.teamviewer.teamviewerEnforceUIVersion", filesChecked: 25, filesRemaining: 0)
        #expect(try #require(matcher.evaluate(receipt)).confidence == .medium)
    }

    @Test func receiptWithFewFilesIsMedium() throws {
        var receipt = item("com.foo.tiny.plist", .packageReceipt, scope: .system)
        receipt.receipt = ReceiptInfo(packageID: "com.foo.tiny", filesChecked: 2, filesRemaining: 0)
        #expect(try #require(matcher.evaluate(receipt)).confidence == .medium)
    }

    @Test func receiptForInstalledPackageIDIsNotReported() {
        var receipt = item("com.raycast.macos.plist", .packageReceipt, scope: .system)
        receipt.receipt = ReceiptInfo(packageID: "com.raycast.macos", filesChecked: 25, filesRemaining: 0)
        #expect(matcher.evaluate(receipt) == nil)
    }

    @Test func uuidContainersUseDeclaredOwnerOrAreSkipped() throws {
        let uuid = "31B665FB-03D8-4067-BB5C-02920C6EFCAB"
        #expect(matcher.evaluate(item(uuid, .containers)) == nil)
        #expect(matcher.evaluate(item(uuid, .applicationScripts)) == nil)
        #expect(matcher.evaluate(item(uuid, .containers, declared: "com.raycast.macos.extension")) == nil)
        let orphan = try #require(matcher.evaluate(item(uuid, .containers, declared: "com.gone.App")))
        #expect(orphan.owner == .bundleID("com.gone.App"))
    }

    @Test func localizedSuffixIsStripped() {
        #expect(CandidateExtractor.ownerKey(forName: "Logitech.localized", kind: .applicationSupport) == .name("Logitech"))
    }
}

extension RealWorldRegressionTests {
    @Test func sdkNamesWithInvalidCharactersAreExcluded() {
        #expect(matcher.evaluate(item("com.amplitude.storage.amplitude-swift-identify-$default_instance.plist", .preferences)) == nil)
    }

    @Test func rotatedLogsUseBaseName() {
        #expect(CandidateExtractor.ownerKey(forName: "warp.log.old.0", kind: .logs) == .name("warp"))
        #expect(CandidateExtractor.ownerKey(forName: "com.foo.bar.log", kind: .logs) == .bundleID("com.foo.bar"))
    }

    @Test func displayNames() {
        #expect(LeftoverGrouper.nameFromKey("com.openai.chat") == "Openai Chat")
        #expect(LeftoverGrouper.nameFromKey("dev.orbstack.OrbStack.privhelper") == "OrbStack")
        #expect(LeftoverGrouper.nameFromKey("jetbrains.iu.252") == "Jetbrains")
        #expect(LeftoverGrouper.nameFromKey("app.immich.share") == "Immich Share")
        #expect(LeftoverGrouper.nameFromKey("com.spotify.client") == "Spotify")
    }
}

extension RealWorldRegressionTests {
    @Test func teamPrefixedPreferenceSuite() {
        #expect(CandidateExtractor.ownerKey(forName: "S8EX82NJP6.com.macpaw.CleanMyMac4.plist", kind: .preferences)
            == .teamGroup(teamID: "S8EX82NJP6", rest: "com.macpaw.CleanMyMac4"))
        #expect(CandidateExtractor.ownerKey(forName: "group.com.foo.Bar.plist", kind: .preferences) == .bundleID("com.foo.Bar"))
    }

    @Test func groupsSharingAMetadataNameMerge() {
        func job(_ label: String) -> Leftover {
            Leftover(item: ScannedItem(path: "/Library/LaunchAgents/\(label).plist", kind: .launchAgent, scope: .system,
                                       displayNameHint: "Jump Desktop Connect"),
                     owner: .bundleID(label), confidence: .high, reason: "t")
        }
        let apps = LeftoverGrouper.group([job("com.p5sys.jump.connect.agent"), job("com.p5sys.jump.connect.service")])
        #expect(apps.count == 1)
        #expect(apps.first?.displayName == "Jump Desktop Connect")
    }

    @Test func vendorGroupWithOneRootUsesAppName() {
        func l(_ owner: OwnerKey) -> Leftover {
            Leftover(item: ScannedItem(path: "/x/\(owner.displayString)", kind: .caches, scope: .user), owner: owner, confidence: .high, reason: "t")
        }
        let apps = LeftoverGrouper.group([
            l(.bundleID("ru.keepcoder.Telegram")), l(.bundleID("ru.keepcoder.Telegram.TelegramShare")),
            l(.teamGroup(teamID: "6N38VWS5BX", rest: "ru.keepcoder.Telegram.FocusIntents")),
        ], isVendorGone: { _ in true })
        #expect(apps.count == 1)
        #expect(apps.first?.displayName == "Telegram")
    }
}

/// Findings from the pre-release safety review.
struct SafetyReviewTests {
    let matcher = OrphanMatcher(
        index: InstalledAppIndex(apps: [InstalledApp(bundleID: "com.vendor.App", name: "Vendor App", path: "/Applications/Vendor App.app")]),
        now: Date(timeIntervalSince1970: 1_800_000_000)
    )

    func job(label: String, program: String) -> ScannedItem {
        var item = ScannedItem(path: "/Users/test/Library/LaunchAgents/\(label).plist", kind: .launchAgent, scope: .user)
        item.launchJob = LaunchJobInfo(label: label, program: program, programExists: false)
        return item
    }

    @Test func missingProgramOnExternalVolumeIsNotHigh() {
        // Unplugged drive: the program only looks missing. Owner rules decide instead (not installed → High is
        // still possible, so use an installed-vendor label to show the fallback happened).
        let result = matcher.evaluate(job(label: "com.vendor.backup", program: "/Volumes/Backup/run.sh"))
        #expect(result?.confidence == .medium)
    }

    @Test func missingProgramInProtectedUserFolderIsNotHigh() {
        let result = matcher.evaluate(job(label: "com.vendor.sync", program: "/Users/test/Documents/scripts/sync.sh"))
        #expect(result?.confidence == .medium)
    }

    @Test func missingProgramWhoseOwnerIsInstalledIsMedium() throws {
        let result = try #require(matcher.evaluate(job(label: "com.vendor.App.helper", program: "/Applications/Old.app/Contents/MacOS/helper")))
        #expect(result.confidence == .medium)
    }

    @Test func missingProgramOfUnknownOwnerStaysHigh() throws {
        let result = try #require(matcher.evaluate(job(label: "com.gone.updater", program: "/Applications/Gone.app/Contents/MacOS/updater")))
        #expect(result.confidence == .high)
    }

    @Test func dotComponentsAreNeverDeletable() {
        #expect(!LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/a/../b", home: "/Users/test"))
        #expect(!LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/./b", home: "/Users/test"))
        #expect(LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/b", home: "/Users/test"))
    }
}
