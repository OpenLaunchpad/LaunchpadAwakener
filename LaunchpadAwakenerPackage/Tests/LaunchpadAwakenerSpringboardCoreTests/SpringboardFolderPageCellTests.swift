import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import QuartzCore
import Testing

/// The cells the interface reckons with — where a drop lands, where icons close up after a deletion,
/// where they make room for a dragged one — are the cells the page grid lays its items out in. A grid
/// sizes its cells from its own bounds; an open folder's page is shorter than a main page when its panel
/// does not stretch, so its rows are too.
@Suite("Cells of an open folder's page")
@MainActor
struct SpringboardFolderPageCellTests {
    /// The test MacBook's display with no room left for the Dock: the standalone app's springboard.
    private static let metrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1920, height: 1080),
            dockGeometry: SpringboardDockGeometry(orientation: .bottom, thickness: 79, notchHeight: 0),
            reservesDockRoom: false,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 17
        )
    )

    private static func application(_ rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Application \(rowIdentifier)",
            bundleIdentifier: "com.example.\(rowIdentifier)",
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    /// Thirty-five applications: five full rows, so the panel would stretch onto the screen's edge and
    /// stays where it was centred instead.
    private static let folder = LaunchpadFolder(
        identifier: LaunchpadItemIdentifier(rowIdentifier: 50),
        title: "Other",
        pages: [
            LaunchpadFolderPage(
                identifier: LaunchpadItemIdentifier(rowIdentifier: 51),
                applications: (0..<35).map { application(100 + Int64($0)) }
            ),
        ]
    )

    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [
            .application(application(10)),
            .folder(folder),
        ]),
    ])

    /// A springboard with the full folder open, and the page grid of its panel.
    private static func openFolder() throws -> (interface: SpringboardInterface, mainGrid: SpringboardPageGrid, folderGrid: SpringboardPageGrid) {
        let rootLayer = CALayer()
        rootLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        let interface = SpringboardInterface(layout: layout, metrics: metrics, scale: 2, rootLayer: rootLayer, applyEdit: { _ in })
        let mainGrid = try #require(interface.mainPages.currentPageGrid)
        let folderItemLayer = try #require(interface.folderItemLayer(of: folder))
        interface.openFolder(folder, from: folderItemLayer)
        let folderPanel = try #require(interface.folderPanel as? SpringboardFolderPanel)
        let folderGrid = try #require(folderPanel.pages.currentPageGrid)
        return (interface, mainGrid, folderGrid)
    }

    @Test("every cell the interface reckons with on the shorter folder page is where the grid laid the icon out")
    func folderPageCellsMatchTheGridLayout() throws {
        let (interface, _, folderGrid) = try Self.openFolder()
        defer { interface.tearDown() }
        try #require(folderGrid.itemLayers.count == 35)
        let expectedRowHeight: CGFloat = 180
        #expect(folderGrid.cellSize.height == expectedRowHeight)
        for (itemIndex, itemLayer) in folderGrid.itemLayers.enumerated() {
            #expect(folderGrid.cellFrame(at: itemIndex) == itemLayer.frame, "item \(itemIndex)")
        }
    }

    @Test("a point just inside the top of the folder's last row lands in the last row")
    func dropNearTheTopOfTheLastRowLandsInIt() throws {
        let (interface, _, folderGrid) = try Self.openFolder()
        defer { interface.tearDown() }
        let firstOfLastRow = folderGrid.itemLayers[28]
        let pointInGrid = CGPoint(x: firstOfLastRow.frame.midX, y: firstOfLastRow.frame.maxY - 5)
        let index = SpringboardDragging.itemIndex(
            at: folderGrid.pointFromTopLeft(pointInGrid),
            cellSize: folderGrid.cellSize,
            columnCount: folderGrid.columnCount,
            itemCount: folderGrid.itemLayers.count,
            currentIndex: nil,
            usesHysteresis: false
        )
        #expect(index == 28)
    }

    @Test("a main page's cells stay the main grid's")
    func mainPageCellsStayTheMetricsCells() throws {
        let (interface, mainGrid, _) = try Self.openFolder()
        defer { interface.tearDown() }
        #expect(mainGrid.cellSize == Self.metrics.cellSize)
        for (itemIndex, itemLayer) in mainGrid.itemLayers.enumerated() {
            #expect(mainGrid.cellFrame(at: itemIndex) == itemLayer.frame, "item \(itemIndex)")
        }
    }
}
