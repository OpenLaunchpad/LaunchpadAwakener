import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces

/// The icons that show the time: the Calendar's shows the day.
///
/// macOS 15's Launchpad took them from the applications' Dock tile plug-ins. Both hosts draw them here instead,
/// with IconServices and the descriptor every other icon is rendered for, so they follow the icon style the
/// same way. Calendar's plug-in draws its icon with CalendarUIKit's `-[ISIcon initWithDate:calendar:format:]`;
/// so does this.
package enum LiveIconRenderer {
    package static let calendarBundleIdentifier = "com.apple.iCal"
    package static let clockBundleIdentifier = "com.apple.clock"

    /// What an application's icon shows of the time.
    package enum Kind: Sendable, Equatable {
        /// The day: the Calendar.
        case calendar
    }

    /// The live icon `bundleIdentifier` has, if any. Bundle identifiers are compared ignoring case, as
    /// LaunchServices compares them.
    package static func kind(forBundleIdentifier bundleIdentifier: String) -> Kind? {
        if bundleIdentifier.caseInsensitiveCompare(calendarBundleIdentifier) == .orderedSame {
            return .calendar
        }
        return nil
    }

    /// The Calendar's icon for the day `date` falls on in `calendar`, rendered for `descriptor`. Blocks while
    /// IconServices renders, so call it on the render queue. Nil when CalendarUIKit does not draw it.
    package static func makeCalendarImage(for date: Date, calendar: Calendar, descriptor: NSObject) -> CGImage? {
        guard let descriptor = descriptor as? ISImageDescriptor, let icon = ISIcon(date: date, calendar: calendar, format: 0) else {
            return nil
        }
        icon.prepareImages(forImageDescriptors: [descriptor])
        return icon.image(forImageDescriptor: descriptor)?.cgImage
    }

    /// Everything the Calendar's icon for `date` depends on, as text: the day in `calendar`, and the calendar,
    /// time zone and language it is told in. Two dates with the same content draw the same icon.
    package static func calendarContent(for date: Date, calendar: Calendar) -> String {
        let day = calendar.dateComponents([.era, .year, .month, .day], from: date)
        let dayDescription = [day.era, day.year, day.month, day.day].map { String($0 ?? 0) }.joined(separator: "-")
        return "\(dayDescription) \(calendar.identifier) \(calendar.timeZone.identifier) \(calendar.locale?.identifier ?? "")"
    }
}
