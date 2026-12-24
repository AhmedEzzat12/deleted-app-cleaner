import Foundation

/// One signal for or against an item being a leftover. Scores add up; see `Evidence.confidence(forScore:)`.
public struct Evidence: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// A previous scan saw the owning app installed; it is gone now.
        case confirmedDeleted
        /// A launch job runs a program that no longer exists.
        case launchProgramMissing
        /// An installer receipt whose `.app` bundles are all gone.
        case receiptAppGone
        /// An installer receipt (without an app bundle) whose sampled files are all gone.
        case receiptFilesGone
        /// Same, for a package of only one or two files (often removed by design).
        case smallReceiptFilesGone
        /// Homebrew's cask data lists this path as a leftover of an app that is not installed.
        case caskLeftover
        /// `/Library/Receipts/InstallHistory.plist` shows the owner was installed at some point.
        case previouslyInstalled
        /// A reverse-DNS owner that no installed app matches.
        case ownerNotInstalled
        /// A group container from a signing team with no installed app.
        case unknownTeam
        /// A plain folder name that matches nothing installed.
        case nameUnmatched
        /// Another app from the owner's vendor is installed: the data may be shared.
        case vendorInstalled
        /// Modified recently: something may still use it.
        case recentlyModified
        /// The name starts with an installed app's name ("ZoomChat" vs "Zoom…").
        case namePrefixOfInstalledApp
        /// A launch job's program is on a drive or folder that could not be checked.
        case unverifiableProgram
        /// The item could not be read completely, so recent use can't be ruled out.
        case activityUnknown
        /// Belongs to a password manager, authenticator or wallet.
        case sensitiveData

        /// Signals that keep an item from being pre-checked, however strong the rest is.
        public var capsConfidence: Bool { self == .activityUnknown || self == .sensitiveData }

        public var points: Int {
            switch self {
            case .confirmedDeleted: 4
            case .launchProgramMissing, .receiptAppGone, .caskLeftover: 3
            case .receiptFilesGone, .previouslyInstalled, .ownerNotInstalled: 2
            case .unknownTeam, .nameUnmatched, .smallReceiptFilesGone: 1
            case .unverifiableProgram, .activityUnknown, .sensitiveData: 0
            case .vendorInstalled, .namePrefixOfInstalledApp: -2
            case .recentlyModified: -3
            }
        }
    }

    public var kind: Kind
    public var detail: String

    public init(_ kind: Kind, _ detail: String) {
        self.kind = kind
        self.detail = detail
    }

    public var points: Int { kind.points }

    /// "+3 Homebrew lists this as a leftover of Postman"
    public var summary: String {
        let sign = points > 0 ? "+\(points)" : points < 0 ? "−\(-points)" : "!"
        return "\(sign) \(detail)"
    }

    /// High ≥ 4, Medium 2–3, Review (`.low`) 1; nothing at 0 or below.
    public static func confidence(forScore score: Int) -> Confidence? {
        switch score {
        case 4...: .high
        case 2...3: .medium
        case 1: .low
        default: nil
        }
    }
}
