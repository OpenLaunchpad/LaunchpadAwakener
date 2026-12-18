import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// macOS 15's badge: where `-[ECSBItemLayer layout]` (15.5 `0x100020A14`) put the `ECStatusLabelLayer` on an
/// icon, how the 27.2 Dock's `ECStatusLabelLayer` sizes and colours it (`_renderBadgeImage` `0x1000103D4`,
/// `updateBadgeColor` `0x1000A1AE0`, `layoutForFrame:` `0x1000101BC`), and how the springboard keeps its badges
/// up to date. Expected frames are worked out by hand from those functions.
@Suite("macOS 15's badges")
@MainActor
struct StatusLabelLayerTests {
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
    private static let notes = application(12, bundleIdentifier: "com.apple.Notes")
    private static let podcasts = application(13, bundleIdentifier: "com.apple.podcasts")
    private static let calculator = application(14, bundleIdentifier: "com.apple.calculator")

    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 50),
        title: "Other",
        pages: [
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 51), applications: [mail, notes]),
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 52), applications: [podcasts]),
        ]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [
            .application(messages),
            .folder(folder),
            .application(calculator),
        ]),
    ])

    private static func makeInterface() -> SpringboardInterface {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        return SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, applyEdit: { _ in })
    }

    private static func mainItemLayer(of item: LaunchpadItemIdentifier, in interface: SpringboardInterface) throws -> SpringboardItemLayer {
        try #require(interface.mainPages.itemLayers.first { $0.item?.identifier == item })
    }

    // MARK: - Placement

    @Test("the badge sits on the icon's top right corner, as 15 laid out its status layer")
    func placesBadgeAsLaunchpad15Did() throws {
        // A one-character badge is 54 of 128 units square. Its default positioning centres it on the icon's top
        // right corner, then pushes it back inside bounds 1.01 wide and 1.02 high: 0.588125 and 0.598125 of the
        // icon from its bottom left, each part rounded.
        let iconFrame = CGRect(x: 10, y: 20, width: 64, height: 64)
        #expect(ReplicaStatusLabelLayer.badgeFrame(badgeWidth: 54, iconFrame: iconFrame) == CGRect(x: 48, y: 58, width: 27, height: 27))

        // On an item, laid out against the icon's frame in the item, as 15 laid it out against its picture's.
        let itemLayer = SpringboardItemLayer()
        itemLayer.configure(with: .application(Self.messages), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(origin: .zero, size: Self.metrics.cellSize)
        itemLayer.setStatusLabel("3", appearance: .standard)
        itemLayer.layoutIfNeeded()
        let statusLabelLayer = try #require(itemLayer.statusLabelLayer as? ReplicaStatusLabelLayer)
        #expect(statusLabelLayer.frame == ReplicaStatusLabelLayer.badgeFrame(badgeWidth: 54, iconFrame: itemLayer.iconFrame))
        // At most one hundredth of the icon past its right edge, two hundredths past its top.
        #expect(statusLabelLayer.frame.maxX - itemLayer.iconFrame.maxX <= ceil(itemLayer.iconFrame.width * 0.01))
        #expect(statusLabelLayer.frame.maxY - itemLayer.iconFrame.maxY <= ceil(itemLayer.iconFrame.height * 0.02))
        #expect(statusLabelLayer.frame.minX > itemLayer.iconFrame.midX)
    }

    @Test("a badge grows with its text past 54 units and truncates in the middle past 129")
    func growsWithItsText() throws {
        let shortLayer = ReplicaStatusLabelLayer(scaleFactor: 2, appearance: .standard)
        shortLayer.setLabel("3")
        let longLayer = ReplicaStatusLabelLayer(scaleFactor: 2, appearance: .standard)
        longLayer.setLabel("1,250")
        let veryLongLayer = ReplicaStatusLabelLayer(scaleFactor: 2, appearance: .standard)
        veryLongLayer.setLabel("123,456,789,012,345")

        #expect(shortLayer.badgeWidth == 54)
        let textWidth = ReplicaStatusLabelLayer.textWidth(of: "1,250")
        #expect(textWidth > 34)
        #expect(longLayer.badgeWidth == textWidth + 20)
        // Nineteen characters, far wider than 129.28 units, cut in the middle to fit: wider than the short badges,
        // no wider than the widest.
        #expect(veryLongLayer.badgeWidth <= ReplicaStatusLabelLayer.maximumTextWidth + 20)
        #expect(veryLongLayer.badgeWidth > longLayer.badgeWidth + 40)
        // The image is drawn at the badge's size in units, times the scale.
        let image = try #require(longLayer.imageLayer.contents.map { $0 as! CGImage })
        #expect(image.width == Int(Float(2) * Float(UInt64(longLayer.badgeWidth))))
        #expect(image.height == 108)
    }

    // MARK: - Colours

    @Test("the replica takes the Dock's colours in every icon style")
    func replicaMatchesDockColorsForEachIconStyle() throws {
        // Default and dark: the Dock's red, opaque with increased contrast or reduced transparency.
        expect(SpringboardBadgeAppearance(iconStyle: 0).backgroundColor, srgb: [1, 0.2314, 0.1882, 0.92])
        expect(SpringboardBadgeAppearance(iconStyle: 1).backgroundColor, srgb: [1, 0.2314, 0.1882, 0.92])
        expect(SpringboardBadgeAppearance(iconStyle: 0, increasesContrast: true).backgroundColor, srgb: [1, 0.259, 0.212, 1])
        expect(SpringboardBadgeAppearance(iconStyle: 1, reducesTransparency: true, isDark: true).backgroundColor, srgb: [0.843, 0, 0.082, 1])
        expectGrey(SpringboardBadgeAppearance(iconStyle: 0).textColor, 1)
        expectGrey(SpringboardBadgeAppearance(iconStyle: 1).textColor, 1)

        // Clear: white with grey 0.35 text.
        for style: UInt8 in [2, 3] {
            expectGrey(SpringboardBadgeAppearance(iconStyle: style).backgroundColor, 1)
            expectGrey(SpringboardBadgeAppearance(iconStyle: style).textColor, 0.35)
        }

        // Tinted: the tint through the Dock's colour matrices.
        let tint = CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        let tintedLight = SpringboardBadgeAppearance(iconStyle: 4, tintColor: tint)
        // Brightness −0.5, then white at 0.9 over it.
        expect(tintedLight.backgroundColor, components: [0.87, 0.89, 0.93, 1])
        expect(tintedLight.textColor, components: [0, 0, 0.3, 1])
        let tintedDark = SpringboardBadgeAppearance(iconStyle: 5, tintColor: tint)
        expect(tintedDark.backgroundColor, components: [0.3, 0.5, 0.9, 1])
        // Plus-darker 0.55: each channel less 0.55, the alpha more (and so, at most, 1).
        expect(tintedDark.textColor, components: [0, 0, 0.25, 1])

        // Drawn: the red pill with white text over black, as Core Animation composites it.
        let badgeLayer = ReplicaStatusLabelLayer(scaleFactor: 1, appearance: .standard)
        badgeLayer.setLabel("8")
        badgeLayer.layout(forIconFrame: CGRect(x: -76, y: -76, width: 128, height: 128))
        let canvasLayer = CALayer()
        canvasLayer.frame = CGRect(origin: .zero, size: badgeLayer.frame.size)
        canvasLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        badgeLayer.frame.origin = .zero
        canvasLayer.addSublayer(badgeLayer)
        let pixels = try RenderedBadgePixels(of: canvasLayer)
        let middleRow = pixels.row(at: pixels.height / 2)
        // Inside the pill, left of the text: the red at 0.92 over black.
        let backgroundPixel = middleRow[8]
        #expect(abs(backgroundPixel.red - 235) <= 4 && abs(backgroundPixel.green - 54) <= 4 && abs(backgroundPixel.blue - 44) <= 4, "\(backgroundPixel)")
        #expect(middleRow.contains { $0.red > 230 && $0.green > 230 && $0.blue > 230 }, "No white text across the middle")
    }

    @Test("a new icon appearance recolours the replica's badge in place, its pill and its text")
    func recoloursReplicaBadgeWhenAppearanceChanges() throws {
        let itemLayer = SpringboardItemLayer()
        itemLayer.configure(with: .application(Self.messages), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(origin: .zero, size: Self.metrics.cellSize)
        itemLayer.setStatusLabel("3", appearance: .standard)
        let badgeLayer = try #require(itemLayer.statusLabelLayer as? ReplicaStatusLabelLayer)
        let standardTextImage = try #require(badgeLayer.imageLayer.contents.map { $0 as! CGImage })

        let clearAppearance = SpringboardBadgeAppearance(iconStyle: 2)
        itemLayer.setStatusLabel("3", appearance: clearAppearance)

        #expect(itemLayer.statusLabelLayer === badgeLayer)
        #expect(badgeLayer.appearance == clearAppearance)
        expectGrey(try #require(badgeLayer.backgroundLayer.backgroundColor), 1)
        let clearTextImage = try #require(badgeLayer.imageLayer.contents.map { $0 as! CGImage })
        #expect(clearTextImage !== standardTextImage)
        #expect(clearTextImage.width == standardTextImage.width)
    }

    // MARK: - Without the Dock's badge

    @Test("where the host cannot make 15's badge, the icon holds no label, so nothing counts it as showing one")
    func holdsNoLabelWithoutABadgeLayer() throws {
        let itemLayer = SpringboardItemLayer()
        itemLayer.configure(with: .application(Self.messages), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(origin: .zero, size: Self.metrics.cellSize)

        itemLayer.setStatusLabel("3", appearance: .standard, layerFactory: LayerFactoryWithoutStatusLabels())

        #expect(itemLayer.statusLabelLayer == nil)
        #expect(itemLayer.statusLabel == nil)

        // Once a badge can be made, the same label shows.
        itemLayer.setStatusLabel("3", appearance: .standard, layerFactory: ReplicaSpringboardLayerFactory())
        #expect(itemLayer.statusLabelLayer is ReplicaStatusLabelLayer)
        #expect(itemLayer.statusLabel == "3")
    }

    // MARK: - Folders

    @Test("a folder shows the plain sum of its applications' numeric badges, on every page")
    func showsFolderSumOnFolderIcon() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let source = RecordingBadgeSource()
        interface.startBadges(from: source)

        source.send([
            .label("2", bundleIdentifier: "com.apple.mail", source: .application),
            .label("!", bundleIdentifier: "com.apple.Notes", source: .application),
            .label("1200", bundleIdentifier: "com.apple.podcasts", source: .notificationCenter),
        ])

        let folderItemLayer = try Self.mainItemLayer(of: Self.folder.identifier, in: interface)
        #expect(folderItemLayer.statusLabel == "1202")
        #expect(folderItemLayer.statusLabelLayer != nil)
        // The badge goes on the folder's whole icon, past its frosted square.
        folderItemLayer.layoutIfNeeded()
        let statusLabelLayer = try #require(folderItemLayer.statusLabelLayer)
        #expect(statusLabelLayer.frame.maxX > folderItemLayer.folderBackdropFrame.maxX)

        source.send([.label(nil, bundleIdentifier: "com.apple.podcasts", source: .notificationCenter)])
        #expect(folderItemLayer.statusLabel == "2")
        source.send([.label(nil, bundleIdentifier: "com.apple.mail", source: .application)])
        #expect(folderItemLayer.statusLabel == nil)
        #expect(folderItemLayer.statusLabelLayer == nil)
    }

    @Test("an opening or closing folder's pictures fly without their badges, as 15's did")
    func hidesBadgeDuringFolderThumbnailAnimation() async throws {
        // `-[ECSBGroupLayer _showItemElements:]` (15.5 `0x10004D07C`) took the first page's status layers to
        // opacity 0 as the panel opened and closed, and back to 1 over 0.1 s once it had opened.
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let source = RecordingBadgeSource()
        interface.startBadges(from: source)
        source.send([.label("4", bundleIdentifier: "com.apple.mail", source: .notificationCenter)])
        let folderItemLayer = try Self.mainItemLayer(of: Self.folder.identifier, in: interface)

        interface.openFolder(Self.folder, from: folderItemLayer)
        let folderPanel = try #require(interface.folderPanel)
        let mailLayer = try #require(folderPanel.pages.itemLayers.first { $0.item?.identifier == Self.mail.identifier })
        let mailBadge = try #require(mailLayer.statusLabelLayer)
        #expect(mailLayer.statusLabel == NumberFormatter.localizedString(from: 4, number: .decimal))
        #expect(mailBadge.opacity == 0)

        for _ in 0..<200 where interface.isAnimatingFolder {
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!interface.isAnimatingFolder)
        #expect(mailBadge.opacity == 1)

        interface.closeFolder()
        #expect(mailBadge.opacity == 0)
        #expect(mailBadge.animation(forKey: "opacity") == nil)
    }

    // MARK: - Layers

    @Test("the badge shakes with the icon but stays out of the picture's group blending")
    func keepsBadgeOutOfImageGroupBlending() throws {
        let itemLayer = SpringboardItemLayer()
        itemLayer.configure(with: .application(Self.messages), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(origin: .zero, size: Self.metrics.cellSize)
        itemLayer.setStatusLabel("3", appearance: .standard)
        itemLayer.layoutIfNeeded()

        let statusLabelLayer = try #require(itemLayer.statusLabelLayer)
        #expect(statusLabelLayer.superlayer === itemLayer.jitterLayer)
        let jitterSublayers = try #require(itemLayer.jitterLayer.sublayers)
        let imageGroupIndex = try #require(jitterSublayers.firstIndex { $0.sublayers?.contains(itemLayer.imageLayer) ?? false })
        let statusLabelIndex = try #require(jitterSublayers.firstIndex { $0 === statusLabelLayer })
        #expect(statusLabelIndex > imageGroupIndex)
        #expect(statusLabelLayer.compositingFilter == nil)

        // In jiggle mode it is still there, on the jitter layer that shakes.
        itemLayer.isJiggling = true
        #expect(itemLayer.statusLabelLayer === statusLabelLayer)
        #expect(statusLabelLayer.opacity == 1)
    }

    // MARK: - Keeping badges up to date

    @Test("the springboard starts the host's badge source as it shows and stops it as it goes")
    func startsSourceOnShowAndStopsOnTearDown() throws {
        let host = SpringboardHostSystem.detachedHost
        let controller = SpringboardController.shared
        let source = RecordingBadgeSource()
        host.windowFactory = { _ in StandInWindow() }
        host.testBadgeSource = source
        defer {
            controller.hide(reason: "test", animated: false)
            host.windowFactory = nil
            host.testBadgeSource = nil
        }

        controller.show(reason: "test", animated: false)
        #expect(source.startCount == 1)
        #expect(source.isStarted)

        controller.hide(reason: "test", animated: false)
        #expect(!source.isStarted)
        #expect(source.stopCount >= 1)
    }

    @Test("an update reaches the applications it names and the folders holding them, and nothing else")
    func updatesReachTheirItemsAndFolders() throws {
        let interface = Self.makeInterface()
        let source = RecordingBadgeSource()
        interface.startBadges(from: source)
        let messagesLayer = try Self.mainItemLayer(of: Self.messages.identifier, in: interface)
        let calculatorLayer = try Self.mainItemLayer(of: Self.calculator.identifier, in: interface)
        let folderItemLayer = try Self.mainItemLayer(of: Self.folder.identifier, in: interface)

        source.send([.replaceAll(source: .notificationCenter, labels: ["com.apple.mobilesms": "250", "com.apple.notes": "1"])])
        #expect(messagesLayer.statusLabel == NumberFormatter.localizedString(from: 250, number: .decimal))
        #expect(folderItemLayer.statusLabel == "1")
        #expect(calculatorLayer.statusLabel == nil)
        #expect(calculatorLayer.statusLabelLayer == nil)

        // Turned off in System Settings: gone from the application and from the folder's sum.
        source.send([.disabledBundleIdentifiers(["com.apple.notes"])])
        #expect(folderItemLayer.statusLabel == nil)
        #expect(messagesLayer.statusLabel != nil)

        interface.tearDown()
        #expect(!source.isStarted)
    }

    @Test("a springboard torn down after another took the source over leaves it running")
    func leavesSourceToTheSpringboardThatTookItOver() {
        let source = RecordingBadgeSource()
        let firstInterface = Self.makeInterface()
        firstInterface.startBadges(from: source)
        let secondInterface = Self.makeInterface()
        secondInterface.startBadges(from: source)

        firstInterface.tearDown()
        #expect(source.isStarted)
        secondInterface.tearDown()
        #expect(!source.isStarted)
    }

    #if DEBUG
    @Test("the self-check leaves the badge source to a springboard that is already showing")
    func selfCheckLeavesSourceToShowingSpringboard() throws {
        let source = RecordingBadgeSource()
        let showingInterface = Self.makeInterface()
        defer { showingInterface.tearDown() }
        showingInterface.startBadges(from: source)
        let offScreenInterface = Self.makeInterface()

        SpringboardSelfCheck.logBadgesLater(of: offScreenInterface, from: source)
        source.send([.label("7", bundleIdentifier: "com.apple.MobileSMS", source: .application)])

        #expect(source.startCount == 1)
        #expect(try Self.mainItemLayer(of: Self.messages.identifier, in: showingInterface).statusLabel == NumberFormatter.localizedString(from: 7, number: .decimal))
        offScreenInterface.tearDown()
        #expect(source.isStarted)
        #expect(source.stopCount == 0)
    }
    #endif

    // MARK: - Helpers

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

    private func expectGrey(_ color: CGColor?, _ grey: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
        expect(color, components: [grey, 1], sourceLocation: sourceLocation)
    }
}

/// A badge source a test drives by hand.
@MainActor
final class RecordingBadgeSource: SpringboardBadgeSource {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var update: (@MainActor (BadgeLabelUpdate) -> Void)?

    var isStarted: Bool {
        update != nil
    }

    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void) {
        startCount += 1
        self.update = update
    }

    func stop() {
        stopCount += 1
        update = nil
    }

    func send(_ changes: [BadgeLabelUpdate.Change]) {
        update?(BadgeLabelUpdate(changes: changes))
    }
}

/// A window that is never on screen, for the controller to show the springboard in.
@MainActor
private final class StandInWindow: SpringboardWindow {
    let displayBounds = CGRect(x: 0, y: 0, width: 1470, height: 956)
    let backingScaleFactor: CGFloat = 2
    let rootLayer = CALayer()
    private(set) var isOrderedIn = false

    func windowPoint(fromGlobalPoint globalPoint: CGPoint) -> CGPoint { globalPoint }
    func orderIn() { isOrderedIn = true }
    func releaseKeyFocus(returningToPreviousApplication: Bool) {}
    func orderOut() { isOrderedIn = false }
    func setPassesPointerEventsThrough(_ passesThrough: Bool) {}
}

/// A layer tree drawn off screen by Core Animation, one point to a pixel, read back.
struct RenderedBadgePixels {
    struct Pixel: CustomStringConvertible {
        let red: Int
        let green: Int
        let blue: Int

        var description: String {
            "(\(red), \(green), \(blue))"
        }
    }

    let width: Int
    let height: Int
    /// Blue, green, red, alpha for each pixel, row by row from the top.
    private let bytes: [UInt8]

    @MainActor
    init(of layer: CALayer) throws {
        width = Int(layer.bounds.width)
        height = Int(layer.bounds.height)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let commandQueue = try #require(device.makeCommandQueue())
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: commandQueue])
        renderer.layer = layer
        renderer.bounds = layer.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let completionBuffer = try #require(commandQueue.makeCommandBuffer())
        completionBuffer.commit()
        completionBuffer.waitUntilCompleted()
        var readBytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&readBytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        bytes = readBytes
    }

    /// Every pixel in row `y`, left to right.
    func row(at y: Int) -> [Pixel] {
        (0..<width).map { column in
            let offset = (y * width + column) * 4
            return Pixel(red: Int(bytes[offset + 2]), green: Int(bytes[offset + 1]), blue: Int(bytes[offset]))
        }
    }
}

