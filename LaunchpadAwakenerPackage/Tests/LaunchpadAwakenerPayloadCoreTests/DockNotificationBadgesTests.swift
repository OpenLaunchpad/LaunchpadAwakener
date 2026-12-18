import Foundation
import ObjCRuntimeToolbox
import ObjectiveC
import os
@testable import LaunchpadAwakenerPayloadCore
import LaunchpadAwakenerSpringboardCore
import Testing
import XPC

/// Notification Center's badges in the injected springboard: the two hooks on the Dock's
/// `DockNotificationCenterBadgeConnection`, asking usernoted to resend everything once, and the badge source
/// that puts them together with the running applications' own labels.
///
/// The Dock's class is stood in for by one registered under its own name, with the methods and the ivar the
/// payload touches and the encodings read from every Dock from 26.0 to 27.2; so the real proxy, the real ivar
/// check and the real hooks run against it. The messages are real XPC dictionaries, built here, that never
/// travel.
@Suite("Notification Center badges", .serialized)
@MainActor
struct DockNotificationBadgesTests {
    @Test("a badge count is recorded after the Dock has handled it, and a count of 0 removes it")
    func recordsBadgeCountsAfterDockHandlesThem() throws {
        try FakeDockBadgeConnection.installHooks()
        let connection = FakeDockBadgeConnection.makeInstance()
        let bundleIdentifier = "com.Example.Messages-\(UUID().uuidString)"
        let key = bundleIdentifier.lowercased()
        var updates: [BadgeLabelUpdate] = []
        let observerIdentifier = DockNotificationBadges.shared.addObserver { updates.append($0) }
        defer { DockNotificationBadges.shared.removeObserver(observerIdentifier) }

        connection.perform(
            NSSelectorFromString("_handleDockBadgeSet:"),
            with: FakeDockBadgeConnection.badgeSetMessage(bundleIdentifier: bundleIdentifier, count: 250)
        )

        let dockCalls = FakeDockBadgeConnection.calls(on: connection)
        #expect(dockCalls.map(\.selectorName) == ["_handleDockBadgeSet:"])
        #expect(dockCalls.first?.recordedLabel == nil, "the Dock's own handling runs before anything is recorded")
        #expect(DockNotificationBadges.shared.labels[key] == "250")
        #expect(updates == [BadgeLabelUpdate(changes: [.label("250", bundleIdentifier: key, source: .notificationCenter)])])

        connection.perform(
            NSSelectorFromString("_handleDockBadgeSet:"),
            with: FakeDockBadgeConnection.badgeSetMessage(bundleIdentifier: bundleIdentifier, count: 0)
        )

        #expect(FakeDockBadgeConnection.calls(on: connection).last?.recordedLabel == "250")
        #expect(DockNotificationBadges.shared.labels[key] == nil)
        #expect(updates.last == BadgeLabelUpdate(changes: [.label(nil, bundleIdentifier: key, source: .notificationCenter)]))
    }

    @Test("the set of applications with badges turned off is recorded lowercased, and replaced by the next one")
    func tracksDisabledBundleIdentifiers() throws {
        try FakeDockBadgeConnection.installHooks()
        let connection = FakeDockBadgeConnection.makeInstance()
        var updates: [BadgeLabelUpdate] = []
        let observerIdentifier = DockNotificationBadges.shared.addObserver { updates.append($0) }
        defer { DockNotificationBadges.shared.removeObserver(observerIdentifier) }

        connection.perform(
            NSSelectorFromString("_handleDisabledBadgesSet:"),
            with: FakeDockBadgeConnection.disabledBadgesMessage(bundleIdentifiers: ["com.example.mail", "COM.Example.Podcasts"])
        )

        #expect(FakeDockBadgeConnection.calls(on: connection).map(\.selectorName) == ["_handleDisabledBadgesSet:"])
        #expect(DockNotificationBadges.shared.disabledBundleIdentifiers == ["com.example.mail", "com.example.podcasts"])
        #expect(updates == [BadgeLabelUpdate(changes: [.disabledBundleIdentifiers(["com.example.mail", "com.example.podcasts"])])])

        // A message without the list is an empty set to the Dock too.
        connection.perform(
            NSSelectorFromString("_handleDisabledBadgesSet:"),
            with: FakeDockBadgeConnection.disabledBadgesMessage(bundleIdentifiers: nil)
        )

        #expect(DockNotificationBadges.shared.disabledBundleIdentifiers.isEmpty)
        #expect(updates.last == BadgeLabelUpdate(changes: [.disabledBundleIdentifiers([])]))
    }

