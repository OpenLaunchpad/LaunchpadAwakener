import Foundation
import LaunchpadAwakenerShared
import Observation

/// The four style switches — iOS opening animation, iOS folders, glass, iOS badges and second hand — as
/// both apps' settings show them: the injected app's control panel and the standalone app's settings
/// window.
///
/// The whole effect of a switch is the key it leaves in the Dock's preferences domain
/// (``LaunchpadStyleIdentity``), which the springboard reads the next time it opens. So there is nothing to
/// send anywhere.
///
/// The switches are read as the springboard reads them: a key that is present is a Boolean; a key that is
/// absent reads as the single switch before these four had it, on while ``LaunchpadStyleIdentity/legacyKey``
/// holds ``LaunchpadStyleIdentity/legacyIOSValue``. The springboard's reading lives in a module this one
/// does not link, so the rule is written twice, and each side's tests pin the same table.
///
/// The first change writes all four keys as the switches then show and removes the legacy key, so the
/// migration from the single switch happens once, and only for a user who moves a switch.
///
/// The keys can also be written from Terminal, so the settings call ``refresh()`` each time they appear.
@Observable
@MainActor
public final class LaunchpadStyleSetting {
    /// The four switches, one option each.
    public struct Options: OptionSet, Sendable, Hashable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// Icons flying in and out as Launchpad opens and closes.
        public static let iOSOpeningAnimation = Options(rawValue: 1 << 0)
        /// The 3 × 3 folder panel that springs open, with its display pages and dragging rules.
        public static let iOSFolders = Options(rawValue: 1 << 1)
        /// Glass for the folder panel, the closed folder's plate and the search field.
        public static let glass = Options(rawValue: 1 << 2)
        /// The iOS badges and the Clock icon's sweeping second hand.
        public static let iOSBadges = Options(rawValue: 1 << 3)

        /// Every option with the key that holds it.
        static let keyedOptions: [(option: Options, key: String)] = [
            (.iOSOpeningAnimation, LaunchpadStyleIdentity.iOSOpeningAnimationKey),
            (.iOSFolders, LaunchpadStyleIdentity.iOSFoldersKey),
            (.glass, LaunchpadStyleIdentity.glassKey),
            (.iOSBadges, LaunchpadStyleIdentity.iOSBadgesKey),
        ]
    }

    /// The switches that are on, as the springboard would read them now, the legacy key included.
    public private(set) var options: Options

    @ObservationIgnored
    private let userDefaults: UserDefaults

    /// - Parameter userDefaults: the Dock's preferences domain unless a test hands in one of its own.
    public init(userDefaults: UserDefaults = LaunchpadStyleSetting.dockPreferences) {
        self.userDefaults = userDefaults
        options = Self.readOptions(from: userDefaults)
    }

    /// Turns one switch on or off. Takes effect the next time the springboard opens.
    ///
    /// Writes all four keys, not just this one, and removes the legacy key: with the legacy key gone, a key
    /// left absent would read as off, which is not necessarily what the switch showed. A switch turned off is
    /// written as `false` for the same reason.
    public func setEnabled(_ isEnabled: Bool, for option: Options) {
        var updatedOptions = options
        if isEnabled {
            updatedOptions.formUnion(option)
        } else {
            updatedOptions.subtract(option)
        }
        for (keyedOption, key) in Options.keyedOptions {
            userDefaults.set(updatedOptions.contains(keyedOption), forKey: key)
        }
        userDefaults.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
        options = updatedOptions
    }

    /// Reads the preferences again, for values changed outside the app. Only reads: the legacy key stays
    /// until the user moves a switch.
    public func refresh() {
        let storedOptions = Self.readOptions(from: userDefaults)
        // `@Observable` notifies on equal values too; the control panel refreshes every few seconds.
        if storedOptions != options {
            options = storedOptions
        }
    }

    /// The Dock's own domain, where macOS 15's `springboard-*` keys live.
    public nonisolated static var dockPreferences: UserDefaults {
        UserDefaults(suiteName: LaunchpadStyleIdentity.preferencesDomain) ?? .standard
    }

    private static func readOptions(from userDefaults: UserDefaults) -> Options {
        let legacyIsIOS = userDefaults.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue
        var options: Options = []
        for (option, key) in Options.keyedOptions {
            let isOn = userDefaults.object(forKey: key) == nil ? legacyIsIOS : userDefaults.bool(forKey: key)
            if isOn {
                options.insert(option)
            }
        }
        return options
    }
}
