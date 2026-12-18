import CoreGraphics
import Foundation

/// What `NSGlassEffectView` sets up for its regular glass, as a built-in table: the `glassBackground`
/// filter's inputs, and the backdrop and signed distance field around it.
///
/// Every number was read off an `NSGlassEffectView` in a window that never went on screen: the macOS 27
/// table on 27.2.1 (26B131), the macOS 26 table on 26.6.2 (25G83), both on 2026-12-18, at shapes from
/// 20 to 1000 points with light and dark appearances. A fresh `glassBackground` filter has no inputs at
/// all, so the table holds every input AppKit set, not only the ones that vary. Some follow the shape's
/// short side; the rules below reproduce every point sampled, the three listed in each table exactly.
/// How to take them again after a system update: `Documentations/Internal/LaunchpadReplica.md`, 「自搭玻璃」.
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

    /// macOS 27.2.1. Samples (short side: inner refraction amount / height, blur opacity 0 and 1, bleed,
    /// backdrop scale; dark maximum luma): 70 × 70: −35 / 17.5, 0.425, 24.5, 0.5; 0.5625. 250 × 30:
    /// −15 / 7.5, 0.4, 10.5, 0.5; 0.6. 560 × 640: −60 / 20, 0.8, 196, 0.25; 0.35.
    private static func macOS27(appearance: SpringboardGlassLayer.Appearance, shortSide: Double) -> SpringboardGlassParameters {
        let isLight = appearance == .light
        var inputs: [String: Input] = [
            "inputOuterRefractionAmount": .number(0),
            "inputOuterRefractionHeight": .number(0),
            "inputRefractionDistance0": .number(-1),
            "inputRefractionDistance1": .number(0),
            "inputRefractionOpacity": .number(0),
            "inputBlurRadius": .number(5),
            "inputBlurOpacity2": .number(1),
            "inputBlurOpacity3": .number(1),
            "inputBlurDistance0": .number(0),
            "inputBlurDistance1": .number(0),
            "inputBlurDistance2": .number(0),
            "inputBlurDistance3": .number(0),
            "inputFaceOpacity": .number(1),
            "inputBleedBlurRadius": .number(0),
            "inputBleedDistance0": .number(1),
            "inputBleedDistance1": .number(0),
            "inputBleedOpacity": .number(0),
            "inputShadowOffset": .size(width: 0, height: 8),
            "inputShadowAmount": .number(0),
            "inputShadowHeight": .number(0),
            "inputShadowOpacity": .number(0),
            "inputShadowColorMatrixWhite": .number(1),
            "inputShadowColorMatrixBlack": .number(0),
            "inputShadowColorMatrixSaturation": .number(1),
            "inputShadowColorMatrixFillColor": .color(red: 0, green: 0, blue: 0, alpha: 0.3),
            "inputShadowDistanceOffset": .number(0),
            "inputShadowBlurRadius": .number(0),
            "inputShadowRadius": .number(0),
            "inputRingShadowOffset": .number(8),
            "inputRingShadowStrokeWidth": .number(4),
            "inputRingShadowBlurRadius": .number(5),
            "inputRingShadowOpacity": .number(0),
            "inputRingShadowMask": .number(1),
            "inputKeyFillHighlightHeight": .number(0.5),
            "inputKeyFillHighlightAngle": .number(Double.pi / 2),
            "inputKeyFillHighlightSpread": .number(2 * Double.pi / 3),
            "inputKeyFillHighlightSpreadSDR": .number(2 * Double.pi / 3),
            "inputKeyFillHighlightAmount": .number(0.5),
            "inputKeyFillHighlightEffectOffset": .number(-0.5),
            "inputKeyFillHighlightColorBias": .number(-0.1875),
            "inputBlurFillBlurRadius": .number(8),
            "inputBlurFillNormalOpacity": .number(0.5),
            "inputSDRHoldingToneEnabled": .flag(false),
            "inputSDRHoldingToneWhite": .number(1),
            "inputSDRGradientDistance0": .number(1),
            "inputSDRGradientDistance1": .number(1),
            "inputSDRShadowOpacity": .number(0),
            "inputMaxHeadroom": .number(9999),
            "inputShadowVibrancyContribution": .number(0),
            "inputClampPreserveHue": .flag(false),
            // Light and dark.
            "inputFaceColorMatrixWhite": .number(isLight ? 0.96 : 1.125),
            "inputFaceColorMatrixBlack": .number(isLight ? 0.4 : 0.08),
            "inputFaceColorMatrixSaturation": .number(isLight ? 1.2 : 1.3),
            "inputFaceColorMatrixFillColor": isLight
                ? .color(red: 1, green: 1, blue: 1, alpha: 0.2)
                : .color(red: 0, green: 0, blue: 0, alpha: 0),
            "inputBleedDarkenBlend": .flag(isLight),
            "inputBleedColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputBleedColorMatrixBlack": .number(isLight ? 0.9 : 0.125),
            "inputBleedColorMatrixSaturation": .number(isLight ? 1.2 : 1),
            "inputBlurFillLightenOpacity": .number(isLight ? 0.9 : 0),
            "inputBlurFillDarkenOpacity": .number(isLight ? 0 : 0.9),
            "inputClamp": .number(isLight ? 1 : 1.30831087),
        ]
        // By the short side: refraction up to 120 points, blur opacity and dark luma from 64.
        let blurOpacity = 0.4 + min(max((shortSide - 64) / 240, 0), 0.4)
        let darkMaximumLuma = max(0.35, 0.6 - max(0, shortSide - 64) / 160)
        inputs["inputInnerRefractionAmount"] = .number(-min(shortSide / 2, 60))
        inputs["inputInnerRefractionHeight"] = .number(min(shortSide / 4, 20))
        inputs["inputBlurOpacity0"] = .number(blurOpacity)
        inputs["inputBlurOpacity1"] = .number(blurOpacity)
        inputs["inputFaceColorMatrixMaxLuma"] = .number(isLight ? 1 : darkMaximumLuma)
        inputs["inputFaceColorMatrixMaxLumaSDR"] = .number(isLight ? 0.94 : darkMaximumLuma)
        inputs["inputBleedAmount"] = .number(0.35 * shortSide)
        inputs["inputBleedHeight"] = .number(0.35 * shortSide)
        return SpringboardGlassParameters(
            // Captured at half resolution up to a short side of 144 points light, 153 dark.
            backdropScale: shortSide < (isLight ? 145 : 154) ? 0.5 : 0.25,
            backdropMarginWidth: 0.5,
            smoothness: 8,
            outputMinimum: -10000,
            outputMaximum: 1.5,
            filterInputs: inputs
        )
    }

    /// macOS 26.6.2, whose filter has no key-fill highlight, blur fill, ring shadow, aberration or maximum
    /// luma inputs. Samples (short side: inner refraction amount, shadow amount / height, light face white /
    /// black / fill alpha): 70 × 70: −56, 43.75 / 28, 0.95 / 0.5 / 0.35. 250 × 30: −24, 18.75 / 12,
    /// 0.97 / 0.8 / 0.25. 560 × 640: −60, 75 / 224, 0.95 / 0.5 / 0.35.
    private static func macOS26(appearance: SpringboardGlassLayer.Appearance, shortSide: Double) -> SpringboardGlassParameters {
        let isLight = appearance == .light
        // The face changes once, above a short side of 64 points.
        let isLarge = shortSide > 64
        var inputs: [String: Input] = [
            "inputInnerRefractionHeight": .number(0),
            "inputOuterRefractionAmount": .number(0),
            "inputOuterRefractionHeight": .number(0),
            "inputRefractionDistance0": .number(-1),
            "inputRefractionDistance1": .number(-0.5),
            "inputRefractionOpacity": .number(0),
            "inputBlurRadius": .number(8),
            "inputBlurOpacity0": .number(1),
            "inputBlurOpacity1": .number(1),
            "inputBlurOpacity2": .number(1),
            "inputBlurOpacity3": .number(1),
            "inputBlurOpacity4": .number(1),
            "inputBlurDistance0": .number(0),
            "inputBlurDistance1": .number(0),
            "inputBlurDistance2": .number(0),
            "inputBlurDistance3": .number(0),
            "inputBlurDistance4": .number(0),
            "inputFaceOpacity": .number(1),
            "inputFaceColorMatrixSaturation": .number(1),
            "inputBleedBlurRadius": .number(0),
            "inputBleedDistance0": .number(1),
            "inputBleedDistance1": .number(0),
            "inputBleedOpacity": .number(0),
            "inputShadowOffset": .size(width: 0, height: 8),
            "inputShadowOpacity": .number(0),
            "inputShadowColorMatrixBlack": .number(0),
            "inputShadowDistanceOffset": .number(0),
            "inputShadowBlurRadius": .number(0),
            "inputShadowRadius": .number(0),
            "inputSDRHoldingToneEnabled": .flag(false),
            "inputSDRHoldingToneWhite": .number(1),
            "inputSDRGradientDistance0": .number(0),
            "inputSDRGradientDistance1": .number(0),
            "inputSDRShadowOpacity": .number(0),
            "inputMaxHeadroom": .number(9999),
            "inputShadowVibrancyContribution": .number(0),
            "inputClamp": .number(1),
            "inputClampPreserveHue": .flag(false),
            // Light and dark.
            "inputBleedDarkenBlend": .flag(isLight),
            "inputBleedColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputBleedColorMatrixBlack": .number(isLight ? 0.9 : 0),
            "inputBleedColorMatrixSaturation": .number(isLight ? 1.2 : 1),
            "inputShadowColorMatrixWhite": .number(isLight ? 1 : 0.5),
            "inputShadowColorMatrixSaturation": .number(isLight ? 1.8 : 1),
        ]
        let faceFillAlpha = isLarge ? 0.35 : 0.25
        inputs["inputInnerRefractionAmount"] = .number(-min(0.8 * shortSide, 60))
        inputs["inputFaceColorMatrixWhite"] = .number(isLight ? (isLarge ? 0.95 : 0.97) : (isLarge ? 0.6 : 0.5))
        inputs["inputFaceColorMatrixBlack"] = .number(isLight ? (isLarge ? 0.5 : 0.8) : (isLarge ? 0.2 : 0.1))
        inputs["inputFaceColorMatrixFillColor"] = isLight
            ? .color(red: 1, green: 1, blue: 1, alpha: faceFillAlpha)
            : .color(red: 0, green: 0, blue: 0, alpha: faceFillAlpha)
        inputs["inputBleedAmount"] = .number(0.35 * shortSide)
        inputs["inputBleedHeight"] = .number(0.35 * shortSide)
        inputs["inputShadowAmount"] = .number(min(0.625 * shortSide, 75))
        inputs["inputShadowHeight"] = .number(0.4 * shortSide)
        // Dark glass has no shadow fill.
        if isLight {
            inputs["inputShadowColorMatrixFillColor"] = .color(red: 0, green: 0, blue: 0, alpha: isLarge ? 0.12 : 0.05)
        }
        return SpringboardGlassParameters(
            backdropScale: 0.25,
            backdropMarginWidth: 0,
            smoothness: 0,
            outputMinimum: -10000,
            outputMaximum: 1,
            filterInputs: inputs
        )
    }
}
