import CoreGraphics
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// What the screen shows while the iOS style flies out: drawn off screen frame by frame at a fixed clock.
@Suite("The iOS fly-out on screen")
@MainActor
struct SpringboardFlyOutVisibilityTests {
    private static let screenSize = CGSize(width: 1470, height: 956)
    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(screenSize: screenSize, dockOrientation: .bottom, dockThickness: 79, notchHeight: 0, rowCount: 5, columnCount: 7, zoomStyle: 0, labelLineHeight: 16)
    )

    private static func application(_ rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier), title: "Application \(rowIdentifier)", bundleIdentifier: "com.example.application\(rowIdentifier)", bookmarkData: nil, legacyIconPNGData: nil)
    }

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: (100 ..< 135).map { .application(application($0)) }),
    ])

    /// The distance from the icons' plane to the eye that the perspective puts there.
    private static let eyeDistance: CGFloat = 5082.2

    /// An off-screen frame of the whole screen; the share of it where a red icon image shows.
    @MainActor
    private final class Screen {
        let rootLayer = CALayer()
        let renderer: CARenderer
        let texture: MTLTexture
        let width = Int(SpringboardFlyOutVisibilityTests.screenSize.width)
        let height = Int(SpringboardFlyOutVisibilityTests.screenSize.height)

        init() throws {
            rootLayer.frame = CGRect(origin: .zero, size: SpringboardFlyOutVisibilityTests.screenSize)
            let device = try #require(MTLCreateSystemDefaultDevice())
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            texture = try #require(device.makeTexture(descriptor: descriptor))
            renderer = CARenderer(mtlTexture: texture, options: nil)
            renderer.layer = rootLayer
            renderer.bounds = rootLayer.bounds
            // Every frame overwrites the whole texture.
            let black = CALayer()
            black.frame = rootLayer.bounds
            black.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
            rootLayer.addSublayer(black)
        }

        /// Stops the clock at `time` and draws a frame; returns the share of pixels showing an icon.
        func draw(atTime time: CFTimeInterval) -> Double {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            rootLayer.speed = 0
            rootLayer.timeOffset = time
            CATransaction.commit()
            CATransaction.flush()
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            var iconPixels = 0
            var sampledPixels = 0
            for pixelStart in stride(from: 0, to: bytes.count, by: 4 * 7) {
                sampledPixels += 1
                // Blue background, red icons: red shows only where an icon is drawn.
                if bytes[pixelStart + 2] > 8 {
                    iconPixels += 1
                }
            }
            return Double(iconPixels) / Double(sampledPixels)
        }
    }

    @Test(
        "flying out, the icons stay in front of the eye and on screen while they fly, not gone within a tenth of a second, whether or not the other iOS options are on",
        arguments: [SpringboardStyle.ios, [.iOSOpeningAnimation]]
    )
    func keepsIconsOnScreenWhileFlyingOut(style: SpringboardStyle) throws {
        let screen = try Screen()
        let interface = SpringboardInterface(layout: Self.layout, metrics: Self.metrics, scale: 1, rootLayer: screen.rootLayer, style: style, backgroundStyle: nil, position: .firstPage, applyEdit: { _ in })
        defer { interface.tearDown() }
        let pageGrid = try #require(interface.mainPages.currentPageGrid)
        let iconContext = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        iconContext.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        iconContext.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let iconImage = try #require(iconContext.makeImage())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let background = CALayer()
        background.frame = interface.containerLayer.bounds
        background.backgroundColor = CGColor(red: 0, green: 0, blue: 1, alpha: 1)
        interface.containerLayer.insertSublayer(background, at: 0)
        for itemLayer in pageGrid.itemLayers {
            itemLayer.imageLayer.contents = iconImage
        }
        CATransaction.commit()
        interface.setVisibility(1, reducesMotion: false)
        let shownIconShare = screen.draw(atTime: 100)
        #expect(shownIconShare > 0.05)

        interface.scheduleExitFinish = { _, _ in }
        interface.animateExit(duration: 0.25, reducesMotion: false) {}
        _ = screen.draw(atTime: 100)

        for elapsed in [0.05, 0.1] {
            let iconShare = screen.draw(atTime: 100 + elapsed)
            let depths = pageGrid.itemLayers.map { ($0.presentation() ?? $0).zPosition }
            let iconsBehindEye = depths.count { $0 >= Self.eyeDistance }
            #expect(iconsBehindEye == 0, "\(iconsBehindEye) of \(depths.count) icons have flown past the eye \(elapsed) s in, with icons on \(iconShare) of the screen")
            #expect(iconShare > 0.01, "the icons cover only \(iconShare) of the screen \(elapsed) s in, with \(iconsBehindEye) of \(depths.count) icons behind the eye")
        }
    }
}
