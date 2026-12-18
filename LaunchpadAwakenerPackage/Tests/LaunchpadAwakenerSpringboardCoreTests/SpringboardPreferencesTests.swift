import CoreGraphics
import Foundation
import LaunchpadAwakenerShared
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The `springboard-style` key, read from a temporary preferences domain rather than the development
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

    /// The style a showing was opened with stays its own: switching it while the springboard shows
    /// changes only the next showing.
    @Test func readsStyleOncePerShow() throws {
        try Self.withTemporaryPreferences { preferences in
            preferences.set(LaunchpadStyleIdentity.iOSValue, forKey: LaunchpadStyleIdentity.key)
            let interface = SpringboardInterface(
                layout: .empty,
                metrics: Self.metrics,
                scale: 2,
                rootLayer: CALayer(),
                style: SpringboardPreferences.style(in: preferences),
                applyEdit: { _ in }
            )
            defer { interface.tearDown() }
            #expect(interface.style == .ios)

            preferences.removeObject(forKey: LaunchpadStyleIdentity.key)
            #expect(interface.style == .ios)
            #expect(SpringboardPreferences.style(in: preferences) == .launchpad15)
        }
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
