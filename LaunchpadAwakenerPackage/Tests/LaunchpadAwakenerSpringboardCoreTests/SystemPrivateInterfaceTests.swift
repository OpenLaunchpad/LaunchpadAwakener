import CoreGraphics
import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The private classes of IconServices, CoreUI, SkyLight and QuartzCore the springboard calls directly, as
/// `LaunchpadAwakenerPrivateInterfaces` declares them. Nothing checks those declarations at run time, so these
/// call them on the machine the tests run on: one that no longer matches the system fails here, or
/// crashes the test process, instead of the Dock.
@Suite("System private interfaces")
struct SystemPrivateInterfaceTests {
    init() {
        // The Dock and the standalone app have IconServices loaded already; the test process does not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    /// Every icon the springboard shows comes through `IconServicesBridge`. This also caught `ISIcon` being
    /// a class cluster: `+alloc` hands out an `ISIconFactory`, which is where `initWithURL:` lives.
    @Test func rendersAnApplicationIcon() throws {
        let descriptor = try #require(IconServicesBridge.makeDescriptor(copying: nil, pointSize: 64, scale: 2))
        let image = try #require(IconServicesBridge.makeIconImage(
            forFileAt: URL(filePath: "/System/Applications/Calculator.app"),
            descriptor: descriptor
        ))

        #expect(image.width >= 128)
        #expect(image.width == image.height)
    }

    /// What the Calendar's icon is composed with, without CalendarUIKit: the canvas IconServices gives a
    /// descriptor, a system colour for any appearance, the group setters CalendarUIKit uses, and the feature flag
    /// that picks the look of 27. ``CalendarIconCompositionTests`` looks at what is drawn.
    @Test func composesTheCalendarsLayers() throws {
        let specification = try #require(IFIconSpecification.defaultIconSpecification()?.imageSpecification(forSize: CGSize(width: 64, height: 64), scale: 2))
        #expect(specification.size.width > 0)
        #expect(specification.size.width == specification.size.height)
        #expect(specification.scale >= 1)
        #expect(IFColor(systemColor: 13) != nil)

        let group = ISIconLayerGroup()
        group.setTranslucency(0.3)
        group.setTranslucency(0.5, forAppearance: 1)
        group.setShadow(0.3, forAppearance: 0)
        group.setShadowStyle(0, forAppearance: 2)
        if ISIconLayerGroup.instancesRespond(to: NSSelectorFromString("specularPlacement")) {
            group.setSpecularPlacement(1)
        }
        // A flag every macOS since 26 declares, and one no system declares.
        _ = _os_feature_enabled_impl("SwiftUI", "Calistoga")
        #expect(!_os_feature_enabled_impl("LaunchpadAwakener", "NoSuchFeature"))
    }

    /// CoreUI's asset catalog reader, which the Clock's hands come out of: the Clock's Dock tile plug-in keeps
    /// them in its `Assets.car`, 1024 pixels square.
    @Test func readsAnImageOutOfAnAssetCatalog() throws {
        let catalog = try CUICatalog(url: LiveIconRenderer.clockPlugInAssetCatalogURL)
        let namedImage = try #require(catalog.image(withName: "HourHand", scaleFactor: 1))
        let image = try #require(namedImage.image)

        #expect(image.width == 1024)
        #expect(image.height == 1024)
        #expect(catalog.image(withName: "NoSuchImageInTheCatalog", scaleFactor: 1) == nil)
        // The second hand has a light and a dark rendition; the hour hand only one, for no appearance in particular.
        let lightSecondHand = try #require(catalog.image(withName: "Secondhand", scaleFactor: 1, appearanceName: "NSAppearanceNameAqua")?.image)
        #expect(lightSecondHand.width == 1024)
        #expect(catalog.image(withName: "HourHand", scaleFactor: 1, appearanceName: "NSAppearanceNameAqua") == nil)
    }

    /// The layered icon the Clock's plug-in composes: an image in a layer element, set up as the plug-in sets its
    /// hands, in a layer group over the clock face's type. ``LiveIconRendererTests`` looks at what it draws.
    @Test func composesALayeredIcon() throws {
        let context = try #require(CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try #require(context.makeImage())
        let image = IFImage(cgImage: cgImage, scale: 2)
        let element = ISIconLayerElement(images: [image])
        element.setOpacity(0.95)
        element.setOpacity(1, forAppearance: 1)
        element.setFillColor(IFColor.white, forAppearance: 1)
        element.setHasEffects(true)
        let group = ISIconLayerGroup()
        group.setOpacity(1)
        group.setHasOverlappingChildSpecularsCombined(false)
        group.setHasSpecular(false)
        group.setShadow(0.125)
        group.setShadowStyle(1)
        group.setLayers([element])

        let icon = try #require(ISIcon(typeIdentifier: "com.apple.application-icon.clock.base", layerGroups: [group]))

        #expect(NSStringFromClass(type(of: icon)) == "ISLayeredIcon")
    }

    /// SkyLight's own notification centre, where it tells every process with a window server connection that the
    /// icon appearance has changed — the notification AppKit turns into
    /// `NSWorkspaceIconAppearanceConfigurationDidChangeNotification`.
    @Test func reachesSkyLightsCoordinatedNotificationCenter() {
        let center = SLSCoordinatedLocalNotificationCenter()

        #expect(center === SLSCoordinatedLocalNotificationCenter())
        #expect(Notification.Name.slsCoordinatedIconAppearanceConfigurationChangeNotificationName.rawValue == "kSLSCoordinatedIconAppearanceConfigurationChangeNotificationName")
    }

    @Test func makesTheDesktopFilters() throws {
        let filters = try #require(QuartzCorePrivate.desktopBackgroundFilters())

        #expect(filters.count == 3)
    }

    @Test func glassFilterNamesItsInputs() throws {
        let glassFilter = try #require(CAFilter(type: "glassBackground"))
        let unknownFilter = try #require(CAFilter(type: "noSuchFilterType"))

        #expect(glassFilter.inputKeys.contains("inputSourceSublayerName"))
        #expect(unknownFilter.inputKeys.isEmpty)
    }

    @Test func backdropLayerKeepsItsSettings() {
        let backdropLayer = CABackdropLayer()

        backdropLayer.groupName = "launchpad-test"
        backdropLayer.scale = 0.25
        backdropLayer.marginWidth = 0.5
        backdropLayer.windowServerAware = true

        #expect(backdropLayer.groupName == "launchpad-test")
        #expect(backdropLayer.scale == 0.25)
        #expect(backdropLayer.marginWidth == 0.5)
        #expect(backdropLayer.windowServerAware)
    }

    @Test func signedDistanceFieldLayerKeepsItsEffect() throws {
        let outputEffect = CASDFOutputEffect()
        outputEffect.minimum = -10000
        outputEffect.maximum = 1.5
        let signedDistanceFieldLayer = CASDFLayer()

        signedDistanceFieldLayer.effect = outputEffect
        signedDistanceFieldLayer.smoothness = 8
        signedDistanceFieldLayer.addSublayer(CASDFElementLayer())

        let keptEffect = try #require(signedDistanceFieldLayer.effect as? CASDFOutputEffect)
        #expect(keptEffect.minimum == -10000)
        #expect(keptEffect.maximum == 1.5)
        #expect(signedDistanceFieldLayer.smoothness == 8)
        #expect(signedDistanceFieldLayer.sublayers?.first is CASDFElementLayer)
    }

    @Test func layerHostKeepsItsContext() {
        let layerHost = CALayerHost()

        layerHost.contextId = 42

        #expect(layerHost.contextId == 42)
    }
}
