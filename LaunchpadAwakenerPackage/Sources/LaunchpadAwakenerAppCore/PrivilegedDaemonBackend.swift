import Foundation
import ServiceManagement
import HelperClient
import HelperCommunication
import LaunchpadAwakenerShared

/// The two system services ``PrivilegedDaemonController`` drives: the daemon's `SMAppService`
/// registration and the XPC channel to its Mach service.
///
/// Kept behind a protocol so that tests can stand in for both. A test must neither register a launchd
/// daemon nor depend on one answering; the controller's decisions — when to reinstall, how long to wait,
/// what to report — are what they check.
protocol PrivilegedDaemonBackend: Sendable {
    /// The registration status as `SMAppService` reports it right now.
    var registrationStatus: SMAppService.Status { get }

    func register() async throws
    func unregister() async throws

    /// Opens a channel to the daemon's Mach service and pings it; returns once the ping is answered.
    func connect() async throws

    /// Asks the daemon on the open channel which version it is.
    func fetchVersion() async throws -> String

    func send<DaemonRequest: HelperCommunication.Request>(request: DaemonRequest) async throws -> DaemonRequest.Response

    /// Whether the open channel still carries messages, found out by pinging it.
    var isConnected: Bool { get async }
}

/// The real daemon: `SMAppService` and `HelperClient`.
struct SystemPrivilegedDaemonBackend: PrivilegedDaemonBackend {
    private let helperClient = HelperClient()

    private let installer = SMAppServiceDaemonInstaller(plistName: InjectionServiceIdentity.daemonPropertyListName)

    var registrationStatus: SMAppService.Status {
        SMAppService.daemon(plistName: InjectionServiceIdentity.daemonPropertyListName).status
    }

    func register() async throws {
        try await installer.register()
    }

    func unregister() async throws {
        try await installer.unregister()
    }

    func connect() async throws {
        try await helperClient.connectToTool(
            machServiceName: InjectionServiceIdentity.machServiceName,
            isPrivilegedHelperTool: true
        )
    }

    func fetchVersion() async throws -> String {
        try await helperClient.fetchToolVersion()
    }

    func send<DaemonRequest: HelperCommunication.Request>(request: DaemonRequest) async throws -> DaemonRequest.Response {
        try await helperClient.sendToTool(request: request)
    }

    var isConnected: Bool {
        get async { await helperClient.isConnectedToTool }
    }
}
