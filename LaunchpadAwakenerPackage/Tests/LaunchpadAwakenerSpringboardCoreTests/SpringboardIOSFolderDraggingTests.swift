import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// Dragging with the iOS style's folders: the panel is a 3 × 3 square in the middle of the main pages,
/// which stay in sight behind it, and it shows the folder in display pages of nine over the stored pages.
/// A drag leaves the folder by leaving that square; a drop in it is written where it showed, mapped back
/// to the stored page and index (`SpringboardFolderDisplayPages`); a folder held open, or one made by a
/// drop, opens the iOS way; and a press anywhere outside the panel closes it.
@Suite("Dragging with iOS-style folders")
@MainActor
struct SpringboardIOSFolderDraggingTests {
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

    private static func identifier(_ rowIdentifier: Int64) -> LaunchpadItemIdentifier {
        LaunchpadItemIdentifier(rowIdentifier: rowIdentifier)
    }

    private static let firstStoredPage = identifier(501)
    private static let secondStoredPage = identifier(520)

    /// Twelve applications on two stored pages of five and seven, shown as display pages of nine
    /// (502 – 510) and three (511 – 513): the display pages cut across the stored ones.
    private static let folder = LaunchpadFolder(
        identifier: identifier(500),
        title: "Utilities",
        pages: [
            LaunchpadFolderPage(identifier: firstStoredPage, applications: (502 ... 506).map { application($0) }),
            LaunchpadFolderPage(identifier: secondStoredPage, applications: (507 ... 513).map { application($0) }),
        ]
    )

