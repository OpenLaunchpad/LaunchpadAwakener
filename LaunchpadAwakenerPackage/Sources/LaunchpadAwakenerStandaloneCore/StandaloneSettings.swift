import AppKit
import AppKitNavigation
import KeyboardShortcuts
import LaunchpadAwakenerSharedUI
import LaunchpadAwakenerUpdating
import OSToolbox
import ServiceManagement
import SnapKit
import UIFoundation
import UIFoundationToolbox

extension KeyboardShortcuts.Name {
    /// Shows the springboard, or hides it. Not set until the user records one, as macOS 15's "Show
    /// Launchpad" shortcut was not.
    static let toggleLaunchpad = Self("toggleLaunchpad")
}

/// Opening the settings: from the application menu's Settings…, and from the Dock icon's menu while the
/// springboard keeps the application menu out of reach, with the menu bar covered or faded out.
@MainActor
enum StandaloneSettings {
    private static let windowController = StandaloneSettingsWindowController()

    /// Brings the settings up. The springboard hides first: it covers the whole screen.
    static func show() {
        StandaloneLaunchpad.shared.hide(reason: "showing the settings", returningToPreviousApplication: false)
        NSApp.activate()
        windowController.showWindow(nil)
        windowController.window?.makeKeyAndOrderFront(nil)
    }
}

/// The settings window: the shortcut that shows Launchpad, whether it opens at login, whether the Dock stays in
/// sight over it, the four style switches, and its updates. A fixed size, as SwiftUI's Settings window was.
private final class StandaloneSettingsWindowController: XiblessWindowController<NSWindow> {
    private let settingsViewController = StandaloneSettingsViewController()

    init() {
        super.init(windowGenerator: NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: StandaloneSettingsViewController.width, height: 0),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        ))
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        contentWindow.title = "Launchpad Settings"
        contentWindow.isReleasedWhenClosed = false
        contentWindow.contentViewController = settingsViewController
        contentWindow.setContentSize(NSSize(width: StandaloneSettingsViewController.width, height: settingsViewController.fittingContentHeight()))
        contentWindow.center()
    }
}

/// The settings' one grouped section: the shortcut recorder, the switches for opening at login, for the Dock and
/// for the four styles, and the app's updates.
private final class StandaloneSettingsViewController: XiblessViewController<XiblessView> {
    static let width: CGFloat = 380

    private let openAtLoginSwitch = NSSwitch()
    private let dockSwitch = NSSwitch()
    private let openingAnimationSwitch = NSSwitch()
    private let foldersSwitch = NSSwitch()
    private let glassSwitch = NSSwitch()
    private let badgesSwitch = NSSwitch()
    /// The four style switches, in the order they show, each with the option it turns on.
    private var launchpadStyleSwitches: [(styleSwitch: NSSwitch, option: LaunchpadStyleSetting.Options)] {
        [
            (openingAnimationSwitch, .iOSOpeningAnimation),
            (foldersSwitch, .iOSFolders),
            (glassSwitch, .glass),
            (badgesSwitch, .iOSBadges),
        ]
    }
    /// The same switches as the injected app's control panel: preferences in the Dock's domain, which this
    /// app's springboard reads each time it shows.
    private let launchpadStyleSetting = LaunchpadStyleSetting()
    private let automaticUpdatesSwitch = NSSwitch()
    private let checkForUpdatesButton = NSButton(title: "Check Now", target: nil, action: nil)
    private let formView = FormView()
    private var updater: ApplicationUpdater {
        StandaloneLaunchpad.shared.updater
    }

