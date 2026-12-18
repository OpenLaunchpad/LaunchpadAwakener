import Foundation
import ObjCRuntimeToolbox
import ObjectiveC
import OSToolbox
import XPC
import LaunchpadAwakenerSpringboardCore

/// Notification Center's badge counts as the Dock receives them — the Dock's type 2 badges — kept by bundle
/// identifier for the springboard.
///
/// usernoted talks to the Dock alone: it accepts only a peer signed as `com.apple.dock` and sends to the one
/// connection it has, so a connection of the payload's own would push the Dock's out. And the Dock keeps no table
/// of its own: `-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]` hands each count to the matching
/// tiles in the Dock bar and drops the rest. So the payload hooks that method and `_handleDisabledBadgesSet:`
/// (``DockNotificationBadgeHooks``), lets the Dock handle each message first, and copies what it says here.
///
/// Once the hooks are in, ``startReceiving(resendingThrough:)`` asks usernoted to send everything again —
/// `_send_connection_authentication`, which makes it answer with the set of applications whose badges are turned
/// off and then every count of 1 or more — so that a Dock that was running long before the payload arrived
/// fills this as well.
///
/// The Dock receives these messages on the main queue — its connection targets it on every build from 26.0 to
/// 27.2 — and everything here runs there.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "DockNotificationBadges")
@MainActor
final class DockNotificationBadges {
    static let shared = DockNotificationBadges()

    /// Whether the hooks are in, so that what is recorded here is what usernoted says.
    private(set) var isReceiving = false
    /// Each application's count as a label, by lowercased bundle identifier.
    ///
    /// Plain decimal digits, so that a folder can add them up; the Dock writes the same count with the locale's
    /// grouping separators (`+[NSNumberFormatter localizedStringFromNumber:numberStyle:]`, decimal style).
    private(set) var labels: [String: String] = [:]
    /// The applications whose badges the user turned off, lowercased.
    private(set) var disabledBundleIdentifiers: Set<String> = []

    private var hasAskedForResend = false
    private var observers: [Int: @MainActor (BadgeLabelUpdate) -> Void] = [:]
    private var nextObserverIdentifier = 0

    init() {}

    /// Notes that the hooks are in, and asks usernoted through `connection` to resend every badge, once.
    ///
    /// Nothing is sent while the Dock has no connection open: `_send_connection_authentication` sends on it without
    /// looking, and the Dock would crash. That is also the case where nothing needs asking — the Dock has not
    /// authenticated yet, and when it does, usernoted sends everything through the hooks already in place. Nil
    /// `connection` is the same case, earlier: the Dock has not built the object at all.
    func startReceiving(resendingThrough connection: (any DockBadgeConnectionCalls)?) {
        isReceiving = true
        guard !hasAskedForResend else { return }
        guard let connection else {
            #log(.default, "The Dock's Notification Center connection is not built yet; it will send every badge when it authenticates")
            return
        }
        guard connection.hasConnection else {
            #log(.default, "The Dock has not opened its Notification Center connection yet; it will send every badge when it authenticates")
            return
        }
        hasAskedForResend = true
        connection.sendConnectionAuthentication()
        #log(.default, "Asked Notification Center to send every badge again")
    }

    /// Records the count usernoted sent for one application; 0 removes its badge.
    func recordBadgeCount(_ count: UInt64, bundleIdentifier: String) {
        let key = bundleIdentifier.lowercased()
        let label = count == 0 ? nil : String(count)
        guard labels[key] != label else { return }
        labels[key] = label
        #log(.info, "Notification Center badge: \(key, privacy: .public) \(label ?? "none", privacy: .public)")
        notify(BadgeLabelUpdate(changes: [.label(label, bundleIdentifier: key, source: .notificationCenter)]))
    }

    /// Records the applications whose badges the user turned off, replacing the previous set.
    func recordDisabledBundleIdentifiers(_ bundleIdentifiers: Set<String>) {
        let lowercasedBundleIdentifiers = Set(bundleIdentifiers.map { $0.lowercased() })
        guard disabledBundleIdentifiers != lowercasedBundleIdentifiers else { return }
        disabledBundleIdentifiers = lowercasedBundleIdentifiers
        #log(.info, "Notification Center badges turned off for \(lowercasedBundleIdentifiers.count, privacy: .public) application(s)")
        notify(BadgeLabelUpdate(changes: [.disabledBundleIdentifiers(lowercasedBundleIdentifiers)]))
    }

    /// Calls `observer` with every change from now on, until ``removeObserver(_:)`` with what this returned.
    func addObserver(_ observer: @escaping @MainActor (BadgeLabelUpdate) -> Void) -> Int {
        let identifier = nextObserverIdentifier
        nextObserverIdentifier += 1
        observers[identifier] = observer
        return identifier
    }

    func removeObserver(_ identifier: Int) {
        observers[identifier] = nil
    }

    private func notify(_ update: BadgeLabelUpdate) {
        for identifier in observers.keys.sorted() {
            observers[identifier]?(update)
        }
    }

    /// Runs `body` with ``shared`` on the main actor: at once when called there, as the Dock's handlers are,
    /// otherwise on the main queue's next turn.
    nonisolated static func onMainActor(_ body: @escaping @MainActor @Sendable (DockNotificationBadges) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(shared) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { body(shared) }
            }
        }
    }
}

/// What the Dock's handlers find in usernoted's messages, read the way they read it.
///
/// Read on whatever thread the handler runs on, so that only plain values cross to the main actor.
enum DockNotificationBadgeMessage {
    static let bundleIdentifierKey = "bundle_identifier"
    static let badgeCountKey = "badge_count"
    static let disabledBundleIdentifiersKey = "bundle_identifiers"

