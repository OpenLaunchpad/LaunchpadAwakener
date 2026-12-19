import CoreGraphics
import CoreText
import Foundation
import LaunchpadAwakenerPrivateInterfaces

extension LiveIconRenderer {
    /// The weekday and the day number of the Calendar's icon, drawn as CalendarUIKit's `CUIKDefaultIconGenerator`
    /// draws them on 26 and 27 (`_drawDateNameWithContext:`, `_drawDayNumberWithContext:`) — with Core Text where it
    /// draws with AppKit. Each is a bitmap of the whole canvas with only its text on it; IconServices stretches it
    /// over the icon.
    ///
    /// Its measures are in 1024ths of the canvas's height, as CalendarUIKit's `_roundSpecToActual:` counts them.
    enum CalendarIconText {
        /// The canvas IconServices draws a descriptor's icon on: CalendarUIKit draws the text on the size and scale
        /// `-[IFIconSpecification imageSpecificationForSize:scale:]` gives, which may differ from the descriptor's.
        struct Canvas: Equatable {
            /// In points.
            var size: CGSize
            var scale: CGFloat

            init(size: CGSize, scale: CGFloat) {
                self.size = size
                self.scale = scale
            }

            init(for descriptor: ISImageDescriptor) {
                let specification = IFIconSpecification.defaultIconSpecification()?.imageSpecification(forSize: descriptor.size, scale: descriptor.scale)
                self.init(size: specification?.size ?? descriptor.size, scale: CGFloat(specification?.scale ?? descriptor.scale))
            }

            /// `measure` 1024ths of the canvas's height, in points.
            func points(_ measure: CGFloat) -> CGFloat {
                measure * size.height / 1024
            }
        }

        // MARK: - The language

        /// CalendarUIKit's resources: its strings say which weekday name the icon shows, and it is localized in every
        /// language the system is.
        static let calendarUIKitBundle = Bundle(path: "/System/Library/PrivateFrameworks/CalendarUIKit.framework")

        /// The user's locale as set in System Settings (`AppleLocale`), before Foundation gives it the host's
        /// language to make `Locale.current`.
        static var userLocaleIdentifier: String {
            UserDefaults.standard.string(forKey: "AppleLocale") ?? Locale.current.identifier
        }

        /// The locale the system's own Calendar icon is written in, whatever the host is localized in: the user's
        /// locale (`userLocaleIdentifier`) in the first of `preferredLanguages` the system is localized in
        /// (`localizations`, CalendarUIKit's by default).
        ///
        /// It is `Locale.current` as Foundation makes it for a host localized in `localizations` — the Dock, which
        /// is localized in every language the system is. A host localized in fewer gets a `Locale.current` in the
        /// language it has, such as `en_CN` for a host localized only in English when the user writes Chinese in
        /// China. Foundation keeps the user's region and settings (calendar, first weekday, region override) and
        /// changes only the language and its script; it keeps the user's numbering system only where the new
        /// language has it and it is not that language's default.
        static func systemLocale(
            preferredLanguages: [String],
            userLocaleIdentifier: String,
            localizations: [String]? = nil
        ) -> Locale {
            let userLocale = Locale(identifier: userLocaleIdentifier)
            guard
                let localization = Bundle.preferredLocalizations(
                    from: localizations ?? calendarUIKitBundle?.localizations ?? [],
                    forPreferences: preferredLanguages
                ).first
            else {
                return userLocale
            }
            // Foundation compares the language with its script, so `en_GB` keeps a user's `en_US` as it is.
            let language = Locale.Language(identifier: localization)
            guard language.languageCode != userLocale.language.languageCode || language.script != userLocale.language.script else {
                return userLocale
            }
            var components = Locale.Components(identifier: userLocaleIdentifier)
            components.languageComponents.languageCode = language.languageCode
            components.languageComponents.script = language.script
            let localizationLocale = Locale(identifier: localization)
            let userNumberingSystem = userLocale.numberingSystem
            let keepsNumberingSystem = userNumberingSystem != localizationLocale.numberingSystem
                && localizationLocale.availableNumberingSystems.contains(userNumberingSystem)
            components.numberingSystem = keepsNumberingSystem ? userNumberingSystem : nil
            return Locale(components: components)
        }

        // MARK: - The weekday

        /// The weekday's baseline, from the canvas's top.
        static let weekdayBaseline: CGFloat = 300
        /// The room the weekday leaves on either side.
        static let weekdaySideInset: CGFloat = 34
        static let weekdayFontSize: CGFloat = 204
        /// The least the weekday is shrunk to fit; narrower still, it is cut short.
        static let weekdayMinimumScaleFactor: CGFloat = 0.8

