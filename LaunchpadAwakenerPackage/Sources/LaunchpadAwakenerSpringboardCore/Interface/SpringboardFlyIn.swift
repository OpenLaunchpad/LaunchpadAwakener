import CoreGraphics
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import QuartzCore

/// The iOS style's icons flying into their cells as the springboard opens: iOS 27.2's unlock animation,
/// `SBCoverSheetIconFlyInAnimator` with `CSCoverSheetFlyInSettings`.
///
/// Two springs move every icon of the page in front. The spread `s` — 0 spread out, 1 in place — puts an
/// icon at `C + (P − C)·(1.7 − 0.7·s)`, `P` its cell's centre and `C` the icon area's centre raised by
/// 16 points (`_effectiveCenterPoint`, `0x224D13298`); it springs with damping ratio 1 and response 0.36 s
/// (`_setFlyInResponseMultiplier:`, `0x2244FA690`). Each icon also springs from `zPosition` 10 000 to 0
/// under the icon area's perspective of −1/5082.2 (`0x224D1328C`), with damping ratio 0.82 and a response
/// that grows with its distance from `C` (`_responseForPoint:center:`, `0x224D13BF0`), so that the outer
/// icons arrive later; starting behind the eye, an icon appears only once it has come nearer than 5082
/// points, large, and shrinks to its size by perspective alone. The icon area blurs by 6 points, clearing
/// with the spread (`0x224D147A0`).
///
/// On iOS the Cover Sheet still covers the icons as they pass the eye. Launchpad has nothing over them,
/// and the first frame an icon is in front of the eye draws it at several times its size: the one nearest
/// the centre, whose depth springs fastest, would flash up alone before the others follow. So an icon
/// stays clear while the perspective draws it at four times its size or more, comes into sight as it
/// shrinks to twice its size (``firstShownZPosition`` to ``fullyShownZPosition``), and shows fully from
/// there; its springs run exactly as iOS's.
///
/// Flying out is the same backwards: the spread springs from 1 to 0 with the same spring, each icon's depth
/// from 0 towards the eye with a response that shrinks with the distance instead, to no less than 0.12 s, so
/// the outer icons leave first; the icon area blurs up to 10 points and fades by the square of the spread
/// (`0x224D14798`). Unlike SpringBoard's, the depth stops halfway to the eye (``exitZPosition``), so an
/// icon grows to twice its size at most and never passes behind the eye. The springboard goes when its
/// fade ends, as 15's does, while the slowest springs are still settling: by then nothing of them shows.
/// A pinch sets the spread itself, frame by frame, with the depth left at 0.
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
        /// The translation at spread 0, `(P − C)·0.7`, in the icon's superlayer.
        package let startTranslation: CGVector
        /// `0.42 ± (min(d / R, 1))³ / 1.4`: plus flying in, minus flying out (at least 0.12).
        package let zResponse: CFTimeInterval
        /// 0.82 when opened by a key or a click; iOS lowered it for fast swipes.
        package let zDampingRatio: CGFloat
    }

    package static let spreadResponse: CFTimeInterval = 0.36
    package static let spreadDampingRatio: CGFloat = 1
    package static let perspective: CGFloat = -1 / 5082.2
    package static let startZPosition: CGFloat = 10_000
    /// How far in front of the icons the perspective puts the eye: an icon at this depth would be
    /// infinitely large, and beyond it is behind the eye and not drawn.
    package static let eyeDistance: CGFloat = -1 / perspective
    /// Where each icon's depth springs to flying out: halfway to the eye, where the perspective draws it at
    /// twice its size. SpringBoard flies its icons out to 10 000 like they fly in, but on iOS that happens
    /// under the Cover Sheet, which hides the icons as they sweep past the eye; Launchpad uncovers the
    /// desktop instead, and icons flown past the eye would sweep across the whole screen and be gone within
    /// a tenth of a second.
    package static let exitZPosition: CGFloat = eyeDistance / 2
    /// The largest the perspective draws an icon that shows at all: flying in, an icon is clear until it
    /// has come down to four times its size.
    package static let firstShownScale: CGFloat = 4
    /// From this size down an icon shows fully: flying in, it comes into sight between
    /// ``firstShownScale`` and this, as much as it has come down; flying out it grows to this at most
    /// (``exitZPosition``).
    package static let fullyShownScale: CGFloat = 2
    /// Where the perspective draws an icon at ``firstShownScale``.
    package static let firstShownZPosition: CGFloat = eyeDistance * (1 - 1 / firstShownScale)
    /// Where the perspective draws an icon at ``fullyShownScale``.
    package static let fullyShownZPosition: CGFloat = eyeDistance * (1 - 1 / fullyShownScale)
    /// How many steps the opacity of an icon coming into sight is drawn in.
    static let revealStepCount = 12
    /// How far above the icon area's centre the icons gather from.
    static let centerRaise: CGFloat = 16
    /// How much farther from `C` than its cell an icon starts.
    static let spreadFactor: CGFloat = 0.7
    /// The icon area's blur at spread 0 flying in, and flying out.
    static let entranceBlurRadius: CGFloat = 6
    static let exitBlurRadius: CGFloat = 10
    static let zDampingRatio: CGFloat = 0.82
    static let baseZResponse: CFTimeInterval = 0.42
    static let minimumExitZResponse: CFTimeInterval = 0.12
    /// iOS's distance at which the depth response stops growing on an iPad, 666 points, on the 13-inch
    /// iPad's longer side, 1376 points; a Mac scales it by its own screen's longer side.
    static let referenceRadius: CGFloat = 666
    static let referenceScreenLongerSide: CGFloat = 1376

    /// `C`: the icon area's centre, raised by 16 points.
    package let center: CGPoint
    /// `R`: the distance from `C` beyond which an icon's depth response no longer grows.
    package let radius: CGFloat

    /// - Parameters:
    ///   - iconAreaBounds: The icon area — the page's grid — in the coordinates of the icons' superlayer,
    ///     y up.
    ///   - screenSize: The screen the springboard shows on.
    package init(iconAreaBounds: CGRect, screenSize: CGSize) {
        center = CGPoint(x: iconAreaBounds.midX, y: iconAreaBounds.midY + Self.centerRaise)
        radius = Self.referenceRadius * max(screenSize.width, screenSize.height) / Self.referenceScreenLongerSide
    }

    /// How the icon whose cell is centred on `position` moves.
    package func motion(forItemAt position: CGPoint, isEntering: Bool) -> ItemMotion {
        let offset = CGVector(dx: position.x - center.x, dy: position.y - center.y)
        let distance = (offset.dx * offset.dx + offset.dy * offset.dy).squareRoot()
        let reach = radius > 0 ? min(distance / radius, 1) : 1
        let responseChange = CFTimeInterval(reach * reach * reach) / 1.4
        let zResponse = isEntering
            ? Self.baseZResponse + responseChange
            : max(Self.baseZResponse - responseChange, Self.minimumExitZResponse)
        return ItemMotion(
            startTranslation: CGVector(dx: offset.dx * Self.spreadFactor, dy: offset.dy * Self.spreadFactor),
            zResponse: zResponse,
            zDampingRatio: Self.zDampingRatio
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

// MARK: - The spread over time

extension SpringboardFlyIn {
    /// The spread spring's value `time` seconds after it left `start`, at rest, for `end`. The spread
    /// spring is critically damped, so this is `end + (start − end)·(1 + ωt)·e^(−ωt)` with ω = 2π / 0.36:
    /// what a ``springAnimation(keyPath:response:dampingRatio:)`` of the spread's response draws.
    package static func spread(atTime time: CFTimeInterval, from start: CGFloat, to end: CGFloat) -> CGFloat {
        let angularFrequency = 2 * .pi / spreadResponse
        let elapsed = max(time, 0)
        return end + (start - end) * CGFloat((1 + angularFrequency * elapsed) * exp(-angularFrequency * elapsed))
    }

    /// A depth spring's value `time` seconds after it left `start`, at rest, for `end`: the damped
    /// oscillator a ``springAnimation(keyPath:response:dampingRatio:)`` gives Core Animation — mass 1,
    /// stiffness ω², damping 2ζω with ω = 2π / `response` and ζ = `dampingRatio`, no more than 1 —
    /// starting still.
    package static func depth(
        atTime time: CFTimeInterval,
        from start: CGFloat,
        to end: CGFloat,
        response: CFTimeInterval,
        dampingRatio: CGFloat
    ) -> CGFloat {
        let elapsed = max(time, 0)
        let angularFrequency = 2 * .pi / response
        let ratio = min(Double(dampingRatio), 1)
        let decay = exp(-ratio * angularFrequency * elapsed)
        let remaining: Double
        if ratio < 1 {
            let dampedFrequency = angularFrequency * (1 - ratio * ratio).squareRoot()
            remaining = decay * (cos(dampedFrequency * elapsed) + ratio * angularFrequency / dampedFrequency * sin(dampedFrequency * elapsed))
        } else {
            remaining = decay * (1 + angularFrequency * elapsed)
        }
        return end + (start - end) * CGFloat(remaining)
    }

    /// How much an icon at depth `zPosition` shows: not at all where the perspective draws it at
    /// ``firstShownScale`` or larger, fully at ``fullyShownScale`` or smaller, and in between as much as
    /// its drawn size has come down.
    package static func shownOpacity(atDepth zPosition: CGFloat) -> CGFloat {
        guard zPosition < eyeDistance else { return 0 }
        let scale = eyeDistance / (eyeDistance - zPosition)
        return min(max((firstShownScale - scale) / (firstShownScale - fullyShownScale), 0), 1)
    }

    /// How long after it leaves depth `start`, at rest, for 0 the depth first falls to `threshold`; 0 if
    /// it is there already. `threshold` must be far above the spring's overshoot below 0.
    package static func time(
        untilDepthFallsTo threshold: CGFloat,
        from start: CGFloat,
        response: CFTimeInterval,
        dampingRatio: CGFloat
    ) -> CFTimeInterval {
        guard start > threshold else { return 0 }
        func isBeyond(_ time: CFTimeInterval) -> Bool {
            depth(atTime: time, from: start, to: 0, response: response, dampingRatio: dampingRatio) > threshold
        }
        // From rest the depth falls until it overshoots 0, by far less than the threshold, so it is beyond
        // the threshold up to one moment and never again: halve the interval round that moment.
        var earlier: CFTimeInterval = 0
        var later = response
        while isBeyond(later) {
            earlier = later
            later *= 2
        }
        for _ in 0 ..< 40 {
            let middle = (earlier + later) / 2
            if isBeyond(middle) {
                earlier = middle
            } else {
                later = middle
            }
        }
        return later
    }
}

// MARK: - Animating

extension SpringboardFlyIn {
    static let translationAnimationKey = "SpringboardFlyIn.translation"
    static let depthAnimationKey = "SpringboardFlyIn.depth"
    static let blurAnimationKey = "SpringboardFlyIn.blur"
    static let opacityAnimationKey = "SpringboardFlyIn.opacity"
    static let revealAnimationKey = "SpringboardFlyIn.reveal"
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

    /// The icons' superlayer's `sublayerTransform`: perspective −1/5082.2 with its vanishing point at the
    /// centre of `iconAreaLayer`'s bounds, wherever its anchor point is.
    static func perspectiveTransform(for iconAreaLayer: CALayer) -> CATransform3D {
        let bounds = iconAreaLayer.bounds
        let anchor = CGPoint(
            x: bounds.minX + iconAreaLayer.anchorPoint.x * bounds.width,
            y: bounds.minY + iconAreaLayer.anchorPoint.y * bounds.height
        )
        let vanishingPointOffset = CGVector(dx: bounds.midX - anchor.x, dy: bounds.midY - anchor.y)
        var perspective = CATransform3DIdentity
        perspective.m34 = Self.perspective
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-vanishingPointOffset.dx, -vanishingPointOffset.dy, 0), perspective),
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
    /// spring's settling duration.
    static func opacityAnimation(from startOpacity: CGFloat, to endOpacity: CGFloat) -> CAKeyframeAnimation {
        let duration = springAnimation(keyPath: "opacity", response: spreadResponse, dampingRatio: spreadDampingRatio).settlingDuration
        let startSpread = max(startOpacity, 0).squareRoot()
        let endSpread = max(endOpacity, 0).squareRoot()
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.keyTimes = (0 ... opacityKeyframeCount).map { NSNumber(value: Double($0) / Double(opacityKeyframeCount)) }
        animation.values = (0 ... opacityKeyframeCount).map { step -> CGFloat in
            if step == opacityKeyframeCount { return endOpacity }
            let currentSpread = spread(atTime: duration * Double(step) / Double(opacityKeyframeCount), from: startSpread, to: endSpread)
            return currentSpread * currentSpread
        }
        animation.calculationMode = .linear
        animation.duration = duration
        return animation
    }

    /// Brings an icon flying in from depth `start` into sight as its depth spring brings it down: clear
    /// until ``firstShownZPosition``, fully shown from ``fullyShownZPosition``, and in between as
    /// ``shownOpacity(atDepth:)`` has it, drawn in ``revealStepCount`` steps. Additive, so the icon's own
    /// opacity still counts. Nil if it shows fully already.
    static func revealAnimation(fromDepth start: CGFloat, response: CFTimeInterval, dampingRatio: CGFloat) -> CAKeyframeAnimation? {
        guard start > fullyShownZPosition else { return nil }
        let firstShownTime = time(untilDepthFallsTo: firstShownZPosition, from: start, response: response, dampingRatio: dampingRatio)
        let fullyShownTime = time(untilDepthFallsTo: fullyShownZPosition, from: start, response: response, dampingRatio: dampingRatio)
        var keyTimes: [CFTimeInterval] = firstShownTime > 0 ? [0] : []
        var values: [CGFloat] = firstShownTime > 0 ? [-1] : []
        for step in 0 ... revealStepCount {
            let time = firstShownTime + (fullyShownTime - firstShownTime) * Double(step) / Double(revealStepCount)
            let depth = depth(atTime: time, from: start, to: 0, response: response, dampingRatio: dampingRatio)
            keyTimes.append(time)
            values.append(step == revealStepCount ? 0 : shownOpacity(atDepth: depth) - 1)
        }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.keyTimes = keyTimes.map { NSNumber(value: $0 / fullyShownTime) }
        animation.values = values
        animation.calculationMode = .linear
        animation.duration = fullyShownTime
        animation.isAdditive = true
        return animation
    }

    /// Keeps an icon clear for `duration`: flying out of a springboard closed before the icon had come
    /// within ``fullyShownZPosition``, it would otherwise show up as large as it is.
    static func concealmentAnimation(duration: CFTimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = -1 as CGFloat
        animation.toValue = -1 as CGFloat
        animation.duration = duration
        animation.isAdditive = true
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
    /// springboard just built (`fromCurrentState` false), from the spread-out start: the icons 0.7 farther
    /// out at z 10 000 and the page blurred by 6. So flying out of a springboard still flying in, or back
    /// in while it flies out, turns round where it is, and one direction's springs replace the other's.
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
        fromCurrentState: Bool
    ) {
        let flyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize)
        let isEntering = direction == .entering
        let motions = itemLayers.map { flyIn.motion(forItemAt: cellCenter(of: $0), isEntering: isEntering) }

        // Where everything starts, read before anything changes.
        let startTranslations: [CGVector] = zip(itemLayers, motions).map { itemLayer, motion in
            guard fromCurrentState else { return isEntering ? motion.startTranslation : .zero }
            let shownTransform = shown(itemLayer).transform
            return CGVector(dx: shownTransform.m41, dy: shownTransform.m42)
        }
        let startDepths: [CGFloat] = itemLayers.map { itemLayer in
            guard fromCurrentState else { return isEntering ? startZPosition : 0 }
            return shown(itemLayer).zPosition
        }
        let startBlurRadius = fromCurrentState ? currentBlurRadius(of: pageLayer) : (isEntering ? entranceBlurRadius : 0)
        let startOpacity = fromCurrentState ? CGFloat(shown(pageLayer).opacity) : 1
        let endBlurRadius: CGFloat = isEntering ? 0 : exitBlurRadius
        let endOpacity: CGFloat = isEntering ? 1 : 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconAreaLayer.sublayerTransform = perspectiveTransform(for: iconAreaLayer)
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
            let blur = springAnimation(keyPath: blurRadiusKeyPath, response: spreadResponse, dampingRatio: spreadDampingRatio)
            blur.fromValue = startBlurRadius
            blur.toValue = endBlurRadius
            if !isEntering {
                holdingItsEnd(blur)
            }
            pageLayer.add(blur, forKey: blurAnimationKey)
        }
        if abs(startOpacity - endOpacity) > 1e-6 {
            let fade = opacityAnimation(from: startOpacity, to: endOpacity)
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
            let translation = springAnimation(keyPath: "transform.translation", response: spreadResponse, dampingRatio: spreadDampingRatio)
            translation.fromValue = NSValue(size: CGSize(width: startTranslation.dx, height: startTranslation.dy))
            translation.toValue = NSValue(size: CGSize(width: endTranslation.dx, height: endTranslation.dy))
            translation.isAdditive = true

            let depth = springAnimation(keyPath: "zPosition", response: motion.zResponse, dampingRatio: motion.zDampingRatio)
            depth.fromValue = startDepth
            depth.toValue = isEntering ? 0 : exitZPosition
            depth.isAdditive = true

            if !isEntering {
                holdingItsEnd(translation)
                holdingItsEnd(depth)
            }
            itemLayer.add(translation, forKey: translationAnimationKey)
            itemLayer.add(depth, forKey: depthAnimationKey)

            // Whether the icon shows goes with its depth: clear while the perspective would draw it at
            // four times its size or more, coming into sight down to twice its size.
            itemLayer.removeAnimation(forKey: revealAnimationKey)
            if isEntering {
                if let reveal = revealAnimation(fromDepth: startDepth, response: motion.zResponse, dampingRatio: motion.zDampingRatio) {
                    itemLayer.add(reveal, forKey: revealAnimationKey)
                }
            } else if startDepth > fullyShownZPosition {
                let concealment = concealmentAnimation(duration: depth.duration)
                holdingItsEnd(concealment)
                itemLayer.add(concealment, forKey: revealAnimationKey)
            }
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
        itemLayer.removeAnimation(forKey: revealAnimationKey)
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
    /// puts them, the page blurred by up to 10 and faded by the square of the spread, as flying out has
    /// them — but the depth stays at 0. Springs of a flight still under way give way to the pinch, apart
    /// from the depth ones, which settle at 0 on their own.
    @MainActor
    static func setSpread(
        _ spread: CGFloat,
        of itemLayers: [CALayer],
        in iconAreaLayer: CALayer,
        page pageLayer: CALayer,
        screenSize: CGSize
    ) {
        let clampedSpread = min(max(spread, 0), 1)
        let flyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize)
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
            _ = setBlur(on: pageLayer, radius: exitBlurRadius * distance)
        } else {
            removeBlur(from: pageLayer)
            if itemLayers.allSatisfy({ $0.animation(forKey: depthAnimationKey) == nil }) {
                iconAreaLayer.sublayerTransform = CATransform3DIdentity
            }
        }
        CATransaction.commit()
    }
}