    /// The height that shows the form whole.
    func fittingContentHeight() -> CGFloat {
        loadViewIfNeeded()
        return formView.fittingHeight(forWidth: Self.width)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let recorder = KeyboardShortcuts.RecorderCocoa(for: .toggleLaunchpad)
        openAtLoginSwitch.box.setAction { [weak self] toggle in
            StandaloneLoginItem.setOpensAtLogin(toggle?.state == .on)
            self?.showOpensAtLogin()
        }

        dockSwitch.box.setAction { toggle in
            StandaloneLaunchpad.shared.setKeepsDockVisible(toggle?.state == .on)
        }

        for (styleSwitch, option) in launchpadStyleSwitches {
            styleSwitch.box.setAction { [weak self] toggle in
                self?.launchpadStyleSetting.setEnabled(toggle?.state == .on, for: option)
            }
        }

        automaticUpdatesSwitch.box.setAction { [weak self] toggle in
            self?.updater.automaticallyChecksForUpdates = toggle?.state == .on
        }
        checkForUpdatesButton.controlSize = .small
        checkForUpdatesButton.box.setAction { [weak self] _ in
            self?.updater.checkForUpdates()
        }

        let nextOpeningNote = "Takes effect the next time Launchpad opens."
        let dockRow = FormRowView(title: "Keep the Dock Visible:", accessoryView: dockSwitch)
        dockRow.toolTip = "The Dock stays above Launchpad, ready to click, and the icons leave it room, as on macOS 15. Off: Launchpad covers the Dock. \(nextOpeningNote)"
        let openingAnimationRow = FormRowView(title: "iOS Opening Animation:", accessoryView: openingAnimationSwitch)
        openingAnimationRow.toolTip = "Icons fly in from the edges as Launchpad opens and out as it closes, as on iPhone and iPad. Off: macOS 15's zoom and fade. \(nextOpeningNote)"
        let foldersRow = FormRowView(title: "iOS Folders:", accessoryView: foldersSwitch)
        foldersRow.toolTip = "Folders open as a 3 × 3 panel over the pages, nine apps to a page, and spring open and shut, as on iPhone and iPad. Off: macOS 15's full-width folder panel. \(nextOpeningNote)"
        let glassRow = FormRowView(title: "Glass:", accessoryView: glassSwitch)
        glassRow.toolTip = "The folder panel, closed folders and the search field are glass, with either folder style. Off: macOS 15's materials. \(nextOpeningNote)"
        let badgesRow = FormRowView(title: "iOS Badges and Second Hand:", accessoryView: badgesSwitch)
        badgesRow.toolTip = "Badges pop in as on iPhone and iPad, and the Clock icon's second hand sweeps. Off: macOS 15's badges, and Clock's own second hand setting. \(nextOpeningNote)"

        let updatesRow = FormRowView(title: "Updates:", subtitle: updater.currentVersionDescription, accessoryView: checkForUpdatesButton)
        // None in a development build launched without a feed, where nothing checks.
        let updateRows = updater.isStarted ? [
            FormRowView(title: "Check for Updates Automatically:", accessoryView: automaticUpdatesSwitch),
            updatesRow,
        ] : []
        formView.sections = [
            FormSectionView(rows: [
                FormRowView(title: "Show Launchpad:", accessoryView: recorder),
                FormRowView(title: "Open at Login", accessoryView: openAtLoginSwitch),
                dockRow,
                openingAnimationRow,
                foldersRow,
                glassRow,
                badgesRow,
            ] + updateRows),
        ]
        hierarchy {
            formView
        }
        formView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        observe { [unowned self] in
            let options = launchpadStyleSetting.options
            for (styleSwitch, option) in launchpadStyleSwitches {
                styleSwitch.state = options.contains(option) ? .on : .off
            }
        }

        observe { [weak self] in
            guard let self else { return }
            if let pendingUpdate = updater.pendingUpdate {
                updatesRow.subtitle = "Version \(pendingUpdate.displayVersion) is available."
                checkForUpdatesButton.title = "Install…"
            } else {
                updatesRow.subtitle = updater.currentVersionDescription
                checkForUpdatesButton.title = "Check Now"
            }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // The user can take the app out of Open at Login in System Settings at any time; read it again.
        showOpensAtLogin()
        // Can be written from Terminal, like the style switches' keys.
        dockSwitch.state = StandaloneDockPreference.showsDock() ? .on : .off
        // Also written by `defaults write com.apple.dock springboard-glass` and the like.
        launchpadStyleSetting.refresh()
        // Sparkle's own setting, which its window's checkbox changes too.
        automaticUpdatesSwitch.state = updater.automaticallyChecksForUpdates ? .on : .off
    }

    private func showOpensAtLogin() {
        openAtLoginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

/// Opening at login, through `SMAppService.mainApp`: the app appears under Open at Login in System
/// Settings, where the user can also take it out.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "StandaloneLoginItem")
@MainActor
enum StandaloneLoginItem {
    static func setOpensAtLogin(_ opensAtLogin: Bool) {
        do {
            if opensAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            #log(.info, "Opens at login: \(opensAtLogin, privacy: .public)")
        } catch {
            #log(.error, "Could not change opening at login to \(opensAtLogin, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }
}
