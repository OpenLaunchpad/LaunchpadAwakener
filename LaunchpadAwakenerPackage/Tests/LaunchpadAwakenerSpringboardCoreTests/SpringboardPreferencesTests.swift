import CoreGraphics
import Foundation
import LaunchpadAwakenerShared
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The four style keys and the single `springboard-style` key before them. Tests read them from a temporary preferences domain, or — when they drive the
/// controller on the detached host — from this test process's own defaults; never from the development
/// machine's own `com.apple.dock`.
@Suite("Springboard preferences")
@MainActor
struct SpringboardPreferencesTests {
    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1470, height: 956),
            dockOrientation: .bottom,
            dockThickness: 59,
            notchHeight: 0,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    /// Runs `body` with an empty preferences domain of its own, removed afterwards.
    private static func withTemporaryPreferences(_ body: (UserDefaults) throws -> Void) throws {
        let suiteName = "com.MxIris.LaunchpadAwakener.Tests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }
        try body(preferences)
    }

    /// Each option with the key that switches it.
    private static let optionKeys: [(option: SpringboardStyle, key: String)] = [
        (.iOSOpeningAnimation, LaunchpadStyleIdentity.iOSOpeningAnimationKey),
        (.iOSFolders, LaunchpadStyleIdentity.iOSFoldersKey),
        (.glass, LaunchpadStyleIdentity.glassKey),
        (.iOSBadges, LaunchpadStyleIdentity.iOSBadgesKey),
    ]

    /// A value as Terminal's `defaults write` can leave it: `-bool`, `-int` or a string.
    enum StoredValue: Sendable, CustomTestStringConvertible {
        case boolean(Bool)
        case integer(Int)
        case string(String)

        var propertyListValue: Any {
            switch self {
            case .boolean(let value): value
            case .integer(let value): value
            case .string(let value): value
            }
        }

        var testDescription: String {
            switch self {
            case .boolean(let value): "-bool \(value)"
            case .integer(let value): "-int \(value)"
            case .string(let value): "\"\(value)\""
            }
        }
    }

    @Test func readsEveryOptionOffWhenNoKeyIsSet() throws {
        try Self.withTemporaryPreferences { preferences in
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
            #expect(SpringboardPreferences.style(in: preferences).isEmpty)
        }
    }

    /// One key on switches its option alone; Terminal's other spellings of true count as on too.
    @Test(arguments: 0..<4, [StoredValue.boolean(true), .integer(1), .string("YES")])
    func readsEachOptionFromItsOwnKey(optionIndex: Int, storedValue: StoredValue) throws {
        let (option, key) = Self.optionKeys[optionIndex]
        try Self.withTemporaryPreferences { preferences in
            preferences.set(storedValue.propertyListValue, forKey: key)
            #expect(SpringboardPreferences.style(in: preferences) == option)

            preferences.set(false, forKey: key)
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
    }

    /// Someone who switched the single iOS style on sees all four on, and one who wrote only some of the
    /// new keys keeps the others as the legacy key has them.
    @Test func readsAbsentKeysAsOnWhileLegacyStyleIsIOS() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            #expect(SpringboardPreferences.style(in: preferences) == .ios)

            preferences.set(true, forKey: LaunchpadStyleIdentity.glassKey)
            #expect(SpringboardPreferences.style(in: preferences) == .ios)
        }
    }

    @Test func prefersNewKeyOverLegacyStyle() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
            preferences.set(false, forKey: LaunchpadStyleIdentity.iOSFoldersKey)
            #expect(SpringboardPreferences.style(in: preferences) == [.iOSOpeningAnimation, .glass, .iOSBadges])

            // A new key on still counts when the legacy key says macOS 15's.
            preferences.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
            preferences.removeObject(forKey: LaunchpadStyleIdentity.iOSFoldersKey)
            preferences.set("launchpad", forKey: LaunchpadStyleIdentity.legacyKey)
            preferences.set(true, forKey: LaunchpadStyleIdentity.iOSBadgesKey)
            #expect(SpringboardPreferences.style(in: preferences) == .iOSBadges)
        }
    }

    @Test(arguments: [StoredValue.string("iOS"), .string("IOS"), .string("launchpad"), .string(""), .string("glass"), .boolean(true), .integer(1)])
    func ignoresLegacyValueOtherThanLowercaseIOS(value: StoredValue) throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(value.propertyListValue, forKey: LaunchpadStyleIdentity.legacyKey)
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
    }

    @Test func launchpad15IsEmptyAndIOSHoldsAllFourOptions() {
        #expect(SpringboardStyle.launchpad15.isEmpty)
        #expect(SpringboardStyle.ios == [.iOSOpeningAnimation, .iOSFolders, .glass, .iOSBadges])
        // Four distinct options, none overlapping another.
        let options = Self.optionKeys.map(\.option)
        #expect(Set(options.map(\.rawValue)).count == 4)
        #expect(options.allSatisfy { $0.rawValue.nonzeroBitCount == 1 })
    }

    @Test func describesEachOptionForTheLogs() {
        #expect(SpringboardStyle.launchpad15.description == "iOS opening animation off, iOS folders off, glass off, iOS badges off")
        #expect(SpringboardStyle.ios.description == "iOS opening animation on, iOS folders on, glass on, iOS badges on")
        #expect(SpringboardStyle([.iOSOpeningAnimation, .glass]).description == "iOS opening animation on, iOS folders off, glass on, iOS badges off")
    }

    /// A window that is never on screen, for the controller to show the springboard in.
    private final class StandInWindow: SpringboardWindow {
        let displayBounds = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let backingScaleFactor: CGFloat = 2
        let rootLayer = CALayer()
        private(set) var isOrderedIn = false

        func windowPoint(fromGlobalPoint globalPoint: CGPoint) -> CGPoint { globalPoint }
        func orderIn() { isOrderedIn = true }
        func releaseKeyFocus(returningToPreviousApplication: Bool) {}
        func orderOut() { isOrderedIn = false }
        func setPassesPointerEventsThrough(_ passesThrough: Bool) {}
    }

    /// The style a showing was opened with stays its own: switching it while the springboard shows
    /// changes only the next showing. Driven through the controller, on the detached host, whose
    /// preferences are this test process's own defaults — never the real `com.apple.dock`.
    @Test func readsStyleOncePerShow() throws {
        let host = SpringboardHostSystem.detachedHost
        let preferences = SpringboardHostSystem.preferences
        let controller = SpringboardController.shared
        host.windowFactory = { _ in StandInWindow() }
        defer {
            controller.hide(reason: "test", animated: false)
            host.windowFactory = nil
            preferences.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
            for (_, key) in Self.optionKeys {
                preferences.removeObject(forKey: key)
            }
        }

        preferences.set(LaunchpadStyleIdentity.legacyIOSValue, forKey: LaunchpadStyleIdentity.legacyKey)
        controller.show(reason: "test", animated: false)
        let firstShowing = try #require(controller.interface)
        #expect(firstShowing.style == .ios)

        // Switched to glass alone while it shows: this showing keeps all four.
        preferences.removeObject(forKey: LaunchpadStyleIdentity.legacyKey)
        for (option, key) in Self.optionKeys {
            preferences.set(option == .glass, forKey: key)
        }
        #expect(controller.interface === firstShowing)
        #expect(firstShowing.style == .ios)

        // The next showing reads the preference afresh.
        controller.hide(reason: "test", animated: false)
        controller.show(reason: "test", animated: false)
        let secondShowing = try #require(controller.interface)
        #expect(secondShowing !== firstShowing)
        #expect(secondShowing.style == .glass)
    }

    @Test func buildsLaunchpad15InterfaceUnlessToldOtherwise() {
        let interface = SpringboardInterface(layout: .empty, metrics: Self.metrics, scale: 2, rootLayer: CALayer(), applyEdit: { _ in })
        defer { interface.tearDown() }
        #expect(interface.style == .launchpad15)
    }

    @Test func sharesItsKeysWithTheDockDomain() {
        #expect(LaunchpadStyleIdentity.preferencesDomain == "com.apple.dock")
        #expect(LaunchpadStyleIdentity.iOSOpeningAnimationKey == "springboard-ios-opening-animation")
        #expect(LaunchpadStyleIdentity.iOSFoldersKey == "springboard-ios-folders")
        #expect(LaunchpadStyleIdentity.glassKey == "springboard-glass")
        #expect(LaunchpadStyleIdentity.iOSBadgesKey == "springboard-ios-badges")
        #expect(LaunchpadStyleIdentity.legacyKey == "springboard-style")
        #expect(LaunchpadStyleIdentity.legacyIOSValue == "ios")
    }

    /// GitHub's macOS runners turn Reduce Motion on (`actions/runner-images`' `configure-system.sh`), so a test
    /// of an animation would see 15's fade there instead of the animation it checks. The springboard asks its
    /// host, and the host the tests run on answers off until a test says otherwise.
    @Test("Reduce Motion is the host's: off on the test host whatever this machine says, on once a test turns it on")
    func reducesMotionIsTheHosts() {
        let host = SpringboardHostSystem.detachedHost
        defer { host.testReducesMotion = false }
        #expect(SpringboardPreferences.reducesMotion == false)
        host.testReducesMotion = true
        #expect(SpringboardPreferences.reducesMotion == true)
    }
}
