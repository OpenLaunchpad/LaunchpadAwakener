import CoreGraphics
import Foundation

/// What `NSGlassEffectView` sets up for its regular glass in a key window, as a built-in table: the
/// `glassBackground` filter's inputs, the backdrop and signed distance field around it, and the highlight layer
/// it puts above them.
///
/// Every number was read on 2026-12-20 off an `NSGlassEffectView` in a key window of an app in front — 27.2.1
/// (26B131) on the test MacBook, 26.6.2 (25G83) in the virtual machine — at eleven shapes from 30 to 640 points,
/// light and dark. A window that is not key gets other numbers, and no highlight. A fresh `glassBackground`
/// filter has no inputs at all, so the table holds every input AppKit set, not only the ones that vary. Most
/// follow the shape's short side by rules that reproduce every reading; the few that follow no rule found are
/// straight lines between the readings, and say so. `GlassActiveReadings.json` in the tests holds the readings,
/// and the tests check the table against every one. How to take them again after a system update:
/// `Documentations/Internal/LaunchpadReplica.md`, 「自搭玻璃」.
package struct SpringboardGlassParameters: Equatable, Sendable {
    /// One input of the filter.
    package enum Input: Equatable, Sendable {
        case number(Double)
        case flag(Bool)
        case color(red: Double, green: Double, blue: Double, alpha: Double)
        case size(width: Double, height: Double)

        /// The value as the filter takes it.
        var objectValue: Any {
            switch self {
            case let .number(number):
                NSNumber(value: number)
            case let .flag(flag):
                NSNumber(value: flag)
            case let .color(red, green, blue, alpha):
                CGColor(colorSpace: Self.extendedSRGB, components: [red, green, blue, alpha])
                    ?? CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
            case let .size(width, height):
                NSValue(size: NSSize(width: width, height: height))
            }
        }

        /// The colour, for a colour; nil for any other input.
        var colorValue: CGColor? {
            guard case .color = self else { return nil }
            return (objectValue as! CGColor)
        }

        // AppKit's colours are in extended sRGB.
        private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    }

    /// `CABackdropLayer.scale`: the resolution the backdrop captures at.
    package var backdropScale: Double
    /// `CABackdropLayer.marginWidth`; the backdrop also reaches this far past the shape on every side.
    package var backdropMarginWidth: Double
    /// `CASDFLayer.smoothness`.
    package var smoothness: Double
    /// `CASDFOutputEffect.minimum` and `maximum`.
    package var outputMinimum: Double
    package var outputMaximum: Double
    /// The `glassBackground` filter's inputs by name, without `inputSourceSublayerName`.
    package var filterInputs: [String: Input]
    /// The highlight over the backdrop; nil for none.
    package var highlight: Highlight?

    /// The layer `NSGlassEffectView` puts over its backdrop while its window is key: a `CASDFLayer` of the
    /// shape whose `CASDFKeyFillHighlightEffect` lights its edge, through a `vibrantColorMatrix` filter.
    package struct Highlight: Equatable, Sendable {
        /// The effect's three diffuse scales, which 26's effect does not have.
        package struct DiffuseScales: Equatable, Sendable {
            package var height: Double
            package var amount: Double
            package var spread: Double
        }

        /// The layer's `CASDFLayer.smoothness`.
        package var smoothness: Double
        /// The `vibrantColorMatrix` filter's `inputColorMatrix`, 20 entries row by row, and its `inputClamp`.
        package var colorMatrix: [Float]
        package var colorMatrixClamp: Double
        package var keyColor: Input
        package var keyHeight: Double
        package var keyAngle: Double
        package var keySpread: Double
        package var keyAmount: Double
        package var keyHeightScale: Double
        package var keyHeightOffset: Double
        package var keySpreadScale: Double
        package var keySpreadOffset: Double
        package var fillColor: Input
        package var fillHeight: Double
        package var fillAngle: Double
        package var fillSpread: Double
        package var fillAmount: Double
        package var fillHeightScale: Double
        package var fillHeightOffset: Double
        package var fillSpreadScale: Double
        package var fillSpreadOffset: Double
        package var curvature: Double
        package var isGlobal: Bool
        package var diffuseScales: DiffuseScales?

        /// The highlight both systems draw: white key and fill lights of the same spread, reaching one point in at
        /// half strength, through the colour matrix with a clamp of 1; their scales 1 and offsets 0.
        init(
            smoothness: Double,
            colorMatrix: [Float],
            keyAngle: Double,
            fillAngle: Double,
            spread: Double,
            curvature: Double,
            diffuseScales: DiffuseScales?
        ) {
            self.smoothness = smoothness
            self.colorMatrix = colorMatrix
            colorMatrixClamp = 1
            keyColor = .color(red: 1, green: 1, blue: 1, alpha: 1)
            keyHeight = 1
            self.keyAngle = keyAngle
            keySpread = spread
            keyAmount = 0.5
            keyHeightScale = 1
            keyHeightOffset = 0
            keySpreadScale = 1
            keySpreadOffset = 0
            fillColor = .color(red: 1, green: 1, blue: 1, alpha: 1)
            fillHeight = 1
            self.fillAngle = fillAngle
            fillSpread = spread
            fillAmount = 0.5
            fillHeightScale = 1
            fillHeightOffset = 0
            fillSpreadScale = 1
            fillSpreadOffset = 0
            self.curvature = curvature
            isGlobal = false
            self.diffuseScales = diffuseScales
        }
    }

    /// Regular glass for a shape of `shapeSize`, as `NSGlassEffectView` draws it on the given macOS; nil
    /// before macOS 26, which has no such glass. A macOS newer than 27 gets 27's.
    package static func regular(
        appearance: SpringboardGlassLayer.Appearance,
        shapeSize: CGSize,
        operatingSystemMajorVersion: Int
    ) -> SpringboardGlassParameters? {
        let shortSide = Double(max(0, min(shapeSize.width, shapeSize.height)))
        switch operatingSystemMajorVersion {
        case ..<26:
            return nil
        case 26:
            return macOS26(appearance: appearance, shortSide: shortSide)
        default:
            return macOS27(appearance: appearance, shortSide: shortSide)
        }
    }

    /// macOS 27.2.1, in a key window, but for the highlight's shape and the filter's dark edge, which follow 26
    /// (see below). Samples (short side: blur opacity 0 / 1, shadow opacity / radius, margin, output maximum,
    /// highlight spread as read; light unless marked): 250 × 30: 0 / 0, 0.04 / 4, 16, 8.89035767,
    /// 80°. 84 × 84 dark: 0.166666657 / 0.0833333284, 0.156666666 / 8.16666667, 29.4, 10.5523387, 80°. 160 × 160:
    /// 0.8 / 0.4, 0.4 / 24, 56, 37.9027993, 86.67°. 560 × 640: 0.8 / 0.4, 0.4 / 24, 196, 37.9027993, 90°.
    private static func macOS27(appearance: SpringboardGlassLayer.Appearance, shortSide: Double) -> SpringboardGlassParameters {
        let isLight = appearance == .light
        let isLarge = shortSide > 64
        // Most of what grows with the shape grows from a short side of 64 points to 160.
        let growth = clamped((shortSide - 64) / 96)
        var inputs: [String: Input] = [
            "inputRefractionDistance0": .number(-1),
            "inputRefractionDistance1": .number(0),
            "inputRefractionOpacity": .number(0.6),
            "inputBlurRadius": .number(5),
            "inputBlurOpacity2": .number(0.5),
            "inputBlurOpacity3": .number(1),
            "inputBlurDistance1": .number(-1),
            "inputBlurDistance2": .number(0),
            "inputBlurDistance3": .number(0),
            "inputFaceOpacity": .number(1),
            "inputBleedDistance0": .number(1),
            "inputBleedDistance1": .number(0),
            "inputShadowOffset": .size(width: 0, height: 8),
            "inputShadowAmount": .number(0),
            "inputShadowHeight": .number(0),
            "inputShadowColorMatrixWhite": .number(1),
            "inputShadowColorMatrixBlack": .number(0),
            "inputShadowColorMatrixSaturation": .number(1),
            "inputShadowColorMatrixFillColor": .color(red: 0, green: 0, blue: 0, alpha: 0.3),
            "inputShadowDistanceOffset": .number(0),
            "inputShadowBlurRadius": .number(0),
            "inputRingShadowOffset": .number(8),
            "inputRingShadowStrokeWidth": .number(4),
            "inputRingShadowBlurRadius": .number(5),
            "inputRingShadowOpacity": .number(0.06),
            "inputRingShadowMask": .number(1),
            // The dark edge under the highlight layer.
            "inputKeyFillHighlightHeight": .number(0.5),
            "inputKeyFillHighlightAngle": .number(Double.pi / 2),
            "inputKeyFillHighlightAmount": .number(0.4),
            "inputKeyFillHighlightEffectOffset": .number(-0.5),
            // Deliberately off 27's reading of −0.25, which darkens: that dark edge shows as a line along the
            // sides the highlight does not reach, which neither 26 nor Apple's pictures have. Its strength stays
            // as read: a strength of 0 made the filter draw a column of garbage colours along the sides.
            "inputKeyFillHighlightColorBias": .number(0),
            "inputBlurFillBlurRadius": .number(8),
            "inputBlurFillNormalOpacity": .number(0.5),
            "inputSDRHoldingToneEnabled": .flag(false),
            "inputSDRHoldingToneWhite": .number(1),
            "inputSDRGradientDistance0": .number(0),
            "inputSDRGradientDistance1": .number(0),
            "inputSDRShadowOpacity": .number(0),
            "inputMaxHeadroom": .number(9999),
            "inputShadowVibrancyContribution": .number(0),
            "inputClampPreserveHue": .flag(false),
            // Light and dark.
            "inputFaceColorMatrixWhite": .number(isLight ? 1.03 : 1.125),
            "inputFaceColorMatrixBlack": .number(isLight ? 0.4 : 0.125),
            "inputFaceColorMatrixSaturation": .number(isLight ? 1.2 : 1.3),
            "inputFaceColorMatrixFillColor": isLight
                ? .color(red: 1, green: 1, blue: 1, alpha: 0.2)
                : .color(red: 0, green: 0, blue: 0, alpha: 0),
            "inputBleedDarkenBlend": .flag(isLight),
            "inputBleedColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputBleedColorMatrixBlack": .number(isLight ? 0.9 : 0.125),
            "inputBleedColorMatrixSaturation": .number(isLight ? 1.2 : 1),
            "inputKeyFillHighlightSpread": .number(degrees(isLight ? 96 : 75)),
            "inputKeyFillHighlightSpreadSDR": .number(degrees(isLight ? 106 : 75)),
            "inputBlurFillLightenOpacity": .number(isLight ? 0.9 : 0),
            "inputBlurFillDarkenOpacity": .number(isLight ? 0 : 0.9),
            "inputClamp": .number(isLight ? 1.06961012 : 1.30831087),
        ]
        // By the short side.
        let darkMaximumLuma = max(0.35, 0.6 - max(0, shortSide - 64) / 160)
        let outerRefractionAmount = max(16, shortSide / 4)
        inputs["inputInnerRefractionAmount"] = .number(-min(shortSide / 2, 60))
        inputs["inputInnerRefractionHeight"] = .number(min(shortSide / 4, 20))
        inputs["inputOuterRefractionAmount"] = .number(outerRefractionAmount)
        inputs["inputOuterRefractionHeight"] = .number(max(16, 0.2 * shortSide))
        inputs["inputBlurOpacity0"] = .number(0.8 * growth)
        inputs["inputBlurOpacity1"] = .number(0.4 * growth)
        inputs["inputBlurDistance0"] = .number(-shortSide / 2)
        inputs["inputFaceColorMatrixMaxLuma"] = .number(isLight ? 1 : darkMaximumLuma)
        inputs["inputFaceColorMatrixMaxLumaSDR"] = .number(isLight ? 0.94 : darkMaximumLuma)
        inputs["inputBleedAmount"] = .number(0.35 * shortSide)
        inputs["inputBleedHeight"] = .number(0.35 * shortSide)
        inputs["inputBleedBlurRadius"] = .number(isLarge ? min(0.35 * shortSide, 160) : 0)
        inputs["inputBleedOpacity"] = .number((isLight ? 0.5 : 0.8) * growth)
        inputs["inputShadowOpacity"] = .number(0.04 + (isLight ? 0.36 : 0.56) * growth)
        inputs["inputShadowRadius"] = .number(4 + 20 * growth)
        return SpringboardGlassParameters(
            // Captured at half resolution up to a short side of 144 points light, 153 dark.
            backdropScale: shortSide < (isLight ? 145 : 154) ? 0.5 : 0.25,
            // As far as the bleed reaches, or the outer refraction on a small shape, whose bleed is off.
            backdropMarginWidth: isLarge ? 0.35 * shortSide : outerRefractionAmount,
            smoothness: 8,
            outputMinimum: -10000,
            // No rule found that gives these; between the sampled sizes, a straight line.
            outputMaximum: interpolated(
                at: shortSide,
                through: isLight
                    ? [(70, 8.89035767), (84, 9.7653871), (96, 13.8522144), (120, 22.4972555), (160, 37.9027993)]
                    : [(70, 8.89035767), (84, 10.5523387), (96, 14.9970132), (120, 24.3277396), (160, 39.8303031)]
            ),
            filterInputs: inputs,
            // The highlight's shape deliberately follows 26's, not 27's readings, to match 26 and Apple's pictures:
            // 27 lights the top and bottom (key at 0, fill at π, 80° wide up to a short side of 96 points and 90°
            // from 192, curvature 0.75, smoothness 8), so its straight sides go unlit. Its colours, strength,
            // diffuse scales and colour matrix are 27's.
            highlight: Highlight(
                smoothness: 0,
                // Printed by the filter to four decimals; the same light and dark.
                colorMatrix: [
                    1.1202, -0.1894, -0.019, 0, 0.1471,
                    -0.0563, 0.9871, -0.0191, 0, 0.1471,
                    -0.0563, -0.1893, 1.1574, 0, 0.1471,
                    0, 0, 0, 1, 0,
                ],
                keyAngle: -Double.pi / 4,
                fillAngle: 3 * Double.pi / 4,
                spread: macOS26HighlightSpread(shortSide: shortSide),
                curvature: 0.7,
                diffuseScales: Highlight.DiffuseScales(height: 8, amount: 0.15, spread: 0.65)
            )
        )
    }

    /// macOS 26.6.2, in a key window; its filter has no key-fill highlight, blur fill, ring shadow, aberration or
    /// maximum luma inputs. Samples (short side: blur radius, shadow opacity, margin, output maximum, highlight
    /// spread; light unless marked): 250 × 30: 5.33333333, 0.5, 6, 39.5276376, 90°. 84 × 84 dark: 6.19047619,
    /// 0.351785719, 60.5, 36.9655126, 90°. 192 × 192: 8, 0.25, 83, 34.4638808, 141.56°. 560 × 640: 8, 0.25, 196,
    /// 34.4638808, 160°.
    private static func macOS26(appearance: SpringboardGlassLayer.Appearance, shortSide: Double) -> SpringboardGlassParameters {
        let isLight = appearance == .light
        // The face, the shadow's blur and the bleed's change once, above a short side of 64 points.
        let isLarge = shortSide > 64
        // The bleed and the shadow's vibrancy grow from a short side of 64 points to 160; the blur and the shadow's
        // opacity from 48 to 160.
        let growth = clamped((shortSide - 64) / 96)
        let earlyGrowth = clamped((shortSide - 48) / 112)
        var inputs: [String: Input] = [
            "inputInnerRefractionHeight": .number(0),
            "inputRefractionDistance0": .number(-1),
            "inputRefractionDistance1": .number(-0.5),
            "inputRefractionOpacity": .number(0.3),
            "inputBlurOpacity0": .number(1),
            "inputBlurOpacity1": .number(0.5),
            "inputBlurOpacity2": .number(0.5),
            "inputBlurOpacity3": .number(1),
            "inputBlurOpacity4": .number(1),
            "inputBlurDistance1": .number(-1),
            "inputBlurDistance2": .number(0),
            "inputBlurDistance3": .number(0),
            "inputFaceOpacity": .number(1),
            "inputFaceColorMatrixSaturation": .number(1),
            "inputBleedDistance0": .number(1),
            "inputBleedDistance1": .number(0),
            "inputShadowOffset": .size(width: 0, height: 8),
            "inputShadowColorMatrixBlack": .number(0),
            "inputShadowDistanceOffset": .number(0),
            "inputShadowRadius": .number(24),
            "inputSDRHoldingToneEnabled": .flag(true),
            "inputSDRHoldingToneWhite": .number(0.97),
            "inputSDRGradientDistance0": .number(-1),
            "inputSDRGradientDistance1": .number(-0.5),
            "inputMaxHeadroom": .number(9999),
            "inputClampPreserveHue": .flag(false),
            // Light and dark.
            "inputBleedDarkenBlend": .flag(isLight),
            "inputBleedColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputBleedColorMatrixBlack": .number(isLight ? 0.9 : 0),
            "inputBleedColorMatrixSaturation": .number(isLight ? 1.2 : 1),
            "inputShadowColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputShadowColorMatrixSaturation": .number(isLight ? 1.8 : 1),
            "inputClamp": .number(isLight ? 1.06961012 : 1),
        ]
        let faceFillAlpha = isLarge ? 0.4 : 0.25
        let outerRefractionAmount = 0.2 * shortSide
        let shadowAmount = min(0.625 * shortSide, 75)
        inputs["inputInnerRefractionAmount"] = .number(-min(0.8 * shortSide, 60))
        inputs["inputOuterRefractionAmount"] = .number(outerRefractionAmount)
        inputs["inputOuterRefractionHeight"] = .number(0.125 * shortSide)
        inputs["inputBlurRadius"] = .number(16 / 3 + 8 / 3 * earlyGrowth)
        inputs["inputBlurDistance0"] = .number(-shortSide / 2)
        inputs["inputBlurDistance4"] = .number(outerRefractionAmount)
        inputs["inputFaceColorMatrixWhite"] = .number(isLight ? 1.03 : (isLarge ? 0.6 : 0.45))
        inputs["inputFaceColorMatrixBlack"] = .number(isLight ? (isLarge ? 0.5 : 0.85) : (isLarge ? 0.2 : 0.1))
        inputs["inputFaceColorMatrixFillColor"] = isLight
            ? .color(red: 1, green: 1, blue: 1, alpha: faceFillAlpha)
            : .color(red: 0, green: 0, blue: 0, alpha: faceFillAlpha)
        inputs["inputBleedAmount"] = .number(0.35 * shortSide)
        inputs["inputBleedHeight"] = .number(0.35 * shortSide)
        inputs["inputBleedBlurRadius"] = .number(isLarge ? min(0.7 * shortSide, 160) : 0)
        inputs["inputBleedOpacity"] = .number((isLight ? 0.5 : 0.8) * growth)
        inputs["inputShadowAmount"] = .number(shadowAmount)
        inputs["inputShadowHeight"] = .number(0.4 * shortSide)
        inputs["inputShadowOpacity"] = .number(isLight ? 0.5 - 0.25 * earlyGrowth : 0.4 - 0.15 * earlyGrowth)
        inputs["inputShadowBlurRadius"] = .number(isLarge ? 40 : 0)
        inputs["inputSDRShadowOpacity"] = .number(0.08 + 0.16 * earlyGrowth)
        inputs["inputShadowVibrancyContribution"] = .number(growth)
        // Dark glass has no shadow fill.
        if isLight {
            inputs["inputShadowColorMatrixFillColor"] = .color(red: 0, green: 0, blue: 0, alpha: isLarge ? 0.12 : 0.05)
        }
        return SpringboardGlassParameters(
            backdropScale: 0.25,
            // As far as the shadow (pushed 8 points down) or the bleed reaches, whichever is further; on a small
            // shape, whose shadow is not blurred and bleed is off, as far as the outer refraction.
            backdropMarginWidth: isLarge ? max(shadowAmount + 8, 0.35 * shortSide) : outerRefractionAmount,
            smoothness: 0,
            outputMinimum: -10000,
            // No rule found that gives these; between the sampled sizes, a straight line.
            outputMaximum: interpolated(
                at: shortSide,
                through: isLight
                    ? [(48, 39.5276376), (64, 38.9884639), (70, 38.7753884), (84, 38.2522283), (96, 37.7714085), (120, 36.7011937), (160, 34.4638808)]
                    : [(48, 37.9027993), (64, 37.5012086), (70, 37.3446427), (84, 36.9655126), (96, 36.6238563), (120, 35.887688), (160, 34.4638808)]
            ),
            filterInputs: inputs,
            highlight: Highlight(
                smoothness: 0,
                // Printed by the filter to four decimals.
                colorMatrix: isLight
                    ? [
                        1.2024, -1.0014, -0.101, 0, 0.9,
                        -0.2976, 0.4987, -0.1011, 0, 0.9,
                        -0.2977, -1.0012, 1.3989, 0, 0.9,
                        0, 0, 0, 1, 0,
                    ]
                    : [
                        2.6492, -1.1803, -0.1189, 0, 0.15,
                        -0.3507, 1.8199, -0.1192, 0, 0.15,
                        -0.3509, -1.1799, 2.8809, 0, 0.15,
                        0, 0, 0, 1, 0,
                    ],
                // The key light at −45°, the fill opposite it at 135°, as read: in SwiftUI's layer tree, whose y runs
                // down. `SpringboardGlassLayer` turns them for its own.
                keyAngle: -Double.pi / 4,
                fillAngle: 3 * Double.pi / 4,
                spread: macOS26HighlightSpread(shortSide: shortSide),
                curvature: 0.7,
                diffuseScales: nil
            )
        )
    }

    /// 26's highlight spread: 90° up to a short side of 160 points, 141.56° at 192 and 160° from 400. Only one
    /// reading lies between, so a straight line between the readings.
    private static func macOS26HighlightSpread(shortSide: Double) -> Double {
        interpolated(at: shortSide, through: [(160, Double.pi / 2), (192, 2.47065447), (400, degrees(160))])
    }

    /// `value` held between 0 and 1.
    private static func clamped(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private static func degrees(_ degrees: Double) -> Double {
        degrees * .pi / 180
    }

    /// The value at `shortSide` on straight lines between `samples`, which are in order of short side; the first
    /// sample's value before them, the last's after.
    private static func interpolated(at shortSide: Double, through samples: [(shortSide: Double, value: Double)]) -> Double {
        guard let first = samples.first, shortSide > first.shortSide else { return samples.first?.value ?? 0 }
        for (lower, upper) in zip(samples, samples.dropFirst()) where shortSide <= upper.shortSide {
            guard shortSide < upper.shortSide else { return upper.value }
            return lower.value + (upper.value - lower.value) * (shortSide - lower.shortSide) / (upper.shortSide - lower.shortSide)
        }
        return samples.last?.value ?? 0
    }
}