/// The replica layers, except that 15's badge cannot be made, as in a Dock whose `ECStatusLabelLayer` does not match.
private struct LayerFactoryWithoutStatusLabels: SpringboardLayerFactory {
    private let replicaFactory = ReplicaSpringboardLayerFactory()

    func makePageGridLayer(source: SpringboardGridSource, rowCount: Int, columnCount: Int, scaleFactor: Float) -> CALayer? {
        replicaFactory.makePageGridLayer(source: source, rowCount: rowCount, columnCount: columnCount, scaleFactor: scaleFactor)
    }

    func layoutPageGridLayer(_ gridLayer: CALayer) {
        replicaFactory.layoutPageGridLayer(gridLayer)
    }

    func makeThumbnailGridLayer(source: SpringboardThumbnailSource, rowCount: Int, columnCount: Int, spacing: UInt, scaleFactor: Float) -> CALayer? {
        replicaFactory.makeThumbnailGridLayer(source: source, rowCount: rowCount, columnCount: columnCount, spacing: spacing, scaleFactor: scaleFactor)
    }

    func layoutThumbnailGridLayer(_ gridLayer: CALayer) {
        replicaFactory.layoutThumbnailGridLayer(gridLayer)
    }

    func invalidateThumbnailGridLayer(_ gridLayer: CALayer, source: SpringboardThumbnailSource) {
        replicaFactory.invalidateThumbnailGridLayer(gridLayer, source: source)
    }

    func scrollThumbnailGridLayer(_ gridLayer: CALayer, toAvailableSpace: Bool) {
        replicaFactory.scrollThumbnailGridLayer(gridLayer, toAvailableSpace: toAvailableSpace)
    }

    func makeTextLayer(withShadow: Bool) -> CATextLayer {
        replicaFactory.makeTextLayer(withShadow: withShadow)
    }

    func setTextShadow(of textLayer: CATextLayer, color: CGColor, offset: CGSize, blur: CGFloat) {
        replicaFactory.setTextShadow(of: textLayer, color: color, offset: offset, blur: blur)
    }

    func applySelectionMaterial(to layer: CALayer) {
        replicaFactory.applySelectionMaterial(to: layer)
    }

    func makeStatusLabelLayer(scaleFactor: Float, appearance: SpringboardBadgeAppearance) -> CALayer? {
        nil
    }

    func setStatusLabel(_ label: String, of statusLabelLayer: CALayer, in iconFrame: CGRect) {}

    func setAppearance(_ appearance: SpringboardBadgeAppearance, ofStatusLabelLayer statusLabelLayer: CALayer) {}
}
