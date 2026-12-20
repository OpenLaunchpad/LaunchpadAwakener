import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// The iOS style's folder opening and closing, as an iPhone's does: the panel grows out of the folder
/// icon's plate on SpringBoard's folder spring (`SBHFolderOpenSettings` and `SBHFolderCloseSettings`, iOS
/// 27.2 `0x1C4CCB218` and `0x1C4CCB414`: mass 1, stiffness 341.51, damping 36.96), the first page's icons
/// grow out of the plate's thumbnails, and the main pages behind blur by 9 under a 25 % tint without
/// shrinking or fading. The timings come from a 30 fps recording of the iOS 27.2 simulator.
@Suite("iOS folder opening and closing")
@MainActor
struct SpringboardIOSFolderAnimationTests {
    private static let screenSize = CGSize(width: 1470, height: 956)

    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: screenSize,
            dockOrientation: .bottom,
            dockThickness: 79,
            notchHeight: 0,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    private static func application(_ rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Application \(rowIdentifier)",
            bundleIdentifier: "com.example.application\(rowIdentifier)",
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    /// Twelve applications on one stored page: two display pages, nine and three.
    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 500),
        title: "Utilities",
        pages: [
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 501), applications: (502 ..< 514).map { application($0) }),
        ]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(
            identifier: LaunchpadItemIdentifier(rowIdentifier: 1),
            items: [.application(application(100)), .folder(folder)] + (101 ..< 104).map { .application(application($0)) }
        ),
    ])

    private static func makeInterface(
        style: SpringboardStyle = .ios,
        position: SpringboardPosition = .firstPage,
        rootLayer: CALayer = CALayer()
    ) -> SpringboardInterface {
        SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, style: style, backgroundStyle: nil, position: position, applyEdit: { _ in })
    }

    /// A root layer drawn by an off-screen renderer: once committed, its layers keep their explicit
    /// animations until they finish, and their presentation copies move with time.
    private static func makeCommittedRootLayer() throws -> (rootLayer: CALayer, renderer: CARenderer) {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: screenSize)
        let device = try #require(MTLCreateSystemDefaultDevice())
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))
        let renderer = CARenderer(mtlTexture: texture, options: nil)
        renderer.layer = rootLayer
        renderer.bounds = rootLayer.bounds
        return (rootLayer, renderer)
    }

    private static func commit(_ renderer: CARenderer) {
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
    }

    /// An iOS-style springboard with its folder starting to open.
    private static func openFolder(in interface: SpringboardInterface) throws -> (panel: SpringboardIOSFolderPanel, folderItemLayer: SpringboardItemLayer) {
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        return (panel, folderItemLayer)
    }

    /// The folder icon's plate, in the folder layer, which shares the springboard layer's space.
    private static func plateFrame(of folderItemLayer: SpringboardItemLayer, in interface: SpringboardInterface) -> CGRect {
        folderItemLayer.convert(folderItemLayer.folderBackdropFrame, to: interface.springboardLayer)
    }

    private static func springAnimation(of layer: CALayer, key: String) -> CASpringAnimation? {
        layer.animation(forKey: key) as? CASpringAnimation
    }

    private static func basicAnimation(of layer: CALayer, key: String) -> CABasicAnimation? {
        layer.animation(forKey: key) as? CABasicAnimation
    }

    private static func rectValue(_ value: Any?) -> CGRect? {
        (value as? NSValue)?.rectValue
    }

    private static func pointValue(_ value: Any?) -> CGPoint? {
        (value as? NSValue)?.pointValue
    }

    private static func number(_ value: Any?) -> CGFloat? {
        (value as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    private static func isClose(_ first: CGFloat, _ second: CGFloat, tolerance: CGFloat = 1e-6) -> Bool {
        abs(first - second) <= tolerance
    }

    private static func isClose(_ first: CGRect, _ second: CGRect, tolerance: CGFloat = 1e-6) -> Bool {
        isClose(first.minX, second.minX, tolerance: tolerance) && isClose(first.minY, second.minY, tolerance: tolerance)
            && isClose(first.width, second.width, tolerance: tolerance) && isClose(first.height, second.height, tolerance: tolerance)
    }

    private static func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }

    private static func springboardBlurRadius(of springboardLayer: CALayer) -> CGFloat? {
        let blurFilter = (springboardLayer.filters ?? []).lazy
            .compactMap { $0 as? NSObject }
            .first { $0.value(forKey: "name") as? String == SpringboardIOSFolderPanel.springboardBlurFilterName }
        return blurFilter.flatMap { number($0.value(forKey: "inputRadius")) }
    }

    // MARK: - Opening

    @Test("the panel grows out of the folder icon's plate to the panel, each axis on its own, the corners with it")
    func growsPanelFromFolderIconPlateOnEachAxis() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let panelFrame = panel.folderMetrics.panelFrame
        // The plate is square and the panel is not, so each axis scales by its own amount.
        try #require(plateFrame.width == plateFrame.height && panelFrame.width != panelFrame.height)

        #expect(panel.folderLayer.superlayer === interface.containerLayer)
        #expect(panel.folderLayer.frame == Self.metrics.springboardFrame)
        #expect(folderItemLayer.opacity == 0)
        for shapeLayer in [panel.maskLayer] {
            // At rest where it ends.
            #expect(shapeLayer.frame == panelFrame)
            #expect(shapeLayer.cornerRadius == panel.folderMetrics.panelCornerRadius)
            let bounds = try #require(Self.springAnimation(of: shapeLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))
            let position = try #require(Self.springAnimation(of: shapeLayer, key: SpringboardIOSFolderPanel.positionAnimationKey))
            let cornerRadius = try #require(Self.springAnimation(of: shapeLayer, key: SpringboardIOSFolderPanel.cornerRadiusAnimationKey))
            #expect(Self.rectValue(bounds.fromValue)?.size == plateFrame.size)
            #expect(Self.rectValue(bounds.toValue)?.size == panelFrame.size)
            #expect(Self.pointValue(position.fromValue) == Self.center(of: plateFrame))
            #expect(Self.pointValue(position.toValue) == Self.center(of: panelFrame))
            #expect(Self.number(cornerRadius.fromValue) == folderItemLayer.folderCornerRadius)
            #expect(Self.number(cornerRadius.toValue) == panel.folderMetrics.panelCornerRadius)
        }
    }

    @Test("the first page's icons grow out of the plate's thumbnails into their cells, their titles under them")
    func growsFirstPageIconsFromMiniGridCells() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        let thumbnailFrames = SpringboardFolderMetrics.thumbnailFrames(inBackdrop: Self.plateFrame(of: folderItemLayer, in: interface))
        let firstPage = try #require(panel.pages.pageGrids.first)
        #expect(panel.pages.pageGrids.count == 2)
        #expect(firstPage.itemLayers.count == 9)
        #expect(firstPage.columnCount == 3)

        for (itemIndex, itemLayer) in firstPage.itemLayers.enumerated() {
            let startFrame = panel.folderLayer.convert(thumbnailFrames[itemIndex], to: itemLayer.jitterLayer)
            let bounds = try #require(Self.springAnimation(of: itemLayer.imageLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))
            let position = try #require(Self.springAnimation(of: itemLayer.imageLayer, key: SpringboardIOSFolderPanel.positionAnimationKey))
            #expect(Self.isClose(try #require(Self.rectValue(bounds.fromValue)).width, startFrame.width))
            #expect(Self.rectValue(bounds.toValue)?.size == itemLayer.iconFrame.size)
            let startCenter = try #require(Self.pointValue(position.fromValue))
            #expect(Self.isClose(startCenter.x, startFrame.midX) && Self.isClose(startCenter.y, startFrame.midY))
            #expect(Self.pointValue(position.toValue) == Self.center(of: itemLayer.iconFrame))
            #expect(itemLayer.imageLayer.frame == itemLayer.iconFrame)
            #expect(itemLayer.labelLayer.frame == itemLayer.restingLabelFrame)
            #expect(Self.springAnimation(of: itemLayer.labelLayer, key: SpringboardIOSFolderPanel.positionAnimationKey) != nil)
        }
    }

    @Test("everything that moves rides SpringBoard's folder spring: mass 1, stiffness 341.51, damping 36.96, linear, until settled")
    func usesSpringBoardFolderSpring() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, _) = try Self.openFolder(in: interface)
        let firstItemLayer = try #require(panel.pages.pageGrids.first?.itemLayers.first)
        let glassElementLayer = try #require(panel.backgroundLayer.elementLayer)
        let springs = try [
            #require(Self.springAnimation(of: panel.maskLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey)),
            #require(Self.springAnimation(of: glassElementLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius"))),
            #require(Self.springAnimation(of: firstItemLayer.imageLayer, key: SpringboardIOSFolderPanel.positionAnimationKey)),
        ]

        for spring in springs {
            #expect(spring.mass == 1)
            #expect(spring.stiffness == 341.51)
            #expect(spring.damping == 36.96)
            #expect(spring.initialVelocity == 0)
            #expect(spring.timingFunction == CAMediaTimingFunction(name: .linear))
            #expect(spring.duration == spring.settlingDuration)
            // About half a second, as the recording stops changing after 0.53 s.
            #expect(spring.duration > 0.3 && spring.duration < 0.7)
        }
    }

    @Test("the main pages blur by 9 and take a 25 % tint within 0.1 s, neither shrinking nor fading")
    func blursAndTintsSpringboardWithoutScalingIt() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, _) = try Self.openFolder(in: interface)
        let springboardLayer = interface.springboardLayer

        #expect(Self.springboardBlurRadius(of: springboardLayer) == SpringboardIOSFolderPanel.springboardBlurRadius)
        #expect(SpringboardIOSFolderPanel.springboardBlurRadius == 9)
        let blur = try #require(Self.basicAnimation(of: springboardLayer, key: SpringboardIOSFolderPanel.blurAnimationKey))
        #expect(Self.number(blur.fromValue) == 0)
        #expect(Self.number(blur.toValue) == 9)
        #expect(blur.duration == 0.1)
        #expect(blur.timingFunction == CAMediaTimingFunction(name: .easeOut))

        let tintLayer = panel.springboardTintLayer
        #expect(tintLayer.superlayer === springboardLayer)
        #expect(tintLayer.frame == springboardLayer.bounds)
        #expect(tintLayer.backgroundColor == CGColor(gray: 0.157, alpha: 1))
        #expect(tintLayer.opacity == 0.25)
        let tint = try #require(Self.basicAnimation(of: tintLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        #expect(Self.number(tint.fromValue) == 0)
        #expect(Self.number(tint.toValue) == 0.25)
        #expect(tint.duration == 0.1)

        // Unlike 15's, the main pages stay where they are, full size and opaque.
        #expect(springboardLayer.opacity == 1)
        #expect(CATransform3DIsIdentity(springboardLayer.transform))
        #expect(springboardLayer.animation(forKey: "transform") == nil)
        #expect(springboardLayer.animation(forKey: "opacity") == nil)
    }

    @Test("the title, the icons' titles and the page dots fade in after 0.1 s, over 0.25 s")
    func fadesLabelsAfterDelay() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let startTime = CACurrentMediaTime()
        let (panel, _) = try Self.openFolder(in: interface)
        let firstPage = try #require(panel.pages.pageGrids.first)
        let fadingLayers: [CALayer] = [panel.titleLayer, panel.pages.pagerControlLayer] + firstPage.itemLayers.map(\.labelLayer)

        for fadingLayer in fadingLayers {
            #expect(fadingLayer.opacity == 1)
            let fade = try #require(Self.basicAnimation(of: fadingLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
            #expect(Self.number(fade.fromValue) == 0)
            #expect(Self.number(fade.toValue) == 1)
            #expect(fade.duration == 0.25)
            #expect(fade.timingFunction == CAMediaTimingFunction(name: .easeIn))
            #expect(fade.fillMode == .backwards)
            let delay = fade.beginTime - startTime
            #expect(delay >= 0.1 && delay < 0.2)
        }
        // The title sits where it ends: left-aligned above the panel, never over the folder icon.
        #expect(panel.titleLayer.frame.minX == panel.folderMetrics.titleFrame.minX - SpringboardLabelLayer.textInset)
        #expect(panel.titleLayer.animation(forKey: SpringboardIOSFolderPanel.positionAnimationKey) == nil)
        // The page dots centre on the panel, not on the screen.
        #expect(!panel.pages.pagerControlLayer.isHidden)
        #expect(panel.pages.pagerControlLayer.frame == panel.folderMetrics.pageControlFrame)
        let dotLayers = panel.pages.pagerControlLayer.sublayers ?? []
        try #require(dotLayers.count == 2)
        let dotsMidX = (dotLayers[0].frame.minX + dotLayers[1].frame.maxX) / 2
        #expect(abs(dotsMidX - panel.folderMetrics.pageControlFrame.width / 2) <= 4)
    }

    // MARK: - Closing

    @Test("closing shrinks the panel back to the plate and crossfades it into the folder icon by 0.15 s, the labels out in 0.1 s")
    func closesIntoFolderIconWithCrossfade() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        Self.commit(renderer)
        for _ in 0 ..< 100 where interface.isAnimatingFolder {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(interface.isFolderOpen && !interface.isAnimatingFolder)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let startTime = CACurrentMediaTime()

        interface.closeFolder()

        let bounds = try #require(Self.springAnimation(of: panel.maskLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))
        #expect(Self.rectValue(bounds.fromValue)?.size == panel.folderMetrics.panelFrame.size)
        #expect(Self.rectValue(bounds.toValue)?.size == plateFrame.size)
        #expect(bounds.stiffness == 341.51)
        let panelFade = try #require(Self.basicAnimation(of: panel.folderLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        let iconFade = try #require(Self.basicAnimation(of: folderItemLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        for crossfade in [panelFade, iconFade] {
            let end = crossfade.beginTime - startTime + crossfade.duration
            #expect(end > 0.12 && end < 0.2)
        }
        #expect(Self.number(panelFade.toValue) == 0)
        #expect(Self.number(iconFade.toValue) == 1)
        let titleFade = try #require(Self.basicAnimation(of: panel.titleLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        #expect(titleFade.duration <= 0.1)
        #expect(Self.number(titleFade.toValue) == 0)
        let blur = try #require(Self.basicAnimation(of: interface.springboardLayer, key: SpringboardIOSFolderPanel.blurAnimationKey))
        #expect(Self.number(blur.toValue) == 0)
        #expect(blur.duration == 0.15)
        #expect(blur.beginTime == 0 || blur.beginTime - startTime < 0.02)

        Self.commit(renderer)
        for _ in 0 ..< 100 where interface.folderPanel != nil {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(interface.folderPanel == nil)
        // Done once the crossfade is, at 0.15 s: the rest of the spring no longer shows.
        #expect(abs(SpringboardIOSFolderPanel.closingCrossfadeDelay + SpringboardIOSFolderPanel.closingCrossfadeDuration - 0.15) < 1e-9)
        #expect(bounds.duration > 0.3)
        #expect(panel.folderLayer.superlayer == nil)
        #expect(panel.springboardTintLayer.superlayer == nil)
        #expect(Self.springboardBlurRadius(of: interface.springboardLayer) == nil)
        #expect(folderItemLayer.opacity == 1)
    }

    @Test("closing while the panel still opens turns it back from where it shows")
    func reversesOpeningWhenClosedMidway() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        // Time stands still in the tree and is moved on by hand, so the opening is caught 80 ms in however
        // late this test gets to run.
        rootLayer.speed = 0
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        Self.commit(renderer)
        rootLayer.timeOffset += 0.08
        Self.commit(renderer)
        try #require(interface.isAnimatingFolder)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let panelFrame = panel.folderMetrics.panelFrame

        interface.closeFolder()

        let bounds = try #require(Self.springAnimation(of: panel.maskLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))
        let startSize = try #require(Self.rectValue(bounds.fromValue)).size
        // Somewhere between the plate and the panel: neither end.
        #expect(startSize.width > plateFrame.width + 1 && startSize.width < panelFrame.width - 1)
        #expect(startSize.height > plateFrame.height + 1 && startSize.height < panelFrame.height - 1)
        #expect(Self.rectValue(bounds.toValue)?.size == plateFrame.size)
        let blur = try #require(Self.basicAnimation(of: interface.springboardLayer, key: SpringboardIOSFolderPanel.blurAnimationKey))
        let startBlurRadius = try #require(Self.number(blur.fromValue))
        #expect(startBlurRadius > 0 && startBlurRadius < 9)
        #expect(Self.number(blur.toValue) == 0)

        // Time runs again, and everything ends at once.
        rootLayer.speed = 1
        Self.commit(renderer)
        for _ in 0 ..< 100 where interface.folderPanel != nil || interface.isAnimatingFolder {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(interface.folderPanel == nil)
        #expect(!interface.isAnimatingFolder)
        // The opening never finished: its last step would have put the badges back.
        #expect(panel.pages.pageGrids.first?.itemLayers.allSatisfy { !$0.showsStatusLabel } == true)
    }

    // MARK: - Taking the panel away at once

    /// The position that restores ``folder`` open on its first display page.
    private static let folderOpenPosition = SpringboardPosition(
        mainPageIndex: 0,
        openFolder: SpringboardPosition.OpenFolder(identifier: folder.identifier, pageIndex: 0, pageStyle: .ios)
    )

    /// An iOS-style springboard drawn by an off-screen renderer whose time stands still, with its folder
    /// caught 80 ms into opening.
    private static func folderCaughtOpening() throws -> (interface: SpringboardInterface, panel: SpringboardIOSFolderPanel, folderItemLayer: SpringboardItemLayer, renderer: CARenderer) {
        let (rootLayer, renderer) = try makeCommittedRootLayer()
        rootLayer.speed = 0
        let interface = makeInterface(rootLayer: rootLayer)
        commit(renderer)
        let (panel, folderItemLayer) = try openFolder(in: interface)
        commit(renderer)
        rootLayer.timeOffset += 0.08
        commit(renderer)
        return (interface, panel, folderItemLayer, renderer)
    }

    /// Nothing of the panel is left: neither it, nor the blur and tint over the main pages, nor a fade on
    /// the folder icon, which shows again.
    private static func expectPanelGone(
        _ panel: SpringboardIOSFolderPanel,
        from interface: SpringboardInterface,
        folderItemLayer: SpringboardItemLayer?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let springboardLayer = interface.springboardLayer
        #expect(interface.folderPanel == nil, sourceLocation: sourceLocation)
        #expect(!interface.isAnimatingFolder, sourceLocation: sourceLocation)
        #expect(panel.folderLayer.superlayer == nil, sourceLocation: sourceLocation)
        #expect(springboardBlurRadius(of: springboardLayer) == nil, sourceLocation: sourceLocation)
        #expect(springboardLayer.animation(forKey: SpringboardIOSFolderPanel.blurAnimationKey) == nil, sourceLocation: sourceLocation)
        #expect(panel.springboardTintLayer.superlayer == nil, sourceLocation: sourceLocation)
        #expect(springboardLayer.sublayers?.contains { $0 === panel.springboardTintLayer } != true, sourceLocation: sourceLocation)
        if let folderItemLayer {
            #expect(folderItemLayer.opacity == 1, sourceLocation: sourceLocation)
            #expect(folderItemLayer.animation(forKey: SpringboardIOSFolderPanel.fadeAnimationKey) == nil, sourceLocation: sourceLocation)
        }
        // Every icon on the main pages shows.
        #expect(interface.mainPages.itemLayers.allSatisfy { $0.opacity == 1 }, sourceLocation: sourceLocation)
    }

    @Test("a folder closed without animation takes its panel, the blur and the tint away, and shows its icon again")
    func closesAtOnceWithoutLeftovers() throws {
        let interface = Self.makeInterface(position: Self.folderOpenPosition)
        defer { interface.tearDown() }
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        try #require(Self.springboardBlurRadius(of: interface.springboardLayer) == 9)

        interface.closeFolder(animated: false)

        Self.expectPanelGone(panel, from: interface, folderItemLayer: folderItemLayer)
    }

    @Test("a folder closed without animation while it still opens leaves nothing of the opening behind")
    func closesAtOnceWhileOpening() throws {
        let (interface, panel, folderItemLayer, _) = try Self.folderCaughtOpening()
        defer { interface.tearDown() }
        try #require(interface.isAnimatingFolder)

        interface.closeFolder(animated: false)

        Self.expectPanelGone(panel, from: interface, folderItemLayer: folderItemLayer)
    }

    @Test("a folder taken away while it still opens leaves nothing of the opening behind")
    func dismissesWhileOpening() throws {
        let (interface, panel, folderItemLayer, _) = try Self.folderCaughtOpening()
        defer { interface.tearDown() }
        try #require(interface.isAnimatingFolder)

        interface.dismissFolderImmediately()

        Self.expectPanelGone(panel, from: interface, folderItemLayer: folderItemLayer)
    }

    @Test("a folder taken away while it closes leaves no crossfade on its icon")
    func dismissesWhileClosing() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        rootLayer.speed = 0
        let interface = Self.makeInterface(position: Self.folderOpenPosition, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        interface.closeFolder()
        Self.commit(renderer)
        rootLayer.timeOffset += 0.08
        Self.commit(renderer)
        try #require(interface.isAnimatingFolder)
        try #require(folderItemLayer.animation(forKey: SpringboardIOSFolderPanel.fadeAnimationKey) != nil)

        interface.dismissFolderImmediately()

        Self.expectPanelGone(panel, from: interface, folderItemLayer: folderItemLayer)
    }

    @Test("a close cut short by taking the folder away does not finish later over a folder opened since", arguments: [SpringboardStyle.ios, .launchpad15])
    func dismissedCloseLeavesNextFolderAlone(style: SpringboardStyle) async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        rootLayer.speed = 0
        let position = SpringboardPosition(
            mainPageIndex: 0,
            openFolder: SpringboardPosition.OpenFolder(identifier: Self.folder.identifier, pageIndex: 0, pageStyle: style)
        )
        let interface = Self.makeInterface(style: style, position: position, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        interface.closeFolder()
        Self.commit(renderer)
        rootLayer.timeOffset += 0.08
        Self.commit(renderer)
        interface.dismissFolderImmediately()

        // The folder opens anew before the cut-short close would have ended; then time runs again.
        interface.openFolder(Self.folder, from: folderItemLayer)
        rootLayer.speed = 1
        let reopenedPanel = try #require(interface.folderPanel)
        Self.commit(renderer)
        // Long enough for the cut-short close to have ended, and the new opening with it.
        for _ in 0 ..< 60 {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(interface.folderPanel === reopenedPanel)
        #expect(interface.isFolderOpen)
        #expect(reopenedPanel.folderLayer.superlayer === interface.containerLayer)
        #expect(folderItemLayer.opacity == 0)
        if let reopenedIOSPanel = reopenedPanel as? SpringboardIOSFolderPanel {
            #expect(Self.springboardBlurRadius(of: interface.springboardLayer) == 9)
            #expect(reopenedIOSPanel.springboardTintLayer.superlayer === interface.springboardLayer)
        }
    }

    @Test("a stored layout without the open folder takes its panel, the blur and the tint away at once")
    func removesPanelWhenFolderIsGoneFromLayout() throws {
        let interface = Self.makeInterface(position: Self.folderOpenPosition)
        defer { interface.tearDown() }
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        // The folder dissolved: its applications are on the page instead.
        let layoutWithoutFolder = LaunchpadLayout(pages: [
            LaunchpadPage(
                identifier: LaunchpadItemIdentifier(rowIdentifier: 1),
                items: ([100] + Array(502 ..< 514) + Array(101 ..< 104)).map { .application(Self.application(Int64($0))) }
            ),
        ])

        interface.replaceLayout(layoutWithoutFolder)

        Self.expectPanelGone(panel, from: interface, folderItemLayer: nil)
        #expect(interface.folderItemLayer(of: Self.folder) == nil)
    }

    // MARK: - Closing onto the folder icon

    /// An iOS-style springboard drawn by an off-screen renderer whose time stands still, with its folder,
    /// shown open at once, just starting to close; time 0 is the start of the close.
    private static func folderStartingToClose(style: SpringboardStyle = .ios) throws -> (interface: SpringboardInterface, panel: SpringboardIOSFolderPanel, folderItemLayer: SpringboardItemLayer, rootLayer: CALayer, renderer: CARenderer) {
        let (rootLayer, renderer) = try makeCommittedRootLayer()
        rootLayer.speed = 0
        let interface = makeInterface(style: style, position: folderOpenPosition, rootLayer: rootLayer)
        commit(renderer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        interface.closeFolder()
        commit(renderer)
        return (interface, panel, folderItemLayer, rootLayer, renderer)
    }

    /// Moves the tree's standing time to `time` after the start of the close.
    private static func show(_ rootLayer: CALayer, at time: CFTimeInterval, since startTime: CFTimeInterval, renderer: CARenderer) {
        rootLayer.timeOffset = startTime + time
        commit(renderer)
    }

    /// Where `layer` shows on screen, in the root layer, through the presentation tree.
    private static func shownFrame(of layer: CALayer, in rootLayer: CALayer) throws -> CGRect {
        let shownLayer = try #require(layer.presentation(), "\(type(of: layer)) has no presentation")
        let shownRootLayer = try #require(rootLayer.presentation())
        return shownLayer.convert(shownLayer.bounds, to: shownRootLayer)
    }

    /// Where the panel's shape shows on screen: its mask's frame, in the folder layer, in the root layer.
    private static func shownShapeFrame(of panel: SpringboardIOSFolderPanel, in rootLayer: CALayer) throws -> CGRect {
        let shownMaskLayer = try #require(panel.maskLayer.presentation())
        let shownFolderLayer = try #require(panel.folderLayer.presentation())
        return shownFolderLayer.convert(shownMaskLayer.frame, to: try #require(rootLayer.presentation()))
    }

    /// The instants of the close the zoom is sampled at: during the crossfade and after the panel is gone.
    private static let closingInstants: [CFTimeInterval] = [0.03, 0.08, 0.12, 0.25]

    @Test("while closing, the folder icon's plate zooms back from the panel's shape, lying on it at every instant, and ends on its rest frame")
    func zoomsFolderIconPlateAlongClosingPanelShape() throws {
        let (interface, panel, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose()
        defer { interface.tearDown() }
        let startTime = rootLayer.timeOffset
        let plateLayer = try #require(folderItemLayer.backdropLayer)
        let gridLayer = try #require(folderItemLayer.thumbnailGridLayer)
        let restPlateFrame = folderItemLayer.convert(folderItemLayer.folderBackdropFrame, to: rootLayer)
        let restGridFrame = folderItemLayer.convert(folderItemLayer.thumbnailGridFrame, to: rootLayer)

        for instant in Self.closingInstants {
            Self.show(rootLayer, at: instant, since: startTime, renderer: renderer)
            let shapeFrame = try Self.shownShapeFrame(of: panel, in: rootLayer)
            let plateFrame = try Self.shownFrame(of: plateLayer, in: rootLayer)
            #expect(Self.isClose(plateFrame, shapeFrame, tolerance: 1), "At \(instant) s the plate shows at \(plateFrame), the panel's shape at \(shapeFrame)")
            // Well off the rest frame while it zooms: the panel starts several times larger.
            #expect(plateFrame.width > restPlateFrame.width + 2, "At \(instant) s the plate is no larger than at rest")
            // The grid zooms with the plate, keeping its place on it.
            let gridFrame = try Self.shownFrame(of: gridLayer, in: rootLayer)
            let scale = plateFrame.width / restPlateFrame.width
            #expect(Self.isClose(gridFrame.width, restGridFrame.width * scale, tolerance: 1), "At \(instant) s the grid is \(gridFrame.width) wide, not \(restGridFrame.width * scale)")
        }

        Self.show(rootLayer, at: 0.8, since: startTime, renderer: renderer)
        #expect(Self.isClose(try Self.shownFrame(of: plateLayer, in: rootLayer), restPlateFrame, tolerance: 1e-3))
        #expect(CATransform3DIsIdentity(try #require(plateLayer.presentation()).transform))
        #expect(CATransform3DIsIdentity(try #require(gridLayer.presentation()).transform))
    }

    @Test("while closing, each thumbnail whose slot has an icon on the panel's page shows on that icon's picture, the rest of the folder's thumbnails out of sight")
    func zoomsThumbnailsOntoClosingPanelIcons() throws {
        let (interface, panel, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose()
        defer { interface.tearDown() }
        let startTime = rootLayer.timeOffset
        let panelItemLayers = try #require(panel.pages.currentPageGrid?.itemLayers)
        let thumbnailLayers = folderItemLayer.thumbnailLayers
        // Nine icons on the shown page; the folder's last three applications scroll below the grid.
        try #require(panelItemLayers.count == 9 && thumbnailLayers.count == 12)
        let restThumbnailFrames = thumbnailLayers.map { $0.convert($0.bounds, to: rootLayer) }

        for instant in Self.closingInstants {
            Self.show(rootLayer, at: instant, since: startTime, renderer: renderer)
            for (slot, panelItemLayer) in panelItemLayers.enumerated() {
                let pictureFrame = try Self.shownFrame(of: panelItemLayer.imageLayer, in: rootLayer)
                let thumbnailFrame = try Self.shownFrame(of: thumbnailLayers[slot], in: rootLayer)
                #expect(Self.isClose(thumbnailFrame, pictureFrame, tolerance: 1), "At \(instant) s thumbnail \(slot) shows at \(thumbnailFrame), its icon's picture at \(pictureFrame)")
            }
            for slot in panelItemLayers.count ..< thumbnailLayers.count {
                #expect(try #require(thumbnailLayers[slot].presentation()).opacity == 0, "At \(instant) s thumbnail \(slot), below the grid, shows")
            }
        }

        Self.show(rootLayer, at: 0.8, since: startTime, renderer: renderer)
        for (slot, thumbnailLayer) in thumbnailLayers.enumerated() {
            #expect(Self.isClose(try Self.shownFrame(of: thumbnailLayer, in: rootLayer), restThumbnailFrames[slot], tolerance: 1e-3), "Thumbnail \(slot) is not back at rest")
        }
    }

    @Test("while closing, the folder's title stays at home, neither scaled nor moved; only the folder icon's opacity crossfades")
    func keepsFolderTitleInPlaceWhileClosing() throws {
        let (interface, _, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose()
        defer { interface.tearDown() }
        let startTime = rootLayer.timeOffset
        let restTitleFrame = folderItemLayer.labelLayer.convert(folderItemLayer.labelLayer.bounds, to: rootLayer)
        let restItemFrame = folderItemLayer.convert(folderItemLayer.bounds, to: rootLayer)

        #expect(folderItemLayer.labelLayer.animationKeys() == nil)
        #expect(folderItemLayer.animationKeys() == [SpringboardIOSFolderPanel.fadeAnimationKey])
        for instant in Self.closingInstants {
            Self.show(rootLayer, at: instant, since: startTime, renderer: renderer)
            #expect(try Self.shownFrame(of: folderItemLayer.labelLayer, in: rootLayer) == restTitleFrame, "At \(instant) s the title moved")
            #expect(try Self.shownFrame(of: folderItemLayer, in: rootLayer) == restItemFrame, "At \(instant) s the folder icon moved")
        }
    }

    /// No zoom is left on the folder icon: nothing animates its plate, grid or thumbnails, and the grid
    /// clips them again.
    private static func expectNoZoom(on folderItemLayer: SpringboardItemLayer, sourceLocation: SourceLocation = #_sourceLocation) {
        let zoomKeys = [
            SpringboardIOSFolderPanel.zoomAnimationKey,
            SpringboardIOSFolderPanel.zoomPositionAnimationKey,
            SpringboardIOSFolderPanel.zoomBoundsAnimationKey,
            SpringboardIOSFolderPanel.zoomHiddenAnimationKey,
        ]
        let zoomableLayers = [folderItemLayer.backdropLayer, folderItemLayer.plateDarkeningLayer, folderItemLayer.thumbnailGridLayer].compactMap(\.self)
            + folderItemLayer.thumbnailLayers
        for layer in zoomableLayers {
            for key in zoomKeys {
                #expect(layer.animation(forKey: key) == nil, "\(type(of: layer)) still has \(key)", sourceLocation: sourceLocation)
            }
        }
        #expect(folderItemLayer.thumbnailGridLayer?.masksToBounds == true, sourceLocation: sourceLocation)
        // The thumbnails' scroll layer inside the grid clips again too.
        #expect(folderItemLayer.thumbnailLayers.first?.superlayer?.masksToBounds == true, sourceLocation: sourceLocation)
    }

    @Test("the thumbnail grid clips again, and carries no zoom, once the zoom has ended")
    func restoresThumbnailClippingWhenZoomEnds() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(position: Self.folderOpenPosition, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        let gridLayer = try #require(folderItemLayer.thumbnailGridLayer)

        interface.closeFolder()

        // The zoom carries thumbnails past the grid's edge, so the grid does not clip meanwhile.
        #expect(gridLayer.animation(forKey: SpringboardIOSFolderPanel.zoomAnimationKey) != nil)
        #expect(!gridLayer.masksToBounds)
        Self.commit(renderer)
        for _ in 0 ..< 150 where gridLayer.animation(forKey: SpringboardIOSFolderPanel.zoomAnimationKey) != nil || !gridLayer.masksToBounds {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(interface.folderPanel == nil)
        Self.expectNoZoom(on: folderItemLayer)
    }

    @Test("the thumbnails scrolled out of the grid stay out of sight as the zoom ends, before the grid clips again")
    func keepsScrolledOutThumbnailsHiddenAsZoomEnds() throws {
        let (interface, _, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose()
        defer { interface.tearDown() }
        let gridLayer = try #require(folderItemLayer.thumbnailGridLayer)
        let scrolledOutThumbnailLayers = folderItemLayer.thumbnailLayers.filter { thumbnailLayer in
            guard let itemsLayer = thumbnailLayer.superlayer else { return false }
            return !gridLayer.bounds.insetBy(dx: 1, dy: 1).intersects(gridLayer.convert(thumbnailLayer.frame, from: itemsLayer))
        }
        // Twelve applications: three thumbnails wait below the grid's nine.
        try #require(scrolledOutThumbnailLayers.count == 3)
        let zoomDuration = SpringboardIOSFolderPanel.springAnimation(keyPath: "transform").duration

        // The zoom is over on screen; the main thread has not yet heard so and put the clipping back.
        Self.show(rootLayer, at: zoomDuration + 0.05, since: rootLayer.timeOffset, renderer: renderer)

        for thumbnailLayer in scrolledOutThumbnailLayers {
            var clippingLayer = thumbnailLayer.superlayer
            var isClipped = false
            while let currentLayer = clippingLayer, !isClipped {
                isClipped = currentLayer.masksToBounds
                clippingLayer = currentLayer === gridLayer ? nil : currentLayer.superlayer
            }
            let shownOpacity = try #require(thumbnailLayer.presentation()).opacity
            #expect(isClipped || shownOpacity == 0, "a thumbnail below the grid shows unclipped at opacity \(shownOpacity)")
        }
    }

    @Test("a folder taken away at once while it closes leaves no zoom on its icon")
    func leavesNoZoomWhenDismissedWhileClosing() throws {
        let (interface, _, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose()
        defer { interface.tearDown() }
        Self.show(rootLayer, at: 0.08, since: rootLayer.timeOffset, renderer: renderer)
        try #require(interface.isAnimatingFolder)
        try #require(folderItemLayer.backdropLayer?.animation(forKey: SpringboardIOSFolderPanel.zoomAnimationKey) != nil)

        interface.dismissFolderImmediately()

        Self.expectNoZoom(on: folderItemLayer)
    }

    /// How a folder comes back open over its icon: growing out of it, or put up at once for a springboard
    /// reopening with it open.
    enum Reopening: CaseIterable, Sendable {
        case animated
        case atOnce
    }

    @Test("a folder reopened while its icon still zooms back from the last close opens without the old zoom", arguments: Reopening.allCases)
    func leavesNoZoomWhenReopenedMidZoom(reopening: Reopening) throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        rootLayer.speed = 0
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        let springboardLayer = interface.springboardLayer
        let closingPanel = SpringboardIOSFolderPanel(folder: Self.folder, metrics: Self.metrics, scale: 2, reducesMotion: false) { _ in }
        closingPanel.showOpen(over: folderItemLayer, springboardLayer: springboardLayer, containerLayer: interface.containerLayer)
        Self.commit(renderer)
        closingPanel.animateClose(to: folderItemLayer, springboardLayer: springboardLayer) {}
        // Past the close's 0.15 s, the icon still zooming back.
        Self.show(rootLayer, at: 0.2, since: rootLayer.timeOffset, renderer: renderer)
        try #require(folderItemLayer.backdropLayer?.animation(forKey: SpringboardIOSFolderPanel.zoomAnimationKey) != nil)
        try #require(folderItemLayer.thumbnailGridLayer?.masksToBounds == false)
        let reopenedPanel = SpringboardIOSFolderPanel(folder: Self.folder, metrics: Self.metrics, scale: 2, reducesMotion: false) { _ in }

        switch reopening {
        case .animated:
            reopenedPanel.animateOpen(from: folderItemLayer, springboardLayer: springboardLayer, containerLayer: interface.containerLayer) { _ in }
        case .atOnce:
            reopenedPanel.showOpen(over: folderItemLayer, springboardLayer: springboardLayer, containerLayer: interface.containerLayer)
        }

        Self.expectNoZoom(on: folderItemLayer)
        reopenedPanel.removeAtOnce(springboardLayer: springboardLayer)
        closingPanel.removeAtOnce(springboardLayer: springboardLayer)
    }

    @Test("with Reduce Motion on, a folder closes onto its icon without any zoom")
    func closesWithoutZoomWhenReduceMotionIsOn() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        let panel = SpringboardIOSFolderPanel(folder: Self.folder, metrics: Self.metrics, scale: 2, reducesMotion: true) { _ in }
        panel.showOpen(over: folderItemLayer, springboardLayer: interface.springboardLayer, containerLayer: interface.containerLayer)
        Self.commit(renderer)

        panel.animateClose(to: folderItemLayer, springboardLayer: interface.springboardLayer) {}

        Self.expectNoZoom(on: folderItemLayer)
        #expect(folderItemLayer.animation(forKey: SpringboardIOSFolderPanel.fadeAnimationKey) != nil)
        panel.removeAtOnce(springboardLayer: interface.springboardLayer)
    }

    // MARK: - Building folder icons

    /// A page of folders only.
    private static let pageOfFolders = (0 ..< 4).map { folderIndex in
        let rowIdentifier = Int64(600 + 20 * folderIndex)
        return LaunchpadItem.folder(LaunchpadFolder(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Folder \(folderIndex)",
            pages: [
                LaunchpadFolderPage(
                    identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier + 1),
                    applications: (rowIdentifier + 2 ..< rowIdentifier + 6).map { application($0) }
                ),
            ]
        ))
    }

    @Test("a folder icon is built once, in the showing's style: its plate and thumbnail grid are already that style's when it is filled", arguments: [SpringboardStyle.ios, .launchpad15])
    func buildsFolderIconOnceInStyle(style: SpringboardStyle) throws {
        let interface = Self.makeInterface(style: style)
        defer { interface.tearDown() }
        var thumbnailGridsByFolder: [LaunchpadItemIdentifier: [ObjectIdentifier]] = [:]
        var platesAtFill: [CALayer] = []

        interface.mainPages.showPages([Self.pageOfFolders], rowCount: Self.metrics.input.rowCount, pageIndex: 0) { [unowned interface] itemLayer in
            guard let identifier = itemLayer.item?.identifier else { return }
            // As the grid fills it, before its icons are put.
            if let plateLayer = itemLayer.backdropLayer {
                platesAtFill.append(plateLayer)
            }
            let gridAtFill = itemLayer.thumbnailGridLayer.map(ObjectIdentifier.init)
            interface.putIcons(in: itemLayer)
            let gridAfterPutting = itemLayer.thumbnailGridLayer.map(ObjectIdentifier.init)
            thumbnailGridsByFolder[identifier, default: []] += Set([gridAtFill, gridAfterPutting].compactMap(\.self))
        }

        #expect(thumbnailGridsByFolder.count == Self.pageOfFolders.count)
        // One thumbnail grid per folder, never thrown away and made again in the other style.
        #expect(thumbnailGridsByFolder.values.allSatisfy { $0.count == 1 })
        #expect(platesAtFill.count == Self.pageOfFolders.count)
        if style == .ios {
            #expect(platesAtFill.allSatisfy { $0 is SpringboardGlassLayer })
        } else {
            #expect(platesAtFill.allSatisfy { !($0 is SpringboardGlassLayer) && $0.backgroundColor == SpringboardItemLayer.folderBackdropColor })
        }
        // The plates the page shows are the ones made as it was filled.
        let shownPlates = interface.mainPages.itemLayers.compactMap(\.backdropLayer)
        #expect(shownPlates.count == platesAtFill.count)
        #expect(zip(shownPlates, platesAtFill).allSatisfy { $0 === $1 })
    }

    // MARK: - Glass

    /// A glass that cannot be built here: one of its classes is missing.
    private static var glassWithoutClass: SpringboardGlassLayer.Components {
        var components = SpringboardGlassLayer.Components.system
        components.requiredClassNames.append("CANoSuchSignedDistanceFieldLayer")
        return components
    }

    @Test("the panel's glass rides the panel's spring: its backdrop, its shape and the size's filter inputs, out and back")
    func animatesGlassShapeWithPanelSpring() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let panelFrame = panel.folderMetrics.panelFrame
        let glassLayer = panel.backgroundLayer
        try #require(glassLayer.isGlass)
        let elementLayer = try #require(glassLayer.elementLayer)
        let signedDistanceFieldLayer = try #require(glassLayer.signedDistanceFieldLayer)
        // The key window's highlight above the backdrop rides the same spring.
        let highlightLayer = try #require(glassLayer.highlightLayer)
        let highlightElementLayer = try #require(glassLayer.highlightElementLayer)

        // A backdrop group of its own: not the main pages' glass, which shows what lies beneath the pages.
        #expect((glassLayer.backdropLayer as? CABackdropLayer)?.groupName == SpringboardIOSFolderPanel.glassGroupName)
        #expect(SpringboardIOSFolderPanel.glassGroupName != SpringboardGlassLayer.springboardGroupName)
        #expect(glassLayer.frame == panel.folderLayer.bounds)
        // At rest where it ends: the panel's shape.
        #expect(glassLayer.shapeFrame == panelFrame)
        #expect(glassLayer.shapeCornerRadius == panel.folderMetrics.panelCornerRadius)
        let maskBounds = try #require(Self.springAnimation(of: panel.maskLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))
        for layer in [glassLayer.backdropLayer, signedDistanceFieldLayer, elementLayer, highlightLayer, highlightElementLayer] {
            for keyPath in ["position", "bounds"] {
                let spring = try #require(Self.springAnimation(of: layer, key: SpringboardGlassLayer.shapeAnimationKey(for: keyPath)), "No spring of \(keyPath) on \(type(of: layer))")
                #expect(spring.mass == maskBounds.mass && spring.stiffness == maskBounds.stiffness && spring.damping == maskBounds.damping)
                #expect(spring.duration == maskBounds.duration)
                #expect(spring.timingFunction == CAMediaTimingFunction(name: .linear))
            }
        }
        let elementBounds = try #require(Self.springAnimation(of: elementLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        #expect(Self.rectValue(elementBounds.fromValue)?.size == plateFrame.size)
        #expect(Self.rectValue(elementBounds.toValue)?.size == panelFrame.size)
        let elementCorners = try #require(Self.springAnimation(of: elementLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius")))
        #expect(Self.number(elementCorners.fromValue) == folderItemLayer.folderCornerRadius)
        #expect(Self.number(elementCorners.toValue) == panel.folderMetrics.panelCornerRadius)
        let highlightCorners = try #require(Self.springAnimation(of: highlightElementLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius")))
        #expect(Self.number(highlightCorners.fromValue) == folderItemLayer.folderCornerRadius)
        #expect(Self.number(highlightCorners.toValue) == panel.folderMetrics.panelCornerRadius)
        let operatingSystemMajorVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let plateParameters = try #require(SpringboardGlassParameters.regular(appearance: glassLayer.appearance, shapeSize: plateFrame.size, operatingSystemMajorVersion: operatingSystemMajorVersion))
        let panelParameters = try #require(SpringboardGlassParameters.regular(appearance: glassLayer.appearance, shapeSize: panelFrame.size, operatingSystemMajorVersion: operatingSystemMajorVersion))
        // The backdrop starts on the plate, reaching past it by the plate's margin, not on the panel, so the
        // glass is not clipped as it grows.
        let backdropBounds = try #require(Self.springAnimation(of: glassLayer.backdropLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        let startBackdropSize = try #require(Self.rectValue(backdropBounds.fromValue)).size
        let plateMargin = CGFloat(plateParameters.backdropMarginWidth)
        #expect(Self.isClose(startBackdropSize.width, plateFrame.width + 2 * plateMargin, tolerance: 1e-3) && Self.isClose(startBackdropSize.height, plateFrame.height + 2 * plateMargin, tolerance: 1e-3))
        // The refraction follows the size: from the plate's short side to the panel's.
        let refractionKeyPath = "filters.glassBackground.inputInnerRefractionAmount"
        let refraction = try #require(Self.springAnimation(of: glassLayer.backdropLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: refractionKeyPath)))
        guard case let .number(plateRefraction) = plateParameters.filterInputs["inputInnerRefractionAmount"],
              case let .number(panelRefraction) = panelParameters.filterInputs["inputInnerRefractionAmount"] else {
            Issue.record("No inner refraction in the parameters")
            return
        }
        #expect(Self.number(refraction.fromValue) == CGFloat(plateRefraction))
        #expect(Self.number(refraction.toValue) == CGFloat(panelRefraction))

        // Open, then closed: the glass springs back to the plate from the panel.
        Self.commit(renderer)
        for _ in 0 ..< 100 where interface.isAnimatingFolder {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        interface.closeFolder()
        let closingBounds = try #require(Self.springAnimation(of: elementLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        #expect(Self.rectValue(closingBounds.fromValue)?.size == panelFrame.size)
        #expect(Self.rectValue(closingBounds.toValue)?.size == plateFrame.size)
        #expect(glassLayer.shapeFrame == plateFrame)
    }

    @Test("a closed folder's plate is a glass of its own in the iOS style, under 15's thumbnails, where the panel closes onto")
    func drawsFolderIconPlateAsGlass() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()

        let plateLayer = try #require(folderItemLayer.backdropLayer as? SpringboardGlassLayer)
        #expect(plateLayer.isGlass)
        #expect((plateLayer.backdropLayer as? CABackdropLayer)?.groupName == SpringboardGlassLayer.springboardGroupName)
        #expect(plateLayer.superlayer === folderItemLayer.jitterLayer)
        #expect(plateLayer.frame == folderItemLayer.folderBackdropFrame)
        #expect(plateLayer.shapeFrame == plateLayer.bounds)
        #expect(plateLayer.shapeCornerRadius == folderItemLayer.folderCornerRadius)
        // One glass per folder; the applications on the page have none.
        let glassLayers = (folderItemLayer.jitterLayer.sublayers ?? []).filter { $0 is SpringboardGlassLayer }
        #expect(glassLayers.count == 1)
        let applicationLayers = (interface.mainPages.pageGrids.first?.itemLayers ?? []).filter { !$0.isFolder }
        #expect(!applicationLayers.isEmpty)
        #expect(applicationLayers.allSatisfy { $0.backdropLayer == nil })

        // The thumbnails sit exactly where the closing panel's icons shrink to.
        let thumbnailFrames = SpringboardFolderMetrics.thumbnailFrames(inBackdrop: folderItemLayer.folderBackdropFrame)
        #expect(folderItemLayer.thumbnailLayers.count == 12)
        for slot in 0 ..< 9 {
            let thumbnailFrame = try #require(folderItemLayer.thumbnailFrame(atSlot: slot))
            #expect(Self.isClose(thumbnailFrame, thumbnailFrames[slot], tolerance: 1e-3), "Slot \(slot): \(thumbnailFrame) is not \(thumbnailFrames[slot])")
        }

        // macOS 15's style keeps its frosted square and its grid.
        let launchpad15Interface = Self.makeInterface(style: .launchpad15)
        defer { launchpad15Interface.tearDown() }
        let launchpad15FolderLayer = try #require(launchpad15Interface.folderItemLayer(of: Self.folder))
        launchpad15FolderLayer.layoutIfNeeded()
        let launchpad15Plate = try #require(launchpad15FolderLayer.backdropLayer)
        #expect(!(launchpad15Plate is SpringboardGlassLayer))
        #expect(launchpad15Plate.backgroundColor == SpringboardItemLayer.folderBackdropColor)
        #expect(launchpad15Plate.cornerRadius == launchpad15FolderLayer.folderCornerRadius)
        #expect(launchpad15FolderLayer.thumbnailGridLayer?.frame == launchpad15FolderLayer.thumbnailGridFrame)

        // Only the plate differs: the glass carries 15's thumbnails, as large and where 15 put them.
        #expect(folderItemLayer.iconFrame == launchpad15FolderLayer.iconFrame)
        for slot in 0 ..< 9 {
            let thumbnailFrame = try #require(folderItemLayer.thumbnailFrame(atSlot: slot))
            let launchpad15ThumbnailFrame = try #require(launchpad15FolderLayer.thumbnailFrame(atSlot: slot))
            #expect(Self.isClose(thumbnailFrame, launchpad15ThumbnailFrame, tolerance: 1e-3), "Slot \(slot): \(thumbnailFrame) is not 15's \(launchpad15ThumbnailFrame)")
        }
    }

    @Test("without the glass, the panel and the plate fall back to 15's blur with the same corners, and the panel springs as before")
    func fallsBackToBlurWhenGlassUnavailable() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let blurFilterTypes = [
            QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            QuartzCorePrivate.stringConstant(named: "kCAFilterColorSaturate"),
        ].compactMap(\.self)
        let panel = SpringboardIOSFolderPanel(folder: Self.folder, metrics: Self.metrics, scale: 2, reducesMotion: false, glassComponents: Self.glassWithoutClass) { _ in }

        panel.animateOpen(from: folderItemLayer, springboardLayer: interface.springboardLayer, containerLayer: interface.containerLayer) { _ in }

        let fallbackLayer = panel.backgroundLayer.backdropLayer
        #expect(!panel.backgroundLayer.isGlass)
        #expect((fallbackLayer.filters as? [NSObject])?.compactMap { $0.value(forKey: "type") as? String } == blurFilterTypes)
        #expect(fallbackLayer.masksToBounds)
        #expect(fallbackLayer.frame == panel.folderMetrics.panelFrame)
        #expect(fallbackLayer.cornerRadius == panel.folderMetrics.panelCornerRadius)
        let bounds = try #require(Self.springAnimation(of: fallbackLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        #expect(Self.rectValue(bounds.fromValue)?.size == plateFrame.size)
        #expect(bounds.stiffness == SpringboardIOSFolderPanel.springStiffness)
        let corners = try #require(Self.springAnimation(of: fallbackLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius")))
        #expect(Self.number(corners.fromValue) == folderItemLayer.folderCornerRadius)
        #expect(Self.number(corners.toValue) == panel.folderMetrics.panelCornerRadius)
        panel.removeAtOnce(springboardLayer: interface.springboardLayer)

        // The plate, likewise.
        let itemLayer = SpringboardItemLayer()
        itemLayer.glassComponents = Self.glassWithoutClass
        itemLayer.folderStyle = .ios
        itemLayer.configure(with: .folder(Self.folder), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(x: 0, y: 0, width: 140, height: 140)
        itemLayer.layoutIfNeeded()
        let plateLayer = try #require(itemLayer.backdropLayer as? SpringboardGlassLayer)
        #expect(!plateLayer.isGlass)
        #expect(plateLayer.frame == itemLayer.folderBackdropFrame)
        #expect(plateLayer.backdropLayer.frame == plateLayer.bounds)
        #expect(plateLayer.backdropLayer.cornerRadius == itemLayer.folderCornerRadius)
        #expect(plateLayer.backdropLayer.masksToBounds)
        #expect((plateLayer.backdropLayer.filters as? [NSObject])?.compactMap { $0.value(forKey: "type") as? String } == blurFilterTypes)
    }

    @Test("the plate is a plain layer of the icon: it shakes, is carried, grows over a drop and darkens, staying glass")
    func keepsPlateGlassUnderJiggleAndDrag() throws {
        let plain = try GlassCanvas().renderPlain()
        let canvas = try GlassCanvas()
        let itemLayer = SpringboardItemLayer()
        itemLayer.folderStyle = .ios
        itemLayer.configure(with: .folder(Self.folder), metrics: Self.metrics, scale: 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        itemLayer.frame = CGRect(x: 120, y: 60, width: 140, height: 160)
        canvas.rootLayer.addSublayer(itemLayer)
        CATransaction.commit()
        itemLayer.layoutIfNeeded()
        let plateLayer = try #require(itemLayer.backdropLayer as? SpringboardGlassLayer)
        try #require(plateLayer.isGlass)
        let plateInCanvas = itemLayer.convert(itemLayer.folderBackdropFrame, to: canvas.rootLayer)
        // Left of the thumbnails, where only the glass is.
        let glassOnly = CGRect(x: plateInCanvas.minX + 2, y: plateInCanvas.minY + 4, width: 5, height: plateInCanvas.height - 8)
        let atRest = try canvas.render()
        #expect(atRest.meanDifference(from: plain, in: glassOnly) > 10)

        // Jiggling: the jitter layer shakes, the plate in it.
        itemLayer.isJiggling = true
        #expect(itemLayer.jitterLayer.animation(forKey: SpringboardJiggle.rotationAnimationKey) != nil)
        #expect(plateLayer.superlayer === itemLayer.jitterLayer)

        // Picked up and carried to another layer, 1.1 times larger.
        let dragLayer = CALayer()
        dragLayer.frame = canvas.rootLayer.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.rootLayer.addSublayer(dragLayer)
        itemLayer.removeFromSuperlayer()
        dragLayer.addSublayer(itemLayer)
        itemLayer.isHeldStill = true
        itemLayer.isMagnified = true
        CATransaction.commit()
        #expect(itemLayer.backdropLayer === plateLayer)
        let carried = try canvas.render()
        #expect(carried.meanDifference(from: plain, in: glassOnly.insetBy(dx: 0, dy: 10)) > 10)

        // Something held over it: the plate grows to 1.1 of the icon, staying the same glass and shape.
        itemLayer.isDropTarget = true
        #expect(itemLayer.backdropLayer === plateLayer)
        let hoverScale = plateLayer.transform.m11
        #expect(Self.isClose(hoverScale, 1.1 * itemLayer.iconFrame.width / itemLayer.folderBackdropFrame.width))
        #expect(plateLayer.shapeFrame == plateLayer.bounds)
        itemLayer.isDropTarget = false

        // Pressed: darkened from above by a blend, never by a filter that would draw the glass off screen.
        itemLayer.isDarkened = true
        #expect(plateLayer.filters == nil)
        let darkeningLayer = try #require(itemLayer.plateDarkeningLayer)
        #expect(darkeningLayer.compositingFilter as? String == QuartzCorePrivate.stringConstant(named: "kCAFilterMultiplyBlendMode"))
        #expect(darkeningLayer.superlayer === itemLayer.jitterLayer)
        #expect(darkeningLayer.frame == plateLayer.frame)
        #expect(darkeningLayer.cornerRadius == itemLayer.folderCornerRadius)
        itemLayer.isDarkened = false
        #expect(itemLayer.plateDarkeningLayer == nil)
    }

    // MARK: - Restoring, Reduce Motion, and 15's style

    @Test("a springboard reopening with the folder open shows it open at once, the pages behind blurred and tinted")
    func showsOpenWithoutAnimationOnRestore() throws {
        let interface = Self.makeInterface(
            position: SpringboardPosition(mainPageIndex: 0, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folder.identifier, pageIndex: 1, pageStyle: .ios))
        )
        defer { interface.tearDown() }
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))

        #expect(panel.folderLayer.superlayer === interface.containerLayer)
        #expect(panel.pages.currentPageIndex == 1)
        #expect(panel.maskLayer.frame == panel.folderMetrics.panelFrame)
        #expect(panel.maskLayer.animationKeys() == nil)
        #expect(panel.backgroundLayer.backdropLayer.animationKeys() == nil)
        #expect(panel.backgroundLayer.elementLayer?.animationKeys() == nil)
        #expect(panel.backgroundLayer.shapeFrame == panel.folderMetrics.panelFrame)
        #expect(panel.titleLayer.opacity == 1)
        #expect(folderItemLayer.opacity == 0)
        #expect(Self.springboardBlurRadius(of: interface.springboardLayer) == 9)
        #expect(interface.springboardLayer.animation(forKey: SpringboardIOSFolderPanel.blurAnimationKey) == nil)
        #expect(panel.springboardTintLayer.opacity == 0.25)
        #expect(interface.springboardLayer.opacity == 1)
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
    }

    /// Two stored pages, of twenty and five: display pages of applications 0–8, 9–17 and 18–24, so the
    /// second stored page starts on the third display page.
    private static let twoPageFolder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 700),
        title: "Two pages",
        pages: [
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 701), applications: (710 ..< 730).map { application($0) }),
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 702), applications: (730 ..< 735).map { application($0) }),
        ]
    )

    private static func makeTwoPageFolderInterface(style: SpringboardStyle, position: SpringboardPosition = .firstPage) -> SpringboardInterface {
        let layout = LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(application(100)), .folder(twoPageFolder)]),
        ])
        return SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: CALayer(), style: style, backgroundStyle: nil, position: position, applyEdit: { _ in })
    }

    /// The position of a springboard in `style` left with ``twoPageFolder`` open on its page `pageIndex`.
    private static func positionLeft(in style: SpringboardStyle, onFolderPage pageIndex: Int) throws -> SpringboardPosition {
        let interface = makeTwoPageFolderInterface(style: style)
        defer { interface.tearDown() }
        let folderItemLayer = try #require(interface.folderItemLayer(of: twoPageFolder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(twoPageFolder, from: folderItemLayer)
        let pages = try #require(interface.folderPanel?.pages)
        pages.turn(toPageAt: pageIndex)
        try #require(pages.currentPageIndex == pageIndex)
        return interface.position
    }

    @Test("a folder left open on a display page reopens in macOS 15's style on the stored page holding that page's first application")
    func restoresIOSDisplayPageInLaunchpad15Style() throws {
        // Display page 2 starts with application 18, on the first stored page.
        let position = try Self.positionLeft(in: .ios, onFolderPage: 2)

        let interface = Self.makeTwoPageFolderInterface(style: .launchpad15, position: position)
        defer { interface.tearDown() }

        let panel = try #require(interface.folderPanel as? SpringboardFolderPanel)
        #expect(panel.pages.currentPageIndex == 0)
    }

    @Test("a folder left open on a stored page reopens in the iOS style on the display page holding that page's first application")
    func restoresLaunchpad15StoredPageInIOSStyle() throws {
        // The second stored page starts with application 20, on display page 2.
        let position = try Self.positionLeft(in: .launchpad15, onFolderPage: 1)

        let interface = Self.makeTwoPageFolderInterface(style: .ios, position: position)
        defer { interface.tearDown() }

        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        #expect(panel.pages.currentPageIndex == 2)
    }

    @Test("a folder left open in the same style reopens on the same page", arguments: [(SpringboardStyle.ios, 2), (.launchpad15, 1)])
    func restoresFolderPageInSameStyle(style: SpringboardStyle, pageIndex: Int) throws {
        let position = try Self.positionLeft(in: style, onFolderPage: pageIndex)

        let interface = Self.makeTwoPageFolderInterface(style: style, position: position)
        defer { interface.tearDown() }

        #expect(interface.folderPanel?.pages.currentPageIndex == pageIndex)
    }

    @Test("with Reduce Motion on, the panel and the blur behind it only fade, in and out")
    func onlyFadesWhenReduceMotionIsOn() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        let panel = SpringboardIOSFolderPanel(folder: Self.folder, metrics: Self.metrics, scale: 2, reducesMotion: true) { _ in }

        panel.animateOpen(from: folderItemLayer, springboardLayer: interface.springboardLayer, containerLayer: interface.containerLayer) { _ in }

        #expect(panel.maskLayer.frame == panel.folderMetrics.panelFrame)
        #expect(panel.maskLayer.animation(forKey: SpringboardIOSFolderPanel.boundsAnimationKey) == nil)
        let firstItemLayer = try #require(panel.pages.pageGrids.first?.itemLayers.first)
        #expect(firstItemLayer.imageLayer.animation(forKey: SpringboardIOSFolderPanel.positionAnimationKey) == nil)
        let fadeIn = try #require(Self.basicAnimation(of: panel.folderLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        #expect(Self.number(fadeIn.fromValue) == 0)
        #expect(Self.number(fadeIn.toValue) == 1)
        #expect(panel.folderLayer.opacity == 1)
        #expect(interface.springboardLayer.animation(forKey: SpringboardIOSFolderPanel.blurAnimationKey) != nil)

        panel.animateClose(to: folderItemLayer, springboardLayer: interface.springboardLayer) {}

        #expect(panel.maskLayer.animation(forKey: SpringboardIOSFolderPanel.boundsAnimationKey) == nil)
        #expect(panel.maskLayer.frame == panel.folderMetrics.panelFrame)
        let fadeOut = try #require(Self.basicAnimation(of: panel.folderLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey))
        #expect(Self.number(fadeOut.toValue) == 0)
        #expect(Self.number(try #require(Self.basicAnimation(of: interface.springboardLayer, key: SpringboardIOSFolderPanel.blurAnimationKey)).toValue) == 0)
    }

    @Test("macOS 15's style keeps its full-width panel, fading and shrinking the main pages without a blur")
    func keepsLaunchpad15PanelInDefaultStyle() throws {
        let interface = Self.makeInterface(style: .launchpad15)
        defer { interface.tearDown() }
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        interface.openFolder(Self.folder, from: folderItemLayer)

        let panel = try #require(interface.folderPanel as? SpringboardFolderPanel)
        #expect(panel.folderMetrics.panelFrame.width > Self.metrics.springboardFrame.width / 2)
        #expect(interface.springboardLayer.opacity == 0)
        #expect(Self.springboardBlurRadius(of: interface.springboardLayer) == nil)
        #expect(interface.springboardLayer.animation(forKey: SpringboardIOSFolderPanel.blurAnimationKey) == nil)
    }

    // MARK: - The iOS folders option on its own

    /// 15's blur with the same corners: what an iOS panel's background and an iOS plate fall back to.
    private static var blurFilterTypes: [String] {
        [
            QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            QuartzCorePrivate.stringConstant(named: "kCAFilterColorSaturate"),
        ].compactMap(\.self)
    }

    private static func filterTypes(of layer: CALayer) -> [String]? {
        (layer.filters as? [NSObject])?.compactMap { $0.value(forKey: "type") as? String }
    }

    @Test("the iOS folders option alone builds the iOS panel, opened and reopened; every other option without it keeps 15's panel")
    func buildsIOSPanelWithIOSFoldersAlone() throws {
        let interface = Self.makeInterface(style: [.iOSFolders])
        defer { interface.tearDown() }
        let (panel, _) = try Self.openFolder(in: interface)
        #expect(!panel.hidesMainPages)
        #expect(panel.springboardTintLayer.superlayer === interface.springboardLayer)
        #expect(interface.springboardLayer.opacity == 1)

        let restoredInterface = Self.makeInterface(style: [.iOSFolders], position: Self.folderOpenPosition)
        defer { restoredInterface.tearDown() }
        #expect(restoredInterface.folderPanel is SpringboardIOSFolderPanel)

        let withoutIOSFolders = Self.makeInterface(style: SpringboardStyle.ios.subtracting(.iOSFolders))
        defer { withoutIOSFolders.tearDown() }
        let folderItemLayer = try #require(withoutIOSFolders.folderItemLayer(of: Self.folder))
        withoutIOSFolders.openFolder(Self.folder, from: folderItemLayer)
        let launchpad15Panel = try #require(withoutIOSFolders.folderPanel)
        #expect(launchpad15Panel is SpringboardFolderPanel)
        #expect(launchpad15Panel.hidesMainPages)
    }

    @Test("with the glass off, the iOS panel's background is 15's blur with the panel's corners, chosen rather than failed")
    func iOSPanelUsesBlurFallbackWhenGlassIsOff() throws {
        let interface = Self.makeInterface(style: [.iOSFolders])
        defer { interface.tearDown() }
        let (panel, _) = try Self.openFolder(in: interface)
        let backgroundLayer = panel.backgroundLayer

        #expect(!backgroundLayer.isGlass)
        // On purpose: nothing for the log to report.
        #expect(backgroundLayer.glassUnavailableReason == nil)
        #expect(Self.filterTypes(of: backgroundLayer.backdropLayer) == Self.blurFilterTypes)
        #expect(backgroundLayer.backdropLayer.masksToBounds)
        #expect((backgroundLayer.backdropLayer as? CABackdropLayer)?.groupName == SpringboardIOSFolderPanel.glassGroupName)
        #expect(backgroundLayer.frame == panel.folderLayer.bounds)
        #expect(backgroundLayer.shapeFrame == panel.folderMetrics.panelFrame)
        #expect(backgroundLayer.shapeCornerRadius == panel.folderMetrics.panelCornerRadius)
        // Above the main pages' blur and tint, under the pages, as the glass is.
        #expect(backgroundLayer.superlayer === panel.folderLayer)
        #expect(panel.folderLayer.sublayers?.first === backgroundLayer)

        // With the glass on as well, the same panel is glass.
        let glassInterface = Self.makeInterface(style: [.iOSFolders, .glass])
        defer { glassInterface.tearDown() }
        let (glassPanel, _) = try Self.openFolder(in: glassInterface)
        #expect(glassPanel.backgroundLayer.isGlass)
    }

    @Test("with the glass off, the iOS panel's blur rides the panel's spring out of the plate and back")
    func iOSPanelBlurFallbackSpringsWithThePanel() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: [.iOSFolders], rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface)
        let panelFrame = panel.folderMetrics.panelFrame
        let blurLayer = panel.backgroundLayer.backdropLayer
        try #require(!panel.backgroundLayer.isGlass)
        let maskBounds = try #require(Self.springAnimation(of: panel.maskLayer, key: SpringboardIOSFolderPanel.boundsAnimationKey))

        for keyPath in ["position", "bounds", "cornerRadius"] {
            let spring = try #require(Self.springAnimation(of: blurLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: keyPath)), "No spring of \(keyPath)")
            #expect(spring.mass == maskBounds.mass && spring.stiffness == maskBounds.stiffness && spring.damping == maskBounds.damping)
            #expect(spring.duration == maskBounds.duration)
        }
        let bounds = try #require(Self.springAnimation(of: blurLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        #expect(Self.rectValue(bounds.fromValue)?.size == plateFrame.size)
        #expect(Self.rectValue(bounds.toValue)?.size == panelFrame.size)
        let corners = try #require(Self.springAnimation(of: blurLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius")))
        #expect(Self.number(corners.fromValue) == folderItemLayer.folderCornerRadius)
        #expect(Self.number(corners.toValue) == panel.folderMetrics.panelCornerRadius)
        #expect(blurLayer.frame == panelFrame)

        // Open, then closed: back to the plate.
        Self.commit(renderer)
        for _ in 0 ..< 100 where interface.isAnimatingFolder {
            Self.commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
        interface.closeFolder()
        let closingBounds = try #require(Self.springAnimation(of: blurLayer, key: SpringboardGlassLayer.shapeAnimationKey(for: "bounds")))
        #expect(Self.rectValue(closingBounds.fromValue)?.size == panelFrame.size)
        #expect(Self.rectValue(closingBounds.toValue)?.size == plateFrame.size)
        #expect(closingBounds.stiffness == SpringboardIOSFolderPanel.springStiffness)
        #expect(blurLayer.frame == plateFrame)
    }

    @Test("a closed folder's plate is glass with the glass option on, 15's frosted square with it off, whatever the folder style")
    func folderPlateFollowsGlassNotFolderStyle() throws {
        let cases: [(style: SpringboardStyle, isGlass: Bool)] = [
            ([.glass], true),
            (.ios, true),
            ([.iOSFolders], false),
            (SpringboardStyle.ios.subtracting(.glass), false),
            (.launchpad15, false),
        ]
        for (style, isGlass) in cases {
            let interface = Self.makeInterface(style: style)
            defer { interface.tearDown() }
            let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
            folderItemLayer.layoutIfNeeded()
            let plateLayer = try #require(folderItemLayer.backdropLayer)
            if isGlass {
                #expect((plateLayer as? SpringboardGlassLayer)?.isGlass == true, "\(style)")
            } else {
                #expect(!(plateLayer is SpringboardGlassLayer), "\(style)")
                #expect(plateLayer.backgroundColor == SpringboardItemLayer.folderBackdropColor, "\(style)")
            }
        }

        // Only a change of the glass option remakes the plate.
        let itemLayer = SpringboardItemLayer()
        itemLayer.folderStyle = [.glass]
        itemLayer.configure(with: .folder(Self.folder), metrics: Self.metrics, scale: 2)
        itemLayer.frame = CGRect(x: 0, y: 0, width: 140, height: 140)
        itemLayer.layoutIfNeeded()
        let glassPlate = try #require(itemLayer.backdropLayer as? SpringboardGlassLayer)
        itemLayer.folderStyle = .ios
        #expect(itemLayer.backdropLayer === glassPlate)
        itemLayer.folderStyle = [.iOSFolders]
        let plainPlate = try #require(itemLayer.backdropLayer)
        #expect(!(plainPlate is SpringboardGlassLayer))
        #expect(plainPlate.backgroundColor == SpringboardItemLayer.folderBackdropColor)
        itemLayer.folderStyle = .launchpad15
        #expect(itemLayer.backdropLayer === plainPlate)
    }

    @Test("with the glass off, an iOS folder closes onto 15's frosted plate: the plate zooms back from the panel's shape as the panel crossfades into it")
    func closingZoomLandsOnPlainPlateWhenGlassIsOff() throws {
        let (interface, panel, folderItemLayer, rootLayer, renderer) = try Self.folderStartingToClose(style: [.iOSFolders])
        defer { interface.tearDown() }
        let startTime = rootLayer.timeOffset
        let plateLayer = try #require(folderItemLayer.backdropLayer)
        #expect(!(plateLayer is SpringboardGlassLayer))
        #expect(plateLayer.backgroundColor == SpringboardItemLayer.folderBackdropColor)
        #expect(!panel.backgroundLayer.isGlass)
        #expect(plateLayer.animation(forKey: SpringboardIOSFolderPanel.zoomAnimationKey) != nil)
        // The panel fades out as the plain plate's icon fades in.
        #expect(Self.number(try #require(Self.basicAnimation(of: panel.folderLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey)).toValue) == 0)
        #expect(Self.number(try #require(Self.basicAnimation(of: folderItemLayer, key: SpringboardIOSFolderPanel.fadeAnimationKey)).toValue) == 1)
        let restPlateFrame = folderItemLayer.convert(folderItemLayer.folderBackdropFrame, to: rootLayer)

        for instant in Self.closingInstants {
            Self.show(rootLayer, at: instant, since: startTime, renderer: renderer)
            let shapeFrame = try Self.shownShapeFrame(of: panel, in: rootLayer)
            let plateFrame = try Self.shownFrame(of: plateLayer, in: rootLayer)
            #expect(Self.isClose(plateFrame, shapeFrame, tolerance: 1), "At \(instant) s the plate shows at \(plateFrame), the panel's shape at \(shapeFrame)")
        }

        Self.show(rootLayer, at: 0.8, since: startTime, renderer: renderer)
        #expect(Self.isClose(try Self.shownFrame(of: plateLayer, in: rootLayer), restPlateFrame, tolerance: 1e-3))
        #expect(CATransform3DIsIdentity(try #require(plateLayer.presentation()).transform))
    }
}
