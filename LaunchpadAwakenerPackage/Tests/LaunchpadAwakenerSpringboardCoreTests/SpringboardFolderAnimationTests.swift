import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// Where an opening folder's pictures and titles start, and a closing one's end, as macOS 15.5's
/// `-[ECSBGroupLayer _minimizeItemLayers]` (`0x10004D93C`) and `_minimizePagerElements` (`0x10004D6BC`)
/// placed them. Expected values are worked out by hand from those functions: a 104-point folder icon's
/// thumbnail grid is 68 points square (an 84-point frosted square inset by 8), here with its bottom left
/// corner at (10, 20). With the glass option on, the panel's white gives way to glass that follows the same
/// implicit animations as the mask.
@Suite("Folder opening and closing")
@MainActor
struct SpringboardFolderAnimationTests {
    private static let thumbnailGridFrame = CGRect(x: 10, y: 20, width: 68, height: 68)

    @Test("the first nine pictures shrink onto 18-point thumbnails 22 points apart, from the top left")
    func firstNinePicturesLieOnTheThumbnails() {
        let iconFrames = SpringboardFolderPanel.minimizedIconFrames(count: 9, thumbnailGridFrame: Self.thumbnailGridFrame, columnCount: 7)

        #expect(iconFrames.count == 9)
        #expect(iconFrames[0] == CGRect(x: 12, y: 68, width: 18, height: 18))
        #expect(iconFrames[2] == CGRect(x: 56, y: 68, width: 18, height: 18))
        #expect(iconFrames[4] == CGRect(x: 34, y: 46, width: 18, height: 18))
        #expect(iconFrames[8] == CGRect(x: 56, y: 24, width: 18, height: 18))
    }

    @Test("the pictures after the ninth carry on past the thumbnails the way 15's loop did")
    func laterPicturesCarryOnPastTheThumbnails() {
        let iconFrames = SpringboardFolderPanel.minimizedIconFrames(count: 16, thumbnailGridFrame: Self.thumbnailGridFrame, columnCount: 7)

        // The tenth under the grid's first column, then the fourth column of the second row onwards, a
        // row of seven counted from the third cell.
        #expect(iconFrames[9] == CGRect(x: 12, y: 2, width: 18, height: 18))
        #expect(iconFrames[10] == CGRect(x: 78, y: 46, width: 18, height: 18))
        #expect(iconFrames[14] == CGRect(x: 166, y: 46, width: 18, height: 18))
        #expect(iconFrames[15] == CGRect(x: 12, y: 24, width: 18, height: 18))
    }

    @Test("a minimized title is centred under its picture, truncated toward zero, its top on the picture's bottom")
    func minimizedTitleSitsUnderItsPicture() {
        let leftTitleFrame = SpringboardFolderPanel.minimizedLabelFrame(under: CGRect(x: 12, y: 68, width: 18, height: 18), labelSize: CGSize(width: 73, height: 16))
        let rightTitleFrame = SpringboardFolderPanel.minimizedLabelFrame(under: CGRect(x: 78, y: 46, width: 18, height: 18), labelSize: CGSize(width: 61, height: 16))

        #expect(leftTitleFrame == CGRect(x: -15, y: 52, width: 73, height: 16))
        #expect(rightTitleFrame == CGRect(x: 56, y: 30, width: 61, height: 16))
    }

    @Test("the folder's title starts and ends centred over the folder's cell, resting on its top")
    func folderTitleRestsOnTheCell() {
        let titleFrame = SpringboardFolderPanel.titleFrameOverFolder(cellRect: CGRect(x: 100, y: 600, width: 193, height: 169), titleSize: CGSize(width: 120, height: 34))

        #expect(titleFrame == CGRect(x: 136.5, y: 769, width: 120, height: 34))
    }

