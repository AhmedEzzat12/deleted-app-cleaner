import Testing
@testable import CleanerCore

struct LeftoverGrouperTests {
    func leftover(_ owner: OwnerKey, _ kind: LeftoverKind = .applicationSupport, size: Int64 = 10,
                  confidence: Confidence = .high, hint: String? = nil) -> Leftover {
        Leftover(item: ScannedItem(path: "/tmp/\(kind.rawValue)/\(owner.displayString)", kind: kind, scope: .user,
                                   size: size, displayNameHint: hint),
                 owner: owner, confidence: confidence, reason: "test")
    }

    @Test func mergesDescendantBundleIDsAndMatchingNames() throws {
        let apps = LeftoverGrouper.group([
            leftover(.bundleID("com.spotify.client"), .preferences),
            leftover(.bundleID("com.spotify.client.helper"), .caches),
            leftover(.name("Spotify"), .applicationSupport, confidence: .medium),
            leftover(.bundleID("com.other.Thing")),
        ])
        #expect(apps.count == 2)
        let spotify = try #require(apps.first { $0.id == "bundle:com.spotify.client" })
        #expect(spotify.leftovers.count == 3)
        #expect(spotify.displayName == "Spotify")
        #expect(spotify.totalSize == 30)
        #expect(spotify.confidence == .high)
    }

    @Test func vendorLevelKeyDoesNotAbsorbApps() {
        let apps = LeftoverGrouper.group([
            leftover(.bundleID("com.foo")),
            leftover(.bundleID("com.foo.alpha")),
            leftover(.bundleID("com.foo.beta")),
        ])
        #expect(apps.count == 3)
    }

    @Test func teamGroupJoinsSingleVendorGroup() {
        let apps = LeftoverGrouper.group([
            leftover(.bundleID("com.agilebits.onepassword7")),
            leftover(.teamGroup(teamID: "2BUA8C4S2C", rest: "com.agilebits"), .groupContainers),
        ])
        #expect(apps.count == 1)
    }

    @Test func displayNamePrefersMetadataHint() {
        let apps = LeftoverGrouper.group([leftover(.bundleID("com.foo.xyz"), hint: "Foo Studio")])
        #expect(apps.first?.displayName == "Foo Studio")
    }

    @Test func nameFromKeySkipsGenericComponents() {
        #expect(LeftoverGrouper.nameFromKey("com.spotify.client") == "Spotify")
        #expect(LeftoverGrouper.nameFromKey("com.microsoft.VSCode") == "VSCode")
        #expect(LeftoverGrouper.nameFromKey("com.foo") == "Foo")
    }

    @Test func sortsByConfidenceThenSize() {
        let apps = LeftoverGrouper.group([
            leftover(.name("Medium Big"), size: 1000, confidence: .medium),
            leftover(.bundleID("com.high.small"), size: 1),
        ])
        #expect(apps.map(\.displayName) == ["Small", "Medium Big"])
    }
}

extension LeftoverGrouperTests {
    @Test func goneVendorMergesIntoOneGroup() throws {
        let apps = LeftoverGrouper.group([
            leftover(.bundleID("com.citrix.receiver.helper")),
            leftover(.bundleID("com.citrix.UninstallReceiver.mac")),
            leftover(.teamGroup(teamID: "S272Y5R93J", rest: "com.citrix.shared"), .groupContainers),
            leftover(.bundleID("com.macpaw.CleanMyMac4")),
            leftover(.bundleID("com.macpaw.CleanMyMac4.Agent")),
            leftover(.bundleID("com.github.Electron")),
            leftover(.bundleID("com.github.atom")),
        ], isVendorGone: { _ in true })
        #expect(apps.count == 4)  // citrix, macpaw, and two separate com.github apps
        #expect(try #require(apps.first { $0.id == "vendor:com.citrix" }).leftovers.count == 3)
        #expect(apps.first { $0.id == "vendor:com.citrix" }?.displayName == "Citrix")
        #expect(apps.first { $0.id == "vendor:com.macpaw" }?.displayName == "CleanMyMac4")
    }
}
