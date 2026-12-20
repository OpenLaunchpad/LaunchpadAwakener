import Foundation
import LaunchpadAwakenerShared
import Testing
@testable import LaunchpadAwakenerSharedUI

/// The iOS style switch both apps show.
///
/// What the switch does is the preference it leaves behind, since that is all the Dock and the standalone
/// app read when Launchpad next opens. These tests watch that preference, in a domain of their own: the
/// real `com.apple.dock` would carry the developer's own choice into the test, and the test into their Dock.
@Suite("The iOS style switch")
@MainActor
struct LaunchpadStyleSettingTests {
    private func withPreferences<Result>(_ body: (UserDefaults) throws -> Result) rethrows -> Result {
        let suiteName = "com.MxIris.LaunchpadAwakener.Tests.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        return try body(userDefaults)
    }

    @Test("a Mac that has never been asked keeps macOS 15's style")
    func isOffByDefault() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            #expect(!setting.isIOSStyle)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.legacyKey) == nil)
        }
    }

    @Test("switching on writes the iOS value under springboard-style")
    func writesIOSValueWhenSwitchedOn() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            setting.setIOSStyle(true)

            #expect(setting.isIOSStyle)
            #expect(userDefaults.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue)
        }
    }

    @Test("switching off removes the key rather than leaving a value in the Dock's preferences")
    func removesKeyWhenSwitchedOff() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)
            setting.setIOSStyle(true)

            setting.setIOSStyle(false)

            #expect(!setting.isIOSStyle)
            #expect(userDefaults.object(forKey: LaunchpadStyleIdentity.legacyKey) == nil)
        }
    }

    @Test("a value written in Terminal shows the next time the settings appear")
    func readsBackValueChangedInTerminal() {
        withPreferences { userDefaults in
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            userDefaults.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            setting.refresh()
            #expect(setting.isIOSStyle)

            userDefaults.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
            setting.refresh()
            #expect(!setting.isIOSStyle)
        }
    }

    @Test("a value the springboard does not take as the iOS style reads as off, as the springboard reads it")
    func readsUnknownValueAsOff() {
        withPreferences { userDefaults in
            userDefaults.set("IOS", forKey: LaunchpadStyleIdentity.legacyKey)

            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            #expect(!setting.isIOSStyle)
        }
    }

    @Test("reading back does not touch a value it did not write")
    func refreshingLeavesTheStoredValueAlone() {
        withPreferences { userDefaults in
            userDefaults.set("IOS", forKey: LaunchpadStyleIdentity.legacyKey)
            let setting = LaunchpadStyleSetting(userDefaults: userDefaults)

            setting.refresh()

            #expect(userDefaults.string(forKey: LaunchpadStyleIdentity.legacyKey) == "IOS")
        }
    }
}
