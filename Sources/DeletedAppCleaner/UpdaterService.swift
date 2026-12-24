import AppKit
import Observation
import Sparkle

/// Sparkle auto-updates from the appcast published with each GitHub Release.
/// Only builds that carry an update-signing public key (`SUPublicEDKey` in Info.plist, injected by `scripts/release.sh`)
/// turn it on: a local build without one can't verify an update, so it never checks.
@MainActor
@Observable
final class UpdaterService: NSObject {
    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    override init() {
        super.init()
        let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        if !publicKey.isEmpty {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        automaticallyChecks = controller?.updater.automaticallyChecksForUpdates ?? false
    }

    var isEnabled: Bool { controller != nil }

    var automaticallyChecks = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != automaticallyChecks else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecks
        }
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    func checkForUpdates() {
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }
}
