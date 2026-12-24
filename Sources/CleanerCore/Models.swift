import Foundation

/// Whether an item lives in the user's home (deletable without admin rights) or system-wide.
public enum Scope: String, Sendable, Hashable, Codable {
    case user
    case system
}

public enum LeftoverKind: String, Sendable, Hashable, CaseIterable, Codable {
    /// The app itself, when uninstalling.
    case application
    /// A locally built `.app` copy (or its build folder) from Xcode / SwiftPM / build scripts.
    case localBuild
    /// An `.xcarchive` bundle (shipped binary + debug symbols). Kept separate and never pre-selected.
    case xcodeArchive
    case applicationSupport
    case caches
    case logs
    case preferences
    case containers
    case groupContainers
    case applicationScripts
    case savedState
    case httpStorages
    case webKit
    case cookies
    case launchAgent
    case launchDaemon
    case privilegedHelper
    case crashReport
    case packageReceipt
    /// Quick Look, preference panes, input methods, audio units and similar bundles.
    case plugIn
    /// Per-user cache and temp folders under /private/var/folders.
    case temporaryFiles

    public var displayName: String {
        switch self {
        case .application: "Application"
        case .localBuild: "Local Builds"
        case .xcodeArchive: "Xcode Archives"
        case .plugIn: "Plug-ins"
        case .temporaryFiles: "Temporary Files"
        case .applicationSupport: "Application Support"
        case .caches: "Caches"
        case .logs: "Logs"
        case .preferences: "Preferences"
        case .containers: "Containers"
        case .groupContainers: "Group Containers"
        case .applicationScripts: "Application Scripts"
        case .savedState: "Saved Application State"
        case .httpStorages: "HTTP Storage"
        case .webKit: "WebKit Data"
        case .cookies: "Cookies"
        case .launchAgent: "Launch Agents"
        case .launchDaemon: "Launch Daemons"
        case .privilegedHelper: "Privileged Helper Tools"
        case .crashReport: "Crash Reports"
        case .packageReceipt: "Installer Receipts"
        }
    }

    /// Folders where apps keep things you made or configured (documents, saves, accounts), not just caches.
    public var mayHoldPersonalData: Bool {
        [.applicationSupport, .containers, .groupContainers].contains(self)
    }

    /// Code that runs in the background, possibly on behalf of a security or VPN product.
    public var isBackgroundService: Bool { isLaunchJob || self == .privilegedHelper }

    /// Launch jobs are unloaded from launchd before removal.
    public var isLaunchJob: Bool { self == .launchAgent || self == .launchDaemon }
}

public enum Confidence: Int, Sendable, Hashable, Comparable, CaseIterable, Codable {
    case low = 0
    case medium = 1
    case high = 2

