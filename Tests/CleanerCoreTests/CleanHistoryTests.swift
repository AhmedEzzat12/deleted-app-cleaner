import Foundation
import Testing
@testable import CleanerCore

struct CleanHistoryTests {
    func item(_ original: String, trash: String?) -> CleanedItem {
        CleanedItem(originalPath: original, trashPath: trash, size: 5, appName: "App", kind: .caches, usedAdmin: false)
    }

    @Test func onlyTrashToScannedLocationsMayBeRestored() {
        let home = "/Users/test", original = "/Users/test/Library/Caches/com.a.b"
        #expect(item(original, trash: "/Users/test/.Trash/com.a.b").isRestorable(home: home))
        #expect(!item(original, trash: nil).isRestorable(home: home))
        #expect(!item(original, trash: "/Users/test/.Trash/x/com.a.b").isRestorable(home: home))
        #expect(!item(original, trash: "/Users/test/.Trash/../evil").isRestorable(home: home))
        #expect(!item(original, trash: "/tmp/evil").isRestorable(home: home))
        #expect(!item("/etc/sudoers.d/evil", trash: "/Users/test/.Trash/evil").isRestorable(home: home))

        let app = CleanedItem(originalPath: "/Users/test/Applications/Foo.app", trashPath: "/Users/test/.Trash/Foo.app",
                              size: 10, appName: "Foo", kind: .application, usedAdmin: false)
        #expect(app.isRestorable(home: home))

        let build = CleanedItem(originalPath: "/Users/test/Developer/proj/build/Foo.app", trashPath: "/Users/test/.Trash/Foo.app",
                                size: 10, appName: "Foo", kind: .localBuild, usedAdmin: false)
        #expect(build.isRestorable(home: home))

        let archive = CleanedItem(originalPath: "/Users/test/Developer/proj/build/Foo.xcarchive", trashPath: "/Users/test/.Trash/Foo.xcarchive",
                                  size: 10, appName: "Foo", kind: .xcodeArchive, usedAdmin: false)
        #expect(archive.isRestorable(home: home))

        let badBuild = CleanedItem(originalPath: "/Users/test/Developer/proj", trashPath: "/Users/test/.Trash/proj",
                                   size: 10, appName: "Foo", kind: .localBuild, usedAdmin: false)
        #expect(!badBuild.isRestorable(home: home))
    }

    @Test func historyIsNewestFirstAndForgetsRestoredItems() {
        var history = CleanHistory()
        let old = CleanRecord(date: Date(timeIntervalSince1970: 1), items: [item("/a", trash: nil)])
        let new = CleanRecord(date: Date(timeIntervalSince1970: 2), items: [item("/b", trash: nil), item("/c", trash: nil)])
        history.add(old); history.add(new); history.add(CleanRecord(date: .now, items: []))
        #expect(history.records.map(\.id) == [new.id, old.id])
        history.markRestored(["/b"], in: new.id)
        #expect(history.records[0].items.map(\.originalPath) == ["/c"])
        history.markRestored(["/c"], in: new.id)
        #expect(history.records.map(\.id) == [old.id])
    }
}
