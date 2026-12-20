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
        rootLayer: CALayer = CALayer(),
        flyInConfiguration: SpringboardFlyIn.Configuration = .standard
    ) -> SpringboardInterface {
        SpringboardInterface(
            layout: layout,
            metrics: metrics,
            scale: 2,
            rootLayer: rootLayer,
            style: style,
            flyInConfiguration: flyInConfiguration,
            backgroundStyle: nil,
            position: position,
            applyEdit: { _ in }
        )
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
        let flyIn = SpringboardFlyIn(iconAreaBounds: CGRect(x: 0, y: 0, width: 1000, height: 600), screenSize: Self.screenSize, configuration: .standard)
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
            let expectedMotion = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: Self.screenSize, configuration: .standard)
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
        #expect(iconAreaLayer.sublayerTransform.m34 == SpringboardFlyIn.Configuration.standard.perspective)
        #expect(abs(SpringboardFlyIn.Configuration.standard.perspective - -1 / 5082.2) < 1e-12)
        // The icon area clears from a blur of 6 with the spread.
        let blur = try #require(pageGrid.gridLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) as? CASpringAnimation)
        #expect(blur.keyPath == "filters.\(SpringboardFlyIn.blurFilterName).inputRadius")
        #expect(blur.fromValue as? CGFloat == 6)
        #expect(blur.toValue as? CGFloat == 0)
        Self.expectSpring(blur, response: 0.36, dampingRatio: 1)
        // The pages themselves do not shrink from 1.05; the whole fades in as in 15.
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        #expect(interface.containerLayer.opacity == 1)
    }

    @Test("each icon springs from three times its size to 0 with damping 0.82, the farther from the centre the slower, up to R = 666 scaled to the screen")
    func delaysOuterItemsByDistance() throws {
        let flyIn = SpringboardFlyIn(iconAreaBounds: CGRect(x: 0, y: 0, width: 1000, height: 600), screenSize: Self.screenSize, configuration: .standard)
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
            let pageFlyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: Self.screenSize, configuration: .standard)
            let itemCenter = CGPoint(x: itemLayer.frame.midX, y: itemLayer.frame.midY)
            let expectedMotion = pageFlyIn.motion(forItemAt: itemCenter, isEntering: true)
            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(depth.keyPath == "zPosition")
            #expect(depth.isAdditive)
            #expect(depth.fromValue as? CGFloat == SpringboardFlyIn.Configuration.standard.depth(forScale: 3))
            #expect(abs(SpringboardFlyIn.Configuration.standard.depth(forScale: 3) - 5082.2 * 2 / 3) < 1e-6)
            #expect(depth.toValue as? CGFloat == 0)
            Self.expectSpring(depth, response: expectedMotion.zResponse, dampingRatio: 0.82)
            responsesByDistance.append((hypot(itemCenter.x - pageFlyIn.center.x, itemCenter.y - pageFlyIn.center.y), depth.settlingDuration))
        }
        // The outer icons arrive later.
        let sorted = responsesByDistance.sorted { $0.distance < $1.distance }
        #expect(try #require(sorted.first).settlingDuration < (try #require(sorted.last)).settlingDuration)
    }

    @Test("every icon shows from the first frame at three times its size and only shrinks from there, so none flashes up alone")
    func startsEveryItemAtThreeTimesItsSize() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let eyeDistance: CGFloat = 5082.2

        // Frame by frame at 60 Hz: an icon in front of the eye is drawn at eye / (eye − z) its size.
        var problems: [String] = []
        var previousScales = [CGFloat](repeating: .infinity, count: pageGrid.itemLayers.count)
        for frame in 1 ... 36 {
            Self.setClock(of: rootLayer, to: 100 + Double(frame) / 60, committing: renderer)
            for (index, itemLayer) in pageGrid.itemLayers.enumerated() {
                let shown = itemLayer.presentation() ?? itemLayer
                guard shown.zPosition < eyeDistance else {
                    problems.append("icon \(index) is behind the eye in frame \(frame)")
                    continue
                }
                let scale = eyeDistance / (eyeDistance - shown.zPosition)
                if scale > 3.000_1 {
                    problems.append("icon \(index) at \(Int(scale * 100))% in frame \(frame)")
                }
                if shown.opacity < 0.999 {
                    problems.append("icon \(index) shows only \(Int(shown.opacity * 100))% in frame \(frame)")
                }
                // It shrinks, and never grows again, until it reaches its size.
                if scale > 1.001, scale > previousScales[index] + 0.000_1 {
                    problems.append("icon \(index) grows from \(Int(previousScales[index] * 100))% to \(Int(scale * 100))% in frame \(frame)")
                }
                if frame == 1, scale < 2.5 {
                    problems.append("icon \(index) starts at only \(Int(scale * 100))%")
                }
                previousScales[index] = scale
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(6))")

        // Once the springs have settled, every icon is in place and opaque.
        Self.setClock(of: rootLayer, to: 102, committing: renderer)
        for itemLayer in pageGrid.itemLayers {
            let shown = itemLayer.presentation() ?? itemLayer
            #expect(shown.opacity == 1)
            #expect(abs(shown.zPosition) < 1)
        }
    }

    @Test("a bouncy spread still clears the icon area's blur without going below nothing")
    func keepsBlurAtOrAboveZeroWithBouncySpread() throws {
        var configuration = SpringboardFlyIn.Configuration.standard
        configuration.spreadDampingRatio = 0.3
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer, flyInConfiguration: configuration)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)

        var negativeRadii: [String] = []
        for frame in 1 ... 60 {
            Self.setClock(of: rootLayer, to: 100 + Double(frame) / 60, committing: renderer)
            let shownPage = pageGrid.gridLayer.presentation() ?? pageGrid.gridLayer
            if let radius = Self.blurRadius(of: shownPage), radius < -0.000_1 {
                negativeRadii.append("\(String(format: "%.2f", radius)) in frame \(frame)")
            }
        }
        #expect(negativeRadii.isEmpty, "\(negativeRadii.prefix(4))")
        // The icons themselves still bounce: their translation keeps the spread's own damping.
        let translation = try #require(pageGrid.itemLayers.first.flatMap(Self.translationAnimation(of:)))
        #expect(abs(translation.damping - 4 * .pi * 0.3 / 0.36) < 1e-9)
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
            position: SpringboardPosition(mainPageIndex: 1, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folder.identifier, pageIndex: 0, pageStyle: .ios)),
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

    // MARK: - Flying out

    private static func opacityAnimation(of pageLayer: CALayer) -> CAKeyframeAnimation? {
        pageLayer.animation(forKey: SpringboardFlyIn.opacityAnimationKey) as? CAKeyframeAnimation
    }

    private static func blurAnimation(of pageLayer: CALayer) -> CASpringAnimation? {
        pageLayer.animation(forKey: SpringboardFlyIn.blurAnimationKey) as? CASpringAnimation
    }

    private static func blurRadius(of layer: CALayer) -> CGFloat? {
        let blurFilter = (layer.filters ?? []).compactMap { $0 as? NSObject }.first { $0.value(forKey: "name") as? String == SpringboardFlyIn.blurFilterName }
        return (blurFilter?.value(forKey: "inputRadius") as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    private static func cellCenter(of itemLayer: CALayer) -> CGPoint {
        CGPoint(
            x: itemLayer.position.x + (0.5 - itemLayer.anchorPoint.x) * itemLayer.bounds.width,
            y: itemLayer.position.y + (0.5 - itemLayer.anchorPoint.y) * itemLayer.bounds.height
        )
    }

    private static func exitMotion(of itemLayer: CALayer) throws -> SpringboardFlyIn.ItemMotion {
        let iconAreaLayer = try #require(itemLayer.superlayer)
        return SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize, configuration: .standard)
            .motion(forItemAt: cellCenter(of: itemLayer), isEntering: false)
    }

    /// Held where it ends: the springboard is torn down before the spring would be removed.
    private static func expectHeld(_ animation: CAAnimation, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!animation.isRemovedOnCompletion, sourceLocation: sourceLocation)
        #expect(animation.fillMode == .forwards, sourceLocation: sourceLocation)
    }

    @Test("flying out, each icon springs 0.7 of its distance farther out and from z 0 to halfway to the eye, the page blurs up to 10 and fades by the square of the spread")
    func fliesItemsOutAndFadesBySquareOfSpread() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateExit(duration: 0.25, reducesMotion: false) {}

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        for itemLayer in pageGrid.itemLayers {
            let motion = try Self.exitMotion(of: itemLayer)
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            #expect(translation.keyPath == "transform.translation")
            #expect(translation.isAdditive)
            #expect((translation.fromValue as? NSValue)?.sizeValue == .zero)
            #expect((translation.toValue as? NSValue)?.sizeValue == CGSize(width: motion.startTranslation.dx, height: motion.startTranslation.dy))
            Self.expectSpring(translation, response: 0.36, dampingRatio: 1)
            Self.expectHeld(translation)

            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(depth.isAdditive)
            #expect(depth.fromValue as? CGFloat == 0)
            #expect(abs(try #require(depth.toValue as? CGFloat) - 5082.2 / 2) < 1e-6)
            Self.expectSpring(depth, response: motion.zResponse, dampingRatio: 0.82)
            Self.expectHeld(depth)
            // The icon's own values stay at rest.
            #expect(CATransform3DIsIdentity(itemLayer.transform))
            #expect(itemLayer.zPosition == 0)
        }
        // The outer icons leave first.
        let depthDurations = try pageGrid.itemLayers.map { itemLayer in
            (distance: hypot(try Self.exitMotion(of: itemLayer).startTranslation.dx, try Self.exitMotion(of: itemLayer).startTranslation.dy),
             settlingDuration: try #require(Self.depthAnimation(of: itemLayer)).settlingDuration)
        }.sorted { $0.distance < $1.distance }
        #expect(try #require(depthDurations.first).settlingDuration > (try #require(depthDurations.last)).settlingDuration)

        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        #expect(iconAreaLayer.sublayerTransform.m34 == SpringboardFlyIn.Configuration.standard.perspective)

        let blur = try #require(Self.blurAnimation(of: pageGrid.gridLayer))
        #expect(blur.keyPath == "filters.\(SpringboardFlyIn.blurFilterName).inputRadius")
        #expect(blur.fromValue as? CGFloat == 0)
        #expect(blur.toValue as? CGFloat == 10)
        Self.expectSpring(blur, response: 0.36, dampingRatio: 1)
        Self.expectHeld(blur)

        // The page's opacity is the square of the spread spring going from 1 to 0, step by step.
        let fade = try #require(Self.opacityAnimation(of: pageGrid.gridLayer))
        Self.expectHeld(fade)
        let values = try #require(fade.values as? [CGFloat])
        let keyTimes = try #require(fade.keyTimes).map(\.doubleValue)
        #expect(values.count == keyTimes.count)
        #expect(values.count > 20)
        #expect(fade.duration == blur.duration)
        #expect(values.first == 1)
        #expect(values.last == 0)
        let angularFrequency = 2 * Double.pi / 0.36
        for (value, keyTime) in zip(values, keyTimes).dropLast() {
            let time = keyTime * fade.duration
            let spread = (1 + angularFrequency * time) * exp(-angularFrequency * time)
            #expect(abs(Double(value) - spread * spread) < 1e-9)
        }
        #expect(pageGrid.gridLayer.opacity == 1)

        // The rest fades as in 15, without the pages growing to 1.05.
        #expect(interface.containerLayer.opacity == 0)
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        // The other page is out of sight.
        for otherGrid in interface.mainPages.pageGrids where otherGrid !== pageGrid {
            #expect(otherGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
            #expect(Self.opacityAnimation(of: otherGrid.gridLayer) == nil)
        }
    }

    @Test("flying out, the depth's response shrinks with the distance, to no less than 0.12 s")
    func clampsExitResponseAtMinimum() {
        let flyIn = SpringboardFlyIn(iconAreaBounds: CGRect(x: 0, y: 0, width: 1000, height: 600), screenSize: Self.screenSize, configuration: .standard)
        let radius = flyIn.radius
        #expect(flyIn.motion(forItemAt: flyIn.center, isEntering: false).zResponse == 0.42)
        let halfway = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius / 2, y: flyIn.center.y), isEntering: false)
        #expect(abs(halfway.zResponse - (0.42 - 0.125 / 1.4)) < 1e-9)
        #expect(halfway.zDampingRatio == 0.82)
        // 0.42 − 1/1.4 would be negative.
        let atRadius = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x, y: flyIn.center.y - radius), isEntering: false)
        #expect(atRadius.zResponse == 0.12)
        let beyond = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius * 3, y: flyIn.center.y), isEntering: false)
        #expect(beyond.zResponse == 0.12)
        // Where 0.42 − (d/R)³/1.4 reaches 0.12.
        let clampReach = pow(0.3 * 1.4, 1.0 / 3.0)
        let justInside = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius * (clampReach - 0.05), y: flyIn.center.y), isEntering: false)
        #expect(justInside.zResponse > 0.12)
        let justOutside = flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius * (clampReach + 0.05), y: flyIn.center.y), isEntering: false)
        #expect(justOutside.zResponse == 0.12)
        // Flying out of the same place, the movement is the same as flying in, only reversed.
        #expect(halfway.startTranslation == flyIn.motion(forItemAt: CGPoint(x: flyIn.center.x + radius / 2, y: flyIn.center.y), isEntering: true).startTranslation)
    }

    @Test("the springboard goes as soon as the whole has faded out, as 15's does, not once the springs have settled")
    func finishesHidingWhenContainerFadeEnds() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        var scheduledFinishes: [(delay: CFTimeInterval, finish: @MainActor () -> Void)] = []
        interface.scheduleExitFinish = { delay, finish in
            scheduledFinishes.append((delay, finish))
        }

        var isFinished = false
        interface.animateExit(duration: 0.25, reducesMotion: false) {
            isFinished = true
        }

        // The springs still fly as before, most of them well past the fade…
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let longestSettlingDuration = try pageGrid.itemLayers.map { itemLayer in
            max(try #require(Self.translationAnimation(of: itemLayer)).settlingDuration, try #require(Self.depthAnimation(of: itemLayer)).settlingDuration)
        }.max() ?? 0
        #expect(longestSettlingDuration > 0.25)
        // …but nothing of them shows once the container has faded out: an invisible window over the whole
        // screen would swallow clicks meanwhile. Once, when the fade of 0.25 s ends.
        let scheduledFinish = try #require(scheduledFinishes.first)
        #expect(scheduledFinishes.count == 1)
        #expect(scheduledFinish.delay == 0.25)
        #expect(!isFinished)
        scheduledFinish.finish()
        #expect(isFinished)

        // A fade set longer is waited for too.
        scheduledFinishes.removeAll()
        let slowInterface = Self.makeInterface(rootLayer: rootLayer)
        defer { slowInterface.tearDown() }
        slowInterface.scheduleExitFinish = { delay, finish in
            scheduledFinishes.append((delay, finish))
        }
        slowInterface.animateExit(duration: 2, reducesMotion: false) {}
        #expect(scheduledFinishes.first?.delay == 2)
    }

    @Test("a pinch sets the spread itself: the icons as far out, the page as blurred and faded as flying out has them, with no depth and no springs")
    func mapsPinchVisibilityToSpreadWithoutDepth() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        // A pinch closing the springboard while its icons are still flying in takes over from the springs.
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)

        interface.setVisibility(0.5, reducesMotion: false)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(interface.containerLayer.opacity == 0.5)
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        for itemLayer in pageGrid.itemLayers {
            let motion = try Self.exitMotion(of: itemLayer)
            #expect(Self.translationAnimation(of: itemLayer) == nil)
            #expect(abs(itemLayer.transform.m41 - motion.startTranslation.dx * 0.5) < 1e-9)
            #expect(abs(itemLayer.transform.m42 - motion.startTranslation.dy * 0.5) < 1e-9)
            #expect(itemLayer.transform.m11 == 1 && itemLayer.transform.m22 == 1)
            #expect(itemLayer.zPosition == 0)
        }
        #expect(Self.blurAnimation(of: pageGrid.gridLayer) == nil)
        #expect(Self.opacityAnimation(of: pageGrid.gridLayer) == nil)
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == 5)
        #expect(pageGrid.gridLayer.opacity == 0.25)

        interface.setVisibility(0, reducesMotion: false)
        #expect(pageGrid.gridLayer.opacity == 0)
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == 10)
        let outermost = try #require(pageGrid.itemLayers.first)
        #expect(abs(outermost.transform.m41 - (try Self.exitMotion(of: outermost)).startTranslation.dx) < 1e-9)

        // Fully shown, everything is at rest and the blur is gone.
        interface.setVisibility(1, reducesMotion: false)
        #expect(interface.containerLayer.opacity == 1)
        #expect(pageGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) && $0.zPosition == 0 })
        #expect(pageGrid.gridLayer.opacity == 1)
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == nil)

        // The other page is out of sight; with Reduce Motion the pinch only fades.
        for otherGrid in interface.mainPages.pageGrids where otherGrid !== pageGrid {
            #expect(otherGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) })
            #expect(otherGrid.gridLayer.opacity == 1)
        }
        interface.setVisibility(0.5, reducesMotion: true)
        #expect(interface.containerLayer.opacity == 0.5)
        #expect(pageGrid.gridLayer.opacity == 1)
        #expect(pageGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) })
    }

    /// What the page in front shows now: each icon's translation and depth, the page's blur and opacity.
    private struct ShownState {
        var translations: [CGVector]
        var depths: [CGFloat]
        var blurRadius: CGFloat
        var pageOpacity: Float
        var containerOpacity: Float

        @MainActor
        init(of interface: SpringboardInterface) throws {
            let pageGrid = try #require(interface.mainPages.currentPageGrid)
            let shownItems = pageGrid.itemLayers.map { $0.presentation() ?? $0 }
            translations = shownItems.map { CGVector(dx: $0.transform.m41, dy: $0.transform.m42) }
            depths = shownItems.map(\.zPosition)
            let shownPage = pageGrid.gridLayer.presentation() ?? pageGrid.gridLayer
            blurRadius = SpringboardFlyInTests.blurRadius(of: shownPage) ?? 0
            pageOpacity = shownPage.opacity
            containerOpacity = (interface.containerLayer.presentation() ?? interface.containerLayer).opacity
        }
    }

    /// Stops the clock of everything under `rootLayer` at `time`, so animations are where they would be that
    /// long after they were added, however long the test takes.
    private static func setClock(of rootLayer: CALayer, to time: CFTimeInterval, committing renderer: CARenderer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.speed = 0
        rootLayer.timeOffset = time
        CATransaction.commit()
        commit(renderer)
    }

    @Test("closing while opening, and opening again while closing, each turns round from where it shows, leaving nothing of the other behind")
    func reversesCleanlyWhenReopenedWhileClosing() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        var scheduledFinishes: [@MainActor () -> Void] = []
        interface.scheduleExitFinish = { _, finish in
            scheduledFinishes.append(finish)
        }
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let motions = try pageGrid.itemLayers.map { try Self.exitMotion(of: $0) }
        let largestTranslation = motions.map { hypot($0.startTranslation.dx, $0.startTranslation.dy) }.max() ?? 0

        // Closing while still opening.
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        Self.setClock(of: rootLayer, to: 100.08, committing: renderer)
        let midEntrance = try ShownState(of: interface)
        // Mid-way: neither spread out nor in place.
        #expect(midEntrance.translations.contains { hypot($0.dx, $0.dy) > 1 })
        #expect(midEntrance.blurRadius > 0.1 && midEntrance.blurRadius < 6)
        var exitFinished = false
        interface.animateExit(duration: 0.25, reducesMotion: false) {
            exitFinished = true
        }
        for (index, itemLayer) in pageGrid.itemLayers.enumerated() {
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            let fromTranslation = try #require(translation.fromValue as? NSValue).sizeValue
            #expect(hypot(fromTranslation.width - midEntrance.translations[index].dx, fromTranslation.height - midEntrance.translations[index].dy) <= largestTranslation * 0.03 + 1)
            #expect((translation.toValue as? NSValue)?.sizeValue == CGSize(width: motions[index].startTranslation.dx, height: motions[index].startTranslation.dy))
            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(abs(try #require(depth.fromValue as? CGFloat) - midEntrance.depths[index]) <= 300)
            #expect(abs(try #require(depth.toValue as? CGFloat) - 5082.2 / 2) < 1e-6)
        }
        let exitBlur = try #require(Self.blurAnimation(of: pageGrid.gridLayer))
        #expect(abs(try #require(exitBlur.fromValue as? CGFloat) - midEntrance.blurRadius) <= 0.3)
        // One blur, not one from each direction.
        #expect((pageGrid.gridLayer.filters ?? []).count { ($0 as? NSObject)?.value(forKey: "name") as? String == SpringboardFlyIn.blurFilterName } == 1)
        // The container fades out from where it had faded in to.
        let containerFadeOut = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(abs(Double(try #require(containerFadeOut.fromValue as? Float)) - Double(midEntrance.containerOpacity)) < 0.1)

        // Opening again while still closing.
        Self.commit(renderer)
        Self.setClock(of: rootLayer, to: 100.16, committing: renderer)
        let midExit = try ShownState(of: interface)
        #expect(midExit.pageOpacity < 1 && midExit.pageOpacity > 0)
        #expect(midExit.containerOpacity < 1)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        for (index, itemLayer) in pageGrid.itemLayers.enumerated() {
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            let fromTranslation = try #require(translation.fromValue as? NSValue).sizeValue
            #expect(hypot(fromTranslation.width - midExit.translations[index].dx, fromTranslation.height - midExit.translations[index].dy) <= largestTranslation * 0.03 + 1)
            #expect((translation.toValue as? NSValue)?.sizeValue == .zero)
            #expect(translation.isRemovedOnCompletion)
            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(abs(try #require(depth.fromValue as? CGFloat) - midExit.depths[index]) <= 300)
            #expect(depth.toValue as? CGFloat == 0)
            #expect(depth.isRemovedOnCompletion)
            #expect(CATransform3DIsIdentity(itemLayer.transform))
            #expect(itemLayer.zPosition == 0)
            #expect(Set(itemLayer.animationKeys() ?? []).isSubset(of: [SpringboardFlyIn.translationAnimationKey, SpringboardFlyIn.depthAnimationKey]))
        }
        let entranceBlur = try #require(Self.blurAnimation(of: pageGrid.gridLayer))
        #expect(abs(try #require(entranceBlur.fromValue as? CGFloat) - midExit.blurRadius) <= 0.3)
        #expect(entranceBlur.toValue as? CGFloat == 0)
        #expect(entranceBlur.isRemovedOnCompletion)
        // The page fades back in by the square of the spread, from where it had faded out to.
        let pageFadeIn = try #require(Self.opacityAnimation(of: pageGrid.gridLayer))
        let fadeValues = try #require(pageFadeIn.values as? [CGFloat])
        #expect(abs(try #require(fadeValues.first) - CGFloat(midExit.pageOpacity)) <= 0.05)
        #expect(fadeValues.last == 1)
        #expect(pageFadeIn.isRemovedOnCompletion)
        #expect(pageGrid.gridLayer.opacity == 1)
        // The container does not drop to nothing first: it fades in from where it is.
        let containerFadeIn = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(abs(Double(try #require(containerFadeIn.fromValue as? Float)) - Double(midExit.containerOpacity)) < 0.1)
        #expect(interface.containerLayer.opacity == 1)

        // The exit turned round never finishes hiding.
        #expect(scheduledFinishes.count == 1)
        scheduledFinishes.forEach { $0() }
        #expect(!exitFinished)
    }

    @Test("an icon picked up while still flying in stops flying and follows the pointer; the others fly on")
    func stopsFlyingDraggedIcon() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        Self.setClock(of: rootLayer, to: 100.08, committing: renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let itemLayer = try #require(pageGrid.itemLayers.last)
        #expect(Self.hasFlyInAnimation(itemLayer))

        itemLayer.layoutIfNeeded()
        let iconFrame = itemLayer.convert(itemLayer.iconFrame, to: interface.containerLayer)
        let start = CGPoint(x: iconFrame.midX, y: iconFrame.midY)
        interface.beginDrag(
            of: itemLayer,
            context: .main,
            pageIndex: 0,
            itemIndex: pageGrid.itemLayers.count - 1,
            startLocation: start,
            location: CGPoint(x: start.x + 10, y: start.y),
            timestamp: 1_000_000
        )
        #expect(interface.dragSession?.itemLayer === itemLayer)

        // Nothing of the flight is left to offset it from the pointer…
        #expect(!Self.hasFlyInAnimation(itemLayer))
        Self.commit(renderer)
        let shownLayer = try #require(itemLayer.presentation())
        #expect(shownLayer.position == itemLayer.position)
        #expect(shownLayer.zPosition == itemLayer.zPosition)
        #expect(shownLayer.transform.m41 == itemLayer.transform.m41 && shownLayer.transform.m42 == itemLayer.transform.m42)
        // …while the rest of the page still flies in.
        #expect(pageGrid.itemLayers.dropLast().allSatisfy { Self.hasFlyInAnimation($0) })
    }

    // MARK: - Cleaning up after flying in

    /// Draws frames and lets the main actor run the completion blocks Core Animation queues once a
    /// transaction's animations have all finished or been replaced: for about 0.2 s, or until `isDone`
    /// and for no more than about 2 s.
    private static func deliverCompletions(drawingWith renderer: CARenderer, until isDone: (() -> Bool)? = nil) async throws {
        for _ in 0 ..< (isDone == nil ? 20 : 200) where !(isDone?() ?? false) {
            commit(renderer)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Lets the clock of everything under `rootLayer`, stopped by ``setClock(of:to:committing:)``, run on from
    /// where it stands, 50 times as fast as real time. A stopped clock never lets an animation finish, so
    /// it is never removed and its transaction never completes.
    private static func runClock(of rootLayer: CALayer, committing renderer: CARenderer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.beginTime = CACurrentMediaTime()
        rootLayer.speed = 50
        CATransaction.commit()
        commit(renderer)
    }

    /// Whether the page's icons are under the fly-in's perspective.
    private static func hasPerspective(_ iconAreaLayer: CALayer) -> Bool {
        iconAreaLayer.sublayerTransform.m34 == SpringboardFlyIn.Configuration.standard.perspective
    }

    @Test("once every entrance spring has settled, the page in front loses its perspective and its blur")
    func takesPerspectiveAndBlurOffOnceSettled() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)

        // Still flying: both stay.
        try await Self.deliverCompletions(drawingWith: renderer)
        #expect(Self.hasPerspective(iconAreaLayer))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) != nil)

        // Once the slowest spring has settled: both are gone, and so are the springs.
        Self.runClock(of: rootLayer, committing: renderer)
        try await Self.deliverCompletions(drawingWith: renderer) {
            CATransform3DIsIdentity(iconAreaLayer.sublayerTransform) && pageGrid.gridLayer.filters == nil
        }
        #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(Self.blurAnimation(of: pageGrid.gridLayer) == nil)
        #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == nil)
        #expect(pageGrid.gridLayer.filters == nil)
    }

    @Test("a Gaussian blur the grid already has is neither borrowed nor taken off: the fly-in's blur has a name of its own")
    func leavesGridsOwnGaussianBlurAlone() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        // A blur of the grid's own, under the name a Gaussian blur gets from its type.
        let ownBlur = try #require(SpringboardFlyIn.makeBlurFilter() as NSObject?)
        ownBlur.setValue("gaussianBlur", forKey: "name")
        ownBlur.setValue(3, forKey: "inputRadius")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageGrid.gridLayer.filters = [ownBlur]
        CATransaction.commit()
        Self.commit(renderer)
        func ownBlurRadius() -> CGFloat? {
            let filter = (pageGrid.gridLayer.filters ?? []).compactMap { $0 as? NSObject }.first { $0.value(forKey: "name") as? String == "gaussianBlur" }
            return (filter?.value(forKey: "inputRadius") as? NSNumber).map { CGFloat($0.doubleValue) }
        }

        // Flying in, the fly-in adds a blur of its own after it and animates that one.
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        #expect(SpringboardFlyIn.blurFilterName != "gaussianBlur")
        #expect(pageGrid.gridLayer.filters?.count == 2)
        #expect(ownBlurRadius() == 3)
        #expect(Self.blurAnimation(of: pageGrid.gridLayer)?.keyPath == "filters.\(SpringboardFlyIn.blurFilterName).inputRadius")

        // Once settled, only the fly-in's own comes off.
        Self.runClock(of: rootLayer, committing: renderer)
        try await Self.deliverCompletions(drawingWith: renderer) {
            CATransform3DIsIdentity(iconAreaLayer.sublayerTransform)
        }
        #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == nil)
        #expect(pageGrid.gridLayer.filters?.count == 1)
        #expect(ownBlurRadius() == 3)
    }

    @Test("an entrance cut short by closing and opening again leaves the perspective and the blur to the new flight until that one settles")
    func keepsPerspectiveAndBlurForReopening() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        interface.scheduleExitFinish = { _, _ in }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)

        // The first entrance's springs are all replaced by the exit's: its cleanup comes due now.
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        Self.setClock(of: rootLayer, to: 100.08, committing: renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        Self.commit(renderer)
        try await Self.deliverCompletions(drawingWith: renderer)
        #expect(Self.hasPerspective(iconAreaLayer))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) != nil)

        // Opened again: the exit's held springs are replaced in turn, and the new flight keeps both.
        Self.setClock(of: rootLayer, to: 100.16, committing: renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        try await Self.deliverCompletions(drawingWith: renderer)
        #expect(Self.hasPerspective(iconAreaLayer))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) != nil)

        // Once the new flight has settled, both come off.
        Self.runClock(of: rootLayer, committing: renderer)
        try await Self.deliverCompletions(drawingWith: renderer) {
            CATransform3DIsIdentity(iconAreaLayer.sublayerTransform) && pageGrid.gridLayer.filters == nil
        }
        #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == nil)
    }

    @Test("an entrance a pinch takes over leaves the pinch its perspective and its blur when the last depth spring settles")
    func keepsPerspectiveAndBlurForPinch() async throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.setClock(of: rootLayer, to: 100, committing: renderer)
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)
        Self.commit(renderer)
        Self.setClock(of: rootLayer, to: 100.08, committing: renderer)
        interface.setVisibility(0.5, reducesMotion: false)
        Self.commit(renderer)

        // The depth springs the pinch leaves running settle, and the entrance's cleanup comes due.
        Self.runClock(of: rootLayer, committing: renderer)
        try await Self.deliverCompletions(drawingWith: renderer) {
            pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) }
        }
        try await Self.deliverCompletions(drawingWith: renderer)
        #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(pageGrid.gridLayer.opacity == 0.25)
        #expect(Self.hasPerspective(iconAreaLayer))
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == 5)
    }

    @Test("macOS 15's style keeps its exit and its pinch: the pages grow to 1.05 and scale with the visibility, and no icon flies")
    func keepsLaunchpad15ExitAndPinchInDefaultStyle() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: .launchpad15, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.setVisibility(0.5, reducesMotion: false)
        #expect(interface.containerLayer.opacity == 0.5)
        #expect(interface.springboardLayer.transform.m11 == SpringboardPinch.gridScale(forVisibility: 0.5))
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) })
        #expect(pageGrid.gridLayer.opacity == 1)
        #expect(pageGrid.gridLayer.filters == nil)

        interface.setVisibility(1, reducesMotion: false)
        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        #expect(abs(interface.springboardLayer.transform.m11 - 1.05) < 1e-9)
        let fade = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(fade.duration == 0.25)
        #expect(interface.containerLayer.opacity == 0)
        for grid in interface.mainPages.pageGrids {
            #expect(grid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
            #expect(Self.opacityAnimation(of: grid.gridLayer) == nil)
            #expect(grid.gridLayer.filters == nil)
        }
    }

    @Test("with Reduce Motion on, the iOS style only fades out, as 15 does")
    func fadesOutOnlyWhenReduceMotionIsOn() throws {
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateExit(duration: 0.25, reducesMotion: true) {}

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(Self.opacityAnimation(of: pageGrid.gridLayer) == nil)
        #expect(Self.blurAnimation(of: pageGrid.gridLayer) == nil)
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))
        let fade = try #require(interface.containerLayer.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(fade.duration == 0.25)
        #expect(interface.containerLayer.opacity == 0)
    }

    // MARK: - The opening animation on its own

    /// A springboard reopening on the second page with its folder open in `style`.
    private static func restoredFolderPosition(style: SpringboardStyle) -> SpringboardPosition {
        SpringboardPosition(mainPageIndex: 1, openFolder: SpringboardPosition.OpenFolder(identifier: folder.identifier, pageIndex: 0, pageStyle: style))
    }

    /// Shrinking from 1.05 to its size over `duration`, as everything fades in.
    private static func expectShrinksFrom105(_ layer: CALayer, duration: CFTimeInterval = 0.25, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let scaling = try #require(layer.animation(forKey: "transform") as? CABasicAnimation, sourceLocation: sourceLocation)
        let startScale = try #require(scaling.fromValue as? NSValue, sourceLocation: sourceLocation).caTransform3DValue
        // The presentation value it starts from has passed through single precision.
        #expect(abs(startScale.m11 - 1.05) < 1e-6, sourceLocation: sourceLocation)
        #expect(abs(startScale.m22 - 1.05) < 1e-6, sourceLocation: sourceLocation)
        #expect(scaling.duration == duration, sourceLocation: sourceLocation)
        #expect(CATransform3DIsIdentity(layer.transform), sourceLocation: sourceLocation)
    }

    /// Neither scaled nor animating a scale.
    private static func expectNotScaled(_ layer: CALayer, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(CATransform3DIsIdentity(layer.transform), sourceLocation: sourceLocation)
        #expect(layer.animation(forKey: "transform").map { animation in
            ((animation as? CABasicAnimation)?.fromValue as? NSValue).map { CATransform3DIsIdentity($0.caTransform3DValue) } ?? false
        } ?? true, sourceLocation: sourceLocation)
    }

    @Test("with the iOS opening animation alone, the icons fly in and out and the pages neither shrink nor grow")
    func fliesInWithIOSOpeningAnimationAlone() throws {
        let style: SpringboardStyle = [.iOSOpeningAnimation]
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: style, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(!pageGrid.itemLayers.isEmpty)
        #expect(pageGrid.itemLayers.allSatisfy { Self.hasFlyInAnimation($0) })
        #expect(Self.blurAnimation(of: pageGrid.gridLayer) != nil)
        Self.expectNotScaled(interface.springboardLayer)

        let exitingInterface = Self.makeInterface(style: style, rootLayer: rootLayer)
        defer { exitingInterface.tearDown() }
        Self.commit(renderer)
        var scheduledFinishCount = 0
        exitingInterface.scheduleExitFinish = { _, _ in scheduledFinishCount += 1 }

        exitingInterface.animateExit(duration: 0.25, reducesMotion: false) {}

        let exitingPageGrid = try #require(exitingInterface.mainPages.currentPageGrid)
        for itemLayer in exitingPageGrid.itemLayers {
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            let motion = try Self.exitMotion(of: itemLayer)
            #expect((translation.toValue as? NSValue)?.sizeValue == CGSize(width: motion.startTranslation.dx, height: motion.startTranslation.dy))
        }
        #expect(Self.opacityAnimation(of: exitingPageGrid.gridLayer) != nil)
        #expect(CATransform3DIsIdentity(exitingInterface.springboardLayer.transform))
        #expect(scheduledFinishCount == 1)
    }

    @Test("without the iOS opening animation, the pages shrink from 1.05, grow back and scale with a pinch even with every other iOS option on")
    func zoomsFrom105WithoutIOSOpeningAnimationEvenWithIOSFolders() throws {
        let style = SpringboardStyle.ios.subtracting(.iOSOpeningAnimation)
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: style, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        try Self.expectShrinksFrom105(interface.springboardLayer)
        for pageGrid in interface.mainPages.pageGrids {
            #expect(pageGrid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
            #expect(Self.blurAnimation(of: pageGrid.gridLayer) == nil)
        }

        Self.commit(renderer)
        interface.setVisibility(0.5, reducesMotion: false)
        #expect(interface.springboardLayer.transform.m11 == SpringboardPinch.gridScale(forVisibility: 0.5))
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) })
        #expect(pageGrid.gridLayer.opacity == 1)

        interface.setVisibility(1, reducesMotion: false)
        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        #expect(abs(interface.springboardLayer.transform.m11 - 1.05) < 1e-9)
        for grid in interface.mainPages.pageGrids {
            #expect(grid.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
            #expect(Self.opacityAnimation(of: grid.gridLayer) == nil)
        }
    }

    @Test("without the iOS opening animation, an iOS folder panel reopened over the pages shrinks from 1.05 together with the pages it leaves in sight")
    func scalesOpenIOSPanelAndMainPagesTogetherInLaunchpad15Opening() throws {
        let style = SpringboardStyle.ios.subtracting(.iOSOpeningAnimation)
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: style, position: Self.restoredFolderPosition(style: style), rootLayer: rootLayer)
        defer { interface.tearDown() }
        let folderPanel = try #require(interface.folderPanel)
        #expect(folderPanel is SpringboardIOSFolderPanel)
        #expect(!folderPanel.hidesMainPages)
        Self.commit(renderer)

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        try Self.expectShrinksFrom105(folderPanel.folderLayer)
        try Self.expectShrinksFrom105(interface.springboardLayer)
        let mainPage = try #require(interface.mainPages.currentPageGrid)
        #expect(mainPage.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })

        Self.commit(renderer)
        interface.setVisibility(0.5, reducesMotion: false)
        let gridScale = SpringboardPinch.gridScale(forVisibility: 0.5)
        #expect(folderPanel.folderLayer.transform.m11 == gridScale)
        #expect(interface.springboardLayer.transform.m11 == gridScale)

        interface.setVisibility(1, reducesMotion: false)
        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        #expect(abs(folderPanel.folderLayer.transform.m11 - 1.05) < 1e-9)
        #expect(abs(interface.springboardLayer.transform.m11 - 1.05) < 1e-9)
        #expect(mainPage.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
    }

    @Test("with the iOS opening animation, macOS 15's folder panel reopened over the pages shrinks from 1.05 and grows back, leaving the pages it hides as they are")
    func scalesOpenLaunchpad15PanelInIOSOpening() throws {
        let style: SpringboardStyle = [.iOSOpeningAnimation]
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: style, position: Self.restoredFolderPosition(style: style), rootLayer: rootLayer)
        defer { interface.tearDown() }
        let folderPanel = try #require(interface.folderPanel)
        #expect(folderPanel is SpringboardFolderPanel)
        #expect(folderPanel.hidesMainPages)
        Self.commit(renderer)
        // As the open panel left them: faded out, and shrunk to 0.95 unless Reduce Motion is on.
        let hiddenPagesTransform = interface.springboardLayer.transform

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        try Self.expectShrinksFrom105(folderPanel.folderLayer)
        #expect(interface.springboardLayer.animation(forKey: "transform") == nil)
        #expect(CATransform3DEqualToTransform(interface.springboardLayer.transform, hiddenPagesTransform))

        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        #expect(abs(folderPanel.folderLayer.transform.m11 - 1.05) < 1e-9)
        #expect(CATransform3DEqualToTransform(interface.springboardLayer.transform, hiddenPagesTransform))
    }

    @Test("with the iOS opening animation, the icons hidden behind macOS 15's folder panel neither fly in nor fly out")
    func skipsFlyInWhileLaunchpad15PanelHidesMainPages() throws {
        let style: SpringboardStyle = [.iOSOpeningAnimation]
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(style: style, position: Self.restoredFolderPosition(style: style), rootLayer: rootLayer)
        defer { interface.tearDown() }
        let folderPanel = try #require(interface.folderPanel)
        Self.commit(renderer)
        var scheduledFinishCount = 0
        interface.scheduleExitFinish = { _, _ in scheduledFinishCount += 1 }

        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        let mainPage = try #require(interface.mainPages.currentPageGrid)
        #expect(!mainPage.itemLayers.isEmpty)
        #expect(mainPage.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(Self.blurAnimation(of: mainPage.gridLayer) == nil)
        let iconAreaLayer = try #require(mainPage.itemLayers.first?.superlayer)
        #expect(CATransform3DIsIdentity(iconAreaLayer.sublayerTransform))
        #expect(folderPanel.pages.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })

        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}

        #expect(mainPage.itemLayers.allSatisfy { !Self.hasFlyInAnimation($0) })
        #expect(Self.opacityAnimation(of: mainPage.gridLayer) == nil)
        // Nothing flies, so the fade's own end finishes the exit, as in 15.
        #expect(scheduledFinishCount == 0)
    }

    @Test("with the iOS opening animation, a pinch spreads the pages only while they show: behind macOS 15's folder panel it only scales the panel")
    func pinchSpreadsMainPagesOnlyWhenTheyShow() throws {
        let style: SpringboardStyle = [.iOSOpeningAnimation]
        let interface = Self.makeInterface(style: style)
        defer { interface.tearDown() }

        interface.setVisibility(0.5, reducesMotion: false)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.gridLayer.opacity == 0.25)
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == 5)
        #expect(pageGrid.itemLayers.contains { !CATransform3DIsIdentity($0.transform) })
        #expect(CATransform3DIsIdentity(interface.springboardLayer.transform))

        let folderInterface = Self.makeInterface(style: style, position: Self.restoredFolderPosition(style: style))
        defer { folderInterface.tearDown() }
        let folderPanel = try #require(folderInterface.folderPanel)
        let hiddenPagesTransform = folderInterface.springboardLayer.transform

        folderInterface.setVisibility(0.5, reducesMotion: false)

        #expect(folderInterface.containerLayer.opacity == 0.5)
        #expect(folderPanel.folderLayer.transform.m11 == SpringboardPinch.gridScale(forVisibility: 0.5))
        #expect(CATransform3DEqualToTransform(folderInterface.springboardLayer.transform, hiddenPagesTransform))
        let hiddenPageGrid = try #require(folderInterface.mainPages.currentPageGrid)
        #expect(hiddenPageGrid.itemLayers.allSatisfy { CATransform3DIsIdentity($0.transform) })
        #expect(hiddenPageGrid.gridLayer.opacity == 1)
        #expect(Self.blurRadius(of: hiddenPageGrid.gridLayer) == nil)
    }

    // MARK: - The configuration

    @Test("the standard configuration is 1.3.2's fly-in: from three times the size, 0.7 farther out, the eye 5082.2 away")
    func standardConfigurationKeepsTheShippedNumbers() {
        let standard = SpringboardFlyIn.Configuration.standard
        let expectedEyeDistance: CGFloat = 5082.2
        let expectedPerspective: CGFloat = -1 / 5082.2
        let expectedStartDepth: CGFloat = 5082.2 * 2 / 3
        let expectedExitDepth: CGFloat = 5082.2 / 2
        #expect(standard.startScale == 3)
        #expect(standard.spreadFactor == 0.7)
        #expect(standard.centerRaise == 16)
        #expect(standard.eyeDistance == expectedEyeDistance)
        #expect(standard.spreadResponse == 0.36)
        #expect(standard.spreadDampingRatio == 1)
        #expect(standard.depthResponse == 0.42)
        #expect(standard.depthResponseGrowth == 1 / 1.4)
        #expect(standard.depthDampingRatio == 0.82)
        #expect(standard.minimumExitDepthResponse == 0.12)
        #expect(standard.referenceRadius == 666)
        #expect(standard.exitScale == 2)
        #expect(standard.entranceBlurRadius == 6)
        #expect(standard.exitBlurRadius == 10)
        #expect(SpringboardFlyIn.referenceScreenLongerSide == 1376)
        // The perspective, and the depths at which it draws an icon at its size, three times and twice it.
        #expect(standard.perspective == expectedPerspective)
        #expect(standard.depth(forScale: 1) == 0)
        #expect(abs(standard.depth(forScale: standard.startScale) - expectedStartDepth) < 1e-9)
        #expect(abs(standard.depth(forScale: standard.exitScale) - expectedExitDepth) < 1e-9)
    }

    /// A configuration with every number changed from the standard one.
    private static let tunedConfiguration: SpringboardFlyIn.Configuration = {
        var configuration = SpringboardFlyIn.Configuration.standard
        configuration.startScale = 2
        configuration.spreadFactor = 0.5
        configuration.centerRaise = 40
        configuration.eyeDistance = 3000
        configuration.spreadResponse = 0.5
        configuration.spreadDampingRatio = 0.8
        configuration.depthResponse = 0.6
        configuration.depthResponseGrowth = 0.3
        configuration.depthDampingRatio = 0.7
        configuration.minimumExitDepthResponse = 0.45
        configuration.referenceRadius = 400
        configuration.exitScale = 4
        configuration.entranceBlurRadius = 3
        configuration.exitBlurRadius = 20
        return configuration
    }()

    /// Where an icon's spread starts and how fast its depth springs under `configuration`, worked out from
    /// the formulas rather than by ``SpringboardFlyIn``.
    private static func expectedFlight(
        of itemLayer: CALayer,
        configuration: SpringboardFlyIn.Configuration,
        isEntering: Bool
    ) throws -> (startTranslation: CGVector, depthResponse: CFTimeInterval) {
        let iconAreaBounds = try #require(itemLayer.superlayer).bounds
        let center = CGPoint(x: iconAreaBounds.midX, y: iconAreaBounds.midY + configuration.centerRaise)
        let radius = configuration.referenceRadius * max(screenSize.width, screenSize.height) / 1376
        let itemCenter = cellCenter(of: itemLayer)
        let offset = CGVector(dx: itemCenter.x - center.x, dy: itemCenter.y - center.y)
        let reach = min(hypot(offset.dx, offset.dy) / radius, 1)
        let responseChange = configuration.depthResponseGrowth * CFTimeInterval(reach * reach * reach)
        let depthResponse = isEntering
            ? configuration.depthResponse + responseChange
            : max(configuration.depthResponse - responseChange, configuration.minimumExitDepthResponse)
        return (CGVector(dx: offset.dx * configuration.spreadFactor, dy: offset.dy * configuration.spreadFactor), depthResponse)
    }

    /// A spring of `response` and `dampingRatio` let go at rest at `start` for `end`, integrated step by step:
    /// x″ = −ω²(x − end) − 2ζωx′ with ω = 2π / response, as Core Animation's mass 1, stiffness ω² and damping
    /// 2ζω have it.
    private static func integratedSpring(
        atTime time: CFTimeInterval,
        from start: Double,
        to end: Double,
        response: CFTimeInterval,
        dampingRatio: Double
    ) -> Double {
        let angularFrequency = 2 * Double.pi / response
        func acceleration(_ position: Double, _ velocity: Double) -> Double {
            -angularFrequency * angularFrequency * (position - end) - 2 * dampingRatio * angularFrequency * velocity
        }
        let stepCount = max(Int((time / 1e-4).rounded(.up)), 1)
        let step = time / Double(stepCount)
        var position = start
        var velocity = 0.0
        for _ in 0 ..< stepCount {
            let positionSlope1 = velocity
            let velocitySlope1 = acceleration(position, velocity)
            let positionSlope2 = velocity + velocitySlope1 * step / 2
            let velocitySlope2 = acceleration(position + positionSlope1 * step / 2, velocity + velocitySlope1 * step / 2)
            let positionSlope3 = velocity + velocitySlope2 * step / 2
            let velocitySlope3 = acceleration(position + positionSlope2 * step / 2, velocity + velocitySlope2 * step / 2)
            let positionSlope4 = velocity + velocitySlope3 * step
            let velocitySlope4 = acceleration(position + positionSlope3 * step, velocity + velocitySlope3 * step)
            position += step / 6 * (positionSlope1 + 2 * positionSlope2 + 2 * positionSlope3 + positionSlope4)
            velocity += step / 6 * (velocitySlope1 + 2 * velocitySlope2 + 2 * velocitySlope3 + velocitySlope4)
        }
        return position
    }

    @Test("the spread's curve is its spring's, critically damped or not", arguments: [1, 0.8, 0.3] as [CGFloat])
    func spreadCurveFollowsItsSpring(dampingRatio: CGFloat) {
        for time in stride(from: 0.0, through: 1.2, by: 0.05) {
            let drawn = SpringboardFlyIn.spread(atTime: time, from: 1, to: 0.2, response: 0.4, dampingRatio: dampingRatio)
            let integrated = Self.integratedSpring(atTime: time, from: 1, to: 0.2, response: 0.4, dampingRatio: Double(dampingRatio))
            #expect(abs(Double(drawn) - integrated) < 1e-6, "at \(time) s")
        }
    }

    @Test("a configuration of its own sets where the icons start, how deep, and every spring they fly in on")
    func entranceFollowsItsConfiguration() throws {
        let configuration = Self.tunedConfiguration
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer, flyInConfiguration: configuration)
        defer { interface.tearDown() }
        Self.commit(renderer)
        interface.animateEntrance(duration: 0.25, reducesMotion: false)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        #expect(pageGrid.itemLayers.count == 35)
        // Twice its size under an eye 3000 away.
        let expectedStartDepth: CGFloat = 1500
        for itemLayer in pageGrid.itemLayers {
            let expected = try Self.expectedFlight(of: itemLayer, configuration: configuration, isEntering: true)
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            let startTranslation = try #require((translation.fromValue as? NSValue)?.sizeValue)
            #expect(abs(startTranslation.width - expected.startTranslation.dx) < 1e-9)
            #expect(abs(startTranslation.height - expected.startTranslation.dy) < 1e-9)
            #expect((translation.toValue as? NSValue)?.sizeValue == .zero)
            Self.expectSpring(translation, response: 0.5, dampingRatio: 0.8)

            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(abs(try #require(depth.fromValue as? CGFloat) - expectedStartDepth) < 1e-9)
            #expect(depth.toValue as? CGFloat == 0)
            Self.expectSpring(depth, response: expected.depthResponse, dampingRatio: 0.7)
        }
        let iconAreaLayer = try #require(pageGrid.itemLayers.first?.superlayer)
        #expect(abs(iconAreaLayer.sublayerTransform.m34 - -1 / 3000) < 1e-15)
        #expect(Self.hasPerspective(iconAreaLayer) == false)

        let blur = try #require(Self.blurAnimation(of: pageGrid.gridLayer))
        #expect(blur.fromValue as? CGFloat == 3)
        #expect(blur.toValue as? CGFloat == 0)
        // The blur keeps the spread's pace but not its bounce.
        Self.expectSpring(blur, response: 0.5, dampingRatio: 1)
    }

    @Test("a configuration of its own sets how far and how fast the icons fly out, the blur they go to and the fade's curve")
    func exitFollowsItsConfiguration() throws {
        let configuration = Self.tunedConfiguration
        let (rootLayer, renderer) = try Self.makeCommittedRootLayer()
        let interface = Self.makeInterface(rootLayer: rootLayer, flyInConfiguration: configuration)
        defer { interface.tearDown() }
        Self.commit(renderer)
        interface.animateExit(duration: 0.25, reducesMotion: false) {}

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        // Four times its size under an eye 3000 away.
        let expectedExitDepth: CGFloat = 2250
        var clampedResponseCount = 0
        var growingResponseCount = 0
        for itemLayer in pageGrid.itemLayers {
            let expected = try Self.expectedFlight(of: itemLayer, configuration: configuration, isEntering: false)
            let translation = try #require(Self.translationAnimation(of: itemLayer))
            let endTranslation = try #require((translation.toValue as? NSValue)?.sizeValue)
            #expect(abs(endTranslation.width - expected.startTranslation.dx) < 1e-9)
            #expect(abs(endTranslation.height - expected.startTranslation.dy) < 1e-9)
            Self.expectSpring(translation, response: 0.5, dampingRatio: 0.8)

            let depth = try #require(Self.depthAnimation(of: itemLayer))
            #expect(depth.fromValue as? CGFloat == 0)
            #expect(abs(try #require(depth.toValue as? CGFloat) - expectedExitDepth) < 1e-9)
            Self.expectSpring(depth, response: expected.depthResponse, dampingRatio: 0.7)
            if expected.depthResponse == 0.45 {
                clampedResponseCount += 1
            } else {
                growingResponseCount += 1
            }
        }
        // Both sides of the minimum exit response are on the page.
        #expect(clampedResponseCount > 0)
        #expect(growingResponseCount > 0)

        let blur = try #require(Self.blurAnimation(of: pageGrid.gridLayer))
        #expect(blur.fromValue as? CGFloat == 0)
        #expect(blur.toValue as? CGFloat == 20)
        Self.expectSpring(blur, response: 0.5, dampingRatio: 1)

        // The page fades by the square of this spread spring — which overshoots, and the page is hidden
        // whenever the spread is past 0.
        let fade = try #require(Self.opacityAnimation(of: pageGrid.gridLayer))
        #expect(abs(fade.duration - SpringboardFlyIn.springAnimation(keyPath: "opacity", response: 0.5, dampingRatio: 0.8).settlingDuration) < 1e-9)
        let values = try #require(fade.values as? [CGFloat])
        let keyTimes = try #require(fade.keyTimes).map(\.doubleValue)
        #expect(values.count == keyTimes.count)
        #expect(values.first == 1)
        #expect(values.last == 0)
        for (value, keyTime) in zip(values, keyTimes).dropLast() {
            let spread = Self.integratedSpring(atTime: keyTime * fade.duration, from: 1, to: 0, response: 0.5, dampingRatio: 0.8)
            let shownSpread = min(max(spread, 0), 1)
            #expect(abs(Double(value) - shownSpread * shownSpread) < 1e-6, "at \(keyTime)")
        }
    }

    @Test("a pinch spreads the icons and blurs the page by the configuration's numbers")
    func pinchFollowsItsConfiguration() throws {
        let configuration = Self.tunedConfiguration
        let interface = Self.makeInterface(flyInConfiguration: configuration)
        defer { interface.tearDown() }

        interface.setVisibility(0.5, reducesMotion: false)

        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        for itemLayer in pageGrid.itemLayers {
            let expected = try Self.expectedFlight(of: itemLayer, configuration: configuration, isEntering: false)
            #expect(abs(itemLayer.transform.m41 - expected.startTranslation.dx * 0.5) < 1e-9)
            #expect(abs(itemLayer.transform.m42 - expected.startTranslation.dy * 0.5) < 1e-9)
            #expect(itemLayer.zPosition == 0)
        }
        #expect(Self.blurRadius(of: pageGrid.gridLayer) == 10)
        #expect(pageGrid.gridLayer.opacity == 0.25)
    }
}
