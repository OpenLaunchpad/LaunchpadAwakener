import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import ObjectiveC
import Testing

/// The language the Calendar's icon is written in: the system's, as the system's own icon in the Dock is, whatever
/// the host is localized in. The standalone app is localized only in English, so its `Calendar.current` comes in
/// English even when the user writes Chinese.
@Suite("The Calendar's icon's language")
struct CalendarIconLanguageTests {
    private typealias CalendarIconText = LiveIconRenderer.CalendarIconText

    /// Saturday 3 February 2001, at noon in UTC.
    private static let saturday = Date(timeIntervalSinceReferenceDate: 2_851_200 + 43_200)

    /// The largest canvas the springboard draws on.
    private static let canvas = CalendarIconText.Canvas(size: CGSize(width: 128, height: 128), scale: 2)

    /// The user's calendar as a host localized in `hostLocalizations` gets it: `Calendar.current` in the language
    /// Foundation picks for that host.
    private static func hostCalendar(preferredLanguages: [String], userLocaleIdentifier: String, hostLocalizations: [String]) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = CalendarIconText.systemLocale(
            preferredLanguages: preferredLanguages,
            userLocaleIdentifier: userLocaleIdentifier,
            localizations: hostLocalizations
        )
        return calendar
    }

    struct LanguageCase: CustomTestStringConvertible, Sendable {
        let preferredLanguages: [String]
        let userLocaleIdentifier: String
        let hostLocalizations: [String]
        let weekday: String
        let day: String

        var testDescription: String {
            "\(preferredLanguages) in \(userLocaleIdentifier), host localized in \(hostLocalizations)"
        }
    }

    @Test(
        "the weekday and the day are written in the system's language, whatever the host is localized in",
        arguments: [
            // The standalone app, localized only in English, and the Dock, localized in every language.
            LanguageCase(preferredLanguages: ["zh-Hans-CN"], userLocaleIdentifier: "zh_CN", hostLocalizations: ["en"], weekday: "周六", day: "3"),
            LanguageCase(preferredLanguages: ["zh-Hans-CN"], userLocaleIdentifier: "zh_CN", hostLocalizations: ["en", "zh_CN", "ko", "ar"], weekday: "周六", day: "3"),
            // CalendarUIKit's Korean and Arabic strings ask for the full name; Arabic writes the day in its digits.
            LanguageCase(preferredLanguages: ["ko-KR"], userLocaleIdentifier: "ko_KR", hostLocalizations: ["en"], weekday: "토요일", day: "3"),
            LanguageCase(preferredLanguages: ["ar-EG"], userLocaleIdentifier: "ar_EG", hostLocalizations: ["en"], weekday: "السبت", day: "٣"),
            // Western digits the user chose for Arabic stay, though English, the host's language, drops the choice.
            LanguageCase(preferredLanguages: ["ar-EG"], userLocaleIdentifier: "ar_EG@numbers=latn", hostLocalizations: ["en"], weekday: "السبت", day: "3"),
            // A language the system is not localized in gives way to the next one the user prefers.
            LanguageCase(preferredLanguages: ["la", "fr-FR"], userLocaleIdentifier: "fr_FR", hostLocalizations: ["en"], weekday: "Sam.", day: "3"),
            LanguageCase(preferredLanguages: ["en-US"], userLocaleIdentifier: "en_US", hostLocalizations: ["en"], weekday: "Sat", day: "3"),
        ]
    )
    func writesInSystemLanguage(_ languageCase: LanguageCase) throws {
        let hostCalendar = Self.hostCalendar(
            preferredLanguages: languageCase.preferredLanguages,
            userLocaleIdentifier: languageCase.userLocaleIdentifier,
            hostLocalizations: languageCase.hostLocalizations
        )

        let calendar = LiveIconRenderer.calendarInSystemLanguage(
            hostCalendar,
            preferredLanguages: languageCase.preferredLanguages,
            userLocaleIdentifier: languageCase.userLocaleIdentifier
        )

        let locale = try #require(calendar.locale)
        let weekday = CalendarIconText.weekdayText(
            for: Self.saturday,
            calendar: calendar,
            usesFullWeekdayName: CalendarIconText.usesFullWeekdayName(for: locale),
            canvas: Self.canvas
        )
        #expect(weekday == languageCase.weekday)
        #expect(CalendarIconText.dayNumber(for: Self.saturday, calendar: calendar) == languageCase.day)
        #expect(calendar.identifier == hostCalendar.identifier)
        #expect(calendar.timeZone == hostCalendar.timeZone)
    }

    @Test("in the system's language, the icon keeps the user's region: a Chinese weekday in Japan is not red")
    func keepsUserRegion() throws {
        let hostCalendar = Self.hostCalendar(preferredLanguages: ["zh-Hans-CN"], userLocaleIdentifier: "en_JP", hostLocalizations: ["en"])

        let calendar = LiveIconRenderer.calendarInSystemLanguage(hostCalendar, preferredLanguages: ["zh-Hans-CN"], userLocaleIdentifier: "en_JP")

        let locale = try #require(calendar.locale)
        #expect(locale.language.languageCode == .chinese)
        #expect(locale.region == .japan)
        #expect(try #require(CalendarIconText.weekdayColor(appearance: 0, locale: locale)).components == [0, 1])
    }

    @Test(
        "the full weekday name is where CalendarUIKit's strings in the icon's language ask for it, whatever this process's language",
        arguments: [
            ("ko_KR", true), ("ar_EG", true), ("vi_VN", true), ("hu_HU", true),
            ("zh_CN", false), ("en_US", false), ("fr_FR", false), ("ja_JP", false),
        ]
    )
    func readsCalendarUIKitStringsInIconLanguage(localeIdentifier: String, usesFullName: Bool) {
        #expect(CalendarIconText.usesFullWeekdayName(for: Locale(identifier: localeIdentifier)) == usesFullName)
    }

    /// Foundation's private `+[NSLocale _currentLocaleWithBundleLocalizations:disableBundleMatching:]`, which
    /// makes `Locale.current` for a main bundle of given localizations.
    private static let foundationCurrentLocaleSelector = NSSelectorFromString("_currentLocaleWithBundleLocalizations:disableBundleMatching:")

    /// Whether this system's Foundation has ``foundationCurrentLocaleSelector``; GitHub's runners may not.
    private static var hasFoundationCurrentLocale: Bool {
        NSLocale.responds(to: foundationCurrentLocaleSelector)
    }

    /// Foundation's own `Locale.current` for a main bundle localized in `localizations`, with this user's
    /// preferences.
    private static func foundationCurrentLocale(localizations: [String]) throws -> Locale {
        typealias Function = @convention(c) (AnyClass, Selector, NSArray, Bool) -> Unmanaged<NSLocale>?
        let selector = foundationCurrentLocaleSelector
        let metaclass: AnyClass = try #require(object_getClass(NSLocale.self))
        let implementation = try #require(class_getMethodImplementation(metaclass, selector))
        let function = unsafeBitCast(implementation, to: Function.self)
        return try #require(function(NSLocale.self, selector, localizations as NSArray, false)?.takeUnretainedValue() as Locale?)
    }

    @Test(
        "with this user's preferences, the locale is the one Foundation makes current for a host localized the same way",
        .enabled(if: hasFoundationCurrentLocale, "This system's Foundation has no _currentLocaleWithBundleLocalizations:disableBundleMatching:"),
        arguments: [["en"], ["zh_CN"], ["ar"], ["ko", "en"], ["ja", "fr", "en"], ["ar", "zh_TW", "en_GB"]]
    )
    func matchesFoundationCurrentLocale(localizations: [String]) throws {
        let foundationLocale = try Self.foundationCurrentLocale(localizations: localizations)

        let locale = CalendarIconText.systemLocale(
            preferredLanguages: Locale.preferredLanguages,
            userLocaleIdentifier: CalendarIconText.userLocaleIdentifier,
            localizations: localizations
        )

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = locale
        var foundationCalendar = calendar
        foundationCalendar.locale = foundationLocale
        let comment = Comment(rawValue: "\(locale.identifier), Foundation \(foundationLocale.identifier)")
        #expect(locale.language.languageCode == foundationLocale.language.languageCode, comment)
        #expect(locale.language.script == foundationLocale.language.script, comment)
        #expect(locale.region == foundationLocale.region, comment)
        #expect(locale.numberingSystem == foundationLocale.numberingSystem, comment)
        for isAbbreviated in [true, false] {
            #expect(
                CalendarIconText.weekdayName(for: Self.saturday, calendar: calendar, isAbbreviated: isAbbreviated)
                    == CalendarIconText.weekdayName(for: Self.saturday, calendar: foundationCalendar, isAbbreviated: isAbbreviated),
                comment
            )
        }
        #expect(CalendarIconText.dayNumber(for: Self.saturday, calendar: calendar) == CalendarIconText.dayNumber(for: Self.saturday, calendar: foundationCalendar), comment)
    }
}
