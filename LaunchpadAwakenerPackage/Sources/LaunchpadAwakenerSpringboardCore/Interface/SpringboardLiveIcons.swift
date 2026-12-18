import Foundation
import LaunchpadAwakenerPrivateInterfaces

/// Tells a showing when its live icons may show something else: a new minute (or second) has begun, the day has
/// changed, the clock has been set, the time zone or the language has changed, or the icon appearance has.
///
/// Calendar's and Clock's Dock tile plug-ins redrew on the same changes; this listens for them, and also wakes on
/// the wall clock at the start of the next minute — the next second while the Clock's second hand shows — and of
/// the next day, which keeps on time across sleep. Unlike Clock's plug-in it redraws at once when the icon
/// appearance changes, rather than at the next minute. Only runs while a springboard is shown: the interface starts
/// it as it opens, and ``SpringboardInterface/tearDown()`` stops it. A change it reports costs nothing when the
/// icons have not changed: the provider has them cached by what they show.
@MainActor
final class SpringboardLiveIcons {
    /// What has changed.
    enum Change: Equatable {
        /// The time, or how it is told: the icons may show another day, minute or second.
        case time
        /// The icon appearance: the icons look different.
        case iconAppearance
    }

    private let notificationCenter: NotificationCenter
    private let iconAppearanceNotificationCenter: NotificationCenter
    private let currentCalendar: () -> Calendar
    private let now: () -> Date
    private let showsSecondHand: () -> Bool
    private let iconsMayHaveChanged: @MainActor (Change) -> Void
    private var observers: [(center: NotificationCenter, observer: any NSObjectProtocol)] = []
    private var dayBoundaryTimer: DispatchSourceTimer?
    private var clockTimer: DispatchSourceTimer?
    /// How long the clock's timer was set to wait when it was last scheduled; nil while stopped.
    private(set) var nextClockTickDelay: TimeInterval?

    /// What changes the day or the time, or how they are told. Foundation posts these on the default center.
    static let changeNotificationNames: [Notification.Name] = [
        .NSCalendarDayChanged,
        .NSSystemClockDidChange,
        .NSSystemTimeZoneDidChange,
        NSLocale.currentLocaleDidChangeNotification,
    ]

    /// Posted on ``systemIconAppearanceNotificationCenter`` when the user picks another icon appearance. AppKit,
    /// which the springboard does not link, passes it on as `NSWorkspaceIconAppearanceConfigurationDidChangeNotification`,
    /// the notification Clock's plug-in listens for.
    static let iconAppearanceChangeNotificationName = Notification.Name.slsCoordinatedIconAppearanceConfigurationChangeNotificationName

    /// SkyLight's notification centre for changes the window server coordinates; both hosts have a window server
    /// connection, so it hears of them.
    static var systemIconAppearanceNotificationCenter: NotificationCenter {
        SLSCoordinatedLocalNotificationCenter()
    }

    /// How long after midnight the day's timer wakes, so the new day has begun on every clock that reads it.
    private static let dayBoundaryMargin: TimeInterval = 1
    /// How long after a new minute or second the clock's timer wakes, so the time read then is already the new one.
    static let clockTickMargin: TimeInterval = 0.05

    /// - Parameters:
    ///   - showsSecondHand: Whether the Clock's second hand shows, asked each time the clock's timer is set: it
    ///     then wakes each second instead of each minute.
    ///   - iconsMayHaveChanged: Called on the main thread whenever the live icons may show something else.
    init(
        notificationCenter: NotificationCenter = .default,
        iconAppearanceNotificationCenter: NotificationCenter = SpringboardLiveIcons.systemIconAppearanceNotificationCenter,
        currentCalendar: @escaping () -> Calendar = { Calendar.current },
        now: @escaping () -> Date = { Date() },
        showsSecondHand: @escaping () -> Bool = { false },
        iconsMayHaveChanged: @escaping @MainActor (Change) -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.iconAppearanceNotificationCenter = iconAppearanceNotificationCenter
        self.currentCalendar = currentCalendar
        self.now = now
        self.showsSecondHand = showsSecondHand
        self.iconsMayHaveChanged = iconsMayHaveChanged
    }

