import CoreGraphics
import CoreText
import Foundation
import QuartzCore

/// The iOS style's badge: iOS 27.2's `SBIconBadgeView`, the same in both hosts rather than a layer the host makes.
///
/// A circle 26 points across — wider for longer text, by the text and 6 points either side — whose right edge sits
/// 11 points out past the icon's and whose top 11 points above it. The text is the system font at 16 points,
/// regular, with monospaced digits when it is a single character, cut in the middle past 65 points. It comes and
/// goes by scaling between 0.01 and 1 on a spring of 0.34071 seconds and damping ratio 0.9, and a new number
/// crossfades into the old.
///
/// SpringBoard's numbers are for its icons of about 64 points. A Mac's springboard icon is larger — its rounded
/// square is 824 of 1024 units of the icon's frame, 77 to 103 points on the Mac's usual screens — so every length
/// here is multiplied by ``sizeMultiplier``, the rounded square's side over 64 points, keeping the badge in
/// proportion to the icon as on an iPhone.
final class SpringboardBadgeLayer: CALayer {
    /// The icon side SpringBoard's numbers are for.
    static let referenceIconSide: CGFloat = 64
    static let diameter: CGFloat = 26
    /// How far the badge reaches past the icon's right edge and above its top.
    static let outset: CGFloat = 11
    /// The room beside the text, both sides together.
    static let textPadding: CGFloat = 12
    static let fontSize: CGFloat = 16
    /// How wide the text may be before it is cut in the middle.
    static let maximumTextWidth: CGFloat = 65
    /// SpringBoard's badge animator: `UIViewPropertyAnimator` of 0.34071 seconds and damping ratio 0.9, as a spring
    /// in the same terms as ``SpringboardFlyIn/springAnimation(keyPath:response:dampingRatio:)``.
    static let springResponse: CFTimeInterval = 0.34071
    static let springDampingRatio: CGFloat = 0.9
    /// The scale a badge comes from and goes to.
    static let hiddenScale: CGFloat = 0.01
    static let popAnimationKey = "badgePop"
    /// Core Animation keeps every transition under `kCATransition`, whatever key it is added with.
    static let crossfadeAnimationKey = kCATransition

    /// The circle's and the text's colours.
    struct Colors {
        let background: CGColor
        let text: CGColor
    }

    /// SpringBoard's colours for each of its icon appearances (`SBIconBadgeView`): `systemRed` with white text in
    /// the default light and dark styles; white with black text at 0.65 in the clear ones; in the tinted light
    /// style the tint at brightness −0.5 under white at 0.9, with the tint at brightness −0.5 for the text; in the
    /// tinted dark one the tint at brightness +0.1, with black text at 0.55. A tinted style without a tint takes
    /// the red of its light or dark side. Unlike the Dock's, accessibility settings change nothing.
    static func colors(for appearance: SpringboardBadgeAppearance) -> Colors {
        let white = CGColor(gray: 1, alpha: 1)
        switch appearance.iconStyle {
        case 2, 3:
            return Colors(background: white, text: CGColor(gray: 0, alpha: 0.65))
        case 4:
            if let tintColor = appearance.tintColor,
               let background = SpringboardColorMatrix.sourceOver(red: 1, green: 1, blue: 1, alpha: 0.9).concatenating(.brightness(-0.5)).apply(to: tintColor),
               let text = SpringboardColorMatrix.brightness(-0.5).apply(to: tintColor) {
                return Colors(background: background, text: text)
            }
        case 5:
            if let tintColor = appearance.tintColor, let background = SpringboardColorMatrix.brightness(0.1).apply(to: tintColor) {
                return Colors(background: background, text: CGColor(gray: 0, alpha: 0.55))
            }
        default:
            break
        }
        return Colors(background: systemRed(isDark: appearance.iconStyle % 2 == 1), text: white)
    }

    /// UIKit's `systemRed`, light and dark.
    private static func systemRed(isDark: Bool) -> CGColor {
        isDark
            ? CGColor(srgbRed: 1, green: 69 / 255, blue: 58 / 255, alpha: 1)
            : CGColor(srgbRed: 1, green: 59 / 255, blue: 48 / 255, alpha: 1)
    }

    // MARK: - Measuring

