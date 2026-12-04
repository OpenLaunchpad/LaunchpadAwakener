import Foundation
import LaunchpadAwakenerShared
import Testing

/// Where the app has the daemon put the payload before injecting it: root's, outside every app bundle,
/// and whose — which build's and which user's — is what these check.
@Suite("Payload staging")
struct PayloadStagingTests {
    /// A development build and an installed release used to stage into one directory, each replacing the
    /// other's copy as it launched, so a Dock restarted from one app loaded the other's build; and since a
    /// run stages once, Restart Dock kept injecting that build. Another logged-in user's app did the same.
    /// Like the daemon's and the helper's service names, the directory is now each configuration's own,
    /// and each user's.
    @Test("each configuration and each user stage the payload in a directory of their own")
    func stagingDirectoryBelongsToThisConfigurationAndThisUser() {
        let directory = InjectionServiceIdentity.payloadInstallationDirectory
        #expect(directory.path.hasPrefix("/Library/Application Support/LaunchpadAwakener/"))
        #expect(Array(directory.pathComponents.suffix(2)) == [InjectionServiceIdentity.machServiceName, String(getuid())])
    }
}
