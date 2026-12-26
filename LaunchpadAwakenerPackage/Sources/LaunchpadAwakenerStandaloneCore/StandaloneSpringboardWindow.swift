import AppKit
import LaunchpadAwakenerSpringboardCore
import OSToolbox

/// The springboard's window in the standalone app: borderless, over the whole of its display, on every Space and
/// over full-screen applications.
///
/// Its ``StandaloneDockPlacement`` decides its level. It covers the menu bar and the Dock, or goes right below the
/// Dock so that the Dock shows above it; the menu bar would then show above it as well, and fades out while the
/// window is on screen (``StandaloneMenuBar``).
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "StandaloneSpringboardWindow")
@MainActor
final class StandaloneSpringboardWindow: SpringboardWindow {
    let displayBounds: CGRect
    let backingScaleFactor: CGFloat
    let rootLayer: CALayer
    private(set) var isOrderedIn = false
    /// Settled when the window is made: a showing keeps it, however the setting changes meanwhile.
    private let placement: StandaloneDockPlacement
    private let window: StandaloneFullScreenWindow
    private let contentView: StandaloneSpringboardContentView

    init?(displayIdentifier: CGDirectDisplayID, placement: StandaloneDockPlacement) {
        guard let screen = StandaloneEnvironment.screen(forDisplay: displayIdentifier) else { return nil }
        self.placement = placement
        displayBounds = CGDisplayBounds(displayIdentifier)
        backingScaleFactor = screen.backingScaleFactor
        window = StandaloneFullScreenWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = placement.windowLevel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        // Hiding the app is how the keyboard goes back (`releaseKeyFocus`); this window stays for its exit
        // animation and leaves when that ends.
        window.canHide = false
        window.acceptsMouseMovedEvents = true
        window.setFrame(screen.frame, display: false)
        // A layer-hosting view: the springboard owns the whole layer tree, as in the Dock's window.
        let contentView = StandaloneSpringboardContentView(frame: CGRect(origin: .zero, size: screen.frame.size))
        rootLayer = CALayer()
        rootLayer.frame = contentView.bounds
        contentView.layer = rootLayer
        contentView.wantsLayer = true
        window.contentView = contentView
        self.contentView = contentView
        window.eventHandler = { [contentView] event in
            guard let cgEvent = event.cgEvent else { return false }
            // The input methods take the key from here, when the springboard offers it to them.
            contentView.currentEvent = event
            defer { contentView.currentEvent = nil }
            return SpringboardController.shared.handle(SpringboardInputEvent(event: cgEvent, eventType: cgEvent.type.rawValue))
        }
    }

    /// Converts a global point (top-left origin) into the window's coordinates.
    func windowPoint(fromGlobalPoint globalPoint: CGPoint) -> CGPoint {
        CGPoint(x: globalPoint.x - displayBounds.minX, y: globalPoint.y - displayBounds.minY)
    }

    func orderIn() {
        guard !isOrderedIn else { return }
        // The app hid itself when the springboard last went away; activating it would not show this window.
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(contentView)
        StandaloneInputMethod.shared.contentView = contentView
        isOrderedIn = true
        if placement.hidesMenuBar {
            StandaloneMenuBar.shared.fadeOut(duration: SpringboardPreferences.showAnimationDuration)
        }
        StandaloneWatchdog.shared.watch(windowNumber: window.windowNumber)
        // Opened by the shortcut while another application is active, the window is not key yet; AppKit makes
        // it key, with the content view still first responder, once the activation goes through.
        #log(.info, "Ordered in window \(self.window.windowNumber, privacy: .public) at level \(self.window.level.rawValue, privacy: .public): key \(self.window.isKeyWindow, privacy: .public), app active \(NSApp.isActive, privacy: .public)")
    }

    /// Hands the keyboard back to the application that had it as the exit animation starts, as 15 did;
    /// the window itself stays until the animation ends. The menu bar comes back along with the animation,
    /// whoever has the keyboard next.
    ///
    /// The app made itself active to take the keyboard, and hides itself to give it back, as Command-H
    /// does: the system then activates the application that was active before it. This window cannot hide
    /// and plays its exit animation. `NSApp.deactivate()` does not do it on 27 — the app stays active, its
    /// menus in the menu bar. After a launch it does nothing: the launched application takes the activation.
    func releaseKeyFocus(returningToPreviousApplication: Bool) {
        if placement.hidesMenuBar {
            StandaloneMenuBar.shared.fadeIn(duration: SpringboardPreferences.hideAnimationDuration)
        }
        guard returningToPreviousApplication, NSApp.isActive else { return }
        NSApp.hide(nil)
    }

    func orderOut() {
        guard isOrderedIn else { return }
        StandaloneWatchdog.shared.stopWatching(windowNumber: window.windowNumber)
        if StandaloneInputMethod.shared.contentView === contentView {
            contentView.inputContext?.discardMarkedText()
            StandaloneInputMethod.shared.contentView = nil
        }
        window.orderOut(nil)
        isOrderedIn = false
        // However far the fade has got: without the window, nothing else would bring the menu bar back.
        if placement.hidesMenuBar {
            StandaloneMenuBar.shared.restore()
        }
    }

    /// Nothing to do: this is for a window on the Dock's own connection. When the Dock shows above this one, an
    /// icon dragged out of it finds another process's window here, which takes no drops, as over any application.
    func setPassesPointerEventsThrough(_ passesThrough: Bool) {}

    /// What the window would show as, for the self-check: frame, level and how it behaves across Spaces.
    var selfCheckDescription: String {
        "\(placement), frame \(NSStringFromRect(window.frame)), level \(window.level.rawValue), joins all Spaces \(window.collectionBehavior.contains(.canJoinAllSpaces)), over full-screen applications \(window.collectionBehavior.contains(.fullScreenAuxiliary)), scale \(backingScaleFactor)"
    }
}

/// A borderless window that can take the keyboard and gives every event to the springboard first.
final class StandaloneFullScreenWindow: NSWindow {
    /// Returns whether the springboard took the event; the ones it did not take go on as usual.
    var eventHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        true
    }

    override func sendEvent(_ event: NSEvent) {
        if let eventHandler, eventHandler(event) {
            return
        }
        super.sendEvent(event)
    }
}
