import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import ObjectiveC
import OSToolbox
import Synchronization

/// A framework loaded the first time something needs it rather than linked, so that the processes the springboard
/// lives in — the Dock above all — neither carry it and everything it links from the start nor fail to launch
/// without it.
///
/// It counts as there once it has loaded and a class of the caller's choosing responds to a method it adds. Loading
/// is tried once; whatever came of it holds from then on. Loading blocks, so do it off the main thread.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "OnDemandFramework")
package final class OnDemandFramework: Sendable {
    private enum LoadState {
        case notTried
        case loaded
        case unavailable
    }

    /// The framework's binary.
    package let path: String
    private let requiredInstanceMethod: Selector
    private let requiredClassName: String
    /// What came of loading, and how many times it has been tried. `Synchronization`'s rather than OSToolbox's.
    private let loading = Synchronization.Mutex((state: LoadState.notTried, attemptCount: 0))

    /// - Parameters:
    ///   - requiredInstanceMethod: The method the framework adds, which `requiredClass`'s instances must respond to
    ///     once it has loaded.
    package init(path: String, requiredInstanceMethod: Selector, of requiredClass: AnyClass) {
        self.path = path
        self.requiredInstanceMethod = requiredInstanceMethod
        requiredClassName = NSStringFromClass(requiredClass)
    }

    /// How many times loading has been tried: never more than once.
    package var loadAttemptCount: Int {
        loading.withLock { $0.attemptCount }
    }

    /// Loads the framework the first time it is called and says whether it is there, with the method it adds;
    /// afterwards says the same without trying again. The first time it is not there, logs an error once.
    package func load() -> Bool {
        loading.withLock { loading in
            switch loading.state {
            case .loaded:
                return true
            case .unavailable:
                return false
            case .notTried:
                loading.attemptCount += 1
                loading.state = tryLoading()
                return loading.state == .loaded
            }
        }
    }

    private func tryLoading() -> LoadState {
        guard dlopen(path, RTLD_LAZY | RTLD_LOCAL) != nil else {
            let reason = dlerror().map { String(cString: $0) } ?? "no reason given"
            #log(.error, "Could not load \(self.path, privacy: .public): \(reason, privacy: .public)")
            return .unavailable
        }
        guard let requiredClass = NSClassFromString(requiredClassName), requiredClass.instancesRespond(to: requiredInstanceMethod) else {
            #log(.error, "\(self.path, privacy: .public) loaded, but \(self.requiredClassName, privacy: .public) does not respond to \(NSStringFromSelector(self.requiredInstanceMethod), privacy: .public)")
            return .unavailable
        }
        return .loaded
    }
}

extension OnDemandFramework {
    /// CalendarUIKit's initializer of the Calendar's icon for a day, which it adds to `ISIcon`.
    package static let calendarIconInitializer = #selector(ISIcon.init(date:calendar:format:))

    /// A fresh CalendarUIKit, not yet loaded: the one the springboard draws the Calendar's icon with is
    /// ``LiveIconRenderer/calendarUIKit``.
    package static func calendarUIKit() -> OnDemandFramework {
        OnDemandFramework(
            path: "/System/Library/PrivateFrameworks/CalendarUIKit.framework/CalendarUIKit",
            requiredInstanceMethod: calendarIconInitializer,
            of: ISIcon.self
        )
    }
}
