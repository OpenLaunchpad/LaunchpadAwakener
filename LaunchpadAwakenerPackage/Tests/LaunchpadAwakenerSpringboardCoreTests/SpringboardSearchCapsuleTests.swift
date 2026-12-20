import CoreGraphics
import CoreText
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// The search field with the glass option on: a small glass capsule holding the loupe and "Search" until it is
/// clicked into or typed in, when it widens to macOS 15's 250 points. With the glass off it is macOS 15's
/// textured field, whatever the other options are.
@Suite("The search capsule")
@MainActor
struct SpringboardSearchCapsuleTests {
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

    private static func makeInterface(style: SpringboardStyle = .ios, rootLayer: CALayer = CALayer()) -> SpringboardInterface {
        SpringboardInterface(layout: .empty, metrics: metrics, scale: 2, rootLayer: rootLayer, style: style, backgroundStyle: nil, applyEdit: { _ in })
    }

    private static func capsule(of interface: SpringboardInterface) throws -> SpringboardSearchCapsuleLayer {
        try #require(interface.searchFieldLayer as? SpringboardSearchCapsuleLayer)
    }

    private static var placeholderWidth: CGFloat {
        SpringboardTypography.width(of: SpringboardStrings.search, in: SpringboardTypography.searchCapsulePlaceholderFont)
    }

