import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import QuartzCore

/// The iOS style's icons flying into their cells as the springboard opens: iOS 27.2's unlock animation,
/// `SBCoverSheetIconFlyInAnimator` with `CSCoverSheetFlyInSettings`. Its numbers are a ``Configuration``;
/// the ones below are ``Configuration/standard``'s, and where iOS has them from.
///
/// Two springs move every icon of the page in front. The spread `s` — 0 spread out, 1 in place — puts an
/// icon at `C + (P − C)·(1 + f − f·s)`, `P` its cell's centre, `f` the spread factor, 0.7, and `C` the icon
/// area's centre raised by 16 points (`_effectiveCenterPoint`, `0x224D13298`); it springs with damping ratio
/// 1 and response 0.36 s (`_setFlyInResponseMultiplier:`, `0x2244FA690`). Each icon also springs from a
/// depth to `zPosition` 0 under the icon area's perspective of −1/5082.2 (`0x224D1328C`), an eye 5082.2
/// points in front, with damping ratio 0.82 and a response that grows with its distance from `C`
/// (`_responseForPoint:center:`, `0x224D13BF0`), so that the outer icons arrive later, and shrinks to its
/// size by perspective alone. The icon area blurs by 6 points, clearing with the spread (`0x224D147A0`).
///
/// SpringBoard's depth starts at 10 000, behind the eye: an icon appears only once it has come nearer
/// than 5082 points, and that first frame draws it at several, even hundreds of times its size, the one
/// nearest the centre first and alone, as the perspective throws the others off the screen. On iOS the
/// Cover Sheet still covers that moment; Launchpad has nothing over it, and it flashes up. So the depth
/// starts where the perspective draws every icon at three times its size (``Configuration/startScale``):
/// from the first frame, as the springboard fades in, every icon shows and shrinks to its size.
///
/// Flying out is the same backwards: the spread springs from 1 to 0 with the same spring, each icon's depth
/// from 0 towards the eye with a response that shrinks with the distance instead, to no less than 0.12 s, so
/// the outer icons leave first; the icon area blurs up to 10 points and fades by the square of the spread
/// (`0x224D14798`). Unlike SpringBoard's, the depth stops halfway to the eye (``Configuration/exitScale``),
/// so an icon grows to twice its size at most and never passes behind the eye. The springboard goes when
/// its fade ends, as 15's does, while the slowest springs are still settling: by then nothing of them
/// shows. A pinch sets the spread itself, frame by frame, with the depth left at 0.
///
/// The grid sets every icon's frame itself, with actions disabled, so the springs go on what it never
/// sets: an additive translation of the icon's `transform` and an additive `zPosition`, the icon's own
/// values staying identity and 0. Flying in, they end at 0 and are removed once they have settled; flying
/// out, they hold where they end until the springboard is gone. Jiggle's shakes stay on the icon's
/// `jitterLayer`, and a hover still sets the icon's own `transform`; an icon picked up while still flying
/// in stops flying (``stopFlying(_:)``), so that it follows the pointer.
package struct SpringboardFlyIn {
    /// How one icon moves: where its spread starts and how its depth springs.
    package struct ItemMotion: Equatable {
        /// The translation at spread 0, `(P − C)·f`, in the icon's superlayer.
        package let startTranslation: CGVector
        /// `depthResponse ± depthResponseGrowth · (min(d / R, 1))³`: plus flying in, minus flying out (at
        /// least ``Configuration/minimumExitDepthResponse``).
        package let zResponse: CFTimeInterval
        /// ``Configuration/depthDampingRatio``: iOS's for opening by a key or a click; it lowered it for
        /// fast swipes.
        package let zDampingRatio: CGFloat
    }

    /// The longer side of the 13-inch iPad, 1376 points, on which iOS's ``Configuration/referenceRadius``
    /// holds; a Mac scales that radius by its own screen's longer side.
    static let referenceScreenLongerSide: CGFloat = 1376

    /// The numbers this fly-in was made with.
    package let configuration: Configuration
    /// `C`: the icon area's centre, raised by ``Configuration/centerRaise``.
    package let center: CGPoint
    /// `R`: the distance from `C` beyond which an icon's depth response no longer grows.
    package let radius: CGFloat

    /// - Parameters:
    ///   - iconAreaBounds: The icon area — the page's grid — in the coordinates of the icons' superlayer,
    ///     y up.
    ///   - screenSize: The screen the springboard shows on.
    ///   - configuration: The fly-in's numbers.
    package init(iconAreaBounds: CGRect, screenSize: CGSize, configuration: Configuration) {
        self.configuration = configuration
        center = CGPoint(x: iconAreaBounds.midX, y: iconAreaBounds.midY + configuration.centerRaise)
        radius = configuration.referenceRadius * max(screenSize.width, screenSize.height) / Self.referenceScreenLongerSide
    }

    /// How the icon whose cell is centred on `position` moves.
    package func motion(forItemAt position: CGPoint, isEntering: Bool) -> ItemMotion {
        let offset = CGVector(dx: position.x - center.x, dy: position.y - center.y)
        let distance = (offset.dx * offset.dx + offset.dy * offset.dy).squareRoot()
        let reach = radius > 0 ? min(distance / radius, 1) : 1
        let responseChange = configuration.depthResponseGrowth * CFTimeInterval(reach * reach * reach)
        let zResponse = isEntering
            ? configuration.depthResponse + responseChange
            : max(configuration.depthResponse - responseChange, configuration.minimumExitDepthResponse)
        return ItemMotion(
            startTranslation: CGVector(dx: offset.dx * configuration.spreadFactor, dy: offset.dy * configuration.spreadFactor),
            zResponse: zResponse,
            zDampingRatio: configuration.depthDampingRatio
        )
    }

    /// A spring of `response` seconds and `dampingRatio`, as UIKit and SwiftUI give them, in Core
    /// Animation's terms: mass 1, stiffness (2π / response)², damping 4π · dampingRatio / response. It
    /// lasts until it has settled.
    package static func springAnimation(keyPath: String, response: CFTimeInterval, dampingRatio: CGFloat) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = pow(2 * .pi / CGFloat(response), 2)
        animation.damping = 4 * .pi * dampingRatio / CGFloat(response)
        animation.initialVelocity = 0
        animation.duration = animation.settlingDuration
        return animation
    }
}

