import Foundation

/// Decides whether a scanned item is a leftover by adding up evidence for and against it.
///
/// Proof of ownership by something installed (a signature, an entitlement, a Homebrew cask, an installed bundle ID)
/// ends the evaluation: the item is not shown. Otherwise each signal scores points (see `Evidence.Kind.points`) and
/// the total sets the confidence. Absence alone ("nothing installed is named this") is weak (+1) and only reaches
/// the default view when something else corroborates it.
public struct OrphanMatcher: Sendable {
    public var index: InstalledAppIndex
    public var safety: SafetyRules
    public var sources: EvidenceSources
    public var now: Date
    /// Name-based leftovers modified more recently than this count against being a leftover.
    public var recentActivityWindow: TimeInterval
    /// Subset of `sources.casks` tied to apps in `sources.deletionLog`, avoiding full-index scans per candidate.
    private let deletedCasks: CaskIndex

    public static let defaultRecentActivityWindow: TimeInterval = 30 * 24 * 60 * 60
    /// Receipts listing fewer files than this are too thin to count fully.
    static let minimumReceiptSample = 3

    public init(index: InstalledAppIndex, safety: SafetyRules = SafetyRules(), sources: EvidenceSources = EvidenceSources(),
                now: Date = Date(), recentActivityWindow: TimeInterval = OrphanMatcher.defaultRecentActivityWindow) {
        self.index = index
        self.safety = safety
        self.sources = sources
        self.now = now
        self.recentActivityWindow = recentActivityWindow
        self.deletedCasks = sources.casks.filtered(forDeleted: sources.deletionLog.records)
    }

    public func evaluate(_ item: ScannedItem) -> Leftover? {
        guard let owner = CandidateExtractor.ownerKey(for: item) else { return nil }
        guard !safety.isExcluded(item, owner: owner), !isProvablyOwned(item) else { return nil }

        // Casks that don't say which app they install can't be checked against what's installed: ignore them.
        let casks = sources.casks.casks(for: item).filter(\.hasIdentity)
        if casks.contains(where: { CaskIndex.isInstalled($0, index: index) }) { return nil }
        // Listed by several products of a vendor that still has something installed: the family shares it.
        let vendorIsInstalled = OwnerLookup.identifier(of: owner).map(index.hasInstalledApps(fromVendorOf:)) ?? false
        if vendorIsInstalled, Set(casks.flatMap(\.apps)).count > 1 { return nil }

        var evidence: [Evidence] = []
        var item = item

        // Direct evidence from launch jobs and receipts.
        if item.kind.isLaunchJob, let job = item.launchJob, let program = job.program {
            if job.programExists {
                // A live program elsewhere (Homebrew service, CLI) means the job is in use. Helper tools are the
                // exception: they outlive their app, so their owner decides.
                if !program.hasPrefix("/Library/PrivilegedHelperTools/") { return nil }
            } else if Self.isUnreliableLocation(program) {
                evidence.append(Evidence(.unverifiableProgram, "Runs \(program), on a drive or folder that couldn't be checked"))
            } else {
                evidence.append(Evidence(.launchProgramMissing, "Runs \(program), which no longer exists"))
            }
        }
        if item.kind == .packageReceipt {
            guard let receiptEvidence = receiptEvidence(item.receipt) else { return nil }
            evidence.append(receiptEvidence)
        }

        // Who owns it, and is that owner installed?
        guard let ownerEvidence = ownerEvidence(owner, hasDirectEvidence: !evidence.isEmpty) else { return nil }
        evidence += ownerEvidence

        // Positive evidence the owner existed.
        var hint: String?
        let deleted = deletedApp(owning: item, owner: owner)
        if let deleted {
            evidence.append(Evidence(.confirmedDeleted, "\(deleted.name) was installed at \(deleted.path) and was gone by \(Self.dayString(deleted.noticedOn))"))
            hint = deleted.name
        }
        let history = item.receipt.flatMap { sources.installHistory.record(forPackageID: $0.packageID) }
            ?? sources.installHistory.record(for: owner)
        if let history, !history.identifiers.contains(where: { index.isInstalled(bundleID: $0) }) {
            evidence.append(Evidence(.previouslyInstalled, "\(history.displayName) was installed \(history.sourceDescription) on \(Self.dayString(history.date))"))
            hint = hint ?? history.displayName
        }
        if let cask = casks.first {
            evidence.append(Evidence(.caskLeftover, "Homebrew lists this as a leftover of \(cask.name)"))
            hint = hint ?? cask.name
        }

        // Plug-ins are often installed on their own, so "no such app" says nothing about them.
        if item.kind == .plugIn, deleted == nil, history == nil, casks.isEmpty { return nil }

        // Recent activity argues against, unless we watched the app go (then recent data is expected).
        if deleted == nil, !item.kind.isLaunchJob, item.kind != .packageReceipt,
           let modified = item.lastModified, now.timeIntervalSince(modified) < recentActivityWindow {
            evidence.append(Evidence(.recentlyModified, "Modified \(Self.relativeDays(from: modified, to: now)); something may still use it"))
        }

        // Couldn't read all of it: we don't know that it's idle, so don't pre-check it.
        if item.activityUnknown, deleted == nil {
            evidence.append(Evidence(.activityUnknown, "Couldn't be read completely, so recent use can't be ruled out"))
        }
        if safety.isSensitive(item, owner: owner) {
            evidence.append(Evidence(.sensitiveData, "May hold passwords or keys; make sure you have them elsewhere"))
        }

        let score = evidence.reduce(0) { $0 + $1.points }
        guard var confidence = Evidence.confidence(forScore: score) else { return nil }
        if evidence.contains(where: \.kind.capsConfidence) { confidence = min(confidence, .medium) }
        // Warnings first, then strongest signals.
        evidence.sort { ($0.kind.capsConfidence ? 99 : abs($0.points)) > ($1.kind.capsConfidence ? 99 : abs($1.points)) }
        if item.displayNameHint == nil { item.displayNameHint = hint }
        return Leftover(item: item, owner: owner, confidence: confidence,
                        reason: evidence.map(\.summary).joined(separator: " · "), evidence: evidence)
    }

