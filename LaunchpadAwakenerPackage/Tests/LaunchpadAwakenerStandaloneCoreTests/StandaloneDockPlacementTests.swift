import AppKit
import LaunchpadAwakenerSpringboardCore
@testable import LaunchpadAwakenerStandaloneCore
import Testing

/// Where the standalone window sits against the Dock, and what follows from it.
@Suite("Standalone Dock placement")
struct StandaloneDockPlacementTests {
    @Test("with the switch off the window covers the Dock, whether or not the Dock hides itself", arguments: [false, true])
    func switchedOff(dockHidesAutomatically: Bool) {
        let placement = StandaloneDockPlacement(showsDock: false, dockHidesAutomatically: dockHidesAutomatically, canHideMenuBar: true)
        #expect(placement == .covered)
        #expect(placement.windowLevel.rawValue == 27)
        #expect(!placement.reservesDockRoom)
        #expect(!placement.hidesMenuBar)
    }

    @Test("with the switch on the window goes right below the Dock, leaves it its room and takes the menu bar away")
    func switchedOn() {
        let placement = StandaloneDockPlacement(showsDock: true, dockHidesAutomatically: false, canHideMenuBar: true)
        #expect(placement == .visible)
        #expect(placement.windowLevel.rawValue == 19)
        #expect(placement.reservesDockRoom)
        #expect(placement.hidesMenuBar)
    }

    @Test("a Dock that hides itself is left no room, but still comes out above the window")
    func switchedOnWithADockThatHidesItself() {
        let placement = StandaloneDockPlacement(showsDock: true, dockHidesAutomatically: true, canHideMenuBar: true)
        #expect(placement == .revealedAtEdge)
        #expect(placement.windowLevel.rawValue == 19)
        #expect(!placement.reservesDockRoom)
        #expect(placement.hidesMenuBar)
    }

    @Test("where the menu bar cannot be taken away the window covers everything, whatever the switch says", arguments: [false, true])
    func withoutAWayToHideTheMenuBar(dockHidesAutomatically: Bool) {
        let placement = StandaloneDockPlacement(showsDock: true, dockHidesAutomatically: dockHidesAutomatically, canHideMenuBar: false)
        #expect(placement == .covered)
    }

    @Test(
        "the Dock slides away while a folder is open, unless the window covers it",
        arguments: [
            (StandaloneDockPlacement.visible, SpringboardDockVisibility.hidden, true),
            (.revealedAtEdge, .hidden, true),
            (.covered, .hidden, false),
            (.visible, .keptVisible, false),
            (.visible, .unchanged, false),
            (.revealedAtEdge, .keptVisible, false),
        ]
    )
    func openFolder(placement: StandaloneDockPlacement, visibility: SpringboardDockVisibility, hidesDock: Bool) {
        let expectedOptions: NSApplication.PresentationOptions = hidesDock ? [.hideDock] : []
        #expect(placement.presentationOptions(for: visibility) == expectedOptions)
    }

    @Test(
        "opening the app again hides a springboard whose Dock can be clicked, and shows one that is away",
        arguments: [
            (StandaloneDockPlacement.visible, true, true),
            (.revealedAtEdge, true, true),
            (.covered, true, false),
            (.visible, false, false),
            (.covered, false, false),
        ]
    )
    func reopening(placement: StandaloneDockPlacement, isVisible: Bool, hides: Bool) {
        #expect(placement.hidesOnReopen(isVisible: isVisible) == hides)
    }

    @Test("the switch is off until the user turns it on, and remembers being turned off again")
    func preference() throws {
        let suiteName = "StandaloneDockPlacementTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        #expect(!StandaloneDockPreference.showsDock(in: userDefaults))
        StandaloneDockPreference.setShowsDock(true, in: userDefaults)
        #expect(StandaloneDockPreference.showsDock(in: userDefaults))
        StandaloneDockPreference.setShowsDock(false, in: userDefaults)
        #expect(!StandaloneDockPreference.showsDock(in: userDefaults))
    }
}
