import CoreGraphics
import CoreText
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The iOS style's badge and the Clock's sweeping second hand: iOS 27.2's `SBIconBadgeView` and
/// `SBHClockApplicationIconImageView`, sized for the Mac's icons. The numbers are SpringBoard's, worked out by hand.
///
/// The time limit only turns a hang into a failure. It runs from the test's start, including the wait for the
/// main actor behind every other suite's tests, which on GitHub's runners reached a minute and a half: five
/// minutes leaves room for that wait and still ends a hang long before the job's own timeout.
@Suite("The iOS style's badges and second hand", .timeLimit(.minutes(5)))
@MainActor
struct SpringboardBadgeLayerTests {
    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1470, height: 956),
            dockOrientation: .bottom,
            dockThickness: 79,
            notchHeight: 0,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    private static func application(_ rowIdentifier: Int64, bundleIdentifier: String) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Application \(rowIdentifier)",
            bundleIdentifier: bundleIdentifier,
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    private static let messages = application(10, bundleIdentifier: "com.apple.MobileSMS")
    private static let mail = application(11, bundleIdentifier: "com.apple.mail")
    private static let podcasts = application(13, bundleIdentifier: "com.apple.podcasts")
    private static let clock = application(15, bundleIdentifier: "com.apple.clock")

    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 50),
        title: "Other",
        pages: [LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 51), applications: [mail, podcasts])]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [
            .application(messages),
            .folder(folder),
            .application(clock),
        ]),
    ])

    private static func makeInterface(style: SpringboardStyle) -> SpringboardInterface {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        return SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, style: style, applyEdit: { _ in })
    }

    private static func mainItemLayer(of item: LaunchpadItemIdentifier, in interface: SpringboardInterface) throws -> SpringboardItemLayer {
        try #require(interface.mainPages.itemLayers.first { $0.item?.identifier == item })
    }

    private static func makeItemLayer(_ item: LaunchpadItem) -> SpringboardItemLayer {
        let itemLayer = SpringboardItemLayer()
        itemLayer.configure(with: item, metrics: metrics, scale: 2)
        itemLayer.frame = CGRect(origin: .zero, size: metrics.cellSize)
        itemLayer.layoutIfNeeded()
        return itemLayer
    }

    /// How much larger than SpringBoard's numbers the badge is drawn on an icon of `iconSide`.
    private static func sizeMultiplier(forIconSide iconSide: CGFloat) -> CGFloat {
        iconSide * SpringboardItemLayer.iconShapeFraction / SpringboardBadgeLayer.referenceIconSide
    }

    // MARK: - Size and place

    @Test("the badge is SpringBoard's 26-point circle, 11 points out past the icon's top right, scaled to the icon")
    func sizesBadgeAsSpringBoard() throws {
        // On a 64-point icon shape, SpringBoard's own numbers.
        let oneDigitSize = SpringboardBadgeLayer.badgeSize(forLabel: "3", sizeMultiplier: 1)
        #expect(oneDigitSize == CGSize(width: 26, height: 26))
        let iconShapeFrame = CGRect(x: 10, y: 20, width: 64, height: 64)
        #expect(SpringboardBadgeLayer.badgeFrame(size: oneDigitSize, iconShapeFrame: iconShapeFrame, sizeMultiplier: 1) == CGRect(x: 59, y: 69, width: 26, height: 26))
        // Wider than the circle once the text and 6 points either side are.
        let longTextWidth = SpringboardBadgeLayer.textWidth(of: "1,250", sizeMultiplier: 1)
        #expect(longTextWidth > 14)
        #expect(SpringboardBadgeLayer.badgeSize(forLabel: "1,250", sizeMultiplier: 1) == CGSize(width: longTextWidth + 12, height: 26))

        // System 16 regular; a lone character with monospaced digits, more than one with proportional ones.
        let oneDigitFont = SpringboardBadgeLayer.font(forLabel: "3", sizeMultiplier: 1)
        #expect(CTFontGetSize(oneDigitFont) == 16)
        #expect(Self.hasMonospacedDigits(oneDigitFont))
        #expect(!Self.hasMonospacedDigits(SpringboardBadgeLayer.font(forLabel: "12", sizeMultiplier: 1)))

        // On a Mac icon: the icon's rounded square is 824 of its 1024, and everything grows with it from 64 points.
        let itemLayer = Self.makeItemLayer(.application(Self.messages))
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        itemLayer.layoutIfNeeded()
        let badgeLayer = try #require(itemLayer.statusLabelLayer as? SpringboardBadgeLayer)
        let multiplier = Self.sizeMultiplier(forIconSide: Self.metrics.iconSide)
        #expect(abs(badgeLayer.sizeMultiplier - multiplier) < 0.0001)
        let shapeFrame = SpringboardItemLayer.iconShapeFrame(forIconFrame: itemLayer.iconFrame)
        #expect(abs(shapeFrame.width - Self.metrics.iconSide * 824 / 1024) < 0.0001)
        #expect(abs(shapeFrame.midX - itemLayer.iconFrame.midX) < 0.0001 && abs(shapeFrame.midY - itemLayer.iconFrame.midY) < 0.0001)
        // Rounded to the screen's pixels, half a point at 2×.
        #expect(abs(badgeLayer.frame.width - 26 * multiplier) <= 0.5)
        #expect(abs(badgeLayer.frame.height - 26 * multiplier) <= 0.5)
        #expect(abs(badgeLayer.frame.maxX - (shapeFrame.maxX + 11 * multiplier)) <= 0.5)
        #expect(abs(badgeLayer.frame.maxY - (shapeFrame.maxY + 11 * multiplier)) <= 0.5)
        #expect(abs(badgeLayer.cornerRadius - badgeLayer.bounds.height / 2) < 0.0001)

        // Where the 15 badge went: on the jitter layer, above and outside the picture's group.
        #expect(badgeLayer.superlayer === itemLayer.jitterLayer)
        let jitterSublayers = try #require(itemLayer.jitterLayer.sublayers)
        let imageGroupIndex = try #require(jitterSublayers.firstIndex { $0.sublayers?.contains(itemLayer.imageLayer) ?? false })
        #expect(try #require(jitterSublayers.firstIndex { $0 === badgeLayer }) > imageGroupIndex)

        // A folder's badge goes on its frosted square, the folder's icon in the iOS style.
        let folderItemLayer = Self.makeItemLayer(.folder(Self.folder))
        folderItemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        folderItemLayer.layoutIfNeeded()
        let folderBadgeLayer = try #require(folderItemLayer.statusLabelLayer as? SpringboardBadgeLayer)
        #expect(abs(folderBadgeLayer.frame.maxX - (folderItemLayer.folderBackdropFrame.maxX + 11 * multiplier)) <= 0.5)
        #expect(abs(folderBadgeLayer.frame.maxY - (folderItemLayer.folderBackdropFrame.maxY + 11 * multiplier)) <= 0.5)
    }

    @Test("text wider than 65 points is cut in the middle, the limit growing with the badge")
    func truncatesBadgeTextBeyond65Points() throws {
        let longLabel = "123,456,789,012,345,678"
        #expect(SpringboardBadgeLayer.untruncatedTextWidth(of: longLabel, sizeMultiplier: 1) > 65)
        let truncatedWidth = SpringboardBadgeLayer.textWidth(of: longLabel, sizeMultiplier: 1)
        #expect(truncatedWidth <= 65)
        #expect(truncatedWidth > 50)
        #expect(SpringboardBadgeLayer.badgeSize(forLabel: longLabel, sizeMultiplier: 1).width <= 65 + 12)
        // Short text stays whole.
        let shortLabel = "1,234"
        #expect(SpringboardBadgeLayer.textWidth(of: shortLabel, sizeMultiplier: 1) == SpringboardBadgeLayer.untruncatedTextWidth(of: shortLabel, sizeMultiplier: 1))

        // On a larger icon everything scales together, the limit as well.
        #expect(SpringboardBadgeLayer.textWidth(of: longLabel, sizeMultiplier: 1.25) <= 65 * 1.25)
        #expect(SpringboardBadgeLayer.textWidth(of: longLabel, sizeMultiplier: 1.25) > 65)
        #expect(CTFontGetSize(SpringboardBadgeLayer.font(forLabel: "3", sizeMultiplier: 1.25)) == 20)

        // What is drawn ends in the badge, the text drawn at the badge's size times the screen's scale.
        let badgeLayer = SpringboardBadgeLayer(appearance: .standard, sizeMultiplier: 1, contentsScale: 2)
        badgeLayer.setLabel(longLabel, animated: false)
        let image = try #require(badgeLayer.textLayer.contents.map { $0 as! CGImage })
        #expect(image.width == Int((badgeLayer.bounds.width * 2).rounded(.up)))
        #expect(image.height == 52)
    }

    // MARK: - Colours

    @Test("the badge takes SpringBoard's colours in every icon style")
    func colorsBadgeForEachIconStyle() throws {
        // Default light and dark: systemRed in either appearance, white text.
        expect(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 0)).background, srgb: [1, 0.2314, 0.1882, 1])
        expect(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 1)).background, srgb: [1, 0.2706, 0.2275, 1])
        expectGrey(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 0)).text, [1, 1])
        expectGrey(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 1)).text, [1, 1])
        // The accessibility settings that redden the Dock's badge leave SpringBoard's alone.
        expect(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 0, increasesContrast: true)).background, srgb: [1, 0.2314, 0.1882, 1])

        // Clear: white with black text at 0.65.
        for style: UInt8 in [2, 3] {
            let colors = SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: style))
            expectGrey(colors.background, [1, 1])
            expectGrey(colors.text, [0, 0.65])
        }

        // Tinted light: the tint at brightness −0.5 under white at 0.9, the text the tint at brightness −0.5.
        let tint = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        let tintedLight = SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 4, tintColor: tint))
        expect(tintedLight.background, components: [0.87, 0.89, 0.93, 1])
        expect(tintedLight.text, components: [0, 0, 0.3, 1])
        // Tinted dark: the tint at brightness +0.1, the text black at 0.55.
        let tintedDark = SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 5, tintColor: tint))
        expect(tintedDark.background, components: [0.3, 0.5, 0.9, 1])
        expectGrey(tintedDark.text, [0, 0.55])
        // A tinted style without a tint falls back to the red of its light or dark appearance.
        expect(SpringboardBadgeLayer.colors(for: SpringboardBadgeAppearance(iconStyle: 5)).background, srgb: [1, 0.2706, 0.2275, 1])

        // Drawn by Core Animation: the red circle with white text, and the white one with dark text.
        let redPixels = try Self.render(badgeLabel: "8", appearance: .standard)
        let redRow = redPixels.row(at: redPixels.height / 2)
        let redPixel = redRow[3]
        #expect(redPixel.red > 250 && abs(redPixel.green - 59) <= 4 && abs(redPixel.blue - 48) <= 4, "\(redPixel)")
        #expect(redRow.contains { $0.red > 230 && $0.green > 230 && $0.blue > 230 }, "No white text across the middle")

        let clearPixels = try Self.render(badgeLabel: "8", appearance: SpringboardBadgeAppearance(iconStyle: 2))
        let clearRow = clearPixels.row(at: clearPixels.height / 2)
        #expect(clearRow[3].red > 250 && clearRow[3].green > 250 && clearRow[3].blue > 250, "\(clearRow[3])")
        #expect(clearRow.contains { $0.red < 140 && $0.green < 140 && $0.blue < 140 && $0.red > 40 }, "No grey text across the middle")
    }

    /// `label` on a badge 26 points across, drawn over black one point to a pixel.
    private static func render(badgeLabel label: String, appearance: SpringboardBadgeAppearance) throws -> RenderedBadgePixels {
        let badgeLayer = SpringboardBadgeLayer(appearance: appearance, sizeMultiplier: 1, contentsScale: 1)
        badgeLayer.setLabel(label, animated: false)
        let canvasLayer = CALayer()
        canvasLayer.frame = CGRect(origin: .zero, size: badgeLayer.bounds.size)
        canvasLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        badgeLayer.frame.origin = .zero
        canvasLayer.addSublayer(badgeLayer)
        return try RenderedBadgePixels(of: canvasLayer)
    }

    // MARK: - Animation

    @Test("a badge pops in and out with SpringBoard's spring and crossfades a new number")
    func popsBadgeInAndOutWithSpring() async throws {
        let itemLayer = Self.makeItemLayer(.application(Self.messages))

        // Put without animation, as when the page is filled: no spring.
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        let quietBadgeLayer = try #require(itemLayer.statusLabelLayer)
        #expect(quietBadgeLayer.animationKeys() == nil)
        itemLayer.setStatusLabel(nil, style: .ios, appearance: .standard)
        #expect(itemLayer.statusLabelLayer == nil)
        #expect(quietBadgeLayer.superlayer == nil)

        // Arriving: scale 0.01 to 1 on a spring of 0.34071 s and damping ratio 0.9.
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard, animated: true)
        let badgeLayer = try #require(itemLayer.statusLabelLayer as? SpringboardBadgeLayer)
        let popIn = try #require(badgeLayer.animation(forKey: SpringboardBadgeLayer.popAnimationKey) as? CASpringAnimation)
        #expect(popIn.keyPath == "transform.scale")
        #expect(popIn.fromValue as? CGFloat == 0.01)
        #expect(popIn.toValue as? CGFloat == 1)
        #expect(abs(popIn.stiffness - pow(2 * .pi / 0.34071, 2)) < 0.01)
        #expect(abs(popIn.damping - 4 * .pi * 0.9 / 0.34071) < 0.001)
        #expect(popIn.mass == 1)

        // A new number crossfades.
        itemLayer.setStatusLabel("4", style: .ios, appearance: .standard, animated: true)
        #expect(itemLayer.statusLabelLayer === badgeLayer)
        let crossfade = try #require(badgeLayer.animation(forKey: SpringboardBadgeLayer.crossfadeAnimationKey) as? CATransition)
        #expect(crossfade.type == .fade)
        #expect(badgeLayer.label == "4")

        // Leaving: gone from the item at once, shrinking to 0.01 on the same spring, then removed.
        itemLayer.setStatusLabel(nil, style: .ios, appearance: .standard, animated: true)
        #expect(itemLayer.statusLabelLayer == nil)
        #expect(badgeLayer.superlayer === itemLayer.jitterLayer)
        let popOut = try #require(badgeLayer.animation(forKey: SpringboardBadgeLayer.popAnimationKey) as? CASpringAnimation)
        #expect(popOut.fromValue as? CGFloat == 1)
        #expect(popOut.toValue as? CGFloat == 0.01)
        #expect(abs(popOut.damping - 4 * .pi * 0.9 / 0.34071) < 0.001)
        for _ in 0..<300 where badgeLayer.superlayer != nil {
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(badgeLayer.superlayer == nil)

        // In a showing, the badges of a source's whole report, sent as it starts, appear with their icons; a badge
        // changed afterwards pops in; a page filled with badges known already does not.
        let interface = Self.makeInterface(style: .ios)
        defer { interface.tearDown() }
        let source = RecordingBadgeSource()
        interface.startBadges(from: source)
        source.send([
            .disabledBundleIdentifiers([]),
            .replaceAll(source: .notificationCenter, labels: ["com.apple.mail": "2"]),
        ])
        let folderItemLayer = try Self.mainItemLayer(of: Self.folder.identifier, in: interface)
        let folderBadgeLayer = try #require(folderItemLayer.statusLabelLayer as? SpringboardBadgeLayer)
        #expect(folderBadgeLayer.animationKeys() == nil)
        source.send([.label("250", bundleIdentifier: "com.apple.mobilesms", source: .notificationCenter)])
        let messagesLayer = try Self.mainItemLayer(of: Self.messages.identifier, in: interface)
        let reportedBadgeLayer = try #require(messagesLayer.statusLabelLayer as? SpringboardBadgeLayer)
        #expect(reportedBadgeLayer.animation(forKey: SpringboardBadgeLayer.popAnimationKey) != nil)
        reportedBadgeLayer.removeAllAnimations()
        interface.putIcons(in: messagesLayer)
        #expect(reportedBadgeLayer.animation(forKey: SpringboardBadgeLayer.popAnimationKey) == nil)
    }

    // MARK: - Second hand

    @Test("in the iOS style the Clock's second hand sweeps round once a minute, continuously, from the current second")
    func sweepsSecondHandContinuously() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 41, second: 15, nanosecond: 250_000_000)))

        let secondHandLayer = SpringboardClockSecondHandLayer(color: CGColor(gray: 1, alpha: 1))
        secondHandLayer.startSweeping(at: date, calendar: calendar)
        let sweep = try #require(secondHandLayer.animation(forKey: SpringboardClockSecondHandLayer.sweepAnimationKey) as? CABasicAnimation)
        #expect(sweep.keyPath == "transform.rotation.z")
        // (15.25 / 30)·π clockwise, which is a negative angle with y up; one turn further, clockwise.
        let startAngle = try #require(sweep.fromValue as? CGFloat)
        let endAngle = try #require(sweep.toValue as? CGFloat)
        #expect(abs(startAngle + 15.25 / 30 * .pi) < 0.0001)
        #expect(abs(endAngle - (startAngle - 2 * .pi)) < 0.0001)
        #expect(sweep.duration == 60)
        #expect(sweep.repeatCount == .infinity)
        #expect(sweep.timingFunction.map(Self.controlPoints(of:)) == [0, 0, 1, 1])
        secondHandLayer.stopSweeping()
        #expect(secondHandLayer.animation(forKey: SpringboardClockSecondHandLayer.sweepAnimationKey) == nil)

        // SpringBoard's thin hand on a 1024-unit face: 2.7 wide, at least 1 point; 402 long; a 44 tail.
        let largeHand = SpringboardClockSecondHandLayer.handGeometry(forFaceSide: 512)
        #expect(abs(largeHand.width - 1.35) < 0.0001)
        #expect(abs(largeHand.length - 201) < 0.0001)
        #expect(abs(largeHand.tail - 22) < 0.0001)
        #expect(SpringboardClockSecondHandLayer.handGeometry(forFaceSide: 80).width == 1)
        // Laid out on the face: pointing at twelve from its centre, turning about it.
        secondHandLayer.layout(forFaceFrame: CGRect(x: 100, y: 100, width: 512, height: 512))
        #expect(secondHandLayer.frame == CGRect(x: 100, y: 100, width: 512, height: 512))
        #expect(abs(secondHandLayer.handLayer.frame.midX - 256) < 0.0001)
        #expect(abs(secondHandLayer.handLayer.frame.minY - (256 - 22)) < 0.0001)
        #expect(abs(secondHandLayer.handLayer.frame.maxY - (256 + 201)) < 0.0001)

        // In a showing in the iOS style the Clock gets one over its picture, on the face, sweeping; torn down, it stops.
        let interface = Self.makeInterface(style: .ios)
        let clockLayer = try Self.mainItemLayer(of: Self.clock.identifier, in: interface)
        clockLayer.layoutIfNeeded()
        let clockSecondHandLayer = try #require(clockLayer.clockSecondHandLayer)
        #expect(clockSecondHandLayer.animation(forKey: SpringboardClockSecondHandLayer.sweepAnimationKey) != nil)
        #expect(clockSecondHandLayer.superlayer === clockLayer.imageLayer.superlayer)
        #expect(clockSecondHandLayer.frame == SpringboardItemLayer.iconShapeFrame(forIconFrame: clockLayer.iconFrame))
        let messagesLayer = try Self.mainItemLayer(of: Self.messages.identifier, in: interface)
        #expect(messagesLayer.clockSecondHandLayer == nil)
        // The picture beneath keeps showing the hour and minute only, redrawn each minute.
        let preferences = try #require(UserDefaults(suiteName: "SpringboardBadgeLayerTests.\(UUID().uuidString)"))
        preferences.set(true, forKey: "com.apple.clock.docktile.showSecondHand")
        #expect(!SpringboardPreferences.showsClockSecondHand(style: .ios, in: preferences))
        interface.tearDown()
        #expect(clockLayer.clockSecondHandLayer == nil)
        #expect(clockSecondHandLayer.animation(forKey: SpringboardClockSecondHandLayer.sweepAnimationKey) == nil)

        // A Clock icon turned into a folder takes its second hand away.
        let reusedItemLayer = Self.makeItemLayer(.application(Self.clock))
        reusedItemLayer.showClockSecondHand(appearance: .standard, sweepingFrom: date, calendar: calendar)
        #expect(reusedItemLayer.clockSecondHandLayer != nil)
        reusedItemLayer.configure(with: .folder(Self.folder), metrics: Self.metrics, scale: 2)
        #expect(reusedItemLayer.clockSecondHandLayer == nil)
    }

    @Test("the second hand is orange in the default styles, white in the clear and tinted light ones, the tint dimmed in tinted dark")
    func colorsSecondHandForEachIconStyle() throws {
        expect(SpringboardClockSecondHandLayer.color(for: SpringboardBadgeAppearance(iconStyle: 0)), srgb: [1, 0.5843, 0, 1])
        expect(SpringboardClockSecondHandLayer.color(for: SpringboardBadgeAppearance(iconStyle: 1)), srgb: [1, 0.6235, 0.0392, 1])
        for style: UInt8 in [2, 3, 4] {
            expectGrey(SpringboardClockSecondHandLayer.color(for: SpringboardBadgeAppearance(iconStyle: style, tintColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))), [1, 1])
        }
        // The tint times white 0.745.
        let tint = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        expect(SpringboardClockSecondHandLayer.color(for: SpringboardBadgeAppearance(iconStyle: 5, tintColor: tint)), components: [0.149, 0.298, 0.596, 1])
        expectGrey(SpringboardClockSecondHandLayer.color(for: SpringboardBadgeAppearance(iconStyle: 5)), [0.745, 1])

        // Drawn: an orange hand up from the centre of the face, over black. The face is an odd number of points
        // across, so that the one-point hand covers a whole column of pixels.
        let secondHandLayer = SpringboardClockSecondHandLayer(color: SpringboardClockSecondHandLayer.color(for: .standard))
        secondHandLayer.layout(forFaceFrame: CGRect(x: 0, y: 0, width: 201, height: 201))
        let canvasLayer = CALayer()
        canvasLayer.frame = CGRect(x: 0, y: 0, width: 201, height: 201)
        canvasLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        canvasLayer.addSublayer(secondHandLayer)
        let pixels = try RenderedBadgePixels(of: canvasLayer)
        // 50 points to either side of the centre: the hand's 78.9-point reach covers one, its 8.6-point tail not the
        // other. Which row is up depends on how the renderer lays out the texture, so both are looked at.
        let rowsBesideCentre = [pixels.row(at: 50), pixels.row(at: 150)]
        let handRows = rowsBesideCentre.filter { $0[100].red > 240 }
        #expect(handRows.count == 1, "\(rowsBesideCentre.map { $0[100] })")
        if let handPixel = handRows.first?[100] {
            #expect(abs(handPixel.green - 149) <= 6 && handPixel.blue < 10, "\(handPixel)")
        }
        #expect(rowsBesideCentre.allSatisfy { $0[110].red < 5 }, "The hand is wider than SpringBoard's")
    }

    // MARK: - Style

    @Test("the style of the showing picks the badge and the second hand; macOS 15's stays as it was")
    func switchesAppearanceWhenStyleToggles() throws {
        let changes: [BadgeLabelUpdate.Change] = [
            .label("2", bundleIdentifier: "com.apple.mail", source: .application),
            .label("1200", bundleIdentifier: "com.apple.podcasts", source: .notificationCenter),
            .label("3", bundleIdentifier: "com.apple.MobileSMS", source: .application),
        ]

        // macOS 15's: the Dock's badge, a plain folder sum, no second hand.
        let launchpad15Interface = Self.makeInterface(style: .launchpad15)
        defer { launchpad15Interface.tearDown() }
        let launchpad15Source = RecordingBadgeSource()
        launchpad15Interface.startBadges(from: launchpad15Source)
        launchpad15Source.send(changes)
        let launchpad15Messages = try Self.mainItemLayer(of: Self.messages.identifier, in: launchpad15Interface)
        #expect(launchpad15Messages.statusLabelLayer is ReplicaStatusLabelLayer)
        #expect(try Self.mainItemLayer(of: Self.folder.identifier, in: launchpad15Interface).statusLabel == "1202")
        #expect(try Self.mainItemLayer(of: Self.clock.identifier, in: launchpad15Interface).clockSecondHandLayer == nil)

        // The iOS style: SpringBoard's badge, the folder sum grouped as iOS writes it, the sweeping hand.
        let iOSInterface = Self.makeInterface(style: .ios)
        defer { iOSInterface.tearDown() }
        let iOSSource = RecordingBadgeSource()
        iOSInterface.startBadges(from: iOSSource)
        iOSSource.send(changes)
        let iOSMessages = try Self.mainItemLayer(of: Self.messages.identifier, in: iOSInterface)
        #expect(iOSMessages.statusLabelLayer is SpringboardBadgeLayer)
        #expect(try Self.mainItemLayer(of: Self.folder.identifier, in: iOSInterface).statusLabel == 1202.formatted(.number.grouping(.automatic).locale(.autoupdatingCurrent)))
        #expect(try Self.mainItemLayer(of: Self.clock.identifier, in: iOSInterface).clockSecondHandLayer != nil)

        // The same icon told another style swaps one badge for the other.
        let itemLayer = Self.makeItemLayer(.application(Self.messages))
        itemLayer.setStatusLabel("3", style: .launchpad15, appearance: .standard)
        let launchpad15BadgeLayer = try #require(itemLayer.statusLabelLayer as? ReplicaStatusLabelLayer)
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        #expect(itemLayer.statusLabelLayer is SpringboardBadgeLayer)
        #expect(launchpad15BadgeLayer.superlayer == nil)
        itemLayer.setStatusLabel("3", style: .launchpad15, appearance: .standard)
        #expect(itemLayer.statusLabelLayer is ReplicaStatusLabelLayer)
        #expect(itemLayer.jitterLayer.sublayers?.filter { $0 is SpringboardBadgeLayer || $0 is ReplicaStatusLabelLayer }.count == 1)

        // A new icon appearance recolours the iOS badge in place.
        let tint = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        let iOSBadgeLayer = try #require(itemLayer.statusLabelLayer as? SpringboardBadgeLayer)
        itemLayer.setStatusLabel("3", style: .ios, appearance: SpringboardBadgeAppearance(iconStyle: 5, tintColor: tint))
        #expect(itemLayer.statusLabelLayer === iOSBadgeLayer)
        expect(iOSBadgeLayer.backgroundColor, components: [0.3, 0.5, 0.9, 1])
    }

    // MARK: - The iOS badges option

    private static let badgeChanges: [BadgeLabelUpdate.Change] = [
        .label("2", bundleIdentifier: "com.apple.mail", source: .application),
        .label("1200", bundleIdentifier: "com.apple.podcasts", source: .notificationCenter),
        .label("3", bundleIdentifier: "com.apple.MobileSMS", source: .application),
    ]

    /// A showing in `style` that has been sent ``badgeChanges``; the caller tears it down.
    private static func makeBadgedInterface(style: SpringboardStyle) -> SpringboardInterface {
        let interface = makeInterface(style: style)
        let source = RecordingBadgeSource()
        interface.startBadges(from: source)
        source.send(badgeChanges)
        return interface
    }

    @Test("the iOS badges option alone draws SpringBoard's badge, on the main pages and on a lone icon")
    func drawsIOSBadgeWithIOSBadgesAlone() throws {
        let interface = Self.makeBadgedInterface(style: .iOSBadges)
        defer { interface.tearDown() }
        #expect(try Self.mainItemLayer(of: Self.messages.identifier, in: interface).statusLabelLayer is SpringboardBadgeLayer)
        #expect(try Self.mainItemLayer(of: Self.folder.identifier, in: interface).statusLabelLayer is SpringboardBadgeLayer)

        let itemLayer = Self.makeItemLayer(.application(Self.messages))
        itemLayer.setStatusLabel("3", style: .iOSBadges, appearance: .standard)
        #expect(itemLayer.statusLabelLayer is SpringboardBadgeLayer)
        // Turning the other three on or off does not swap it for the host's.
        itemLayer.setStatusLabel("3", style: .ios, appearance: .standard)
        #expect(itemLayer.statusLabelLayer is SpringboardBadgeLayer)
        itemLayer.setStatusLabel("3", style: SpringboardStyle.ios.subtracting(.iOSBadges), appearance: .standard)
        #expect(itemLayer.statusLabelLayer is ReplicaStatusLabelLayer)
    }

    @Test("without the iOS badges option the host's badge shows, even with iOS folders, glass and the opening animation, also in the open 3 × 3 panel")
    func drawsHostBadgeWhenIOSBadgesIsOffEvenWithIOSFolders() throws {
        let style = SpringboardStyle.ios.subtracting(.iOSBadges)
        let interface = Self.makeBadgedInterface(style: style)
        defer { interface.tearDown() }
        #expect(try Self.mainItemLayer(of: Self.messages.identifier, in: interface).statusLabelLayer is ReplicaStatusLabelLayer)
        let folderItemLayer = try Self.mainItemLayer(of: Self.folder.identifier, in: interface)
        #expect(folderItemLayer.statusLabelLayer is ReplicaStatusLabelLayer)

        interface.openFolder(Self.folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let mailInPanel = try #require(panel.pages.itemLayers.first { $0.item?.identifier == Self.mail.identifier })
        #expect(mailInPanel.statusLabel == "2")
        #expect(mailInPanel.statusLabelLayer is ReplicaStatusLabelLayer)

        // And the other way round: the iOS badge in macOS 15's full-width panel.
        let iOSBadgesInterface = Self.makeBadgedInterface(style: .iOSBadges)
        defer { iOSBadgesInterface.tearDown() }
        iOSBadgesInterface.openFolder(Self.folder, from: try Self.mainItemLayer(of: Self.folder.identifier, in: iOSBadgesInterface))
        let launchpad15Panel = try #require(iOSBadgesInterface.folderPanel as? SpringboardFolderPanel)
        let mailInLaunchpad15Panel = try #require(launchpad15Panel.pages.itemLayers.first { $0.item?.identifier == Self.mail.identifier })
        #expect(mailInLaunchpad15Panel.statusLabelLayer is SpringboardBadgeLayer)
    }

    @Test("a folder's badge sum is grouped as iOS writes it only with the iOS badges option, whatever else is on")
    func groupsFolderBadgeDigitsOnlyWithIOSBadges() throws {
        let groupedSum = 1202.formatted(.number.grouping(.automatic).locale(.autoupdatingCurrent))
        for style: SpringboardStyle in [.iOSBadges, [.iOSBadges, .iOSFolders], .ios] {
            let interface = Self.makeBadgedInterface(style: style)
            defer { interface.tearDown() }
            #expect(try Self.mainItemLayer(of: Self.folder.identifier, in: interface).statusLabel == groupedSum, "\(style)")
        }
        for style: SpringboardStyle in [.launchpad15, .iOSFolders, SpringboardStyle.ios.subtracting(.iOSBadges)] {
            let interface = Self.makeBadgedInterface(style: style)
            defer { interface.tearDown() }
            #expect(try Self.mainItemLayer(of: Self.folder.identifier, in: interface).statusLabel == "1202", "\(style)")
        }
    }

    @Test("the Clock's sweeping second hand shows only with the iOS badges option, whatever else is on")
    func sweepsSecondHandOnlyWithIOSBadges() throws {
        for style: SpringboardStyle in [.iOSBadges, [.iOSBadges, .glass], .ios] {
            let interface = Self.makeInterface(style: style)
            defer { interface.tearDown() }
            #expect(try Self.mainItemLayer(of: Self.clock.identifier, in: interface).clockSecondHandLayer != nil, "\(style)")
        }
        for style: SpringboardStyle in [.launchpad15, [.iOSOpeningAnimation, .iOSFolders], SpringboardStyle.ios.subtracting(.iOSBadges)] {
            let interface = Self.makeInterface(style: style)
            defer { interface.tearDown() }
            #expect(try Self.mainItemLayer(of: Self.clock.identifier, in: interface).clockSecondHandLayer == nil, "\(style)")
        }
    }

    // MARK: - Helpers

    /// The timing function's two inner control points, x and y each.
    private static func controlPoints(of timingFunction: CAMediaTimingFunction) -> [Float] {
        var firstPoint: [Float] = [0, 0]
        var secondPoint: [Float] = [0, 0]
        timingFunction.getControlPoint(at: 1, values: &firstPoint)
        timingFunction.getControlPoint(at: 2, values: &secondPoint)
        return firstPoint + secondPoint
    }

    private static func hasMonospacedDigits(_ font: CTFont) -> Bool {
        let settings = CTFontCopyFeatureSettings(font) as? [[String: Any]] ?? []
        return settings.contains { setting in
            (setting[kCTFontFeatureTypeIdentifierKey as String] as? Int) == kNumberSpacingType
                && (setting[kCTFontFeatureSelectorIdentifierKey as String] as? Int) == kMonospacedNumbersSelector
        }
    }

    private func expect(_ color: CGColor?, srgb expectedComponents: [CGFloat], sourceLocation: SourceLocation = #_sourceLocation) {
        guard let color, let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB), let converted = color.converted(to: srgbColorSpace, intent: .defaultIntent, options: nil) else {
            Issue.record("No colour", sourceLocation: sourceLocation)
            return
        }
        expect(converted, components: expectedComponents, sourceLocation: sourceLocation)
    }

    private func expect(_ color: CGColor?, components expectedComponents: [CGFloat], sourceLocation: SourceLocation = #_sourceLocation) {
        let components = color?.components ?? []
        #expect(components.count == expectedComponents.count, "\(components)", sourceLocation: sourceLocation)
        for (component, expectedComponent) in zip(components, expectedComponents) {
            #expect(abs(component - expectedComponent) < 0.002, "\(components) is not \(expectedComponents)", sourceLocation: sourceLocation)
        }
    }

    private func expectGrey(_ color: CGColor?, _ expectedComponents: [CGFloat], sourceLocation: SourceLocation = #_sourceLocation) {
        expect(color, components: expectedComponents, sourceLocation: sourceLocation)
    }
}
