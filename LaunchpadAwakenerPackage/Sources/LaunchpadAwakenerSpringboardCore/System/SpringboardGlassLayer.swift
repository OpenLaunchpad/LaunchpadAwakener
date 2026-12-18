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
/// `CASDFLayer` sublayer named `@0` holding one `CASDFElementLayer`. Being a plain layer of the tree, it
/// scales and fades with the layers around it and goes between any two of them, which an
/// `NSGlassEffectView` subview cannot.
///
/// - The backdrop is not window-server aware: it bends and blurs this window's own layers beneath it, not
///   other apps' windows.
/// - The backdrop's frame is the shape's, reaching past it by the parameters' margin. macOS 27's
///   `sourceSublayerDefinesBounds`, which would size it from the shape, is not on 26.
/// - Changes to `shapeFrame` and `shapeCornerRadius` move the backdrop, the field and the element
///   together, animated by the current transaction as any layer's are; disable actions to set them at
///   once. For an animation a transaction cannot give, such as a spring, ``animateShape(from:to:animation:)``
///   adds one made by the caller to everything that follows the shape.
/// - No highlight: the system shows its only while the window is key, and the springboard's never is.
/// - When this system cannot build the glass — a class or the filter missing, or a macOS before 26 —
///   it shows macOS 15's blur with the same corners instead, and says so in the log once.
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

    /// The group every glass of the springboard shares, as `NSGlassEffectView`s of one kind share theirs.
    static let springboardGroupName = "com.MxIris.LaunchpadAwakener.glass"
    /// The filter's type, and its name in key paths: a filter is named after its type.
    static let filterName = "glassBackground"
    /// The name by which the filter finds the field.
    static let signedDistanceFieldLayerName = "@0"

    /// Whether the fallback has been logged in this process.
    private static let hasLoggedFallback = OSAllocatedUnfairLock(initialState: false)

    /// The glass's layers, which exist only together.
    private struct GlassParts {
        let backdropLayer: CABackdropLayer
        let signedDistanceFieldLayer: CASDFLayer
        let elementLayer: CASDFElementLayer
    }

    package let appearance: Appearance
    package let groupName: String
    private let components: Components
    private let glassParts: GlassParts?
    /// The backdrop: the glass's, or the fallback's.
    let backdropLayer: CALayer
    /// The parameters in the filter now, for the current shape's size; nil in the fallback.
    private(set) var parameters: SpringboardGlassParameters?

    /// False when this system could not build the glass, and the layer shows 15's blur instead.
    package var isGlass: Bool {
        glassParts != nil
    }

    var signedDistanceFieldLayer: CASDFLayer? {
        glassParts?.signedDistanceFieldLayer
    }

    var elementLayer: CASDFElementLayer? {
        glassParts?.elementLayer
    }

    /// The shape, in this layer's coordinates. Set inside an animated transaction to animate it, together
    /// with the backdrop that follows it.
    package var shapeFrame: CGRect = .zero {
        didSet { layOutShape() }
    }

    package var shapeCornerRadius: CGFloat = 0 {
        didSet { layOutShape() }
    }

    package init(appearance: Appearance, groupName: String, components: Components = .system) {
        self.appearance = appearance
        self.groupName = groupName
        self.components = components
        let initialParameters = SpringboardGlassParameters.regular(
            appearance: appearance,
            shapeSize: .zero,
            operatingSystemMajorVersion: components.operatingSystemMajorVersion
        )
        if let initialParameters, let glassParts = Self.makeGlass(components: components, parameters: initialParameters, groupName: groupName) {
            self.glassParts = glassParts
            backdropLayer = glassParts.backdropLayer
            parameters = initialParameters
        } else {
            if initialParameters == nil {
                Self.logFallback(reason: "no glass parameters for macOS \(components.operatingSystemMajorVersion)")
            }
            glassParts = nil
            backdropLayer = Self.makeFallback(groupName: groupName)
        }
        super.init()
        addSublayer(backdropLayer)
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
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    // MARK: - Building

    /// The glass's layers; nil, having logged why, when this system cannot build them.
    private static func makeGlass(components: Components, parameters: SpringboardGlassParameters, groupName: String) -> GlassParts? {
        let missingClassNames = components.requiredClassNames.filter { NSClassFromString($0) == nil }
        guard missingClassNames.isEmpty else {
            logFallback(reason: "missing classes \(missingClassNames.joined(separator: ", "))")
            return nil
        }
        // An unknown type still makes a filter, one with no inputs.
        guard let filter = CAFilter(type: components.filterType), filter.inputKeys.contains("inputSourceSublayerName") else {
            logFallback(reason: "no \(components.filterType) filter")
            return nil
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

        let outputEffect = CASDFOutputEffect()
        outputEffect.minimum = parameters.outputMinimum
        outputEffect.maximum = parameters.outputMaximum
        let signedDistanceFieldLayer = CASDFLayer()
        signedDistanceFieldLayer.name = signedDistanceFieldLayerName
        signedDistanceFieldLayer.effect = outputEffect
        signedDistanceFieldLayer.smoothness = parameters.smoothness
        let elementLayer = CASDFElementLayer()
        elementLayer.cornerCurve = .continuous
        signedDistanceFieldLayer.addSublayer(elementLayer)
        backdropLayer.addSublayer(signedDistanceFieldLayer)
        return GlassParts(backdropLayer: backdropLayer, signedDistanceFieldLayer: signedDistanceFieldLayer, elementLayer: elementLayer)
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
    /// bounds of the backdrop, the field and the element, the element's corners, and the filter's inputs
    /// that depend on the shape's size. They start from `start`, or from what shows now when it is nil, so
    /// a shape turned back halfway leaves from where it is. The model takes `end` at once. The fallback's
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
        let geometry: [(layer: CALayer, keyPath: String)] = [
            (glassParts.backdropLayer, "position"), (glassParts.backdropLayer, "bounds"),
            (glassParts.signedDistanceFieldLayer, "position"), (glassParts.signedDistanceFieldLayer, "bounds"),
            (glassParts.elementLayer, "position"), (glassParts.elementLayer, "bounds"), (glassParts.elementLayer, "cornerRadius"),
        ]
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
            apply(newParameters, to: glassParts.backdropLayer)
        }
        let margin = CGFloat(parameters?.backdropMarginWidth ?? 0)
        glassParts.backdropLayer.frame = shapeFrame.insetBy(dx: -margin, dy: -margin)
        glassParts.signedDistanceFieldLayer.frame = glassParts.backdropLayer.bounds
        glassParts.elementLayer.frame = CGRect(x: margin, y: margin, width: shapeFrame.width, height: shapeFrame.height)
        glassParts.elementLayer.cornerRadius = shapeCornerRadius
    }

    /// Puts into the filter and the backdrop what differs from the parameters in them now.
    private func apply(_ newParameters: SpringboardGlassParameters, to glassBackdropLayer: CABackdropLayer) {
        guard let oldParameters = parameters, newParameters != oldParameters else { return }
        let filterInputNames = Set((glassBackdropLayer.filters?.first as? CAFilter)?.inputKeys ?? [])
        let changedInputNames = Set(oldParameters.filterInputs.keys).union(newParameters.filterInputs.keys).filter {
            oldParameters.filterInputs[$0] != newParameters.filterInputs[$0] && filterInputNames.contains($0)
        }
        for inputName in changedInputNames {
            glassBackdropLayer.setValue(newParameters.filterInputs[inputName]?.objectValue, forKeyPath: "filters.\(Self.filterName).\(inputName)")
        }
        glassBackdropLayer.scale = newParameters.backdropScale
        glassBackdropLayer.marginWidth = newParameters.backdropMarginWidth
        parameters = newParameters
    }
}
