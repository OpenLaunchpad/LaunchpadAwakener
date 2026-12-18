import CoreGraphics
import Foundation
import QuartzCore

/// The iOS style's second hand over the Clock's icon: iOS 27.2's `SBHClockApplicationIconImageView` sweeps its
/// second hand continuously, and so does this — a layer of its own over the picture, turned by one linear animation
/// of a full turn a minute, repeating for as long as the springboard shows, rather than an icon redrawn each second
/// (a whole Clock icon takes tens of milliseconds to draw). The picture beneath keeps the hour and minute hands,
/// redrawn each minute.
///
/// The hand is SpringBoard's (`-[SBHClockApplicationIconImageView getMetrics:forIconImageInfo:]`), on a face
/// 1024 units across: 2.7 units wide but never under a point, reaching 402 units from the centre, with a tail of
/// 44 behind it. Its colour follows the icon style.
final class SpringboardClockSecondHandLayer: CALayer {
    static let sweepAnimationKey = "secondHandSweep"
    /// How long one turn takes.
    static let sweepDuration: CFTimeInterval = 60

    /// The hand's size on a face `faceSide` across.
    struct HandGeometry: Equatable {
        let width: CGFloat
        /// From the centre to the tip.
        let length: CGFloat
        /// From the centre back to the other end.
        let tail: CGFloat
    }

    static func handGeometry(forFaceSide faceSide: CGFloat) -> HandGeometry {
        HandGeometry(
            width: max(1, 2.7 / 1024 * faceSide),
            length: 402 / 1024 * faceSide,
            tail: 44 / 1024 * faceSide
        )
    }

    /// SpringBoard's second-hand colour for each icon appearance: orange — UIKit's `systemOrange` — in the default
    /// light and dark styles, white in the clear and tinted light ones, and in the tinted dark one the tint times
    /// white at 0.745 (white at 0.745 without a tint).
    static func color(for appearance: SpringboardBadgeAppearance) -> CGColor {
        switch appearance.iconStyle {
        case 2, 3, 4:
            return CGColor(gray: 1, alpha: 1)
        case 5:
            return appearance.tintColor.flatMap(SpringboardColorMatrix.multiplying(by: 0.745).apply(to:)) ?? CGColor(gray: 0.745, alpha: 1)
        default:
            return appearance.iconStyle % 2 == 1
                ? CGColor(srgbRed: 1, green: 159 / 255, blue: 10 / 255, alpha: 1)
                : CGColor(srgbRed: 1, green: 149 / 255, blue: 0, alpha: 1)
        }
    }

    /// How far the second hand has turned clockwise from twelve at `date`, in radians: the second and its fraction
    /// over 30, times π.
    static func clockwiseAngle(at date: Date, calendar: Calendar) -> CGFloat {
        let components = calendar.dateComponents([.second, .nanosecond], from: date)
        let seconds = Double(components.second ?? 0) + Double(components.nanosecond ?? 0) / 1_000_000_000
        return CGFloat(seconds / 30) * .pi
    }

    /// The hand itself, pointing at twelve; this layer covers the face and turns about its centre.
    let handLayer = CALayer()

    var color: CGColor {
        didSet {
            handLayer.backgroundColor = color
        }
    }

    init(color: CGColor) {
        self.color = color
        super.init()
        handLayer.backgroundColor = color
        handLayer.allowsEdgeAntialiasing = true
        addSublayer(handLayer)
    }

    override init(layer: Any) {
        color = (layer as? SpringboardClockSecondHandLayer)?.color ?? CGColor(gray: 1, alpha: 1)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Covers the face at `faceFrame`, in the superlayer, with the hand from its centre towards twelve — up, as the
    /// springboard's layers keep y up. Bounds and position rather than the frame, which the turning makes undefined.
    func layout(forFaceFrame faceFrame: CGRect) {
        bounds = CGRect(origin: .zero, size: faceFrame.size)
        position = CGPoint(x: faceFrame.midX, y: faceFrame.midY)
        let geometry = Self.handGeometry(forFaceSide: faceFrame.width)
        let center = CGPoint(x: faceFrame.width / 2, y: faceFrame.height / 2)
        handLayer.frame = CGRect(
            x: center.x - geometry.width / 2,
            y: center.y - geometry.tail,
            width: geometry.width,
            height: geometry.length + geometry.tail
        )
    }

    /// Sweeps the hand round from where it is at `date` in `calendar`, a turn a minute, until
    /// ``stopSweeping()``. Starting again replaces the sweep, so that a changed clock is followed.
    func startSweeping(at date: Date, calendar: Calendar) {
        // Clockwise is a negative turn with y up.
        let startAngle = -Self.clockwiseAngle(at: date, calendar: calendar)
        let sweep = CABasicAnimation(keyPath: "transform.rotation.z")
        sweep.fromValue = startAngle
        sweep.toValue = startAngle - 2 * .pi
        sweep.duration = Self.sweepDuration
        sweep.repeatCount = .infinity
        sweep.timingFunction = CAMediaTimingFunction(name: .linear)
        sweep.isRemovedOnCompletion = false
        add(sweep, forKey: Self.sweepAnimationKey)
    }

    func stopSweeping() {
        removeAnimation(forKey: Self.sweepAnimationKey)
    }
}
