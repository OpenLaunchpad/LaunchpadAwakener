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
/// The grid sets every icon's frame itself, with actions disabled, so the springs go on what it never
/// sets: an additive translation of the icon's `transform` and an additive `zPosition`, both ending at 0
/// and removed once they have settled. Jiggle's shakes stay on the icon's `jitterLayer`, and a drag or a
/// hover still sets the icon's own `transform`.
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
    /// How far above the icon area's centre the icons gather from.
    static let centerRaise: CGFloat = 16
    /// How much farther from `C` than its cell an icon starts.
    static let spreadFactor: CGFloat = 0.7
    /// The icon area's blur at spread 0 flying in.
    static let entranceBlurRadius: CGFloat = 6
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

// MARK: - Animating

extension SpringboardFlyIn {
    static let translationAnimationKey = "SpringboardFlyIn.translation"
    static let depthAnimationKey = "SpringboardFlyIn.depth"
    static let blurAnimationKey = "SpringboardFlyIn.blur"
    static let blurFilterName = "gaussianBlur"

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

    /// The low-quality Gaussian blur iOS puts on its icon container, at radius 0; nil if the system has none.
    static func makeBlurFilter() -> CAFilter? {
        guard
            let filterType = QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            let filter = CAFilter(type: filterType),
            filter.inputKeys.contains("inputRadius")
        else { return nil }
        filter.setValue(0, forKey: "inputRadius")
        if filter.inputKeys.contains("inputQuality") {
            filter.setValue("low", forKey: "inputQuality")
        }
        return filter
    }

    /// Flies the icons of one page in: `itemLayers`, all in `iconAreaLayer`, which `blurredLayer` holds.
    ///
    /// The layers must have been committed at the state they end in — the icons in their cells — since
    /// every spring is added to it: from the spread-out start to nothing. Once all have settled, the
    /// perspective and the blur are taken off again, unless another fly-in has started meanwhile.
    @MainActor
    static func animateEntrance(of itemLayers: [CALayer], in iconAreaLayer: CALayer, blurring blurredLayer: CALayer, screenSize: CGSize) {
        let flyIn = SpringboardFlyIn(iconAreaBounds: iconAreaLayer.bounds, screenSize: screenSize)
        let blurFilter = makeBlurFilter()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconAreaLayer.sublayerTransform = perspectiveTransform(for: iconAreaLayer)
        if let blurFilter {
            blurredLayer.filters = (blurredLayer.filters ?? []) + [blurFilter]
        }
        CATransaction.setCompletionBlock { [weak iconAreaLayer, weak blurredLayer] in
            MainActor.assumeIsolated {
                guard let iconAreaLayer, (iconAreaLayer.sublayers ?? []).allSatisfy({ $0.animation(forKey: depthAnimationKey) == nil }) else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                iconAreaLayer.sublayerTransform = CATransform3DIdentity
                if let blurredLayer, blurredLayer.animation(forKey: blurAnimationKey) == nil {
                    let remainingFilters = (blurredLayer.filters ?? []).filter { ($0 as? NSObject)?.value(forKey: "name") as? String != blurFilterName }
                    blurredLayer.filters = remainingFilters.isEmpty ? nil : remainingFilters
                }
                CATransaction.commit()
            }
        }

        if blurFilter != nil {
            let blur = springAnimation(keyPath: "filters.\(blurFilterName).inputRadius", response: spreadResponse, dampingRatio: spreadDampingRatio)
            blur.fromValue = entranceBlurRadius
            blur.toValue = 0
            blurredLayer.add(blur, forKey: blurAnimationKey)
        }
        for itemLayer in itemLayers {
            let frame = itemLayer.frame
            let motion = flyIn.motion(forItemAt: CGPoint(x: frame.midX, y: frame.midY), isEntering: true)

            let translation = springAnimation(keyPath: "transform.translation", response: spreadResponse, dampingRatio: spreadDampingRatio)
            translation.fromValue = NSValue(size: CGSize(width: motion.startTranslation.dx, height: motion.startTranslation.dy))
            translation.toValue = NSValue(size: .zero)
            translation.isAdditive = true
            itemLayer.add(translation, forKey: translationAnimationKey)

            let depth = springAnimation(keyPath: "zPosition", response: motion.zResponse, dampingRatio: motion.zDampingRatio)
            depth.fromValue = startZPosition
            depth.toValue = 0
            depth.isAdditive = true
            itemLayer.add(depth, forKey: depthAnimationKey)
        }
        CATransaction.commit()
    }
}
