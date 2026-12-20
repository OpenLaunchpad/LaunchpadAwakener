import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import Metal
import QuartzCore
import Testing

/// The glass both hosts draw with: `NSGlassEffectView`'s recipe built from QuartzCore's own classes, inside
/// the springboard's layer tree. The parameter tables are checked against numbers read off
/// `NSGlassEffectView` on 27.2.1 and 26.6.2; the layers are drawn off screen by Core Animation.
@Suite("Glass")
@MainActor
struct SpringboardGlassLayerTests {
    private static let groupName = "launchpad-test-glass"

    private static func makeGlassLayer(
        appearance: SpringboardGlassLayer.Appearance = .light,
        components: SpringboardGlassLayer.Components = .system,
        shapeFrame: CGRect = CGRect(x: 100, y: 80, width: 150, height: 120),
        cornerRadius: CGFloat = 36
    ) -> SpringboardGlassLayer {
        let glassLayer = SpringboardGlassLayer(appearance: appearance, groupName: groupName, components: components)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.frame = CGRect(x: 0, y: 0, width: GlassCanvas.width, height: GlassCanvas.height)
        glassLayer.shapeFrame = shapeFrame
        glassLayer.shapeCornerRadius = cornerRadius
        CATransaction.commit()
        return glassLayer
    }

    private static func filterInput(_ name: String, of glassLayer: SpringboardGlassLayer) -> Any? {
        glassLayer.backdropLayer.value(forKeyPath: "filters.glassBackground.\(name)")
    }

    private static func number(_ input: SpringboardGlassParameters.Input?) -> Double? {
        guard case let .number(number) = input else { return nil }
        return number
    }

    // MARK: - Layers

    @Test("builds a backdrop with the glass filter over a signed distance field of the shape")
    func buildsBackdropWithGlassFilterAndSignedDistanceFieldShape() throws {
        let glassLayer = Self.makeGlassLayer()

        #expect(glassLayer.isGlass)
        let backdropLayer = try #require(glassLayer.backdropLayer as? CABackdropLayer)
        // The backdrop first; the highlight over it (see below).
        #expect(glassLayer.sublayers?.first === backdropLayer)
        #expect(backdropLayer.groupName == Self.groupName)
        // Only what lies beneath it in the same window, never other apps' windows.
        #expect(backdropLayer.windowServerAware == false)
        let filters = try #require(backdropLayer.filters as? [NSObject])
        #expect(filters.count == 1)
        #expect(filters.first?.value(forKey: "type") as? String == "glassBackground")
        #expect(Self.filterInput("inputSourceSublayerName", of: glassLayer) as? String == "@0")

        let signedDistanceFieldLayer = try #require(glassLayer.signedDistanceFieldLayer)
        #expect(backdropLayer.sublayers == [signedDistanceFieldLayer])
        #expect(signedDistanceFieldLayer.name == "@0")
        let outputEffect = try #require(signedDistanceFieldLayer.effect as? CASDFOutputEffect)
        let parameters = try #require(glassLayer.parameters)
        #expect(outputEffect.minimum == parameters.outputMinimum)
        #expect(outputEffect.maximum == parameters.outputMaximum)
        #expect(signedDistanceFieldLayer.smoothness == parameters.smoothness)

        let elementLayer = try #require(glassLayer.elementLayer)
        #expect(signedDistanceFieldLayer.sublayers == [elementLayer])
        #expect(elementLayer.cornerRadius == 36)
        #expect(elementLayer.cornerCurve == .continuous)
        // The highlight is the backdrop's sibling, not drawn inside it.
        #expect(backdropLayer.sublayers?.count == 1)
    }

    @Test("puts the key window's highlight over the backdrop: a field of the same shape with a key-fill effect", arguments: [26, 27])
    func buildsHighlightOverBackdrop(operatingSystemMajorVersion: Int) throws {
        var components = SpringboardGlassLayer.Components.system
        components.operatingSystemMajorVersion = operatingSystemMajorVersion
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        let glassLayer = Self.makeGlassLayer(appearance: .dark, components: components, shapeFrame: shapeFrame, cornerRadius: 36)
        let highlight = try #require(glassLayer.parameters?.highlight)

        let highlightLayer = try #require(glassLayer.highlightLayer)
        // Above the backdrop, in the glass layer itself, so it fades and scales with it.
        #expect(glassLayer.sublayers == [glassLayer.backdropLayer, highlightLayer])
        #expect(highlightLayer.frame == shapeFrame)
        #expect(highlightLayer.smoothness == highlight.smoothness)
        let highlightElementLayer = try #require(glassLayer.highlightElementLayer)
        #expect(highlightLayer.sublayers == [highlightElementLayer])
        #expect(highlightElementLayer.frame == highlightLayer.bounds)
        #expect(highlightElementLayer.cornerRadius == 36)
        #expect(highlightElementLayer.cornerCurve == .continuous)

        let effect = try #require(highlightLayer.effect as? CASDFKeyFillHighlightEffect)
        // Opaque white.
        #expect(effect.keyColor?.components == [1, 1, 1, 1])
        #expect(effect.fillColor?.components == [1, 1, 1, 1])
        // Read as −45° and 135° in SwiftUI's tree, whose y runs down; turned top to bottom for this one: the key
        // light at the bottom right, the fill at the top left, on both systems.
        #expect(highlight.keyAngle == -Double.pi / 4 && highlight.fillAngle == 3 * Double.pi / 4)
        #expect(effect.keyAngle.isApproximately(5 * Double.pi / 4) && effect.fillAngle.isApproximately(Double.pi / 4))
        #expect(effect.keySpread == highlight.keySpread && effect.fillSpread == highlight.fillSpread)
        #expect(effect.keyAmount == 0.5 && effect.fillAmount == 0.5)
        #expect(effect.keyHeight == 1 && effect.fillHeight == 1)
        #expect(effect.curvature == highlight.curvature)
        #expect(!effect.global)
        if let diffuse = highlight.diffuseScales {
            #expect(effect.diffuseHeightScale == diffuse.height)
            #expect(effect.diffuseAmountScale == diffuse.amount)
            #expect(effect.diffuseSpreadScale == diffuse.spread)
        }

        let filters = try #require(highlightLayer.filters as? [NSObject])
        #expect(filters.count == 1)
        #expect(filters.first?.value(forKey: "type") as? String == "vibrantColorMatrix")
        #expect(highlightLayer.value(forKeyPath: "filters.vibrantColorMatrix.inputColorMatrix") as? NSValue == QuartzCorePrivate.colorMatrixValue(highlight.colorMatrix))
        #expect((highlightLayer.value(forKeyPath: "filters.vibrantColorMatrix.inputClamp") as? NSNumber)?.doubleValue == 1)
    }

