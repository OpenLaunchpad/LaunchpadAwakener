import Foundation
@testable import LaunchpadAwakenerSpringboardCore
@testable import LaunchpadAwakenerStandaloneCore
import Testing

/// Notification Center's badges in the standalone springboard: usernoted's database, read only, and reread when
/// its write-ahead log changes; the applications whose badges the user turned off, from usernoted's settings.
///
/// Nothing here opens the real database or the real settings: each test builds a database with usernoted's
/// schema (`app(app_id, identifier, badge)`, in write-ahead-log mode, as usernoted keeps it) and a settings file
/// with usernoted's `apps` array in a temporary directory.
@Suite("Notification Center badges in the standalone app", .serialized)
@MainActor
struct NotificationCenterBadgeDatabaseTests {
    private static let coalescingDelay: Duration = .milliseconds(20)

    @Test func readsBadgeCountsReadOnly() async throws {
        try await withTemporaryDirectoryOnTheMainActor { directoryURL in
            let fixture = try NotificationCenterDatabaseFixture(directoryURL: directoryURL)
            try fixture.setBadge(250, forIdentifier: "com.apple.mobilesms")
            try fixture.setBadge(0, forIdentifier: "com.apple.mail")
            try fixture.setBadge(nil, forIdentifier: "com.example.nobadge")
            let bytesBefore = try fixture.fileContents()

            #expect(try NotificationCenterBadgeDatabase.readLabels(at: fixture.databaseURL) == ["com.apple.mobilesms": "250"])

            let source = NotificationCenterBadgeDatabase(
                databaseURL: fixture.databaseURL,
                settingsURL: directoryURL.appending(path: "missing.plist"),
                coalescingDelay: Self.coalescingDelay
            )
            let recorder = UpdateRecorder()
            source.start { update in recorder.record(update) }
            defer { source.stop() }

            #expect(await waitUntil { !recorder.updates.isEmpty })
            let firstUpdate = try #require(recorder.updates.first)
            #expect(firstUpdate.changes.contains(.replaceAll(source: .notificationCenter, labels: ["com.apple.mobilesms": "250"])))
            // Reading touched neither the database nor its write-ahead log, which still holds the rows.
            #expect(try fixture.fileContents() == bytesBefore)
            #expect(bytesBefore.writeAheadLog.count > 0)
        }
    }

    @Test func rereadsWhenWriteAheadLogChanges() async throws {
        try await withTemporaryDirectoryOnTheMainActor { directoryURL in
            let fixture = try NotificationCenterDatabaseFixture(directoryURL: directoryURL)
            try fixture.setBadge(250, forIdentifier: "com.apple.mobilesms")
            try fixture.setBadge(0, forIdentifier: "com.apple.mail")
            let source = NotificationCenterBadgeDatabase(
                databaseURL: fixture.databaseURL,
                settingsURL: directoryURL.appending(path: "missing.plist"),
                coalescingDelay: Self.coalescingDelay
            )
            let recorder = UpdateRecorder()
            source.start { update in recorder.record(update) }
            defer { source.stop() }
            #expect(await waitUntil { !recorder.updates.isEmpty })

            try fixture.setBadge(7, forIdentifier: "com.apple.mail")
            #expect(await waitUntil { recorder.labelChanges(forIdentifier: "com.apple.mail") == ["7"] })

            try fixture.setBadge(0, forIdentifier: "com.apple.mobilesms")
            #expect(await waitUntil { recorder.labelChanges(forIdentifier: "com.apple.mobilesms") == [nil] })

            source.stop()
            let updateCountAtStop = recorder.updates.count
            try fixture.setBadge(9, forIdentifier: "com.apple.mail")
            try await Task.sleep(for: .milliseconds(300))
            #expect(recorder.updates.count == updateCountAtStop)
        }
    }

