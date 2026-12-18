import CoreGraphics
import CoreText
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// Renaming an open folder: a click on its title edits it in place. In the iOS style the editor looks like
/// the title — Bold 34, from the left, where the title's text was — on a translucent backing rounded by
/// 14, as iOS's `SBFolderTitleTextField` shows its edit UI; the hosted field the text input helper builds
/// is asked for the same weight and alignment. macOS 15's style keeps its centred Light 28 editor and asks
/// the helper for nothing new.
@Suite("Renaming iOS-style folders")
@MainActor
struct SpringboardIOSFolderRenamingTests {
    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1470, height: 956),
            dockOrientation: .bottom,
            dockThickness: 79,
            notchHeight: 0,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    private static func application(_ rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Application \(rowIdentifier)",
            bundleIdentifier: "com.example.application\(rowIdentifier)",
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 500),
        title: "Utilities",
        pages: [
            LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 501), applications: (502 ..< 506).map { application($0) }),
        ]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(
            identifier: LaunchpadItemIdentifier(rowIdentifier: 1),
            items: [.application(application(100)), .folder(folder), .application(application(101))]
        ),
    ])

    final class EditLog {
        var edits: [LaunchpadEdit] = []
        /// The interface's root layer, which the interface does not keep.
        var rootLayer: CALayer?
    }

    private final class Clock {
        private var step: UInt64 = 0
        func next() -> UInt64 {
            step += 1
            return step * 100_000_000_000
        }
    }

    private static func makeInterface(style: SpringboardStyle) -> (SpringboardInterface, EditLog) {
        let editLog = EditLog()
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        let interface = SpringboardInterface(
            layout: layout,
            metrics: metrics,
            scale: 2,
            rootLayer: rootLayer,
            style: style,
            backgroundStyle: nil,
            position: .firstPage,
            applyEdit: { editLog.edits.append($0) }
        )
        editLog.rootLayer = rootLayer
        return (interface, editLog)
    }

    private static func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<400 where !isDone() {
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Opens the folder, waits for it to settle and clicks its title, which starts renaming it.
    private static func startRenaming(in interface: SpringboardInterface, clock: Clock) async throws -> any SpringboardOpenFolder {
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(folder, from: folderItemLayer)
        try await wait { !interface.isAnimatingFolder }
        let folderPanel = try #require(interface.folderPanel)
        try #require(interface.isFolderOpen)
        let titleFrame = folderPanel.titleLayer.convert(folderPanel.titleLayer.bounds, to: interface.containerLayer)
        let titleCenter = CGPoint(x: titleFrame.midX, y: titleFrame.midY)
        _ = interface.handleMouseDown(at: titleCenter, timestamp: clock.next())
        _ = interface.handleMouseUp(at: titleCenter, timestamp: clock.next())
        try #require(!folderPanel.titleEditorLayer.isHidden)
        try #require(folderPanel.titleLayer.isHidden)
        return folderPanel
    }

    private static func weight(of font: CTFont) -> CGFloat? {
        let traits = CTFontCopyTraits(font) as NSDictionary
        return (traits[kCTFontWeightTrait] as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    /// The font the editor's text is drawn in; with no text composing it is the text layer's.
    private static func font(of textLayer: CATextLayer) throws -> CTFont {
        let font = try #require(textLayer.font)
        try #require(CFGetTypeID(font) == CTFontGetTypeID())
        return font as! CTFont
    }

    /// A fixed place on screen for the hosted field, as the controller would give it.
    private static let screenTopLeft: (CGRect) -> CGPoint = { rect in CGPoint(x: rect.minX, y: 1000 - rect.maxY) }

    @Test("the iOS style renames a folder in place: Bold 34, from where the title's text was, on a translucent backing rounded by 14")
    func editsTitleInPlaceWithIOSFont() async throws {
        let (interface, editLog) = Self.makeInterface(style: .ios)
        let clock = Clock()
        let folderPanel = try await Self.startRenaming(in: interface, clock: clock)
        let editorLayer = folderPanel.titleEditorLayer
        editorLayer.layoutIfNeeded()

        let editorFont = try Self.font(of: editorLayer.textLayer)
        #expect(CTFontGetSize(editorFont) == 34)
        #expect(try #require(Self.weight(of: editorFont)) > 0.3)

        // The text starts where the title's text started: 15 points into the panel.
        let textStart = editorLayer.textLayer.convert(CGPoint.zero, to: interface.containerLayer).x
        let titleTextStart = folderPanel.titleLayer.convert(CGPoint(x: SpringboardLabelLayer.textInset, y: 0), to: interface.containerLayer).x
        #expect(abs(textStart - titleTextStart) < 0.5)
        let panelInContainer = folderPanel.folderLayer.convert(folderPanel.panelFrame, to: interface.containerLayer)
        #expect(abs(textStart - (panelInContainer.minX + 15)) < 0.5)

        // The backing spans the panel's width, translucent, its corners rounded by 14.
        let backingLayer = try #require(editorLayer.backingLayer)
        let backingColor = try #require(backingLayer.backgroundColor)
        #expect(backingColor.alpha > 0 && backingColor.alpha < 1)
        #expect(backingLayer.cornerRadius == 14)
        let backingInContainer = backingLayer.convert(backingLayer.bounds, to: interface.containerLayer)
        #expect(abs(backingInContainer.minX - panelInContainer.minX) < 0.5)
        #expect(abs(backingInContainer.width - panelInContainer.width) < 0.5)

        // The helper is asked for a Bold 34 field set from the left, over the text area.
        let configuration = try #require(interface.renameFieldConfiguration(screenTopLeft: Self.screenTopLeft))
        #expect(configuration.fontSize == 34)
        #expect(configuration.fontWeight == SpringboardTypography.boldWeight)
        #expect(configuration.alignment == .left)
        #expect(configuration.selectsAll)
        #expect(configuration.string == "Utilities")
        let hostedArea = editorLayer.convert(editorLayer.hostedTextAreaFrame, to: interface.containerLayer)
        #expect(configuration.size == hostedArea.size)
        #expect(abs(hostedArea.minX - (textStart - 1)) < 0.5)

        // Typed and committed with Return, the new name is stored and shown in the title.
        _ = interface.handleKeyDown(keyCode: 0, characters: "A", modifierFlags: [])
        _ = interface.handleKeyDown(keyCode: 36, characters: "\r", modifierFlags: [])
        #expect(editLog.edits.contains(.renameFolder(Self.folder.identifier, title: "A")))
        #expect(folderPanel.titleLayer.string == "A")
        #expect(editorLayer.isHidden)
    }

    @Test("macOS 15's style keeps its rename field: centred Light 28 with no backing, and asks the helper for nothing new")
    func keepsLaunchpad15RenameFieldInDefaultStyle() async throws {
        let (interface, _) = Self.makeInterface(style: .launchpad15)
        let clock = Clock()
        let folderPanel = try await Self.startRenaming(in: interface, clock: clock)
        let editorLayer = folderPanel.titleEditorLayer
        editorLayer.layoutIfNeeded()

        let editorFont = try Self.font(of: editorLayer.textLayer)
        #expect(CTFontGetSize(editorFont) == 28)
        #expect(try #require(Self.weight(of: editorFont)) < 0)
        #expect(editorLayer.backingLayer == nil)
        #expect(editorLayer.backgroundColor == nil)

        // Centred: the text's middle is the editor's.
        let textLayerInEditor = editorLayer.textLayer.convert(editorLayer.textLayer.bounds, to: editorLayer)
        let lineWidth = SpringboardTypography.width(of: "Utilities", in: SpringboardTypography.folderTitleFont)
        #expect(abs(textLayerInEditor.minX + lineWidth / 2 - editorLayer.bounds.midX) < 1)

        let configuration = try #require(interface.renameFieldConfiguration(screenTopLeft: Self.screenTopLeft))
        #expect(configuration.fontSize == 28)
        #expect(configuration.fontWeight == nil)
        #expect(configuration.alignment == nil)
        #expect(configuration.size == editorLayer.bounds.size)
        #expect(editorLayer.hostedTextAreaFrame == editorLayer.bounds)
    }
}
