import AppKit
import AppKitNavigation
import KeyboardShortcuts
import LaunchpadAwakenerSharedUI
import LaunchpadAwakenerSpringboardCore
import LaunchpadAwakenerUpdating
import OSToolbox
import ServiceManagement
import UIFoundation

/// The standalone Launchpad: chooses its host, opens the layout library, and shows and hides the
/// springboard for the app delegate.
///
/// The app stays running once the springboard hides, so the next showing has the library and the icons
/// at hand, as the Dock's always did.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "StandaloneLaunchpad")
@MainActor
public final class StandaloneLaunchpad {
    public static let shared = StandaloneLaunchpad()

    private var hasStarted = false

    private init() {}

    public var isVisible: Bool {
        SpringboardController.shared.isVisible
    }

    /// Chooses the standalone host, opens the library and starts the watchdog. Call once, at launch.
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        SpringboardHostSystem.bootstrap(host: StandaloneSpringboardHost.shared)
        StandaloneWatchdog.shared.start()
        LaunchpadServices.start()
        #log(.info, "Started; the library is \(StandaloneEnvironment.libraryConfiguration.databaseURL.path, privacy: .public)")
    }

    /// Shows the springboard over everything, unless the kill switch is down.
    public func show(reason: String) {
        guard !SpringboardController.isDisabledByKillSwitch else {
            #log(.error, "Not shown (\(reason, privacy: .public)): \(SpringboardController.killSwitchPath, privacy: .public) exists")
            return
        }
        SpringboardController.shared.show(reason: reason)
    }

    /// Hides the springboard; the keyboard goes back to the application that had it, unless
    /// `returningToPreviousApplication` is false because the app keeps it, for its settings.
    public func hide(reason: String, returningToPreviousApplication: Bool = true) {
        SpringboardController.shared.hide(reason: reason, returningToPreviousApplication: returningToPreviousApplication)
    }

    public func toggle(reason: String) {
        if isVisible {
            hide(reason: reason)
        } else {
            show(reason: reason)
        }
    }

    // MARK: - The Dock

    /// Keeps the Dock in sight over the springboard, or lets the springboard cover it, from the next showing on.
    ///
    /// The grid leaves a Dock in sight its room, which changes the icons' size on many displays, so they are rendered
    /// at the new one now rather than while the springboard opens.
    func setKeepsDockVisible(_ keepsDockVisible: Bool) {
        StandaloneDockPreference.setShowsDock(keepsDockVisible)
        #log(.info, "Keeps the Dock visible: \(keepsDockVisible, privacy: .public)")
        SpringboardController.shared.prefetchIcons(onDisplay: SpringboardDisplay.current)
    }

    // MARK: - The shortcut

    /// Toggles the springboard whenever the shortcut recorded in the settings is pressed. A Carbon hot key
    /// underneath, so no permission is asked for.
    public func listenForShortcut() {
        KeyboardShortcuts.onKeyDown(for: .toggleLaunchpad) { [weak self] in
            self?.toggle(reason: "shortcut")
        }
    }

    // MARK: - Updates

    /// The app's updates. It is hidden between uses and covers everything while it shows, so Sparkle never
    /// shows a scheduled update by itself: the Dock icon gets a badge, and its menu offers the update.
    public let updater = ApplicationUpdater(scheduledUpdatePresentation: .remindedByApplication)

    /// Starts checking for updates. Before Sparkle's window shows at the user's request, the springboard
    /// hides — it would cover the window — keeping the keyboard for the window, and the app unhides.
    public func startUpdating() {
        updater.prepareToShowWindow = { [weak self] in
            guard let self else { return }
            if isVisible {
                hide(reason: "showing an update", returningToPreviousApplication: false)
            }
            NSApp.unhide(nil)
        }
        updater.start()
    }

    // MARK: - Opening at login

    private static let hasRegisteredLoginItemKey = "StandaloneHasRegisteredLoginItem"

    /// Opens at login unless the user turned that off: registered once, on the first launch.
    public func registerLoginItemOnFirstLaunch() {
        guard !UserDefaults.standard.bool(forKey: Self.hasRegisteredLoginItemKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.hasRegisteredLoginItemKey)
        StandaloneLoginItem.setOpensAtLogin(true)
    }

    // MARK: - Self-check

    /// Launched with `--self-check`, a development build builds the springboard off screen once the
    /// library loads — the shared self-check does that — logs what the standalone host found, and quits.
    /// Nothing goes on screen, so it can run on a test machine without anyone looking.
    public static var isSelfCheckLaunch: Bool {
        #if DEBUG
        CommandLine.arguments.contains("--self-check")
        #else
        false
        #endif
    }

    /// How long a self-check launch stays: long enough for the library to load and the icons to render.
    private static let selfCheckDuration: TimeInterval = 15

    public func runSelfCheck() {
        let host = StandaloneSpringboardHost.shared
        let displayIdentifier = SpringboardDisplay.current
        let dockRectangleDescription = SkyLightBridge.dockRectangle.map { NSStringFromRect($0) } ?? "none"
        let dockDisplayDescription = host.dockDisplayIdentifier.map { "display \($0)" } ?? "an unknown display"
        #log(.info, "Self-check (standalone): the window server's Dock rectangle is \(dockRectangleDescription, privacy: .public), on \(dockDisplayDescription, privacy: .public); the springboard opens on display \(displayIdentifier, privacy: .public) of \(SpringboardDisplay.activeDisplays.count, privacy: .public)")
        let placement = StandaloneDockPlacement.current
        #log(.info, "Self-check (standalone): Dock placement \(String(describing: placement), privacy: .public): the setting is \(StandaloneDockPreference.showsDock(), privacy: .public), the Dock hides itself \(StandaloneEnvironment.dockHidesAutomatically, privacy: .public), the menu bar can be hidden \(SkyLightBridge.canSetMenuBarAlpha, privacy: .public)")
        let dockGeometry = host.dockGeometry(onDisplay: displayIdentifier)
        #log(.info, "Self-check (standalone): Dock \(dockGeometry.orientation.rawValue, privacy: .public) \(dockGeometry.thickness, privacy: .public), notch \(dockGeometry.notchHeight, privacy: .public)")
        if let wallpaper = StandaloneWallpaper.image(onDisplay: displayIdentifier) {
            #log(.info, "Self-check (standalone): wallpaper from \(wallpaper.source.rawValue, privacy: .public), \(wallpaper.image.width, privacy: .public)×\(wallpaper.image.height, privacy: .public) pixels; screen recording allowed \(CGPreflightScreenCaptureAccess(), privacy: .public)")
        } else {
            #log(.error, "Self-check (standalone): no wallpaper picture; the background falls back to 15's gradient")
        }
        if let iconStyle = host.iconStyle {
            #log(.info, "Self-check (standalone): icon style \(iconStyle.style, privacy: .public), \(iconStyle.tintColor == nil ? "untinted" : "tinted", privacy: .public)")
        } else {
            #log(.error, "Self-check (standalone): no icon style; icons use the default style")
        }
        let applicationBadges = RunningApplicationStatusLabels.readLabels()
            .sorted { $0.key < $1.key }
            .map { bundleIdentifier, label in "\(bundleIdentifier) \(label)" }
            .joined(separator: ", ")
        #log(.info, "Self-check (standalone): running applications with a badge: \(applicationBadges.isEmpty ? "none" : applicationBadges, privacy: .public)")
        logNotificationCenterBadgesForSelfCheck()
        let libraryConfiguration = host.libraryConfiguration
        #log(.info, "Self-check (standalone): library \(libraryConfiguration.databaseURL.path, privacy: .public), first import from \(libraryConfiguration.legacyDatabaseURL?.path ?? "nothing", privacy: .public)")
        if let window = StandaloneSpringboardWindow(displayIdentifier: displayIdentifier, placement: placement) {
            #log(.info, "Self-check (standalone): window \(window.selfCheckDescription, privacy: .public), not ordered in")
        } else {
            #log(.error, "Self-check (standalone): no window could be made for display \(displayIdentifier, privacy: .public)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.selfCheckDuration) {
            MainActor.assumeIsolated {
                #log(.info, "Self-check (standalone): done, quitting")
                NSApp.terminate(nil)
            }
        }
    }
}

