import CoreGraphics
import Foundation
import LaunchpadAwakenerShared
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The `springboard-style` key. Tests read it from a temporary preferences domain, or — when they drive the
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

    @Test func readsLaunchpad15StyleWhenKeyIsMissing() throws {
        try Self.withTemporaryPreferences { preferences in
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
    }

    @Test func readsIOSStyleWhenKeyIsIOS() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(LaunchpadStyleIdentity.iOSValue, forKey: LaunchpadStyleIdentity.key)
            #expect(SpringboardPreferences.style(in: preferences) == .ios)
        }
    }

    @Test(arguments: ["iOS", "IOS", "launchpad", "", "glass"])
    func treatsUnknownValueAsLaunchpad15(value: String) throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(value, forKey: LaunchpadStyleIdentity.key)
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
    }

    @Test func treatsNonStringValueAsLaunchpad15() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(true, forKey: LaunchpadStyleIdentity.key)
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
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
            preferences.removeObject(forKey: LaunchpadStyleIdentity.key)
        }

        preferences.set(LaunchpadStyleIdentity.iOSValue, forKey: LaunchpadStyleIdentity.key)
        controller.show(reason: "test", animated: false)
        let firstShowing = try #require(controller.interface)
        #expect(firstShowing.style == .ios)

        // Switched back while it shows: this showing keeps the iOS style.
        preferences.removeObject(forKey: LaunchpadStyleIdentity.key)
        #expect(controller.interface === firstShowing)
        #expect(firstShowing.style == .ios)

        // The next showing reads the preference afresh.
        controller.hide(reason: "test", animated: false)
        controller.show(reason: "test", animated: false)
        let secondShowing = try #require(controller.interface)
        #expect(secondShowing !== firstShowing)
        #expect(secondShowing.style == .launchpad15)
    }

    @Test func buildsLaunchpad15InterfaceUnlessToldOtherwise() {
        let interface = SpringboardInterface(layout: .empty, metrics: Self.metrics, scale: 2, rootLayer: CALayer(), applyEdit: { _ in })
        defer { interface.tearDown() }
        #expect(interface.style == .launchpad15)
    }

    @Test func sharesItsKeyWithTheDockDomain() {
        #expect(LaunchpadStyleIdentity.preferencesDomain == "com.apple.dock")
        #expect(LaunchpadStyleIdentity.key == "springboard-style")
        #expect(LaunchpadStyleIdentity.iOSValue == "ios")
    }
}
