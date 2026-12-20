import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// Whether the springboard leaves the Dock its room is the host's answer, and the controller lays the grid
/// out by it. Driven through the controller on the detached host, in a window that is never on screen.
@Suite("Room for the Dock")
@MainActor
struct SpringboardDockRoomTests {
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

    /// The detached host reports a Dock at the bottom, 79 points thick; the grid starts 30 points above the
    /// room it is left, whatever the display's size.
    @Test("the controller lays the grid out in the room the host leaves the Dock")
    func controllerLeavesTheDockTheRoomTheHostAsksFor() throws {
        let host = SpringboardHostSystem.detachedHost
        let controller = SpringboardController.shared
        host.windowFactory = { _ in StandInWindow() }
        defer {
            controller.hide(reason: "test", animated: false)
            host.windowFactory = nil
            host.testReservesDockRoom = true
        }

        host.testReservesDockRoom = true
        controller.show(reason: "test", animated: false)
        let withRoom = try #require(controller.interface).metrics
        #expect(withRoom.input.dockThickness == SpringboardMetrics.defaultDockThickness)
        #expect(withRoom.springboardFrame.minY == SpringboardMetrics.defaultDockThickness + SpringboardMetrics.edgeGap)
        controller.hide(reason: "test", animated: false)

        host.testReservesDockRoom = false
        controller.show(reason: "test", animated: false)
        let withoutRoom = try #require(controller.interface).metrics
        #expect(withoutRoom.input.dockOrientation == .bottom)
        #expect(withoutRoom.input.dockThickness == 0)
        #expect(withoutRoom.springboardFrame.minY == SpringboardMetrics.edgeGap)
    }
}