    var isRunning: Bool {
        !observers.isEmpty
    }

    func start() {
        guard !isRunning else { return }
        observers = Self.changeNotificationNames.map { notificationName in
            let observer = notificationCenter.addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] notification in
                let isTimeZoneChange = notification.name == .NSSystemTimeZoneDidChange
                MainActor.assumeIsolated {
                    self?.reportTimeChange(isTimeZoneChange: isTimeZoneChange)
                }
            }
            return (notificationCenter, observer)
        }
        let iconAppearanceObserver = iconAppearanceNotificationCenter.addObserver(
            forName: Self.iconAppearanceChangeNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Wait for the rest of this turn of the run loop: the host's own icon style may be updated by another
            // observer of the same notification.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.reportIconAppearanceChange()
                }
            }
        }
        observers.append((iconAppearanceNotificationCenter, iconAppearanceObserver))
        scheduleDayBoundaryTimer()
        scheduleClockTimer()
    }

    func stop() {
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers = []
        dayBoundaryTimer?.cancel()
        dayBoundaryTimer = nil
        clockTimer?.cancel()
        clockTimer = nil
        nextClockTickDelay = nil
    }

    private func reportTimeChange(isTimeZoneChange: Bool) {
        guard isRunning else { return }
        if isTimeZoneChange {
            // As Clock's plug-in does: the system time zone is cached until it is reset.
            NSTimeZone.resetSystemTimeZone()
        }
        // The clock or the time zone may have moved the next midnight, and the clock the next minute.
        scheduleDayBoundaryTimer()
        scheduleClockTimer()
        iconsMayHaveChanged(.time)
    }

    private func reportIconAppearanceChange() {
        guard isRunning else { return }
        iconsMayHaveChanged(.iconAppearance)
    }

    /// How long from `date` until the next day begins in `calendar`, plus the margin.
    static func delayUntilNextDay(after date: Date, in calendar: Calendar) -> TimeInterval {
        let startOfNextDay = calendar.nextDate(after: date, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
            ?? date.addingTimeInterval(24 * 60 * 60)
        return startOfNextDay.timeIntervalSince(date) + dayBoundaryMargin
    }

    /// How long from `date` until the next whole `interval` — a minute or a second — plus the margin. Minutes are
    /// counted from the reference date, a whole minute in every time zone of today.
    static func delayUntilNextTick(after date: Date, interval: TimeInterval) -> TimeInterval {
        let elapsed = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: interval)
        let intoTick = elapsed < 0 ? elapsed + interval : elapsed
        return interval - intoTick + clockTickMargin
    }

    private func scheduleDayBoundaryTimer() {
        dayBoundaryTimer?.cancel()
        dayBoundaryTimer = Self.makeWallClockTimer(after: Self.delayUntilNextDay(after: now(), in: currentCalendar()), leeway: .seconds(1)) { [weak self] in
            self?.reportTimeChange(isTimeZoneChange: false)
        }
    }

    private func scheduleClockTimer() {
        clockTimer?.cancel()
        let delay = Self.delayUntilNextTick(after: now(), interval: showsSecondHand() ? 1 : 60)
        nextClockTickDelay = delay
        clockTimer = Self.makeWallClockTimer(after: delay, leeway: .milliseconds(20)) { [weak self] in
            guard let self, isRunning else { return }
            scheduleClockTimer()
            iconsMayHaveChanged(.time)
        }
    }

    /// A timer that fires once, `delay` from now on the wall clock: it counts the time asleep, which an uptime
    /// deadline would not.
    private static func makeWallClockTimer(after delay: TimeInterval, leeway: DispatchTimeInterval, handler: @escaping @MainActor () -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + delay, leeway: leeway)
        timer.setEventHandler {
            MainActor.assumeIsolated {
                handler()
            }
        }
        timer.resume()
        return timer
    }
}
