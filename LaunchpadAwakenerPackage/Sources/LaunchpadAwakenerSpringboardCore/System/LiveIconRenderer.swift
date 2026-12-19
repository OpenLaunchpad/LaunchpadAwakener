import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import UniformTypeIdentifiers

/// The icons that show the time: the Calendar's shows the day, the Clock's the hour and minute.
///
/// macOS 15's Launchpad took them from the applications' Dock tile plug-ins. Both hosts draw them here instead,
/// with IconServices and the descriptor every other icon is rendered for, so they follow the icon style the
/// same way. Calendar's plug-in draws its icon with CalendarUIKit's `CUIKIcon`, which composes a layered icon of
/// the weekday and the day number over the Calendar's base; this composes the same icon without CalendarUIKit,
/// which would bring AppKit, SwiftUI, EventKit and MapKit into the Dock. Clock's plug-in
/// (`ClockDockTile.docktileplugin`) composes a layered icon of its hands over the clock face; so does this, with
/// the hands out of the plug-in's own asset catalog.
package enum LiveIconRenderer {
    package static let calendarBundleIdentifier = "com.apple.iCal"
    package static let clockBundleIdentifier = "com.apple.clock"

    /// What an application's icon shows of the time.
    package enum Kind: Sendable, Equatable {
        /// The day: the Calendar.
        case calendar
        /// The hour and minute, and the second when the second hand shows: the Clock.
        case clock
    }

    /// The live icon `bundleIdentifier` has, if any. Bundle identifiers are compared ignoring case, as
    /// LaunchServices compares them.
    package static func kind(forBundleIdentifier bundleIdentifier: String) -> Kind? {
        if bundleIdentifier.caseInsensitiveCompare(calendarBundleIdentifier) == .orderedSame {
            return .calendar
        }
        if bundleIdentifier.caseInsensitiveCompare(clockBundleIdentifier) == .orderedSame {
            return .clock
        }
        return nil
    }

    // MARK: - Calendar

    /// The Calendar's icon without its day: the type CalendarUIKit composes the weekday and the day number over.
    static let calendarBaseTypeIdentifier = "com.apple.application-icon.calendar.base"

    /// The locale the system's own live icons are drawn in, whatever the host is localized in
    /// (``CalendarIconText/systemLocale(preferredLanguages:userLocaleIdentifier:localizations:)``).
    /// `userLocaleIdentifier` is the user's locale as set in System Settings, read from the preferences when nil.
    package static func systemLocale(
        preferredLanguages: [String] = Locale.preferredLanguages,
        userLocaleIdentifier: String? = nil
    ) -> Locale {
        CalendarIconText.systemLocale(
            preferredLanguages: preferredLanguages,
            userLocaleIdentifier: userLocaleIdentifier ?? CalendarIconText.userLocaleIdentifier
        )
    }

    /// `calendar` in the language the system's own Calendar icon is written in (``CalendarIconText/systemLocale(preferredLanguages:userLocaleIdentifier:localizations:)``),
    /// whatever the host is localized in: the Dock is localized in every language, the standalone app only in
    /// English, and `Calendar.current` comes in the host's language. `userLocaleIdentifier` is the user's locale
    /// as set in System Settings, read from the preferences when nil.
    package static func calendarInSystemLanguage(
        _ calendar: Calendar = .current,
        preferredLanguages: [String] = Locale.preferredLanguages,
        userLocaleIdentifier: String? = nil
    ) -> Calendar {
        var calendar = calendar
        calendar.locale = systemLocale(preferredLanguages: preferredLanguages, userLocaleIdentifier: userLocaleIdentifier)
        return calendar
    }

    /// The Calendar's icon for the day `date` falls on in `calendar`, rendered for `descriptor`, composed as
    /// CalendarUIKit's `-[CUIKIcon prepareImagesForImageDescriptors:]` composes it on 26 and 27: the weekday and the
    /// day number drawn by ``CalendarIconText`` on the canvas IconServices gives the descriptor, each in a layer group
    /// of its own over ``calendarBaseTypeIdentifier``. Everything is written in `calendar`'s language: pass a
    /// calendar from ``calendarInSystemLanguage(_:preferredLanguages:userLocaleIdentifier:)``. Blocks while
    /// IconServices renders, so call it on the render queue. Nil when the descriptor's appearance is one
    /// CalendarUIKit has no colours for, or when IconServices draws nothing; the static icon then stands in.
    package static func makeCalendarImage(for date: Date, calendar: Calendar, descriptor: NSObject) -> CGImage? {
        makeCalendarImage(
            for: date,
            calendar: calendar,
            usesFullWeekdayName: CalendarIconText.usesFullWeekdayName(for: calendar.locale ?? .current),
            descriptor: descriptor
        )
    }

    /// The weekday ``makeCalendarImage(for:calendar:descriptor:)`` writes on the Calendar's icon for `date` in
    /// `calendar`, rendered for `descriptor`; nil where it draws none.
    package static func calendarWeekdayText(for date: Date, calendar: Calendar, descriptor: NSObject) -> String? {
        guard let descriptor = descriptor as? ISImageDescriptor else { return nil }
        return CalendarIconText.weekdayText(
            for: date,
            calendar: calendar,
            usesFullWeekdayName: CalendarIconText.usesFullWeekdayName(for: calendar.locale ?? .current),
            canvas: CalendarIconText.Canvas(for: descriptor)
        )
    }

    /// The Calendar's icon as ``makeCalendarImage(for:calendar:descriptor:)`` draws it, with CalendarUIKit's
    /// choice of the full or the short weekday name given: `CUIKIcon` makes it in the host's language, which a
    /// comparison with it in a process of another language has to match.
    static func makeCalendarImage(for date: Date, calendar: Calendar, usesFullWeekdayName: Bool, descriptor: NSObject) -> CGImage? {
        guard let descriptor = descriptor as? ISImageDescriptor else { return nil }
        let canvas = CalendarIconText.Canvas(for: descriptor)
        guard
            let weekdayImage = CalendarIconText.makeWeekdayImage(
                for: date,
                calendar: calendar,
                usesFullWeekdayName: usesFullWeekdayName,
                canvas: canvas,
                appearance: descriptor.appearance
            ),
            let dayNumberImage = CalendarIconText.makeDayNumberImage(for: date, calendar: calendar, canvas: canvas, appearance: descriptor.appearance)
        else {
            return nil
        }
        let layerGroups = [
            weekdayLayerGroup(weekdayImage, scale: descriptor.scale),
            dayNumberLayerGroup(dayNumberImage, scale: descriptor.scale),
        ]
        guard let icon = ISIcon(typeIdentifier: calendarBaseTypeIdentifier, layerGroups: layerGroups) else { return nil }
        icon.prepareImages(forImageDescriptors: [descriptor])
        return icon.image(forImageDescriptor: descriptor)?.cgImage
    }

    /// Whether CalendarUIKit gives the Calendar's icon the look of 27 (`CUIKCalistogaIconEnabled`): IconServices
    /// places speculars, which 26 does not, and SwiftUI's `Calistoga` feature is on.
    static let calendarHasPlacedSpecular: Bool = ISIconLayerGroup.instancesRespond(to: NSSelectorFromString("specularPlacement"))
        && _os_feature_enabled_impl("SwiftUI", "Calistoga")

    /// The day number's group: white in the dark and tinted appearances, translucent, with a specular highlight.
    private static func dayNumberLayerGroup(_ image: CGImage, scale: Double) -> ISIconLayerGroup {
        let element = ISIconLayerElement(images: [IFImage(cgImage: image, scale: scale)])
        element.setOpacity(1)
        element.setFillColor(IFColor.white, forAppearance: 1)
        element.setFillColor(IFColor.white, forAppearance: 2)
        element.setHasEffects(true)
        let group = ISIconLayerGroup()
        group.setOpacity(1)
        group.setHasOverlappingChildSpecularsCombined(false)
        group.setHasSpecular(true)
        if calendarHasPlacedSpecular {
            group.setSpecularPlacement(1)
            group.setTranslucency(0.2)
        } else {
            group.setTranslucency(0.3)
            group.setTranslucency(0.5, forAppearance: 1)
            group.setTranslucency(0.5, forAppearance: 2)
        }
        group.setShadow(0.5)
        group.setShadowStyle(1)
        group.setLayers([element])
        return group
    }

    /// The weekday's group: system colour 13 in the tinted appearance, no specular, a lighter shadow in the light one.
    private static func weekdayLayerGroup(_ image: CGImage, scale: Double) -> ISIconLayerGroup {
        let element = ISIconLayerElement(images: [IFImage(cgImage: image, scale: scale)])
        element.setOpacity(1)
        if let tintedFill = IFColor(systemColor: 13) {
            element.setFillColor(tintedFill, forAppearance: 2)
        }
        element.setHasEffects(true)
        let group = ISIconLayerGroup()
        group.setOpacity(1)
        group.setHasOverlappingChildSpecularsCombined(false)
        group.setHasSpecular(false)
        group.setShadow(calendarHasPlacedSpecular ? 0.125 : 0.5)
        group.setShadow(calendarHasPlacedSpecular ? 0.05 : 0.3, forAppearance: 0)
        group.setShadowStyle(1)
        group.setShadowStyle(0, forAppearance: 2)
        group.setLayers([element])
        return group
    }

    /// Everything the Calendar's icon for `date` depends on, as text: the day in `calendar`, and the calendar,
    /// time zone and language it is told in. Two dates with the same content draw the same icon.
    package static func calendarContent(for date: Date, calendar: Calendar) -> String {
        let day = calendar.dateComponents([.era, .year, .month, .day], from: date)
        let dayDescription = [day.era, day.year, day.month, day.day].map { String($0 ?? 0) }.joined(separator: "-")
        return "\(dayDescription) \(calendar.identifier) \(calendar.timeZone.identifier) \(calendar.locale?.identifier ?? "")"
    }

    // MARK: - Clock

    /// The Clock's Dock tile plug-in's asset catalog, which holds its hands.
    package static let clockPlugInAssetCatalogURL = URL(
        filePath: "/System/Applications/Clock.app/Contents/PlugIns/ClockDockTile.docktileplugin/Contents/Resources/Assets.car"
    )

    /// The clock face without hands, the type the plug-in composes its hands over.
    static let clockFaceBaseTypeIdentifier = "com.apple.application-icon.clock.base"

    /// The largest the Clock's icon is ever drawn, in pixels: the largest icon side, at 2 pixels a point, the most
    /// any Mac display has. The hands are kept no larger.
    static let largestIconPixelSide = Int(SpringboardMetrics.maximumIconSide * 2)

    /// The Clock's hands: black, square, each pointing at twelve and turning about the image's centre. The plug-in
    /// keeps them 1024 pixels square; ``plugIn`` keeps them ``largestIconPixelSide`` square.
    package struct ClockHandImages: @unchecked Sendable {
        package let hour: CGImage?
        package let minute: CGImage?
        package let second: CGImage?

        package init(hour: CGImage?, minute: CGImage?, second: CGImage?) {
            self.hour = hour
            self.minute = minute
            self.second = second
        }

        /// The plug-in's hands, read once. Its catalog names the second hand `Secondhand`; the plug-in asks for
        /// `SecondHand`, which `NSBundle` finds regardless of case. Only the second hand has a rendition per
        /// appearance; the light one is orange, as the plug-in shows it in the light appearance (asked for without
        /// an appearance, the catalog gives a grey one). IconServices paints every hand white in the dark and
        /// tinted appearances.
        ///
        /// Kept ``largestIconPixelSide`` square rather than at the plug-in's 1024: three hands at 1024 would keep
        /// 12 MB in the Dock for icons never drawn larger than 256 pixels, and drawn from 256 they look the same.
        package static let plugIn = load(fromAssetCatalogAt: LiveIconRenderer.clockPlugInAssetCatalogURL, pixelSide: LiveIconRenderer.largestIconPixelSide)

        /// The hands in the asset catalog at `url`, each drawn `pixelSide` square into a bitmap of its own while the
        /// catalog is still there. CoreUI hands out images that decode their rendition only when first drawn; once
        /// the catalog and its renditions are gone, drawing one throws `unknown pixel format 0 rendition '(null)'`
        /// — on 27.2.1 in the standalone app, though never in the tests on 27.2.
        static func load(fromAssetCatalogAt url: URL, pixelSide: Int) -> ClockHandImages {
            guard let catalog = try? CUICatalog(url: url) else {
                return ClockHandImages(hour: nil, minute: nil, second: nil)
            }
            func ownedCopy(of namedImage: CUINamedImage?) -> CGImage? {
                namedImage?.image.flatMap { LiveIconRenderer.turned($0, clockwiseAngle: 0, pixelSide: pixelSide) }
            }
            return withExtendedLifetime(catalog) {
                ClockHandImages(
                    hour: ownedCopy(of: catalog.image(withName: "HourHand", scaleFactor: 1)),
                    minute: ownedCopy(of: catalog.image(withName: "MinuteHand", scaleFactor: 1)),
                    second: ownedCopy(of: catalog.image(withName: "Secondhand", scaleFactor: 1, appearanceName: "NSAppearanceNameAqua"))
                )
            }
        }
    }

    /// The face the Clock's icon is drawn over for `locale`: the one for its numbering system when the system
    /// declares one (Arabic-Indic and Devanagari digits), otherwise the Western one. The plug-in picks it the same
    /// way, from `+[IntlUtility numberingSystemForLocaleID:]`, which this reads from ICU through `Locale`.
    package static func clockFaceTypeIdentifier(for locale: Locale) -> String {
        let numberedIdentifier = "\(clockFaceBaseTypeIdentifier).\(locale.numberingSystem.identifier)"
        return UTType(numberedIdentifier)?.isDeclared == true ? numberedIdentifier : clockFaceBaseTypeIdentifier
    }

    /// The face the system's own Clock icon is drawn over, whatever the host is localized in: the face for the
    /// numbering system of ``systemLocale(preferredLanguages:userLocaleIdentifier:)``. The standalone app is
    /// localized only in English, so its `Locale.current` has Western digits even on an Arabic or Hindi system.
    package static func clockFaceTypeIdentifier(
        preferredLanguages: [String] = Locale.preferredLanguages,
        userLocaleIdentifier: String? = nil
    ) -> String {
        clockFaceTypeIdentifier(for: systemLocale(preferredLanguages: preferredLanguages, userLocaleIdentifier: userLocaleIdentifier))
    }

    /// Everything the Clock's icon depends on, as text: the hour and minute, the second when the second hand
    /// shows, and the face `locale` picks. Two times with the same content draw the same icon.
    package static func clockContent(hour: Int, minute: Int, second: Int?, locale: Locale) -> String {
        let time = [hour, minute, second].compactMap { $0 }.map { String(format: "%02d", $0) }.joined(separator: ":")
        return "\(time) \(clockFaceTypeIdentifier(for: locale))"
    }

    /// The Clock's icon at `hour`:`minute`, with the second hand at `second` when it is given, over the face for
    /// the system's language (``clockFaceTypeIdentifier(preferredLanguages:userLocaleIdentifier:)``), rendered for `descriptor`. Blocks while IconServices renders — about 0.2 seconds —
    /// so call it on the render queue. Nil without the plug-in's hour and minute hands, or when IconServices
    /// draws nothing; the second hand is left out when the plug-in has none.
    package static func makeClockImage(hour: Int, minute: Int, second: Int?, descriptor: NSObject) -> CGImage? {
        makeClockImage(hour: hour, minute: minute, second: second, descriptor: descriptor, handImages: .plugIn)
    }

    static func makeClockImage(hour: Int, minute: Int, second: Int?, descriptor: NSObject, handImages: ClockHandImages) -> CGImage? {
        guard let descriptor = descriptor as? ISImageDescriptor, let hourHand = handImages.hour, let minuteHand = handImages.minute else {
            return nil
        }
        let angles = clockHandAngles(hour: hour, minute: minute, second: second)
        var layerGroups = [
            handLayerGroup(hourHand, clockwiseAngle: angles.hour),
            handLayerGroup(minuteHand, clockwiseAngle: angles.minute),
        ]
        // The plug-in turns its minute hand's image here, by the minute hand's angle; this draws the second hand.
        if let secondAngle = angles.second, let secondHand = handImages.second {
            layerGroups.append(handLayerGroup(secondHand, clockwiseAngle: secondAngle))
        }
        let typeIdentifier = clockFaceTypeIdentifier()
        guard let icon = ISIcon(typeIdentifier: typeIdentifier, layerGroups: layerGroups.compactMap { $0 }) else {
            return nil
        }
        icon.prepareImages(forImageDescriptors: [descriptor])
        return icon.image(forImageDescriptor: descriptor)?.cgImage
    }

    /// How far each hand has turned clockwise from twelve, in radians, as `-[ClockDockTile rotateClockHands]`
    /// works them out: the hour hand moves on with the minutes, the minute hand with the seconds when they show.
    static func clockHandAngles(hour: Int, minute: Int, second: Int?) -> (hour: CGFloat, minute: CGFloat, second: CGFloat?) {
        let hourAngle = CGFloat(hour % 12) * .pi / 6 + CGFloat(minute) * .pi / 360
        let minuteAngle = CGFloat(minute) * .pi / 30 + CGFloat(second ?? 0) * .pi / 1800
        return (hourAngle, minuteAngle, second.map { CGFloat($0) * .pi / 30 })
    }

    /// One hand, turned, as the plug-in's `-[ClockDockTile getLayerGroupOfHand:withAngle:]` sets it up: slightly
    /// translucent and its own colour in the light appearance, opaque white in the dark and tinted ones.
    private static func handLayerGroup(_ hand: CGImage, clockwiseAngle angle: CGFloat) -> ISIconLayerGroup? {
        guard let turnedHand = turned(hand, clockwiseAngle: angle) else { return nil }
        // IconServices stretches a layer's only image over the whole icon, whatever its size: a hand kept smaller
        // than the plug-in's lies where the plug-in's does. The scale is the plug-in's; below 1 nothing is drawn.
        let element = ISIconLayerElement(images: [IFImage(cgImage: turnedHand, scale: 2)])
        element.setOpacity(0.95)
        for appearance in [1, 2] {
            element.setOpacity(1, forAppearance: appearance)
            element.setFillColor(IFColor.white, forAppearance: appearance)
        }
        element.setHasEffects(true)
        let group = ISIconLayerGroup()
        group.setOpacity(1)
        group.setHasOverlappingChildSpecularsCombined(false)
        group.setHasSpecular(false)
        group.setShadow(0.125)
        group.setShadowStyle(1)
        group.setLayers([element])
        return group
    }

    /// `image` turned clockwise by `angle` about its centre: `-[ClockDockTile rotatedHand:withAngle:]` without
    /// AppKit. The same size, or `pixelSide` square when it is given.
    static func turned(_ image: CGImage, clockwiseAngle angle: CGFloat, pixelSide: Int? = nil) -> CGImage? {
        let width = pixelSide ?? image.width
        let height = pixelSide ?? image.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        // Core Graphics turns counterclockwise for a positive angle, y pointing up.
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: -angle)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        context.draw(image, in: bounds)
        return context.makeImage()
    }
}