    /// The system font at 16 points times `sizeMultiplier`, regular, with monospaced digits for a single
    /// character so that a lone digit sits in the middle of the circle whichever it is.
    static func font(forLabel label: String, sizeMultiplier: CGFloat) -> CTFont {
        let size = fontSize * sizeMultiplier
        let systemFont = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard label.count == 1 else { return systemFont }
        let monospacedDescriptor = CTFontDescriptorCreateCopyWithFeature(
            CTFontCopyFontDescriptor(systemFont),
            kNumberSpacingType as CFNumber,
            kMonospacedNumbersSelector as CFNumber
        )
        return CTFontCreateWithFontDescriptor(monospacedDescriptor, size, nil)
    }

    /// How wide `label` is drawn, cut in the middle beyond ``maximumTextWidth`` times `sizeMultiplier`.
    static func textWidth(of label: String, sizeMultiplier: CGFloat) -> CGFloat {
        makeLine(label, color: CGColor(gray: 1, alpha: 1), sizeMultiplier: sizeMultiplier).map { measure($0).width } ?? 0
    }

    /// How wide `label` would be drawn without cutting it.
    static func untruncatedTextWidth(of label: String, sizeMultiplier: CGFloat) -> CGFloat {
        makeUntruncatedLine(label, color: CGColor(gray: 1, alpha: 1), sizeMultiplier: sizeMultiplier).map { measure($0).width } ?? 0
    }

    /// The badge for `label`: as wide as its text and padding, never narrower than the circle.
    static func badgeSize(forLabel label: String, sizeMultiplier: CGFloat) -> CGSize {
        let height = diameter * sizeMultiplier
        return CGSize(width: max(textWidth(of: label, sizeMultiplier: sizeMultiplier) + textPadding * sizeMultiplier, height), height: height)
    }

    /// Where a badge of `size` goes on the icon whose rounded square is `iconShapeFrame`: ``outset`` times
    /// `sizeMultiplier` past its right edge and above its top.
    static func badgeFrame(size: CGSize, iconShapeFrame: CGRect, sizeMultiplier: CGFloat) -> CGRect {
        CGRect(
            x: iconShapeFrame.maxX + outset * sizeMultiplier - size.width,
            y: iconShapeFrame.maxY + outset * sizeMultiplier - size.height,
            width: size.width,
            height: size.height
        )
    }

    // MARK: - The layer

    /// How much larger than SpringBoard's numbers this badge is drawn.
    let sizeMultiplier: CGFloat
    /// The text, drawn into an image the size of the badge; the layer itself is the circle.
    let textLayer = CALayer()
    private(set) var label: String?
    /// The rounded square of the icon last laid out for, which a new label is laid out for again.
    private var lastIconShapeFrame: CGRect?

    var appearance: SpringboardBadgeAppearance {
        didSet {
            guard appearance != oldValue else { return }
            render()
        }
    }

    init(appearance: SpringboardBadgeAppearance, sizeMultiplier: CGFloat, contentsScale: CGFloat) {
        self.appearance = appearance
        self.sizeMultiplier = sizeMultiplier
        super.init()
        self.contentsScale = contentsScale
        textLayer.contentsScale = contentsScale
        textLayer.contentsGravity = .center
        addSublayer(textLayer)
    }

