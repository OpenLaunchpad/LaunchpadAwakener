import CoreGraphics
import Darwin
import Foundation
@testable import LaunchpadAwakenerPayloadCore
import LaunchpadAwakenerPrivateInterfaces
import LaunchpadAwakenerSpringboardCore
import Testing

/// The icon style the injected springboard takes from the Dock's `IconAppearance`.
///
/// Reaching the appearance needs a Dock, but turning it into the springboard's style does not, which is why
/// these hand `DockEnvironment.IconAppearance` a descriptor of their own.
@Suite("The Dock's icon appearance")
struct DockIconAppearanceTests {
    init() {
        // The Dock has IconServices loaded; the test process may not.
        _ = dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW)
    }

    @Test("a tinted style carries the tint of the Dock's descriptor, which the badges and the second hand are coloured from")
    func tintedStyleCarriesTheDescriptorsTint() throws {
        let descriptor = ISImageDescriptor()
        descriptor.tintColor = try #require(IFColor(cgColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)))
        let appearance = DockEnvironment.IconAppearance(iconDescriptor: descriptor, style: 5)

        let iconStyle = appearance.springboardIconStyle

        #expect(iconStyle.style == 5)
        #expect(iconStyle.iconDescriptor === descriptor)
        let components = try #require(iconStyle.tintColor?.components)
        #expect(components.count == 4)
        #expect(abs(components[0] - 0.2) < 0.01)
        #expect(abs(components[1] - 0.4) < 0.01)
        #expect(abs(components[2] - 0.8) < 0.01)
    }

    @Test("a descriptor without a tint gives a style without one")
    func untintedDescriptorGivesNoTint() {
        let appearance = DockEnvironment.IconAppearance(iconDescriptor: ISImageDescriptor(), style: 0)

        #expect(appearance.springboardIconStyle.tintColor == nil)
    }
}