    @Test("once the hooks are in, usernoted is asked to resend every badge, once")
    func asksUsernotedToResendOnLoad() throws {
        let connection = FakeDockBadgeConnection.makeInstance(withOpenConnection: true)
        let liveConnection = try #require(LiveDockBadgeConnection(connection))
        let badges = DockNotificationBadges()

        #expect(liveConnection.hasConnection)
        badges.startReceiving(resendingThrough: liveConnection)
        badges.startReceiving(resendingThrough: liveConnection)

        #expect(badges.isReceiving)
        #expect(FakeDockBadgeConnection.calls(on: connection).map(\.selectorName) == ["_send_connection_authentication"])
    }

    @Test("without an open connection nothing is sent, which would crash the Dock; the Dock authenticates by itself later")
    func skipsResendWhenConnectionIsNil() throws {
        let connection = FakeDockBadgeConnection.makeInstance(withOpenConnection: false)
        let liveConnection = try #require(LiveDockBadgeConnection(connection))
        let badges = DockNotificationBadges()

        #expect(!liveConnection.hasConnection)
        badges.startReceiving(resendingThrough: liveConnection)
        #expect(FakeDockBadgeConnection.calls(on: connection).isEmpty)
        #expect(badges.isReceiving, "the hooks still hear the Dock's own authentication")

        // No connection object at all: the Dock has not built it yet.
        let otherBadges = DockNotificationBadges()
        otherBadges.startReceiving(resendingThrough: nil)
        #expect(otherBadges.isReceiving)
    }

    @Test("a Dock whose badge methods changed loses Notification Center's badges and nothing else")
    func losesOnlyBadgesWhenSignaturesMismatch() {
        // A batch of its own, kept out of every other batch and out of the methods checked before any hook.
        let badgeClassNames = Set(PayloadHooks.badgeDescriptors().map(\.className))
        #expect(badgeClassNames == ["DockNotificationCenterBadgeConnection"])
        let otherBatches = PayloadHooks.springboardDescriptors() + PayloadHooks.optionalDescriptors() + DockTileIconHooks.candidates.flatMap { $0 }
        #expect(Set(otherBatches.map(\.className)).isDisjoint(with: badgeClassNames))
        #expect(!DockHostInterface.requiredMethods.map(\.className).contains("DockNotificationCenterBadgeConnection"))

        // The same hooks against a class whose `_handleDisabledBadgesSet:` takes an integer: none goes in.
        let mismatchedClassName = FakeDockBadgeConnection.registerMismatchedClass()
        let mismatchedHooks = DockNotificationBadgeHooks.descriptors().map { descriptor in
            RuntimeMethodHook.Descriptor(
                className: mismatchedClassName,
                selector: descriptor.selector,
                isInstanceMethod: descriptor.isInstanceMethod,
                expectedTypeEncoding: descriptor.expectedTypeEncoding,
                makeReplacement: descriptor.makeReplacement
            )
        }
        #expect(PayloadEntry.installBadgeHooks(mismatchedHooks) == 0)
        #expect(!RuntimeMethodHook.isInstalled(className: mismatchedClassName, selector: NSSelectorFromString("_handleDockBadgeSet:")))

        // The springboard still gets the running applications' badges, and only those.
        let applicationLabels = RecordingBadgeSource()
        let source = DockBadgeSource(applicationLabels: applicationLabels, notificationBadges: DockNotificationBadges())
        var updates: [BadgeLabelUpdate] = []
        source.start { updates.append($0) }
        applicationLabels.report(BadgeLabelUpdate(changes: [.replaceAll(source: .application, labels: ["com.example.mail": "3"])]))
        source.stop()

        #expect(applicationLabels.startCount == 1)
        #expect(applicationLabels.stopCount >= 1)
        #expect(updates == [BadgeLabelUpdate(changes: [.replaceAll(source: .application, labels: ["com.example.mail": "3"])])])
    }