// MARK: - The numbers

extension SpringboardFlyIn {
    /// The fly-in's numbers. ``standard`` is what Launchpad uses unless `springboard-fly-in-*` keys say
    /// otherwise.
    package struct Configuration: Equatable, Sendable {
        /// How large the perspective draws each icon as it starts flying in. SpringBoard starts behind the
        /// eye, which flashes up on a Mac (see ``SpringboardFlyIn``); 3.
        package var startScale: CGFloat
        /// How much farther from `C` than its cell an icon starts: 0.7.
        package var spreadFactor: CGFloat
        /// How far above the icon area's centre the icons gather from: 16 points.
        package var centerRaise: CGFloat
        /// How far in front of the icons the perspective puts the eye: an icon at this depth would be
        /// infinitely large, and beyond it is behind the eye and not drawn. iOS's perspective is −1/5082.2,
        /// so 5082.2.
        package var eyeDistance: CGFloat
        /// The spread spring's response: 0.36 s.
        package var spreadResponse: CFTimeInterval
        /// The spread spring's damping ratio: 1, critically damped.
        package var spreadDampingRatio: CGFloat
        /// The depth spring's response for an icon right at `C`: 0.42 s.
        package var depthResponse: CFTimeInterval
        /// How much the depth spring's response grows, flying in, or shrinks, flying out, for an icon at `R`
        /// or beyond, by the cube of its distance's share of `R` nearer in: 1/1.4 s.
        package var depthResponseGrowth: CFTimeInterval
        /// The depth spring's damping ratio: 0.82, iOS's for opening by a key or a click.
        package var depthDampingRatio: CGFloat
        /// The least the depth spring's response shrinks to flying out: 0.12 s.
        package var minimumExitDepthResponse: CFTimeInterval
        /// iOS's distance at which the depth response stops growing on the 13-inch iPad, whose longer side is
        /// ``SpringboardFlyIn/referenceScreenLongerSide``: 666 points.
        package var referenceRadius: CGFloat
        /// How large the perspective draws each icon where its depth springs to flying out: 2, halfway to the
        /// eye. SpringBoard flies its icons out to 10 000 like they fly in, but on iOS that happens under the
        /// Cover Sheet, which hides the icons as they sweep past the eye; Launchpad uncovers the desktop
        /// instead, and icons flown past the eye would sweep across the whole screen and be gone within a
        /// tenth of a second.
        package var exitScale: CGFloat
        /// The icon area's blur at spread 0 flying in: 6 points.
        package var entranceBlurRadius: CGFloat
        /// The icon area's blur at spread 0 flying out, and at the start of a pinch: 10 points.
        package var exitBlurRadius: CGFloat

        /// 1.3.2's fly-in.
        package static let standard = Configuration(
            startScale: 3,
            spreadFactor: 0.7,
            centerRaise: 16,
            eyeDistance: 5082.2,
            spreadResponse: 0.36,
            spreadDampingRatio: 1,
            depthResponse: 0.42,
            depthResponseGrowth: 1 / 1.4,
            depthDampingRatio: 0.82,
            minimumExitDepthResponse: 0.12,
            referenceRadius: 666,
            exitScale: 2,
            entranceBlurRadius: 6,
            exitBlurRadius: 10
        )

        /// The icons' superlayer's perspective, `m34`: −1 / ``eyeDistance``.
        package var perspective: CGFloat {
            -1 / eyeDistance
        }

        /// Where the perspective draws an icon at `scale` times its size: eyeDistance · (1 − 1 / scale).
        package func depth(forScale scale: CGFloat) -> CGFloat {
            eyeDistance * (1 - 1 / scale)
        }
    }
}