extension StandaloneLaunchpad {
    /// Notification Center's counts as the standalone springboard reads them, and how many applications have
    /// their badges turned off — with the ones among them that have a count, which the springboard leaves out.
    private func logNotificationCenterBadgesForSelfCheck() {
        let databaseURL = NotificationCenterBadgeDatabase.defaultDatabaseURL
        let disabledBundleIdentifiers = NotificationCenterBadgeSettings.disabledBundleIdentifiers(at: NotificationCenterBadgeSettings.defaultURL)
        do {
            let labels = try NotificationCenterBadgeDatabase.readLabels(at: databaseURL)
            let description = labels
                .sorted { $0.key < $1.key }
                .map { bundleIdentifier, label in "\(bundleIdentifier) \(label)" }
                .joined(separator: ", ")
            #log(.info, "Self-check (standalone): Notification Center badges: \(description.isEmpty ? "none" : description, privacy: .public)")
            if let disabledBundleIdentifiers {
                let hiddenDescription = labels.keys.filter(disabledBundleIdentifiers.contains).sorted().joined(separator: ", ")
                #log(.info, "Self-check (standalone): badges turned off for \(disabledBundleIdentifiers.count, privacy: .public) application(s); hidden counts: \(hiddenDescription.isEmpty ? "none" : hiddenDescription, privacy: .public)")
            }
        } catch {
            #log(.error, "Self-check (standalone): Notification Center's badge database cannot be read at \(databaseURL.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        if disabledBundleIdentifiers == nil {
            #log(.error, "Self-check (standalone): Notification Center's settings cannot be read at \(NotificationCenterBadgeSettings.defaultURL.path, privacy: .public); no badges are treated as turned off")
        }
    }
}

