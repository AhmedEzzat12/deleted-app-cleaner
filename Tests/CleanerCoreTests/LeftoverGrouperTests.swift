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

/// Fewer, more meaningful sidebar rows.
extension LeftoverGrouperTests {
    @Test func plainNamesSharingAVendorWordMerge() throws {
        let apps = LeftoverGrouper.group([
            leftover(.name("google-cloud-tools-java"), confidence: .low),
            leftover(.name("google-heartbeat-storage"), confidence: .low),
            leftover(.name("Adobe-Hub-App"), confidence: .low),
            leftover(.name("Adobe_CCXProcess.node"), .caches, confidence: .low),
            leftover(.name("Vivaldi"), confidence: .medium),
        ])
        let google = try #require(apps.first { $0.displayName == "Google" })
        #expect(google.leftovers.count == 2)
        #expect(apps.first { $0.displayName == "Adobe" }?.leftovers.count == 2)
        #expect(apps.contains { $0.displayName == "Vivaldi" })
    }

    @Test func vendorWordJoinsMatchingBundleGroup() {
        let apps = LeftoverGrouper.group([
            leftover(.bundleID("com.google.Drive"), confidence: .medium),
            leftover(.name("google-heartbeat-storage"), confidence: .low),
        ])
        #expect(apps.count == 1)
    }

    @Test func genericLeadingWordsDoNotMerge() {
        let apps = LeftoverGrouper.group([
            leftover(.name("Shared Data"), confidence: .medium),
            leftover(.name("Shared Cache"), .caches, confidence: .medium),
        ])
        #expect(apps.count == 2)
    }

    @Test func reviewSingletonsCollapseIntoUnattributed() throws {
        let apps = LeftoverGrouper.group([
            leftover(.name("Baseband"), .logs, confidence: .low),
            leftover(.name("WebPush"), confidence: .low),
            leftover(.name("plux"), .caches, confidence: .low),
            leftover(.name("Opera"), confidence: .medium),
            leftover(.bundleID("com.gone.App"), confidence: .high),
        ])
        let other = try #require(apps.first { $0.id == LeftoverGrouper.unattributedID })
        #expect(other.leftovers.count == 3)
        #expect(other.displayName == "Unattributed")
        #expect(apps.count == 3)
        #expect(apps.last?.id == LeftoverGrouper.unattributedID)  // always listed last
    }

    @Test func namedReviewItemsKeepTheirGroup() {
        // A Review item whose app is known (from a hint) is still an app, not "unattributed".
        let apps = LeftoverGrouper.group([leftover(.name("x-thing"), confidence: .low, hint: "Some App")])
        #expect(apps.first?.displayName == "Some App")
    }
}

extension LeftoverGrouperTests {
    @Test func namesPreferTheAppComponent() {
        #expect(LeftoverGrouper.nameFromKey("ru.keepcoder.Telegram.FocusIntents") == "Telegram")
        #expect(LeftoverGrouper.nameFromKey("dev.orbstack.OrbStack.privhelper") == "OrbStack")
        #expect(LeftoverGrouper.nameFromKey("com.spotify.client") == "Spotify")
        #expect(LeftoverGrouper.nameFromKey("com.openai.chat") == "Openai Chat")
        #expect(LeftoverGrouper.nameFromKey("jetbrains.iu.252") == "Jetbrains")
    }
}
