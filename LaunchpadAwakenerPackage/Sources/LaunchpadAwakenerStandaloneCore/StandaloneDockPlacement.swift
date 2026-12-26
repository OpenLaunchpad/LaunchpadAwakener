import AppKit
import LaunchpadAwakenerSpringboardCore

/// Whether the Dock stays in sight over the standalone springboard: the settings' "Keep the Dock Visible".
/// Off until the user turns it on. Read each time the springboard shows.
///
/// Kept in the app's own preferences rather than the Dock's, where the style switches are: only the standalone
/// app has a use for it, since the injected springboard always shows below the Dock.
enum StandaloneDockPreference {
    static let key = "StandaloneShowsDock"

    static func showsDock(in userDefaults: UserDefaults = .standard) -> Bool {
        userDefaults.bool(forKey: key)
    }

    static func setShowsDock(_ showsDock: Bool, in userDefaults: UserDefaults = .standard) {
        userDefaults.set(showsDock, forKey: key)
    }
}

/// Where the springboard's window sits against the Dock for one showing, and what follows from it.
///
/// macOS 15's Launchpad raised the Dock's windows above its own, which only the Dock can do to its windows.
/// The standalone app gets the same picture the other way round: its window goes below the Dock.
enum StandaloneDockPlacement: Equatable, Sendable {
    /// The window covers the Dock and the menu bar.
    case covered
    /// The Dock shows above the window, and the grid leaves it its room, as on macOS 15.
    case visible
    /// The Dock hides itself: it comes out above the window at the edge of the screen, and the grid leaves
    /// it no room. macOS 15 made such a Dock stay out while Launchpad showed, which takes a call inside the Dock.
    case revealedAtEdge

    /// - Parameters:
    ///   - showsDock: The user's setting (``StandaloneDockPreference``).
    ///   - dockHidesAutomatically: The Dock's own "Automatically hide and show the Dock".
    ///   - canHideMenuBar: Whether the menu bar can be taken out of the way. Where it cannot, it would show above
    ///     the springboard along with the Dock, so the window covers both, whatever the setting says.
    init(showsDock: Bool, dockHidesAutomatically: Bool, canHideMenuBar: Bool) {
        guard showsDock, canHideMenuBar else {
            self = .covered
            return
        }
        self = dockHidesAutomatically ? .revealedAtEdge : .visible
    }

    /// What the setting, the Dock and the system come to now.
    static var current: StandaloneDockPlacement {
        StandaloneDockPlacement(
            showsDock: StandaloneDockPreference.showsDock(),
            dockHidesAutomatically: StandaloneEnvironment.dockHidesAutomatically,
            canHideMenuBar: SkyLightBridge.canSetMenuBarAlpha
        )
    }

    /// 27, where macOS 15's `-[Springboard prepareForEnterAnimation]` put its window, above the menu bar's 24 and
    /// the Dock's 20; or 19, right below the Dock and above every ordinary and floating window.
    var windowLevel: NSWindow.Level {
        switch self {
        case .covered:
            NSWindow.Level(rawValue: 27)
        case .visible, .revealedAtEdge:
            NSWindow.Level(rawValue: 19)
        }
    }

    /// Whether the grid leaves the Dock its room: only where the Dock is there the whole time.
    var reservesDockRoom: Bool {
        self == .visible
    }

    /// Whether the menu bar has to go by itself: a window below the Dock is below the menu bar too.
    var hidesMenuBar: Bool {
        self != .covered
    }

    /// What the app asks of the Dock while the springboard is in `visibility`: to slide away while a folder is
    /// open, as macOS 15 had it do. A Dock the window covers is left alone.
    func presentationOptions(for visibility: SpringboardDockVisibility) -> NSApplication.PresentationOptions {
        self != .covered && visibility == .hidden ? [.hideDock] : []
    }

    /// Whether opening the app again hides the springboard rather than showing it. With the Dock in sight, that is
    /// a click on the app's own icon, which on macOS 15 closed Launchpad; a covered Dock cannot be clicked.
    func hidesOnReopen(isVisible: Bool) -> Bool {
        isVisible && self != .covered
    }
}