    /// The application and its count in a badge message (`message_type` 1); nil when `message` is not a dictionary
    /// or names no application, which the Dock ignores too. A missing count is 0, as `xpc_dictionary_get_uint64`
    /// gives it to the Dock.
    static func badgeCount(in message: AnyObject?) -> (bundleIdentifier: String, count: UInt64)? {
        guard
            let dictionary = dictionary(message),
            let bundleIdentifier = xpc_dictionary_get_string(dictionary, bundleIdentifierKey)
        else { return nil }
        return (String(cString: bundleIdentifier), xpc_dictionary_get_uint64(dictionary, badgeCountKey))
    }

    /// The applications listed in a message about turned-off badges (`message_type` 2); empty when the list is
    /// missing, which the Dock takes as no application; nil when `message` is not a dictionary.
    static func disabledBundleIdentifiers(in message: AnyObject?) -> Set<String>? {
        guard let dictionary = dictionary(message) else { return nil }
        guard
            let array = xpc_dictionary_get_value(dictionary, disabledBundleIdentifiersKey),
            xpc_get_type(array) == XPC_TYPE_ARRAY
        else { return [] }
        var bundleIdentifiers: Set<String> = []
        xpc_array_apply(array) { _, element in
            if xpc_get_type(element) == XPC_TYPE_STRING, let bundleIdentifier = xpc_string_get_string_ptr(element) {
                bundleIdentifiers.insert(String(cString: bundleIdentifier))
            }
            return true
        }
        return bundleIdentifiers
    }

    private static func dictionary(_ message: AnyObject?) -> xpc_object_t? {
        guard let message, let object = message as? xpc_object_t, xpc_get_type(object) == XPC_TYPE_DICTIONARY else {
            return nil
        }
        return object
    }
}

/// The one call made on the Dock's `DockNotificationCenterBadgeConnection`, behind a protocol so that what guards it
/// can be tested without the Dock.
@MainActor
protocol DockBadgeConnectionCalls: AnyObject {
    /// Whether the Dock's connection to usernoted is open.
    var hasConnection: Bool { get }
    /// Sends usernoted the authentication message, which it answers by sending every badge again.
    func sendConnectionAuthentication()
}

/// The Dock's `DockNotificationCenterBadgeConnection`, found in its data sections by what the global holds
/// (``DockBarReference/notificationCenterBadgeConnection``).
///
/// `_send_connection_authentication` sends on the `_connection` ivar without looking, so before every call the
/// ivar is read — by name, after its type was checked on the object's own class, never by a recorded offset — and
/// nothing is sent while it is nil. The ivar and the method are the same on every Dock from 26.0 to 27.2.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "LiveDockBadgeConnection")
@MainActor
final class LiveDockBadgeConnection: DockBadgeConnectionCalls {
    /// `NSObject<OS_xpc_object> *_connection`, the Dock's connection to `com.apple.usernoted.dock`.
    nonisolated static let connectionInstanceVariableName = "_connection"
    nonisolated static let connectionInstanceVariableTypeEncoding = "@\"NSObject<OS_xpc_object>\""

    /// Held weakly: the Dock owns it.
    private weak var badgeConnection: NSObject?
    private let connectionInstanceVariable: Ivar

    /// Nil when `badgeConnection` is not the Dock's class, or its method or ivar changed.
    init?(_ badgeConnection: NSObject) {
        guard DockNotificationCenterBadgeConnectionAccessImplementation(badgeConnection) != nil else {
            #log(.error, "The Dock's Notification Center connection changed; not asking it to resend the badges")
            return nil
        }
        guard
            let connectionClass = object_getClass(badgeConnection),
            let instanceVariable = class_getInstanceVariable(connectionClass, Self.connectionInstanceVariableName),
            let instanceVariableTypeEncoding = ivar_getTypeEncoding(instanceVariable),
            String(cString: instanceVariableTypeEncoding) == Self.connectionInstanceVariableTypeEncoding
        else {
            #log(.error, "-[\(String(cString: object_getClassName(badgeConnection)), privacy: .public) \(Self.connectionInstanceVariableName, privacy: .public)] is missing or changed; not asking it to resend the badges")
            return nil
        }
        self.badgeConnection = badgeConnection
        self.connectionInstanceVariable = instanceVariable
    }

    /// The Dock's instance as it is now; nil when it is not built yet or does not match.
    static var current: LiveDockBadgeConnection? {
        DockBarReference.notificationCenterBadgeConnection.flatMap(LiveDockBadgeConnection.init)
    }

    var hasConnection: Bool {
        guard let badgeConnection else { return false }
        return object_getIvar(badgeConnection, connectionInstanceVariable) != nil
    }

    func sendConnectionAuthentication() {
        guard hasConnection, let badgeConnection else { return }
        DockNotificationCenterBadgeConnectionAccessImplementation(badgeConnection)?._send_connection_authentication()
    }
}

/// `-[DockNotificationCenterBadgeConnection _send_connection_authentication]`, apart from ``DockHostInterface``:
/// without it only the resend goes. The Swift name is the Dock's selector, which the proxy derives it from.
@RuntimeClassProxy("DockNotificationCenterBadgeConnection")
protocol DockNotificationCenterBadgeConnectionAccess {
    /// Sends `message_type` 1 on `_connection`, which must not be nil.
    func _send_connection_authentication()
}
