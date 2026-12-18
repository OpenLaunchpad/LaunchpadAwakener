import Foundation

/// Tells a showing when its live icons may show something else: the day has changed, the clock has been set, the
/// time zone or the language has changed.
///
/// Calendar's Dock tile plug-in redrew on the day changing; this listens for the same changes, and also wakes at
/// the start of the next day on the wall clock, which keeps on time across sleep. Only runs while a springboard is
/// shown: the interface starts it as it opens, and ``SpringboardInterface/tearDown()`` stops it. A change it reports
/// costs nothing when the icons have not changed: the provider has them cached by what they show.
@MainActor
final class SpringboardLiveIcons {
    private let notificationCenter: NotificationCenter
    private let currentCalendar: () -> Calendar
    private let now: () -> Date
    private let iconsMayHaveChanged: @MainActor () -> Void
    private var observers: [any NSObjectProtocol] = []
    private var dayBoundaryTimer: DispatchSourceTimer?

    /// What changes the day, or how the day is told. Foundation posts these on the default center.
    static let changeNotificationNames: [Notification.Name] = [
        .NSCalendarDayChanged,
        .NSSystemClockDidChange,
        .NSSystemTimeZoneDidChange,
        NSLocale.currentLocaleDidChangeNotification,
    ]

    /// How long after midnight the timer wakes, so the new day has begun on every clock that reads it.
    private static let dayBoundaryMargin: TimeInterval = 1

    /// - Parameter iconsMayHaveChanged: Called on the main thread whenever the live icons may show something else.
    init(
        notificationCenter: NotificationCenter = .default,
        currentCalendar: @escaping () -> Calendar = { Calendar.current },
        now: @escaping () -> Date = { Date() },
        iconsMayHaveChanged: @escaping @MainActor () -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.currentCalendar = currentCalendar
        self.now = now
        self.iconsMayHaveChanged = iconsMayHaveChanged
    }

    var isRunning: Bool {
        !observers.isEmpty
    }

    func start() {
        guard !isRunning else { return }
        observers = Self.changeNotificationNames.map { notificationName in
            notificationCenter.addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reportChange()
                }
            }
        }
        scheduleDayBoundaryTimer()
    }

    func stop() {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        observers = []
        dayBoundaryTimer?.cancel()
        dayBoundaryTimer = nil
    }

    private func reportChange() {
        guard isRunning else { return }
        // The clock or the time zone may have moved the next midnight.
        scheduleDayBoundaryTimer()
        iconsMayHaveChanged()
    }

    /// How long from `date` until the next day begins in `calendar`, plus the margin.
    static func delayUntilNextDay(after date: Date, in calendar: Calendar) -> TimeInterval {
        let startOfNextDay = calendar.nextDate(after: date, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
            ?? date.addingTimeInterval(24 * 60 * 60)
        return startOfNextDay.timeIntervalSince(date) + dayBoundaryMargin
    }

    private func scheduleDayBoundaryTimer() {
        dayBoundaryTimer?.cancel()
        let delay = Self.delayUntilNextDay(after: now(), in: currentCalendar())
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // A wall-clock deadline: it counts the time asleep, which an uptime deadline would not.
        timer.schedule(wallDeadline: .now() + delay, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.reportChange()
            }
        }
        dayBoundaryTimer = timer
        timer.resume()
    }
}
