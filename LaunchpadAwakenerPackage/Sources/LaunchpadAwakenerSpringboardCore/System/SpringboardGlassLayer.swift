import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import os
import OSToolbox
import QuartzCore

/// One shape of glass, drawn the way `NSGlassEffectView` draws it, inside our own layer tree.
///
/// Both hosts build it from QuartzCore's own classes, the ones `NSGlassEffectView` ends up with on macOS 26
/// and 27: a `CABackdropLayer` with a `glassBackground` filter, which reads the shape from a
/// `CASDFLayer` sublayer named `@0` holding one `CASDFElementLayer`; and above it, as `NSGlassEffectView` has
/// while its window is key, the highlight: another `CASDFLayer` of the same shape whose
/// `CASDFKeyFillHighlightEffect` lights the edge, through a `vibrantColorMatrix` filter. Being plain layers of
/// the tree, they scale and fade with the layers around them and go between any two of them, which an
/// `NSGlassEffectView` subview cannot.
///
/// - The backdrop is not window-server aware: it bends and blurs this window's own layers beneath it, not
///   other apps' windows.
/// - The backdrop's frame is the shape's, reaching past it by the parameters' margin. macOS 27's
///   `sourceSublayerDefinesBounds`, which would size it from the shape, is not on 26.
/// - Changes to `shapeFrame` and `shapeCornerRadius` move the backdrop, the field, the highlight and their
///   elements together, animated by the current transaction as any layer's are; disable actions to set them
///   at once. For an animation a transaction cannot give, such as a spring, ``animateShape(from:to:animation:)``
///   adds one made by the caller to everything that follows the shape.
/// - It is drawn as `NSGlassEffectView` draws it in a key window — the highlight on, the parameters a key
///   window has — though the springboard's window is never key: in a window that is not key the filter's dark
///   edge shows all round, a thin dark line. The aim is Apple's pictures: a bright rim, brightest at the top
///   left and bottom right. So the read highlight angles are turned for this layer tree
///   (``angleInThisLayerTree(readAngle:)``), and 27's table takes 26's highlight shape and turns the filter's
///   dark edge off (see `SpringboardGlassParameters`).
/// - When this system cannot build the glass — a class or the filter missing, or a macOS before 26 —
///   it shows macOS 15's blur with the same corners instead, and says so in the log once. The same blur can be
///   asked for on purpose (``Material/blur``), for where the glass is turned off; that is not logged.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "SpringboardGlassLayer")
package final class SpringboardGlassLayer: CALayer {
    package enum Appearance: Sendable, Equatable {
        case light
        case dark

        /// The system's appearance now, as the global `AppleInterfaceStyle` has it; read once per showing.
        static var system: Appearance {
            UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" ? .dark : .light
        }
    }

    /// What the glass is built from. Tests replace a part to see the fallback.
    package struct Components: Sendable {
        /// Classes that must all exist; looked up before any is touched, since they are weakly linked.
        package var requiredClassNames: [String]
        package var filterType: String
        /// Which parameter table applies.
        package var operatingSystemMajorVersion: Int

        package static var system: Components {
            Components(
                requiredClassNames: ["CABackdropLayer", "CASDFLayer", "CASDFElementLayer", "CASDFOutputEffect"],
                filterType: SpringboardGlassLayer.filterName,
                operatingSystemMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            )
        }
    }

    /// What the layer draws.
    package enum Material: Sendable {
        /// The glass, built from `components`; macOS 15's blur where they cannot build it.
        case glass(Components)
        /// macOS 15's blur with the shape's corners, chosen rather than fallen back to.
        case blur
    }

    /// The group every glass of the springboard shares, as `NSGlassEffectView`s of one kind share theirs.
    static let springboardGroupName = "com.MxIris.LaunchpadAwakener.glass"
    /// The filter's type, and its name in key paths: a filter is named after its type.
    static let filterName = "glassBackground"
    /// The name by which the filter finds the field.
    static let signedDistanceFieldLayerName = "@0"

    /// Whether the fallback has been logged in this process.
    private static let hasLoggedFallback = OSAllocatedUnfairLock(initialState: false)

    /// The glass's layers, which exist only together; the highlight's where the parameters have one.
    private struct GlassParts {
        let backdropLayer: CABackdropLayer
        let signedDistanceFieldLayer: CASDFLayer
        let elementLayer: CASDFElementLayer
        let highlightLayer: CASDFLayer?
        let highlightElementLayer: CASDFElementLayer?
    }

    /// The highlight's filter's type, and its name in key paths.
    static let highlightFilterName = "vibrantColorMatrix"

    package let appearance: Appearance
    package let groupName: String
    private let components: Components
    private let glassParts: GlassParts?
    /// The backdrop: the glass's, or the fallback's.
    let backdropLayer: CALayer
    /// The parameters in the filter now, for the current shape's size; nil in the fallback.
    private(set) var parameters: SpringboardGlassParameters?

    /// False when the layer shows 15's blur: asked for, or because this system could not build the glass.
    package var isGlass: Bool {
        glassParts != nil
    }

    /// Why this system could not build the glass asked for, as the log tells it once; nil for the glass, and
    /// for the blur asked for on purpose.
    package let glassUnavailableReason: String?

    var signedDistanceFieldLayer: CASDFLayer? {
        glassParts?.signedDistanceFieldLayer
    }

    var elementLayer: CASDFElementLayer? {
        glassParts?.elementLayer
    }

    /// The highlight over the backdrop, and the element that gives it the shape; nil without one.
    var highlightLayer: CASDFLayer? {
        glassParts?.highlightLayer
    }

    var highlightElementLayer: CASDFElementLayer? {
        glassParts?.highlightElementLayer
    }

    /// The shape, in this layer's coordinates. Set inside an animated transaction to animate it, together
    /// with the backdrop that follows it.
    package var shapeFrame: CGRect = .zero {
        didSet { layOutShape() }
    }

    package var shapeCornerRadius: CGFloat = 0 {
        didSet { layOutShape() }
    }

    /// The glass, built from `components`; macOS 15's blur with the same corners where they cannot build it.
    package convenience init(appearance: Appearance, groupName: String, components: Components = .system) {
        self.init(appearance: appearance, groupName: groupName, material: .glass(components))
    }

    package init(appearance: Appearance, groupName: String, material: Material) {
        self.appearance = appearance
        self.groupName = groupName
        switch material {
        case .glass(let components):
            self.components = components
            switch Self.makeGlass(components: components, appearance: appearance, groupName: groupName) {
            case .success(let built):
                glassParts = built.parts
                backdropLayer = built.parts.backdropLayer
                parameters = built.parameters
                glassUnavailableReason = nil
            case .failure(let unavailable):
                glassParts = nil
                backdropLayer = Self.makeFallback(groupName: groupName)
                glassUnavailableReason = unavailable.reason
                Self.logFallback(reason: unavailable.reason)
            }
        case .blur:
            components = .system
            glassParts = nil
            backdropLayer = Self.makeFallback(groupName: groupName)
            glassUnavailableReason = nil
        }
        super.init()
        // Faded by a layer around it, each of its layers fades on its own: a group would be drawn off screen,
        // where the backdrop has nothing behind it.
        allowsGroupOpacity = false
        addSublayer(backdropLayer)
        if let highlightLayer = glassParts?.highlightLayer {
            addSublayer(highlightLayer)
        }
        layOutShape()
    }

    /// A copy for the presentation tree, sharing the model's sublayers.
    override init(layer: Any) {
        let other = layer as? SpringboardGlassLayer
        appearance = other?.appearance ?? .light
        groupName = other?.groupName ?? ""
        components = other?.components ?? .system
        glassParts = other?.glassParts
        backdropLayer = other?.backdropLayer ?? CALayer()
        parameters = other?.parameters
        glassUnavailableReason = other?.glassUnavailableReason
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    // MARK: - Building

    /// Why the glass could not be built, for the log.
    private struct GlassUnavailable: Error {
        let reason: String
    }

    /// The glass's layers and the parameters they start with; why not, when this system cannot build them.
    private static func makeGlass(
        components: Components,
        appearance: Appearance,
        groupName: String
    ) -> Result<(parts: GlassParts, parameters: SpringboardGlassParameters), GlassUnavailable> {
        guard let parameters = SpringboardGlassParameters.regular(
            appearance: appearance,
            shapeSize: .zero,
            operatingSystemMajorVersion: components.operatingSystemMajorVersion
        ) else {
            return .failure(GlassUnavailable(reason: "no glass parameters for macOS \(components.operatingSystemMajorVersion)"))
        }
        let missingClassNames = components.requiredClassNames.filter { NSClassFromString($0) == nil }
        guard missingClassNames.isEmpty else {
            return .failure(GlassUnavailable(reason: "missing classes \(missingClassNames.joined(separator: ", "))"))
        }
        // An unknown type still makes a filter, one with no inputs.
        guard let filter = CAFilter(type: components.filterType), filter.inputKeys.contains("inputSourceSublayerName") else {
            return .failure(GlassUnavailable(reason: "no \(components.filterType) filter"))
        }
        let inputKeys = Set(filter.inputKeys)
        for (inputName, input) in parameters.filterInputs where inputKeys.contains(inputName) {
            filter.setValue(input.objectValue, forKey: inputName)
        }
        filter.setValue(signedDistanceFieldLayerName, forKey: "inputSourceSublayerName")

        let backdropLayer = CABackdropLayer()
        backdropLayer.groupName = groupName
        backdropLayer.windowServerAware = false
        backdropLayer.scale = parameters.backdropScale
        backdropLayer.marginWidth = parameters.backdropMarginWidth
        backdropLayer.filters = [filter]

        let signedDistanceFieldLayer = CASDFLayer()
        signedDistanceFieldLayer.name = signedDistanceFieldLayerName
        signedDistanceFieldLayer.effect = makeOutputEffect(parameters)
        signedDistanceFieldLayer.smoothness = parameters.smoothness
        let elementLayer = CASDFElementLayer()
        elementLayer.cornerCurve = .continuous
        signedDistanceFieldLayer.addSublayer(elementLayer)
        backdropLayer.addSublayer(signedDistanceFieldLayer)

        let (highlightLayer, highlightElementLayer) = parameters.highlight.flatMap(makeHighlight) ?? (nil, nil)
        let parts = GlassParts(
            backdropLayer: backdropLayer,
            signedDistanceFieldLayer: signedDistanceFieldLayer,
            elementLayer: elementLayer,
            highlightLayer: highlightLayer,
            highlightElementLayer: highlightElementLayer
        )
        return .success((parts, parameters))
    }

    /// The highlight's field and the element that gives it the shape; nil, having logged why, when this system
    /// has no such effect or filter. The glass is drawn without it then.
    private static func makeHighlight(_ highlight: SpringboardGlassParameters.Highlight) -> (CASDFLayer, CASDFElementLayer)? {
        guard NSClassFromString("CASDFKeyFillHighlightEffect") != nil else {
            logMissingHighlight(reason: "no CASDFKeyFillHighlightEffect")
            return nil
        }
        guard let filter = CAFilter(type: highlightFilterName), filter.inputKeys.contains("inputColorMatrix") else {
            logMissingHighlight(reason: "no \(highlightFilterName) filter")
            return nil
        }
        filter.setValue(QuartzCorePrivate.colorMatrixValue(highlight.colorMatrix), forKey: "inputColorMatrix")
        filter.setValue(highlight.colorMatrixClamp, forKey: "inputClamp")

        let highlightLayer = CASDFLayer()
        highlightLayer.smoothness = highlight.smoothness
        highlightLayer.effect = makeHighlightEffect(highlight)
        highlightLayer.filters = [filter]
        let highlightElementLayer = CASDFElementLayer()
        highlightElementLayer.cornerCurve = .continuous
        highlightLayer.addSublayer(highlightElementLayer)
        return (highlightLayer, highlightElementLayer)
    }

    private static func makeHighlightEffect(_ highlight: SpringboardGlassParameters.Highlight) -> CASDFKeyFillHighlightEffect {
        let effect = CASDFKeyFillHighlightEffect()
        effect.keyColor = highlight.keyColor.colorValue
        effect.keyHeight = highlight.keyHeight
        effect.keyAngle = angleInThisLayerTree(readAngle: highlight.keyAngle)
        effect.keySpread = highlight.keySpread
        effect.keyAmount = highlight.keyAmount
        effect.keyHeightScale = highlight.keyHeightScale
        effect.keyHeightOffset = highlight.keyHeightOffset
        effect.keySpreadScale = highlight.keySpreadScale
        effect.keySpreadOffset = highlight.keySpreadOffset
        effect.fillColor = highlight.fillColor.colorValue
        effect.fillHeight = highlight.fillHeight
        effect.fillAngle = angleInThisLayerTree(readAngle: highlight.fillAngle)
        effect.fillSpread = highlight.fillSpread
        effect.fillAmount = highlight.fillAmount
        effect.fillHeightScale = highlight.fillHeightScale
        effect.fillHeightOffset = highlight.fillHeightOffset
        effect.fillSpreadScale = highlight.fillSpreadScale
        effect.fillSpreadOffset = highlight.fillSpreadOffset
        effect.curvature = highlight.curvature
        effect.global = highlight.isGlobal
        // 27's alone: 26's effect has no diffuse scales.
        if let diffuseScales = highlight.diffuseScales,
           effect.responds(to: #selector(setter: CASDFKeyFillHighlightEffect.diffuseHeightScale)) {
            effect.diffuseHeightScale = diffuseScales.height
            effect.diffuseAmountScale = diffuseScales.amount
            effect.diffuseSpreadScale = diffuseScales.spread
        }
        return effect
    }

    /// A highlight angle as read off `NSGlassEffectView`, turned for this layer tree. The system's highlight
    /// lies in SwiftUI's layer tree, whose y runs down; this one's runs up, so the same angle lights the mirror
    /// image top to bottom — 26's −45° and 135° the top-right and bottom-left instead of the top-left and
    /// bottom-right. Mirroring top to bottom takes an angle θ to π − θ.
    static func angleInThisLayerTree(readAngle: Double) -> Double {
        .pi - readAngle
    }

    private static func makeOutputEffect(_ parameters: SpringboardGlassParameters) -> CASDFOutputEffect {
        let outputEffect = CASDFOutputEffect()
        outputEffect.minimum = parameters.outputMinimum
        outputEffect.maximum = parameters.outputMaximum
        return outputEffect
    }

    /// macOS 15's blur behind the shape, clipped to its corners. Touches no glass class by name: they may
    /// be what is missing.
    private static func makeFallback(groupName: String) -> CALayer {
        let backdropLayer = QuartzCorePrivate.makeBackdropLayer()
        if backdropLayer.responds(to: NSSelectorFromString("setGroupName:")) {
            backdropLayer.setValue(groupName, forKey: "groupName")
        }
        backdropLayer.filters = QuartzCorePrivate.blurAndSaturationFilters()
        backdropLayer.masksToBounds = true
        backdropLayer.cornerCurve = .continuous
        return backdropLayer
    }

    /// Whether the missing highlight has been logged in this process.
    private static let hasLoggedMissingHighlight = OSAllocatedUnfairLock(initialState: false)

    private static func logMissingHighlight(reason: String) {
        let isFirst = hasLoggedMissingHighlight.withLock { hasLogged in
            defer { hasLogged = true }
            return !hasLogged
        }
        guard isFirst else { return }
        #log(.error, "Glass highlight unavailable, drawing the glass without it: \(reason, privacy: .public)")
    }

    private static func logFallback(reason: String) {
        let isFirst = hasLoggedFallback.withLock { hasLogged in
            defer { hasLogged = true }
            return !hasLogged
        }
        guard isFirst else { return }
        #log(.error, "Glass unavailable, drawing macOS 15's blur instead: \(reason, privacy: .public)")
    }

    // MARK: - Shape

    /// A shape of the glass: where it is, in this layer, and how round its corners are.
    package struct Shape: Equatable, Sendable {
        package var frame: CGRect
        package var cornerRadius: CGFloat

        package init(frame: CGRect, cornerRadius: CGFloat) {
            self.frame = frame
            self.cornerRadius = cornerRadius
        }
    }

    /// The key an animation of `keyPath` made by ``animateShape(from:to:animation:)`` goes under, on whichever of
    /// the glass's layers has that key path.
    package static func shapeAnimationKey(for keyPath: String) -> String {
        "SpringboardGlassLayer.\(keyPath)"
    }

    /// Moves the shape to `end` by animations that `makeAnimation` makes — a spring, say, which a transaction
    /// cannot give — one for each key path of the glass's layers that follows the shape: the positions and
    /// bounds of the backdrop, the field, the highlight and their elements, the elements' corners, the field's
    /// reach and the highlight's spread, and the filter's inputs that depend on the shape's size. They start
    /// from `start`, or from what shows now when it is nil, so a shape turned back halfway leaves from where it
    /// is. The model takes `end` at once. The fallback's
    /// blur moves the same way, by its position, bounds and corners.
    package func animateShape(from start: Shape?, to end: Shape, animation makeAnimation: (_ keyPath: String) -> CABasicAnimation) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let start {
            shapeFrame = start.frame
            shapeCornerRadius = start.cornerRadius
        }
        let startValues = animatedKeyPaths.map { property in
            start == nil ? Self.shownValue(of: property.layer, at: property.keyPath) : property.layer.value(forKeyPath: property.keyPath)
        }
        shapeFrame = end.frame
        shapeCornerRadius = end.cornerRadius
        CATransaction.commit()

        for (property, startValue) in zip(animatedKeyPaths, startValues) {
            let animation = makeAnimation(property.keyPath)
            animation.fromValue = startValue
            animation.toValue = property.layer.value(forKeyPath: property.keyPath)
            property.layer.add(animation, forKey: Self.shapeAnimationKey(for: property.keyPath))
        }
    }

    /// What follows the shape, layer by layer: what ``animateShape(from:to:animation:)`` animates.
    private var animatedKeyPaths: [(layer: CALayer, keyPath: String)] {
        guard let glassParts else {
            return ["position", "bounds", "cornerRadius"].map { (backdropLayer, $0) }
        }
        var geometry: [(layer: CALayer, keyPath: String)] = [
            (glassParts.backdropLayer, "position"), (glassParts.backdropLayer, "bounds"),
            (glassParts.signedDistanceFieldLayer, "position"), (glassParts.signedDistanceFieldLayer, "bounds"),
            (glassParts.elementLayer, "position"), (glassParts.elementLayer, "bounds"), (glassParts.elementLayer, "cornerRadius"),
            (glassParts.signedDistanceFieldLayer, "effect.maximum"),
        ]
        if let highlightLayer = glassParts.highlightLayer, let highlightElementLayer = glassParts.highlightElementLayer {
            geometry += [
                (highlightLayer, "position"), (highlightLayer, "bounds"),
                (highlightElementLayer, "position"), (highlightElementLayer, "bounds"), (highlightElementLayer, "cornerRadius"),
                (highlightLayer, "effect.keySpread"), (highlightLayer, "effect.fillSpread"),
            ]
        }
        // The inputs that change with the shape's size are numbers; the filter has those it takes.
        let filterInputNames = Set((glassParts.backdropLayer.filters?.first as? CAFilter)?.inputKeys ?? [])
        let numberInputNames = (parameters?.filterInputs ?? [:])
            .compactMap { inputName, input -> String? in
                guard case .number = input, filterInputNames.contains(inputName) else { return nil }
                return inputName
            }
            .sorted()
        return geometry + numberInputNames.map { (glassParts.backdropLayer, "filters.\(Self.filterName).\($0)") }
    }

    /// `keyPath` of `layer` as it shows now: from its presentation copy, or the layer itself before it has
    /// been shown.
    private static func shownValue(of layer: CALayer, at keyPath: String) -> Any? {
        (layer.presentation() ?? layer).value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
    }

    private func layOutShape() {
        guard let glassParts else {
            backdropLayer.frame = shapeFrame
            backdropLayer.cornerRadius = shapeCornerRadius
            return
        }
        if let newParameters = SpringboardGlassParameters.regular(
            appearance: appearance,
            shapeSize: shapeFrame.size,
            operatingSystemMajorVersion: components.operatingSystemMajorVersion
        ) {
            apply(newParameters, to: glassParts)
        }
        let margin = CGFloat(parameters?.backdropMarginWidth ?? 0)
        glassParts.backdropLayer.frame = shapeFrame.insetBy(dx: -margin, dy: -margin)
        glassParts.signedDistanceFieldLayer.frame = glassParts.backdropLayer.bounds
        glassParts.elementLayer.frame = CGRect(x: margin, y: margin, width: shapeFrame.width, height: shapeFrame.height)
        glassParts.elementLayer.cornerRadius = shapeCornerRadius
        if let highlightLayer = glassParts.highlightLayer, let highlightElementLayer = glassParts.highlightElementLayer {
            highlightLayer.frame = shapeFrame
            highlightElementLayer.frame = highlightLayer.bounds
            highlightElementLayer.cornerRadius = shapeCornerRadius
        }
    }

    /// Puts into the filter, the backdrop, the field and the highlight what differs from the parameters in them
    /// now. An effect changes as a whole, by a new one: its layer takes a changed effect only when it is set.
    private func apply(_ newParameters: SpringboardGlassParameters, to glassParts: GlassParts) {
        guard let oldParameters = parameters, newParameters != oldParameters else { return }
        let glassBackdropLayer = glassParts.backdropLayer
        let filterInputNames = Set((glassBackdropLayer.filters?.first as? CAFilter)?.inputKeys ?? [])
        let changedInputNames = Set(oldParameters.filterInputs.keys).union(newParameters.filterInputs.keys).filter {
            oldParameters.filterInputs[$0] != newParameters.filterInputs[$0] && filterInputNames.contains($0)
        }
        for inputName in changedInputNames {
            glassBackdropLayer.setValue(newParameters.filterInputs[inputName]?.objectValue, forKeyPath: "filters.\(Self.filterName).\(inputName)")
        }
        glassBackdropLayer.scale = newParameters.backdropScale
        glassBackdropLayer.marginWidth = newParameters.backdropMarginWidth
        if newParameters.outputMinimum != oldParameters.outputMinimum || newParameters.outputMaximum != oldParameters.outputMaximum {
            glassParts.signedDistanceFieldLayer.effect = Self.makeOutputEffect(newParameters)
        }
        if let highlightLayer = glassParts.highlightLayer, let highlight = newParameters.highlight, highlight != oldParameters.highlight {
            highlightLayer.effect = Self.makeHighlightEffect(highlight)
        }
        parameters = newParameters
    }
}
