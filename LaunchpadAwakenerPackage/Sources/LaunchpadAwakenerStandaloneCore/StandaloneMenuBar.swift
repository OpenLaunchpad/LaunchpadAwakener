import Dispatch
import LaunchpadAwakenerSpringboardCore
import os
import QuartzCore

/// Fades the system's menu bar out while the springboard shows below it, and always brings it back.
///
/// A springboard below the Dock is below the menu bar too (``StandaloneDockPlacement``), and AppKit only hides
/// the menu bar together with the Dock. The window server can make it transparent instead
/// (``SkyLightBridge/setMenuBarAlpha(_:)``), which also stops it from taking clicks.
///
/// Nothing may leave the menu bar away for good. Taking the window off the screen restores it; the watchdog
/// restores it when the main thread hangs; and the window server restores it by itself when the app quits or
/// crashes.
final class StandaloneMenuBar: Sendable {
    static let shared = StandaloneMenuBar(applyAlpha: { alpha in
        SkyLightBridge.setMenuBarAlpha(alpha)
    })

    private struct Fade {
        let startAlpha: Float
        let endAlpha: Float
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
    }

    private struct State {
        /// As last set; 1 while the menu bar is the system's.
        var alpha: Float = 1
        var fade: Fade?
        /// The watchdog brought the menu bar back. A main thread that comes round again must not go on with the
        /// fade it was in: the springboard's window is gone by then.
        var isHeld = false
    }

    private static let frameInterval: DispatchTimeInterval = .nanoseconds(16_666_666)

    /// Held while the opacity is set as well, so that a fade's last step never lands after the watchdog's restoring.
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let currentTime: @Sendable () -> CFTimeInterval
    private let applyAlpha: @Sendable (Float?) -> Void
    @MainActor private var fadeTimer: (any DispatchSourceTimer)?

    /// - Parameters:
    ///   - currentTime: Seconds that only go forward.
    ///   - applyAlpha: Sets the menu bar's opacity; nil gives it back to the system.
    init(
        currentTime: @escaping @Sendable () -> CFTimeInterval = { CACurrentMediaTime() },
        applyAlpha: @escaping @Sendable (Float?) -> Void
    ) {
        self.currentTime = currentTime
        self.applyAlpha = applyAlpha
    }

    /// Fades the menu bar out from where it is, and lifts the hold ``restoreAfterHang()`` left.
    @MainActor
    func fadeOut(duration: CFTimeInterval) {
        state.withLock { $0.isHeld = false }
        startFade(to: 0, duration: duration)
    }

    /// Fades the menu bar back in from where it is, then gives it back to the system.
    @MainActor
    func fadeIn(duration: CFTimeInterval) {
        startFade(to: 1, duration: duration)
    }

    /// Gives the menu bar back to the system at once.
    @MainActor
    func restore() {
        stopFadeTimer()
        state.withLock { [applyAlpha] currentState in
            currentState.fade = nil
            currentState.alpha = 1
            applyAlpha(nil)
        }
    }

    /// Gives the menu bar back to the system from any thread, while the main thread does not answer. Nothing
    /// changes it again until the next ``fadeOut(duration:)``.
    func restoreAfterHang() {
        state.withLock { [applyAlpha] currentState in
            currentState.fade = nil
            currentState.alpha = 1
            currentState.isHeld = true
            applyAlpha(nil)
        }
    }

    @MainActor
    private func startFade(to endAlpha: Float, duration: CFTimeInterval) {
        let startTime = currentTime()
        state.withLock { currentState in
            guard !currentState.isHeld else { return }
            currentState.fade = Fade(startAlpha: currentState.alpha, endAlpha: endAlpha, startTime: startTime, duration: duration)
        }
        stopFadeTimer()
        guard advanceFade() else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.frameInterval, repeating: Self.frameInterval)
        timer.setEventHandler { [weak self] in
            guard let self, !advanceFade() else { return }
            MainActor.assumeIsolated {
                self.stopFadeTimer()
            }
        }
        fadeTimer = timer
        timer.resume()
    }

    @MainActor
    private func stopFadeTimer() {
        fadeTimer?.cancel()
        fadeTimer = nil
    }

    /// Sets the opacity the fade under way has reached. Returns whether there is more of it to come.
    @discardableResult
    func advanceFade() -> Bool {
        let time = currentTime()
        return state.withLock { [applyAlpha] currentState in
            guard let fade = currentState.fade else { return false }
            let progress = fade.duration > 0 ? (time - fade.startTime) / fade.duration : 1
            currentState.alpha = Self.alpha(at: progress, from: fade.startAlpha, to: fade.endAlpha)
            let isFinished = progress >= 1
            if isFinished {
                currentState.fade = nil
            }
            applyAlpha(isFinished && fade.endAlpha == 1 ? nil : currentState.alpha)
            return !isFinished
        }
    }

    /// The opacity `progress` of the way through a fade, 0 to 1: easing in on the way out and easing out on the
    /// way back, as the springboard's own entrance and exit do. A parabola stands in for Core Animation's curves;
    /// over a quarter of a second the two look the same.
    static func alpha(at progress: Double, from startAlpha: Float, to endAlpha: Float) -> Float {
        let clampedProgress = min(max(progress, 0), 1)
        let easedProgress = endAlpha < startAlpha
            ? clampedProgress * clampedProgress
            : 1 - (1 - clampedProgress) * (1 - clampedProgress)
        return startAlpha + (endAlpha - startAlpha) * Float(easedProgress)
    }
}