    @Test("keeps the highlight on the shape when it moves, its spread following the short side")
    func keepsHighlightOnShapeWhenShapeMoves() throws {
        let glassLayer = Self.makeGlassLayer(shapeFrame: CGRect(x: 20, y: 30, width: 84, height: 84), cornerRadius: 18)
        let largeFrame = CGRect(x: 10, y: 10, width: 300, height: 250)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.shapeFrame = largeFrame
        glassLayer.shapeCornerRadius = 40
        CATransaction.commit()

        let highlightLayer = try #require(glassLayer.highlightLayer)
        let highlightElementLayer = try #require(glassLayer.highlightElementLayer)
        #expect(highlightLayer.frame == largeFrame)
        #expect(highlightElementLayer.frame == highlightLayer.bounds)
        #expect(highlightElementLayer.cornerRadius == 40)
        let parameters = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: largeFrame.size, operatingSystemMajorVersion: SpringboardGlassLayer.Components.system.operatingSystemMajorVersion))
        let effect = try #require(highlightLayer.effect as? CASDFKeyFillHighlightEffect)
        #expect(effect.keySpread == parameters.highlight?.keySpread)
        #expect(effect.fillSpread == parameters.highlight?.fillSpread)
        // The field's output reaches as far as the large shape's shadow does.
        let outputEffect = try #require(glassLayer.signedDistanceFieldLayer?.effect as? CASDFOutputEffect)
        #expect(outputEffect.maximum == parameters.outputMaximum)
    }

    @Test("animates the highlight with the backdrop: its frame, its corners, its spread, and the field's reach")
    func animatesHighlightWithShape() throws {
        let canvas = try GlassCanvas()
        let start = SpringboardGlassLayer.Shape(frame: CGRect(x: 20, y: 20, width: 84, height: 84), cornerRadius: 18)
        let end = SpringboardGlassLayer.Shape(frame: CGRect(x: 40, y: 30, width: 300, height: 250), cornerRadius: 40)
        let glassLayer = Self.makeGlassLayer(shapeFrame: start.frame, cornerRadius: start.cornerRadius)
        canvas.rootLayer.addSublayer(glassLayer)
        let renderer = try canvas.makeRenderer()

        withExtendedLifetime(renderer) {
            glassLayer.animateShape(from: start, to: end) { keyPath in
                let animation = CABasicAnimation(keyPath: keyPath)
                animation.duration = 0.4
                return animation
            }
        }

        let highlightLayer = try #require(glassLayer.highlightLayer)
        let highlightElementLayer = try #require(glassLayer.highlightElementLayer)
        let signedDistanceFieldLayer = try #require(glassLayer.signedDistanceFieldLayer)
        let majorVersion = SpringboardGlassLayer.Components.system.operatingSystemMajorVersion
        let startParameters = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: start.frame.size, operatingSystemMajorVersion: majorVersion))
        let endParameters = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: end.frame.size, operatingSystemMajorVersion: majorVersion))
        for (layer, keyPath) in [
            (highlightLayer as CALayer, "position"), (highlightLayer, "bounds"),
            (highlightElementLayer, "position"), (highlightElementLayer, "bounds"), (highlightElementLayer, "cornerRadius"),
            (highlightLayer, "effect.keySpread"), (highlightLayer, "effect.fillSpread"),
            (signedDistanceFieldLayer, "effect.maximum"),
        ] {
            let animation = try #require(
                layer.animation(forKey: SpringboardGlassLayer.shapeAnimationKey(for: keyPath)) as? CABasicAnimation,
                "No animation of \(keyPath) on \(type(of: layer))"
            )
            #expect(animation.duration == 0.4)
        }
        let spread = try #require(highlightLayer.animation(forKey: SpringboardGlassLayer.shapeAnimationKey(for: "effect.keySpread")) as? CABasicAnimation)
        #expect((spread.fromValue as? NSNumber)?.doubleValue == startParameters.highlight?.keySpread)
        #expect((spread.toValue as? NSNumber)?.doubleValue == endParameters.highlight?.keySpread)
        let reach = try #require(signedDistanceFieldLayer.animation(forKey: SpringboardGlassLayer.shapeAnimationKey(for: "effect.maximum")) as? CABasicAnimation)
        #expect((reach.fromValue as? NSNumber)?.doubleValue == startParameters.outputMaximum)
        #expect((reach.toValue as? NSNumber)?.doubleValue == endParameters.outputMaximum)
        let cornerRadius = try #require(highlightElementLayer.animation(forKey: SpringboardGlassLayer.shapeAnimationKey(for: "cornerRadius")) as? CABasicAnimation)
        #expect((cornerRadius.fromValue as? NSNumber)?.doubleValue == 18)
        #expect((cornerRadius.toValue as? NSNumber)?.doubleValue == 40)
    }

    /// An 84-point dark folder plate's glass, with corners of 18, on the canvas — over the stripes, or over a
    /// plain grey where an edge's own brightness is to be read — with its highlight shown or hidden.
    private static func renderPlate(
        operatingSystemMajorVersion: Int,
        isHighlightHidden: Bool = false,
        overPlainGrey: Bool = false
    ) throws -> GlassPixels {
        var components = SpringboardGlassLayer.Components.system
        components.operatingSystemMajorVersion = operatingSystemMajorVersion
        let canvas = try GlassCanvas()
        if overPlainGrey {
            let greyLayer = CALayer()
            greyLayer.frame = canvas.rootLayer.bounds
            greyLayer.backgroundColor = CGColor(gray: 0.5, alpha: 1)
            canvas.rootLayer.addSublayer(greyLayer)
        }
        let glassLayer = makeGlassLayer(appearance: .dark, components: components, shapeFrame: plateFrame, cornerRadius: plateCornerRadius)
        glassLayer.highlightLayer?.isHidden = isHighlightHidden
        canvas.rootLayer.addSublayer(glassLayer)
        return try canvas.render()
    }

    private static let plateFrame = CGRect(x: 150, y: 100, width: 84, height: 84)
    private static let plateCornerRadius: CGFloat = 18

    /// A 3-point square just inside the plate's rim, halfway round the corner on the side of `horizontal` and
    /// `vertical`. The canvas's y runs up, so the top is maxY.
    private static func cornerRim(horizontal: CGRectEdge, vertical: CGRectEdge) -> CGRect {
        let radius = plateCornerRadius
        let centerX = horizontal == .minXEdge ? plateFrame.minX + radius : plateFrame.maxX - radius
        let centerY = vertical == .maxYEdge ? plateFrame.maxY - radius : plateFrame.minY + radius
        let reach = (radius - 2) * 0.7071
        let pointX = centerX + (horizontal == .minXEdge ? -reach : reach)
        let pointY = centerY + (vertical == .maxYEdge ? reach : -reach)
        return CGRect(x: (pointX - 1.5).rounded(), y: (pointY - 1.5).rounded(), width: 3, height: 3)
    }

    @Test("lights the rim's top-left and bottom-right corners more than the other two, as Apple's pictures do", arguments: [26, 27])
    func lightsTopLeftAndBottomRightCorners(operatingSystemMajorVersion: Int) throws {
        let highlighted = try Self.renderPlate(operatingSystemMajorVersion: operatingSystemMajorVersion)
        let bare = try Self.renderPlate(operatingSystemMajorVersion: operatingSystemMajorVersion, isHighlightHidden: true)
        func gain(_ horizontal: CGRectEdge, _ vertical: CGRectEdge) -> Double {
            let rim = Self.cornerRim(horizontal: horizontal, vertical: vertical)
            return highlighted.meanBrightness(in: rim) - bare.meanBrightness(in: rim)
        }

        let topLeft = gain(.minXEdge, .maxYEdge)
        let bottomRight = gain(.maxXEdge, .minYEdge)
        let topRight = gain(.maxXEdge, .maxYEdge)
        let bottomLeft = gain(.minXEdge, .minYEdge)

        let description = String(format: "top-left %.1f, bottom-right %.1f, top-right %.1f, bottom-left %.1f", topLeft, bottomRight, topRight, bottomLeft)
        #expect(min(topLeft, bottomRight) > max(topRight, bottomLeft) + 2, "Corner gains: \(description)")
    }

    @Test("leaves no dark line along the plate's straight left and right edges", arguments: [26, 27])
    func leavesNoDarkLineAlongStraightEdges(operatingSystemMajorVersion: Int) throws {
        let rendered = try Self.renderPlate(operatingSystemMajorVersion: operatingSystemMajorVersion, overPlainGrey: true)
        // Columns across each straight edge, averaged over its middle 20 points: none of the columns at the edge
        // may be darker than both the glass just inside and the grey just outside.
        func columnBrightness(_ column: CGFloat) -> Double {
            rendered.meanBrightness(in: CGRect(x: column, y: Self.plateFrame.midY - 10, width: 1, height: 20))
        }
        for (name, edge, inward) in [("left", Self.plateFrame.minX, CGFloat(1)), ("right", Self.plateFrame.maxX - 1, CGFloat(-1))] {
            let outside = columnBrightness(edge - 4 * inward)
            let inside = columnBrightness(edge + 4 * inward)
            let darkest = [-1, 0, 1, 2].map { columnBrightness(edge + CGFloat($0) * inward) }.min() ?? 0
            #expect(darkest >= min(outside, inside) - 2, "\(name) edge: darkest \(darkest), outside \(outside), inside \(inside)")
        }
    }

    @Test("turns 27's dark edge off by its colour bias and keeps its strength, which at 0 draws garbage on screen")
    func turnsDarkEdgeOffByColorBias() throws {
        for appearance in [SpringboardGlassLayer.Appearance.light, .dark] {
            for size in [CGSize(width: 250, height: 30), CGSize(width: 84, height: 84), CGSize(width: 560, height: 640)] {
                let parameters = try #require(SpringboardGlassParameters.regular(appearance: appearance, shapeSize: size, operatingSystemMajorVersion: 27))
                // Read as −0.25, which darkens; 0 leaves the edge as it is.
                #expect(parameters.filterInputs["inputKeyFillHighlightColorBias"] == .number(0))
                // As read. A strength of 0 drew a one-pixel column of green and magenta just outside the straight
                // sides on the test MacBook (27.2.1, 2026-12-20); off screen it draws nothing wrong, so this is
                // the only check that keeps it away.
                #expect(parameters.filterInputs["inputKeyFillHighlightAmount"] == .number(0.4))
            }
        }
    }

    @Test("draws the highlight: the glass's rim is brighter with it than without it, its middle the same")
    func rendersHighlightAlongRim() throws {
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        let cornerRadius: CGFloat = 36
        let withHighlight = try GlassCanvas()
        withHighlight.rootLayer.addSublayer(Self.makeGlassLayer(appearance: .dark, shapeFrame: shapeFrame, cornerRadius: cornerRadius))
        let withoutHighlight = try GlassCanvas()
        let bareGlassLayer = Self.makeGlassLayer(appearance: .dark, shapeFrame: shapeFrame, cornerRadius: cornerRadius)
        try #require(bareGlassLayer.highlightLayer).isHidden = true
        withoutHighlight.rootLayer.addSublayer(bareGlassLayer)

        let highlighted = try withHighlight.render()
        let bare = try withoutHighlight.render()

        // 3-point squares just inside the rim, halfway round each corner. The canvas's rows run up from the
        // bottom, so the top is the shape's maxY.
        let reach = (cornerRadius - 2) * 0.7071
        let rims: [(name: String, square: CGRect)] = [
            ("top-left", CGPoint(x: shapeFrame.minX + cornerRadius - reach, y: shapeFrame.maxY - cornerRadius + reach)),
            ("top-right", CGPoint(x: shapeFrame.maxX - cornerRadius + reach, y: shapeFrame.maxY - cornerRadius + reach)),
            ("bottom-left", CGPoint(x: shapeFrame.minX + cornerRadius - reach, y: shapeFrame.minY + cornerRadius - reach)),
            ("bottom-right", CGPoint(x: shapeFrame.maxX - cornerRadius + reach, y: shapeFrame.minY + cornerRadius - reach)),
        ].map { ($0.0, CGRect(x: ($0.1.x - 1.5).rounded(), y: ($0.1.y - 1.5).rounded(), width: 3, height: 3)) }
        let gains = rims.map { highlighted.meanBrightness(in: $0.square) - bare.meanBrightness(in: $0.square) }
        let description = zip(rims, gains).map { "\($0.name) \(String(format: "%.1f", $1))" }.joined(separator: ", ")
        // A thin line, a few levels brighter on dark glass over the stripes, strongest at two opposite corners.
        #expect(gains.max() ?? 0 > 3, "Rim gains: \(description)")
        #expect(gains.allSatisfy { $0 > -1 }, "Rim gains: \(description)")
        // The middle of the glass is not lit.
        let middle = shapeFrame.insetBy(dx: 40, dy: 40)
        #expect(highlighted.meanDifference(from: bare, in: middle) < 2)
    }

    @Test("keeps the backdrop around the shape, the margin past it on every side, when the shape moves")
    func keepsBackdropAroundShapeWhenShapeMoves() throws {
        let glassLayer = Self.makeGlassLayer()
        let movedFrame = CGRect(x: 20, y: 30, width: 70, height: 70)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.shapeFrame = movedFrame
        glassLayer.shapeCornerRadius = 18
        CATransaction.commit()

        let parameters = try #require(glassLayer.parameters)
        let margin = CGFloat(parameters.backdropMarginWidth)
        let signedDistanceFieldLayer = try #require(glassLayer.signedDistanceFieldLayer)
        let elementLayer = try #require(glassLayer.elementLayer)
        #expect(glassLayer.backdropLayer.frame == movedFrame.insetBy(dx: -margin, dy: -margin))
        #expect(signedDistanceFieldLayer.frame == glassLayer.backdropLayer.bounds)
        #expect(elementLayer.frame == CGRect(x: margin, y: margin, width: movedFrame.width, height: movedFrame.height))
        #expect(elementLayer.cornerRadius == 18)
        // The element in the glass layer's own coordinates is the shape.
        #expect(glassLayer.convert(elementLayer.frame, from: signedDistanceFieldLayer) == movedFrame)
    }

    @Test("animates the shape and the backdrop together, with the transaction's duration")
    func animatesShapeAndBackdropInOneTransaction() throws {
        let canvas = try GlassCanvas()
        let start = CGRect(x: 20, y: 20, width: 70, height: 70)
        let end = CGRect(x: 100, y: 80, width: 150, height: 120)
        let glassLayer = Self.makeGlassLayer(shapeFrame: start, cornerRadius: 18)
        canvas.rootLayer.addSublayer(glassLayer)
        let renderer = try canvas.makeRenderer()
        let animationStart = CACurrentMediaTime()

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        glassLayer.shapeFrame = end
        glassLayer.shapeCornerRadius = 36
        CATransaction.commit()
        CATransaction.flush()

        let signedDistanceFieldLayer = try #require(glassLayer.signedDistanceFieldLayer)
        let elementLayer = try #require(glassLayer.elementLayer)
        for (layer, key) in [
            (glassLayer.backdropLayer, "bounds"), (glassLayer.backdropLayer, "position"),
            (signedDistanceFieldLayer, "bounds"), (signedDistanceFieldLayer, "position"),
            (elementLayer, "bounds"), (elementLayer, "position"), (elementLayer, "cornerRadius"),
            // The size's parameters follow along: −35 for the 70-point square, −60 for the panel.
            (glassLayer.backdropLayer, "filters.glassBackground.inputInnerRefractionAmount"),
        ] {
            let animation = try #require(layer.animation(forKey: key), "No animation of \(key) on \(type(of: layer))")
            #expect(animation.duration == 0.3)
            #expect(animation.timingFunction == CAMediaTimingFunction(name: .linear))
        }

        // Halfway, the glass is between the two shapes, at (60, 50, 110, 95): where only the halfway shape
        // reaches, not clipped away by a backdrop that jumped to the end.
        let halfway = try canvas.render(with: renderer, from: animationStart, until: animationStart + 0.15)
        let plain = try GlassCanvas().renderPlain()
        let halfwayOnly = CGRect(x: 93, y: 95, width: 6, height: 30)
        #expect(!start.intersects(halfwayOnly))
        #expect(!end.intersects(halfwayOnly))
        #expect(halfway.meanDifference(from: plain, in: halfwayOnly) > 10)
        // Off both shapes, nothing changes.
        #expect(halfway.meanDifference(from: plain, in: CGRect(x: 300, y: 220, width: 60, height: 40)) < 1)
    }

    @Test("does not animate when the transaction disables actions")
    func movesAtOnceWithActionsDisabled() throws {
        let canvas = try GlassCanvas()
        let glassLayer = Self.makeGlassLayer()
        canvas.rootLayer.addSublayer(glassLayer)
        let renderer = try canvas.makeRenderer()

        withExtendedLifetime(renderer) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassLayer.shapeFrame = CGRect(x: 20, y: 20, width: 70, height: 70)
            CATransaction.commit()
            CATransaction.flush()
        }

        #expect(glassLayer.backdropLayer.animationKeys() == nil)
        #expect(glassLayer.elementLayer?.animationKeys() == nil)
    }

    // MARK: - Parameters

    @Test("picks the parameters by the shape's size, as NSGlassEffectView does in a key window on 27.2.1 and 26.6.2")
    func picksParametersByShapeSize() throws {
        // macOS 27.2.1: a capsule, a folder plate, a mid-size square and a folder panel.
        let capsule27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 250, height: 30), operatingSystemMajorVersion: 27))
        let plateDark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 84, height: 84), operatingSystemMajorVersion: 27))
        let square27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 160, height: 160), operatingSystemMajorVersion: 27))
        let panel27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 27))
        let panelDark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 27))
        #expect(Self.number(capsule27.filterInputs["inputInnerRefractionAmount"]) == -15)
        #expect(Self.number(capsule27.filterInputs["inputOuterRefractionAmount"]) == 16)
        #expect(Self.number(capsule27.filterInputs["inputBlurOpacity0"]) == 0)
        #expect(Self.number(capsule27.filterInputs["inputShadowOpacity"]) == 0.04)
        #expect(capsule27.backdropMarginWidth == 16)
        #expect(capsule27.outputMaximum == 8.89035767)
        #expect(try #require(Self.number(plateDark27.filterInputs["inputBlurOpacity0"])).isApproximately(0.166666657))
        #expect(try #require(Self.number(plateDark27.filterInputs["inputBleedOpacity"])).isApproximately(0.166666672))
        #expect(try #require(Self.number(plateDark27.filterInputs["inputShadowOpacity"])).isApproximately(0.156666666))
        #expect(try #require(Self.number(plateDark27.filterInputs["inputShadowRadius"])).isApproximately(8.16666667))
        #expect(Self.number(plateDark27.filterInputs["inputFaceColorMatrixBlack"]) == 0.125)
        #expect(try #require(Self.number(plateDark27.filterInputs["inputKeyFillHighlightSpread"])).isApproximately(1.30899694))
        #expect(plateDark27.backdropMarginWidth.isApproximately(29.4))
        #expect(plateDark27.outputMaximum == 10.5523387)
        #expect(Self.number(square27.filterInputs["inputBlurOpacity1"]) == 0.4)
        #expect(Self.number(square27.filterInputs["inputShadowRadius"]) == 24)
        #expect(square27.backdropScale == 0.25)
        #expect(square27.outputMaximum == 37.9027993)
        #expect(Self.number(panel27.filterInputs["inputBleedBlurRadius"]) == 160)
        #expect(Self.number(panel27.filterInputs["inputBlurDistance0"]) == -280)
        #expect(Self.number(panel27.filterInputs["inputClamp"]) == 1.06961012)
        #expect(panel27.backdropMarginWidth.isApproximately(196))
        #expect(try #require(Self.number(panelDark27.filterInputs["inputShadowOpacity"])).isApproximately(0.6))
        #expect(panelDark27.outputMaximum == 39.8303031)

        // macOS 26.6.2.
        let capsule26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 250, height: 30), operatingSystemMajorVersion: 26))
        let plateDark26 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 84, height: 84), operatingSystemMajorVersion: 26))
        let panel26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 26))
        #expect(Self.number(capsule26.filterInputs["inputInnerRefractionAmount"]) == -24)
        #expect(try #require(Self.number(capsule26.filterInputs["inputBlurRadius"])).isApproximately(5.33333333))
        #expect(Self.number(capsule26.filterInputs["inputFaceColorMatrixBlack"]) == 0.85)
        #expect(capsule26.backdropMarginWidth == 6)
        #expect(capsule26.outputMaximum == 39.5276376)
        #expect(try #require(Self.number(plateDark26.filterInputs["inputBlurRadius"])).isApproximately(6.19047619))
        #expect(try #require(Self.number(plateDark26.filterInputs["inputShadowOpacity"])).isApproximately(0.351785719))
        #expect(try #require(Self.number(plateDark26.filterInputs["inputShadowVibrancyContribution"])).isApproximately(0.208333333))
        #expect(plateDark26.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 0, green: 0, blue: 0, alpha: 0.4))
        #expect(plateDark26.backdropMarginWidth == 60.5)
        #expect(plateDark26.outputMaximum == 36.9655126)
        #expect(Self.number(panel26.filterInputs["inputShadowAmount"]) == 75)
        #expect(Self.number(panel26.filterInputs["inputBleedBlurRadius"]) == 160)
        #expect(panel26.filterInputs["inputSDRHoldingToneEnabled"] == .flag(true))
        #expect(panel26.backdropScale == 0.25)
        #expect(panel26.backdropMarginWidth.isApproximately(196))

        // Nothing before 26.
        #expect(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 25) == nil)
    }

    @Test("takes the field's reach between the sampled sizes along a straight line between their readings")
    func interpolatesOutputMaximumBetweenSamples() throws {
        // macOS 27, light: 13.8522144 at 96 points, 22.4972555 at 120.
        let between27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 108, height: 108), operatingSystemMajorVersion: 27))
        #expect(between27.outputMaximum.isApproximately((13.8522144 + 22.4972555) / 2))
        // Beyond the samples it holds the last one's.
        let huge27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 1200, height: 900), operatingSystemMajorVersion: 27))
        #expect(huge27.outputMaximum == 37.9027993)
        let tiny27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 20, height: 20), operatingSystemMajorVersion: 27))
        #expect(tiny27.outputMaximum == 8.89035767)
        // macOS 26, dark: 36.6238563 at 96 points, 35.887688 at 120.
        let between26 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 108, height: 108), operatingSystemMajorVersion: 26))
        #expect(between26.outputMaximum.isApproximately((36.6238563 + 35.887688) / 2))
    }

    @Test("widens the highlight's spread with the shape's short side")
    func widensHighlightSpreadWithShortSide() throws {
        func spread(_ side: CGFloat, _ operatingSystemMajorVersion: Int) throws -> Double {
            let parameters = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: side, height: side + 40), operatingSystemMajorVersion: operatingSystemMajorVersion))
            let highlight = try #require(parameters.highlight)
            #expect(highlight.keySpread == highlight.fillSpread)
            return highlight.keySpread * 180 / .pi
        }
        // macOS 26: 90° up to 160 points, 141.56° at 192, 160° from 400; straight between the readings.
        #expect(try spread(120, 26).isApproximately(90))
        #expect(try spread(160, 26).isApproximately(90))
        #expect(try spread(192, 26).isApproximately(2.47065447 * 180 / .pi))
        #expect(try spread(296, 26).isApproximately((2.47065447 * 180 / .pi + 160) / 2))
        #expect(try spread(560, 26).isApproximately(160))
        // macOS 27 takes 26's, not its own 80° to 90°: see `SpringboardGlassParameters.macOS27`.
        for side: CGFloat in [48, 96, 144, 192, 296, 600] {
            #expect(try spread(side, 27) == spread(side, 26))
        }
    }

    @Test("puts the parameters for the new size into the filter when the shape changes size")
    func appliesParametersForNewSize() throws {
        let glassLayer = Self.makeGlassLayer(shapeFrame: CGRect(x: 20, y: 20, width: 70, height: 70))
        #expect((Self.filterInput("inputInnerRefractionAmount", of: glassLayer) as? NSNumber)?.doubleValue == -35)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.shapeFrame = CGRect(x: 0, y: 0, width: 560, height: 640)
        CATransaction.commit()

        #expect((Self.filterInput("inputInnerRefractionAmount", of: glassLayer) as? NSNumber)?.doubleValue == -60)
        #expect((Self.filterInput("inputBleedAmount", of: glassLayer) as? NSNumber)?.doubleValue.isApproximately(196) == true)
        #expect((glassLayer.backdropLayer as? CABackdropLayer)?.scale == 0.25)
        #expect((glassLayer.backdropLayer as? CABackdropLayer)?.marginWidth.isApproximately(196) == true)
    }

    @Test("picks light or dark parameters by the appearance it is made with")
    func picksLightOrDarkParameters() throws {
        let size = CGSize(width: 250, height: 30)
        let light27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: size, operatingSystemMajorVersion: 27))
        let dark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: size, operatingSystemMajorVersion: 27))
        #expect(Self.number(light27.filterInputs["inputFaceColorMatrixWhite"]) == 1.03)
        #expect(Self.number(dark27.filterInputs["inputFaceColorMatrixWhite"]) == 1.125)
        #expect(light27.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 1, green: 1, blue: 1, alpha: 0.2))
        #expect(Self.number(light27.filterInputs["inputBlurFillLightenOpacity"]) == 0.9)
        #expect(Self.number(dark27.filterInputs["inputBlurFillDarkenOpacity"]) == 0.9)
        #expect(try #require(Self.number(light27.filterInputs["inputKeyFillHighlightSpreadSDR"])).isApproximately(1.85004901))
        #expect(Self.number(dark27.filterInputs["inputClamp"]) == 1.30831087)
        let light26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: size, operatingSystemMajorVersion: 26))
        let dark26 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: size, operatingSystemMajorVersion: 26))
        #expect(Self.number(light26.filterInputs["inputFaceColorMatrixWhite"]) == 1.03)
        #expect(Self.number(dark26.filterInputs["inputFaceColorMatrixWhite"]) == 0.45)
        #expect(Self.number(dark26.filterInputs["inputFaceColorMatrixBlack"]) == 0.1)
        #expect(dark26.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 0, green: 0, blue: 0, alpha: 0.25))
        #expect(light26.filterInputs["inputShadowColorMatrixFillColor"] == .color(red: 0, green: 0, blue: 0, alpha: 0.05))
        #expect(dark26.filterInputs["inputShadowColorMatrixFillColor"] == nil)
        #expect(Self.number(light26.filterInputs["inputClamp"]) == 1.06961012)
        #expect(Self.number(dark26.filterInputs["inputClamp"]) == 1)
        // The highlight's colours differ by appearance on 26 alone.
        #expect(light26.highlight?.colorMatrix != dark26.highlight?.colorMatrix)
        #expect(light27.highlight?.colorMatrix == dark27.highlight?.colorMatrix)

        let darkGlassLayer = Self.makeGlassLayer(appearance: .dark)
        #expect((Self.filterInput("inputFaceColorMatrixWhite", of: darkGlassLayer) as? NSNumber)?.doubleValue == 1.125)
        let lightGlassLayer = Self.makeGlassLayer(appearance: .light)
        #expect((Self.filterInput("inputFaceColorMatrixWhite", of: lightGlassLayer) as? NSNumber)?.floatValue == 1.03)
    }

    @Test("leaves out on 26 the inputs 26's filter does not have")
    func omitsInputsMacOS26Lacks() throws {
        for appearance in [SpringboardGlassLayer.Appearance.light, .dark] {
            let parameters = try #require(SpringboardGlassParameters.regular(appearance: appearance, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 26))
            let missingOn26 = parameters.filterInputs.keys.filter {
                $0.hasPrefix("inputKeyFillHighlight") || $0.hasPrefix("inputBlurFill") || $0.hasPrefix("inputRingShadow")
                    || $0.hasPrefix("inputAberration") || $0.hasPrefix("inputFaceColorMatrixMaxLuma")
            }
            #expect(missingOn26.isEmpty)
        }
    }

    @Test("names only inputs this system's filter takes")
    func namesOnlyInputsTheFilterTakes() throws {
        let filter = try #require(CAFilter(type: "glassBackground"))
        let inputKeys = Set(filter.inputKeys)
        let majorVersion = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        for appearance in [SpringboardGlassLayer.Appearance.light, .dark] {
            for size in [CGSize(width: 250, height: 30), CGSize(width: 70, height: 70), CGSize(width: 560, height: 640)] {
                let parameters = try #require(SpringboardGlassParameters.regular(appearance: appearance, shapeSize: size, operatingSystemMajorVersion: majorVersion))
                #expect(Set(parameters.filterInputs.keys).subtracting(inputKeys).isEmpty)
            }
        }
    }

    // MARK: - Fallback

    @Test("falls back to 15's blur with the same corners when the glass cannot be built")
    func fallsBackToBlurWhenGlassCannotBeBuilt() throws {
        var withoutFilter = SpringboardGlassLayer.Components.system
        withoutFilter.filterType = "noSuchGlassFilter"
        var withoutClass = SpringboardGlassLayer.Components.system
        withoutClass.requiredClassNames.append("CANoSuchSignedDistanceFieldLayer")
        var beforeGlass = SpringboardGlassLayer.Components.system
        beforeGlass.operatingSystemMajorVersion = 25
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)

        for components in [withoutFilter, withoutClass, beforeGlass] {
            let glassLayer = Self.makeGlassLayer(components: components, shapeFrame: shapeFrame, cornerRadius: 36)

            #expect(!glassLayer.isGlass)
            #expect(glassLayer.signedDistanceFieldLayer == nil)
            // No highlight over the blur.
            #expect(glassLayer.highlightLayer == nil)
            let backdropLayer = glassLayer.backdropLayer
            #expect(glassLayer.sublayers == [backdropLayer])
            #expect(backdropLayer.frame == shapeFrame)
            #expect(backdropLayer.cornerRadius == 36)
            #expect(backdropLayer.masksToBounds)
            let filterTypes = (backdropLayer.filters as? [NSObject])?.compactMap { $0.value(forKey: "type") as? String }
            #expect(filterTypes == [
                QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
                QuartzCorePrivate.stringConstant(named: "kCAFilterColorSaturate"),
            ].compactMap(\.self))
            #expect((backdropLayer as? CABackdropLayer)?.groupName == Self.groupName)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassLayer.shapeFrame = CGRect(x: 20, y: 20, width: 70, height: 70)
            glassLayer.shapeCornerRadius = 18
            CATransaction.commit()
            #expect(backdropLayer.frame == CGRect(x: 20, y: 20, width: 70, height: 70))
            #expect(backdropLayer.cornerRadius == 18)
        }
    }

    @Test("15's blur asked for on purpose is the same blur, but not a failure for the log to report")
    func deliberateBlurDoesNotLogGlassFailure() throws {
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        let blurLayer = SpringboardGlassLayer(appearance: .light, groupName: Self.groupName, material: .blur)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blurLayer.frame = CGRect(x: 0, y: 0, width: GlassCanvas.width, height: GlassCanvas.height)
        blurLayer.shapeFrame = shapeFrame
        blurLayer.shapeCornerRadius = 36
        CATransaction.commit()

        #expect(!blurLayer.isGlass)
        // Nothing went wrong, so there is nothing to log.
        #expect(blurLayer.glassUnavailableReason == nil)
        let backdropLayer = blurLayer.backdropLayer
        #expect(blurLayer.sublayers == [backdropLayer])
        #expect(backdropLayer.frame == shapeFrame)
        #expect(backdropLayer.cornerRadius == 36)
        #expect(backdropLayer.masksToBounds)
        let filterTypes = (backdropLayer.filters as? [NSObject])?.compactMap { $0.value(forKey: "type") as? String }
        #expect(filterTypes == [
            QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            QuartzCorePrivate.stringConstant(named: "kCAFilterColorSaturate"),
        ].compactMap(\.self))
        #expect((backdropLayer as? CABackdropLayer)?.groupName == Self.groupName)

        // A glass this system cannot build says why, which is what the log reports; one built says nothing.
        var withoutClass = SpringboardGlassLayer.Components.system
        withoutClass.requiredClassNames.append("CANoSuchSignedDistanceFieldLayer")
        let failedLayer = Self.makeGlassLayer(components: withoutClass)
        #expect(!failedLayer.isGlass)
        let reason = try #require(failedLayer.glassUnavailableReason)
        #expect(reason.contains("CANoSuchSignedDistanceFieldLayer"))
        let glassLayer = Self.makeGlassLayer()
        try #require(glassLayer.isGlass)
        #expect(glassLayer.glassUnavailableReason == nil)
    }

    // MARK: - Drawing

    @Test("draws the glass over what lies beneath it, and nothing around it")
    func rendersOverWhatLiesBeneath() throws {
        let plain = try GlassCanvas().renderPlain()
        let canvas = try GlassCanvas()
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        canvas.rootLayer.addSublayer(Self.makeGlassLayer(shapeFrame: shapeFrame))

        let rendered = try canvas.render()

        #expect(rendered.meanDifference(from: plain, in: shapeFrame.insetBy(dx: 30, dy: 30)) > 10)
        #expect(rendered.meanDifference(from: plain, in: CGRect(x: 300, y: 10, width: 80, height: 40)) < 1)
    }

    @Test("draws the glass shrunk with a scale transform on a layer around it")
    func rendersUnderScaleTransform() throws {
        let plain = try GlassCanvas().renderPlain()
        let canvas = try GlassCanvas()
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        let containerLayer = CALayer()
        containerLayer.frame = canvas.rootLayer.bounds
        containerLayer.addSublayer(Self.makeGlassLayer(shapeFrame: shapeFrame))
        // Half the size, about the canvas's centre (200, 150).
        containerLayer.transform = CATransform3DMakeScale(0.5, 0.5, 1)
        canvas.rootLayer.addSublayer(containerLayer)

        let rendered = try canvas.render()

        let scaledShape = CGRect(x: 150, y: 115, width: 75, height: 60)
        #expect(rendered.meanDifference(from: plain, in: scaledShape.insetBy(dx: 15, dy: 15)) > 10)
        // Where the unscaled shape would have been, outside the scaled one.
        #expect(rendered.meanDifference(from: plain, in: CGRect(x: 105, y: 85, width: 20, height: 20)) < 1)
    }

    @Test("the blur it falls back to also draws over what lies beneath it")
    func rendersFallback() throws {
        let plain = try GlassCanvas().renderPlain()
        let canvas = try GlassCanvas()
        var withoutFilter = SpringboardGlassLayer.Components.system
        withoutFilter.filterType = "noSuchGlassFilter"
        let shapeFrame = CGRect(x: 100, y: 80, width: 150, height: 120)
        canvas.rootLayer.addSublayer(Self.makeGlassLayer(components: withoutFilter, shapeFrame: shapeFrame))

        let rendered = try canvas.render()

        #expect(rendered.meanDifference(from: plain, in: shapeFrame.insetBy(dx: 30, dy: 30)) > 10)
        #expect(rendered.meanDifference(from: plain, in: CGRect(x: 300, y: 10, width: 80, height: 40)) < 1)
    }
}