    @Test("the source reports what was recorded before it started, then each change, until it stops")
    func badgeSourceReportsRecordedBadgesThenChanges() {
        let badges = DockNotificationBadges()
        badges.startReceiving(resendingThrough: nil)
        badges.recordBadgeCount(250, bundleIdentifier: "com.apple.MobileSMS")
        badges.recordDisabledBundleIdentifiers(["com.example.mail"])
        let applicationLabels = RecordingBadgeSource()
        let source = DockBadgeSource(applicationLabels: applicationLabels, notificationBadges: badges)
        var updates: [BadgeLabelUpdate] = []

        source.start { updates.append($0) }
        badges.recordBadgeCount(1, bundleIdentifier: "com.apple.mobilephone")
        source.stop()
        badges.recordBadgeCount(2, bundleIdentifier: "com.apple.mobilephone")

        #expect(applicationLabels.startCount == 1)
        #expect(updates == [
            BadgeLabelUpdate(changes: [
                .disabledBundleIdentifiers(["com.example.mail"]),
                .replaceAll(source: .notificationCenter, labels: ["com.apple.mobilesms": "250"]),
            ]),
            BadgeLabelUpdate(changes: [.label("1", bundleIdentifier: "com.apple.mobilephone", source: .notificationCenter)]),
        ])
    }
}

/// Stands in for ``RunningApplicationStatusLabels``: reports what the test hands it, while started.
@MainActor
private final class RecordingBadgeSource: SpringboardBadgeSource {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var update: (@MainActor (BadgeLabelUpdate) -> Void)?

    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        startCount += 1
        self.update = update
    }

    func stop() {
        stopCount += 1
        update = nil
    }

    func report(_ badgeLabelUpdate: BadgeLabelUpdate) {
        update?(badgeLabelUpdate)
    }
}

/// The Dock's `DockNotificationCenterBadgeConnection`, registered in this process under its own name.
///
/// Each method records that it ran, on which instance, and — for `_handleDockBadgeSet:` — what the springboard had
/// recorded for that application at that moment, which is how the tests tell that the Dock ran first.
private enum FakeDockBadgeConnection {
    struct Call: Sendable {
        let receiver: ObjectIdentifier
        let selectorName: String
        let recordedLabel: String?
    }

    static let className = "DockNotificationCenterBadgeConnection"
    /// Every Dock from 26.0 to 27.2: `NSObject<OS_xpc_object> *_connection`, at offset 16.
    static let connectionInstanceVariableTypeEncoding = "@\"NSObject<OS_xpc_object>\""

    private static let recordedCalls = OSAllocatedUnfairLock<[Call]>(initialState: [])

    static func calls(on receiver: NSObject) -> [Call] {
        let receiverIdentifier = ObjectIdentifier(receiver)
        return recordedCalls.withLock { calls in calls.filter { $0.receiver == receiverIdentifier } }
    }

    private static func record(_ receiver: AnyObject, _ selectorName: String, recordedLabel: String? = nil) {
        let call = Call(receiver: ObjectIdentifier(receiver), selectorName: selectorName, recordedLabel: recordedLabel)
        recordedCalls.withLock { calls in calls.append(call) }
    }

    private static let registeredClass: AnyClass = registerClass(
        named: className,
        disabledBadgesSetTypeEncoding: "v24@0:8@16"
    )

    private static let mismatchedClass: AnyClass = registerClass(
        named: "LaunchpadAwakenerTestsMismatchedBadgeConnection",
        disabledBadgesSetTypeEncoding: "v24@0:8q16"
    )

    /// The name of a class like the Dock's whose `_handleDisabledBadgesSet:` takes an integer.
    static func registerMismatchedClass() -> String {
        NSStringFromClass(mismatchedClass)
    }

