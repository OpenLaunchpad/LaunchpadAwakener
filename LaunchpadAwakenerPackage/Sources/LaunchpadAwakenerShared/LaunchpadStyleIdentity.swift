import Foundation

/// The four style switches — iOS opening animation, iOS folders, glass, iOS badges and second hand — as
/// preferences both apps write and both hosts read.
///
/// They sit with macOS 15's other `springboard-*` keys in the `com.apple.dock` domain, which the Dock and
/// the standalone app already read each time the springboard opens, so a change takes effect the next
/// time it opens without going through the payload channel. Each key holds a Boolean; a key that is
/// absent reads as the single switch before these four, ``legacyKey``, has it: on while it holds
/// ``legacyIOSValue``, off otherwise.
public enum LaunchpadStyleIdentity {
    public static let preferencesDomain = "com.apple.dock"
    /// Icons flying in and out as the springboard opens and closes.
    public static let iOSOpeningAnimationKey = "springboard-ios-opening-animation"
    /// The iOS style's folders: the 3×3 panel, its display pages and its dragging rules.
    public static let iOSFoldersKey = "springboard-ios-folders"
    /// Glass for the folder panel, the closed folder's plate and the search field.
    public static let glassKey = "springboard-glass"
    /// The iOS style's badges and the Clock icon's sweeping second hand.
    public static let iOSBadgesKey = "springboard-ios-badges"
    /// The single "iOS style" switch before these four: read only while a new key is absent, and removed
    /// the first time the settings write the four keys.
    public static let legacyKey = "springboard-style"
    /// The value of ``legacyKey`` that turned the iOS style on; any other value, or none, was macOS 15's.
    public static let legacyIOSValue = "ios"
}