/// Coloured stripes for glass to bend and blur, drawn off screen by Core Animation one point to a pixel.
@MainActor
final class GlassCanvas {
    nonisolated static let width = 400
    nonisolated static let height = 300

    let rootLayer = CALayer()
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let texture: MTLTexture

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        commandQueue = try #require(device.makeCommandQueue())
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        textureDescriptor.usage = [.renderTarget, .shaderRead]
        textureDescriptor.storageMode = .shared
        texture = try #require(device.makeTexture(descriptor: textureDescriptor))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        rootLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
        for stripeIndex in 0..<20 {
            let stripeLayer = CALayer()
            stripeLayer.frame = CGRect(x: stripeIndex * 20, y: 0, width: 10, height: Self.height)
            let hue = CGFloat(stripeIndex) / 20
            stripeLayer.backgroundColor = Self.saturatedColor(hue: hue)
            rootLayer.addSublayer(stripeLayer)
        }
        CATransaction.commit()
    }

    /// A fully saturated colour of `hue`, from 0 to 1.
    private static func saturatedColor(hue: CGFloat) -> CGColor {
        let sector = hue * 6
        let fraction = sector - floor(sector)
        let components: (CGFloat, CGFloat, CGFloat) = switch Int(sector) % 6 {
        case 0: (1, fraction, 0)
        case 1: (1 - fraction, 1, 0)
        case 2: (0, 1, fraction)
        case 3: (0, 1 - fraction, 1)
        case 4: (fraction, 0, 1)
        default: (1, 0, 1 - fraction)
        }
        return CGColor(srgbRed: components.0 * 0.9, green: components.1 * 0.9, blue: components.2 * 0.9, alpha: 1)
    }

    /// A renderer drawing the canvas that has committed it once. Core Animation animates changes only to a
    /// layer it has committed, so from here on its layers animate as ones on screen do.
    func makeRenderer() throws -> CARenderer {
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: commandQueue])
        renderer.layer = rootLayer
        renderer.bounds = rootLayer.bounds
        CATransaction.flush()
        renderFrame(with: renderer, at: CACurrentMediaTime())
        return renderer
    }

    private func renderFrame(with renderer: CARenderer, at time: CFTimeInterval) {
        renderer.beginFrame(atTime: time, timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
    }

    /// The canvas as it stands; the glass needs a few frames to settle.
    func render() throws -> GlassPixels {
        let renderer = try makeRenderer()
        let now = CACurrentMediaTime()
        for frameIndex in 0..<6 {
            renderFrame(with: renderer, at: now + Double(frameIndex) * 0.0001)
        }
        return try readPixels()
    }

    func renderPlain() throws -> GlassPixels {
        try render()
    }

    /// Renders every frame at 60 a second from `startTime` to `endTime` with one renderer — a renderer made
    /// for one frame in the middle of an animation draws garbage — and reads the last.
    func render(with renderer: CARenderer, from startTime: CFTimeInterval, until endTime: CFTimeInterval) throws -> GlassPixels {
        var time = startTime
        while time < endTime {
            renderFrame(with: renderer, at: time)
            time += 1.0 / 60
        }
        renderFrame(with: renderer, at: endTime)
        return try readPixels()
    }

    private func readPixels() throws -> GlassPixels {
        // The renderer's work is on this queue; once a later command buffer completes, so has the frame.
        let completionBuffer = try #require(commandQueue.makeCommandBuffer())
        completionBuffer.commit()
        completionBuffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        texture.getBytes(&bytes, bytesPerRow: Self.width * 4, from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return GlassPixels(bytes: bytes)
    }
}

/// A rendered canvas. Its rows run the way the root layer's y does, up from the bottom.
struct GlassPixels {
    /// Blue, green, red, alpha for each pixel.
    let bytes: [UInt8]

    /// The mean difference per colour channel, 0 to 255, from `other` over `rectangle` in the canvas.
    func meanDifference(from other: GlassPixels, in rectangle: CGRect) -> Double {
        var total = 0.0
        var count = 0
        for row in Int(rectangle.minY)..<Int(rectangle.maxY) {
            for column in Int(rectangle.minX)..<Int(rectangle.maxX) {
                let offset = (row * GlassCanvas.width + column) * 4
                for channel in 0..<3 {
                    total += abs(Double(bytes[offset + channel]) - Double(other.bytes[offset + channel]))
                    count += 1
                }
            }
        }
        return total / Double(count)
    }

    /// The mean of the three colour channels, 0 to 255, over `rectangle` in the canvas.
    func meanBrightness(in rectangle: CGRect) -> Double {
        var total = 0.0
        var count = 0
        for row in Int(rectangle.minY)..<Int(rectangle.maxY) {
            for column in Int(rectangle.minX)..<Int(rectangle.maxX) {
                let offset = (row * GlassCanvas.width + column) * 4
                for channel in 0..<3 {
                    total += Double(bytes[offset + channel])
                    count += 1
                }
            }
        }
        return total / Double(count)
    }
}

extension Double {
    fileprivate func isApproximately(_ other: Double) -> Bool {
        abs(self - other) < 0.0001
    }
}