    @Test func appliesUserDisabledBadges() async throws {
        try await withTemporaryDirectoryOnTheMainActor { directoryURL in
            let settingsURL = directoryURL.appending(path: "group.com.apple.usernoted.plist")
            // Flags and authorizations as usernoted keeps them: 0x2 shows badges, 0x2000000 allows notifications,
            // and an application that asked for authorizations needs 0x1 among them to badge.
            try NotificationCenterSettingsFixture.write([
                // Messages with "Badge application icon" off (the test MacBook's own value).
                (bundleIdentifier: "com.apple.MobileSMS", flags: 0x2_33A8_0008, authorizations: 0x317),
                // Reminders with badges on (the test MacBook's own value).
                (bundleIdentifier: "com.apple.reminders", flags: 0x2_3288_0016, authorizations: 0x107),
                // Phone with notifications not allowed (the test MacBook's own value).
                (bundleIdentifier: "com.apple.mobilephone", flags: 0x10A0_000E, authorizations: 0xF),
                // An application that asked for alerts and sounds but not badges.
                (bundleIdentifier: "com.example.SoundsOnly", flags: 0x1388_208E, authorizations: 0x6),
                // An application that never asked: usernoted gives it the default authorizations.
                (bundleIdentifier: "com.apple.FaceTime", flags: 0x12A0_200E, authorizations: nil),
            ], to: settingsURL)

            #expect(NotificationCenterBadgeSettings.disabledBundleIdentifiers(at: settingsURL) == [
                "com.apple.mobilesms", "com.apple.mobilephone", "com.example.soundsonly",
            ])
            #expect(NotificationCenterBadgeSettings.disabledBundleIdentifiers(at: directoryURL.appending(path: "missing.plist")) == nil)

            let fixture = try NotificationCenterDatabaseFixture(directoryURL: directoryURL)
            try fixture.setBadge(250, forIdentifier: "com.apple.mobilesms")
            try fixture.setBadge(2, forIdentifier: "com.apple.reminders")
            let applicationLabels = StubBadgeSource(labels: ["com.apple.MobileSMS": "3", "com.apple.FaceTime": "1"])
            let source = StandaloneBadgeSource(
                applicationLabels: applicationLabels,
                notificationCenterBadges: NotificationCenterBadgeDatabase(
                    databaseURL: fixture.databaseURL,
                    settingsURL: settingsURL,
                    coalescingDelay: Self.coalescingDelay
                )
            )
            var store = BadgeLabelStore()
            let recorder = UpdateRecorder()
            source.start { update in
                store.apply(update)
                recorder.record(update)
            }
            defer { source.stop() }
            #expect(await waitUntil { recorder.updates.count >= 2 })

            // Turned off, Messages shows none of its badges, its own included, as the Dock shows none.
            #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == nil)
            #expect(store.label(forBundleIdentifier: "com.apple.reminders") == "2")
            #expect(store.label(forBundleIdentifier: "com.apple.FaceTime") == "1")
            #expect(applicationLabels.isStarted)

            // The settings are read again when the database changes.
            try NotificationCenterSettingsFixture.write([
                (bundleIdentifier: "com.apple.MobileSMS", flags: 0x2_33A8_000A, authorizations: 0x317),
            ], to: settingsURL)
            try fixture.setBadge(251, forIdentifier: "com.apple.mobilesms")
            #expect(await waitUntil { store.label(forBundleIdentifier: "com.apple.MobileSMS") == "3" })

            source.stop()
            #expect(!applicationLabels.isStarted)
        }
    }

    @Test func reportsNothingWhenDatabaseIsMissing() async throws {
        try await withTemporaryDirectoryOnTheMainActor { directoryURL in
            let databaseURL = directoryURL.appending(path: "db2/db")
            #expect(throws: (any Error).self) { try NotificationCenterBadgeDatabase.readLabels(at: databaseURL) }
            #expect(!FileManager.default.fileExists(atPath: databaseURL.path))

            let source = NotificationCenterBadgeDatabase(
                databaseURL: databaseURL,
                settingsURL: directoryURL.appending(path: "missing.plist"),
                coalescingDelay: Self.coalescingDelay
            )
            let recorder = UpdateRecorder()
            source.start { update in recorder.record(update) }
            defer { source.stop() }
            try await Task.sleep(for: .milliseconds(300))

            #expect(recorder.updates.isEmpty)
            // Reading did not create it.
            #expect(!FileManager.default.fileExists(atPath: databaseURL.path))
        }
    }
}

