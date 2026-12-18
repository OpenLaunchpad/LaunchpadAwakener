import Foundation

/// The switch between macOS 15's Launchpad and the iOS style: one preference both apps write and both
/// hosts read.
///
/// It sits with macOS 15's other `springboard-*` keys in the `com.apple.dock` domain, which the Dock and
/// the standalone app already read each time the springboard opens, so a change takes effect the next
/// time it opens without going through the payload channel. Any value other than ``iOSValue``, or none,
/// is macOS 15's style; switching the iOS style off removes the key.
public enum LaunchpadStyleIdentity {
    public static let preferencesDomain = "com.apple.dock"
    public static let key = "springboard-style"
    public static let iOSValue = "ios"
}