    // MARK: - The panel's glass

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
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 501), applications: (502 ..< 506).map { application($0) }),
        ]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(
            identifier: LaunchpadItemIdentifier(rowIdentifier: 1),
            items: [.application(application(100)), .folder(folder), .application(application(101))]
        ),
    ])

    /// Every option but the iOS folders: macOS 15's full-width panel, of glass.
    private static let glassStyle: SpringboardStyle = [.iOSOpeningAnimation, .glass, .iOSBadges]

    private static func makeInterface(
        style: SpringboardStyle,
        position: SpringboardPosition = .firstPage,
        rootLayer: CALayer = CALayer()
    ) -> SpringboardInterface {
        SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, style: style, backgroundStyle: nil, position: position, applyEdit: { _ in })
    }

    /// A root layer drawn by an off-screen renderer whose time stands still: once committed, its layers keep
    /// their implicit animations, and their presentation copies move as `timeOffset` is moved by hand.
    private static func makeStillCommittedRootLayer() throws -> (rootLayer: CALayer, renderer: CARenderer) {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        rootLayer.speed = 0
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

    private static func openFolder(in interface: SpringboardInterface) throws -> (panel: SpringboardFolderPanel, folderItemLayer: SpringboardItemLayer) {
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardFolderPanel)
        return (panel, folderItemLayer)
    }

    /// The folder icon's plate, in the folder layer, with the springboard at full size: its 0.95 scale while the
    /// panel is open is left out, as the panel leaves it out.
    private static func plateFrame(of folderItemLayer: SpringboardItemLayer, in interface: SpringboardInterface, panel: SpringboardFolderPanel) -> CGRect {
        let springboardLayer = interface.springboardLayer
        let springboardOrigin = CGPoint(
            x: springboardLayer.position.x - springboardLayer.bounds.width * springboardLayer.anchorPoint.x,
            y: springboardLayer.position.y - springboardLayer.bounds.height * springboardLayer.anchorPoint.y
        )
        return folderItemLayer.convert(folderItemLayer.folderBackdropFrame, to: springboardLayer)
            .offsetBy(dx: springboardOrigin.x - panel.folderLayer.frame.minX, dy: springboardOrigin.y - panel.folderLayer.frame.minY)
    }

    /// Where the panel's mask shows, in the folder layer.
    private static func shownMaskFrame(of panel: SpringboardFolderPanel) throws -> CGRect {
        try #require(panel.maskLayer.presentation()).frame
    }

    /// Where the glass's shape shows, in the folder layer: its element, inside the backdrop, as drawn.
    private static func shownGlassShapeFrame(of panel: SpringboardFolderPanel) throws -> CGRect {
        let glassLayer = try #require(panel.glassLayer)
        let shapeLayer: CALayer = try #require(glassLayer.elementLayer)
        let shownShapeLayer = try #require(shapeLayer.presentation(), "The glass's shape has no presentation")
        let shownFolderLayer = try #require(panel.folderLayer.presentation())
        return shownShapeLayer.convert(shownShapeLayer.bounds, to: shownFolderLayer)
    }

    private static func isClose(_ first: CGRect, _ second: CGRect, tolerance: CGFloat = 0.5) -> Bool {
        abs(first.minX - second.minX) <= tolerance && abs(first.minY - second.minY) <= tolerance
            && abs(first.width - second.width) <= tolerance && abs(first.height - second.height) <= tolerance
    }

    /// Whether `rect` lies strictly between `smaller` and `larger` in size.
    private static func isBetween(_ rect: CGRect, _ smaller: CGRect, _ larger: CGRect) -> Bool {
        rect.width > smaller.width + 1 && rect.width < larger.width - 1 && rect.height > smaller.height + 1 && rect.height < larger.height - 1
    }

    @Test("with the glass on, macOS 15's panel is glass in the iOS panel's backdrop group, shaped as the panel, its white left out")
    func launchpad15PanelUsesGlassWhenGlassIsOn() throws {
        let interface = Self.makeInterface(style: Self.glassStyle)
        defer { interface.tearDown() }
        let (panel, _) = try Self.openFolder(in: interface)
        let glassLayer = try #require(panel.glassLayer)

        #expect(glassLayer.isGlass)
        #expect(glassLayer.glassUnavailableReason == nil)
        #expect(glassLayer.groupName == SpringboardIOSFolderPanel.glassGroupName)
        #expect(glassLayer.frame == panel.folderLayer.bounds)
        #expect(glassLayer.shapeFrame == panel.folderMetrics.panelFrame)
        #expect(glassLayer.shapeCornerRadius == SpringboardFolderMetrics.panelCornerRadius)
        #expect(panel.tintLayer.superlayer == nil)

        // Shown open at once, for a springboard reopening with the folder open: the same glass, at rest.
        let position = SpringboardPosition(
            mainPageIndex: 0,
            openFolder: SpringboardPosition.OpenFolder(identifier: Self.folder.identifier, pageIndex: 0, pageStyle: Self.glassStyle)
        )
        let reopenedInterface = Self.makeInterface(style: Self.glassStyle, position: position)
        defer { reopenedInterface.tearDown() }
        let reopenedPanel = try #require(reopenedInterface.folderPanel as? SpringboardFolderPanel)
        let reopenedGlassLayer = try #require(reopenedPanel.glassLayer)
        #expect(reopenedGlassLayer.shapeFrame == reopenedPanel.folderMetrics.panelFrame)
        #expect(reopenedGlassLayer.shapeCornerRadius == SpringboardFolderMetrics.panelCornerRadius)
    }

    @Test("with the glass off, macOS 15's panel keeps its white, whatever else is on", arguments: [SpringboardStyle.launchpad15, [.iOSOpeningAnimation, .iOSBadges]])
    func launchpad15PanelKeepsWhiteTintWhenGlassIsOff(style: SpringboardStyle) throws {
        let interface = Self.makeInterface(style: style)
        defer { interface.tearDown() }
        let (panel, _) = try Self.openFolder(in: interface)

        #expect(panel.glassLayer == nil)
        #expect(panel.tintLayer.superlayer === panel.maskContainerLayer)
        #expect(panel.tintLayer.backgroundColor == SpringboardItemLayer.folderBackdropColor)
        #expect(panel.tintLayer.frame == panel.folderMetrics.panelFrame)
        #expect(panel.folderLayer.sublayers?.contains { $0 is SpringboardGlassLayer } == false)
    }

    @Test("the glass lies under the masked pages, outside the mask, so that its rim and highlight are not clipped")
    func launchpad15PanelGlassSitsOutsideTheMask() throws {
        let interface = Self.makeInterface(style: Self.glassStyle)
        defer { interface.tearDown() }
        let (panel, _) = try Self.openFolder(in: interface)
        let glassLayer = try #require(panel.glassLayer)
        let folderSublayers = try #require(panel.folderLayer.sublayers)
        let glassIndex = try #require(folderSublayers.firstIndex { $0 === glassLayer })
        let maskedIndex = try #require(folderSublayers.firstIndex { $0 === panel.maskContainerLayer })

        #expect(glassLayer.superlayer === panel.folderLayer)
        #expect(glassIndex < maskedIndex)
        #expect(panel.maskContainerLayer.mask === panel.maskLayer)
        #expect(glassLayer.mask == nil)
        #expect(!glassLayer.masksToBounds)
        #expect(panel.folderLayer.mask == nil)
        #expect(!panel.folderLayer.masksToBounds)
    }

    @Test("the glass grows out of the plate to the panel in the mask's transaction, lying on the mask at every instant")
    func launchpad15PanelGlassGrowsFromPlateInTheSameTransactionAsTheMask() throws {
        let (rootLayer, renderer) = try Self.makeStillCommittedRootLayer()
        let interface = Self.makeInterface(style: Self.glassStyle, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        Self.commit(renderer)
        let startTime = rootLayer.timeOffset
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface, panel: panel)
        let panelFrame = panel.folderMetrics.panelFrame
        try #require(try #require(panel.glassLayer).isGlass)

        let glassAtStart = try Self.shownGlassShapeFrame(of: panel)
        #expect(Self.isClose(glassAtStart, plateFrame), "At the start the glass shows at \(glassAtStart), the plate at \(plateFrame)")
        #expect(Self.isClose(glassAtStart, try Self.shownMaskFrame(of: panel)))
        for instant in [0.05, 0.12, 0.2] {
            rootLayer.timeOffset = startTime + instant
            Self.commit(renderer)
            let glassFrame = try Self.shownGlassShapeFrame(of: panel)
            let maskFrame = try Self.shownMaskFrame(of: panel)
            #expect(Self.isClose(glassFrame, maskFrame), "At \(instant) s the glass shows at \(glassFrame), the mask at \(maskFrame)")
            #expect(Self.isBetween(glassFrame, plateFrame, panelFrame), "At \(instant) s the glass shows at \(glassFrame)")
        }
        rootLayer.timeOffset = startTime + SpringboardFolderPanel.animationDuration + 0.05
        Self.commit(renderer)
        #expect(Self.isClose(try Self.shownGlassShapeFrame(of: panel), panelFrame))
        let glassLayer = try #require(panel.glassLayer)
        let shownCornerRadius = try #require(glassLayer.elementLayer?.presentation()).cornerRadius
        #expect(abs(shownCornerRadius - SpringboardFolderMetrics.panelCornerRadius) < 0.5)
    }

    @Test("a close while the panel still opens turns the glass back from where it shows, with the mask")
    func launchpad15PanelGlassTurnsBackWithACloseWhileOpening() throws {
        let (rootLayer, renderer) = try Self.makeStillCommittedRootLayer()
        let interface = Self.makeInterface(style: Self.glassStyle, rootLayer: rootLayer)
        defer { interface.tearDown() }
        Self.commit(renderer)
        let (panel, folderItemLayer) = try Self.openFolder(in: interface)
        Self.commit(renderer)
        rootLayer.timeOffset += 0.08
        Self.commit(renderer)
        try #require(interface.isAnimatingFolder)
        let plateFrame = Self.plateFrame(of: folderItemLayer, in: interface, panel: panel)
        let panelFrame = panel.folderMetrics.panelFrame
        let glassBeforeClose = try Self.shownGlassShapeFrame(of: panel)
        try #require(Self.isBetween(glassBeforeClose, plateFrame, panelFrame))

        interface.closeFolder()
        Self.commit(renderer)

        // No jump: the close starts from what showed.
        let glassAtClose = try Self.shownGlassShapeFrame(of: panel)
        #expect(Self.isClose(glassAtClose, glassBeforeClose), "Before the close the glass showed at \(glassBeforeClose), after it at \(glassAtClose)")
        let closeStartTime = rootLayer.timeOffset
        rootLayer.timeOffset = closeStartTime + 0.1
        Self.commit(renderer)
        let glassFrame = try Self.shownGlassShapeFrame(of: panel)
        let maskFrame = try Self.shownMaskFrame(of: panel)
        #expect(Self.isClose(glassFrame, maskFrame), "The glass shows at \(glassFrame), the mask at \(maskFrame)")
        #expect(glassFrame.width < glassAtClose.width - 1 && glassFrame.width > plateFrame.width + 1)
    }
}
