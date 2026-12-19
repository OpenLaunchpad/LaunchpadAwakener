import AppKit
import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import MachO
import ObjectiveC
import Testing
import UniformTypeIdentifiers

/// GitHub's runners render icons, but whether IconServices draws the Calendar's layered icon there has not been
/// seen; the tests that look at what is drawn run on the development machines only.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The Calendar's icon of the day, composed the way CalendarUIKit's `CUIKIcon` composes it on macOS 26 and 27
/// without loading CalendarUIKit, which would bring AppKit, SwiftUI, EventKit and MapKit into the Dock.
///
/// Serialized, with the test that CalendarUIKit stays unloaded first: the comparison with `CUIKIcon` loads it into
/// the test process, and nothing unloads it.
@Suite("The Calendar's icon, composed", .serialized, .timeLimit(.minutes(1)))
struct CalendarIconCompositionTests {
    init() {
        // The Dock and the standalone app have IconServices loaded already; the test process does not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    private static var testCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private static func noon(year: Int, month: Int, day: Int, in calendar: Calendar = testCalendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// Whether a CalendarUIKit image is mapped into this process.
    private static var isCalendarUIKitLoaded: Bool {
        (0..<_dyld_image_count()).contains { index in
            _dyld_get_image_name(index).map { String(cString: $0).contains("/CalendarUIKit.framework/") } ?? false
        }
    }

    // MARK: - Without CalendarUIKit

    @Test(
        "drawing the Calendar's icon leaves CalendarUIKit unloaded",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func drawsCalendarWithoutCalendarUIKit() throws {
        try #require(!Self.isCalendarUIKitLoaded, "Something loaded CalendarUIKit before this test; it must run first")
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))

        let image = LiveIconRenderer.makeCalendarImage(for: Self.noon(year: 2001, month: 2, day: 3), calendar: Self.testCalendar, descriptor: descriptor)

        #expect(image != nil)
        #expect(!Self.isCalendarUIKitLoaded)
    }

    // MARK: - What the icon says

    @Test("the weekday is the standalone short name, unless CalendarUIKit's strings ask for the full one")
    func namesWeekdayAsCalendarUIKitDoes() {
        var calendar = Self.testCalendar
        let saturday = Self.noon(year: 2001, month: 2, day: 3)
        #expect(LiveIconRenderer.CalendarIconText.weekdayName(for: saturday, calendar: calendar, isAbbreviated: true) == "Sat")
        #expect(LiveIconRenderer.CalendarIconText.weekdayName(for: saturday, calendar: calendar, isAbbreviated: false) == "Saturday")
        calendar.locale = Locale(identifier: "fr_FR")
        let frenchName = LiveIconRenderer.CalendarIconText.weekdayName(for: saturday, calendar: calendar, isAbbreviated: false)
        #expect(frenchName == "Samedi")
        // CalendarUIKit's English strings keep the key `ccc` as it is: the short name.
        #expect(LiveIconRenderer.CalendarIconText.usesFullWeekdayName(forLocalizedFormat: "ccc") == false)
        #expect(LiveIconRenderer.CalendarIconText.usesFullWeekdayName(forLocalizedFormat: "cccc") == true)
        #expect(LiveIconRenderer.CalendarIconText.usesFullWeekdayName(forLocalizedFormat: nil) == false)
    }

