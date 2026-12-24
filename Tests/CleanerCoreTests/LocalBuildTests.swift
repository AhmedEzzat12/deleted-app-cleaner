import Foundation
import Testing
@testable import CleanerCore

struct LocalBuildTests {
    let home = "/Users/test"
    func kind(_ path: String) -> LocalBuild? { LocalBuild.classify(path: home + "/" + path, home: home) }

    @Test func buildProducts() {
        #expect(kind("Developer/player/build/Tuner.app") == .product)
        #expect(kind("Developer/player/.build/xcode-ios-sim/Build/Products/Debug-iphonesimulator/Tuner.app") == .product)
        #expect(kind("Library/Developer/Xcode/DerivedData/Foo-abc/Build/Products/Debug/Foo.app") == .product)
    }

    @Test func archivesAreKeptApart() {
        #expect(kind("Developer/player/build/ios/Antenna.xcarchive/Products/Applications/Tuner.app") == .archive)
        #expect(kind("Library/Developer/Xcode/Archives/2026-12-01/Foo.xcarchive/Products/Applications/Foo.app") == .archive)
        #expect(LocalBuild.archiveBundlePath(
            for: "/Users/test/Developer/player/build/ios/Antenna.xcarchive/Products/Applications/Tuner.app", home: home)
            == "/Users/test/Developer/player/build/ios/Antenna.xcarchive")
    }

    @Test func everythingElseIsNotABuild() {
        #expect(kind("Applications/DeletedAppCleaner.app") == nil)
        #expect(kind("Developer/gateway/node_modules/node-notifier/vendor/terminal-notifier.app") == nil)
        #expect(kind("Developer/soonbar/.build/out/Products/Debug/Sparkle.framework/Versions/B/Updater.app") == nil)
        #expect(kind("Developer/soonbar/.build/sparkle-tools/2.10.0/Sparkle Test App.app") == nil)
        #expect(kind("Library/Application Support/firefoxpwa/runtime/Firefox.app") == nil)
        #expect(LocalBuild.classify(path: "/Applications/Foo.app", home: home) == nil)
    }

    @Test func buildFolderExtractionProtectsSiblingArchivesAndRoots() {
        #expect(LocalBuild.buildFolder(
            for: "/Users/test/Library/Developer/Xcode/DerivedData/Foo-abc/Build/Products/Debug/Foo.app", home: home)
            == "/Users/test/Library/Developer/Xcode/DerivedData/Foo-abc")
        #expect(LocalBuild.buildFolder(
            for: "/Users/test/Developer/utilites-app/build/dd/Build/Products/Debug-iphonesimulator/ZodTools.app", home: home)
            == "/Users/test/Developer/utilites-app/build/dd")
        #expect(LocalBuild.buildFolder(
            for: "/Users/test/Developer/iptv-player-macos/.build/xcode-mac-store/Build/Products/Debug/Antenna.app", home: home)
            == "/Users/test/Developer/iptv-player-macos/.build/xcode-mac-store")
        // Standalone build/Foo.app has no separate derived-data subfolder (sibling archives may live in build/).
        #expect(LocalBuild.buildFolder(for: "/Users/test/Developer/player/build/Tuner.app", home: home) == nil)
        // Archives never return a build folder.
        #expect(LocalBuild.buildFolder(
            for: "/Users/test/Developer/player/build/ios/Antenna.xcarchive/Products/Applications/Tuner.app", home: home) == nil)
    }

    @Test func deletableValidationEnforcesBoundaries() {
        #expect(LocalBuild.isDeletable(path: "/Users/test/Developer/player/build/Tuner.app", kind: .localBuild, home: home))
        #expect(LocalBuild.isDeletable(path: "/Users/test/Developer/player/.build/xcode-mac", kind: .localBuild, home: home))
        #expect(LocalBuild.isDeletable(path: "/Users/test/Library/Developer/Xcode/DerivedData/Foo-abc", kind: .localBuild, home: home))
        #expect(LocalBuild.isDeletable(path: "/Users/test/Developer/player/build/ios/Antenna.xcarchive", kind: .xcodeArchive, home: home))
        // Refused: shared DerivedData root, outside home, dot-dot traversal, installed app, dependencies.
        #expect(!LocalBuild.isDeletable(path: "/Users/test/Library/Developer/Xcode/DerivedData", kind: .localBuild, home: home))
        #expect(!LocalBuild.isDeletable(path: "/Users/test/Developer/player", kind: .localBuild, home: home))
        #expect(!LocalBuild.isDeletable(path: "/Applications/Foo.app", kind: .localBuild, home: home))
        #expect(!LocalBuild.isDeletable(path: "/Users/test/Developer/player/build/../Foo.app", kind: .localBuild, home: home))
        #expect(!LocalBuild.isDeletable(path: "/Users/test/Developer/proj/node_modules/a/b.app", kind: .localBuild, home: home))
    }

    @Test func groupingDeduplicatesSharedBuildFoldersAndProtectsInstalledAppData() {
        let folder = ScannedItem(path: "/Users/test/Developer/utilites-app/build/dd", kind: .localBuild, scope: .user, size: 500)
        let app1 = LocalBuildCopy(
            bundleID: "com.test.ZodTools", name: "ZodTools", kind: .product,
            item: ScannedItem(path: "/Users/test/Developer/utilites-app/build/dd/Build/Products/Debug/ZodTools.app",
                              kind: .localBuild, scope: .user, size: 100),
            buildFolderItem: folder)
        let app2 = LocalBuildCopy(
            bundleID: "com.apple.test.ZodToolsUITests-Runner.xctrunner", name: "ZodToolsUITests-Runner", kind: .product,
            item: ScannedItem(path: "/Users/test/Developer/utilites-app/build/dd/Build/Products/Debug/ZodToolsUITests-Runner.app",
                              kind: .localBuild, scope: .user, size: 50),
            buildFolderItem: folder)
        let archive = LocalBuildCopy(
            bundleID: "com.test.ZodTools", name: "ZodTools", kind: .archive,
            item: ScannedItem(path: "/Users/test/Developer/utilites-app/build/ZodTools.xcarchive",
                              kind: .xcodeArchive, scope: .user, size: 80))

        let dummyData = Leftover(item: ScannedItem(path: "/Users/test/Library/Caches/com.test.ZodTools", kind: .caches, scope: .user, size: 20),
                                 owner: .bundleID("com.test.ZodTools"), confidence: .medium, reason: "test")

        let installedGroups = LocalBuildGrouper.group([app1, app2, archive], isInstalled: { _ in true }, appData: { _ in [dummyData] })
        #expect(installedGroups.count == 1)
        #expect(installedGroups[0].appData.isEmpty) // Real copy installed → app data untouched.

        let uninstalledGroups = LocalBuildGrouper.group([app1, app2, archive], isInstalled: { _ in false }, appData: { _ in [dummyData] })
        #expect(uninstalledGroups[0].appData.count == 1)
        let appOnly = uninstalledGroups[0].asDeletedApp(includeBuildFolders: false)
        #expect(appOnly.leftovers.count == 4) // 2 products + 1 archive + 1 app data
        #expect(appOnly.leftovers.filter { $0.item.kind == .xcodeArchive }.first?.confidence == .medium)
        #expect(appOnly.leftovers.filter { $0.item.kind == .localBuild }.allSatisfy { $0.confidence == .high })

        let folderMode = uninstalledGroups[0].asDeletedApp(includeBuildFolders: true)
        #expect(folderMode.leftovers.count == 3) // 1 deduplicated folder + 1 archive + 1 app data
        #expect(folderMode.leftovers.first { $0.item.kind == .localBuild }?.item.path == folder.path)
    }
}
