import Foundation
import OSToolbox
import LaunchpadAwakenerSpringboardCore

/// The injected springboard's badges: the labels running applications set on their Dock tiles, read from
/// LaunchServices as the standalone app reads them (``RunningApplicationStatusLabels``), and Notification Center's
/// counts, copied as the Dock receives them (``DockNotificationBadges``).
///
/// The Dock's own type 0 labels are not read off its tiles: LaunchServices has the same labels for every running
/// application, not only the ones in the Dock bar, and both hosts then share one reader.
///
/// Where the Dock's badge methods did not match and their hooks are not in, this reports the running
/// applications' labels alone.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "DockBadgeSource")
@MainActor
final class DockBadgeSource: SpringboardBadgeSource {
    static let shared = DockBadgeSource()

    private let applicationLabels: any SpringboardBadgeSource
    private let notificationBadges: DockNotificationBadges
    private var notificationObserverIdentifier: Int?

    init(
        applicationLabels: any SpringboardBadgeSource = RunningApplicationStatusLabels(),
        notificationBadges: DockNotificationBadges = .shared
    ) {
        self.applicationLabels = applicationLabels
        self.notificationBadges = notificationBadges
    }

    /// Reports the turned-off set and every count recorded so far at once, then each change, alongside the
    /// running applications' labels.
    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        stop()
        applicationLabels.start(update: update)
        guard notificationBadges.isReceiving else {
            #log(.default, "Notification Center's badges are not received in this Dock; showing the applications' own badges only")
            return
        }
        update(BadgeLabelUpdate(changes: [
            .disabledBundleIdentifiers(notificationBadges.disabledBundleIdentifiers),
            .replaceAll(source: .notificationCenter, labels: notificationBadges.labels),
        ]))
        notificationObserverIdentifier = notificationBadges.addObserver(update)
    }

    func stop() {
        applicationLabels.stop()
        if let notificationObserverIdentifier {
            notificationBadges.removeObserver(notificationObserverIdentifier)
            self.notificationObserverIdentifier = nil
        }
    }
}