        /// The weekday's name in `calendar`'s language, as it stands alone: the short one, or the full one where
        /// CalendarUIKit's strings ask for it (Arabic, Korean, Vietnamese, Hungarian).
        static func weekdayName(for date: Date, calendar: Calendar, isAbbreviated: Bool) -> String? {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .none
            formatter.calendar = calendar
            formatter.locale = calendar.locale
            formatter.formattingContext = .standalone
            let names = (isAbbreviated ? formatter.shortStandaloneWeekdaySymbols : formatter.standaloneWeekdaySymbols) ?? []
            let weekdayIndex = calendar.component(.weekday, from: date) - 1
            return names.indices.contains(weekdayIndex) ? names[weekdayIndex] : nil
        }

        /// CalendarUIKit looks its string `ccc` up in its own strings: those of a language that wants the full name
        /// say `cccc`. This reads the same strings, from the framework's resources without loading its code, in the
        /// language of `locale` — the language the icon is written in — rather than in the host's own language.
        static func usesFullWeekdayName(for locale: Locale) -> Bool {
            guard let calendarUIKitBundle else { return false }
            let localizedFormat = if #available(macOS 15.4, *) {
                calendarUIKitBundle.localizedString(forKey: "ccc", value: "", table: nil, localizations: [locale.language])
            } else {
                calendarUIKitBundle.localizedString(forKey: "ccc", value: "", table: nil)
            }
            return usesFullWeekdayName(forLocalizedFormat: localizedFormat)
        }

        static func usesFullWeekdayName(forLocalizedFormat localizedFormat: String?) -> Bool {
            guard let localizedFormat else { return false }
            return localizedFormat != "ccc"
        }

        /// The weekday's colour: red, but black or white where the weekday is not red (Japan and Korea); light
        /// grey in the tinted appearance. Nil for an appearance CalendarUIKit has no colour for.
        static func weekdayColor(appearance: Int, locale: Locale?) -> CGColor? {
            let regionCode = locale.flatMap { ($0 as NSLocale).object(forKey: .countryCode) as? String }
            let isNotRed = regionCode.map { ["JP", "KR"].contains($0) } ?? false
            let standardRGB = CGColorSpace(name: CGColorSpace.sRGB)!
            switch appearance {
            case 0:
                return isNotRed ? CGColor(gray: 0, alpha: 1) : CGColor(colorSpace: standardRGB, components: [1, 0.2196078431372549, 0.23529411764705882, 1])
            case 1:
                return isNotRed ? CGColor(gray: 1, alpha: 1) : CGColor(colorSpace: standardRGB, components: [1, 0.25882352941176473, 0.27058823529411763, 1])
            case 2:
                return CGColor(colorSpace: standardRGB, components: [0.8196078431372549, 0.8196078431372549, 0.8196078431372549, 1])
            default:
                return nil
            }
        }

        /// The system font, semibold, `size` points: AppKit's `+[NSFont systemFontOfSize:weight:]` without AppKit.
        static func weekdayFont(size: CGFloat) -> CTFont {
            // Core Text's UI font usage attribute (`kCTFontUIUsageAttribute`, which the SDK does not declare) picks the
            // system font with its optical size; the demi usage is semibold.
            let descriptor = CTFontDescriptorCreateWithAttributes([
                "NSCTFontUIUsageAttribute" as CFString: "CTFontDemiUsage" as CFString,
                kCTFontSizeAttribute: size,
            ] as CFDictionary)
            return CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }

        /// `font` at `factor` times its size, rounded to a quarter point, as CalendarUIKit's
        /// `-[NSFont cuik_fontScaledByScaleFactor:]` scales it.
        static func scaled(_ font: CTFont, by factor: CGFloat) -> CTFont {
            let size = (CTFontGetSize(font) * factor * 4).rounded() / 4
            return CTFontCreateCopyWithAttributes(font, size, nil, nil)
        }

        /// The room the weekday has on `canvas`, in points.
        private static func weekdayMaximumWidth(on canvas: Canvas) -> CGFloat {
            canvas.size.width - 2 * canvas.points(weekdaySideInset)
        }

        /// The weekday of `date` as the icon writes it on `canvas`: in `calendar`'s language, the full name where
        /// `usesFullWeekdayName` asks for it and it fits at the least scale, the short one otherwise.
        static func weekdayText(
            for date: Date,
            calendar: Calendar,
            usesFullWeekdayName: Bool,
            canvas: Canvas
        ) -> String? {
            guard let name = weekdayName(for: date, calendar: calendar, isAbbreviated: !usesFullWeekdayName) else { return nil }
            let leastFont = scaled(weekdayFont(size: canvas.points(weekdayFontSize)), by: weekdayMinimumScaleFactor)
            // A full name too wide even at the least scale gives way to the short one.
            if width(of: name, font: leastFont) > weekdayMaximumWidth(on: canvas),
               let shortName = weekdayName(for: date, calendar: calendar, isAbbreviated: true) {
                return shortName
            }
            return name
        }

