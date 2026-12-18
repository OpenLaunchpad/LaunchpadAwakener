import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import Testing

/// The merge follows `-[Tile statusLabel]` in the 27.2 Dock (the application's own label, then the plug-in's,
/// then Notification Center's), and the folder sum follows 15.5's `-[LPGroup _recalculateStatusLabel]`.
@Suite("Badge labels: merging the sources and summing folders")
struct BadgeLabelStoreTests {
    private static func labelUpdate(_ label: String?, _ bundleIdentifier: String, _ source: BadgeLabelSource) -> BadgeLabelUpdate {
        BadgeLabelUpdate(changes: [.label(label, bundleIdentifier: bundleIdentifier, source: source)])
    }

    @Test("the first source with a label wins, in the Dock's order")
    func appliesSourcesInDockOrder() {
        var store = BadgeLabelStore()
        store.apply(Self.labelUpdate("7", "com.apple.MobileSMS", .notificationCenter))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "7")

        store.apply(Self.labelUpdate("Update", "com.apple.MobileSMS", .dockTilePlugIn))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "Update")

        store.apply(Self.labelUpdate("3", "com.apple.MobileSMS", .application))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "3")

        store.apply(Self.labelUpdate(nil, "com.apple.MobileSMS", .application))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "Update")

        store.apply(Self.labelUpdate("", "com.apple.MobileSMS", .dockTilePlugIn))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "7")
    }

    @Test("an application whose badges are turned off shows none, from any source, until they are turned on")
    func hidesEveryLabelOfDisabledApplication() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("3", bundleIdentifier: "com.apple.mail", source: .application),
            .label("9", bundleIdentifier: "com.apple.mail", source: .notificationCenter),
            .label("1", bundleIdentifier: "com.apple.Notes", source: .notificationCenter),
        ]))

        let hidden = store.apply(BadgeLabelUpdate(changes: [.disabledBundleIdentifiers(["com.apple.mail"])]))
        #expect(hidden == ["com.apple.mail"])
        #expect(store.label(forBundleIdentifier: "com.apple.mail") == nil)
        #expect(store.label(forBundleIdentifier: "com.apple.Notes") == "1")
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.mail", "com.apple.Notes"]) == "1")

        let shown = store.apply(BadgeLabelUpdate(changes: [.disabledBundleIdentifiers([])]))
        #expect(shown == ["com.apple.mail"])
        #expect(store.label(forBundleIdentifier: "com.apple.mail") == "3")
    }

    @Test("bundle identifiers match whatever their case, and changes are reported lowercased")
    func matchesBundleIdentifiersCaseInsensitively() {
        var store = BadgeLabelStore()
        let changed = store.apply(Self.labelUpdate("250", "com.apple.MobileSMS", .notificationCenter))
        #expect(changed == ["com.apple.mobilesms"])
        #expect(store.label(forBundleIdentifier: "com.apple.mobilesms") == "250")
        #expect(store.label(forBundleIdentifier: "COM.APPLE.MOBILESMS") == "250")

        store.apply(BadgeLabelUpdate(changes: [.disabledBundleIdentifiers(["COM.Apple.mobilesms"])]))
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == nil)
    }

    @Test("a folder shows the sum of its applications' numeric labels")
    func sumsNumericLabelsForFolder() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("250", bundleIdentifier: "com.apple.MobileSMS", source: .notificationCenter),
            .label("3", bundleIdentifier: "com.apple.mail", source: .application),
            .label("12", bundleIdentifier: "com.apple.podcasts", source: .notificationCenter),
        ]))
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.MobileSMS", "com.apple.mail", "com.apple.podcasts"]) == "265")
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.mail", "com.apple.Safari"]) == "3")
    }

    @Test("labels without a number add nothing to the folder's sum")
    func ignoresNonNumericLabelsInFolderSum() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("!", bundleIdentifier: "com.apple.AppStore", source: .dockTilePlugIn),
            .label("Beta", bundleIdentifier: "com.example.beta", source: .application),
            .label("-4", bundleIdentifier: "com.example.negative", source: .application),
            .label("2", bundleIdentifier: "com.apple.mail", source: .application),
        ]))
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.AppStore", "com.example.beta", "com.example.negative", "com.apple.mail"]) == "2")
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.AppStore", "com.example.beta"]) == nil)
    }

    @Test("a folder whose sum is 0 shows no label")
    func returnsNoFolderLabelForZero() {
        var store = BadgeLabelStore()
        store.apply(Self.labelUpdate("0", "com.apple.mail", .application))
        #expect(store.folderLabel(forBundleIdentifiers: ["com.apple.mail"]) == nil)
        #expect(store.folderLabel(forBundleIdentifiers: []) == nil)
    }

    @Test("replacing a source's labels drops those missing from the new set and reports every change")
    func replaceAllDropsLabelsMissingFromTheNewSet() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("250", bundleIdentifier: "com.apple.MobileSMS", source: .notificationCenter),
            .label("5", bundleIdentifier: "com.apple.mail", source: .notificationCenter),
            .label("1", bundleIdentifier: "com.apple.Notes", source: .notificationCenter),
            .label("2", bundleIdentifier: "com.apple.Notes", source: .application),
        ]))

        let changed = store.apply(BadgeLabelUpdate(changes: [
            .replaceAll(source: .notificationCenter, labels: ["com.apple.MobileSMS": "250", "com.apple.Podcasts": "11", "com.apple.Notes": "4"]),
        ]))
        #expect(changed == ["com.apple.mail", "com.apple.podcasts"])
        #expect(store.label(forBundleIdentifier: "com.apple.mail") == nil)
        #expect(store.label(forBundleIdentifier: "com.apple.MobileSMS") == "250")
        #expect(store.label(forBundleIdentifier: "com.apple.podcasts") == "11")
        #expect(store.label(forBundleIdentifier: "com.apple.Notes") == "2")
    }

    /// macOS 15's badge shows a label as the Dock would: an application's own label as it set it, and
    /// Notification Center's count the way `-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]` (27.2
    /// `0x1000AE13C`) writes it, with `NSNumberFormatter`'s decimal style.
    @Test("Notification Center's counts are written with the decimal style, an application's own label as it is")
    func writesLabelsAsTheDockDoes() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("1250", bundleIdentifier: "com.apple.MobileSMS", source: .notificationCenter),
            .label("1250", bundleIdentifier: "com.apple.mail", source: .application),
            .label("New", bundleIdentifier: "com.apple.Notes", source: .notificationCenter),
        ]))

        let decimalCount = NumberFormatter.localizedString(from: 1250, number: .decimal)
        #expect(store.displayLabel(forBundleIdentifier: "com.apple.MobileSMS") == decimalCount)
        #expect(store.displayLabel(forBundleIdentifier: "com.apple.mail") == "1250")
        #expect(store.displayLabel(forBundleIdentifier: "com.apple.Notes") == "New")
        #expect(store.displayLabel(forBundleIdentifier: "com.apple.Podcasts") == nil)
    }

    /// 15.5's `-[LPGroup _recalculateStatusLabel]` wrote the sum with `-[NSNumber description]`: plain digits.
    @Test("a folder's count is the plain sum, nil for 0")
    func countsFolderAsPlainSum() {
        var store = BadgeLabelStore()
        store.apply(BadgeLabelUpdate(changes: [
            .label("1200", bundleIdentifier: "com.apple.MobileSMS", source: .notificationCenter),
            .label("3", bundleIdentifier: "com.apple.mail", source: .application),
            .label("!", bundleIdentifier: "com.apple.Notes", source: .application),
        ]))

        #expect(store.folderCount(forBundleIdentifiers: ["com.apple.MobileSMS", "com.apple.mail", "com.apple.Notes"]) == 1203)
        #expect(store.folderCount(forBundleIdentifiers: ["com.apple.Notes"]) == nil)
    }
}
