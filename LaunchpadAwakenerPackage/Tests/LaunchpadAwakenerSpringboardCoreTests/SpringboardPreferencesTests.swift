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

// MARK: - The fly-in's numbers

extension SpringboardPreferencesTests {
    /// The table in the proposal "飞入动画的参数可在运行时调": each field, its key's name, its range and its
    /// standard value, in order.
    private static let proposedFlyInParameters: [(field: PartialKeyPath<SpringboardFlyIn.Configuration>, name: String, range: ClosedRange<Double>, standardValue: Double)] = [
        (\.startScale, "start-scale", 1 ... 20, 3),
        (\.spreadFactor, "spread-factor", 0 ... 5, 0.7),
        (\.centerRaise, "center-raise", -500 ... 500, 16),
        (\.eyeDistance, "eye-distance", 100 ... 100_000, 5082.2),
        (\.spreadResponse, "spread-response", 0.01 ... 5, 0.36),
        (\.spreadDampingRatio, "spread-damping-ratio", 0.05 ... 1, 1),
        (\.depthResponse, "depth-response", 0.01 ... 5, 0.42),
        (\.depthResponseGrowth, "depth-response-growth", 0 ... 5, 1 / 1.4),
        (\.depthDampingRatio, "depth-damping-ratio", 0.05 ... 1, 0.82),
        (\.minimumExitDepthResponse, "minimum-exit-depth-response", 0.01 ... 5, 0.12),
        (\.referenceRadius, "reference-radius", 1 ... 10000, 666),
        (\.exitScale, "exit-scale", 1 ... 20, 2),
        (\.entranceBlurRadius, "entrance-blur", 0 ... 100, 6),
        (\.exitBlurRadius, "exit-blur", 0 ... 100, 10),
    ]

    private static let startScaleKey = "springboard-fly-in-start-scale"
    private static let spreadFactorKey = "springboard-fly-in-spread-factor"

    /// A value a `springboard-fly-in-*` key may hold, as `defaults write` or a mistake can leave it.
    enum FlyInStoredValue: Sendable, CustomTestStringConvertible {
        case double(Double)
        case integer(Int)
        case string(String)
        case boolean(Bool)
        case data
        case array

        var propertyListValue: Any {
            switch self {
            case .double(let value): value
            case .integer(let value): value
            case .string(let value): value
            case .boolean(let value): value
            case .data: Data([1, 2])
            case .array: [2.5]
            }
        }

        var testDescription: String {
            switch self {
            case .double(let value): "-float \(value)"
            case .integer(let value): "-int \(value)"
            case .string(let value): "\"\(value)\""
            case .boolean(let value): "-bool \(value)"
            case .data: "-data 0102"
            case .array: "-array 2.5"
            }
        }
    }

    @Test func flyInParameterTableMatchesTheProposal() {
        let parameters = SpringboardFlyIn.Configuration.parameters
        #expect(parameters.count == Self.proposedFlyInParameters.count)
        for (parameter, proposed) in zip(parameters, Self.proposedFlyInParameters) {
            #expect(parameter.field == proposed.field, "\(parameter.name)")
            #expect(parameter.name == proposed.name)
            #expect(parameter.key == "springboard-fly-in-\(proposed.name)")
            #expect(parameter.range == proposed.range, "\(parameter.name)")
            #expect(abs(parameter.value(in: .standard) - proposed.standardValue) < 1e-9, "\(parameter.name)")
            // The standard value is one the key itself could set.
            #expect(parameter.range.contains(parameter.value(in: .standard)), "\(parameter.name)")
        }
        // Every field of the configuration has a key, and no field two.
        #expect(Set(parameters.map(\.field)).count == 14)
        #expect(Set(parameters.map(\.name)).count == 14)
    }

    @Test func readsStandardFlyInWhenNoKeyIsSet() throws {
        try Self.withTemporaryPreferences { preferences in
            let reading = SpringboardPreferences.flyInConfiguration(in: preferences)
            #expect(reading.configuration == .standard)
            #expect(reading.ignoredKeys.isEmpty)
            #expect(reading.shownLogSuffix == "")
        }
    }

    /// Each key changes its own number and no other.
    @Test(arguments: 0 ..< 14)
    func eachFlyInKeyChangesItsNumberAlone(parameterIndex: Int) throws {
        let parameter = SpringboardFlyIn.Configuration.parameters[parameterIndex]
        let value = parameter.range.lowerBound + (parameter.range.upperBound - parameter.range.lowerBound) * 0.37
        try Self.withTemporaryPreferences { preferences in
            preferences.set(value, forKey: parameter.key)
            let reading = SpringboardPreferences.flyInConfiguration(in: preferences)
            var expected = SpringboardFlyIn.Configuration.standard
            parameter.setValue(value, in: &expected)
            #expect(reading.configuration == expected)
            #expect(reading.configuration != .standard)
            #expect(reading.ignoredKeys.isEmpty)
        }
    }

