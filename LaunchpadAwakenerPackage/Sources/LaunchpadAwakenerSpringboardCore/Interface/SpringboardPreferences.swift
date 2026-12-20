import Foundation
import LaunchpadAwakenerShared

/// How the springboard looks and moves: four options taken from the iOS style, each switched on its own,
/// macOS 15's Launchpad where it is off. Chosen by ``SpringboardPreferences/style``.
package struct SpringboardStyle: OptionSet, Sendable, Hashable, CustomStringConvertible {
    package let rawValue: Int

    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Icons flying in as the springboard opens and out as it closes, spreading with a pinch; macOS 15's
    /// whole-page zoom from 1.05 where off.
    package static let iOSOpeningAnimation = SpringboardStyle(rawValue: 1 << 0)
    /// The iOS style's folders: the 3×3 panel, its display pages of nine and its dragging rules; macOS 15's
    /// full-width panel where off.
    package static let iOSFolders = SpringboardStyle(rawValue: 1 << 1)
    /// Glass for the folder panel, the closed folder's plate and the search field; macOS 15's materials
    /// where off.
    package static let glass = SpringboardStyle(rawValue: 1 << 2)
    /// The iOS style's badges and the Clock icon's sweeping second hand; the host's badges and the Clock
    /// plug-in's own second hand where off.
    package static let iOSBadges = SpringboardStyle(rawValue: 1 << 3)

    /// macOS 15's Launchpad: every option off.
    package static let launchpad15: SpringboardStyle = []
    /// Every option on: what the single "iOS style" switch turned on.
    package static let ios: SpringboardStyle = [.iOSOpeningAnimation, .iOSFolders, .glass, .iOSBadges]

    /// "iOS opening animation on, iOS folders off, glass on, iOS badges off", for the logs.
    package var description: String {
        let namedOptions: [(option: SpringboardStyle, name: String)] = [
            (.iOSOpeningAnimation, "iOS opening animation"),
            (.iOSFolders, "iOS folders"),
            (.glass, "glass"),
            (.iOSBadges, "iOS badges"),
        ]
        return namedOptions.map { "\($0.name) \(contains($0.option) ? "on" : "off")" }.joined(separator: ", ")
    }
}

/// The fly-in's numbers as the `springboard-fly-in-*` keys leave them, read by
/// ``SpringboardPreferences/flyInConfiguration``.
package struct SpringboardFlyInPreferences: Equatable, Sendable {
    /// A key that was set but not taken.
    package struct IgnoredKey: Equatable, Sendable {
        /// The whole key, `springboard-fly-in-start-scale`.
        package let key: String
        /// Why it was passed over: `0.5 is outside 1…20`.
        package let reason: String

        /// "Ignored springboard-fly-in-start-scale: 0.5 is outside 1…20", for the logs.
        package var logDescription: String {
            "Ignored \(key): \(reason)"
        }
    }

    /// The numbers the next showing flies with.
    package let configuration: SpringboardFlyIn.Configuration
    /// The keys that were set but not taken, in the order of ``SpringboardFlyIn/Configuration/parameters``.
    package let ignoredKeys: [IgnoredKey]

    /// What the springboard's "Shown" line adds: `, fly-in start-scale 2, exit-blur 4` when some number
    /// differs from standard, nothing otherwise.
    package var shownLogSuffix: String {
        configuration.differencesFromStandardDescription.map { ", fly-in \($0)" } ?? ""
    }
}