    private static let hookInstallation: Result<Void, RuntimeMethodHook.InstallationFailure> = {
        _ = registeredClass
        do {
            try RuntimeMethodHook.installAtomically(DockNotificationBadgeHooks.descriptors())
            return .success(())
        } catch let failure as RuntimeMethodHook.InstallationFailure {
            return .failure(failure)
        } catch {
            preconditionFailure("installAtomically(_:) only throws InstallationFailure")
        }
    }()

    static func installHooks() throws {
        try hookInstallation.get()
    }

    static func makeInstance(withOpenConnection hasOpenConnection: Bool = false) -> NSObject {
        let instance = (registeredClass as! NSObject.Type).init()
        // A new instance can take the address of one an earlier test let go of; its calls are not this one's.
        let instanceIdentifier = ObjectIdentifier(instance)
        recordedCalls.withLock { calls in calls.removeAll { $0.receiver == instanceIdentifier } }
        if hasOpenConnection, let instanceVariable = class_getInstanceVariable(registeredClass, "_connection") {
            // Any XPC object will do: the fake never sends on it.
            object_setIvarWithStrongDefault(instance, instanceVariable, xpc_dictionary_create(nil, nil, 0))
        }
        return instance
    }

    static func badgeSetMessage(bundleIdentifier: String, count: UInt64) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "message_type", 1)
        xpc_dictionary_set_string(message, "bundle_identifier", bundleIdentifier)
        xpc_dictionary_set_uint64(message, "badge_count", count)
        return message
    }

    static func disabledBadgesMessage(bundleIdentifiers: [String]?) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "message_type", 2)
        if let bundleIdentifiers {
            let array = xpc_array_create(nil, 0)
            for bundleIdentifier in bundleIdentifiers {
                xpc_array_set_string(array, XPC_ARRAY_APPEND, bundleIdentifier)
            }
            xpc_dictionary_set_value(message, "bundle_identifiers", array)
        }
        return message
    }

    private static func registerClass(named name: String, disabledBadgesSetTypeEncoding: String) -> AnyClass {
        guard let newClass = objc_allocateClassPair(NSObject.self, name, 0) else {
            preconditionFailure("\(name) is already registered in this process")
        }
        class_addIvar(newClass, "_needsAuthentication", 1, 0, "B")
        class_addIvar(
            newClass,
            "_connection",
            MemoryLayout<UnsafeRawPointer>.size,
            UInt8(MemoryLayout<UnsafeRawPointer>.alignment.trailingZeroBitCount),
            connectionInstanceVariableTypeEncoding
        )

        let handleDockBadgeSet: @convention(block) (AnyObject, AnyObject?) -> Void = { receiver, message in
            let recordedLabel = DockNotificationBadgeMessage.badgeCount(in: message).flatMap { badgeCount in
                MainActor.assumeIsolated {
                    DockNotificationBadges.shared.labels[badgeCount.bundleIdentifier.lowercased()]
                }
            }
            record(receiver, "_handleDockBadgeSet:", recordedLabel: recordedLabel)
        }
        let handleDisabledBadgesSet: @convention(block) (AnyObject, AnyObject?) -> Void = { receiver, _ in
            record(receiver, "_handleDisabledBadgesSet:")
        }
        let sendConnectionAuthentication: @convention(block) (AnyObject) -> Void = { receiver in
            record(receiver, "_send_connection_authentication")
        }
        class_addMethod(newClass, NSSelectorFromString("_handleDockBadgeSet:"), imp_implementationWithBlock(handleDockBadgeSet), "v24@0:8@16")
        class_addMethod(
            newClass,
            NSSelectorFromString("_handleDisabledBadgesSet:"),
            imp_implementationWithBlock(handleDisabledBadgesSet),
            disabledBadgesSetTypeEncoding
        )
        class_addMethod(
            newClass,
            NSSelectorFromString("_send_connection_authentication"),
            imp_implementationWithBlock(sendConnectionAuthentication),
            "v16@0:8"
        )
        objc_registerClassPair(newClass)
        return newClass
    }
}