    /// `-float`, `-int` and a string that reads as a number all count.
    @Test(arguments: [
        (FlyInStoredValue.double(2.5), 2.5),
        (.integer(2), 2),
        (.string("2.5"), 2.5),
        (.string(" 4 "), 4),
    ])
    func takesEveryNumberSpelling(storedValue: FlyInStoredValue, expectedScale: Double) throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(storedValue.propertyListValue, forKey: Self.startScaleKey)
            let reading = SpringboardPreferences.flyInConfiguration(in: preferences)
            #expect(reading.configuration.startScale == CGFloat(expectedScale))
            #expect(reading.ignoredKeys.isEmpty)
        }
    }

    /// A range's own ends are taken.
    @Test(arguments: 0 ..< 14)
    func takesTheEndsOfEachRange(parameterIndex: Int) throws {
        let parameter = SpringboardFlyIn.Configuration.parameters[parameterIndex]
        try Self.withTemporaryPreferences { preferences in
            for end in [parameter.range.lowerBound, parameter.range.upperBound] {
                preferences.set(end, forKey: parameter.key)
                let reading = SpringboardPreferences.flyInConfiguration(in: preferences)
                #expect(abs(parameter.value(in: reading.configuration) - end) < 1e-9, "\(parameter.name) \(end)")
                #expect(reading.ignoredKeys.isEmpty)
            }
        }
    }

    /// A value out of range, not finite or not a number leaves its number standard and says why; another
    /// key set alongside still counts.
    @Test(arguments: [
        (FlyInStoredValue.double(0.5), "0.5 is outside 1…20"),
        (.double(21), "21 is outside 1…20"),
        (.integer(0), "0 is outside 1…20"),
        (.string("25"), "25 is outside 1…20"),
        (.double(.nan), "nan is not a finite number"),
        (.double(.infinity), "inf is not a finite number"),
        (.string("nan"), "nan is not a finite number"),
        (.string("-inf"), "-inf is not a finite number"),
        (.string("large"), "\"large\" is not a number"),
        (.string(""), "\"\" is not a number"),
        (.boolean(true), "a boolean is not a number"),
        (.data, "a value of type data is not a number"),
        (.array, "a value of type array is not a number"),
    ])
    func ignoresValueThatIsNotATakenNumber(storedValue: FlyInStoredValue, expectedReason: String) throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(storedValue.propertyListValue, forKey: Self.startScaleKey)
            preferences.set(0.5, forKey: Self.spreadFactorKey)
            let reading = SpringboardPreferences.flyInConfiguration(in: preferences)

            var expected = SpringboardFlyIn.Configuration.standard
            expected.spreadFactor = 0.5
            #expect(reading.configuration == expected)
            #expect(reading.ignoredKeys == [SpringboardFlyInPreferences.IgnoredKey(key: Self.startScaleKey, reason: expectedReason)])
            #expect(reading.ignoredKeys.first?.logDescription == "Ignored springboard-fly-in-start-scale: \(expectedReason)")
        }
    }

    /// The "Shown" line lists only the numbers that differ from standard, by their keys' names; a key set
    /// to the standard value is not listed.
    @Test func logsOnlyTheNumbersThatDiffer() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(4.0, forKey: "springboard-fly-in-exit-blur")
            preferences.set(2, forKey: Self.startScaleKey)
            preferences.set(5082.2, forKey: "springboard-fly-in-eye-distance")
            let reading = SpringboardPreferences.flyInConfiguration(in: preferences)
            #expect(reading.configuration.differencesFromStandardDescription == "start-scale 2, exit-blur 4")
            #expect(reading.shownLogSuffix == ", fly-in start-scale 2, exit-blur 4")
        }
        #expect(SpringboardFlyIn.Configuration.standard.differencesFromStandardDescription == nil)
    }

    /// The numbers a showing opened with stay its own: changing a key while the springboard shows changes
    /// only the next showing. Driven through the controller on the detached host, whose preferences are
    /// this test process's own defaults — never the real `com.apple.dock`.
    @Test func readsFlyInConfigurationOncePerShow() throws {
        let host = SpringboardHostSystem.detachedHost
        let preferences = SpringboardHostSystem.preferences
        let controller = SpringboardController.shared
        host.windowFactory = { _ in StandInWindow() }
        defer {
            controller.hide(reason: "test", animated: false)
            host.windowFactory = nil
            preferences.removeObject(forKey: Self.startScaleKey)
        }

        preferences.set(2.0, forKey: Self.startScaleKey)
        controller.show(reason: "test", animated: false)
        let firstShowing = try #require(controller.interface)
        #expect(firstShowing.flyInConfiguration.startScale == 2)

        // Changed while it shows: this showing keeps 2.
        preferences.set(5.0, forKey: Self.startScaleKey)
        #expect(controller.interface === firstShowing)
        #expect(firstShowing.flyInConfiguration.startScale == 2)

        // The next showing reads the key afresh, and one removed goes back to standard.
        controller.hide(reason: "test", animated: false)
        controller.show(reason: "test", animated: false)
        let secondShowing = try #require(controller.interface)
        #expect(secondShowing !== firstShowing)
        #expect(secondShowing.flyInConfiguration.startScale == 5)

        preferences.removeObject(forKey: Self.startScaleKey)
        controller.hide(reason: "test", animated: false)
        controller.show(reason: "test", animated: false)
        let thirdShowing = try #require(controller.interface)
        #expect(thirdShowing.flyInConfiguration == .standard)
    }
}
