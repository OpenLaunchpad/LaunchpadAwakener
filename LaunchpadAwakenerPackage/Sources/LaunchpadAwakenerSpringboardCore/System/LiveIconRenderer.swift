import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import UniformTypeIdentifiers

/// The icons that show the time: the Calendar's shows the day, the Clock's the hour and minute.
///
/// macOS 15's Launchpad took them from the applications' Dock tile plug-ins. Both hosts draw them here instead,
/// with IconServices and the descriptor every other icon is rendered for, so they follow the icon style the
/// same way. Calendar's plug-in draws its icon with CalendarUIKit's `-[ISIcon initWithDate:calendar:format:]`;
/// so does this, loading CalendarUIKit the first time (``calendarUIKit``). Clock's plug-in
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

    /// CalendarUIKit, which draws the Calendar's icon. Not linked: it would bring some thirty frameworks into the
    /// Dock with the payload, and make the payload fail to load where it is missing. Loaded the first time the
    /// Calendar's icon is drawn, on the render queue.
    package static let calendarUIKit = OnDemandFramework.calendarUIKit()

    /// The Calendar's icon for the day `date` falls on in `calendar`, rendered for `descriptor`. Blocks while
    /// `calendarUIKit` loads, the first time, and while IconServices renders, so call it on the render queue. Nil
    /// when CalendarUIKit is not there or does not draw it; the static icon then stands in.
    package static func makeCalendarImage(
        for date: Date,
        calendar: Calendar,
        descriptor: NSObject,
        calendarUIKit: OnDemandFramework = LiveIconRenderer.calendarUIKit
    ) -> CGImage? {
        guard
            let descriptor = descriptor as? ISImageDescriptor,
            calendarUIKit.load(),
            let icon = ISIcon(date: date, calendar: calendar, format: 0)
        else {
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

    /// Everything the Clock's icon depends on, as text: the hour and minute, the second when the second hand
    /// shows, and the face `locale` picks. Two times with the same content draw the same icon.
    package static func clockContent(hour: Int, minute: Int, second: Int?, locale: Locale) -> String {
        let time = [hour, minute, second].compactMap { $0 }.map { String(format: "%02d", $0) }.joined(separator: ":")
        return "\(time) \(clockFaceTypeIdentifier(for: locale))"
    }

    /// The Clock's icon at `hour`:`minute`, with the second hand at `second` when it is given, over the face for
    /// the current language, rendered for `descriptor`. Blocks while IconServices renders — about 0.2 seconds —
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
        let typeIdentifier = clockFaceTypeIdentifier(for: .current)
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
