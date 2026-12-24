import Testing
@testable import CleanerCore

struct LocalBuildTests {
    func kind(_ path: String) -> LocalBuild? { LocalBuild.classify(path: "/Users/test/" + path, home: "/Users/test") }

    @Test func buildProducts() {
        #expect(kind("Developer/player/build/Tuner.app") == .product)
        #expect(kind("Developer/player/.build/xcode-ios-sim/Build/Products/Debug-iphonesimulator/Tuner.app") == .product)
        #expect(kind("Library/Developer/Xcode/DerivedData/Foo-abc/Build/Products/Debug/Foo.app") == .product)
    }

    @Test func archivesAreKeptApart() {
        #expect(kind("Developer/player/build/ios/Antenna.xcarchive/Products/Applications/Tuner.app") == .archive)
        #expect(kind("Library/Developer/Xcode/Archives/2026-12-01/Foo.xcarchive/Products/Applications/Foo.app") == .archive)
    }

    @Test func everythingElseIsNotABuild() {
        #expect(kind("Applications/DeletedAppCleaner.app") == nil)
        #expect(kind("Developer/gateway/node_modules/node-notifier/vendor/terminal-notifier.app") == nil)
        #expect(kind("Developer/soonbar/.build/out/Products/Debug/Sparkle.framework/Versions/B/Updater.app") == nil)
        #expect(kind("Developer/soonbar/.build/sparkle-tools/2.10.0/Sparkle Test App.app") == nil)
        #expect(kind("Library/Application Support/firefoxpwa/runtime/Firefox.app") == nil)
        #expect(LocalBuild.classify(path: "/Applications/Foo.app", home: "/Users/test") == nil)
    }
}
