import CoreGraphics
import Darwin
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Synchronization
import Testing

/// GitHub's runners render icons, but whether CalendarUIKit draws the day there has not been seen; the tests that
/// look at what it draws run on the development machines only.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The Calendar's live icon: CalendarUIKit draws it for a day, the icon provider caches it by the day and falls
/// back to the static icon, and a showing asks for it again when the day changes.
@Suite("Live icons", .timeLimit(.minutes(1)))
@MainActor
struct LiveIconRendererTests {
    init() {
        // The Dock and the standalone app have IconServices loaded already; the test process does not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    private static let calendarBundleURL = URL(filePath: "/System/Applications/Calendar.app")

    private static var testCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    /// Noon on the day, in ``testCalendar``.
    private static func noon(year: Int, month: Int, day: Int) -> Date {
        testCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// The image's pixels, drawn into a known format so two images can be compared.
    private static func pixels(of image: CGImage) -> Data {
        let bytesPerRow = image.width * 4
        var pixelData = Data(count: bytesPerRow * image.height)
        pixelData.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixelData
    }

    /// How many bytes of two images' pixels differ by more than rendering noise: two renderings of one icon differ
    /// by up to 2 in a few dozen bytes. Images of different sizes differ everywhere.
    private static func visiblyDifferentByteCount(_ image: CGImage, _ otherImage: CGImage) -> Int {
        guard image.width == otherImage.width, image.height == otherImage.height else { return Int.max }
        return zip(pixels(of: image), pixels(of: otherImage)).count { abs(Int($0) - Int($1)) > 8 }
    }

    /// A one-pixel image of one grey, to tell stand-in images apart.
    private static func solidImage(gray: CGFloat) -> CGImage {
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }

    private static let calendarApplication = LaunchpadApplication(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 10),
        title: "Calendar",
        bundleIdentifier: LiveIconRenderer.calendarBundleIdentifier,
        bookmarkData: nil,
        legacyIconPNGData: nil,
        bundleURL: calendarBundleURL
    )

    /// Waits up to five seconds for the provider's next icon, handing it on to `interface` first when there is
    /// one. Nil when none came: a wait that ignored the time would hang the whole run, as a continuation does.
    private static func nextIcon(from provider: SpringboardIconProvider, handingOnTo interface: SpringboardInterface? = nil) async -> URL? {
        final class Arrival {
            var bundleURL: URL?
        }
        let arrival = Arrival()
        provider.iconDidBecomeAvailable = { bundleURL in
            provider.iconDidBecomeAvailable = nil
            interface?.iconDidBecomeAvailable(forApplicationAt: bundleURL)
            arrival.bundleURL = bundleURL
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while arrival.bundleURL == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        provider.iconDidBecomeAvailable = nil
        return arrival.bundleURL
    }

    // MARK: - CalendarUIKit

    @Test(
        "CalendarUIKit draws the Calendar's icon for the day it is given, the same every time",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func rendersCalendarForGivenDate() throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))
        let date = Self.noon(year: 2001, month: 2, day: 3)

        let image = try #require(LiveIconRenderer.makeCalendarImage(for: date, calendar: Self.testCalendar, descriptor: descriptor))
        let imageAgain = try #require(LiveIconRenderer.makeCalendarImage(for: date, calendar: Self.testCalendar, descriptor: descriptor))
        let staticImage = try #require(IconServicesBridge.makeIconImage(forFileAt: Self.calendarBundleURL, descriptor: descriptor))

        // IconServices hands out the nearest size it has, never a smaller one.
        #expect(image.width >= 128)
        #expect(image.width == image.height)
        #expect(Self.visiblyDifferentByteCount(image, imageAgain) == 0)
        // A Saturday in 2001 is not what the application's own icon shows.
        #expect(Self.visiblyDifferentByteCount(image, staticImage) > 1000)
    }