/// The Dock preferences macOS 15's Launchpad read, for example
/// `defaults write com.apple.dock springboard-columns -int 8` followed by `killall Dock`.
///
/// Read from the host's ``SpringboardHost/preferences``: the `com.apple.dock` domain in the Dock and in the
/// standalone app alike. Rows and columns are clamped to 2…100 as 15 clamped them (`sub_100008170`).
package enum SpringboardPreferences {
    package static var rowCount: Int {
        clampedGridCount(forKey: "springboard-rows", defaultCount: 5)
    }

    package static var columnCount: Int {
        clampedGridCount(forKey: "springboard-columns", defaultCount: 7)
    }

    package static var itemsPerPage: Int {
        rowCount * columnCount
    }

    /// `springboard-zoom-style`: 0 widens only the side margins on wide screens, 1 only the top,
    /// 2 also the bottom.
    package static var zoomStyle: Int {
        SpringboardHostSystem.preferences.integer(forKey: "springboard-zoom-style")
    }

    /// `springboard-page-duration`, in seconds; 0.5 unless set.
    package static var pageAnimationDuration: CFTimeInterval {
        let duration = SpringboardHostSystem.preferences.double(forKey: "springboard-page-duration")
        return duration > 0 ? duration : 0.5
    }

    /// `springboard-reverse-scroll-gesture`: whether content moves with the fingers. On unless set.
    package static var reversesScrollGesture: Bool {
        SpringboardHostSystem.preferences.object(forKey: "springboard-reverse-scroll-gesture") as? Bool ?? true
    }

    /// `springboard-show-duration` and `springboard-hide-duration`, in seconds; 0.25 unless set.
    package static var showAnimationDuration: CFTimeInterval {
        positiveDuration(forKey: "springboard-show-duration") ?? 0.25
    }

    package static var hideAnimationDuration: CFTimeInterval {
        positiveDuration(forKey: "springboard-hide-duration") ?? 0.25
    }

    /// Accessibility's Reduce Motion: 15 then faded without scaling. Asked of the host, which reads the system's
    /// setting (``systemReducesMotion``) where the springboard really shows.
    @MainActor
    package static var reducesMotion: Bool {
        SpringboardHostSystem.host.reducesMotion
    }

    /// The system's Reduce Motion setting.
    package static var systemReducesMotion: Bool {
        CFPreferencesCopyAppValue("reduceMotion" as CFString, "com.apple.universalaccess" as CFString) as? Bool ?? false
    }

    /// Whether Spotlight has stopped answering the pinch itself. Only then does the Dock take it over —
    /// otherwise both would open together. `defaults write com.apple.spotlight trackpadAppBrowseEnabled -bool NO`
    /// turns Spotlight's off.
    package static var isSpotlightPinchDisabled: Bool {
        CFPreferencesCopyAppValue("trackpadAppBrowseEnabled" as CFString, "com.apple.spotlight" as CFString) as? Bool == false
    }

    private static func positiveDuration(forKey key: String) -> CFTimeInterval? {
        let duration = SpringboardHostSystem.preferences.double(forKey: key)
        return duration > 0 ? duration : nil
    }

    /// `springboard-background`: `glass` puts the Dock's own Liquid Glass behind the pages; anything else,
    /// or nothing, macOS 15's blurred wallpaper. Not one of macOS 15's keys; read each time the springboard
    /// opens.
    static var backgroundStyle: SpringboardBackground.Style {
        SpringboardHostSystem.preferences.string(forKey: "springboard-background").flatMap(SpringboardBackground.Style.init(rawValue:)) ?? .wallpaper
    }

    /// `springboard-glass-variant`: which of the Dock's glasses the glass background uses — 0 the Dock's
    /// own, 2 the same without foreground effects, 4 the Command-Tab switcher's. 0 unless set. Not one of
    /// macOS 15's keys; read each time the springboard opens.
    package static var glassVariant: Int {
        SpringboardHostSystem.preferences.integer(forKey: "springboard-glass-variant")
    }

    /// The four style switches, `springboard-ios-opening-animation`, `springboard-ios-folders`,
    /// `springboard-glass` and `springboard-ios-badges` (``LaunchpadStyleIdentity``). Not macOS 15's keys;
    /// read once each time the springboard opens, and kept by that showing.
    package static var style: SpringboardStyle {
        style(in: SpringboardHostSystem.preferences)
    }

    /// Each option as its own key has it — any spelling `bool(forKey:)` takes as true, such as Terminal's
    /// `-bool YES`, `-int 1` or `YES`, is on. A key that is absent reads as the single switch before the
    /// four has it: on while `springboard-style` is exactly `ios`, off otherwise. So someone who switched
    /// the iOS style on sees all four on until the settings write the four keys and remove the old one.
    static func style(in preferences: UserDefaults) -> SpringboardStyle {
        let legacyIsIOS = preferences.string(forKey: LaunchpadStyleIdentity.legacyKey) == LaunchpadStyleIdentity.legacyIOSValue
        func isOn(_ key: String) -> Bool {
            preferences.object(forKey: key) == nil ? legacyIsIOS : preferences.bool(forKey: key)
        }
        var style: SpringboardStyle = []
        if isOn(LaunchpadStyleIdentity.iOSOpeningAnimationKey) { style.insert(.iOSOpeningAnimation) }
        if isOn(LaunchpadStyleIdentity.iOSFoldersKey) { style.insert(.iOSFolders) }
        if isOn(LaunchpadStyleIdentity.glassKey) { style.insert(.glass) }
        if isOn(LaunchpadStyleIdentity.iOSBadgesKey) { style.insert(.iOSBadges) }
        return style
    }

    /// The iOS opening animation's numbers: ``SpringboardFlyIn/Configuration/standard`` with whatever the
    /// `springboard-fly-in-*` keys (``SpringboardFlyIn/Configuration/parameters``) override. Not macOS 15's
    /// keys; read once each time the springboard opens, and kept by that showing.
    package static var flyInConfiguration: SpringboardFlyInPreferences {
        flyInConfiguration(in: SpringboardHostSystem.preferences)
    }

    /// Each key as Terminal's `defaults write` may leave it — `-float 2.5`, `-int 3` or the string `2.5` —
    /// taken when it is a finite number within its parameter's range. Any other value is passed over, with
    /// the reason, and the number stays standard; the other keys count all the same.
    static func flyInConfiguration(in preferences: UserDefaults) -> SpringboardFlyInPreferences {
        var configuration = SpringboardFlyIn.Configuration.standard
        var ignoredKeys: [SpringboardFlyInPreferences.IgnoredKey] = []
        for parameter in SpringboardFlyIn.Configuration.parameters {
            guard let storedValue = preferences.object(forKey: parameter.key) else { continue }
            switch flyInNumber(from: storedValue, range: parameter.range) {
            case .success(let value):
                parameter.setValue(value, in: &configuration)
            case .failure(let rejection):
                ignoredKeys.append(SpringboardFlyInPreferences.IgnoredKey(key: parameter.key, reason: rejection.reason))
            }
        }
        return SpringboardFlyInPreferences(configuration: configuration, ignoredKeys: ignoredKeys)
    }

    /// Why a `springboard-fly-in-*` value was not taken.
    private struct FlyInValueRejection: Error {
        let reason: String
    }

    /// The number `storedValue` holds, if it is a finite one within `range`.
    private static func flyInNumber(from storedValue: Any, range: ClosedRange<Double>) -> Result<Double, FlyInValueRejection> {
        let value: Double
        switch storedValue {
        case let number as NSNumber:
            // `-bool YES` is an NSNumber too.
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return .failure(FlyInValueRejection(reason: "a boolean is not a number"))
            }
            value = number.doubleValue
        case let string as String:
            guard let parsedValue = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return .failure(FlyInValueRejection(reason: "\"\(string)\" is not a number"))
            }
            value = parsedValue
        default:
            return .failure(FlyInValueRejection(reason: "a value of type \(propertyListTypeName(of: storedValue)) is not a number"))
        }
        let valueDescription = SpringboardFlyIn.Configuration.logDescription(of: value)
        guard value.isFinite else {
            return .failure(FlyInValueRejection(reason: "\(valueDescription) is not a finite number"))
        }
        guard range.contains(value) else {
            let lowerBound = SpringboardFlyIn.Configuration.logDescription(of: range.lowerBound)
            let upperBound = SpringboardFlyIn.Configuration.logDescription(of: range.upperBound)
            return .failure(FlyInValueRejection(reason: "\(valueDescription) is outside \(lowerBound)…\(upperBound)"))
        }
        return .success(value)
    }

    /// The `defaults` name of a property list value's type, for the logs.
    private static func propertyListTypeName(of value: Any) -> String {
        switch value {
        case is Data: "data"
        case is Date: "date"
        case is [Any]: "array"
        case is [String: Any]: "dictionary"
        default: String(describing: type(of: value))
        }
    }

    /// Where Clock's Dock tile plug-in reads its preferences: it calls `+[NSUserDefaults standardUserDefaults]`,
    /// and macOS 26 and 27 load Apple's plug-ins into the Dock's `com.apple.dock.extra` service, whose standard
    /// defaults are that domain (and the global one). macOS 15 loaded them into the Dock, `com.apple.dock`.
    static let clockPreferencesDomain = "com.apple.dock.extra"

    /// The Clock plug-in's preferences, for ``showsClockSecondHand(style:in:)``.
    package static var clockPreferences: UserDefaults? {
        UserDefaults(suiteName: clockPreferencesDomain)
    }

    /// `com.apple.clock.docktile.showSecondHand`, which Clock's plug-in reads before each redraw: whether its icon
    /// shows a second hand, redrawn each second. Off unless set, as in the plug-in. It is read only without the
    /// iOS badges option, whatever the other options; with it the second hand sweeps over the icon instead and is
    /// never drawn into it, redrawing it each second costs too much for a hand that is to sweep.
    /// `defaults write com.apple.dock.extra com.apple.clock.docktile.showSecondHand -bool YES` turns it on.
    static func showsClockSecondHand(style: SpringboardStyle, in preferences: UserDefaults) -> Bool {
        !style.contains(.iOSBadges) && preferences.bool(forKey: "com.apple.clock.docktile.showSecondHand")
    }

    /// `springboard-edit-group-title`: whether clicking an open folder's title renames it. On unless set.
    package static var allowsRenamingFolders: Bool {
        SpringboardHostSystem.preferences.object(forKey: "springboard-edit-group-title") as? Bool ?? true
    }

    private static func clampedGridCount(forKey key: String, defaultCount: Int) -> Int {
        guard SpringboardHostSystem.preferences.object(forKey: key) != nil else { return defaultCount }
        return min(max(SpringboardHostSystem.preferences.integer(forKey: key), 2), 100)
    }
}
