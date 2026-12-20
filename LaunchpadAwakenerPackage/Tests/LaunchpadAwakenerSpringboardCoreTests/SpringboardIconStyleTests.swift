import CoreGraphics
import Darwin
import Foundation
import LaunchpadAwakenerPrivateInterfaces
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Synchronization
import Testing

/// Icons in the host's icon style. In the clear and tinted styles the Dock draws its tiles' icons over glass,
/// blending them into it; Launchpad draws no glass beneath its icons, so it draws them as the Dock draws its
/// stacks and folder tiles: whole, with no compositing filter (`/Volumes/RE/Dock/27.2/Notes/ClearIconStyle.md`).
///
/// The time limit only turns a hang into a failure. It runs from the test's start, including the wait for the
/// main actor behind every other suite's tests, which on GitHub's runners reached a minute and a half: five
/// minutes leaves room for that wait and still ends a hang long before the job's own timeout.
@Suite("Icon style", .timeLimit(.minutes(5)))
@MainActor
struct SpringboardIconStyleTests {
    init() {
        // The Dock and the standalone app have IconServices loaded already; the test process does not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    @Test("an application's icon carries no compositing filter in any style", arguments: [UInt8(0), 1, 2, 3, 4, 5])
    func applicationIconCarriesNoCompositingFilter(style: UInt8) async throws {
        let iconStyle = SpringboardIconStyle(iconDescriptor: ISImageDescriptor(), style: style)
        let picture = UncheckedSendableBox(value: Self.solidImage(gray: 0.5))
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in picture.value },
                makeCalendarImage: { _, _, _ in nil },
                makeClockImage: { _, _, _, _ in nil }
            ),
            currentIconStyle: { iconStyle }
        )
        provider.refreshIconStyle()
        let interface = Self.makeInterface(showing: Self.calculatorLayout, iconProvider: provider)
        let itemLayer = try #require(interface.mainPages.itemLayers.first)
        try #require(await Self.nextIcon(from: provider, handingOnTo: interface) != nil)

        #expect(itemLayer.imageLayer.contents.map { $0 as! CGImage } === picture.value)
        #expect(itemLayer.imageLayer.compositingFilter == nil)
    }

    @Test("a new tint redraws icons in the tinted styles, where the icon is drawn in the tint", arguments: [UInt8(4), 5])
    func newTintRedrawsIcons(style: UInt8) async throws {
        let firstTint = ISImageDescriptor()
        firstTint.tintColor = try #require(IFColor(cgColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)))
        let secondTint = ISImageDescriptor()
        secondTint.tintColor = try #require(IFColor(cgColor: CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1)))
        final class CurrentStyle {
            var iconStyle: SpringboardIconStyle?
        }
        let currentStyle = CurrentStyle()
        currentStyle.iconStyle = SpringboardIconStyle(iconDescriptor: firstTint, style: style, tintColor: firstTint.tintColor?.cgColor)
        let renderCount = Mutex(0)
        let picture = UncheckedSendableBox(value: Self.solidImage(gray: 0.5))
        let provider = SpringboardIconProvider(
            rendering: SpringboardIconRendering(
                makeIconImage: { _, _ in
                    renderCount.withLock { $0 += 1 }
                    return picture.value
                },
                makeCalendarImage: { _, _, _ in nil },
                makeClockImage: { _, _, _, _ in nil }
            ),
            currentIconStyle: { currentStyle.iconStyle }
        )
        provider.refreshIconStyle()
        _ = provider.icon(forApplicationAt: Self.calculatorBundleURL, bundleIdentifier: Self.calculatorApplication.bundleIdentifier, pointSide: 64, scale: 2)
        try #require(await Self.nextIcon(from: provider) != nil)

        currentStyle.iconStyle = SpringboardIconStyle(iconDescriptor: secondTint, style: style, tintColor: secondTint.tintColor?.cgColor)
        provider.iconAppearanceDidChange()
        _ = provider.icon(forApplicationAt: Self.calculatorBundleURL, bundleIdentifier: Self.calculatorApplication.bundleIdentifier, pointSide: 64, scale: 2)
        try #require(await Self.nextIcon(from: provider) != nil)

        #expect(renderCount.withLock { $0 } == 2)
    }

    // MARK: - Helpers

    private static let calculatorBundleURL = URL(filePath: "/System/Applications/Calculator.app")

    private static let calculatorApplication = LaunchpadApplication(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 10),
        title: "Calculator",
        bundleIdentifier: "com.apple.calculator",
        bookmarkData: nil,
        legacyIconPNGData: nil,
        bundleURL: calculatorBundleURL
    )

    private static var calculatorLayout: LaunchpadLayout {
        LaunchpadLayout(pages: [
            LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(calculatorApplication)]),
        ])
    }

    private static func solidImage(gray: CGFloat) -> CGImage {
        let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }

    /// Waits for the provider to finish an icon, handing it on to `interface`; the icon's bundle, or nil after
    /// five seconds.
    private static func nextIcon(from provider: SpringboardIconProvider, handingOnTo interface: SpringboardInterface? = nil) async -> URL? {
        final class Arrival {
            var bundleURL: URL?
        }
        let arrival = Arrival()
        provider.iconDidBecomeAvailable = { bundleURL in
            provider.iconDidBecomeAvailable = nil
            interface?.iconDidBecomeAvailable(forApplicationAt: bundleURL)
            arrival.bundleURL = bundleURL
        }
        // Generous: the icon comes back by way of the main actor, which other suites' tests may keep busy for
        // tens of seconds on a slow runner. An icon that arrives ends the wait at once.
        let deadline = ContinuousClock.now + .seconds(30)
        while arrival.bundleURL == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        provider.iconDidBecomeAvailable = nil
        return arrival.bundleURL
    }

    /// A showing of `layout` off screen, with its icons from `iconProvider`.
    private static func makeInterface(showing layout: LaunchpadLayout, iconProvider: SpringboardIconProvider) -> SpringboardInterface {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: CGSize(width: 1470, height: 956))
        return SpringboardInterface(
            layout: layout,
            metrics: SpringboardMetrics(
                SpringboardMetrics.Input(
                    screenSize: rootLayer.frame.size,
                    dockOrientation: .bottom,
                    dockThickness: 79,
                    notchHeight: 0,
                    rowCount: 5,
                    columnCount: 7,
                    zoomStyle: 0,
                    labelLineHeight: 16
                )
            ),
            scale: 2,
            rootLayer: rootLayer,
            iconProvider: iconProvider,
            applyEdit: { _ in }
        )
    }
}
