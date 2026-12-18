import CoreGraphics
import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import LaunchpadAwakenerSpringboardCore
@testable import LaunchpadAwakenerStandaloneCore
import Testing

/// Whether IconServices draws an application's clear icon on GitHub's runners has not been seen; the test that
/// looks at what is drawn runs on the development machines only.
private let isContinuousIntegration = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

/// The standalone app works the icon style out from SkyLight, IconServices and IconFoundation, calling
/// their private classes directly as `LaunchpadAwakenerPrivateInterfaces` declares them. Nothing checks those
/// declarations at run time, so these call them on the machine the tests run on: a declaration that no
/// longer matches the system fails here, or crashes the test process, instead of the app.
@Suite("Standalone icon style")
@MainActor
struct StandaloneIconStyleTests {
    init() {
        // The standalone app has IconServices loaded through AppKit's icon drawing; the test process may not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    @Test func iconStyleResolvesOnThisSystem() {
        #expect(StandaloneIconStyle.current != nil)
    }

    /// The tinted styles, which the machine's own icon appearance rarely exercises.
    @Test func tintColorsComeFromIconFoundation() throws {
        let systemColor = try #require(IFColor(systemColor: 7, appearance: 1, contrast: 0, vibrancy: 0))
        let customColor = try #require(IFColor(cgColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)))
        let descriptor = ISImageDescriptor()

        descriptor.tintColor = systemColor
        #expect(descriptor.tintColor === systemColor)
        descriptor.tintColor = customColor
        #expect(descriptor.tintColor === customColor)
    }

    /// The tint a badge is coloured with in the tinted styles, as IconFoundation holds it.
    @Test func tintColorsGiveTheirCoreGraphicsColor() throws {
        let customColor = try #require(IFColor(cgColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)))
        let systemColor = try #require(IFColor(systemColor: 7, appearance: 0, contrast: 0, vibrancy: 0))

        let customComponents = try #require(customColor.cgColor?.components)
        #expect(customComponents.count == 4)
        #expect(abs(customComponents[2] - 0.8) < 0.01)
        #expect(systemColor.cgColor != nil)
    }

    @Test func skyLightHasAnIconAppearanceConfiguration() throws {
        let configuration = try #require(SLSIconAppearanceConfiguration.fetchCurrentIconAppearanceConfiguration())

        #expect(configuration.iconAppearanceTheme <= 8)
        #expect(configuration.iconTintColorName <= 10)
    }

    // MARK: - Icons with no glass beneath them

    /// The clear and tinted styles set the descriptor up as the Dock's `mitigatedIconDescription` (27.2
    /// `IconAppearance_UpdateIconDescriptors_impl`, `0x10016A9AC`), which never asks for a background: with
    /// one, IconServices draws an image meant to be blended over the Dock's tile glass, and Launchpad draws
    /// no glass beneath its icons.
    @Test(
        "the clear and tinted styles describe icons with no glass beneath them",
        arguments: [
            (theme: UInt32(4), style: UInt8(2), appearance: 0, appearanceVariant: 3),
            (theme: UInt32(5), style: UInt8(3), appearance: 1, appearanceVariant: 3),
            (theme: UInt32(7), style: UInt8(4), appearance: 0, appearanceVariant: 2),
            (theme: UInt32(8), style: UInt8(5), appearance: 1, appearanceVariant: 2),
        ]
    )
    func clearAndTintedStylesDrawNoBackground(theme: UInt32, style: UInt8, appearance: Int, appearanceVariant: Int) throws {
        let configuration = StandaloneIconStyle.Configuration(iconAppearanceTheme: theme, appearanceTheme: 0, iconTintColorName: 6, otherIconTintColor: nil)
        let settings = StandaloneIconStyle.descriptorSettings(for: configuration)

        let descriptor = try #require(StandaloneIconStyle.makeDescriptor(settings: settings, configuration: configuration) as? ISImageDescriptor)

        #expect(settings.style == style)
        #expect(descriptor.appearance == appearance)
        #expect(descriptor.appearanceVariant == appearanceVariant)
        #expect(descriptor.background == 0)
    }

    @Test("the tinted styles keep their tint")
    func tintedStylesKeepTheirTint() throws {
        let configuration = StandaloneIconStyle.Configuration(iconAppearanceTheme: 7, appearanceTheme: 0, iconTintColorName: 6, otherIconTintColor: nil)
        let settings = StandaloneIconStyle.descriptorSettings(for: configuration)

        let descriptor = try #require(StandaloneIconStyle.makeDescriptor(settings: settings, configuration: configuration) as? ISImageDescriptor)

        #expect(descriptor.tintColor != nil)
    }

    /// The bug: the descriptor of the light clear style drew an application's icon as a black square with red
    /// artwork and a blue rim — the channels of an image meant to be blended over glass. Drawn for no glass, the
    /// clear icon is pale and grey, green about as strong as red.
    @Test(
        "an application's icon in the clear style is drawn whole, not as an image to blend over glass",
        .enabled(if: !isContinuousIntegration, "Not seen on GitHub's runners; see isContinuousIntegration")
    )
    func clearIconIsDrawnWhole() throws {
        let configuration = StandaloneIconStyle.Configuration(iconAppearanceTheme: 4, appearanceTheme: 0, iconTintColorName: 0, otherIconTintColor: nil)
        let settings = StandaloneIconStyle.descriptorSettings(for: configuration)
        let template = try #require(StandaloneIconStyle.makeDescriptor(settings: settings, configuration: configuration))
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: template, pointSize: 64, scale: 2))

        let image = try #require(IconServicesBridge.makeIconImage(forFileAt: URL(filePath: "/System/Applications/Calculator.app"), descriptor: descriptor))
        let colour = try #require(try Self.meanOpaqueColour(of: image))

        #expect(colour.green > 0.35, "Mean colour where the icon is opaque: \(colour)")
        #expect(colour.green > colour.red * 0.6, "Mean colour where the icon is opaque: \(colour)")
    }

    /// The colour `image` has where it is drawn, weighted by how opaque it is there, components 0…1.
    private static func meanOpaqueColour(of image: CGImage) throws -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var redSum = 0.0, greenSum = 0.0, blueSum = 0.0, alphaSum = 0.0
        for pixelIndex in stride(from: 0, to: bytes.count, by: 4) {
            redSum += Double(bytes[pixelIndex])
            greenSum += Double(bytes[pixelIndex + 1])
            blueSum += Double(bytes[pixelIndex + 2])
            alphaSum += Double(bytes[pixelIndex + 3])
        }
        guard alphaSum > 0 else { return nil }
        return (redSum / alphaSum, greenSum / alphaSum, blueSum / alphaSum, alphaSum / Double(width * height) / 255)
    }
}