    /// The vanished app `item` belonged to, if a scan saw it go.
    func deletedApp(owning item: ScannedItem, owner: OwnerKey) -> DeletedAppRecord? {
        guard !sources.deletionLog.records.isEmpty else { return nil }
        if let record = sources.deletionLog.record(for: item, owner: owner) { return record }
        // Homebrew knows which app an oddly named file belongs to ("ZoomChat.plist").
        return deletedCasks.casks(for: item).lazy.flatMap(\.bundleIDs)
            .compactMap { sources.deletionLog.record(for: .bundleID($0)) }.first
    }

    /// Ownership proofs that override any amount of evidence.
    func isProvablyOwned(_ item: ScannedItem) -> Bool {
        // A helper without a Developer ID was built on this Mac; it has no app that could have been deleted.
        if item.hasDeveloperIDSignature == false { return true }
        if let job = item.launchJob, job.associatedBundleIDs.contains(where: { index.isInstalled(bundleID: $0) }) { return true }
        // Same signing team as an installed app: helpers and launch-job programs can't fake this.
        if let team = item.signingTeamID, index.hasTeam(team) { return true }
        // Containers an installed app declares in its entitlements.
        if [.groupContainers, .applicationScripts, .containers].contains(item.kind) {
            if index.isClaimedContainer(item.name) { return true }
            if let declared = item.declaredOwnerID, index.isClaimedContainer(declared) || index.isInstalled(bundleID: declared) { return true }
        }
        return false
    }

    func receiptEvidence(_ receipt: ReceiptInfo?) -> Evidence? {
        guard let receipt, !receipt.installedToStagingLocation, !receipt.componentsFoundElsewhere,
              !index.isInstalled(bundleID: receipt.packageID) else { return nil }
        if !receipt.appBundles.isEmpty {
            // Gone from where the package put it, but maybe moved: an installed app of the same name counts.
            let names = receipt.appBundles.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            guard receipt.appBundlesRemaining == 0, !names.contains(where: index.hasInstalledApp(named:)) else { return nil }
            let apps = receipt.appBundles.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            return Evidence(.receiptAppGone, "Installed \(apps), which is gone")
        }
        guard receipt.filesChecked > 0, receipt.filesRemaining == 0 else { return nil }
        if receipt.filesChecked < Self.minimumReceiptSample {
            return Evidence(.smallReceiptFilesGone, "None of the \(receipt.filesChecked) files this small package installed remain")
        }
        return Evidence(.receiptFilesGone, "None of the \(receipt.filesChecked) checked files this package installed remain")
    }

    /// Evidence about the owner, or `nil` when the owner is installed (and nothing more direct says otherwise).
    func ownerEvidence(_ owner: OwnerKey, hasDirectEvidence: Bool) -> [Evidence]? {
        switch owner {
        case .bundleID(let id):
            let vendor = InstalledAppIndex.vendor(of: id) ?? id
            if index.isInstalled(bundleID: id) {
                // A broken launch job of an installed app is still worth a look, nothing more.
                return hasDirectEvidence ? [Evidence(.vendorInstalled, "\(id) itself is installed")] : nil
            }
            var evidence = [Evidence(.ownerNotInstalled, "No installed app has the ID \(id)")]
            if index.hasInstalledApps(fromVendorOf: id) {
                evidence.append(Evidence(.vendorInstalled, "Other \(vendor) apps are installed and may share it"))
            }
            return evidence

        case .teamGroup(let team, let rest):
            let restID = rest.hasPrefix("group.") ? String(rest.dropFirst("group.".count)) : rest
            if index.hasTeam(team) { return nil }
            if CandidateExtractor.isReverseDNS(restID), index.isInstalled(bundleID: restID) { return nil }
            if index.matchesName(restID) { return nil }
            return [Evidence(.unknownTeam, "No installed app is signed by team \(team)")]

        case .name(let name):
            if index.matchesName(name) { return nil }
            if let app = index.installedApp(prefixing: name) {
                return [Evidence(.nameUnmatched, "No installed app or tool is named “\(name)”"),
                        Evidence(.namePrefixOfInstalledApp, "Its name starts with the installed app \(app)")]
            }
            return [Evidence(.nameUnmatched, "No installed app or tool is named “\(name)”")]
        }
    }

    /// Paths where "file not found" may mean "not mounted" or "not permitted" rather than "deleted".
    public static func isUnreliableLocation(_ path: String) -> Bool {
        if path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") { return true }
        let protectedFolders = ["/Documents/", "/Desktop/", "/Downloads/", "/Library/Mobile Documents/", "/Library/CloudStorage/"]
        return path.hasPrefix("/Users/") && protectedFolders.contains { path.contains($0) }
    }

    static func relativeDays(from date: Date, to now: Date) -> String {
        let days = Int(now.timeIntervalSince(date) / 86_400)
        switch days {
        case ..<1: return "today"
        case 1: return "yesterday"
        default: return "\(days) days ago"
        }
    }

    static func dayString(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.abbreviated).day())
    }
}
