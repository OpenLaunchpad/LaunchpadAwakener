import Darwin
import Foundation
import LaunchpadAwakenerSpringboardCore
import OSToolbox

/// The standalone springboard's badges: the labels running applications set on their Dock tiles, read from
/// LaunchServices as the injected springboard reads them (``RunningApplicationStatusLabels``), and Notification
/// Center's counts, read from usernoted's own database (``NotificationCenterBadgeDatabase``).
///
/// The injected springboard copies Notification Center's counts as usernoted sends them to the Dock; usernoted
/// sends them to nothing but the Dock (it checks that the peer is signed as `com.apple.dock`), so this reads the
/// database usernoted keeps them in instead.
@MainActor
final class StandaloneBadgeSource: SpringboardBadgeSource {
    static let shared = StandaloneBadgeSource()

    private let applicationLabels: any SpringboardBadgeSource
    private let notificationCenterBadges: any SpringboardBadgeSource

    init(
        applicationLabels: any SpringboardBadgeSource = RunningApplicationStatusLabels(),
        notificationCenterBadges: any SpringboardBadgeSource = NotificationCenterBadgeDatabase()
    ) {
        self.applicationLabels = applicationLabels
        self.notificationCenterBadges = notificationCenterBadges
    }

    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        stop()
        applicationLabels.start(update: update)
        notificationCenterBadges.start(update: update)
    }

    func stop() {
        applicationLabels.stop()
        notificationCenterBadges.stop()
    }
}

/// Notification Center's badge counts, read from usernoted's database
/// (`~/Library/Group Containers/group.com.apple.usernoted/db2/db`, table `app(app_id, identifier, badge)`), and
/// the applications whose badges the user turned off, read from usernoted's settings
/// (``NotificationCenterBadgeSettings``).
///
/// The database holds every application's count, in the Dock or not, running or not, under its lowercased bundle
/// identifier. An application without entitlements or Full Disk Access reads it without a consent prompt on 26.6.2
/// and 27.2.1.
///
/// **Only read, and never in the way.** usernoted keeps the database in write-ahead-log mode. It is opened with
/// `SQLITE_OPEN_READONLY` — never `immutable` or `nolock`, which would skip the log and read stale or torn pages —
/// for one `SELECT` and closed again, so nothing is held between reads. A reader in this mode never blocks
/// usernoted's writes; it only keeps a checkpoint from overwriting the pages it reads for the milliseconds the
/// query takes. A read-only connection does not checkpoint or delete the log when it closes, and never creates the
/// database: where the file is missing, this reports nothing.
///
/// usernoted writes every change to `db-wal` first, so this watches that file — and the directory, for the log
/// coming and going — and reads again shortly after each change, the settings with it. The settings are also read
/// on every ``start(update:)``, which the springboard calls each time it shows.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "NotificationCenterBadgeDatabase")
@MainActor
final class NotificationCenterBadgeDatabase: SpringboardBadgeSource {
    static let defaultDatabaseURL = URL.homeDirectory
        .appending(path: "Library/Group Containers/group.com.apple.usernoted/db2/db", directoryHint: .notDirectory)

    /// How long to wait after a change before reading, so that a burst of writes is read once.
    static let defaultCoalescingDelay: Duration = .milliseconds(250)

    /// What one read found.
    private struct Snapshot: Sendable {
        /// Applications with a count of 1 or more, by lowercased bundle identifier.
        var labels: [String: String]
        var disabledBundleIdentifiers: Set<String>
    }

    let databaseURL: URL
    let settingsURL: URL
    let coalescingDelay: Duration

    private var update: (@MainActor (BadgeLabelUpdate) -> Void)?
    private var reportedSnapshot: Snapshot?
    private var firstReadTask: Task<Void, Never>?
    private var rereadTask: Task<Void, Never>?
    private var needsAnotherReread = false
    private var directoryWatcher: FileSystemWatcher?
    private var writeAheadLogWatcher: FileSystemWatcher?

    init(
        databaseURL: URL = defaultDatabaseURL,
        settingsURL: URL = NotificationCenterBadgeSettings.defaultURL,
        coalescingDelay: Duration = defaultCoalescingDelay
    ) {
        self.databaseURL = databaseURL
        self.settingsURL = settingsURL
        self.coalescingDelay = coalescingDelay
    }

    private var writeAheadLogPath: String {
        databaseURL.path + "-wal"
    }

