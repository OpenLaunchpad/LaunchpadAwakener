import CoreGraphics
import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The private classes of IconServices and QuartzCore the springboard calls directly, as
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

    /// CalendarUIKit's category on `ISIcon`, there because the springboard links CalendarUIKit. Making the icon
    /// draws nothing; ``LiveIconRendererTests`` looks at what it draws.
    @Test func makesACalendarIconForADate() throws {
        let icon = try #require(ISIcon(date: Date(timeIntervalSinceReferenceDate: 34_000_000), calendar: Calendar(identifier: .gregorian), format: 0))

        #expect(NSStringFromClass(type(of: icon)) == "CUIKIcon")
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
