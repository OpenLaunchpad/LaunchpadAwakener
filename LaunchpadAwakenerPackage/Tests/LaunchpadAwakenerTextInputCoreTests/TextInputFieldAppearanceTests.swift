import AppKit
import LaunchpadAwakenerShared
@testable import LaunchpadAwakenerTextInputCore
import Testing

/// How the helper sets the field it hosts: macOS 15's Light, natural in the search field and centred in a
/// folder's name, unless the payload asks for a weight and an alignment, as the iOS style's folder name
/// does (Bold, from the left).
@Suite("The hosted field's font and alignment")
@MainActor
struct TextInputFieldAppearanceTests {
    private static func configuration(isSearchField: Bool, fontSize: Double, fontWeight: Double? = nil, alignment: TextInputFieldAlignment? = nil) -> TextInputFieldConfiguration {
        TextInputFieldConfiguration(
            isSearchField: isSearchField,
            string: "Utilities",
            selectsAll: !isSearchField,
            hasFocus: true,
            width: 400,
            height: 48,
            fontSize: fontSize,
            screenLeft: 0,
            screenTop: 0,
            fontWeight: fontWeight,
            alignment: alignment
        )
    }

    private static func weight(of font: NSFont) -> CGFloat? {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    @Test("a field asked for Bold from the left is set in Bold, from the left, at the size asked for")
    func buildsBoldLeftAlignedFieldWhenAsked() throws {
        let appearance = TextInputService.fieldAppearance(for: Self.configuration(isSearchField: false, fontSize: 34, fontWeight: 0.4, alignment: .left))

        #expect(appearance.font.pointSize == 34)
        #expect(abs(try #require(Self.weight(of: appearance.font)) - NSFont.Weight.bold.rawValue) < 0.01)
        #expect(appearance.alignment == .left)
    }

    @Test("without a weight or an alignment the fields are macOS 15's: Light, the search field natural, a folder's name centred")
    func keepsLaunchpad15FieldsWithoutNewFields() throws {
        let renameAppearance = TextInputService.fieldAppearance(for: Self.configuration(isSearchField: false, fontSize: 28))
        let searchAppearance = TextInputService.fieldAppearance(for: Self.configuration(isSearchField: true, fontSize: 16))

        #expect(renameAppearance.font.pointSize == 28)
        #expect(abs(try #require(Self.weight(of: renameAppearance.font)) - NSFont.Weight.light.rawValue) < 0.01)
        #expect(renameAppearance.alignment == .center)
        #expect(searchAppearance.font.pointSize == 16)
        #expect(abs(try #require(Self.weight(of: searchAppearance.font)) - NSFont.Weight.light.rawValue) < 0.01)
        #expect(searchAppearance.alignment == .natural)
    }
}