    /// Reports the turned-off set and every count at once, then each change, until ``stop()``. Reports nothing
    /// when the database cannot be read.
    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        stop()
        self.update = update
        let databaseURL = databaseURL
        let settingsURL = settingsURL
        firstReadTask = Task { [weak self] in
            let snapshot = await Self.readSnapshotOffTheMainActor(databaseURL: databaseURL, settingsURL: settingsURL)
            // `stop()` runs on the main actor too, so nothing is reported once it returned.
            guard let self, !Task.isCancelled else { return }
            firstReadTask = nil
            guard let snapshot else {
                #log(.default, "Notification Center's badge database cannot be read at \(databaseURL.path, privacy: .public); showing no Notification Center badges")
                return
            }
            #log(.info, "Notification Center badges: \(snapshot.labels.count, privacy: .public) application(s) with a count, badges turned off for \(snapshot.disabledBundleIdentifiers.count, privacy: .public)")
            reportedSnapshot = snapshot
            update(BadgeLabelUpdate(changes: [
                .disabledBundleIdentifiers(snapshot.disabledBundleIdentifiers),
                .replaceAll(source: .notificationCenter, labels: snapshot.labels),
            ]))
            directoryWatcher = FileSystemWatcher(path: databaseURL.deletingLastPathComponent().path, events: .write) { [weak self] in
                self?.scheduleReread()
            }
            watchWriteAheadLog()
        }
    }

    func stop() {
        firstReadTask?.cancel()
        firstReadTask = nil
        rereadTask?.cancel()
        rereadTask = nil
        needsAnotherReread = false
        directoryWatcher = nil
        writeAheadLogWatcher = nil
        reportedSnapshot = nil
        update = nil
    }

    /// Every application's count of 1 or more, by lowercased bundle identifier. Throws when the database cannot be
    /// opened or read; never creates it. Blocks while SQLite reads.
    nonisolated static func readLabels(at databaseURL: URL) throws -> [String: String] {
        let database = try SQLiteDatabase(path: databaseURL.path, mode: .readOnly)
        var labels: [String: String] = [:]
        for row in try database.rows("SELECT identifier, badge FROM app WHERE badge > 0") {
            guard row.count == 2, let identifier = row[0].textValue, let badge = row[1].integerValue, badge > 0 else {
                continue
            }
            labels[identifier.lowercased()] = String(badge)
        }
        return labels
    }

    // MARK: - Reading again

    /// Watches `db-wal` itself, starting over whenever the file there is no longer the one watched: usernoted
    /// deletes the log when it closes the database and creates a new one when it opens it again.
    private func watchWriteAheadLog() {
        let currentIdentity = FileSystemWatcher.identity(ofFileAt: writeAheadLogPath)
        guard currentIdentity != writeAheadLogWatcher?.identity else {
            return
        }
        writeAheadLogWatcher = currentIdentity == nil ? nil : FileSystemWatcher(
            path: writeAheadLogPath,
            events: [.write, .extend, .delete, .rename, .revoke]
        ) { [weak self] in
            self?.scheduleReread()
        }
    }

    private func scheduleReread() {
        guard update != nil, firstReadTask == nil else {
            return
        }
        guard rereadTask == nil else {
            needsAnotherReread = true
            return
        }
        rereadTask = Task { [weak self] in
            await self?.rereadUntilSettled()
        }
    }

    private func rereadUntilSettled() async {
        repeat {
            needsAnotherReread = false
            do {
                try await Task.sleep(for: coalescingDelay)
            } catch {
                return
            }
            let snapshot = await Self.readSnapshotOffTheMainActor(databaseURL: databaseURL, settingsURL: settingsURL)
            guard !Task.isCancelled else { return }
            // A database that cannot be read for a moment, such as while usernoted replaces it, changes nothing.
            if let snapshot {
                report(snapshot)
            }
            watchWriteAheadLog()
        } while needsAnotherReread
        rereadTask = nil
    }

    private func report(_ snapshot: Snapshot) {
        guard let update, let reportedSnapshot else {
            return
        }
        var changes: [BadgeLabelUpdate.Change] = []
        if snapshot.disabledBundleIdentifiers != reportedSnapshot.disabledBundleIdentifiers {
            changes.append(.disabledBundleIdentifiers(snapshot.disabledBundleIdentifiers))
        }
        changes += BadgeLabelUpdate.labelChanges(from: reportedSnapshot.labels, to: snapshot.labels, source: .notificationCenter)
        self.reportedSnapshot = snapshot
        if !changes.isEmpty {
            update(BadgeLabelUpdate(changes: changes))
        }
    }

    @concurrent
    private nonisolated static func readSnapshotOffTheMainActor(databaseURL: URL, settingsURL: URL) async -> Snapshot? {
        guard let labels = try? readLabels(at: databaseURL) else {
            return nil
        }
        return Snapshot(
            labels: labels,
            disabledBundleIdentifiers: NotificationCenterBadgeSettings.disabledBundleIdentifiers(at: settingsURL) ?? []
        )
    }
}

