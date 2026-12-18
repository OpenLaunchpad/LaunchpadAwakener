import Foundation
import ServiceManagement
import Synchronization
import Testing
import HelperCommunication
import LaunchpadAwakenerShared
@testable import LaunchpadAwakenerAppCore

/// Covers the daemon check that runs at launch and before every injection, against a daemon that takes
/// the request and never answers it.
@Suite("Daemon check time limit")
@MainActor
struct DaemonCheckTimeLimitTests {
    /// Short, so that the tests finish quickly; the app uses ten seconds.
    private static let answerTimeLimit = Duration.milliseconds(300)

    /// Far longer than the check may take with the limit in place, far shorter than "forever".
    private static let checkMustFinishWithin = Duration.seconds(5)

    /// The regression, from the test MacBook on macOS 27.2.1: launchd held the daemon's Mach port, but the
    /// process it started listened under another name and never took the connection. The version query
    /// sat in the port unanswered, so the check never returned: the window said "Checking the privileged
    /// daemon…" for good, and nothing repaired the daemon.
    @Test("A daemon that takes the version query and never answers is reinstalled")
    func silentVersionQueryLeadsToReinstall() async throws {
        let daemon = StandInDaemon(
            resident: .init(answersConnection: true, version: nil),
            reinstalled: .init(answersConnection: true, version: InjectionServiceIdentity.daemonVersion)
        )
        defer { daemon.shutDown() }
        let controller = makeController(daemon)

        let availability = try await checkWithinBound(controller)

        #expect(availability == .recovered)
        #expect(daemon.registrationEvents == [.unregistered, .registered])
        // The window hides Uninstall while this is set; it must not stay set once the check is over.
        #expect(!controller.isPerformingRegistrationChange)
    }

    /// The same daemon, but not even the connection's ping is answered — before the reinstall or after.
    /// The wait after reinstalling has to end too, and the result has to say the daemon is not usable.
    @Test("A daemon that answers nothing, even after reinstalling, is reported rather than waited for")
    func silentDaemonIsReportedUnrecoverable() async throws {
        let daemon = StandInDaemon(
            resident: .init(answersConnection: false, version: nil),
            reinstalled: .init(answersConnection: false, version: nil)
        )
        defer { daemon.shutDown() }
        let controller = makeController(daemon)

        let availability = try await checkWithinBound(controller)

        guard case .unrecoverable = availability else {
            Issue.record("Expected the daemon to be reported unrecoverable, got \(availability)")
            return
        }
        #expect(daemon.registrationEvents == [.unregistered, .registered])
        #expect(!controller.isPerformingRegistrationChange)
    }

    private func makeController(_ daemon: StandInDaemon) -> PrivilegedDaemonController {
        PrivilegedDaemonController(
            backend: daemon,
            answerTimeLimit: Self.answerTimeLimit,
            reinstallSettleDelay: .zero
        )
    }

    /// Runs the check, failing the test with `TimeLimitExceededError` if it has not returned in time.
    private func checkWithinBound(
        _ controller: PrivilegedDaemonController
    ) async throws -> PrivilegedDaemonController.DaemonAvailability {
        try await withTimeLimit(Self.checkMustFinishWithin) {
            await controller.ensureDaemonUsable()
        }
    }
}

/// Stands in for `SMAppService` and the daemon's XPC channel. Registration always reports `.enabled`;
/// what the daemon answers is set separately for the resident one and the one a reinstall brings up.
///
/// A request the daemon does not answer behaves like an XPC message left in a port nobody reads: it
/// never returns and does not notice cancellation. ``shutDown()`` releases those at the end of a test.
private final class StandInDaemon: PrivilegedDaemonBackend {
    struct Behaviour: Sendable {
        /// Whether the connection's ping is answered.
        var answersConnection: Bool
        /// The answer to the version query; nil when the query is taken and never answered.
        var version: String?
    }

    enum RegistrationEvent: Sendable, Equatable {
        case unregistered
        case registered
    }

    private struct State {
        var hasBeenReinstalled = false
        var registrationEvents: [RegistrationEvent] = []
        var unansweredRequests: [@Sendable () -> Void] = []
    }

    private struct DaemonShutDownError: Error {}

    private struct UnexpectedRequestError: Error {}

    private let resident: Behaviour
    private let reinstalled: Behaviour
    private let state = Mutex(State())

    init(resident: Behaviour, reinstalled: Behaviour) {
        self.resident = resident
        self.reinstalled = reinstalled
    }

    var registrationEvents: [RegistrationEvent] {
        state.withLock { $0.registrationEvents }
    }

    /// Fails every request still waiting, so that nothing is left suspended after the test.
    func shutDown() {
        let unansweredRequests = state.withLock { state in
            defer { state.unansweredRequests = [] }
            return state.unansweredRequests
        }
        unansweredRequests.forEach { $0() }
    }

    private var currentBehaviour: Behaviour {
        state.withLock { $0.hasBeenReinstalled } ? reinstalled : resident
    }

    // MARK: PrivilegedDaemonBackend

    var registrationStatus: SMAppService.Status { .enabled }

    func register() async throws {
        state.withLock { state in
            state.registrationEvents.append(.registered)
            state.hasBeenReinstalled = true
        }
    }

    func unregister() async throws {
        state.withLock { $0.registrationEvents.append(.unregistered) }
    }

    func connect() async throws {
        guard currentBehaviour.answersConnection else {
            return try await neverAnswered()
        }
    }

    func fetchVersion() async throws -> String {
        guard let version = currentBehaviour.version else {
            return try await neverAnswered()
        }
        return version
    }

    func send<DaemonRequest: HelperCommunication.Request>(request: DaemonRequest) async throws -> DaemonRequest.Response {
        Issue.record("The daemon check sent \(DaemonRequest.identifier), which it has no reason to")
        throw UnexpectedRequestError()
    }

    var isConnected: Bool {
        get async {
            Issue.record("The daemon check pinged an open connection, which it has no reason to")
            return false
        }
    }

    private func neverAnswered<Value: Sendable>() async throws -> Value {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
            state.withLock { state in
                state.unansweredRequests.append { continuation.resume(throwing: DaemonShutDownError()) }
            }
        }
    }
}