    override init(layer: Any) {
        let modelLayer = layer as? SpringboardBadgeLayer
        appearance = modelLayer?.appearance ?? .standard
        sizeMultiplier = modelLayer?.sizeMultiplier ?? 1
        super.init(layer: layer)
        label = modelLayer?.label
        lastIconShapeFrame = modelLayer?.lastIconShapeFrame
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `newLabel`, crossfading from the old one when `animated`; the badge keeps its place on the icon,
    /// growing or shrinking leftwards and downwards.
    func setLabel(_ newLabel: String, animated: Bool) {
        guard newLabel != label else { return }
        if animated, label != nil {
            let crossfade = CATransition()
            crossfade.type = .fade
            crossfade.duration = Self.springResponse
            add(crossfade, forKey: Self.crossfadeAnimationKey)
        }
        label = newLabel
        render()
    }

    /// Puts the badge on the icon whose rounded square is `iconShapeFrame`, in the superlayer, on whole pixels.
    /// Bounds and position rather than the frame, which is undefined while the badge scales.
    func layout(forIconShapeFrame iconShapeFrame: CGRect) {
        lastIconShapeFrame = iconShapeFrame
        let badgeFrame = Self.badgeFrame(size: bounds.size, iconShapeFrame: iconShapeFrame, sizeMultiplier: sizeMultiplier)
        let origin = CGPoint(x: pixelAligned(badgeFrame.minX), y: pixelAligned(badgeFrame.minY))
        position = CGPoint(x: origin.x + bounds.width * anchorPoint.x, y: origin.y + bounds.height * anchorPoint.y)
    }

    /// Grows the badge in from 0.01 of its size on SpringBoard's spring.
    func popIn() {
        let popIn = SpringboardFlyIn.springAnimation(keyPath: "transform.scale", response: Self.springResponse, dampingRatio: Self.springDampingRatio)
        popIn.fromValue = Self.hiddenScale
        popIn.toValue = CGFloat(1)
        add(popIn, forKey: Self.popAnimationKey)
    }

    /// Shrinks the badge to 0.01 of its size on SpringBoard's spring, then takes it out of its superlayer.
    func popOutAndRemove() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Core Animation calls the completion on the main thread, where the layer is used.
        let leavingLayer = UncheckedSendableBox(value: self)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                leavingLayer.value.removeFromSuperlayer()
            }
        }
        transform = CATransform3DMakeScale(Self.hiddenScale, Self.hiddenScale, 1)
        let popOut = SpringboardFlyIn.springAnimation(keyPath: "transform.scale", response: Self.springResponse, dampingRatio: Self.springDampingRatio)
        popOut.fromValue = CGFloat(1)
        popOut.toValue = Self.hiddenScale
        add(popOut, forKey: Self.popAnimationKey)
        CATransaction.commit()
    }

    // MARK: - Drawing

    private func render() {
        let colors = Self.colors(for: appearance)
        backgroundColor = colors.background
        guard
            let label,
            let line = Self.makeLine(label, color: colors.text, sizeMultiplier: sizeMultiplier)
        else {
            textLayer.contents = nil
            return
        }
        let (textWidth, ascent, descent) = Self.measure(line)
        let badgeSize = CGSize(
            width: max(textWidth + Self.textPadding * sizeMultiplier, Self.diameter * sizeMultiplier),
            height: Self.diameter * sizeMultiplier
        )
        let pixelWidth = Int((badgeSize.width * contentsScale).rounded(.up))
        let pixelHeight = Int((badgeSize.height * contentsScale).rounded(.up))
        bounds = CGRect(x: 0, y: 0, width: CGFloat(pixelWidth) / contentsScale, height: CGFloat(pixelHeight) / contentsScale)
        cornerRadius = bounds.height / 2
        textLayer.frame = bounds
        textLayer.contents = Self.drawText(line, width: textWidth, ascent: ascent, descent: descent, pixelWidth: pixelWidth, pixelHeight: pixelHeight, scale: contentsScale)
        if let lastIconShapeFrame {
            layout(forIconShapeFrame: lastIconShapeFrame)
        }
    }

    /// The line centred in an image of `pixelWidth` × `pixelHeight`, centred by its ascent and descent as a label
    /// centres its line.
    private static func drawText(_ line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat, pixelWidth: Int, pixelHeight: Int, scale: CGFloat) -> CGImage? {
        guard
            pixelWidth > 0, pixelHeight > 0,
            let context = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        let size = CGSize(width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale)
        context.textPosition = CGPoint(x: (size.width - width) / 2, y: size.height / 2 - (ascent - descent) / 2)
        CTLineDraw(line, context)
        return context.makeImage()
    }

    private func pixelAligned(_ value: CGFloat) -> CGFloat {
        (value * contentsScale).rounded() / contentsScale
    }

    private static func makeUntruncatedLine(_ label: String, color: CGColor, sizeMultiplier: CGFloat) -> CTLine? {
        let attributes = [
            kCTFontAttributeName: font(forLabel: label, sizeMultiplier: sizeMultiplier),
            kCTForegroundColorAttributeName: color,
        ] as CFDictionary
        return CFAttributedStringCreate(nil, label as CFString, attributes).map(CTLineCreateWithAttributedString)
    }

    /// `label` in the badge's font and `color`, cut in the middle beyond ``maximumTextWidth`` times
    /// `sizeMultiplier`.
    private static func makeLine(_ label: String, color: CGColor, sizeMultiplier: CGFloat) -> CTLine? {
        guard
            let line = makeUntruncatedLine(label, color: color, sizeMultiplier: sizeMultiplier),
            let token = makeUntruncatedLine("…", color: color, sizeMultiplier: sizeMultiplier)
        else { return nil }
        return CTLineCreateTruncatedLine(line, Double(maximumTextWidth * sizeMultiplier), .middle, token) ?? line
    }

    private static func measure(_ line: CTLine) -> (width: CGFloat, ascent: CGFloat, descent: CGFloat) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return (CGFloat(width), ascent, descent)
    }
}
