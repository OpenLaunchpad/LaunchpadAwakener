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
        let appearance = DockEnvironment.IconAppearance(tileIconDescriptor: descriptor, mitigatedIconDescriptor: ISImageDescriptor(), style: 5)

        let iconStyle = appearance.springboardIconStyle

        #expect(iconStyle.style == 5)
        let components = try #require(iconStyle.tintColor?.components)
        #expect(components.count == 4)
        #expect(abs(components[0] - 0.2) < 0.01)
        #expect(abs(components[1] - 0.4) < 0.01)
        #expect(abs(components[2] - 0.8) < 0.01)
    }

    @Test("a descriptor without a tint gives a style without one")
    func untintedDescriptorGivesNoTint() {
        let appearance = DockEnvironment.IconAppearance(tileIconDescriptor: ISImageDescriptor(), mitigatedIconDescriptor: ISImageDescriptor(), style: 0)

        #expect(appearance.springboardIconStyle.tintColor == nil)
    }

    /// The Dock's tile descriptor asks IconServices, in the clear and tinted styles, for an image to blend over
    /// the glass each tile draws beneath its icon; Launchpad draws none, so it takes the descriptor the Dock
    /// draws its stacks and folder tiles with (`-[DOCKFolderTile iconChanged]`, 27.2 `0x1000A4268`).
    @Test("the springboard draws icons with the Dock's descriptor for icons with no glass beneath them", arguments: [UInt8(0), 2, 3, 4, 5])
    func springboardTakesTheMitigatedDescriptor(style: UInt8) {
        let tileDescriptor = ISImageDescriptor()
        let mitigatedDescriptor = ISImageDescriptor()
        let appearance = DockEnvironment.IconAppearance(tileIconDescriptor: tileDescriptor, mitigatedIconDescriptor: mitigatedDescriptor, style: style)

        #expect(appearance.springboardIconStyle.iconDescriptor === mitigatedDescriptor)
    }

    /// The Dock tints the mitigated descriptor in the other styles too, unless the accent colour is multicolour;
    /// the badges and the second hand take a tint in the tinted styles alone, which only the tile descriptor says.
    @Test("the tint comes from the tile descriptor, which holds one in the tinted styles only")
    func tintComesFromTheTileDescriptor() throws {
        let mitigatedDescriptor = ISImageDescriptor()
        mitigatedDescriptor.tintColor = try #require(IFColor(cgColor: CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)))
        let appearance = DockEnvironment.IconAppearance(tileIconDescriptor: ISImageDescriptor(), mitigatedIconDescriptor: mitigatedDescriptor, style: 2)

        #expect(appearance.springboardIconStyle.tintColor == nil)
    }
}