// MARK: - The keys that override the numbers

extension SpringboardFlyIn.Configuration {
    /// One of the numbers, with the `com.apple.dock` key that overrides it and the values that key may take:
    /// `defaults write com.apple.dock springboard-fly-in-start-scale -float 2`, read the next time the
    /// springboard opens.
    package struct Parameter: Sendable {
        /// The key's name after `springboard-fly-in-`, such as `start-scale`.
        package let name: String
        /// The field it overrides.
        package let field: PartialKeyPath<SpringboardFlyIn.Configuration> & Sendable
        /// The values taken. It keeps out only what would break the animation or make no sense — a response
        /// of 0, a damping ratio above 1, a start smaller than the icon — never what merely looks odd.
        package let range: ClosedRange<Double>
        private let read: @Sendable (SpringboardFlyIn.Configuration) -> Double
        private let write: @Sendable (inout SpringboardFlyIn.Configuration, Double) -> Void

        init<Value: BinaryFloatingPoint & Sendable>(
            _ name: String,
            _ field: WritableKeyPath<SpringboardFlyIn.Configuration, Value> & Sendable,
            _ range: ClosedRange<Double>
        ) {
            self.name = name
            self.field = field
            self.range = range
            read = { configuration in Double(configuration[keyPath: field]) }
            write = { configuration, value in configuration[keyPath: field] = Value(value) }
        }

        /// `springboard-fly-in-<name>`.
        package var key: String {
            "springboard-fly-in-\(name)"
        }

        /// The field's value in `configuration`.
        package func value(in configuration: SpringboardFlyIn.Configuration) -> Double {
            read(configuration)
        }

        /// Sets the field in `configuration` to `value`, whether or not it is in ``range``.
        package func setValue(_ value: Double, in configuration: inout SpringboardFlyIn.Configuration) {
            write(&configuration, value)
        }
    }

    /// Every number, in the order the logs list them.
    package static let parameters: [Parameter] = [
        Parameter("start-scale", \.startScale, 1 ... 20),
        Parameter("spread-factor", \.spreadFactor, 0 ... 5),
        Parameter("center-raise", \.centerRaise, -500 ... 500),
        Parameter("eye-distance", \.eyeDistance, 100 ... 100_000),
        Parameter("spread-response", \.spreadResponse, 0.01 ... 5),
        Parameter("spread-damping-ratio", \.spreadDampingRatio, 0.05 ... 1),
        Parameter("depth-response", \.depthResponse, 0.01 ... 5),
        Parameter("depth-response-growth", \.depthResponseGrowth, 0 ... 5),
        Parameter("depth-damping-ratio", \.depthDampingRatio, 0.05 ... 1),
        Parameter("minimum-exit-depth-response", \.minimumExitDepthResponse, 0.01 ... 5),
        Parameter("reference-radius", \.referenceRadius, 1 ... 10000),
        Parameter("exit-scale", \.exitScale, 1 ... 20),
        Parameter("entrance-blur", \.entranceBlurRadius, 0 ... 100),
        Parameter("exit-blur", \.exitBlurRadius, 0 ... 100),
    ]

