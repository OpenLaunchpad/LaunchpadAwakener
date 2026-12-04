import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerPayloadCore
import Testing

/// The event argument of `-[DockAppEventHandler handleDockBarEvent:type:]`, which every event the Dock
/// receives passes through.
///
/// The Dock declares it as an object, so its type encoding is `@` and checking the hook's signature cannot
/// tell what kind of object travels through it. 26.0 to 27.2 pass a `CGEvent`. A Dock that passed anything
/// else would still take the hook, and taking that object for an event would crash it on every event, in a
/// loop of the Dock relaunching and being injected again — so the type is checked before the cast, as the
/// icon setters' image argument is.
@Suite("The Dock's event argument")
struct DockEventArgumentTests {
    @Test("an event is taken as itself")
    func eventIsTaken() throws {
        let event = try #require(CGEvent(source: nil))
        #expect(DockAppEventHandlerHooks.asCoreGraphicsEvent(event) === event)
    }

    @Test("an object that is not an event is refused rather than taken for one")
    func otherObjectIsRefused() {
        #expect(DockAppEventHandlerHooks.asCoreGraphicsEvent(NSObject()) == nil)
    }
}
