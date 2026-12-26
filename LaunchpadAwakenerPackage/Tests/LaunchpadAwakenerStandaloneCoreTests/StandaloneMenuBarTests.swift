@testable import LaunchpadAwakenerStandaloneCore
import os
import QuartzCore
import Testing

/// How the menu bar goes and comes back around a showing. The opacities are only written down here, and time goes
/// by when a test says so: the real menu bar of the machine the tests run on never changes.
///
/// The tests are synchronous on the main actor, so the fade's own timer, on the main queue, never runs in between.
@Suite("Standalone menu bar")
@MainActor
struct StandaloneMenuBarTests {
    /// Keeps what the menu bar was told, and the time the test has got to.
    private final class Recording: Sendable {
        private struct State {
            var time: CFTimeInterval = 100
            var opacities: [Float?] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var time: CFTimeInterval {
            state.withLock { $0.time }
        }

        /// Every opacity set so far; nil where the menu bar was given back to the system.
        var opacities: [Float?] {
            state.withLock { $0.opacities }
        }

        func advance(by duration: CFTimeInterval) {
            state.withLock { $0.time += duration }
        }

        func record(_ opacity: Float?) {
            state.withLock { $0.opacities.append(opacity) }
        }
    }

    private let recording: Recording
    private let menuBar: StandaloneMenuBar

    init() {
        let recording = Recording()
        self.recording = recording
        menuBar = StandaloneMenuBar(currentTime: { [recording] in recording.time }) { [recording] in recording.record($0) }
    }

    /// Runs the fade under way to its end in eighths of a second.
    private func runFade() {
        repeat {
            recording.advance(by: 0.125)
        } while menuBar.advanceFade()
    }

    @Test("fading out takes the menu bar from opaque to gone without ever turning back")
    func fadingOut() {
        menuBar.fadeOut(duration: 1)
        runFade()

        let opacities = recording.opacities.compactMap(\.self)
        #expect(opacities.count == recording.opacities.count)
        #expect(opacities.first == 1)
        #expect(opacities.last == 0)
        #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test("fading back in ends by giving the menu bar back to the system, not by holding it opaque")
    func fadingIn() {
        menuBar.fadeOut(duration: 1)
        runFade()
        menuBar.fadeIn(duration: 1)
        runFade()

        #expect(recording.opacities.last == .some(nil))
        #expect(recording.opacities.dropFirst().allSatisfy { $0 != 1 })
    }

    @Test("turned round half way, the menu bar goes back from where it had got to")
    func turningRound() {
        menuBar.fadeOut(duration: 1)
        recording.advance(by: 0.5)
        menuBar.advanceFade()
        // Easing in, half the time is a quarter of the way.
        #expect(recording.opacities.last == 0.75)

        menuBar.fadeIn(duration: 1)
        #expect(recording.opacities.last == 0.75)
        recording.advance(by: 0.5)
        menuBar.advanceFade()
        // Easing out, half the time is three quarters of the way from 0.75 to 1.
        #expect(recording.opacities.last == 0.9375)
    }

    @Test("a fade that takes no time is over at once")
    func fadingInNoTime() {
        menuBar.fadeOut(duration: 0)
        #expect(recording.opacities == [0])
        #expect(!menuBar.advanceFade())
    }

    @Test("restoring gives the menu bar back to the system in the middle of a fade, which goes no further")
    func restoring() {
        menuBar.fadeOut(duration: 1)
        recording.advance(by: 0.5)
        menuBar.advanceFade()
        menuBar.restore()
        #expect(recording.opacities.last == .some(nil))

        let countAfterRestoring = recording.opacities.count
        recording.advance(by: 0.25)
        #expect(!menuBar.advanceFade())
        #expect(recording.opacities.count == countAfterRestoring)
    }

    @Test("once the watchdog has brought the menu bar back, nothing takes it away before the next showing")
    func restoringAfterAHang() {
        menuBar.fadeOut(duration: 1)
        recording.advance(by: 0.5)
        menuBar.advanceFade()
        menuBar.restoreAfterHang()
        #expect(recording.opacities.last == .some(nil))

        // The main thread comes round: the rest of the fade, then the exit's.
        let countAfterRestoring = recording.opacities.count
        recording.advance(by: 0.25)
        menuBar.advanceFade()
        menuBar.fadeIn(duration: 1)
        #expect(recording.opacities.count == countAfterRestoring)

        // The next showing starts afresh.
        menuBar.fadeOut(duration: 1)
        runFade()
        #expect(recording.opacities.last == 0)
    }
}