    /// The numbers that differ from ``standard``, as the logs show them: `start-scale 2, exit-blur 4`;
    /// nil when there are none.
    package var differencesFromStandardDescription: String? {
        let differences = Self.parameters.compactMap { parameter -> String? in
            let value = parameter.value(in: self)
            guard value != parameter.value(in: .standard) else { return nil }
            return "\(parameter.name) \(Self.logDescription(of: value))"
        }
        return differences.isEmpty ? nil : differences.joined(separator: ", ")
    }

    /// A number as the logs show it: `2`, `0.5`, `5082.2`.
    static func logDescription(of value: Double) -> String {
        String(format: "%g", value)
    }
}

// MARK: - The spread over time

extension SpringboardFlyIn {
    /// The spread spring's value `time` seconds after it left `start`, at rest, for `end`: what a
    /// ``springAnimation(keyPath:response:dampingRatio:)`` of `response` and `dampingRatio` draws. With
    /// ω = 2π / response and ζ the damping ratio, critically damped (ζ = 1) that is
    /// `end + (start − end)·(1 + ωt)·e^(−ωt)`, and below it
    /// `end + (start − end)·e^(−ζωt)·(cos ω_d t + ζω / ω_d · sin ω_d t)` with ω_d = ω·√(1 − ζ²).
    package static func spread(
        atTime time: CFTimeInterval,
        from start: CGFloat,
        to end: CGFloat,
        response: CFTimeInterval,
        dampingRatio: CGFloat
    ) -> CGFloat {
        let angularFrequency = 2 * .pi / response
        let elapsed = max(time, 0)
        let ratio = Double(dampingRatio)
        let remaining: Double
        if ratio >= 1 {
            remaining = (1 + angularFrequency * elapsed) * exp(-angularFrequency * elapsed)
        } else {
            let dampedFrequency = angularFrequency * (1 - ratio * ratio).squareRoot()
            remaining = exp(-ratio * angularFrequency * elapsed)
                * (cos(dampedFrequency * elapsed) + ratio * angularFrequency / dampedFrequency * sin(dampedFrequency * elapsed))
        }
        return end + (start - end) * CGFloat(remaining)
    }
}

// MARK: - Animating

extension SpringboardFlyIn {
    static let translationAnimationKey = "SpringboardFlyIn.translation"
    static let depthAnimationKey = "SpringboardFlyIn.depth"
    static let blurAnimationKey = "SpringboardFlyIn.blur"
    static let opacityAnimationKey = "SpringboardFlyIn.opacity"
    /// The fly-in's blur goes by a name of its own, not the `gaussianBlur` a Gaussian blur gets from its
    /// type, so that a blur the grid has of its own is neither animated nor taken off with it.
    static let blurFilterName = "springboardFlyInBlur"
    static let blurRadiusKeyPath = "filters.\(blurFilterName).inputRadius"
    /// How many steps the page's fade by the square of the spread is drawn in.
    static let opacityKeyframeCount = 40

    /// Which way the icons fly.
    enum Direction {
        case entering
        case exiting
    }

