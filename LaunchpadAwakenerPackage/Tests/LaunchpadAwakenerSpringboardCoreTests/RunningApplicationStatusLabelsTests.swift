import AppKit
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import Testing

/// GitHub's runners are not known to check a test process in with LaunchServices; these run on real Macs only.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The test process as a running application with a badge of its own, set the way AppKit sets
/// `NSDockTile.badgeLabel`'s `StatusLabel`.
@MainActor
private enum TestApplication {
    /// Checks the test process in with LaunchServices — `NSApplication.shared` does, as a background-only
    /// application without a Dock icon — and gives it a bundle identifier when the test runner has none.
    /// Nil where LaunchServices would not take it.
    static let bundleIdentifier: String? = {
        _ = NSApplication.shared
        guard let application = _LSGetCurrentApplicationASN(), setLabel("") else {
            return nil
        }
        if let bundleIdentifier = _LSCopyApplicationInformationItem(-2, application, "CFBundleIdentifier" as CFString) as? String {
            return bundleIdentifier.lowercased()
        }
        let bundleIdentifier = "com.mxiris.launchpadawakener.tests.statuslabel"
        guard _LSSetApplicationInformationItem(-2, application, "CFBundleIdentifier" as CFString, bundleIdentifier as CFString, nil) == noErr else {
            return nil
        }
        return bundleIdentifier
    }()

    @discardableResult
    static func setLabel(_ label: String) -> Bool {
        guard let application = _LSGetCurrentApplicationASN() else {
            return false
        }
        let statusLabel = ["label": label] as CFDictionary
        return _LSSetApplicationInformationItem(-2, application, "StatusLabel" as CFString, statusLabel, nil) == noErr
    }
}

/// What a source reported, in order.
@MainActor
private final class UpdateRecorder {
    private(set) var updates: [BadgeLabelUpdate] = []

    func record(_ update: BadgeLabelUpdate) {
        updates.append(update)
    }

    /// The label changes reported for `bundleIdentifier` after the first update, which replaces everything.
    func labelChanges(forBundleIdentifier bundleIdentifier: String) -> [String?] {
        updates.dropFirst().flatMap { update in
            update.changes.compactMap { change -> String?? in
                guard case .label(let label, let changedBundleIdentifier, .application) = change,
                      changedBundleIdentifier == bundleIdentifier else {
                    return nil
                }
                return .some(label)
            }
        }
    }
}

/// Waits until `condition` holds, checking every 20 ms; false when `timeout` passes first.
@MainActor
private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        guard clock.now < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

@Suite(
    "Running applications' status labels",
    .serialized,
    .enabled("LaunchServices checks the test process in", {
        guard !isContinuousIntegration else { return false }
        return await TestApplication.bundleIdentifier != nil
    })
)
@MainActor
struct RunningApplicationStatusLabelsTests {
    private static let rereadInterval: Duration = .milliseconds(50)

    @Test func readsStatusLabelOfRunningApplications() async throws {
        let bundleIdentifier = try #require(TestApplication.bundleIdentifier)
        try #require(TestApplication.setLabel("7"))
        defer { TestApplication.setLabel("") }
        let source = RunningApplicationStatusLabels(rereadInterval: Self.rereadInterval)
        let recorder = UpdateRecorder()

        source.start { update in recorder.record(update) }
        defer { source.stop() }

        #expect(await waitUntil { !recorder.updates.isEmpty })
        let firstUpdate = try #require(recorder.updates.first)
        guard case .replaceAll(.application, let labels) = try #require(firstUpdate.changes.first) else {
            Issue.record("The first update is not every label at once: \(firstUpdate)")
            return
        }
        #expect(labels[bundleIdentifier] == "7")
        #expect(RunningApplicationStatusLabels.readLabels()[bundleIdentifier] == "7")
    }

    @Test func reportsChangeWithinOneReadInterval() async throws {
        let bundleIdentifier = try #require(TestApplication.bundleIdentifier)
        try #require(TestApplication.setLabel("3"))
        defer { TestApplication.setLabel("") }
        let source = RunningApplicationStatusLabels(rereadInterval: Self.rereadInterval)
        let recorder = UpdateRecorder()
        source.start { update in recorder.record(update) }
        defer { source.stop() }
        #expect(await waitUntil { !recorder.updates.isEmpty })

        // Rereads that find the same label report nothing for it.
        try await Task.sleep(for: Self.rereadInterval * 4)
        #expect(recorder.labelChanges(forBundleIdentifier: bundleIdentifier).isEmpty)

        TestApplication.setLabel("11")

        #expect(await waitUntil(timeout: Self.rereadInterval * 20) {
            recorder.labelChanges(forBundleIdentifier: bundleIdentifier) == ["11"]
        })
    }

    @Test func treatsEmptyLabelAsNoBadge() async throws {
        let bundleIdentifier = try #require(TestApplication.bundleIdentifier)
        try #require(TestApplication.setLabel(""))
        #expect(RunningApplicationStatusLabels.readLabels()[bundleIdentifier] == nil)

        try #require(TestApplication.setLabel("5"))
        defer { TestApplication.setLabel("") }
        let source = RunningApplicationStatusLabels(rereadInterval: Self.rereadInterval)
        let recorder = UpdateRecorder()
        source.start { update in recorder.record(update) }
        defer { source.stop() }
        #expect(await waitUntil { !recorder.updates.isEmpty })

        TestApplication.setLabel("")

        #expect(await waitUntil(timeout: Self.rereadInterval * 20) {
            recorder.labelChanges(forBundleIdentifier: bundleIdentifier) == [nil]
        })
    }

    @Test func stopsRereadingOnStop() async throws {
        let bundleIdentifier = try #require(TestApplication.bundleIdentifier)
        try #require(TestApplication.setLabel("2"))
        defer { TestApplication.setLabel("") }
        let source = RunningApplicationStatusLabels(rereadInterval: Self.rereadInterval)
        let recorder = UpdateRecorder()
        source.start { update in recorder.record(update) }
        #expect(await waitUntil { !recorder.updates.isEmpty })

        source.stop()
        let updateCountAtStop = recorder.updates.count
        TestApplication.setLabel("9")
        try await Task.sleep(for: Self.rereadInterval * 6)

        #expect(recorder.updates.count == updateCountAtStop)
        #expect(recorder.labelChanges(forBundleIdentifier: bundleIdentifier).isEmpty)
    }
}
