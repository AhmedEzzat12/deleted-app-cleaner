import Testing
@testable import CleanerCore

struct CandidateExtractorTests {
    @Test func preferencePlistBecomesBundleID() {
        #expect(CandidateExtractor.ownerKey(forName: "com.spotify.client.plist", kind: .preferences) == .bundleID("com.spotify.client"))
    }

    @Test func byHostPreferenceDropsHardwareUUID() {
        let name = "com.foo.Bar.8E1C5A6B-1234-4F00-9ABC-0123456789AB.plist"
        #expect(CandidateExtractor.ownerKey(forName: name, kind: .preferences) == .bundleID("com.foo.Bar"))
        #expect(CandidateExtractor.ownerKey(forName: "com.foo.Bar.001b639f2a11.plist", kind: .preferences) == .bundleID("com.foo.Bar"))
    }

    @Test func savedStateAndCookiesStripSuffixes() {
        #expect(CandidateExtractor.ownerKey(forName: "com.foo.Bar.savedState", kind: .savedState) == .bundleID("com.foo.Bar"))
        #expect(CandidateExtractor.ownerKey(forName: "com.foo.Bar.binarycookies", kind: .cookies) == .bundleID("com.foo.Bar"))
    }

    @Test func plainNamesStayNames() {
        #expect(CandidateExtractor.ownerKey(forName: "Spotify", kind: .applicationSupport) == .name("Spotify"))
        #expect(CandidateExtractor.ownerKey(forName: "Code - Insiders", kind: .applicationSupport) == .name("Code - Insiders"))
    }

    @Test func hiddenAndTooShortNamesAreIgnored() {
        #expect(CandidateExtractor.ownerKey(forName: ".DS_Store", kind: .caches) == nil)
        #expect(CandidateExtractor.ownerKey(forName: "ab", kind: .caches) == nil)
    }

    @Test func groupContainers() {
        #expect(CandidateExtractor.ownerKey(forName: "group.net.whatsapp.WhatsApp.shared", kind: .groupContainers)
            == .bundleID("net.whatsapp.WhatsApp.shared"))
        #expect(CandidateExtractor.ownerKey(forName: "UBF8T346G9.Office", kind: .groupContainers)
            == .teamGroup(teamID: "UBF8T346G9", rest: "Office"))
    }

    @Test func crashReportsUseAppNamePrefix() {
        #expect(CandidateExtractor.ownerKey(forName: "Google Chrome Helper-2024-05-01-101010.ips", kind: .crashReport)
            == .name("Google Chrome Helper"))
        #expect(CandidateExtractor.ownerKey(forName: "com.foo.agent_2024-05-01-101010_Mac.crash", kind: .crashReport)
            == .bundleID("com.foo.agent"))
        #expect(CandidateExtractor.ownerKey(forName: "random.ips", kind: .crashReport) == nil)
    }

    @Test func reverseDNSDetection() {
        #expect(CandidateExtractor.isReverseDNS("com.foo.bar"))
        #expect(CandidateExtractor.isReverseDNS("com.foo"))
        #expect(!CandidateExtractor.isReverseDNS("foo.bar"))  // not a TLD
        #expect(!CandidateExtractor.isReverseDNS("1.2.3"))
        #expect(!CandidateExtractor.isReverseDNS("My App.v2.x"))
    }

    @Test func receiptsUsePackageID() {
        let item = ScannedItem(path: "/private/var/db/receipts/com.foo.pkg.Bar.plist", kind: .packageReceipt, scope: .system,
                               receipt: ReceiptInfo(packageID: "com.foo.pkg.Bar", filesChecked: 3, filesRemaining: 0))
        #expect(CandidateExtractor.ownerKey(for: item) == .bundleID("com.foo.pkg.Bar"))
    }
}

extension CandidateExtractorTests {
    @Test func numericNamesAreIgnored() {
        #expect(CandidateExtractor.ownerKey(forName: "10237525771", kind: .caches) == nil)
    }
}

extension CandidateExtractorTests {
    @Test func teamIDGluedToBundleID() {
        // Adobe writes "JQ525L2MZDcom.adobe.JQ525.flags": team ID with no separating dot.
        #expect(CandidateExtractor.ownerKey(forName: "JQ525L2MZDcom.adobe.JQ525.flags", kind: .groupContainers)
            == .teamGroup(teamID: "JQ525L2MZD", rest: "com.adobe.JQ525.flags"))
    }
}