    @Test(
        "two days draw two different Calendar icons",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func rendersDifferentImagesForDifferentDays() throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))

        let saturdayImage = try #require(LiveIconRenderer.makeCalendarImage(for: Self.noon(year: 2001, month: 2, day: 3), calendar: Self.testCalendar, descriptor: descriptor))
        let sundayImage = try #require(LiveIconRenderer.makeCalendarImage(for: Self.noon(year: 2001, month: 2, day: 4), calendar: Self.testCalendar, descriptor: descriptor))

        #expect(Self.visiblyDifferentByteCount(saturdayImage, sundayImage) > 1000)
    }

    @Test("the Calendar's content is its day, calendar, time zone and language; the time of day does not count")
    func describesCalendarContentByDay() {
        let morning = Self.testCalendar.date(from: DateComponents(year: 2001, month: 2, day: 3, hour: 0, minute: 1))!
        let evening = Self.testCalendar.date(from: DateComponents(year: 2001, month: 2, day: 3, hour: 23, minute: 59))!
        let nextMorning = Self.testCalendar.date(from: DateComponents(year: 2001, month: 2, day: 4, hour: 0, minute: 1))!
        var tokyoCalendar = Self.testCalendar
        tokyoCalendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var frenchCalendar = Self.testCalendar
        frenchCalendar.locale = Locale(identifier: "fr_FR")

        let content = LiveIconRenderer.calendarContent(for: morning, calendar: Self.testCalendar)

        #expect(content == LiveIconRenderer.calendarContent(for: evening, calendar: Self.testCalendar))
        #expect(content != LiveIconRenderer.calendarContent(for: nextMorning, calendar: Self.testCalendar))
        #expect(content != LiveIconRenderer.calendarContent(for: morning, calendar: tokyoCalendar))
        #expect(content != LiveIconRenderer.calendarContent(for: morning, calendar: frenchCalendar))
    }

    @Test("only the Calendar has a live icon so far, whatever the case of its bundle identifier")
    func recognizesCalendarBundleIdentifier() {
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.iCal") == .calendar)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.ical") == .calendar)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.calculator") == nil)
    }

    // MARK: - The icon provider

    @Test("when CalendarUIKit draws nothing, the Calendar shows its static icon")
    func fallsBackToStaticIconWhenRenderingFails() async throws {
        let staticImage = UncheckedSendableBox(value: Self.solidImage(gray: 0.5))
        let calendarRequestCount = Mutex(0)
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in staticImage.value },
                makeCalendarImage: { _, _, _ in
                    calendarRequestCount.withLock { $0 += 1 }
                    return nil
                }
            ),
            now: { Self.noon(year: 2001, month: 2, day: 3) },
            currentCalendar: { Self.testCalendar }
        )

        #expect(provider.icon(forApplicationAt: Self.calendarBundleURL, bundleIdentifier: LiveIconRenderer.calendarBundleIdentifier, pointSide: 64, scale: 2) == nil)
        try #require(await Self.nextIcon(from: provider) != nil)
        let icon = provider.icon(forApplicationAt: Self.calendarBundleURL, bundleIdentifier: LiveIconRenderer.calendarBundleIdentifier, pointSide: 64, scale: 2)

        #expect(icon === staticImage.value)
        #expect(calendarRequestCount.withLock { $0 } == 1)
    }

    @Test("while the springboard shows, a new day brings the Calendar's icon for it; once torn down, nothing is rendered")
    func rerendersAfterDayChangeWhileShown() async throws {
        let firstDay = Self.noon(year: 2001, month: 2, day: 3)
        let secondDay = Self.noon(year: 2001, month: 2, day: 4)
        let thirdDay = Self.noon(year: 2001, month: 2, day: 5)
        let imagesByDate = UncheckedSendableBox(value: [
            firstDay: Self.solidImage(gray: 0.1),
            secondDay: Self.solidImage(gray: 0.2),
            thirdDay: Self.solidImage(gray: 0.3),
        ])
        let renderedDates = Mutex<[Date]>([])
        let currentDate = Mutex(firstDay)
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in nil },
                makeCalendarImage: { date, _, _ in
                    renderedDates.withLock { $0.append(date) }
                    return imagesByDate.value[date]
                }
            ),
            now: { currentDate.withLock { $0 } },
            currentCalendar: { Self.testCalendar }
        )
        let layout = LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(Self.calendarApplication)]),
        ])
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: CGSize(width: 1470, height: 956))
        let interface = SpringboardInterface(
            layout: layout,
            metrics: SpringboardMetrics(
                SpringboardMetrics.Input(
                    screenSize: rootLayer.frame.size,
                    dockOrientation: .bottom,
                    dockThickness: 79,
                    notchHeight: 0,
                    rowCount: 5,
                    columnCount: 7,
                    zoomStyle: 0,
                    labelLineHeight: 16
                )
            ),
            scale: 2,
            rootLayer: rootLayer,
            iconProvider: provider,
            applyEdit: { _ in }
        )
        let notificationCenter = NotificationCenter()
        let itemLayer = try #require(interface.mainPages.itemLayers.first)
        func shownImage() -> CGImage? {
            itemLayer.imageLayer.contents.map { $0 as! CGImage }
        }
        try #require(await Self.nextIcon(from: provider, handingOnTo: interface) != nil)
        #expect(shownImage() === imagesByDate.value[firstDay])

        interface.startLiveIcons(notificationCenter: notificationCenter)
        currentDate.withLock { $0 = secondDay }
        notificationCenter.post(name: .NSCalendarDayChanged, object: nil)
        // The day before's icon stands in until the new one is ready.
        #expect(shownImage() === imagesByDate.value[firstDay])
        try #require(await Self.nextIcon(from: provider, handingOnTo: interface) != nil)
        #expect(shownImage() === imagesByDate.value[secondDay])

        interface.tearDown()
        currentDate.withLock { $0 = thirdDay }
        notificationCenter.post(name: .NSCalendarDayChanged, object: nil)
        try await Task.sleep(for: .milliseconds(200))

        #expect(renderedDates.withLock { $0 } == [firstDay, secondDay])
        #expect(shownImage() === imagesByDate.value[secondDay])
    }

    @Test("every change that may change the day is listened for, and the timer wakes just after the next midnight")
    func listensForDayChanges() {
        let names = Set(SpringboardLiveIcons.changeNotificationNames)
        #expect(names.contains(.NSCalendarDayChanged))
        #expect(names.contains(.NSSystemClockDidChange))
        #expect(names.contains(.NSSystemTimeZoneDidChange))
        #expect(names.contains(NSLocale.currentLocaleDidChangeNotification))

        let lateEvening = Self.testCalendar.date(from: DateComponents(year: 2001, month: 2, day: 3, hour: 23, minute: 59, second: 30))!
        #expect(SpringboardLiveIcons.delayUntilNextDay(after: lateEvening, in: Self.testCalendar) == 31)
    }
}
