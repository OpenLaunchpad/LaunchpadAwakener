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
        #expect(glassLayer.sublayers?.count == 1)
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
        // No highlight: the system shows its only while the window is key, and the springboard's never is.
        #expect(backdropLayer.sublayers?.count == 1)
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

    @Test("picks the parameters by the shape's size, as NSGlassEffectView does on 27.2.1 and 26.6.2")
    func picksParametersByShapeSize() throws {
        // macOS 27.2.1: small, medium and large shapes.
        let small27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 27))
        let medium27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 250, height: 30), operatingSystemMajorVersion: 27))
        let large27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 27))
        #expect(Self.number(small27.filterInputs["inputInnerRefractionAmount"]) == -35)
        #expect(Self.number(small27.filterInputs["inputInnerRefractionHeight"]) == 17.5)
        #expect(try #require(Self.number(small27.filterInputs["inputBlurOpacity0"])).isApproximately(0.425))
        #expect(try #require(Self.number(small27.filterInputs["inputBleedAmount"])).isApproximately(24.5))
        #expect(small27.backdropScale == 0.5)
        #expect(Self.number(medium27.filterInputs["inputInnerRefractionAmount"]) == -15)
        #expect(Self.number(medium27.filterInputs["inputInnerRefractionHeight"]) == 7.5)
        #expect(Self.number(medium27.filterInputs["inputBlurOpacity0"]) == 0.4)
        #expect(try #require(Self.number(medium27.filterInputs["inputBleedAmount"])).isApproximately(10.5))
        #expect(medium27.backdropScale == 0.5)
        #expect(Self.number(large27.filterInputs["inputInnerRefractionAmount"]) == -60)
        #expect(Self.number(large27.filterInputs["inputInnerRefractionHeight"]) == 20)
        #expect(try #require(Self.number(large27.filterInputs["inputBlurOpacity1"])).isApproximately(0.8))
        #expect(try #require(Self.number(large27.filterInputs["inputBleedAmount"])).isApproximately(196))
        #expect(large27.backdropScale == 0.25)
        let largeDark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 27))
        let smallDark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 27))
        #expect(try #require(Self.number(largeDark27.filterInputs["inputFaceColorMatrixMaxLuma"])).isApproximately(0.35))
        #expect(try #require(Self.number(smallDark27.filterInputs["inputFaceColorMatrixMaxLuma"])).isApproximately(0.5625))

        // macOS 26.6.2.
        let small26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 26))
        let medium26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 250, height: 30), operatingSystemMajorVersion: 26))
        let large26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 560, height: 640), operatingSystemMajorVersion: 26))
        #expect(Self.number(small26.filterInputs["inputInnerRefractionAmount"]) == -56)
        #expect(Self.number(small26.filterInputs["inputShadowAmount"]) == 43.75)
        #expect(Self.number(small26.filterInputs["inputFaceColorMatrixWhite"]) == 0.95)
        #expect(Self.number(medium26.filterInputs["inputInnerRefractionAmount"]) == -24)
        #expect(Self.number(medium26.filterInputs["inputShadowHeight"]) == 12)
        #expect(Self.number(medium26.filterInputs["inputFaceColorMatrixWhite"]) == 0.97)
        #expect(medium26.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 1, green: 1, blue: 1, alpha: 0.25))
        #expect(Self.number(large26.filterInputs["inputInnerRefractionAmount"]) == -60)
        #expect(Self.number(large26.filterInputs["inputShadowAmount"]) == 75)
        #expect(try #require(Self.number(large26.filterInputs["inputShadowHeight"])).isApproximately(224))
        #expect(large26.backdropScale == 0.25)
        #expect(large26.backdropMarginWidth == 0)

        // Nothing before 26.
        #expect(SpringboardGlassParameters.regular(appearance: .light, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: 25) == nil)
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
    }

    @Test("picks light or dark parameters by the appearance it is made with")
    func picksLightOrDarkParameters() throws {
        let size = CGSize(width: 250, height: 30)
        let light27 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: size, operatingSystemMajorVersion: 27))
        let dark27 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: size, operatingSystemMajorVersion: 27))
        #expect(Self.number(light27.filterInputs["inputFaceColorMatrixWhite"]) == 0.96)
        #expect(Self.number(dark27.filterInputs["inputFaceColorMatrixWhite"]) == 1.125)
        #expect(light27.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 1, green: 1, blue: 1, alpha: 0.2))
        #expect(Self.number(light27.filterInputs["inputBlurFillLightenOpacity"]) == 0.9)
        #expect(Self.number(dark27.filterInputs["inputBlurFillDarkenOpacity"]) == 0.9)
        #expect(Self.number(dark27.filterInputs["inputClamp"]) == 1.30831087)
        let light26 = try #require(SpringboardGlassParameters.regular(appearance: .light, shapeSize: size, operatingSystemMajorVersion: 26))
        let dark26 = try #require(SpringboardGlassParameters.regular(appearance: .dark, shapeSize: size, operatingSystemMajorVersion: 26))
        #expect(Self.number(dark26.filterInputs["inputFaceColorMatrixWhite"]) == 0.5)
        #expect(Self.number(dark26.filterInputs["inputFaceColorMatrixBlack"]) == 0.1)
        #expect(dark26.filterInputs["inputFaceColorMatrixFillColor"] == .color(red: 0, green: 0, blue: 0, alpha: 0.25))
        #expect(light26.filterInputs["inputShadowColorMatrixFillColor"] == .color(red: 0, green: 0, blue: 0, alpha: 0.05))
        #expect(dark26.filterInputs["inputShadowColorMatrixFillColor"] == nil)

        let darkGlassLayer = Self.makeGlassLayer(appearance: .dark)
        #expect((Self.filterInput("inputFaceColorMatrixWhite", of: darkGlassLayer) as? NSNumber)?.doubleValue == 1.125)
        let lightGlassLayer = Self.makeGlassLayer(appearance: .light)
        #expect((Self.filterInput("inputFaceColorMatrixWhite", of: lightGlassLayer) as? NSNumber)?.floatValue == 0.96)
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
            let parameters = try #require(SpringboardGlassParameters.regular(appearance: appearance, shapeSize: CGSize(width: 70, height: 70), operatingSystemMajorVersion: majorVersion))
            #expect(Set(parameters.filterInputs.keys).subtracting(inputKeys).isEmpty)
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
            let backdropLayer = glassLayer.backdropLayer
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
private final class GlassCanvas {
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
private struct GlassPixels {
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
}

extension Double {
    fileprivate func isApproximately(_ other: Double) -> Bool {
        abs(self - other) < 0.0001
    }
}
