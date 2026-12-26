import AppKit
import LaunchpadAwakenerSpringboardCore
import Testing

/// GitHub's runners may not let a test process talk to the window server; see ``SkyLightWindowTagTests``.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The window-server functions that take the menu bar out of the way of the standalone springboard. They are
/// resolved by name at run time; without them the springboard covers the Dock whatever its setting says, which
/// nobody would notice from a build.
@Suite("Menu bar opacity functions")
@MainActor
struct SkyLightMenuBarTests {
    @Test("this system still has both functions")
    func functionsExist() {
        // AppKit brings SkyLight in.
        _ = NSApplication.shared
        #expect(SkyLightBridge.canSetMenuBarAlpha)
    }

    /// Only the restoring is called: with no opacity set, it changes nothing on the machine the tests run on.
    @Test(
        "the window server takes the request to give the menu bar back",
        .enabled(if: CGMainDisplayID() != kCGNullDirectDisplay && !isContinuousIntegration)
    )
    func restoring() {
        _ = NSApplication.shared
        #expect(SkyLightBridge.setMenuBarAlpha(nil) == 0)
    }
}
