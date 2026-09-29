import Testing
@testable import CleanerCore

struct InstalledAppIndexTests {
    let index = InstalledAppIndex(
        apps: [
            InstalledApp(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code", executableName: "Electron",
                         teamID: "UBF8T346G9", path: "/Applications/Visual Studio Code.app"),
            InstalledApp(bundleID: "com.google.Chrome", name: "Google Chrome", path: "/Applications/Google Chrome.app"),
        ],
        extraBundleIDs: ["com.docker.vmnetd"],
        extraNames: ["gh"]
    )

    @Test func exactAncestorAndDescendantAreInstalled() {
        #expect(index.isInstalled(bundleID: "com.microsoft.vscode"))           // case-insensitive
        #expect(index.isInstalled(bundleID: "com.microsoft.VSCode.ShipIt"))     // under installed
        #expect(index.isInstalled(bundleID: "com.google"))                      // ancestor
        #expect(index.isInstalled(bundleID: "com.docker.vmnetd"))               // extra
        #expect(!index.isInstalled(bundleID: "com.spotify.client"))
        #expect(!index.isInstalled(bundleID: "com.google.Drive"))
    }

    @Test func vendorsAndTeams() {
        #expect(index.hasInstalledApps(fromVendorOf: "com.google.Drive"))
        #expect(!index.hasInstalledApps(fromVendorOf: "com.spotify.client"))
        #expect(index.hasTeam("ubf8t346g9"))
    }

    @Test func nameMatching() {
        #expect(index.matchesName("Code"))              // word of an installed app name
        #expect(index.matchesName("Code - Insiders") == false)  // "insiders" unknown
        #expect(index.matchesName("Google"))
        #expect(index.matchesName("Google Chrome"))
        #expect(!index.matchesName("Google Chrome Canary"))
        #expect(index.matchesName("vscode"))            // bundle ID component
        #expect(!index.matchesName("Spotify"))
        #expect(index.matchesName("ab"))                // too short to judge → treated as installed
    }
}
