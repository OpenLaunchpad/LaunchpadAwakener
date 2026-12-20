@testable import LaunchpadAwakenerPayloadCore
import LaunchpadAwakenerSpringboardCore
import Testing

/// The springboard's host inside the Dock, where the Dock shows above the springboard at its edge.
/// Nothing here reaches the Dock: the answers read are fixed ones.
@Suite("Dock springboard host")
@MainActor
struct DockSpringboardHostTests {
    @Test("the Dock's host leaves the Dock its room, as macOS 15 did")
    func dockHostLeavesTheDockItsRoom() {
        #expect(DockSpringboardHost().reservesDockRoom == true)
    }
}
