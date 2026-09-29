import Foundation

/// Decides whether a scanned item is orphaned, and how sure we are. See the spec §6 for the rule table.
public struct OrphanMatcher: Sendable {
    public var index: InstalledAppIndex
    public var safety: SafetyRules
    public var now: Date
    /// Name-based leftovers modified more recently than this are downgraded to `.low`.
    public var recentActivityWindow: TimeInterval

    public static let defaultRecentActivityWindow: TimeInterval = 7 * 24 * 60 * 60
    /// Receipts listing fewer files than this are too thin to be High confidence.
    static let minimumReceiptSample = 3

    public init(index: InstalledAppIndex, safety: SafetyRules = SafetyRules(), now: Date = Date(),
                recentActivityWindow: TimeInterval = OrphanMatcher.defaultRecentActivityWindow) {
        self.index = index
        self.safety = safety
        self.now = now
        self.recentActivityWindow = recentActivityWindow
    }

    public func evaluate(_ item: ScannedItem) -> Leftover? {
        guard let owner = CandidateExtractor.ownerKey(for: item) else { return nil }
        guard !safety.isExcluded(item, owner: owner) else { return nil }

        // Launch jobs and receipts carry direct evidence; judge them on it.
        if let job = item.launchJob, job.associatedBundleIDs.contains(where: { index.isInstalled(bundleID: $0) }) {
            return nil
        }
        if item.kind.isLaunchJob, let job = item.launchJob, let program = job.program {
            // A program on an external volume or in a privacy-protected folder can merely look missing.
            if !job.programExists, !Self.isUnreliableLocation(program) {
                let reason = "Launch job runs \(program), which no longer exists"
                if ownerVerdict(owner) == nil || isOwnerVendorInstalled(owner) {
                    return Leftover(item: item, owner: owner, confidence: .medium, reason: reason + ", but its vendor still has apps installed")
                }
                return Leftover(item: item, owner: owner, confidence: .high, reason: reason)
            }
            if !job.programExists {
                // Can't tell whether the program is gone: let the owner rules decide.
                guard var (confidence, reason) = ownerVerdict(owner) else { return nil }
                confidence = min(confidence, .medium)
                reason += " (its program is on a drive or folder that couldn't be checked)"
                return Leftover(item: item, owner: owner, confidence: confidence, reason: reason)
            }
            // A live program elsewhere (Homebrew service, CLI) means the job is in use. Helper tools are the
            // exception: they outlive their app, so fall through to owner matching.
            if !program.hasPrefix("/Library/PrivilegedHelperTools/") { return nil }
        }

        if item.kind == .packageReceipt {
            guard let receipt = item.receipt, receipt.filesChecked > 0, receipt.filesRemaining == 0,
                  !index.isInstalled(bundleID: receipt.packageID) else { return nil }
            let reason = "None of the \(receipt.filesChecked) checked files this package installed remain"
            // Script-only packages install a file or two that are removed by design; a live vendor may still own them.
            if receipt.filesChecked < Self.minimumReceiptSample {
                return Leftover(item: item, owner: owner, confidence: .medium, reason: reason + " (small package)")
            }
            if index.hasInstalledApps(fromVendorOf: receipt.packageID), let vendor = InstalledAppIndex.vendor(of: receipt.packageID) {
                return Leftover(item: item, owner: owner, confidence: .medium, reason: reason + ", but other \(vendor) apps are installed")
            }
            return Leftover(item: item, owner: owner, confidence: .high, reason: reason)
        }

        guard var (confidence, reason) = ownerVerdict(owner) else { return nil }

        if let modified = item.lastModified, now.timeIntervalSince(modified) < recentActivityWindow {
            confidence = .low
            reason += ", but it was modified \(Self.relativeDays(from: modified, to: now)), so something may still use it"
        }
        return Leftover(item: item, owner: owner, confidence: confidence, reason: reason)
    }

    /// Name-based verdict, or `nil` when the owner is installed.
    func ownerVerdict(_ owner: OwnerKey) -> (Confidence, String)? {
        switch owner {
        case .bundleID(let id):
            if index.isInstalled(bundleID: id) { return nil }
            if index.hasInstalledApps(fromVendorOf: id), let vendor = InstalledAppIndex.vendor(of: id) {
                return (.medium, "No installed app has the ID \(id), but other \(vendor) apps are installed")
            }
            return (.high, "No installed app has the ID \(id)")

        case .teamGroup(let team, let rest):
            if index.hasTeam(team) { return nil }
            let restID = rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest
            if CandidateExtractor.isReverseDNS(restID), index.isInstalled(bundleID: restID) { return nil }
            if index.matchesName(restID) { return nil }
            return (.medium, "No installed app is signed by team \(team)")

        case .name(let name):
            if index.matchesName(name) { return nil }
            return (.medium, "No installed app or tool is named “\(name)”")
        }
    }

    /// Paths where "file not found" may mean "not mounted" or "not permitted" rather than "deleted".
    static func isUnreliableLocation(_ path: String) -> Bool {
        if path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") { return true }
        let protectedFolders = ["/Documents/", "/Desktop/", "/Downloads/", "/Library/Mobile Documents/", "/Library/CloudStorage/"]
        return path.hasPrefix("/Users/") && protectedFolders.contains { path.contains($0) }
    }

    private func isOwnerVendorInstalled(_ owner: OwnerKey) -> Bool {
        switch owner {
        case .bundleID(let id): index.hasInstalledApps(fromVendorOf: id)
        case .teamGroup(let team, _): index.hasTeam(team)
        case .name: false
        }
    }

    static func relativeDays(from date: Date, to now: Date) -> String {
        let days = Int(now.timeIntervalSince(date) / 86_400)
        switch days {
        case ..<1: return "today"
        case 1: return "yesterday"
        default: return "\(days) days ago"
        }
    }
}
