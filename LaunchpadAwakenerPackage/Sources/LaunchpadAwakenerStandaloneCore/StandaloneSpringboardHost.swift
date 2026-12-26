import AppKit
import LaunchpadAwakenerSpringboardCore

/// The springboard's host in the standalone app: an ordinary window, above everything or right below the Dock
/// (``StandaloneDockPlacement``), the replicas of the Dock's layer classes, the wallpaper read from its file, and
/// the icon style worked out from the system's settings rather than read from the Dock.
///
/// There is no glass, no uninstaller and no text input helper here. Badges come from
/// LaunchServices and Notification Center's database rather than from the Dock (``StandaloneBadgeSource``).
final class StandaloneSpringboardHost: SpringboardHost {
    static let shared = StandaloneSpringboardHost()

    /// Where the latest window sits against the Dock. What is asked about a springboard on screen goes by this
    /// rather than by the setting, which may have changed since its window was made.
    private var windowPlacement = StandaloneDockPlacement.covered

    nonisolated init() {}

    nonisolated var layerFactory: any SpringboardLayerFactory {
        ReplicaSpringboardLayerFactory()
    }

    /// macOS 15's keys are the Dock's: the same `com.apple.dock` domain the injected springboard reads.
    nonisolated var preferences: UserDefaults {
        StandaloneEnvironment.dockPreferences
    }

    nonisolated var libraryConfiguration: LaunchpadLibrary.Configuration {
        StandaloneEnvironment.libraryConfiguration
    }

    /// The system's Dock.app, as the Dock would read its own main bundle.
    nonisolated var resourceBundle: Bundle? {
        StandaloneEnvironment.dockBundle
    }

    var dockDisplayIdentifier: CGDirectDisplayID? {
        StandaloneEnvironment.dockDisplayIdentifier
    }

    func dockGeometry(onDisplay displayIdentifier: CGDirectDisplayID) -> SpringboardDockGeometry {
        StandaloneEnvironment.dockGeometry(onDisplay: displayIdentifier)
    }

    /// Where the window covers the Dock, or the Dock hides itself, the strip 15 left it would show only wallpaper;
    /// the grid takes it.
    var reservesDockRoom: Bool {
        StandaloneDockPlacement.current.reservesDockRoom
    }

    var iconStyle: SpringboardIconStyle? {
        StandaloneIconStyle.current
    }

    var applicationUninstaller: (any SpringboardApplicationUninstaller)? {
        nil
    }

    /// One source for the life of the app, so that whatever started it is what stops it.
    var badgeSource: (any SpringboardBadgeSource)? {
        StandaloneBadgeSource.shared
    }

    func makeWindow(onDisplay displayIdentifier: CGDirectDisplayID) -> (any SpringboardWindow)? {
        windowPlacement = .current
        return StandaloneSpringboardWindow(displayIdentifier: displayIdentifier, placement: windowPlacement)
    }

    func wallpaperImage(onDisplay displayIdentifier: CGDirectDisplayID) -> CGImage? {
        StandaloneWallpaper.image(onDisplay: displayIdentifier)?.image
    }

    var reducesMotion: Bool {
        SpringboardPreferences.systemReducesMotion
    }

    var offersGlassBackground: Bool {
        false
    }

    func makeGlassBackground(frame: CGRect, scale: CGFloat, backdropGroupName: String) -> (any SpringboardGlassBackground)? {
        nil
    }

    /// The fields are edited in place; the input methods reach them through the window's content view.
    func makeHostedTextField(configuration: SpringboardHostedTextFieldConfiguration) -> (any SpringboardHostedTextField)? {
        nil
    }

    /// Nothing is deleted here: without an uninstaller, jiggle mode shows no close boxes.
    func makeHostedDeletionConfirmation(configuration: SpringboardHostedDeletionConfirmationConfiguration) -> (any SpringboardHostedDeletionConfirmation)? {
        nil
    }

    var inputMethod: (any SpringboardInputMethod)? {
        StandaloneInputMethod.shared
    }

    /// No event that belongs to the Dock gets here: the Dock is covered, or it takes its own clicks in another
    /// process.
    func isOnDock(_ globalPoint: CGPoint) -> Bool {
        false
    }

    /// Slides a Dock in sight away while a folder is open, which AppKit does for the active application; the
    /// system drops the request by itself once another one is active.
    func setDockVisibility(_ visibility: SpringboardDockVisibility) {
        let presentationOptions = presentationOptions(for: visibility)
        guard NSApp.presentationOptions != presentationOptions else { return }
        NSApp.presentationOptions = presentationOptions
    }

    /// What ``setDockVisibility(_:)`` asks of the Dock, for the springboard on screen.
    func presentationOptions(for visibility: SpringboardDockVisibility) -> NSApplication.PresentationOptions {
        windowPlacement.presentationOptions(for: visibility)
    }

    /// Whether opening the app again hides the springboard on screen; see
    /// ``StandaloneDockPlacement/hidesOnReopen(isVisible:)``.
    func hidesOnReopen(isVisible: Bool) -> Bool {
        windowPlacement.hidesOnReopen(isVisible: isVisible)
    }

    /// The icon under the pointer is drawn in the springboard's own window, and the Dock takes nothing from
    /// another process but a system drag, which this is not. Nor could a covered Dock take one.
    var dockDropTarget: (any SpringboardDockDropTarget)? {
        nil
    }
}
