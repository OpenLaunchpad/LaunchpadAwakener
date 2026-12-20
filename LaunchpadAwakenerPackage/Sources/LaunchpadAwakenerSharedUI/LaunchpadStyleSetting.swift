import Foundation
import LaunchpadAwakenerShared
import Observation

/// The iOS style switch, as both apps' settings show it: the injected app's control panel and the
/// standalone app's settings window.
///
/// The whole effect of the switch is the `springboard-style` key it leaves in the Dock's preferences
/// domain (``LaunchpadStyleIdentity``), which the springboard reads the next time it opens. So there is
/// nothing to send anywhere; switching on writes ``LaunchpadStyleIdentity/legacyIOSValue``, switching off
/// removes the key rather than leaving a value behind in a domain that is not ours.
///
/// The key can also be written from Terminal, so the settings call ``refresh()`` each time they appear.
@Observable
@MainActor
public final class LaunchpadStyleSetting {
    /// Whether the springboard opens in the iOS style. Read as the springboard reads it: only the exact
    /// ``LaunchpadStyleIdentity/legacyIOSValue`` counts, so a value it would ignore shows as off.
    public private(set) var isIOSStyle: Bool

    @ObservationIgnored
    private let userDefaults: UserDefaults

    /// - Parameter userDefaults: the Dock's preferences domain unless a test hands in one of its own.
    public init(userDefaults: UserDefaults = LaunchpadStyleSetting.dockPreferences) {
        self.userDefaults = userDefaults
        isIOSStyle = Self.readIsIOSStyle(from: userDefaults)
    }

    /// Records the choice. Takes effect the next time the springboard opens.
    public func setIOSStyle(_ shouldUseIOSStyle: Bool) {
        if shouldUseIOSStyle {
            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
        } else {
            userDefaults.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
        }
        isIOSStyle = shouldUseIOSStyle
    }

    /// Reads the preference again, for a value changed outside the app. Only reads: a value the switch did
    /// not write stays as it is until the user moves the switch.
    public func refresh() {
        let storedIsIOSStyle = Self.readIsIOSStyle(from: userDefaults)
        // `@Observable` notifies on equal values too; the control panel refreshes every few seconds.
        if storedIsIOSStyle != isIOSStyle {
            isIOSStyle = storedIsIOSStyle
        }
    }

    /// The Dock's own domain, where macOS 15's `springboard-*` keys live.
    public nonisolated static var dockPreferences: UserDefaults {
        UserDefaults(suiteName: LaunchpadStyleIdentity.preferencesDomain) ?? .standard
    }

    private static func readIsIOSStyle(from userDefaults: UserDefaults) -> Bool {
        userDefaults.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue
    }
}
