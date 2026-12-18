import CoreFoundation
import Foundation
import LaunchpadAwakenerPrivateInterfaces

/// The badges running applications put on their Dock tiles, read from LaunchServices — the Dock's type 0 badges,
/// for both hosts.
///
/// AppKit writes `NSDockTile.badgeLabel` into the application's LaunchServices information as `StatusLabel`
/// (`{label = "3"}`), where any process can read it. Changing it sends no notification: launchservicesd
/// broadcasts only the keys in its own table of special keys, and `StatusLabel` is not one (27.2.1
/// `0x10000b08c`; the Dock hears of it over its own channel, `CoreDockSetProcessLabel`). So while the
/// springboard shows, this reads every running application's label once on ``start(update:)`` and again every
/// ``rereadInterval``, off the main actor, and reports what changed. A full read takes 5–8 ms for 185
/// processes.
///
/// Bundle identifiers are reported lowercased; an empty label is no badge.
@MainActor
package final class RunningApplicationStatusLabels: SpringboardBadgeSource {
    /// How often the labels are read again while the springboard shows.
    package static let defaultRereadInterval: Duration = .seconds(1)

    /// `kLSDefaultSessionID`: the caller's login session.
    private nonisolated static let defaultSessionIdentifier: LSSessionID = -2
    private nonisolated static let statusLabelKey = "StatusLabel"
    private nonisolated static let bundleIdentifierKey = "CFBundleIdentifier"

    package let rereadInterval: Duration
    private var rereadingTask: Task<Void, Never>?

    package init(rereadInterval: Duration = defaultRereadInterval) {
        self.rereadInterval = rereadInterval
    }

    /// Reports every label as a ``BadgeLabelUpdate/Change/replaceAll(source:labels:)`` at once, then each change
    /// as ``BadgeLabelUpdate/Change/label(_:bundleIdentifier:source:)``, until ``stop()``.
    package func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        stop()
        let rereadInterval = rereadInterval
        rereadingTask = Task {
            var reportedLabels = await Self.readLabelsOffTheMainActor()
            guard !Task.isCancelled else { return }
            update(BadgeLabelUpdate(changes: [.replaceAll(source: .application, labels: reportedLabels)]))
            while true {
                do {
                    try await Task.sleep(for: rereadInterval)
                } catch {
                    return
                }
                let labels = await Self.readLabelsOffTheMainActor()
                // `stop()` runs on the main actor too, so nothing is reported once it returned.
                guard !Task.isCancelled else { return }
                let changes = Self.changes(from: reportedLabels, to: labels)
                reportedLabels = labels
                if !changes.isEmpty {
                    update(BadgeLabelUpdate(changes: changes))
                }
            }
        }
    }

    package func stop() {
        rereadingTask?.cancel()
        rereadingTask = nil
    }

    /// Every running application's non-empty label, by lowercased bundle identifier. Where two processes share a
    /// bundle identifier, the first with a label wins. Blocks while LaunchServices answers.
    package nonisolated static func readLabels() -> [String: String] {
        guard let applications = _LSCopyRunningApplicationArray(defaultSessionIdentifier) else {
            return [:]
        }
        var labels: [String: String] = [:]
        for index in 0..<CFArrayGetCount(applications) {
            guard let applicationPointer = CFArrayGetValueAtIndex(applications, index) else {
                continue
            }
            let application = Unmanaged<LSASN>.fromOpaque(applicationPointer).takeUnretainedValue()
            guard
                let statusLabel = _LSCopyApplicationInformationItem(defaultSessionIdentifier, application, statusLabelKey as CFString) as? [String: Any],
                let label = statusLabel["label"] as? String, !label.isEmpty,
                let bundleIdentifier = _LSCopyApplicationInformationItem(defaultSessionIdentifier, application, bundleIdentifierKey as CFString) as? String
            else {
                continue
            }
            let key = bundleIdentifier.lowercased()
            if labels[key] == nil {
                labels[key] = label
            }
        }
        return labels
    }

    @concurrent
    private nonisolated static func readLabelsOffTheMainActor() async -> [String: String] {
        readLabels()
    }

    private nonisolated static func changes(from oldLabels: [String: String], to newLabels: [String: String]) -> [BadgeLabelUpdate.Change] {
        var changes: [BadgeLabelUpdate.Change] = []
        for (bundleIdentifier, label) in newLabels.sorted(by: { $0.key < $1.key }) where oldLabels[bundleIdentifier] != label {
            changes.append(.label(label, bundleIdentifier: bundleIdentifier, source: .application))
        }
        for bundleIdentifier in oldLabels.keys.sorted() where newLabels[bundleIdentifier] == nil {
            changes.append(.label(nil, bundleIdentifier: bundleIdentifier, source: .application))
        }
        return changes
    }
}
