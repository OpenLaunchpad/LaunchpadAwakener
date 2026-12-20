import Foundation
import LaunchpadAwakenerShared
import Observation
import Testing
@testable import LaunchpadAwakenerSharedUI

/// The four style switches both apps show: iOS opening animation, iOS folders, glass, iOS badges and
/// second hand.
///
/// What the switches do is the preferences they leave behind, since that is all the Dock and the standalone
/// app read when Launchpad next opens. These tests watch those preferences, in a domain of their own: the
/// real `com.apple.dock` would carry the developer's own choice into the test, and the test into their Dock.
///
/// The reading rules are the springboard's (`SpringboardPreferencesTests` pins the same table there): a key
/// that is present is read as a Boolean; a key that is absent reads as on while the single switch before
/// these four, `springboard-style`, holds `ios`.
@Suite("The style switches")
@MainActor
struct LaunchpadStyleSettingTests {
    private static let everySwitch: LaunchpadStyleSetting.Options = [.iOSOpeningAnimation, .iOSFolders, .glass, .iOSBadges]

    private static let fourKeys = [
        LaunchpadStyleIdentity.iOSOpeningAnimationKey,
        LaunchpadStyleIdentity.iOSFoldersKey,
        LaunchpadStyleIdentity.glassKey,
        LaunchpadStyleIdentity.iOSBadgesKey,
    ]

    private func withPreferences<Result>(_ body: (UserDefaults) throws -> Result) rethrows -> Result {
        let suiteName = "com.MxIris.LaunchpadAwakener.Tests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        return try body(userDefaults)
    }

    @Test("a Mac that has never been asked keeps macOS 15's style: every switch off, nothing written")
    func isOffByDefault() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            #expect(setting.options.isEmpty)
            for key in Self.fourKeys + [LaunchpadStyleIdentity.legacyKey] {
                #expect(userDefaults.object(forKey: key) == nil)
            }
        }
    }

    @Test("each switch reads its own key as a Boolean, however Terminal wrote it")
    func readsFourSwitchesFromTheirKeys() {
        withPreferences { userDefaults in
            userDefaults.set(true, forKey: LaunchpadStyleIdentity.iOSOpeningAnimationKey)
            userDefaults.set(false, forKey: LaunchpadStyleIdentity.iOSFoldersKey)
            // `defaults write … -int 1` and `… -string YES` count as on, as `bool(forKey:)` reads them.
            userDefaults.set(1, forKey: LaunchpadStyleIdentity.glassKey)
            userDefaults.set("YES", forKey: LaunchpadStyleIdentity.iOSBadgesKey)

            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            #expect(setting.options == [.iOSOpeningAnimation, .glass, .iOSBadges])
        }
    }

    @Test("springboard-style = ios with no new key reads as all four on, and a new key that is present wins over it")
    func readsLegacyIOSValueAsAllFourOn() {
        withPreferences { userDefaults in
            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            #expect(LaunchpadStyleSetting(userDefaults: userDefaults).options == Self.everySwitch)

            userDefaults.set(false, forKey: LaunchpadStyleIdentity.glassKey)
            #expect(LaunchpadStyleSetting(userDefaults: userDefaults).options == [.iOSOpeningAnimation, .iOSFolders, .iOSBadges])
        }
    }

    @Test("a legacy value the springboard does not take as the iOS style reads as every switch off")
    func readsUnknownLegacyValueAsOff() {
        withPreferences { userDefaults in
            userDefaults.set("IOS", forKey: LaunchpadStyleIdentity.legacyKey)

            #expect(LaunchpadStyleSetting(userDefaults: userDefaults).options.isEmpty)
        }
    }

    @Test("the first change writes all four keys as shown, with this change, and removes springboard-style")
    func firstChangeWritesAllFourKeysAndRemovesLegacyKey() {
        withPreferences { userDefaults in
            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            setting.setEnabled(false, for: .glass)

            #expect(setting.options == [.iOSOpeningAnimation, .iOSFolders, .iOSBadges])
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.legacyKey) == nil)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.iOSOpeningAnimationKey) as? Bool == true)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.iOSFoldersKey) as? Bool == true)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.glassKey) as? Bool == false)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.iOSBadgesKey) as? Bool == true)
            // A fresh read, as the springboard's next opening makes, sees the same.
            #expect(LaunchpadStyleSetting(userDefaults: userDefaults).options == setting.options)
        }
    }

    @Test("switches turned off are written as false rather than removed: with the legacy key gone, false is the choice")
    func writesFalseForSwitchesTurnedOff() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            setting.setEnabled(true, for: .iOSBadges)
            #expect(setting.options == [.iOSBadges])
            setting.setEnabled(false, for: .iOSBadges)

            #expect(setting.options.isEmpty)
            for key in Self.fourKeys {
                #expect(userDefaults.object(forKey: key) as? Bool == false)
            }
            // Turning everything off must not fall back to a legacy `ios` written later from Terminal.
            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            #expect(LaunchpadStyleSetting(userDefaults: userDefaults).options.isEmpty)
        }
    }

    @Test("values written in Terminal show the next time the settings appear")
    func refreshReadsBackValuesChangedInTerminal() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            userDefaults.set(true, forKey: LaunchpadStyleIdentity.glassKey)
            setting.refresh()
            #expect(setting.options == [.glass])

            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            setting.refresh()
            #expect(setting.options == Self.everySwitch)

            userDefaults.removeObject(forKey: LaunchpadStyleIdentity.glassKey)
            userDefaults.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
            setting.refresh()
            #expect(setting.options.isEmpty)
        }
    }

    @Test("reading back writes nothing: the legacy key stays until the user moves a switch")
    func refreshDoesNotWrite() {
        withPreferences { userDefaults in
            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            setting.refresh()

            #expect(userDefaults.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue)
            for key in Self.fourKeys {
                #expect(userDefaults.object(forKey: key) == nil)
            }
        }
    }

    @Test("reading back the same values does not notify observers: the control panel refreshes every few seconds")
    func refreshLeavesOptionsAloneWhenNothingChanged() {
        withPreferences { userDefaults in
            userDefaults.set(true, forKey: LaunchpadStyleIdentity.iOSFoldersKey)
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)
            nonisolated(unsafe) var didNotify = false
            withObservationTracking {
                _ = setting.options
            } onChange: {
                didNotify = true
            }

            setting.refresh()

            #expect(!didNotify)
        }
    }
}