    /// `rect`, a rectangle in the springboard layer, in the container: where presses land.
    private static func containerPoint(atCenterOf rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + metrics.springboardFrame.minX, y: rect.midY + metrics.springboardFrame.minY)
    }

    private static func click(at containerPoint: CGPoint, in interface: SpringboardInterface) {
        _ = interface.handleMouseDown(at: containerPoint, timestamp: 1)
        _ = interface.handleMouseUp(at: containerPoint, timestamp: 2)
    }

    private static func type(_ characters: String, keyCode: Int64 = 0, into interface: SpringboardInterface) {
        _ = interface.handleKeyDown(keyCode: keyCode, characters: characters, modifierFlags: [])
    }

    /// The glass's shape, in the springboard layer.
    private static func glassShapeFrame(of capsule: SpringboardSearchCapsuleLayer) -> CGRect {
        capsule.layoutIfNeeded()
        return capsule.glassLayer.convert(capsule.glassLayer.shapeFrame, to: capsule.superlayer)
    }

    // MARK: - Collapsed

    @Test("collapsed, the capsule is 30 high and as wide as the loupe, 3 points, the word and 11.5 on each side, centred where 15's field is")
    func sizesCollapsedCapsuleFromTextAndLoupe() throws {
        let expectedWidth: CGFloat = 12 + 3 + 40 + 23
        #expect(SpringboardMetrics.searchCapsuleCollapsedWidth(placeholderWidth: 40) == expectedWidth)

        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)
        let collapsedFrame = Self.glassShapeFrame(of: capsule)
        let fieldFrame = Self.metrics.searchFieldFrame

        #expect(collapsedFrame.height == 30)
        #expect(collapsedFrame.width == 12 + 3 + Self.placeholderWidth + 23)
        #expect(collapsedFrame.midX == fieldFrame.midX)
        #expect(collapsedFrame.midY == fieldFrame.midY)
        #expect(collapsedFrame == Self.metrics.searchCapsuleCollapsedFrame(placeholderWidth: Self.placeholderWidth))
        #expect(capsule.glassLayer.shapeCornerRadius == 15)
        #expect(!capsule.isExpanded)

        // The loupe 11.5 in from the left, the word 3 after it, both centred on the capsule's height.
        let loupeFrame = capsule.convert(capsule.loupeLayer.frame, to: capsule.superlayer)
        let placeholderFrame = capsule.convert(capsule.placeholderLayer.frame, to: capsule.superlayer)
        #expect(loupeFrame.minX == collapsedFrame.minX + 11.5)
        #expect(loupeFrame.size == CGSize(width: 12, height: 12))
        #expect(loupeFrame.midY == collapsedFrame.midY)
        #expect(placeholderFrame.minX == loupeFrame.maxX + 3)
        #expect(placeholderFrame.midY == collapsedFrame.midY)
        #expect(capsule.placeholderLayer.string as? String == SpringboardStrings.search)
        #expect(capsule.placeholderLayer.fontSize == 12)
        let placeholderFont = try #require(capsule.placeholderLayer.font)
        #expect(CFEqual(placeholderFont, SpringboardTypography.systemFont(size: 12, weight: SpringboardTypography.mediumWeight)))

        // A press beside the collapsed capsule, where the expanded one would reach, is not the field's.
        let besideCapsule = CGRect(x: collapsedFrame.maxX + 10, y: collapsedFrame.minY, width: 4, height: 30)
        Self.click(at: Self.containerPoint(atCenterOf: besideCapsule), in: interface)
        #expect(!capsule.hasFocus)
        #expect(!capsule.isExpanded)
    }

    // MARK: - Expanding

    @Test("a click into the capsule widens it to 250 points in a quarter of a second, the loupe moving to the left")
    func expandsToSearchFieldWidthWhenFocused() throws {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: Self.metrics.input.screenSize)
        let interface = Self.makeInterface(rootLayer: rootLayer)
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)
        let collapsedFrame = Self.glassShapeFrame(of: capsule)
        let renderer = try Self.makeRenderer(committing: rootLayer)
        _ = renderer

        Self.click(at: Self.containerPoint(atCenterOf: collapsedFrame), in: interface)
        let expandedFrame = Self.glassShapeFrame(of: capsule)
        CATransaction.flush()

        #expect(capsule.hasFocus)
        #expect(capsule.isExpanded)
        #expect(expandedFrame == Self.metrics.searchCapsuleExpandedFrame)
        #expect(expandedFrame.size == CGSize(width: 250, height: 30))
        #expect(expandedFrame.midX == collapsedFrame.midX)
        #expect(expandedFrame.midY == collapsedFrame.midY)
        let loupeFrame = capsule.convert(capsule.loupeLayer.frame, to: capsule.superlayer)
        #expect(loupeFrame.minX == expandedFrame.minX + 11.5)
        let animation = try #require(capsule.glassLayer.backdropLayer.animation(forKey: "bounds"))
        #expect(animation.duration == 0.25)
        let loupeAnimation = try #require(capsule.loupeLayer.animation(forKey: "position"))
        #expect(loupeAnimation.duration == 0.25)

        // Once it is wide, a press where only the wide capsule reaches is the field's too.
        let wideOnly = CGRect(x: expandedFrame.maxX - 30, y: expandedFrame.minY, width: 4, height: 30)
        #expect(!collapsedFrame.intersects(wideOnly))
        Self.type("a", into: interface)
        Self.type("\t", keyCode: SpringboardKeyCode.tab, into: interface)
        #expect(!capsule.hasFocus)
        #expect(capsule.isExpanded)
        Self.click(at: Self.containerPoint(atCenterOf: wideOnly), in: interface)
        #expect(capsule.hasFocus)
    }

    @Test("typing with nothing clicked widens the capsule and types there")
    func expandsWhenTypingStartsAnywhere() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)

        Self.type("s", into: interface)

        #expect(capsule.isExpanded)
        #expect(Self.glassShapeFrame(of: capsule) == Self.metrics.searchCapsuleExpandedFrame)
        #expect(interface.searchFieldEditing.text == "s")
    }

    @Test("composing in an input method widens the capsule")
    func expandsWhileComposing() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)

        interface.inputMethodSetMarkedText("ri", selectedUTF16Range: NSRange(location: 2, length: 0))

        #expect(capsule.isExpanded)
    }

    // MARK: - Collapsing

    @Test("the capsule narrows again only once it is both empty and without the focus")
    func collapsesWhenClearedAndUnfocused() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)
        let collapsedFrame = Self.metrics.searchCapsuleCollapsedFrame(placeholderWidth: Self.placeholderWidth)

        // Focused and empty, then empty without the focus.
        Self.click(at: Self.containerPoint(atCenterOf: collapsedFrame), in: interface)
        #expect(capsule.isExpanded)
        Self.type("\t", keyCode: SpringboardKeyCode.tab, into: interface)
        #expect(!capsule.isExpanded)
        #expect(Self.glassShapeFrame(of: capsule) == collapsedFrame)

        // Text without the focus keeps it wide; clearing it then narrows it.
        Self.type("a", into: interface)
        Self.type("\t", keyCode: SpringboardKeyCode.tab, into: interface)
        #expect(!capsule.hasFocus)
        #expect(capsule.isExpanded)
        interface.clearSearch()
        #expect(!capsule.isExpanded)
        #expect(Self.glassShapeFrame(of: capsule) == collapsedFrame)

        // Cleared while it has the focus, it stays wide for the next word.
        Self.type("b", into: interface)
        interface.clearSearch()
        #expect(capsule.hasFocus)
        #expect(capsule.isExpanded)
    }

    // MARK: - The hosted field

    @Test("the helper's field takes the text area of the wide capsule, even while the capsule is narrow")
    func hostsTextFieldAtExpandedGeometry() throws {
        let interface = Self.makeInterface()
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)
        let expandedFrame = Self.metrics.searchCapsuleExpandedFrame

        // In the container: after the loupe, before the clear button, 15's 25-point text area centred on the capsule.
        let textArea = interface.searchFieldTextAreaFrame
        let expandedInContainer = expandedFrame.offsetBy(dx: Self.metrics.springboardFrame.minX, dy: Self.metrics.springboardFrame.minY)
        #expect(textArea == SpringboardSearchCapsuleLayer.hostedTextAreaFrame(inCapsuleFrame: expandedInContainer))
        #expect(textArea.minX == expandedInContainer.minX + 26)
        #expect(textArea.size == CGSize(width: 200, height: 25))
        #expect(textArea.midY == expandedInContainer.midY)

        // The hosted layer goes where that area is in the capsule, collapsed or not.
        #expect(!capsule.isExpanded)
        let hostLayer = CALayer()
        interface.hostSearchField(in: hostLayer)
        capsule.layoutIfNeeded()
        let hostedFrame = capsule.convert(hostLayer.frame, to: capsule.superlayer)
        #expect(hostedFrame == textArea.offsetBy(dx: -Self.metrics.springboardFrame.minX, dy: -Self.metrics.springboardFrame.minY))
    }

    // MARK: - macOS 15's style

    @Test("macOS 15's style keeps its 250 × 25 textured field, laid out as before")
    func keepsLaunchpad15FieldInDefaultStyle() throws {
        let interface = Self.makeInterface(style: .launchpad15)
        defer { interface.tearDown() }
        let fieldLayer = interface.searchFieldLayer

        #expect(Swift.type(of: fieldLayer) == SpringboardSearchFieldLayer.self)
        #expect(fieldLayer.frame == Self.metrics.searchFieldFrame)
        #expect(fieldLayer.frame.size == CGSize(width: 250, height: 25))
        #expect(fieldLayer.sublayers?.contains { $0 is SpringboardGlassLayer } == false)
        #expect(interface.searchFieldTextAreaFrame == SpringboardSearchFieldLayer.hostedTextAreaFrame(
            inFieldFrame: Self.metrics.searchFieldFrame.offsetBy(dx: Self.metrics.springboardFrame.minX, dy: Self.metrics.springboardFrame.minY)
        ))

        // Inactive: the loupe and the placeholder centred together, as 15's `-[ECTextInputLayer layout]` had them.
        fieldLayer.layoutIfNeeded()
        let placeholderWidth = SpringboardTypography.width(of: SpringboardStrings.search, in: SpringboardTypography.searchFont)
        let textHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.searchFont)
        let placeholderX = 250 / 2 - placeholderWidth / 2 + 12
        #expect(fieldLayer.placeholderLayer.frame == CGRect(x: placeholderX, y: 4, width: placeholderWidth + 2, height: textHeight))
        #expect(fieldLayer.loupeLayer.frame == CGRect(x: placeholderX - 20, y: 7, width: 12, height: 12))
        #expect(fieldLayer.placeholderLayer.fontSize == 16)

        // Active: the loupe at 7, the text area from 26.
        Self.type("a", into: interface)
        fieldLayer.layoutIfNeeded()
        #expect(fieldLayer.loupeLayer.frame == CGRect(x: 7, y: 7, width: 12, height: 12))
        #expect(fieldLayer.placeholderLayer.frame == CGRect(x: 27, y: 4, width: 198, height: textHeight))
        #expect(fieldLayer.clippingLayer.frame == CGRect(x: 26, y: 3, width: 200, height: 19))
        #expect(fieldLayer.clearButtonLayer.frame == CGRect(x: 230, y: 6, width: 14, height: 14))

        // Typing in 15's field never resizes it, and a click where only it reaches is the field's.
        Self.type("\t", keyCode: SpringboardKeyCode.tab, into: interface)
        interface.clearSearch()
        let fieldEdge = CGRect(x: Self.metrics.searchFieldFrame.maxX - 6, y: Self.metrics.searchFieldFrame.minY, width: 4, height: 25)
        Self.click(at: Self.containerPoint(atCenterOf: fieldEdge), in: interface)
        #expect(fieldLayer.hasFocus)
        #expect(fieldLayer.frame == Self.metrics.searchFieldFrame)
    }

    // MARK: - Only the glass decides

    /// Every option but the glass.
    private static let everythingButGlass: SpringboardStyle = [.iOSOpeningAnimation, .iOSFolders, .iOSBadges]

    @Test("the search field is the capsule whenever the glass is on, whatever else is", arguments: [SpringboardStyle.glass, .ios, [.glass, .iOSFolders]])
    func searchFieldIsCapsuleOnlyWhenGlassIsOn(style: SpringboardStyle) throws {
        let interface = Self.makeInterface(style: style)
        defer { interface.tearDown() }
        let capsule = try Self.capsule(of: interface)

        #expect(capsule.frame == Self.metrics.searchCapsuleExpandedFrame)
        #expect(Self.glassShapeFrame(of: capsule) == Self.metrics.searchCapsuleCollapsedFrame(placeholderWidth: Self.placeholderWidth))
        #expect(interface.searchFieldDescription.hasPrefix("search capsule collapsed"))

        // A press beside the collapsed capsule, inside 15's field, is not the field's.
        let collapsedFrame = Self.metrics.searchCapsuleCollapsedFrame(placeholderWidth: Self.placeholderWidth)
        let besideCapsule = CGRect(x: collapsedFrame.maxX + 10, y: collapsedFrame.minY, width: 4, height: 25)
        Self.click(at: Self.containerPoint(atCenterOf: besideCapsule), in: interface)
        #expect(!capsule.hasFocus)
    }

    @Test("with the glass off the search field is macOS 15's, whatever else is on", arguments: [[.iOSOpeningAnimation, .iOSFolders, .iOSBadges], [.iOSFolders], [.iOSOpeningAnimation, .iOSBadges]] as [SpringboardStyle])
    func searchFieldIsLaunchpad15FieldWhenGlassIsOffWhateverElseIsOn(style: SpringboardStyle) throws {
        let interface = Self.makeInterface(style: style)
        defer { interface.tearDown() }
        let fieldLayer = interface.searchFieldLayer

        #expect(Swift.type(of: fieldLayer) == SpringboardSearchFieldLayer.self)
        #expect(fieldLayer.frame == Self.metrics.searchFieldFrame)
        #expect(fieldLayer.sublayers?.contains { $0 is SpringboardGlassLayer } == false)
        #expect(interface.searchFieldDescription == "search field \(NSStringFromRect(Self.metrics.searchFieldFrame)), macOS 15's")

        // The whole of 15's field takes a press, out to where a collapsed capsule never reaches.
        let fieldEdge = CGRect(x: Self.metrics.searchFieldFrame.maxX - 6, y: Self.metrics.searchFieldFrame.minY, width: 4, height: 25)
        Self.click(at: Self.containerPoint(atCenterOf: fieldEdge), in: interface)
        #expect(fieldLayer.hasFocus)
        #expect(fieldLayer.frame == Self.metrics.searchFieldFrame)
    }

    @Test("the helper's field takes the text area of the field shown, and its text lands in that field: the wide capsule's with the glass, 15's without")
    func hostsSearchTextAtTheGeometryOfTheFieldShown() throws {
        let springboardOrigin = Self.metrics.springboardFrame.origin
        let glassInterface = Self.makeInterface(style: .glass)
        defer { glassInterface.tearDown() }
        let expandedInContainer = Self.metrics.searchCapsuleExpandedFrame.offsetBy(dx: springboardOrigin.x, dy: springboardOrigin.y)
        #expect(glassInterface.searchFieldTextAreaFrame == SpringboardSearchCapsuleLayer.hostedTextAreaFrame(inCapsuleFrame: expandedInContainer))

        let plainInterface = Self.makeInterface(style: Self.everythingButGlass)
        defer { plainInterface.tearDown() }
        let fieldInContainer = Self.metrics.searchFieldFrame.offsetBy(dx: springboardOrigin.x, dy: springboardOrigin.y)
        #expect(plainInterface.searchFieldTextAreaFrame == SpringboardSearchFieldLayer.hostedTextAreaFrame(inFieldFrame: fieldInContainer))

        // The hosted text goes into the field shown, where the helper's field is.
        for (interface, isCapsule) in [(glassInterface, true), (plainInterface, false)] {
            let fieldLayer = interface.searchFieldLayer
            #expect((fieldLayer is SpringboardSearchCapsuleLayer) == isCapsule)
            let hostLayer = CALayer()
            interface.hostSearchField(in: hostLayer)
            fieldLayer.layoutIfNeeded()
            var ancestorLayer = hostLayer.superlayer
            while let currentLayer = ancestorLayer, currentLayer !== fieldLayer {
                ancestorLayer = currentLayer.superlayer
            }
            #expect(ancestorLayer === fieldLayer)
            let hostedFrame = fieldLayer.convert(hostLayer.frame, from: hostLayer.superlayer)
                .offsetBy(dx: fieldLayer.frame.minX + springboardOrigin.x, dy: fieldLayer.frame.minY + springboardOrigin.y)
            #expect(hostedFrame == interface.searchFieldTextAreaFrame)
        }
    }

    // MARK: - Rendering

    /// Hands `layer` to a renderer drawing off screen and commits it, so that its layers animate as ones on
    /// screen do.
    private static func makeRenderer(committing layer: CALayer) throws -> CARenderer {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))
        let renderer = CARenderer(mtlTexture: texture, options: nil)
        renderer.layer = layer
        renderer.bounds = layer.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        return renderer
    }
}
