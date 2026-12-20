import CoreGraphics
import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Synchronization
import Testing

/// GitHub's runners render icons, but whether IconServices draws the Calendar's composed icon there has not been
/// seen; the tests that look at what is drawn run on the development machines only.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The Calendar's live icon: composed for a day as CalendarUIKit composes it (``CalendarIconCompositionTests``), the
/// icon provider caches it by the day and falls back to the static icon, and a showing asks for it again when the
/// day changes.
///
/// The time limit only turns a hang into a failure. It runs from the test's start, including the wait for the
/// main actor behind every other suite's tests, which on GitHub's runners reached a minute and a half: five
/// minutes leaves room for that wait and still ends a hang long before the job's own timeout.
@Suite("Live icons", .timeLimit(.minutes(5)))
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
        // Generous: the icon comes back by way of the main actor, which other suites' tests may keep busy for
        // tens of seconds on a slow runner. An icon that arrives ends the wait at once.
        let deadline = ContinuousClock.now + .seconds(30)
        while arrival.bundleURL == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        provider.iconDidBecomeAvailable = nil
        return arrival.bundleURL
    }

    /// A showing of `layout` off screen, with its icons from `iconProvider`.
    private static func makeInterface(showing layout: LaunchpadLayout, iconProvider: SpringboardIconProvider) -> SpringboardInterface {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: CGSize(width: 1470, height: 956))
        return SpringboardInterface(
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
            iconProvider: iconProvider,
            applyEdit: { _ in }
        )
    }

    // MARK: - The Calendar

    @Test(
        "the Calendar's icon is drawn for the day it is given, the same every time",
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

    @Test("the Calendar and the Clock have live icons, whatever the case of their bundle identifiers")
    func recognizesCalendarBundleIdentifier() {
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.iCal") == .calendar)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.ical") == .calendar)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.clock") == .clock)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.Clock") == .clock)
        #expect(LiveIconRenderer.kind(forBundleIdentifier: "com.apple.calculator") == nil)
    }

    // MARK: - The icon provider

    @Test("when the Calendar's icon of the day is not drawn, the Calendar shows its static icon")
    func fallsBackToStaticIconWhenRenderingFails() async throws {
        let staticImage = UncheckedSendableBox(value: Self.solidImage(gray: 0.5))
        let calendarRequestCount = Mutex(0)
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in staticImage.value },
                makeCalendarImage: { _, _, _ in
                    calendarRequestCount.withLock { $0 += 1 }
                    return nil
                },
                makeClockImage: { _, _, _, _ in nil }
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
                },
                makeClockImage: { _, _, _, _ in nil }
            ),
            now: { currentDate.withLock { $0 } },
            currentCalendar: { Self.testCalendar }
        )
        let layout = LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(Self.calendarApplication)]),
        ])
        let interface = Self.makeInterface(showing: layout, iconProvider: provider)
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

    @Test("a new day reaches the icon being dragged and the one waiting in the gap a drag left, as well as the pages'")
    func rerendersDraggedAndPlaceholderIcons() async throws {
        let firstDay = Self.noon(year: 2001, month: 2, day: 3)
        let secondDay = Self.noon(year: 2001, month: 2, day: 4)
        let imagesByDate = UncheckedSendableBox(value: [
            firstDay: Self.solidImage(gray: 0.1),
            secondDay: Self.solidImage(gray: 0.2),
        ])
        let currentDate = Mutex(firstDay)
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in nil },
                makeCalendarImage: { date, _, _ in imagesByDate.value[date] },
                makeClockImage: { _, _, _, _ in nil }
            ),
            now: { currentDate.withLock { $0 } },
            currentCalendar: { Self.testCalendar }
        )
        let layout = LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(Self.calendarApplication)]),
        ])
        let interface = Self.makeInterface(showing: layout, iconProvider: provider)
        try #require(await Self.nextIcon(from: provider, handingOnTo: interface) != nil)
        // An icon of the main page a drag that ended in a folder left: on screen, but no longer among the pages'.
        let placeholderLayer = SpringboardItemLayer()
        placeholderLayer.configure(with: .application(Self.calendarApplication), metrics: interface.metrics, scale: interface.scale)
        interface.mainPagePlaceholder = (pageIndex: 0, arrangedLayers: [placeholderLayer])
        // The Calendar picked up and dragged.
        let draggedLayer = try #require(interface.mainPages.itemLayers.first)
        draggedLayer.layoutIfNeeded()
        let iconFrame = draggedLayer.convert(draggedLayer.iconFrame, to: interface.containerLayer)
        let start = CGPoint(x: iconFrame.midX, y: iconFrame.midY)
        _ = interface.handleMouseDown(at: start, timestamp: 0)
        _ = interface.handleMouseDragged(to: CGPoint(x: start.x + 10, y: start.y), timestamp: 100_000_000_000)
        let dragSession = try #require(interface.dragSession)
        let shownImage = { (itemLayer: SpringboardItemLayer) in itemLayer.imageLayer.contents.map { $0 as! CGImage } }

        currentDate.withLock { $0 = secondDay }
        interface.iconDidBecomeAvailable(forApplicationAt: try #require(Self.calendarApplication.bundleURL))
        try #require(await Self.nextIcon(from: provider, handingOnTo: interface) != nil)

        #expect(shownImage(dragSession.itemLayer) === imagesByDate.value[secondDay])
        #expect(shownImage(placeholderLayer) === imagesByDate.value[secondDay])
        interface.tearDown()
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

    // MARK: - The Clock

    private static let clockBundleURL = URL(filePath: "/System/Applications/Clock.app")

    private static let clockApplication = LaunchpadApplication(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 11),
        title: "Clock",
        bundleIdentifier: LiveIconRenderer.clockBundleIdentifier,
        bookmarkData: nil,
        legacyIconPNGData: nil,
        bundleURL: clockBundleURL
    )

    /// How many pixels are visibly darker in `image` than in `otherImage`, in the left and the right half: where a
    /// hand lies in one image and not in the other.
    private static func darkerPixelCounts(in image: CGImage, than otherImage: CGImage) -> (left: Int, right: Int) {
        let imagePixels = pixels(of: image)
        let otherPixels = pixels(of: otherImage)
        var counts = (left: 0, right: 0)
        for row in 0..<image.height {
            for column in 0..<image.width {
                let offset = (row * image.width + column) * 4
                let brightness = Int(imagePixels[offset]) + Int(imagePixels[offset + 1]) + Int(imagePixels[offset + 2])
                let otherBrightness = Int(otherPixels[offset]) + Int(otherPixels[offset + 1]) + Int(otherPixels[offset + 2])
                guard otherBrightness - brightness > 150 else { continue }
                if column < image.width / 2 {
                    counts.left += 1
                } else {
                    counts.right += 1
                }
            }
        }
        return counts
    }

    @Test(
        "the Clock's hands, turned clockwise to the time, are composed over its face",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func composesHourAndMinuteHandsIntoClockFace() throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 128, scale: 2))
        let handImages = LiveIconRenderer.ClockHandImages.plugIn
        let hourHandImage = try #require(handImages.hour)
        #expect(hourHandImage.width == 256)
        #expect(handImages.minute != nil)
        #expect(handImages.second != nil)

        let tenPastTen = try #require(LiveIconRenderer.makeClockImage(hour: 10, minute: 8, second: nil, descriptor: descriptor))
        let tenPastTenAgain = try #require(LiveIconRenderer.makeClockImage(hour: 10, minute: 8, second: nil, descriptor: descriptor))
        let faceIcon = try #require(ISIcon(typeIdentifier: LiveIconRenderer.clockFaceTypeIdentifier(for: Locale(identifier: "en_US")), layerGroups: []))
        let imageDescriptor = try #require(descriptor as? ISImageDescriptor)
        faceIcon.prepareImages(forImageDescriptors: [imageDescriptor])
        let face = try #require(faceIcon.image(forImageDescriptor: imageDescriptor)?.cgImage)

        #expect(tenPastTen.width >= 256)
        #expect(Self.visiblyDifferentByteCount(tenPastTen, tenPastTenAgain) == 0)
        #expect(Self.visiblyDifferentByteCount(tenPastTen, face) > 1000)

        // Turned clockwise: at three the hour hand lies right of the centre, at nine left of it; a quarter past,
        // the minute hand lies right, a quarter to, left.
        let three = try #require(LiveIconRenderer.makeClockImage(hour: 15, minute: 0, second: nil, descriptor: descriptor))
        let nine = try #require(LiveIconRenderer.makeClockImage(hour: 9, minute: 0, second: nil, descriptor: descriptor))
        let threeOnly = Self.darkerPixelCounts(in: three, than: nine)
        #expect(threeOnly.right > 10 * max(threeOnly.left, 1))
        let quarterPast = try #require(LiveIconRenderer.makeClockImage(hour: 0, minute: 15, second: nil, descriptor: descriptor))
        let quarterTo = try #require(LiveIconRenderer.makeClockImage(hour: 0, minute: 45, second: nil, descriptor: descriptor))
        let quarterPastOnly = Self.darkerPixelCounts(in: quarterPast, than: quarterTo)
        #expect(quarterPastOnly.right > 10 * max(quarterPastOnly.left, 1))
    }

    @Test(
        "two minutes draw two different Clock icons, and the second hand adds to one",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func rendersDifferentImagesForDifferentMinutes() throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))

        let tenPastTen = try #require(LiveIconRenderer.makeClockImage(hour: 10, minute: 8, second: nil, descriptor: descriptor))
        let twentyToEleven = try #require(LiveIconRenderer.makeClockImage(hour: 10, minute: 38, second: nil, descriptor: descriptor))
        let tenPastTenWithSeconds = try #require(LiveIconRenderer.makeClockImage(hour: 10, minute: 8, second: 37, descriptor: descriptor))

        #expect(Self.visiblyDifferentByteCount(tenPastTen, twentyToEleven) > 1000)
        #expect(Self.visiblyDifferentByteCount(tenPastTen, tenPastTenWithSeconds) > 200)
    }

    @Test(
        "the Clock's hands are kept no larger than the largest icon, and draw the same as the plug-in's full-size ones",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func keepsHandsAtLargestRenderedSize() throws {
        // 128 points, the largest icon side, at 2 pixels a point.
        let handImages = LiveIconRenderer.ClockHandImages.plugIn
        for hand in [handImages.hour, handImages.minute, handImages.second] {
            let hand = try #require(hand)
            #expect(hand.width == 256)
            #expect(hand.height == 256)
        }

        let catalog = try CUICatalog(url: LiveIconRenderer.clockPlugInAssetCatalogURL)
        let fullSizeHands = LiveIconRenderer.ClockHandImages(
            hour: catalog.image(withName: "HourHand", scaleFactor: 1)?.image.flatMap { LiveIconRenderer.turned($0, clockwiseAngle: 0) },
            minute: catalog.image(withName: "MinuteHand", scaleFactor: 1)?.image.flatMap { LiveIconRenderer.turned($0, clockwiseAngle: 0) },
            second: catalog.image(withName: "Secondhand", scaleFactor: 1, appearanceName: "NSAppearanceNameAqua")?.image.flatMap { LiveIconRenderer.turned($0, clockwiseAngle: 0) }
        )
        try #require(fullSizeHands.hour?.width == 1024)

        for (pointSide, scale) in [(CGFloat(128), CGFloat(2)), (128, 1), (64, 2), (32, 2)] {
            let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: pointSide, scale: scale))
            for (hour, minute, second) in [(10, 8, 37 as Int?), (3, 47, nil), (7, 22, 51)] {
                let fullSize = try #require(LiveIconRenderer.makeClockImage(hour: hour, minute: minute, second: second, descriptor: descriptor, handImages: fullSizeHands))
                let kept = try #require(LiveIconRenderer.makeClockImage(hour: hour, minute: minute, second: second, descriptor: descriptor, handImages: handImages))
                try #require(kept.width == fullSize.width && kept.height == fullSize.height)
                let differences = zip(Self.pixels(of: fullSize), Self.pixels(of: kept)).map { abs(Int($0) - Int($1)) }
                let largestDifference = differences.max() ?? 0
                let clearlyDifferentByteCount = differences.count { $0 > 32 }
                // A hand turned at 256 pixels rather than 1024 has slightly softer edges: at most 58 apart in a byte,
                // more than 32 apart in about 200 of 262,144 bytes, all along the thin second hand. A hand out of
                // place, or drawn at another size, would differ by up to 255 in thousands of bytes.
                let description = "\(pointSide) points at \(scale)×, \(hour):\(minute): at most \(largestDifference) apart, \(clearlyDifferentByteCount) bytes more than 32 apart"
                #expect(largestDifference <= 64, "\(description)")
                #expect(clearlyDifferentByteCount <= differences.count / 1000, "\(description)")
            }
        }
    }

    @Test("without the plug-in's hands there is no Clock icon to draw; the provider then shows the static icon")
    func fallsBackToStaticClockIconWithoutHands() async throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))
        let noHands = LiveIconRenderer.ClockHandImages(hour: nil, minute: nil, second: nil)
        #expect(LiveIconRenderer.makeClockImage(hour: 10, minute: 8, second: nil, descriptor: descriptor, handImages: noHands) == nil)

        let staticImage = UncheckedSendableBox(value: Self.solidImage(gray: 0.5))
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in staticImage.value },
                makeCalendarImage: { _, _, _ in nil },
                makeClockImage: { _, _, _, _ in nil }
            ),
            now: { Self.noon(year: 2001, month: 2, day: 3) },
            currentCalendar: { Self.testCalendar }
        )

        #expect(provider.icon(forApplicationAt: Self.clockBundleURL, bundleIdentifier: LiveIconRenderer.clockBundleIdentifier, pointSide: 64, scale: 2) == nil)
        try #require(await Self.nextIcon(from: provider) != nil)

        #expect(provider.icon(forApplicationAt: Self.clockBundleURL, bundleIdentifier: LiveIconRenderer.clockBundleIdentifier, pointSide: 64, scale: 2) === staticImage.value)
    }

    @Test("the Clock's hands stay drawable once the catalog they came from is gone, on several threads at once")
    func turnsHandsAfterCatalogIsReleased() throws {
        for _ in 0..<20 {
            // Whatever the catalog left to the autorelease pool is released before the hands are drawn, as it is
            // when the main thread reads them and the render queue draws them.
            let handImages = autoreleasepool {
                LiveIconRenderer.ClockHandImages.load(fromAssetCatalogAt: LiveIconRenderer.clockPlugInAssetCatalogURL, pixelSide: LiveIconRenderer.largestIconPixelSide)
            }
            let hands = UncheckedSendableBox(value: [handImages.hour, handImages.minute, handImages.second].compactMap { $0 })
            try #require(hands.value.count == 3)
            let turnedCount = Mutex(0)
            DispatchQueue.concurrentPerform(iterations: 12) { iteration in
                let hand = hands.value[iteration % hands.value.count]
                if LiveIconRenderer.turned(hand, clockwiseAngle: CGFloat(iteration) / 2) != nil {
                    turnedCount.withLock { $0 += 1 }
                }
            }
            #expect(turnedCount.withLock { $0 } == 12)
        }
    }

    @Test("the Clock's face follows the language's numbering system where the system has one for it")
    func picksClockFaceForNumberingSystem() {
        let base = "com.apple.application-icon.clock.base"
        #expect(LiveIconRenderer.clockFaceTypeIdentifier(for: Locale(identifier: "en_US")) == base)
        #expect(LiveIconRenderer.clockFaceTypeIdentifier(for: Locale(identifier: "ar_EG")) == base + ".arab")
        #expect(LiveIconRenderer.clockFaceTypeIdentifier(for: Locale(identifier: "hi_IN@numbers=deva")) == base + ".deva")
        // Persian counts in extended Arabic-Indic digits, which no clock face is declared for.
        #expect(LiveIconRenderer.clockFaceTypeIdentifier(for: Locale(identifier: "fa_IR")) == base)
    }

    @Test(
        "the Clock's face follows the system's language, though a host localized only in English has Western digits",
        arguments: [
            (["ar"], "ar_EG", ".arab"),
            (["hi-IN"], "hi_IN@numbers=deva", ".deva"),
            (["zh-Hans-CN"], "zh_CN", ""),
            (["en-US"], "en_US", ""),
        ]
    )
    func picksClockFaceInSystemLanguage(preferredLanguages: [String], userLocaleIdentifier: String, faceSuffix: String) {
        let base = "com.apple.application-icon.clock.base"
        // What a host localized only in English, such as the standalone app, gets as `Locale.current`.
        let hostLocale = LiveIconRenderer.CalendarIconText.systemLocale(
            preferredLanguages: preferredLanguages,
            userLocaleIdentifier: userLocaleIdentifier,
            localizations: ["en"]
        )
        #expect(LiveIconRenderer.clockFaceTypeIdentifier(for: hostLocale) == base)

        let face = LiveIconRenderer.clockFaceTypeIdentifier(preferredLanguages: preferredLanguages, userLocaleIdentifier: userLocaleIdentifier)

        #expect(face == base + faceSuffix)
    }

    @Test("the Clock's content is its hour and minute, the second when it is shown, and its face")
    func describesClockContentByMinute() {
        let english = Locale(identifier: "en_US")
        let content = LiveIconRenderer.clockContent(hour: 10, minute: 8, second: nil, locale: english)

        #expect(content == LiveIconRenderer.clockContent(hour: 10, minute: 8, second: nil, locale: english))
        #expect(content != LiveIconRenderer.clockContent(hour: 10, minute: 9, second: nil, locale: english))
        #expect(content != LiveIconRenderer.clockContent(hour: 22, minute: 8, second: nil, locale: english))
        #expect(content != LiveIconRenderer.clockContent(hour: 10, minute: 8, second: 37, locale: english))
        #expect(content != LiveIconRenderer.clockContent(hour: 10, minute: 8, second: nil, locale: Locale(identifier: "ar_EG")))
    }

    @Test("the clock's timer wakes just after the next minute, or the next second while the second hand shows")
    func schedulesNextRenderOnMinuteBoundary() async throws {
        let minuteBoundary = (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60
        let margin = SpringboardLiveIcons.clockTickMargin
        let elevenSecondsPast = Date(timeIntervalSinceReferenceDate: minuteBoundary + 37.25)

        #expect(abs(SpringboardLiveIcons.delayUntilNextTick(after: elevenSecondsPast, interval: 60) - (22.75 + margin)) < 0.000_1)
        #expect(abs(SpringboardLiveIcons.delayUntilNextTick(after: elevenSecondsPast, interval: 1) - (0.75 + margin)) < 0.000_1)
        #expect(abs(SpringboardLiveIcons.delayUntilNextTick(after: Date(timeIntervalSinceReferenceDate: minuteBoundary), interval: 60) - (60 + margin)) < 0.000_1)

        let showsSecondHand = Mutex(false)
        let minuteLiveIcons = SpringboardLiveIcons(
            notificationCenter: NotificationCenter(),
            iconAppearanceNotificationCenter: NotificationCenter(),
            now: { elevenSecondsPast },
            showsSecondHand: { showsSecondHand.withLock { $0 } },
            iconsMayHaveChanged: { _ in }
        )
        minuteLiveIcons.start()
        #expect(abs((minuteLiveIcons.nextClockTickDelay ?? 0) - (22.75 + margin)) < 0.000_1)
        minuteLiveIcons.stop()
        showsSecondHand.withLock { $0 = true }
        minuteLiveIcons.start()
        #expect(abs((minuteLiveIcons.nextClockTickDelay ?? 0) - (0.75 + margin)) < 0.000_1)
        minuteLiveIcons.stop()

        // A minute boundary a hundredth of a second away: when the clock's timer wakes, it tells of the new time
        // and sets itself for the minute after. The timers are fired by hand: when a real one fires is up to the
        // machine, and on a busy runner the main queue it fires on may not get round to it for a long while.
        final class Changes {
            var changes: [SpringboardLiveIcons.Change] = []
        }
        final class ScheduledTimers {
            var timers: [(delay: TimeInterval, handler: @MainActor () -> Void, isCancelled: Bool)] = []
        }
        let reported = Changes()
        let scheduled = ScheduledTimers()
        let almostAMinute = Date(timeIntervalSinceReferenceDate: minuteBoundary - 0.01)
        let tickingLiveIcons = SpringboardLiveIcons(
            notificationCenter: NotificationCenter(),
            iconAppearanceNotificationCenter: NotificationCenter(),
            now: { almostAMinute },
            showsSecondHand: { false },
            scheduleTimer: { delay, _, handler in
                let index = scheduled.timers.count
                scheduled.timers.append((delay, handler, false))
                return { scheduled.timers[index].isCancelled = true }
            },
            iconsMayHaveChanged: { reported.changes.append($0) }
        )
        tickingLiveIcons.start()
        let clockDelay = 0.01 + margin
        let clockTimerIndex = try #require(scheduled.timers.firstIndex { abs($0.delay - clockDelay) < 0.000_1 })

        scheduled.timers[clockTimerIndex].handler()

        #expect(reported.changes.first == .time)
        // Set again for the next minute, the timer that fired standing cancelled.
        let rescheduled = try #require(scheduled.timers.last)
        #expect(scheduled.timers.count > clockTimerIndex + 1)
        #expect(abs(rescheduled.delay - clockDelay) < 0.000_1)
        #expect(!rescheduled.isCancelled)
        // Stopping cancels the day's timer and the clock's next one; the one that fired was cancelled as it was set again.
        tickingLiveIcons.stop()
        let everyTimerIsCancelled = scheduled.timers.allSatisfy { $0.isCancelled }
        #expect(everyTimerIsCancelled)
    }

    /// The live icons' real timers. On GitHub's runners a main-queue timer set 0.06 s ahead did not fire within
    /// 30 s, in two runs on 2026-12-20, while the other suites' tests kept the main thread busy; whether the main
    /// queue never got round to it or the timer was throttled was not told apart. What a tick does is tested above
    /// with timers fired by hand, everywhere; this checks the wall-clock timer itself, on the development machines.
    @Test(
        "a wall-clock timer on the main queue fires once, and never once cancelled",
        .enabled(if: !isContinuousIntegration, "Main-queue timers did not fire in time on GitHub's runners; see above")
    )
    func wallClockTimerFiresOnceUnlessCancelled() async throws {
        final class Firings {
            var fired = 0
            var firedAfterCancel = 0
        }
        let firings = Firings()
        // What cancels a timer also keeps it alive, as the live icons keep theirs: dropped, the timer goes with it.
        let cancelFiring = SpringboardLiveIcons.scheduleWallClockTimer(after: 0.01, leeway: .milliseconds(1)) { firings.fired += 1 }
        defer { cancelFiring() }
        let cancel = SpringboardLiveIcons.scheduleWallClockTimer(after: 0.01, leeway: .milliseconds(1)) { firings.firedAfterCancel += 1 }
        cancel()
        let deadline = ContinuousClock.now + .seconds(5)
        while firings.fired == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // Long enough for a second firing, or the cancelled timer, to have shown.
        try await Task.sleep(for: .milliseconds(100))

        #expect(firings.fired == 1)
        #expect(firings.firedAfterCancel == 0)
    }

    /// A showing with the Clock on its first page, its icons from a provider that draws each minute in its own
    /// grey and records what it was asked for.
    @MainActor
    private final class ClockShowing {
        let interface: SpringboardInterface
        let provider: SpringboardIconProvider
        let times: TimeSource
        let notificationCenter = NotificationCenter()
        let iconAppearanceNotificationCenter = NotificationCenter()

        init(interface: SpringboardInterface, provider: SpringboardIconProvider, times: TimeSource) {
            self.interface = interface
            self.provider = provider
            self.times = times
        }

        var shownImage: CGImage? {
            interface.mainPages.itemLayers.first?.imageLayer.contents.map { $0 as! CGImage }
        }
    }

    private static func makeClockShowing(at date: Date) async throws -> ClockShowing {
        let times = TimeSource(date: date)
        let imagesByMinute = UncheckedSendableBox(value: (0..<60).map { solidImage(gray: CGFloat($0) / 60) })
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in nil },
                makeCalendarImage: { _, _, _ in nil },
                makeClockImage: { hour, minute, second, _ in
                    times.renderedTimes.withLock { $0.append(second.map { "\(hour):\(minute):\($0)" } ?? "\(hour):\(minute)") }
                    return imagesByMinute.value[minute]
                }
            ),
            now: { times.currentDate.withLock { $0 } },
            currentCalendar: { testCalendar }
        )
        let layout = LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(clockApplication)]),
        ])
        let interface = makeInterface(showing: layout, iconProvider: provider)
        try #require(await nextIcon(from: provider, handingOnTo: interface) != nil)
        return ClockShowing(interface: interface, provider: provider, times: times)
    }

    /// The time a clock showing's provider reads, and what it has drawn.
    private final class TimeSource: Sendable {
        let currentDate: Mutex<Date>
        let renderedTimes = Mutex<[String]>([])

        init(date: Date) {
            currentDate = Mutex(date)
        }
    }

    private static func time(hour: Int, minute: Int, second: Int = 0) -> Date {
        testCalendar.date(from: DateComponents(year: 2001, month: 2, day: 3, hour: hour, minute: minute, second: second))!
    }

    @Test("while the springboard shows, a clock set, a time zone or language changed, or a new icon appearance redraws the Clock")
    func rerendersOnClockTimeZoneLocaleAndAppearanceChange() async throws {
        let showing = try await Self.makeClockShowing(at: Self.time(hour: 10, minute: 8))
        let disabledPreferences = try #require(UserDefaults(suiteName: "com.MxIris.LaunchpadAwakener.tests.\(UUID())"))
        showing.interface.startLiveIcons(
            notificationCenter: showing.notificationCenter,
            iconAppearanceNotificationCenter: showing.iconAppearanceNotificationCenter,
            clockPreferences: disabledPreferences
        )
        #expect(showing.times.renderedTimes.withLock { $0 } == ["10:8"])

        for (minute, notificationName) in [
            (9, Notification.Name.NSSystemClockDidChange),
            (10, .NSSystemTimeZoneDidChange),
            (11, NSLocale.currentLocaleDidChangeNotification),
        ] {
            showing.times.currentDate.withLock { $0 = Self.time(hour: 10, minute: minute) }
            let imageBefore = showing.shownImage
            showing.notificationCenter.post(name: notificationName, object: nil)
            // The minute before stands in until the new one is ready.
            #expect(showing.shownImage === imageBefore)
            try #require(await Self.nextIcon(from: showing.provider, handingOnTo: showing.interface) != nil)
            #expect(showing.shownImage !== imageBefore)
        }

        // A new icon appearance redraws the same minute: the icon looks different, not the time.
        showing.iconAppearanceNotificationCenter.post(name: SpringboardLiveIcons.iconAppearanceChangeNotificationName, object: nil)
        try #require(await Self.nextIcon(from: showing.provider, handingOnTo: showing.interface) != nil)

        #expect(showing.times.renderedTimes.withLock { $0 } == ["10:8", "10:9", "10:10", "10:11", "10:11"])
        showing.interface.tearDown()
    }

    @Test("tearing the showing down stops the live icons' timers and notifications")
    func stopsTimersOnTearDown() async throws {
        let showing = try await Self.makeClockShowing(at: Self.time(hour: 10, minute: 8))
        let disabledPreferences = try #require(UserDefaults(suiteName: "com.MxIris.LaunchpadAwakener.tests.\(UUID())"))
        showing.interface.startLiveIcons(
            notificationCenter: showing.notificationCenter,
            iconAppearanceNotificationCenter: showing.iconAppearanceNotificationCenter,
            clockPreferences: disabledPreferences
        )
        let liveIcons = try #require(showing.interface.liveIcons)
        #expect(liveIcons.isRunning)
        #expect(liveIcons.nextClockTickDelay != nil)

        showing.interface.tearDown()
        showing.times.currentDate.withLock { $0 = Self.time(hour: 10, minute: 9) }
        showing.notificationCenter.post(name: .NSSystemClockDidChange, object: nil)
        showing.iconAppearanceNotificationCenter.post(name: SpringboardLiveIcons.iconAppearanceChangeNotificationName, object: nil)
        try await Task.sleep(for: .milliseconds(200))

        #expect(showing.interface.liveIcons == nil)
        #expect(!liveIcons.isRunning)
        #expect(liveIcons.nextClockTickDelay == nil)
        #expect(showing.times.renderedTimes.withLock { $0 } == ["10:8"])
    }

    @Test("in macOS 15's style the Clock's plug-in preference turns on the second hand, redrawn each second; never in the iOS style")
    func readsShowSecondHandPreferenceInDefaultStyle() async throws {
        let suiteName = "com.MxIris.LaunchpadAwakener.tests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }

        #expect(SpringboardPreferences.clockPreferencesDomain == "com.apple.dock.extra")
        #expect(!SpringboardPreferences.showsClockSecondHand(style: .launchpad15, in: preferences))
        preferences.set(true, forKey: "com.apple.clock.docktile.showSecondHand")
        #expect(SpringboardPreferences.showsClockSecondHand(style: .launchpad15, in: preferences))
        #expect(!SpringboardPreferences.showsClockSecondHand(style: .ios, in: preferences))

        let showing = try await Self.makeClockShowing(at: Self.time(hour: 10, minute: 8, second: 37))
        showing.interface.startLiveIcons(
            notificationCenter: showing.notificationCenter,
            iconAppearanceNotificationCenter: showing.iconAppearanceNotificationCenter,
            clockPreferences: preferences
        )
        try #require(await Self.nextIcon(from: showing.provider, handingOnTo: showing.interface) != nil)

        #expect(showing.times.renderedTimes.withLock { $0 } == ["10:8", "10:8:37"])
        #expect((showing.interface.liveIcons?.nextClockTickDelay ?? 60) <= 1 + SpringboardLiveIcons.clockTickMargin)
        showing.interface.tearDown()
    }

    @Test("without the iOS badges option the Clock's plug-in preference decides the second hand, whatever else is on; with it, never")
    func honoursPluginSecondHandPreferenceWhenIOSBadgesIsOff() throws {
        let suiteName = "com.MxIris.LaunchpadAwakener.tests.\(UUID())"
        let preferences = try #require(UserDefaults(suiteName: suiteName))
        defer { preferences.removePersistentDomain(forName: suiteName) }

        let stylesWithoutIOSBadges: [SpringboardStyle] = [.launchpad15, .iOSFolders, SpringboardStyle.ios.subtracting(.iOSBadges)]
        let stylesWithIOSBadges: [SpringboardStyle] = [.iOSBadges, [.iOSBadges, .glass], .ios]
        for style in stylesWithoutIOSBadges + stylesWithIOSBadges {
            #expect(!SpringboardPreferences.showsClockSecondHand(style: style, in: preferences), "\(style)")
        }
        preferences.set(true, forKey: "com.apple.clock.docktile.showSecondHand")
        for style in stylesWithoutIOSBadges {
            #expect(SpringboardPreferences.showsClockSecondHand(style: style, in: preferences), "\(style)")
        }
        for style in stylesWithIOSBadges {
            #expect(!SpringboardPreferences.showsClockSecondHand(style: style, in: preferences), "\(style)")
        }
    }
}