    /// The icons' superlayer's `sublayerTransform`: `perspective` — −1/5082.2 as standard — with its
    /// vanishing point at the centre of `iconAreaLayer`'s bounds, wherever its anchor point is.
    static func perspectiveTransform(for iconAreaLayer: CALayer, perspective: CGFloat) -> CATransform3D {
        let bounds = iconAreaLayer.bounds
        let anchor = CGPoint(
            x: bounds.minX + iconAreaLayer.anchorPoint.x * bounds.width,
            y: bounds.minY + iconAreaLayer.anchorPoint.y * bounds.height
        )
        let vanishingPointOffset = CGVector(dx: bounds.midX - anchor.x, dy: bounds.midY - anchor.y)
        var perspectiveTransform = CATransform3DIdentity
        perspectiveTransform.m34 = perspective
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-vanishingPointOffset.dx, -vanishingPointOffset.dy, 0), perspectiveTransform),
            CATransform3DMakeTranslation(vanishingPointOffset.dx, vanishingPointOffset.dy, 0)
        )
    }

    /// The low-quality Gaussian blur iOS puts on its icon container, at radius 0, named ``blurFilterName``;
    /// nil if the system has none.
    static func makeBlurFilter() -> CAFilter? {
        guard
            let filterType = QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            let filter = CAFilter(type: filterType),
            filter.inputKeys.contains("inputRadius")
        else { return nil }
        filter.setValue(blurFilterName, forKey: "name")
        filter.setValue(0, forKey: "inputRadius")
        if filter.inputKeys.contains("inputQuality") {
            filter.setValue("low", forKey: "inputQuality")
        }
        return filter
    }

    /// The centre of an icon's cell in its superlayer: the centre of its frame, leaving out whatever
    /// transform it carries.
    static func cellCenter(of itemLayer: CALayer) -> CGPoint {
        let bounds = itemLayer.bounds
        return CGPoint(
            x: itemLayer.position.x + (0.5 - itemLayer.anchorPoint.x) * bounds.width,
            y: itemLayer.position.y + (0.5 - itemLayer.anchorPoint.y) * bounds.height
        )
    }

    /// A layer as it shows now: its presentation copy, or the layer itself before it has ever been shown.
    private static func shown(_ layer: CALayer) -> CALayer {
        layer.presentation() ?? layer
    }

    private static func blurFilter(of layer: CALayer) -> NSObject? {
        (layer.filters ?? []).lazy
            .compactMap { $0 as? NSObject }
            .first { $0.value(forKey: "name") as? String == blurFilterName }
    }

    /// The blur radius `pageLayer` shows now; 0 without the blur.
    static func currentBlurRadius(of pageLayer: CALayer) -> CGFloat {
        let radius = blurFilter(of: shown(pageLayer))?.value(forKey: "inputRadius") ?? blurFilter(of: pageLayer)?.value(forKey: "inputRadius")
        return (radius as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// Puts the blur on `pageLayer`, after whatever filters it has, unless it is there already, and sets its
    /// own radius to `radius`. False if the system has no such blur.
    private static func setBlur(on pageLayer: CALayer, radius: CGFloat) -> Bool {
        if blurFilter(of: pageLayer) == nil {
            guard let filter = makeBlurFilter() else { return false }
            pageLayer.filters = (pageLayer.filters ?? []) + [filter]
        }
        pageLayer.setValue(radius, forKeyPath: blurRadiusKeyPath)
        return true
    }

    /// Takes the blur off `pageLayer` by its name, leaving the grid's own filters.
    private static func removeBlur(from pageLayer: CALayer) {
        guard blurFilter(of: pageLayer) != nil else { return }
        let remainingFilters = (pageLayer.filters ?? []).filter { ($0 as? NSObject)?.value(forKey: "name") as? String != blurFilterName }
        pageLayer.filters = remainingFilters.isEmpty ? nil : remainingFilters
    }

    /// The page fading by the square of the spread as the spread springs from `startOpacity`'s square root
    /// to `endOpacity`'s: a spring cannot draw a square, so the curve is drawn in steps over the spread
    /// spring's settling duration. A spread spring damped less than critically overshoots; past 0 the page
    /// is hidden, past 1 fully shown, rather than the square showing it again.
    static func opacityAnimation(from startOpacity: CGFloat, to endOpacity: CGFloat, configuration: Configuration) -> CAKeyframeAnimation {
        let response = configuration.spreadResponse
        let dampingRatio = configuration.spreadDampingRatio
        let duration = springAnimation(keyPath: "opacity", response: response, dampingRatio: dampingRatio).settlingDuration
        let startSpread = max(startOpacity, 0).squareRoot()
        let endSpread = max(endOpacity, 0).squareRoot()
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.keyTimes = (0 ... opacityKeyframeCount).map { NSNumber(value: Double($0) / Double(opacityKeyframeCount)) }
        animation.values = (0 ... opacityKeyframeCount).map { step -> CGFloat in
            if step == opacityKeyframeCount { return endOpacity }
            let currentSpread = spread(
                atTime: duration * Double(step) / Double(opacityKeyframeCount),
                from: startSpread,
                to: endSpread,
                response: response,
                dampingRatio: dampingRatio
            )
            let shownSpread = min(max(currentSpread, 0), 1)
            return shownSpread * shownSpread
        }
        animation.calculationMode = .linear
        animation.duration = duration
        return animation
    }

    /// Flying out, a spring holds where it ends until the springboard is gone or flies in again from there.
    private static func holdingItsEnd(_ animation: CAAnimation) {
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
    }

    /// Flies the icons of one page in or out: `itemLayers`, all in `iconAreaLayer`, on `pageLayer`, which
    /// blurs — and flying out, fades by the square of the spread — with the spread.
    ///
    /// Every spring goes from where its layer shows now to where `direction` ends — or, flying into a
    /// springboard just built (`fromCurrentState` false), from the spread-out start: the icons
    /// ``Configuration/spreadFactor`` farther out where the perspective draws them at
    /// ``Configuration/startScale`` and the page blurred by ``Configuration/entranceBlurRadius``. So flying
    /// out of a springboard still flying in, or back in while it flies out, turns round where it is, and one
    /// direction's springs replace the other's.
    ///
    /// The layers' own values stay at rest: the icons' transforms identity and their `zPosition` 0, the page
    /// unblurred and opaque. Flying in, the springs end there and are removed once settled, and then the
    /// perspective and the blur come off too, unless something else has started meanwhile. Flying out, they
    /// hold where they end until the springboard is torn down.
    @MainActor
    static func animate(
        _ direction: Direction,
        of itemLayers: [CALayer],
        in iconAreaLayer: CALayer,
        page pageLayer: CALayer,
        screenSize: CGSize,
        fromCurrentState: Bool,
        configuration: Configuration
    ) {
        let flyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize, configuration: configuration)
        let isEntering = direction == .entering
        let motions = itemLayers.map { flyIn.motion(forItemAt: cellCenter(of: $0), isEntering: isEntering) }

        // Where everything starts, read before anything changes.
        let startTranslations: [CGVector] = zip(itemLayers, motions).map { itemLayer, motion in
            guard fromCurrentState else { return isEntering ? motion.startTranslation : .zero }
            let shownTransform = shown(itemLayer).transform
            return CGVector(dx: shownTransform.m41, dy: shownTransform.m42)
        }
        let startDepths: [CGFloat] = itemLayers.map { itemLayer in
            guard fromCurrentState else { return isEntering ? configuration.depth(forScale: configuration.startScale) : 0 }
            return shown(itemLayer).zPosition
        }
        let startBlurRadius = fromCurrentState ? currentBlurRadius(of: pageLayer) : (isEntering ? configuration.entranceBlurRadius : 0)
        let startOpacity = fromCurrentState ? CGFloat(shown(pageLayer).opacity) : 1
        let endBlurRadius: CGFloat = isEntering ? 0 : configuration.exitBlurRadius
        let endDepth: CGFloat = isEntering ? 0 : configuration.depth(forScale: configuration.exitScale)
        let endOpacity: CGFloat = isEntering ? 1 : 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconAreaLayer.sublayerTransform = perspectiveTransform(for: iconAreaLayer, perspective: configuration.perspective)
        let hasBlur = setBlur(on: pageLayer, radius: 0)
        pageLayer.opacity = 1
        if isEntering {
            CATransaction.setCompletionBlock { [weak iconAreaLayer, weak pageLayer] in
                MainActor.assumeIsolated {
                    guard let iconAreaLayer, let pageLayer else { return }
                    takeOffWhenSettled(iconAreaLayer: iconAreaLayer, pageLayer: pageLayer)
                }
            }
        }

        if hasBlur {
            // The blur keeps the spread's pace but never its bounce: a radius springing past 0 would
            // hand the filter a negative one.
            let blur = springAnimation(keyPath: blurRadiusKeyPath, response: configuration.spreadResponse, dampingRatio: 1)
            blur.fromValue = startBlurRadius
            blur.toValue = endBlurRadius
            if !isEntering {
                holdingItsEnd(blur)
            }
            pageLayer.add(blur, forKey: blurAnimationKey)
        }
        if abs(startOpacity - endOpacity) > 1e-6 {
            let fade = opacityAnimation(from: startOpacity, to: endOpacity, configuration: configuration)
            if !isEntering {
                holdingItsEnd(fade)
            }
            pageLayer.add(fade, forKey: opacityAnimationKey)
        } else {
            pageLayer.removeAnimation(forKey: opacityAnimationKey)
        }
        for ((itemLayer, motion), (startTranslation, startDepth)) in zip(zip(itemLayers, motions), zip(startTranslations, startDepths)) {
            itemLayer.transform = CATransform3DIdentity
            itemLayer.zPosition = 0

            let endTranslation = isEntering ? CGVector.zero : motion.startTranslation
            let translation = springAnimation(
                keyPath: "transform.translation",
                response: configuration.spreadResponse,
                dampingRatio: configuration.spreadDampingRatio
            )
            translation.fromValue = NSValue(size: CGSize(width: startTranslation.dx, height: startTranslation.dy))
            translation.toValue = NSValue(size: CGSize(width: endTranslation.dx, height: endTranslation.dy))
            translation.isAdditive = true

            let depth = springAnimation(keyPath: "zPosition", response: motion.zResponse, dampingRatio: motion.zDampingRatio)
            depth.fromValue = startDepth
            depth.toValue = endDepth
            depth.isAdditive = true

            if !isEntering {
                holdingItsEnd(translation)
                holdingItsEnd(depth)
            }
            itemLayer.add(translation, forKey: translationAnimationKey)
            itemLayer.add(depth, forKey: depthAnimationKey)
        }
        CATransaction.commit()
    }

    /// Takes the springs of a flight off one icon, leaving it where its own values put it: an icon picked
    /// up while still flying in would otherwise stay offset from the pointer until they settled.
    ///
    /// - Returns: Whether it was flying. Until the next commit its presentation still shows the flight, so
    ///   an implicit animation started now would set out from there.
    @discardableResult
    @MainActor
    static func stopFlying(_ itemLayer: CALayer) -> Bool {
        let wasFlying = itemLayer.animation(forKey: translationAnimationKey) != nil || itemLayer.animation(forKey: depthAnimationKey) != nil
        itemLayer.removeAnimation(forKey: translationAnimationKey)
        itemLayer.removeAnimation(forKey: depthAnimationKey)
        return wasFlying
    }

    /// Takes the perspective and the blur off once the icons have flown in, unless a new flight or a pinch
    /// is using them.
    @MainActor
    private static func takeOffWhenSettled(iconAreaLayer: CALayer, pageLayer: CALayer) {
        let iconsAreSettled = (iconAreaLayer.sublayers ?? []).allSatisfy { itemLayer in
            itemLayer.animation(forKey: depthAnimationKey) == nil && itemLayer.animation(forKey: translationAnimationKey) == nil
        }
        let pageIsSettled = pageLayer.animation(forKey: blurAnimationKey) == nil && pageLayer.animation(forKey: opacityAnimationKey) == nil
            && pageLayer.opacity == 1
        guard iconsAreSettled, pageIsSettled else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconAreaLayer.sublayerTransform = CATransform3DIdentity
        removeBlur(from: pageLayer)
        CATransaction.commit()
    }

    /// Sets the page as a pinch has it at `spread`, with no springs: the icons as far out as the spread
    /// puts them, the page blurred by up to ``Configuration/exitBlurRadius`` and faded by the square of the
    /// spread, as flying out has them — but the depth stays at 0. Springs of a flight still under way give way to the pinch, apart
    /// from the depth ones, which settle at 0 on their own.
    @MainActor
    static func setSpread(
        _ spread: CGFloat,
        of itemLayers: [CALayer],
        in iconAreaLayer: CALayer,
        page pageLayer: CALayer,
        screenSize: CGSize,
        configuration: Configuration
    ) {
        let clampedSpread = min(max(spread, 0), 1)
        let flyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize, configuration: configuration)
        let distance = 1 - clampedSpread

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for itemLayer in itemLayers {
            itemLayer.removeAnimation(forKey: translationAnimationKey)
            let motion = flyIn.motion(forItemAt: cellCenter(of: itemLayer), isEntering: false)
            itemLayer.transform = distance == 0
                ? CATransform3DIdentity
                : CATransform3DMakeTranslation(motion.startTranslation.dx * distance, motion.startTranslation.dy * distance, 0)
        }
        pageLayer.removeAnimation(forKey: blurAnimationKey)
        pageLayer.removeAnimation(forKey: opacityAnimationKey)
        pageLayer.opacity = Float(clampedSpread * clampedSpread)
        if distance > 0 {
            _ = setBlur(on: pageLayer, radius: configuration.exitBlurRadius * distance)
        } else {
            removeBlur(from: pageLayer)
            if itemLayers.allSatisfy({ $0.animation(forKey: depthAnimationKey) == nil }) {
                iconAreaLayer.sublayerTransform = CATransform3DIdentity
            }
        }
        CATransaction.commit()
    }
}
