import Foundation
import Testing
@testable import CleanerCore

struct OrphanMatcherTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let home = "/Users/test/Library"

    var matcher: OrphanMatcher {
        OrphanMatcher(
            index: InstalledAppIndex(apps: [
                InstalledApp(bundleID: "com.google.Chrome", name: "Google Chrome", teamID: "EQHXZ8M8AV", path: "/Applications/Google Chrome.app"),
            ]),
            safety: SafetyRules(ignoredKeys: ["com.ignored.app"]),
            now: now
        )
    }

    func item(_ name: String, _ kind: LeftoverKind = .applicationSupport, modified: Date? = nil) -> ScannedItem {
        ScannedItem(path: "\(home)/X/\(name)", kind: kind, scope: .user, lastModified: modified)
    }

    @Test func unknownBundleIDAloneIsMedium() throws {
        // Absence of an installed owner is +2: worth showing, not worth pre-checking without corroboration.
        let leftover = try #require(matcher.evaluate(item("com.spotify.client")))
        #expect(leftover.confidence == .medium)
        #expect(leftover.score == 2)
    }

    @Test func installedBundleIDIsNotReported() {
        #expect(matcher.evaluate(item("com.google.Chrome")) == nil)
        #expect(matcher.evaluate(item("com.google.Chrome.helper.plist", .preferences)) == nil)
    }

    @Test func sameVendorCancelsOut() {
        // +2 not installed, −2 vendor still installed: nothing left to show.
        #expect(matcher.evaluate(item("com.google.Drive")) == nil)
    }

    @Test func plainNameAloneIsReview() throws {
        #expect(try #require(matcher.evaluate(item("Spotify"))).confidence == .low)
        #expect(matcher.evaluate(item("Google")) == nil)
    }

    @Test func teamGroups() throws {
        #expect(matcher.evaluate(item("EQHXZ8M8AV.com.google.keystone", .groupContainers)) == nil)
        #expect(try #require(matcher.evaluate(item("UBF8T346G9.Office", .groupContainers))).confidence == .low)
    }

    @Test func recentModificationHidesWeakEvidence() throws {
        #expect(matcher.evaluate(item("com.spotify.client", modified: now.addingTimeInterval(-2 * 86_400))) == nil)
        let old = try #require(matcher.evaluate(item("com.spotify.client", modified: now.addingTimeInterval(-45 * 86_400))))
        #expect(old.confidence == .medium)
    }

    @Test func safetyExclusions() {
        #expect(matcher.evaluate(item("com.apple.Safari")) == nil)
        #expect(matcher.evaluate(item("group.com.apple.notes", .groupContainers)) == nil)
        #expect(matcher.evaluate(item("243LU875E5.groups.com.apple.podcasts", .groupContainers)) == nil)
        #expect(matcher.evaluate(item("CloudDocs")) == nil)
        #expect(matcher.evaluate(item("Homebrew", .caches)) == nil)
        #expect(matcher.evaluate(item("com.ignored.app")) == nil)
        var link = item("com.spotify.client")
        link.isSymlink = true
        #expect(matcher.evaluate(link) == nil)
    }

    @Test func launchJobWithMissingProgramIsHighEvenIfRecent() throws {
        var job = item("com.foo.updater.plist", .launchAgent, modified: now)
        job.launchJob = LaunchJobInfo(label: "com.foo.updater", program: "/Applications/Foo.app/Contents/MacOS/updater", programExists: false)
        let leftover = try #require(matcher.evaluate(job))
        #expect(leftover.confidence == .high)
        #expect(leftover.owner == .bundleID("com.foo.updater"))
    }

    @Test func launchJobWithLiveProgramIsNotReported() {
        var job = item("homebrew.mxcl.postgresql.plist", .launchAgent)
        job.launchJob = LaunchJobInfo(label: "homebrew.mxcl.postgresql", program: "/opt/homebrew/bin/postgres", programExists: true)
        #expect(matcher.evaluate(job) == nil)
    }

    @Test func launchDaemonForLeftoverHelperToolFallsThroughToOwner() throws {
        var job = item("com.foo.helper.plist", .launchDaemon)
        job.launchJob = LaunchJobInfo(label: "com.foo.helper", program: "/Library/PrivilegedHelperTools/com.foo.helper", programExists: true)
        #expect(try #require(matcher.evaluate(job)).confidence == .medium)
    }

    @Test func receipts() throws {
        func receipt(checked: Int, remaining: Int) -> ScannedItem {
            ScannedItem(path: "/private/var/db/receipts/com.foo.pkg.plist", kind: .packageReceipt, scope: .system,
                        receipt: ReceiptInfo(packageID: "com.foo.pkg", filesChecked: checked, filesRemaining: remaining))
        }
        #expect(try #require(matcher.evaluate(receipt(checked: 5, remaining: 0))).confidence == .high)
        #expect(matcher.evaluate(receipt(checked: 5, remaining: 1)) == nil)
        #expect(matcher.evaluate(receipt(checked: 0, remaining: 0)) == nil)
    }
}

extension OrphanMatcherTests {
    @Test func launchJobOwnedByInstalledAppIsNotReported() {
        var job = item("com.vendor.sync.plist", .launchAgent)
        job.launchJob = LaunchJobInfo(label: "com.vendor.sync", program: "/Applications/Gone.app/Contents/MacOS/sync",
                                      programExists: false, associatedBundleIDs: ["com.google.Chrome"])
        #expect(matcher.evaluate(job) == nil)
    }
}

struct LeftoverLocationsTests {
    let home = "/Users/test"

    @Test func onlyDirectChildrenOfCatalogLocationsAreDeletable() {
        #expect(LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/com.foo.bar", home: home))
        #expect(LeftoverLocations.isDeletable(path: "/Library/LaunchDaemons/com.foo.helper.plist", home: home))
        #expect(LeftoverLocations.isDeletable(path: "/private/var/db/receipts/com.foo.pkg.plist", home: home))
        #expect(!LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches", home: home))
        #expect(!LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/com.foo/deep", home: home))
        #expect(!LeftoverLocations.isDeletable(path: "/Users/test/Library/Caches/../Keychains", home: home))
        #expect(!LeftoverLocations.isDeletable(path: "/Applications/Foo.app", home: home))
    }
}