    public static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rawValue < rhs.rawValue }

    public var displayName: String {
        switch self {
        case .low: "Review"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

/// Evidence gathered about one launchd job plist.
public struct LaunchJobInfo: Sendable, Hashable {
    public var label: String?
    /// `Program`, or `ProgramArguments[0]`.
    public var program: String?
    public var programExists: Bool
    /// `AssociatedBundleIdentifiers`: the app(s) that registered this job, when the plist declares them.
    public var associatedBundleIDs: [String]

    public init(label: String?, program: String?, programExists: Bool, associatedBundleIDs: [String] = []) {
        self.label = label
        self.program = program
        self.programExists = programExists
        self.associatedBundleIDs = associatedBundleIDs
    }
}

/// Evidence gathered about one installer package receipt.
public struct ReceiptInfo: Sendable, Hashable {
    public var packageID: String
    /// Number of the package's installed files that were checked.
    public var filesChecked: Int
    /// How many of the checked files still exist.
    public var filesRemaining: Int
    /// Absolute paths of the top-level `.app` bundles the package installed. Judged instead of sampled files when
    /// present: self-updating apps replace their inner files, so a sample goes stale while the app is still there.
    public var appBundles: [String]
    public var appBundlesRemaining: Int
    /// The package was installed into a temporary staging folder (e.g. Microsoft AutoUpdate's `Clones.noindex`)
    /// and moved afterwards, so its recorded paths say nothing about whether the app is still there.
    public var installedToStagingLocation: Bool
    /// A bundle-ID-named file the package installed (helper tool, launchd plist) now exists in a standard helper or
    /// launchd folder: the software moved rather than disappeared.
    public var componentsFoundElsewhere: Bool

    public init(packageID: String, filesChecked: Int, filesRemaining: Int, appBundles: [String] = [], appBundlesRemaining: Int = 0,
                installedToStagingLocation: Bool = false, componentsFoundElsewhere: Bool = false) {
        self.packageID = packageID
        self.filesChecked = filesChecked
        self.filesRemaining = filesRemaining
        self.appBundles = appBundles
        self.appBundlesRemaining = appBundlesRemaining
        self.installedToStagingLocation = installedToStagingLocation
        self.componentsFoundElsewhere = componentsFoundElsewhere
    }
}

/// Identifies one file-system object at one moment. A replaced or rewritten item no longer matches.
public struct FileIdentity: Sendable, Hashable, Codable {
    public var device: Int32
    public var inode: UInt64
    public var modifiedSeconds: Int

    public init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        modifiedSeconds = info.st_mtimespec.tv_sec
    }
}

/// Raw, disk-derived facts about one entry in a scanned location. Produced by the scanner, judged by `OrphanMatcher`.
public struct ScannedItem: Sendable, Hashable {
    public var path: String
    public var kind: LeftoverKind
    public var scope: Scope
    public var isSymlink: Bool
    /// Allocated size in bytes, when known (computed only for surviving candidates).
    public var size: Int64?
    /// Newest modification date anywhere inside the item, when known.
    public var lastModified: Date?
    /// App name found in metadata inside the item (e.g. a Saved State or Container Info.plist).
    public var displayNameHint: String?
    /// Owner identifier declared by metadata (`MCMMetadataIdentifier` of a container). Wins over the folder name.
    public var declaredOwnerID: String?
    public var launchJob: LaunchJobInfo?
    public var receipt: ReceiptInfo?
    /// Code-signing team of the item itself (helper tools) or of the program its launch job runs.
    public var signingTeamID: String?
    /// The item could not be read completely (privacy prompt, time limit, unreadable folder), so recent use of it
    /// can't be ruled out.
    public var activityUnknown: Bool
    /// Helper tools only: signed with a Developer ID. `false` means it was probably built on this Mac.
    public var hasDeveloperIDSignature: Bool?
    /// What was on disk at scan time; compared again before deleting.
    public var identity: FileIdentity?

    public init(
        path: String,
        kind: LeftoverKind,
        scope: Scope,
        isSymlink: Bool = false,
        size: Int64? = nil,
        lastModified: Date? = nil,
        displayNameHint: String? = nil,
        declaredOwnerID: String? = nil,
        launchJob: LaunchJobInfo? = nil,
        receipt: ReceiptInfo? = nil,
        signingTeamID: String? = nil,
        activityUnknown: Bool = false,
        hasDeveloperIDSignature: Bool? = nil,
        identity: FileIdentity? = nil
    ) {
        self.path = path
        self.kind = kind
        self.scope = scope
        self.isSymlink = isSymlink
        self.size = size
        self.lastModified = lastModified
        self.displayNameHint = displayNameHint
        self.declaredOwnerID = declaredOwnerID
        self.launchJob = launchJob
        self.receipt = receipt
        self.signingTeamID = signingTeamID
        self.activityUnknown = activityUnknown
        self.hasDeveloperIDSignature = hasDeveloperIDSignature
        self.identity = identity
    }

    public var name: String { (path as NSString).lastPathComponent }
}

/// A scanned item judged to be orphaned.
public struct Leftover: Sendable, Hashable, Identifiable {
    public var item: ScannedItem
    public var owner: OwnerKey
    public var confidence: Confidence
    public var reason: String
    /// Signals behind the confidence, strongest first.
    public var evidence: [Evidence]

    public var id: String { item.path }
    public var score: Int { evidence.reduce(0) { $0 + $1.points } }

    public init(item: ScannedItem, owner: OwnerKey, confidence: Confidence, reason: String, evidence: [Evidence] = []) {
        self.item = item
        self.owner = owner
        self.confidence = confidence
        self.reason = reason
        self.evidence = evidence
    }
}

/// All leftovers attributed to one app that is no longer installed.
public struct DeletedApp: Sendable, Hashable, Identifiable {
    /// Stable group key (lowercased root owner key).
    public var id: String
    public var displayName: String
    /// Owner keys merged into this group, for display ("com.spotify.client, Spotify").
    public var ownerKeys: [String]
    public var leftovers: [Leftover]

    public init(id: String, displayName: String, ownerKeys: [String], leftovers: [Leftover]) {
        self.id = id
        self.displayName = displayName
        self.ownerKeys = ownerKeys
        self.leftovers = leftovers
    }

    public var confidence: Confidence { leftovers.map(\.confidence).max() ?? .low }
    public var totalSize: Int64 { leftovers.reduce(0) { $0 + ($1.item.size ?? 0) } }
}