    @Test("the weekday is in AppKit's semibold system font, which CalendarUIKit draws it in")
    func drawsWeekdayInSemiboldSystemFont() {
        let font = LiveIconRenderer.CalendarIconText.weekdayFont(size: 51)
        let appKitFont = NSFont.systemFont(ofSize: 51, weight: .semibold)
        // AppKit names it by its alias, `.AppleSystemUIFontDemi`; Core Text by the face, `.SFNS-Semibold`.
        #expect(CTFontCopyPostScriptName(font) as String == ".SFNS-Semibold")
        #expect(CTFontGetSize(font) == appKitFont.pointSize)
        #expect(CTFontGetAscent(font) == appKitFont.ascender)
        let text = "Wednesday" as NSString
        let width = CTLineGetTypographicBounds(
            CTLineCreateWithAttributedString(NSAttributedString(string: text as String, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])),
            nil, nil, nil
        )
        #expect(abs(CGFloat(width) - text.size(withAttributes: [.font: appKitFont]).width) < 0.01)
        let variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber]
        let appKitVariation = CTFontCopyVariation(appKitFont as CTFont) as? [NSNumber: NSNumber]
        #expect(variation == appKitVariation)
    }

    @Test("the weekday shrinks as AppKit shrinks it to fit, on every canvas, short names and long")
    func shrinksWeekdayAsAppKitDoes() {
        for side: CGFloat in [16, 18, 24, 32, 128, 256, 512] {
            let size = 204 * side / 1024
            let maximumWidth = side - 2 * (34 * side / 1024)
            let appKitFont = NSFont.systemFont(ofSize: size, weight: .semibold)
            for text in ["Wed", "Sat", "Wednesday", "Donnerstag", "mercredi", "Τετάρτη", "புதன்கிழமை"] {
                let drawingContext = NSStringDrawingContext()
                drawingContext.minimumScaleFactor = 0.8
                _ = NSAttributedString(string: text, attributes: [.font: appKitFont, .tracking: 0]).boundingRect(
                    with: CGSize(width: maximumWidth, height: appKitFont.ascender - appKitFont.descender),
                    options: .usesLineFragmentOrigin,
                    context: drawingContext
                )
                let factor = LiveIconRenderer.CalendarIconText.shrinkFactor(
                    for: text,
                    font: LiveIconRenderer.CalendarIconText.weekdayFont(size: size),
                    maximumWidth: maximumWidth
                )
                if let factor {
                    #expect(abs(factor - drawingContext.actualScaleFactor) < 0.000_01, "\(text) on \(side): \(factor), AppKit \(drawingContext.actualScaleFactor)")
                } else {
                    // Fitting at no scale, AppKit stops a step or two of 1/640 above the least, where this stops at
                    // the least: the text is cut short either way, a fifth of a percent smaller here.
                    #expect(drawingContext.actualScaleFactor - 0.8 < 0.005, "\(text) on \(side): AppKit \(drawingContext.actualScaleFactor)")
                }
            }
        }
    }

    @Test("the day number is the day in the calendar's language, with its digits")
    func numbersDayInCalendarLanguage() {
        var calendar = Self.testCalendar
        let day = Self.noon(year: 2001, month: 2, day: 23)
        #expect(LiveIconRenderer.CalendarIconText.dayNumber(for: day, calendar: calendar) == "23")
        calendar.locale = Locale(identifier: "ar_EG")
        #expect(LiveIconRenderer.CalendarIconText.dayNumber(for: day, calendar: calendar) == "٢٣")
    }

    @Test("the weekday is red but in Japan and Korea, where it is black or white; grey in the tinted appearance")
    func coloursWeekdayByRegion() throws {
        let american = Locale(identifier: "en_US")
        let japanese = Locale(identifier: "ja_JP")
        let korean = Locale(identifier: "ko_KR")
        typealias Colours = LiveIconRenderer.CalendarIconText

        #expect(try #require(Colours.weekdayColor(appearance: 0, locale: american)).components == [1, 0.2196078431372549, 0.23529411764705882, 1])
        #expect(try #require(Colours.weekdayColor(appearance: 1, locale: american)).components == [1, 0.25882352941176473, 0.27058823529411763, 1])
        #expect(try #require(Colours.weekdayColor(appearance: 2, locale: american)).components == [0.8196078431372549, 0.8196078431372549, 0.8196078431372549, 1])
        for locale in [japanese, korean] {
            #expect(try #require(Colours.weekdayColor(appearance: 0, locale: locale)).components == [0, 1])
            #expect(try #require(Colours.weekdayColor(appearance: 1, locale: locale)).components == [1, 1])
        }
        #expect(try #require(Colours.dayNumberColor(appearance: 0)).components == [0, 1])
        #expect(try #require(Colours.dayNumberColor(appearance: 1)).components == [1, 1])
        #expect(try #require(Colours.dayNumberColor(appearance: 2)).components == [1, 1])
        #expect(Colours.dayNumberColor(appearance: 3) == nil)
        #expect(Colours.weekdayColor(appearance: 3, locale: american) == nil)
    }

    // MARK: - Against CUIKIcon

    /// The six icon styles the Dock draws in: light, dark, clear light and dark, tinted light and dark
    /// (`StandaloneIconStyle.descriptorSettings(for:)`), at `pointSize` and `scale`.
    private static func styleDescriptors(pointSize: CGFloat, scale: CGFloat) throws -> [(name: String, descriptor: ISImageDescriptor)] {
        let settings: [(name: String, appearance: Int, appearanceVariant: Int, isTinted: Bool)] = [
            ("light", 0, 0, false),
            ("dark", 1, 0, false),
            ("clear light", 0, 3, false),
            ("clear dark", 1, 3, false),
            ("tinted light", 0, 2, true),
            ("tinted dark", 1, 2, true),
        ]
        return try settings.map { setting in
            let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: pointSize, scale: scale) as? ISImageDescriptor)
            descriptor.appearance = setting.appearance
            descriptor.appearanceVariant = setting.appearanceVariant
            if setting.isTinted {
                descriptor.tintColor = IFColor(systemColor: 7, appearance: setting.appearance, contrast: 0, vibrancy: 0)
            }
            return (setting.name, descriptor)
        }
    }

    /// CalendarUIKit's own icon for `date`, as Calendar's Dock tile plug-in asks for it
    /// (`-[ISIcon(CUIKIcon) initWithDate:calendar:format:]`, format 0). Loads CalendarUIKit.
    private static func calendarUIKitImage(for date: Date, calendar: Calendar, descriptor: ISImageDescriptor) throws -> CGImage {
        try #require(dlopen("/System/Library/PrivateFrameworks/CalendarUIKit.framework/CalendarUIKit", RTLD_NOW) != nil)
        let iconClass: AnyClass = try #require(NSClassFromString("CUIKIcon"))
        typealias Initializer = @convention(c) (AnyObject, Selector, NSDate, NSCalendar, Int) -> Unmanaged<AnyObject>?
        let selector = NSSelectorFromString("initWithDate:calendar:format:")
        let implementation = try #require(class_getMethodImplementation(iconClass, selector))
        let initializer = unsafeBitCast(implementation, to: Initializer.self)
        let allocated = try #require((iconClass as AnyObject).perform(NSSelectorFromString("alloc"))).takeRetainedValue()
        // The initializer consumes the allocation; the extra retain is the one it releases.
        _ = Unmanaged.passRetained(allocated)
        let icon = try #require(initializer(allocated, selector, date as NSDate, calendar as NSCalendar, 0)?.takeRetainedValue() as? ISIcon)
        icon.prepareImages(forImageDescriptors: [descriptor])
        return try #require(icon.image(forImageDescriptor: descriptor)?.cgImage)
    }

    /// The image's pixels, premultiplied RGBA in sRGB, so that two images can be compared byte for byte.
    private static func pixels(of image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }

    /// How two images of the same size differ: the largest difference of any channel of any pixel, and how many
    /// pixels have a channel more than `tolerance` apart.
    private struct Difference {
        var largestChannelDifference = 0
        var pixelsBeyondTolerance = 0
        var pixelCount = 0
    }

    private static func difference(between image: CGImage, and otherImage: CGImage, tolerance: Int) -> Difference {
        let imagePixels = Self.pixels(of: image)
        let otherPixels = Self.pixels(of: otherImage)
        var difference = Difference(pixelCount: image.width * image.height)
        for pixelStart in stride(from: 0, to: imagePixels.count, by: 4) {
            var largestInPixel = 0
            for channel in 0..<4 {
                largestInPixel = max(largestInPixel, abs(Int(imagePixels[pixelStart + channel]) - Int(otherPixels[pixelStart + channel])))
            }
            difference.largestChannelDifference = max(difference.largestChannelDifference, largestInPixel)
            if largestInPixel > tolerance {
                difference.pixelsBeyondTolerance += 1
            }
        }
        return difference
    }

    /// The most any channel of any pixel may differ: on 27.2.1 the two renderings differ by at most 3 of 255, in
    /// the anti-aliasing of the glyphs' edges. A glyph a pixel off differs by over 100 along its outline.
    private static let channelTolerance = 6

    @Test(
        "composed, the Calendar's icon looks as CUIKIcon draws it, in all six icon styles, at every size and language",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func matchesCalendarUIKitInEveryStyle() throws {
        struct Case {
            let title: String
            let date: Date
            let calendar: Calendar
            let descriptor: ISImageDescriptor
        }
        func calendar(_ localeIdentifier: String) -> Calendar {
            var calendar = Self.testCalendar
            calendar.locale = Locale(identifier: localeIdentifier)
            return calendar
        }
        // Saturday the 3rd, and the days CalendarUIKit nudges a pixel either way: Monday the 14th, Sunday the 20th;
        // each in all six styles at the largest size the springboard draws.
        var cases: [Case] = []
        for date in [Self.noon(year: 2001, month: 2, day: 3), Self.noon(year: 2026, month: 12, day: 14), Self.noon(year: 2026, month: 12, day: 20)] {
            for (name, descriptor) in try Self.styleDescriptors(pointSize: 128, scale: 2) {
                cases.append(Case(title: "\(Self.testCalendar.component(.day, from: date)) \(name) 128@2", date: date, calendar: Self.testCalendar, descriptor: descriptor))
            }
        }
        // Every canvas IconServices draws on — 16, 18, 24, 32, 128, 256 and 512 points, at 1 and 2 pixels a point —
        // where AppKit rounds the baselines differently and shrinks the weekday to fit its rounded line height.
        let wednesday = Self.noon(year: 2026, month: 12, day: 23)
        for (pointSize, scale) in [(16.0, 1.0), (18.0, 1.0), (24.0, 1.0), (32.0, 1.0), (128.0, 1.0), (256.0, 1.0), (512.0, 1.0),
                                   (16.0, 2.0), (18.0, 2.0), (24.0, 2.0), (32.0, 2.0), (256.0, 2.0), (512.0, 2.0)] {
            for (name, descriptor) in try Self.styleDescriptors(pointSize: pointSize, scale: scale).prefix(2) {
                cases.append(Case(title: "23 \(name) \(Int(pointSize))@\(Int(scale))", date: wednesday, calendar: Self.testCalendar, descriptor: descriptor))
            }
        }
        // Every weekday in other languages: Japanese, whose weekday is not red; Korean; Egyptian Arabic, with its
        // own digits; and languages whose names are long enough to shrink or be cut short.
        for localeIdentifier in ["ja_JP", "ko_KR", "ar_EG", "fr_FR", "ta_IN", "my_MM", "el_GR", "ml_IN"] {
            for dayOffset in 0..<7 {
                let date = wednesday.addingTimeInterval(TimeInterval(dayOffset * 86_400))
                for (pointSize, scale) in [(128.0, 2.0), (24.0, 2.0)] {
                    let (name, descriptor) = try Self.styleDescriptors(pointSize: pointSize, scale: scale)[dayOffset % 2]
                    cases.append(Case(title: "\(23 + dayOffset) \(name) \(Int(pointSize))@\(Int(scale)) \(localeIdentifier)", date: date, calendar: calendar(localeIdentifier), descriptor: descriptor))
                }
            }
        }

        // `CUIKIcon` reads its strings in this process's language, not the calendar's: the composed icon is told
        // to choose its weekday name the same way.
        let usesFullWeekdayName = LiveIconRenderer.CalendarIconText.usesFullWeekdayName(
            forLocalizedFormat: LiveIconRenderer.CalendarIconText.calendarUIKitBundle?.localizedString(forKey: "ccc", value: "", table: nil)
        )
        var rows: [[CGImage]] = []
        var report: [String] = []
        for testCase in cases {
            let composed = try #require(LiveIconRenderer.makeCalendarImage(
                for: testCase.date,
                calendar: testCase.calendar,
                usesFullWeekdayName: usesFullWeekdayName,
                descriptor: testCase.descriptor
            ))
            let reference = try Self.calendarUIKitImage(for: testCase.date, calendar: testCase.calendar, descriptor: testCase.descriptor)
            try #require(composed.width == reference.width && composed.height == reference.height)
            let difference = Self.difference(between: composed, and: reference, tolerance: Self.channelTolerance)
            report.append("\(testCase.title): largest channel difference \(difference.largestChannelDifference), \(difference.pixelsBeyondTolerance) of \(difference.pixelCount) pixels beyond \(Self.channelTolerance)")
            #expect(difference.pixelsBeyondTolerance == 0, "\(testCase.title): \(difference.pixelsBeyondTolerance) of \(difference.pixelCount) pixels differ by more than \(Self.channelTolerance), up to \(difference.largestChannelDifference)")
            if testCase.descriptor.size.width == 128, testCase.calendar.locale == Self.testCalendar.locale {
                rows.append([composed, reference, try Self.differenceImage(between: composed, and: reference)])
            }
        }
        print(report.joined(separator: "\n"))
        if let comparisonPath = ProcessInfo.processInfo.environment["LAUNCHPAD_AWAKENER_CALENDAR_COMPARISON_PATH"] {
            try Self.writeSideBySide(rows, to: URL(filePath: comparisonPath))
        }
    }

    /// Where two images differ, white on black: each pixel the largest difference of its channels, four times over.
    private static func differenceImage(between image: CGImage, and otherImage: CGImage) throws -> CGImage {
        let imagePixels = pixels(of: image)
        let otherPixels = pixels(of: otherImage)
        var differencePixels = [UInt8](repeating: 255, count: imagePixels.count)
        for pixelStart in stride(from: 0, to: imagePixels.count, by: 4) {
            let largest = (0..<4).map { abs(Int(imagePixels[pixelStart + $0]) - Int(otherPixels[pixelStart + $0])) }.max() ?? 0
            let shown = UInt8(min(255, largest * 4))
            differencePixels[pixelStart] = shown
            differencePixels[pixelStart + 1] = shown
            differencePixels[pixelStart + 2] = shown
        }
        let provider = try #require(CGDataProvider(data: Data(differencePixels) as CFData))
        return try #require(CGImage(
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    /// Writes `rows` as one PNG, each row's images side by side over a mid grey, so that clear and white show.
    private static func writeSideBySide(_ rows: [[CGImage]], to url: URL) throws {
        let cellSide = rows.flatMap { $0 }.map(\.width).max() ?? 0
        let columnCount = rows.map(\.count).max() ?? 0
        let gap = 8
        let width = columnCount * (cellSide + gap) + gap
        let height = rows.count * (cellSide + gap) + gap
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (rowIndex, row) in rows.enumerated() {
            for (columnIndex, image) in row.enumerated() {
                let origin = CGPoint(x: gap + columnIndex * (cellSide + gap), y: height - (rowIndex + 1) * (cellSide + gap))
                context.draw(image, in: CGRect(origin: origin, size: CGSize(width: image.width, height: image.height)))
            }
        }
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }
}