/// Whether the standalone app shows the springboard as it launches.
enum StandaloneLaunchShowing {
    /// Opened by the user, it shows at once. Opened at login it waits in the background for the first click
    /// on its Dock icon; reopened by Sparkle to finish an update too, since the user was busy with
    /// something else when they let it install.
    static func showsOnLaunch(wasLaunchedAtLogin: Bool, wasRelaunchedForUpdate: Bool) -> Bool {
        !wasLaunchedAtLogin && !wasRelaunchedForUpdate
    }
}

/// The standalone app's delegate: shows the springboard when the app is opened or its Dock icon is
/// clicked, and hides it when another application becomes active.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "StandaloneApplicationDelegate")
@MainActor
public final class StandaloneApplicationDelegate: NSObject, NSApplicationDelegate {
    override public init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Read first: the open event that tells a launch at login apart is only current until launching
        // finishes.
        let wasLaunchedAtLogin = ApplicationLaunch.wasLaunchedAtLogin
        let wasRelaunchedForUpdate = UpdateRelaunchRecord().takeRelaunchNote()
        let launchpad = StandaloneLaunchpad.shared
        // A self-check launch leaves after fifteen seconds and must not look for updates meanwhile.
        if !StandaloneLaunchpad.isSelfCheckLaunch {
            launchpad.startUpdating()
        }
        let updater = launchpad.updater
        NSApp.mainMenu = ApplicationMainMenu.make(
            applicationName: "Launchpad",
            settingsItem: makeSettingsItem(),
            updateItem: updater.isStarted ? updater.makeMenuItem() : nil
        )

        launchpad.start()
        if StandaloneLaunchpad.isSelfCheckLaunch {
            launchpad.runSelfCheck()
            return
        }
        launchpad.registerLoginItemOnFirstLaunch()
        launchpad.listenForShortcut()
        // An update waiting: a badge on the Dock icon, the one part of the app always in sight.
        observe {
            NSApp.dockTile.badgeLabel = updater.pendingUpdate == nil ? nil : "1"
        }
        guard StandaloneLaunchShowing.showsOnLaunch(wasLaunchedAtLogin: wasLaunchedAtLogin, wasRelaunchedForUpdate: wasRelaunchedForUpdate) else {
            #log(.info, "Launched \(wasLaunchedAtLogin ? "at login" : "to finish an update", privacy: .public): waiting for a click on the Dock icon")
            return
        }
        launchpad.show(reason: "launched")
    }

    /// The application menu's Settings… item, with the gear SwiftUI gave it. macOS 27 hides menu item
    /// images unless asked to show them.
    private func makeSettingsItem() -> NSMenuItem {
        let settingsItem = MainMenu.Application.settings(action: #selector(showSettings(_:)), target: self)
        settingsItem.image = NSImage(systemSymbolName: "gear", accessibilityDescription: nil)
        if #available(macOS 27.0, *) {
            settingsItem.preferredImageVisibility = .visible
        }
        return settingsItem
    }

    /// A click on the app's Dock icon, or opening it again from the Finder. With the Dock in sight, a click while
    /// the springboard shows hides it, as clicking Launchpad did on macOS 15.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !StandaloneLaunchpad.isSelfCheckLaunch else { return false }
        let launchpad = StandaloneLaunchpad.shared
        if StandaloneSpringboardHost.shared.windowPlacement.hidesOnReopen(isVisible: launchpad.isVisible) {
            launchpad.hide(reason: "reopened while it showed")
        } else {
            launchpad.show(reason: "reopened")
        }
        return false
    }

    /// Command-Tab or a click elsewhere: 15's Launchpad went away when another application came forward.
    public func applicationDidResignActive(_ notification: Notification) {
        StandaloneLaunchpad.shared.hide(reason: "another application became active")
    }

    /// The Dock icon's menu: the way to the settings and to updates while the springboard keeps the app's own menu
    /// out of sight, with the menu bar covered or faded out. An update waiting comes first.
    public func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let dockMenu = NSMenu()
        let updater = StandaloneLaunchpad.shared.updater
        if updater.isStarted, updater.pendingUpdate != nil {
            dockMenu.addItem(updater.makeMenuItem())
            dockMenu.addItem(.separator())
        }
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: "")
        settingsItem.target = self
        dockMenu.addItem(settingsItem)
        if updater.isStarted, updater.pendingUpdate == nil {
            dockMenu.addItem(updater.makeMenuItem())
        }
        return dockMenu
    }

    @objc private func showSettings(_ sender: Any?) {
        StandaloneSettings.show()
    }

}
