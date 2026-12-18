import CoreGraphics
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// The iOS style's entrance: every icon of the page in front flies in from around the screen, as iOS 27.2
/// does on unlocking (`SBCoverSheetIconFlyInAnimator`, `CSCoverSheetFlyInSettings`), while macOS 15's style
/// keeps its fade and shrink from 1.05.
@Suite("The iOS fly-in")
@MainActor
struct SpringboardFlyInTests {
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

    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 500),
        title: "Utilities",
        pages: [
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 501), applications: [application(502), application(503)]),
        ]
    )

    /// Two pages: a full first one, and a second with a folder and three applications.
    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: (100 ..< 135).map { .application(application($0)) }),
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 2), items: [.folder(folder)] + (200 ..< 203).map { .application(application($0)) }),
    ])

    private static func makeInterface(
        style: SpringboardStyle = .ios,
        position: SpringboardPosition = .firstPage,
        rootLayer: CALayer = CALayer()
    ) -> SpringboardInterface {
        SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, style: style, backgroundStyle: nil, position: position, applyEdit: { _ in })
    }

    /// A root layer the size of the screen, drawn by an off-screen renderer. Once committed to it, its layers
    /// take implicit animations as ones on screen do, and keep explicit ones until they finish: a layer in
    /// no renderer has its animations dropped as soon as they are committed.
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

    private static func translationAnimation(of itemLayer: CALayer) -> CASpringAnimation? {
        itemLayer.animation(forKey: SpringboardFlyIn.translationAnimationKey) as? CASpringAnimation
    }

    private static func depthAnimation(of itemLayer: CALayer) -> CASpringAnimation? {
        itemLayer.animation(forKey: SpringboardFlyIn.depthAnimationKey) as? CASpringAnimation
    }

    private static func hasFlyInAnimation(_ itemLayer: CALayer) -> Bool {
        translationAnimation(of: itemLayer) != nil || depthAnimation(of: itemLayer) != nil
    }

    /// Mass 1, stiffness (2π / response)², damping 4π · dampingRatio / response, lasting until settled.
    private static func expectSpring(_ animation: CASpringAnimation, response: CFTimeInterval, dampingRatio: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(animation.mass == 1, sourceLocation: sourceLocation)
        #expect(abs(animation.stiffness - pow(2 * .pi / response, 2)) < 1e-9, sourceLocation: sourceLocation)
        #expect(abs(animation.damping - 4 * .pi * dampingRatio / response) < 1e-9, sourceLocation: sourceLocation)
        #expect(animation.initialVelocity == 0, sourceLocation: sourceLocation)
        #expect(animation.duration == animation.settlingDuration, sourceLocation: sourceLocation)
    }

    // MARK: - The spread

    @Test("each icon starts 0.7 of its distance farther out from the icon area's centre raised by 16 points, and springs in with damping 1 in 0.36 s")
    func spreadsItemsAboutCenterRaisedBy16Points() throws {
        let flyIn = SpringboardFlyIn(iconAreaBounds: CGRect(x: 0, y: 0, width: 1000, height: 600), screenSize: Self.screenSize)
        #expect(flyIn.center == CGPoint(x: 500, y: 316))
        let motion = flyIn.motion(forItemAt: CGPoint(x: 100, y: 100), isEntering: true)
        #expect(abs(motion.startTranslation.dx - (100 - 500) * 0.7) < 1e-9)
        #expect(abs(motion.startTranslation.dy - (100 - 316) * 0.7) < 1e-9)
        // An icon right on the centre does not move sideways at all.
        #expect(flyIn.motion(forItemAt: CGPoint(x: 500, y: 316), isEntering: true).startTranslation == .zero)

        // Opened, every icon of the page carries that translation, additive, springing to nothing.
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.count == 35)
        for itemLayer in pageGrid.itemLayers {
            let iconAreaLayer = try #require(itemLayer.superlayer)
            let expectedMotion = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: Self.screenSize)
                .motion(forItemAt: CGPoint(x: itemLayer.frame.midX, y: itemLayer.frame.midY), isEntering: true)
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            #expect(translation.keyPath == "transform.translation")
            #expect(translation.isAdditive)
            #expect((translation.fromValue as? NSValue)?.sizeValue == CGSize(width: expectedMotion.startTranslation.dx, height: expectedMotion.startTranslation.dy))
            #expect((translation.toValue as? NSValue)?.sizeValue == .zero)
            Self.expectSpring(translation, response: 0.36, dampingRatio: 1)
            // Nothing is left on the icon once the springs are gone: a hover or a drag sets its transform
            // as before, and jiggle shakes its jitter layer.
            #expect(CATransform3DIsIdentity(itemLayer.transform))
            #expect(itemLayer.zPosition == 0)
            #expect(translation.isRemovedOnCompletion)
        }
        // The page's icons share one superlayer, which has the perspective with its vanishing point at the
        // icon area's centre.
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        #expect(iconAreaLayer.sublayerTransform.m34 == SpringboardFlyIn.perspective)
        #expect(abs(SpringboardFlyIn.perspective - -1 / 5082.2) < 1e-12)
        // The icon area clears from a blur of 6 with the spread.
        let blur = try #require(pageGrid.gridLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) as? CASpringAnimation)
        #expect(blur.keyPath == "filters.gaussianBlur.inputRadius")
        #expect(blur.fromValue as? CGFloat == 6)
        #expect(blur.toValue as? CGFloat == 0)
        Self.expectSpring(blur, response: 0.36, dampingRatio: 1)
        // The pages themselves do not shrink from 1.05; the whole fades in as in 15.
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        #expect(interface.containerLayer.opacity == 1)
    }

    @Test("each icon springs from z 10 000 to 0 with damping 0.82, the farther from the centre the slower, up to R = 666 scaled to the screen")
    func delaysOuterItemsByDistance() throws {
        let flyIn = SpringboardFlyIn(iconAreaBounds: CGRect(x: 0, y: 0, width: 1000, height: 600), screenSize: Self.screenSize)
        let radius = 666 * 1470 / 1376 as CGFloat
        #expect(abs(flyIn.radius - radius) < 1e-9)

        let centreMotion = flyIn.motion(forItemAt: flyIn.center, isEntering: true)
        #expect(centreMotion.zResponse == 0.42)
        #expect(centreMotion.zDampingRatio == 0.82)
        let halfway = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius / 2, y: flyIn.center.y), isEntering: true)
        #expect(abs(halfway.zResponse - (0.42 + 0.125 / 1.4)) < 1e-9)
        let atRadius = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x, y: flyIn.center.y - radius), isEntering: true)
        #expect(abs(atRadius.zResponse - (0.42 + 1 / 1.4)) < 1e-9)
        let beyond = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius * 3, y: flyIn.center.y), isEntering: true)
        #expect(beyond.zResponse == atRadius.zResponse)
        #expect(centreMotion.zResponse < halfway.zResponse && halfway.zResponse < atRadius.zResponse)

        // On the page: every icon's depth spring takes its own distance's response.
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        var responsesByDistance: [(distance: CGFloat, settlingDuration: CFTimeInterval)] = []
        for itemLayer in pageGrid.itemLayers {
            let iconAreaLayer = try #require(itemLayer.superlayer)
            let pageFlyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: Self.screenSize)
            let itemCenter = CGPoint(x: itemLayer.frame.midX, y: itemLayer.frame.midY)
            let expectedMotion = pageFlyIn.motion(forItemAt: itemCenter, isEntering: true)
            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(depth.keyPath == "zPosition")
            #expect(depth.isAdditive)
            #expect(depth.fromValue as? CGFloat == 10_000)
            #expect(depth.toValue as? CGFloat == 0)
            Self.expectSpring(depth, response: expectedMotion.zResponse, dampingRatio: 0.82)
            responsesByDistance.append((hypot(itemCenter.x - pageFlyIn.center.x, itemCenter.y - pageFlyIn.center.y), depth.settlingDuration))
        }
        // The outer icons arrive later.
        let sorted = responsesByDistance.sorted { $0.distance < $1.distance }
        #expect(try #require(sorted.first).settlingDuration < (try #require(sorted.last)).settlingDuration)
    }

    @Test("a response and a damping ratio become Core Animation's mass 1, stiffness (2π / response)², damping 4π · ratio / response")
    func convertsResponseAndDampingToCoreAnimationSpring() {
        let spread = SpringboardFlyIn.springAnimation(keyPath: "transform.translation", response: 0.36, dampingRatio: 1)
        #expect(spread.keyPath == "transform.translation")
        #expect(spread.mass == 1)
        #expect(abs(spread.stiffness - 304.6174) < 1e-3)
        #expect(abs(spread.damping - 34.9066) < 1e-3)
        #expect(spread.duration == spread.settlingDuration)
        #expect(spread.duration > 0)

        let depth = SpringboardFlyIn.springAnimation(keyPath: "zPosition", response: 0.42, dampingRatio: 0.82)
        #expect(abs(depth.stiffness - 223.8006) < 1e-3)
        #expect(abs(depth.damping - 24.5346) < 1e-3)
    }

    // MARK: - What flies

    @Test("only the page in front flies; the others are out of sight", arguments: [0, 1])
    func animatesOnlyCurrentPage(pageIndex: Int) throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(position: SpringboardPosition(mainPageIndex: pageIndex), rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        #expect(interface.mainPages.currentPageIndex == pageIndex)
        for (gridIndex, pageGrid) in interface.mainPages.pageGrids.enumerated() {
            let isFront = gridIndex == pageIndex
            #expect(!pageGrid.itemLayers.isEmpty)
            #expect(pageGrid.itemLayers.allSatisfy { Self.hasFlyInAnimation($0) == isFront })
            #expect((pageGrid.gridLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) != nil) == isFront)
            let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
            #expect((iconAreaLayer.sublayerTransform.m34 != 0) == isFront)
        }
    }

    @Test("reopened over a folder, the folder fades in and shrinks from 1.05 as in 15 while the main page's icons still fly in")
    func fliesMainPageInBehindRestoredFolder() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(
            position: SpringboardPosition(mainPageIndex: 1, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folder.identifier, pageIndex: 0)),
            rootLayer: rootLayer
        )
        defer { interface.tearDown() }
        let folderPanel = try #require(interface.folderPanel)
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        let folderScaling = try #require(folderPanel.folderLayer.animation(forKey: "transform") as? CABasicAnimation)
        #expect(folderScaling.duration == 0.25)
        #expect(CATransform3DIsIdentity(folderPanel.folderLayer.transform))
        #expect(folderPanel.pages.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        let mainPage = try #require(interface.mainPages.currentPageGrid)
        #expect(mainPage.itemLayers.allSatisfy { Self.hasFlyInAnimation($0) })
    }

    @Test("with Reduce Motion on, the iOS style only fades in, as 15 does")
    func fadesOnlyWhenReduceMotionIsOn() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: true)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(pageGrid.gridLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) == nil)
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        #expect(interface.springboardLayer.animation(forKey: "transform").map { animation in
            ((animation as? CABasicAnimation)?.fromValue as? NSValue).map { CATransform3DIsIdentity($0.caTransform3DValue) } ?? false
        } ?? true)
        let fade = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(fade.duration == 0.25)
        #expect(interface.containerLayer.opacity == 1)
    }

    @Test("macOS 15's style keeps its entrance: the pages shrink from 1.05 as everything fades in, and no icon flies")
    func keepsLaunchpad15EntranceInDefaultStyle() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: .launchpad15, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        let scaling = try #require(interface.springboardLayer.animation(forKey: "transform") as? CABasicAnimation)
        let startScale = try #require(scaling.fromValue as? NSValue).caTransform3DValue
        // The presentation value it starts from has passed through single precision.
        #expect(abs(startScale.m11 - 1.05) < 1e-6)
        #expect(abs(startScale.m22 - 1.05) < 1e-6)
        #expect(scaling.duration == 0.25)
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        let fade = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(fade.duration == 0.25)
        for pageGrid in interface.mainPages.pageGrids {
            #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
            #expect(pageGrid.gridLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) == nil)
            #expect(pageGrid.gridLayer.filters == nil)
            let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
            #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        }
    }

    @Test("a pinch still drives the iOS style's visibility frame by frame, as 15's fade and scale until the iOS mapping comes")
    func pinchStillSetsVisibilityInIOSStyle() {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }

        interface.setVisibility(0.5, reducesMotion: false)

        #expect(interface.containerLayer.opacity == 0.5)
        let gridScale = SpringboardPinch.gridScale(forVisibility: 0.5)
        #expect(interface.springboardLayer.transform.m11 == gridScale)
        #expect(interface.mainPages.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
    }
}