        /// The weekday of `date` in `calendar`, on its own bitmap of the canvas.
        static func makeWeekdayImage(
            for date: Date,
            calendar: Calendar,
            usesFullWeekdayName: Bool,
            canvas: Canvas,
            appearance: Int
        ) -> CGImage? {
            guard
                let color = weekdayColor(appearance: appearance, locale: calendar.locale),
                let name = weekdayText(for: date, calendar: calendar, usesFullWeekdayName: usesFullWeekdayName, canvas: canvas)
            else {
                return nil
            }
            let maximumWidth = weekdayMaximumWidth(on: canvas)
            var font = weekdayFont(size: canvas.points(weekdayFontSize))
            let factor = shrinkFactor(for: name, font: font, maximumWidth: maximumWidth) ?? weekdayMinimumScaleFactor
            if factor != 1 {
                font = scaled(font, by: factor)
            }
            var line = makeLine(name, font: font, color: color)
            if CTLineGetTypographicBounds(line, nil, nil, nil) > maximumWidth {
                let ellipsis = makeLine("\u{2026}", font: font, color: color)
                line = CTLineCreateTruncatedLine(line, Double(maximumWidth), .end, ellipsis) ?? line
            }
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            return draw(line, on: canvas, at: CGPoint(x: (canvas.size.width - lineWidth) / 2, y: drawnBaseline(canvas.points(weekdayBaseline), font: font)))
        }

        /// How much AppKit shrinks `text` in `font` to fit one line `maximumWidth` wide and as tall as `font`'s
        /// ascender and descender, as CalendarUIKit asks it to with an `NSStringDrawingContext` whose
        /// `minimumScaleFactor` is ``weekdayMinimumScaleFactor``; 1 when it fits as it is, nil when it fits at no
        /// scale down to that, and is cut short at it instead.
        ///
        /// AppKit tries scales from 1 down in steps of 1/160, the font's size at each rounded to a quarter point, and
        /// takes the first at which the line is no wider than the room and its laid-out height (``lineHeight(of:)``)
        /// no taller than the unrounded ascender and descender — which AppKit's rounding makes some sizes miss even
        /// when the text is narrow, so a short weekday shrinks on the smallest canvases and on the 512-point one.
        /// Near the least it halves the last step twice. Measured against `-[NSStringDrawingContext
        /// actualScaleFactor]` on 27.2.1; where nothing fits, AppKit settles a step of 1/640 or two above the least,
        /// which this does not reproduce.
        static func shrinkFactor(for text: String, font: CTFont, maximumWidth: CGFloat) -> CGFloat? {
            let maximumHeight = CTFontGetAscent(font) + CTFontGetDescent(font)
            func fits(_ candidate: CTFont) -> Bool {
                width(of: text, font: candidate) <= maximumWidth && lineHeight(of: candidate) <= maximumHeight
            }
            func fits(atFactor factor: CGFloat) -> Bool {
                fits(scaled(font, by: factor))
            }
            if fits(font) {
                return 1
            }
            var largestNotFitting: CGFloat = 1
            for step in 1... {
                let factor = 1 - CGFloat(step) / 160
                guard factor > weekdayMinimumScaleFactor + 0.000_001 else { break }
                if fits(atFactor: factor) {
                    return factor
                }
                largestNotFitting = factor
            }
            // Between the last step and the least, AppKit halves the gap twice before settling on the least.
            for _ in 0..<2 {
                let factor = (weekdayMinimumScaleFactor + largestNotFitting) / 2
                if fits(atFactor: factor) {
                    return factor
                }
                largestNotFitting = factor
            }
            return fits(atFactor: weekdayMinimumScaleFactor) ? weekdayMinimumScaleFactor : nil
        }

        /// The height AppKit lays a line of the semibold system font out in, without the font's leading: its
        /// ascender rounded, and its descender rounded up at 21 points and below, rounded above. Measured on 27.2.1
        /// with `-[NSAttributedString boundingRectWithSize:options:context:]` at every quarter point from 2 to 210.
        static func lineHeight(of font: CTFont) -> CGFloat {
            let descent = CTFontGetDescent(font)
            return CTFontGetAscent(font).rounded() + (CTFontGetSize(font) <= 21 ? descent.rounded(.up) : descent.rounded())
        }

        // MARK: - The day number

        /// The day number's baseline, from the canvas's top.
        static let dayNumberBaseline: CGFloat = 850
        /// `.SFSoftNumeric-Regular`'s size, or a smaller one for Malayalam's and Tamil's taller digits.
        static func dayNumberFontSize(languageCode: String?, localizedOne: String?) -> CGFloat {
            if languageCode == "ml", localizedOne == "\u{0D67}" {
                return 496
            }
            if languageCode == "ta", localizedOne == "\u{0BE7}" {
                return 596
            }
            return 638
        }