/// The applications whose badges usernoted keeps from the Dock, worked out from usernoted's own settings as
/// usernoted works them out.
///
/// usernoted keeps each application's notification settings in the `apps` array of its group container's
/// preferences, `group.com.apple.usernoted.plist`: `bundle-id`, `flags` (`usernoted.Application.Flags`) and, for an
/// application that asked for authorization, `auth`. `com.apple.ncprefs`, where macOS 15 kept the same array, is
/// no longer written on 26 and 27: it holds the settings as they were when the Mac was upgraded.
///
/// usernoted puts an application in the set it sends the Dock (27.2.1 `0x1000cb78c`, filtered by `0x10002b700`)
/// unless all three hold: it allows notifications (`flags` bit 25, `0x2000000`), it is authorized to badge (`auth`
/// bit 0 — an application without `auth` gets usernoted's default authorizations, which badge), and the user left
/// "Badge application icon" on (`flags` bit 1, `0x2`). Settings an MDM profile imposes override the user's in
/// usernoted and are not read here.
enum NotificationCenterBadgeSettings {
    static let defaultURL = URL.homeDirectory.appending(
        path: "Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist",
        directoryHint: .notDirectory
    )

    /// `Application.Flags`: "Badge application icon".
    static let badgeIconsFlag: Int64 = 1 << 1
    /// `Application.Flags`: "Allow notifications".
    static let allowsNotificationsFlag: Int64 = 1 << 25
    /// `NotificationAuthorizations.badge`, as `UNAuthorizationOptionBadge`.
    static let badgeAuthorization: Int64 = 1 << 0

    /// The lowercased bundle identifiers whose badges are turned off; nil when the settings cannot be read.
    static func disabledBundleIdentifiers(at settingsURL: URL) -> Set<String>? {
        guard
            let data = try? Data(contentsOf: settingsURL),
            let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let applications = settings["apps"] as? [[String: Any]]
        else {
            return nil
        }
        var disabledBundleIdentifiers: Set<String> = []
        for application in applications {
            guard
                let bundleIdentifier = application["bundle-id"] as? String,
                let flags = (application["flags"] as? NSNumber)?.int64Value
            else {
                continue
            }
            let authorizations = (application["auth"] as? NSNumber)?.int64Value
            if badgesAreTurnedOff(flags: flags, authorizations: authorizations) {
                disabledBundleIdentifiers.insert(bundleIdentifier.lowercased())
            }
        }
        return disabledBundleIdentifiers
    }

    static func badgesAreTurnedOff(flags: Int64, authorizations: Int64?) -> Bool {
        let isAuthorizedToBadge = switch authorizations {
        case nil, 0: true
        case let authorizations?: authorizations & badgeAuthorization != 0
        }
        return flags & allowsNotificationsFlag == 0 || flags & badgeIconsFlag == 0 || !isAuthorizedToBadge
    }
}

/// A dispatch source on one file or directory, delivering its events on the main queue; cancelled with it.
@MainActor
private final class FileSystemWatcher {
    /// The device and inode of the watched file, which tell a file replaced at the same path apart.
    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    let identity: Identity
    private let source: any DispatchSourceFileSystemObject

    init?(path: String, events: DispatchSource.FileSystemEvent, handler: @escaping @MainActor () -> Void) {
        let fileDescriptor = open(path, O_EVTONLY)
        guard fileDescriptor >= 0 else {
            return nil
        }
        var status = stat()
        guard fstat(fileDescriptor, &status) == 0 else {
            close(fileDescriptor)
            return nil
        }
        identity = Identity(device: status.st_dev, inode: status.st_ino)
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fileDescriptor, eventMask: events, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        source.setCancelHandler {
            close(fileDescriptor)
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }

    static func identity(ofFileAt path: String) -> Identity? {
        var status = stat()
        guard stat(path, &status) == 0 else {
            return nil
        }
        return Identity(device: status.st_dev, inode: status.st_ino)
    }
}