/// A database with usernoted's `app` table in write-ahead-log mode, kept open for writing the way usernoted
/// keeps it, so that every change lands in `db-wal` first.
private final class NotificationCenterDatabaseFixture {
    let databaseURL: URL
    private let writer: SQLiteDatabase

    init(directoryURL: URL) throws {
        let databaseDirectoryURL = directoryURL.appending(path: "db2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: databaseDirectoryURL, withIntermediateDirectories: true)
        databaseURL = databaseDirectoryURL.appending(path: "db")
        writer = try SQLiteDatabase(path: databaseURL.path, mode: .readWriteCreate)
        _ = try writer.rows("PRAGMA journal_mode = WAL")
        try writer.execute("CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR, badge INTEGER NULL)")
    }

    func setBadge(_ badge: Int?, forIdentifier identifier: String) throws {
        let badgeValue: SQLiteValue = badge.map { .integer(Int64($0)) } ?? .null
        if try writer.rows("SELECT app_id FROM app WHERE identifier = ?", [.text(identifier)]).isEmpty {
            try writer.run("INSERT INTO app (identifier, badge) VALUES (?, ?)", [.text(identifier), badgeValue])
        } else {
            try writer.run("UPDATE app SET badge = ? WHERE identifier = ?", [badgeValue, .text(identifier)])
        }
    }

    func fileContents() throws -> (database: Data, writeAheadLog: Data) {
        (
            try Data(contentsOf: databaseURL),
            try Data(contentsOf: URL(filePath: databaseURL.path + "-wal"))
        )
    }
}

/// usernoted's settings file: an `apps` array of `bundle-id`, `flags` and, for applications that asked, `auth`.
private enum NotificationCenterSettingsFixture {
    static func write(_ applications: [(bundleIdentifier: String, flags: Int64, authorizations: Int64?)], to url: URL) throws {
        let entries: [[String: Any]] = applications.map { application in
            var entry: [String: Any] = [
                "bundle-id": application.bundleIdentifier,
                "flags": NSNumber(value: application.flags),
                "path": "/Applications/\(application.bundleIdentifier).app",
            ]
            if let authorizations = application.authorizations {
                entry["auth"] = NSNumber(value: authorizations)
            }
            return entry
        }
        let data = try PropertyListSerialization.data(fromPropertyList: ["apps": entries, "version": 1], format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
    }
}

/// Stands in for the running applications' labels: reports `labels` at once on start.
@MainActor
private final class StubBadgeSource: SpringboardBadgeSource {
    private let labels: [String: String]
    private(set) var isStarted = false

    init(labels: [String: String]) {
        self.labels = labels
    }

    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        isStarted = true
        update(BadgeLabelUpdate(changes: [.replaceAll(source: .application, labels: labels)]))
    }

    func stop() {
        isStarted = false
    }
}

/// What a source reported, in order.
@MainActor
private final class UpdateRecorder {
    private(set) var updates: [BadgeLabelUpdate] = []

    func record(_ update: BadgeLabelUpdate) {
        updates.append(update)
    }

    /// The Notification Center label changes reported for `identifier`, one at a time.
    func labelChanges(forIdentifier identifier: String) -> [String?] {
        updates.flatMap { update in
            update.changes.compactMap { change -> String?? in
                guard case .label(let label, let changedIdentifier, .notificationCenter) = change, changedIdentifier == identifier else {
                    return nil
                }
                return .some(label)
            }
        }
    }
}

/// Runs `body` on the main actor with a fresh empty directory that is deleted afterwards.
@MainActor
private func withTemporaryDirectoryOnTheMainActor(_ body: @MainActor (URL) async throws -> Void) async throws {
    let directoryURL = FileManager.default.temporaryDirectory
        .appending(path: "LaunchpadAwakenerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directoryURL) }
    try await body(directoryURL)
}

/// Waits until `condition` holds, checking every 20 ms; false when `timeout` passes first.
@MainActor
private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        guard clock.now < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}