        /// The day of `date` in `calendar`, in the digits of `calendar`'s language.
        static func dayNumber(for date: Date, calendar: Calendar) -> String? {
            let formatter = NumberFormatter()
            formatter.locale = calendar.locale
            return formatter.string(from: NSNumber(value: calendar.component(.day, from: date)))
        }

        /// The day number's colour: black in the light appearance, white in the dark and tinted ones.
        static func dayNumberColor(appearance: Int) -> CGColor? {
            switch appearance {
            case 0: CGColor(gray: 0, alpha: 1)
            case 1, 2: CGColor(gray: 1, alpha: 1)
            default: nil
            }
        }

        /// The day of `date` in `calendar`, on its own bitmap of the canvas.
        static func makeDayNumberImage(for date: Date, calendar: Calendar, canvas: Canvas, appearance: Int) -> CGImage? {
            guard let color = dayNumberColor(appearance: appearance), let number = dayNumber(for: date, calendar: calendar) else {
                return nil
            }
            // CalendarUIKit asks the current locale, which in the Dock is the system's: the language the icon is in.
            let locale = calendar.locale ?? .current
            let oneFormatter = NumberFormatter()
            oneFormatter.locale = locale
            let fontSize = dayNumberFontSize(
                languageCode: (locale as NSLocale).object(forKey: .languageCode) as? String,
                localizedOne: oneFormatter.string(from: 1)
            )
            let font = CTFontCreateWithNameAndOptions(".SFSoftNumeric-Regular" as CFString, canvas.points(fontSize), nil, CTFontOptions(rawValue: 0x20000))
            // Eastern Arabic digits are drawn in their Urdu forms.
            let isExtendedArabic = calendar.locale.map { ($0 as NSLocale).object(forKey: NSLocale.Key(rawValue: "numbers")) as? String == "arabext" } ?? false
            let line = makeLine(number, font: font, color: color, languageIdentifier: isExtendedArabic ? "ur" : nil)
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            // CalendarUIKit moves a few days a pixel so that they look centred.
            let nudge: CGFloat = switch number {
            case "20", "29": 1 / canvas.scale
            case "4", "14": -1 / canvas.scale
            default: 0
            }
            return draw(line, on: canvas, at: CGPoint(x: (canvas.size.width - lineWidth) / 2 + nudge, y: drawnBaseline(canvas.points(dayNumberBaseline), font: font)))
        }

        // MARK: - Drawing

        /// Where AppKit puts the baseline CalendarUIKit asks for at `baseline` points from the top. It draws the text
        /// in a rectangle `font`'s ascender above the baseline, and AppKit lays a line's baseline the ascender
        /// rounded to a whole point below the rectangle's top: the text lands up to half a point lower or higher.
        /// Measured against AppKit's drawing on 27.2.1 at every canvas from 16 to 512 points, at 1 and 2 pixels a
        /// point.
        static func drawnBaseline(_ baseline: CGFloat, font: CTFont) -> CGFloat {
            let ascent = CTFontGetAscent(font)
            return baseline - ascent + ascent.rounded()
        }

        private static func makeLine(_ text: String, font: CTFont, color: CGColor, languageIdentifier: String? = nil) -> CTLine {
            // A tracking of 0, as CalendarUIKit sets it, turns off the tracking the system font adds by size.
            var attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTTrackingAttributeName as String): 0,
            ]
            if let languageIdentifier {
                attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = languageIdentifier
            }
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }

        private static func width(of text: String, font: CTFont) -> CGFloat {
            CGFloat(CTLineGetTypographicBounds(makeLine(text, font: font, color: CGColor(gray: 0, alpha: 1)), nil, nil, nil))
        }

        /// `line` on a clear bitmap of the canvas, starting at `origin` on its baseline; `origin.y` counts from the
        /// top, as CalendarUIKit's flipped context does. Generic RGB, alpha first, as CalendarUIKit's
        /// `+[NSImage cuik_drawImageWithSize:scale:drawBlock:]` makes it.
        private static func draw(_ line: CTLine, on canvas: Canvas, at origin: CGPoint) -> CGImage? {
            guard
                // `kCGColorSpaceGenericRGB`, which Swift does not import; its value is its own name.
                let colorSpace = CGColorSpace(name: "kCGColorSpaceGenericRGB" as CFString),
                let context = CGContext(
                    data: nil,
                    width: Int(canvas.size.width * canvas.scale),
                    height: Int(canvas.size.height * canvas.scale),
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                )
            else {
                return nil
            }
            context.scaleBy(x: canvas.scale, y: canvas.scale)
            context.textPosition = CGPoint(x: origin.x, y: canvas.size.height - origin.y)
            CTLineDraw(line, context)
            return context.makeImage()
        }
    }
}