    /// Nine applications on one stored page: one full display page.
    private static let nineFolder = LaunchpadFolder(
        identifier: identifier(600),
        title: "Games",
        pages: [LaunchpadFolderPage(identifier: identifier(601), applications: (602 ... 610).map { application($0) })]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: identifier(1), items: [
            .application(application(100)),
            .folder(folder),
            .application(application(101)),
            .folder(nineFolder),
            .application(application(102)),
        ]),
    ])

    final class EditLog {
        var edits: [LaunchpadEdit] = []
        /// The interface's root layer, which the interface does not keep: the log lives as long as the
        /// interface, whose edits it takes.
        var rootLayer: CALayer?
    }

    /// Moves a hundred seconds apart: slow enough for the springboard to respond to every one at once.
    private final class Clock {
        private var step: UInt64 = 0
        func next() -> UInt64 {
            step += 1
            return step * 100_000_000_000
        }
    }

    private static func makeInterface(style: SpringboardStyle = .ios) -> (SpringboardInterface, EditLog) {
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

    /// Lets Core Animation run the transactions' completion blocks, and the springboard its timers, until
    /// `isDone` holds.
    private static func wait(until isDone: () -> Bool) async throws {
        for _ in 0..<400 where !isDone() {
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func openFolder(_ folder: LaunchpadFolder, in interface: SpringboardInterface) async throws -> SpringboardIOSFolderPanel {
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        try await wait { !interface.isAnimatingFolder }
        try #require(interface.isFolderOpen && !interface.isAnimatingFolder)
        return panel
    }

    private static func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }

    /// The middle of `itemLayer`'s picture, in the container.
    private static func iconCenter(of itemLayer: SpringboardItemLayer, in interface: SpringboardInterface) -> CGPoint {
        itemLayer.layoutIfNeeded()
        return center(of: itemLayer.convert(itemLayer.iconFrame, to: interface.containerLayer))
    }

    /// The middle of cell `index` of the current page of `pages`, in the container.
    private static func cellCenter(_ index: Int, of pages: SpringboardPagedGrids, in interface: SpringboardInterface) throws -> CGPoint {
        let pageGrid = try #require(pages.currentPageGrid)
        return center(of: pageGrid.gridLayer.convert(pageGrid.cellFrame(at: index), to: interface.containerLayer))
    }

    /// The panel's square, in the container.
    private static func panelRect(of panel: SpringboardIOSFolderPanel, in interface: SpringboardInterface) -> CGRect {
        panel.folderLayer.convert(panel.panelFrame, to: interface.containerLayer)
    }

    /// Picks up `itemLayer` and moves it 10 points, starting a drag.
    private static func pickUp(_ itemLayer: SpringboardItemLayer, in interface: SpringboardInterface, clock: Clock) throws -> SpringboardDragSession {
        let start = iconCenter(of: itemLayer, in: interface)
        _ = interface.handleMouseDown(at: start, timestamp: clock.next())
        _ = interface.handleMouseDragged(to: CGPoint(x: start.x + 10, y: start.y), timestamp: clock.next())
        return try #require(interface.dragSession)
    }

    /// Moves the pointer so that the dragged icon's cell is centred on `cellCenter`.
    @discardableResult
    private static func carry(_ dragSession: SpringboardDragSession, to cellCenter: CGPoint, in interface: SpringboardInterface, clock: Clock) -> CGPoint {
        let pointer = CGPoint(x: cellCenter.x - dragSession.grabOffset.x, y: cellCenter.y - dragSession.grabOffset.y)
        _ = interface.handleMouseDragged(to: pointer, timestamp: clock.next())
        return pointer
    }

    private static func drop(at pointer: CGPoint, in interface: SpringboardInterface, clock: Clock) async throws {
        _ = interface.handleMouseUp(at: pointer, timestamp: clock.next())
        try await wait { interface.dragSession == nil }
    }

    /// Picks up the main page's first application and holds it over `folder`'s icon until the folder
    /// springs open and takes it.
    private static func springLoadFolder(_ folder: LaunchpadFolder = folder, in interface: SpringboardInterface, clock: Clock) async throws -> (SpringboardDragSession, CGPoint) {
        let applicationLayer = try #require(interface.mainPages.currentPageGrid?.itemLayers.first)
        let dragSession = try pickUp(applicationLayer, in: interface, clock: clock)
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        let pointer = carry(dragSession, to: iconCenter(of: folderItemLayer, in: interface), in: interface, clock: clock)
        try #require(dragSession.hoverTarget?.itemLayer === folderItemLayer)
        try await wait { dragSession.context == .folder && !interface.isAnimatingFolder }
        try #require(dragSession.context == .folder)
        return (dragSession, pointer)
    }

    // MARK: - Leaving

    @Test("a drag leaves the folder once its icon leaves the iOS panel's square, though 15's panel would still be under it")
    func closesFolderWhenDragLeavesIOSPanel() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let panel = try await Self.openFolder(Self.folder, in: interface)
        let panelRect = Self.panelRect(of: panel, in: interface)
        let dragSession = try Self.pickUp(try #require(panel.pages.currentPageGrid?.itemLayers.first), in: interface, clock: clock)
        try #require(dragSession.context == .folder)

        // Beside the square, level with its middle: well inside where 15's full-width panel lies.
        let besidePanel = CGPoint(x: panelRect.minX - 1.5 * Self.metrics.cellSize.width, y: panelRect.midY)
        let pointer = Self.carry(dragSession, to: besidePanel, in: interface, clock: clock)

        #expect(!interface.isFolderOpen)
        #expect(dragSession.context == .main)
        try await Self.drop(at: pointer, in: interface, clock: clock)
        let edit = try #require(editLog.edits.last)
        guard case .moveOutOfFolder(let itemIdentifier, _, let pageIdentifier) = edit else {
            Issue.record("The drop wrote \(edit)")
            return
        }
        #expect(itemIdentifier == Self.identifier(502))
        #expect(pageIdentifier == Self.identifier(1))
    }

    @Test("an icon carried in by a folder springing open is outside the small panel; it leaves only by moving away from it")
    func waitsForCarriedIconToReachIOSPanel() async throws {
        let (interface, _) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let (dragSession, pointer) = try await Self.springLoadFolder(in: interface, clock: clock)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let panelRect = Self.panelRect(of: panel, in: interface)
        let iconCenter = dragSession.itemLayer.position
        try #require(!panelRect.contains(iconCenter))

        // A few points toward the panel, still outside it: the folder stays open, the icon still its.
        let distanceToPanel = hypot(panelRect.midX - iconCenter.x, panelRect.midY - iconCenter.y)
        let towardPanel = CGPoint(
            x: pointer.x + (panelRect.midX - iconCenter.x) / distanceToPanel * 5,
            y: pointer.y + (panelRect.midY - iconCenter.y) / distanceToPanel * 5
        )
        _ = interface.handleMouseDragged(to: towardPanel, timestamp: clock.next())
        let iconRect = dragSession.itemLayer.convert(dragSession.itemLayer.iconFrame, to: interface.containerLayer)
        try #require(!iconRect.intersects(panelRect))
        #expect(interface.isFolderOpen)
        #expect(dragSession.context == .folder)

        // Well away from it: the drag leaves the folder.
        let awayFromPanel = CGPoint(
            x: pointer.x - (panelRect.midX - iconCenter.x) * 0.5,
            y: pointer.y - (panelRect.midY - iconCenter.y) * 0.5
        )
        _ = interface.handleMouseDragged(to: awayFromPanel, timestamp: clock.next())
        #expect(!interface.isFolderOpen)
        #expect(dragSession.context == .main)
    }

    // MARK: - Dropping in the panel

    @Test("an icon carried into a folder held open goes to the end of the display page shown, stored where that is")
    func carriesDraggedItemToEndOfCurrentDisplayPage() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let (dragSession, pointer) = try await Self.springLoadFolder(in: interface, clock: clock)

        // The first display page is full: the icon takes its last cell, after 509, pushing 510 on.
        #expect(dragSession.pageIndex == 0)
        #expect(dragSession.currentIndex == SpringboardFolderDisplayPages.itemsPerDisplayPage - 1)
        #expect(dragSession.arrangement.map(\.identifier) == (502 ... 509).map(Self.identifier) + [Self.identifier(100), Self.identifier(510)])
        try await Self.drop(at: pointer, in: interface, clock: clock)
        // The ninth place overall is the second stored page's fourth.
        #expect(editLog.edits.last == .move(Self.identifier(100), toIndex: 3, onPage: Self.secondStoredPage))
    }

    @Test("a drop on an earlier display page is stored at the place shown, across the stored pages")
    func writesDropEditAtMappedStoredPosition() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let panel = try await Self.openFolder(Self.folder, in: interface)
        panel.pages.turn(toPageAt: 1)
        let dragSession = try Self.pickUp(try #require(panel.pages.currentPageGrid?.itemLayers[1]), in: interface, clock: clock)
        try #require(dragSession.item.identifier == Self.identifier(512))

        interface.turnPageWhileDragging(direction: -1, isFirstTurn: true)
        try #require(dragSession.pageIndex == 0)
        let pointer = Self.carry(dragSession, to: try Self.cellCenter(6, of: panel.pages, in: interface), in: interface, clock: clock)
        try #require(dragSession.currentIndex == 6)

        try await Self.drop(at: pointer, in: interface, clock: clock)
        // Shown after 507, the second stored page's first.
        #expect(editLog.edits.last == .move(Self.identifier(512), toIndex: 1, onPage: Self.secondStoredPage))
    }

    @Test("a drop on a later display page is stored where it showed, though the page still shows the dragged icon's place")
    func writesForwardDropEditAtMappedStoredPosition() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let panel = try await Self.openFolder(Self.folder, in: interface)
        let dragSession = try Self.pickUp(try #require(panel.pages.currentPageGrid?.itemLayers[1]), in: interface, clock: clock)
        try #require(dragSession.item.identifier == Self.identifier(503))

        interface.turnPageWhileDragging(direction: 1, isFirstTurn: true)
        try #require(dragSession.pageIndex == 1)
        let pointer = Self.carry(dragSession, to: try Self.cellCenter(2, of: panel.pages, in: interface), in: interface, clock: clock)
        try #require(dragSession.arrangement.map(\.identifier) == [511, 512, 503, 513].map(Self.identifier))

        try await Self.drop(at: pointer, in: interface, clock: clock)
        // Shown between 512 and 513: the second stored page's seventh place once 503 has left the first.
        #expect(editLog.edits.last == .move(Self.identifier(503), toIndex: 6, onPage: Self.secondStoredPage))
    }

    @Test("past the last display page a held icon gets a new one only when the other applications fill every page shown")
    func addsEmptyDisplayPageOnlyPastFullLastPage() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()

        // Twelve: eleven others leave the last display page with room, so no page is added.
        let panel = try await Self.openFolder(Self.folder, in: interface)
        let dragSession = try Self.pickUp(try #require(panel.pages.currentPageGrid?.itemLayers.first), in: interface, clock: clock)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: true)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: false)
        #expect(panel.pages.pageGrids.count == 2)
        #expect(dragSession.pageIndex == 1)
        _ = interface.handleKeyDown(keyCode: SpringboardKeyCode.escape, characters: "\u{1B}", modifierFlags: [])
        try await Self.wait { interface.dragSession == nil && interface.folderPanel == nil && !interface.isAnimatingFolder }

        // An application from the main page held over a folder of nine: they fill its one page, so an
        // empty second one comes, and a drop there is stored after them.
        let (nineDragSession, _) = try await Self.springLoadFolder(Self.nineFolder, in: interface, clock: clock)
        let ninePanel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: true)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: false)
        #expect(ninePanel.pages.pageGrids.count == 2)
        #expect(nineDragSession.pageIndex == 1)
        #expect(nineDragSession.currentIndex == 0)
        // macOS 15's stored-page flag means nothing over display pages and stays off.
        #expect(!nineDragSession.isOnNewLastPage)
        try await Self.drop(at: nineDragSession.lastLocation, in: interface, clock: clock)
        #expect(editLog.edits.last == .move(Self.identifier(100), toIndex: 9, onPage: Self.identifier(601)))
    }

    // MARK: - Opening

    @Test("a folder held open under a dragged icon opens the iOS way")
    func springLoadsFolderWithIOSAnimation() async throws {
        let (interface, _) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let applicationLayer = try #require(interface.mainPages.currentPageGrid?.itemLayers.first)
        let dragSession = try Self.pickUp(applicationLayer, in: interface, clock: clock)
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        Self.carry(dragSession, to: Self.iconCenter(of: folderItemLayer, in: interface), in: interface, clock: clock)

        try await Self.wait { interface.folderPanel != nil }

        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        #expect(panel.folder.identifier == Self.folder.identifier)
        #expect(panel.springboardTintLayer.superlayer === interface.springboardLayer)
        #expect(interface.springboardLayer.transform.m11 == 1)
        #expect(interface.springboardLayer.opacity == 1)
    }

    @Test("a folder a quick drop makes opens by itself the iOS way")
    func opensNewFolderWithIOSAnimation() async throws {
        let (interface, editLog) = Self.makeInterface()
        defer { interface.tearDown() }
        let clock = Clock()
        let itemLayers = try #require(interface.mainPages.currentPageGrid?.itemLayers)
        let dragSession = try Self.pickUp(itemLayers[0], in: interface, clock: clock)
        let targetLayer = itemLayers[2]
        let pointer = Self.carry(dragSession, to: Self.iconCenter(of: targetLayer, in: interface), in: interface, clock: clock)
        try #require(dragSession.hoverTarget?.itemLayer === targetLayer)

        _ = interface.handleMouseUp(at: pointer, timestamp: clock.next())
        try await Self.wait { interface.folderPanel != nil }

        guard case .makeFolder(let merged, let target, _, _) = try #require(editLog.edits.last) else {
            Issue.record("The drop wrote \(String(describing: editLog.edits.last))")
            return
        }
        #expect(merged == Self.identifier(100) && target == Self.identifier(101))
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        #expect(panel.isNew)
        #expect(panel.springboardTintLayer.superlayer === interface.springboardLayer)
        #expect(interface.springboardLayer.opacity == 1)
    }

    // MARK: - Pressing outside

    @Test("a press on a main-page icon outside the panel closes a folder still opening: the iOS style shows the pages behind")
    func closesFolderOnClickOverBlurredMainPageIcon() throws {
        let (interface, _) = Self.makeInterface()
        defer { interface.tearDown() }
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(Self.folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        try #require(interface.isAnimatingFolder && interface.isFolderOpen)
        let applicationLayer = try #require(interface.mainPages.currentPageGrid?.itemLayers.first)
        let pointOnIcon = Self.iconCenter(of: applicationLayer, in: interface)
        try #require(!panel.isInsidePanel(pointOnIcon) && !panel.isOnTitle(pointOnIcon))

        _ = interface.handleMouseDown(at: pointOnIcon, timestamp: 0)
        #expect(interface.isFolderOpen)
        _ = interface.handleMouseUp(at: pointOnIcon, timestamp: 1)

        #expect(!interface.isFolderOpen)
    }

    // MARK: - The iOS folders option on its own

    @Test("with the iOS folders option alone the drag rules are the iOS panel's: the approach, the display pages, the drop")
    func dragRulesFollowIOSFoldersAlone() async throws {
        let (interface, editLog) = Self.makeInterface(style: [.iOSFolders])
        defer { interface.tearDown() }
        let clock = Clock()

        // Carried in by the folder springing open, away from the small panel: it has to reach it first.
        let (carriedDragSession, _) = try await Self.springLoadFolder(in: interface, clock: clock)
        let carriedPanel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        let iconRect = carriedDragSession.itemLayer.convert(carriedDragSession.itemLayer.iconFrame, to: interface.containerLayer)
        try #require(!iconRect.intersects(Self.panelRect(of: carriedPanel, in: interface)))
        #expect(carriedDragSession.folderPanelApproachDistance != nil)
        _ = interface.handleKeyDown(keyCode: SpringboardKeyCode.escape, characters: "\u{1B}", modifierFlags: [])
        try await Self.wait { interface.dragSession == nil && interface.folderPanel == nil && !interface.isAnimatingFolder }

        // Twelve: eleven others leave the last display page with room, so no page is added.
        let panel = try await Self.openFolder(Self.folder, in: interface)
        let dragSession = try Self.pickUp(try #require(panel.pages.currentPageGrid?.itemLayers.first), in: interface, clock: clock)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: true)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: false)
        #expect(panel.pages.pageGrids.count == 2)
        #expect(dragSession.pageIndex == 1)
        _ = interface.handleKeyDown(keyCode: SpringboardKeyCode.escape, characters: "\u{1B}", modifierFlags: [])
        try await Self.wait { interface.dragSession == nil && interface.folderPanel == nil && !interface.isAnimatingFolder }

        // Nine: a new display page past the full one, its drop stored after them, never as a new stored page.
        let (nineDragSession, _) = try await Self.springLoadFolder(Self.nineFolder, in: interface, clock: clock)
        let ninePanel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: true)
        interface.turnPageWhileDragging(direction: 1, isFirstTurn: false)
        #expect(ninePanel.pages.pageGrids.count == 2)
        #expect(!nineDragSession.isOnNewLastPage)
        try await Self.drop(at: nineDragSession.lastLocation, in: interface, clock: clock)
        #expect(editLog.edits.last == .move(Self.identifier(100), toIndex: 9, onPage: Self.identifier(601)))
    }

    @Test("with the iOS folders option alone, a press on a main-page icon outside the panel closes a folder still opening")
    func pressOnMainPageIconClosesOpeningIOSFolderWithIOSFoldersAlone() throws {
        let (interface, _) = Self.makeInterface(style: [.iOSFolders])
        defer { interface.tearDown() }
        let folderItemLayer = try #require(interface.folderItemLayer(of: Self.folder))
        folderItemLayer.layoutIfNeeded()
        interface.openFolder(Self.folder, from: folderItemLayer)
        let panel = try #require(interface.folderPanel as? SpringboardIOSFolderPanel)
        try #require(interface.isAnimatingFolder && interface.isFolderOpen)
        let applicationLayer = try #require(interface.mainPages.currentPageGrid?.itemLayers.first)
        let pointOnIcon = Self.iconCenter(of: applicationLayer, in: interface)
        try #require(!panel.isInsidePanel(pointOnIcon) && !panel.isOnTitle(pointOnIcon))

        _ = interface.handleMouseDown(at: pointOnIcon, timestamp: 0)
        _ = interface.handleMouseUp(at: pointOnIcon, timestamp: 1)

        #expect(!interface.isFolderOpen)
    }
}
