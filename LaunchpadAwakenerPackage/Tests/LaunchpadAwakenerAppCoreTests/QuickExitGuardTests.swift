import Foundation
import Testing
@testable import LaunchpadAwakenerAppCore

/// Covers the guard that switches automatic injection off when the payload keeps bringing the Dock
/// down, and the rule that a deliberate restart is not one of those times.
///
/// `recordExit` results are bound to a variable before being asserted on: `#expect` decomposes its
/// expression into a closure over the operands, which cannot call a `mutating` member.
@Suite("Quick-exit guard")
struct QuickExitGuardTests {
    private static let referenceTime = Date(timeIntervalSince1970: 1_000_000)

    @Test("Three quick exits in a row reach the limit")
    func threeQuickExitsReachTheLimit() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)
        var reachedLimit: [Bool] = []
        for (index, processIdentifier) in [pid_t(101), 102, 103].enumerated() {
            let injectionTime = Self.referenceTime.addingTimeInterval(Double(index) * 20)
            Self.inject(processIdentifier, at: injectionTime, guardedBy: &exitGuard)
            reachedLimit.append(exitGuard.recordExit(of: processIdentifier, at: injectionTime.addingTimeInterval(2)))
        }
        #expect(reachedLimit == [false, false, true])
    }

    @Test("An exit after the interval breaks the run")
    func slowExitBreaksTheRun() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)

        Self.inject(101, at: Self.referenceTime, guardedBy: &exitGuard)
        _ = exitGuard.recordExit(of: 101, at: Self.referenceTime.addingTimeInterval(1))
        Self.inject(102, at: Self.referenceTime, guardedBy: &exitGuard)
        _ = exitGuard.recordExit(of: 102, at: Self.referenceTime.addingTimeInterval(1))
        #expect(exitGuard.consecutiveQuickExitCount == 2)

        Self.inject(103, at: Self.referenceTime, guardedBy: &exitGuard)
        let reachedLimit = exitGuard.recordExit(of: 103, at: Self.referenceTime.addingTimeInterval(60))
        #expect(!reachedLimit)
        #expect(exitGuard.consecutiveQuickExitCount == 0)
    }

    /// The reason ``QuickExitGuard/forget(_:)`` exists: the Dock restarted from the app's own button
    /// exits seconds after being injected, every time. Counted, three presses would switch automatic
    /// injection off for a payload that is working perfectly.
    @Test("A forgotten Dock's exit is not counted")
    func forgottenExitIsNotCounted() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)
        var reachedLimit = false
        for processIdentifier in [pid_t(101), 102, 103, 104] {
            Self.inject(processIdentifier, at: Self.referenceTime, guardedBy: &exitGuard)
            exitGuard.forget(processIdentifier)
            reachedLimit = exitGuard.recordExit(of: processIdentifier, at: Self.referenceTime.addingTimeInterval(1))
            #expect(!reachedLimit)
        }
        #expect(exitGuard.consecutiveQuickExitCount == 0)
    }

    @Test("A Dock that was never injected says nothing about the payload")
    func uninjectedExitIsIgnored() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 1)
        let reachedLimit = exitGuard.recordExit(of: 101, at: Self.referenceTime)
        #expect(!reachedLimit)
        #expect(exitGuard.consecutiveQuickExitCount == 0)
    }

    @Test("Resetting starts the count afresh")
    func resetStartsAfresh() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)
        Self.inject(101, at: Self.referenceTime, guardedBy: &exitGuard)
        _ = exitGuard.recordExit(of: 101, at: Self.referenceTime.addingTimeInterval(1))
        exitGuard.reset()
        #expect(exitGuard.consecutiveQuickExitCount == 0)
    }

    // MARK: - A Dock that goes while the payload is being loaded

    /// The case the guard exists for: a payload that crashes the Dock as it loads takes the Dock down
    /// before the daemon has answered, and the daemon then reports a failure. Counting only Docks the
    /// daemon confirmed missed every one of those, and automatic injection fed the payload to each Dock
    /// launchd started, indefinitely.
    @Test("Docks that exit while their payload is being loaded reach the limit")
    func exitsDuringInjectionReachTheLimit() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)
        var reachedLimit: [Bool] = []
        for processIdentifier in [pid_t(101), 102, 103] {
            exitGuard.injectionWillStart(into: processIdentifier, at: Self.referenceTime)
            reachedLimit.append(exitGuard.recordExit(of: processIdentifier, at: Self.referenceTime.addingTimeInterval(1)))
            exitGuard.injectionDidFail(into: processIdentifier, hostIsRunning: false)
        }
        #expect(reachedLimit == [false, false, true])
    }

    @Test("A Dock the daemon reports gone before its exit is noticed still counts")
    func failureReportedBeforeTheExitStillCounts() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 1)
        exitGuard.injectionWillStart(into: 101, at: Self.referenceTime)
        exitGuard.injectionDidFail(into: 101, hostIsRunning: false)
        let reachedLimit = exitGuard.recordExit(of: 101, at: Self.referenceTime.addingTimeInterval(1))
        #expect(reachedLimit)
    }

    /// A failure that leaves the Dock running — the daemon could not be reached, say — loaded nothing
    /// into it, so its exit, whenever it comes, says nothing about the payload.
    @Test("A Dock still running after a failed injection is not counted when it exits")
    func runningDockAfterAFailureIsNotCounted() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 1)
        exitGuard.injectionWillStart(into: 101, at: Self.referenceTime)
        exitGuard.injectionDidFail(into: 101, hostIsRunning: true)
        let reachedLimit = exitGuard.recordExit(of: 101, at: Self.referenceTime.addingTimeInterval(1))
        #expect(!reachedLimit)
        #expect(exitGuard.consecutiveQuickExitCount == 0)
    }

    /// The daemon's answer can come after the Dock's exit has been handled. Taken for an injected Dock
    /// then, its process identifier would stay on record with no exit left to come.
    @Test("A Dock that exited before the daemon answered is not taken for an injected one")
    func successAfterTheExitIsNotRecorded() {
        var exitGuard = QuickExitGuard(quickExitInterval: 15, limit: 3)
        exitGuard.injectionWillStart(into: 101, at: Self.referenceTime)
        _ = exitGuard.recordExit(of: 101, at: Self.referenceTime.addingTimeInterval(1))
        let isStillOnRecord = exitGuard.injectionDidSucceed(into: 101)
        #expect(!isStillOnRecord)
    }

    // MARK: - Helpers

    /// An injection the daemon confirmed.
    private static func inject(_ processIdentifier: pid_t, at injectionDate: Date, guardedBy exitGuard: inout QuickExitGuard) {
        exitGuard.injectionWillStart(into: processIdentifier, at: injectionDate)
        _ = exitGuard.injectionDidSucceed(into: processIdentifier)
    }
}
