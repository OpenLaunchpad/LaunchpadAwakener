import CoreGraphics
import LaunchpadAwakenerSpringboardCore
import Testing

/// Expected values are the worked example of the macOS 15.5 folder specification
/// (`/Volumes/RE/Dock/15.5/Notes/LaunchpadFoldersAndDragging.md`, section 2.4): the main example's
/// screen with a folder of nine applications.
@Suite("Open folder geometry")
struct SpringboardFolderMetricsTests {
    private static let mainMetrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1470, height: 956),
            dockOrientation: .bottom,
            dockThickness: 59,
            notchHeight: 0,
            rowCount: 5,
            columnCount: 7,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    @Test("nine applications take two rows of seven")
    func rows() {
        #expect(SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 9, isDragging: false).rowCount == 2)
        #expect(SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 80, isDragging: false).rowCount == 5)
    }

    @Test("a full last row gets an empty row while dragging")
    func extraRowWhileDragging() {
        #expect(SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 14, isDragging: true).rowCount == 3)
        #expect(SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 14, isDragging: false).rowCount == 2)
    }

    @Test("the folder is centred in the springboard and grows 30 points downwards")
    func folderFrame() {
        let folderMetrics = SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 9, isDragging: false)
        #expect(folderMetrics.folderFrame == CGRect(x: 0, y: 287, width: 1470, height: 441))
    }

    @Test("pages, panel and dots match the worked example")
    func panelAndPages() {
        let folderMetrics = SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 9, isDragging: false)
        #expect(folderMetrics.pageFrame(at: 0) == CGRect(x: 148, y: 0, width: 1174, height: 302))
        #expect(folderMetrics.scrollFrame == CGRect(x: 0, y: 34, width: 1470, height: 411))
        #expect(folderMetrics.panelFrame == CGRect(x: 128, y: 0, width: 1214, height: 376))
        #expect(folderMetrics.pagerControlFrame == CGRect(x: 0, y: 14, width: 1470, height: 15))
    }

    @Test("the title sits in the band above the panel")
    func title() {
        let folderMetrics = SpringboardFolderMetrics(metrics: Self.mainMetrics, applicationCount: 9, isDragging: false)
        let titleFrame = folderMetrics.titleFrame(forTitleSize: CGSize(width: 100, height: 41))
        #expect(titleFrame == CGRect(x: 685, y: 388, width: 100, height: 41))
    }

    @Test(
        "the folder icon's square is inset by size",
        arguments: [(48.0, 5.0), (64.0, 7.0), (104.0, 10.0), (128.0, 12.0)]
    )
    func backdropInset(iconSide: Double, expectedInset: Double) {
        #expect(SpringboardFolderMetrics.folderBackdropInset(forIconSide: CGFloat(iconSide)) == CGFloat(expectedInset))
    }

    @Test("a 104-point folder icon has an 84-point square and an 8-point thumbnail inset")
    func folderIcon() {
        let backdropSide = 104 - 2 * SpringboardFolderMetrics.folderBackdropInset(forIconSide: 104)
        #expect(backdropSide == 84)
        #expect(SpringboardFolderMetrics.thumbnailGridInset(forBackdropSide: backdropSide) == 8)
    }

    @Test("the thumbnails are the grid's whole-point thirds less the spacing, half the spacing left and up, top row first")
    func thumbnailFramesOnSquare() {
        // A 76-point square at (10, 20): the grid 7 in, 62 wide, cut into 20-point thirds.
        let thumbnailFrames = SpringboardFolderMetrics.thumbnailFrames(inBackdrop: CGRect(x: 10, y: 20, width: 76, height: 76))

        #expect(thumbnailFrames.count == 9)
        #expect(thumbnailFrames[0] == CGRect(x: 19, y: 71, width: 16, height: 16))
        #expect(thumbnailFrames[1] == CGRect(x: 39, y: 71, width: 16, height: 16))
        #expect(thumbnailFrames[3] == CGRect(x: 19, y: 51, width: 16, height: 16))
        #expect(thumbnailFrames[8] == CGRect(x: 59, y: 31, width: 16, height: 16))
    }

    // MARK: - Room for the Dock

    /// The test MacBook's display, 1920 × 1080 points, 7 × 5, the Dock reported at its default 79 points.
    private static func mainMetrics(dockOrientation: DockOrientation, reservesDockRoom: Bool) -> SpringboardMetrics {
        SpringboardMetrics(
            SpringboardMetrics.Input(
                screenSize: CGSize(width: 1920, height: 1080),
                dockGeometry: SpringboardDockGeometry(orientation: dockOrientation, thickness: 79, notchHeight: 0),
                reservesDockRoom: reservesDockRoom,
                rowCount: 5,
                columnCount: 7,
                zoomStyle: 0,
                labelLineHeight: 17
            )
        )
    }

    /// Stretched 30 points down, a panel's page is exactly its rows of main-grid cells; left where it was
    /// centred, it is 30 points shorter.
    private static func isStretched(_ folderMetrics: SpringboardFolderMetrics, in metrics: SpringboardMetrics) -> Bool {
        folderMetrics.pageSize.height == CGFloat(folderMetrics.rowCount) * metrics.cellSize.height
    }

    @Test("leaving the Dock no room, a full folder stops 30 points above the screen's bottom edge instead of stretching to it")
    func standaloneFullFolderStopsAboveTheBottomEdge() {
        let metrics = Self.mainMetrics(dockOrientation: .bottom, reservesDockRoom: false)
        let folderMetrics = SpringboardFolderMetrics(metrics: metrics, applicationCount: 35, isDragging: false)
        let expectedBottom: CGFloat = 31
        let expectedPageHeight: CGFloat = 900
        #expect(folderMetrics.rowCount == 5)
        #expect(folderMetrics.folderFrame.minY == expectedBottom)
        #expect(folderMetrics.folderFrame.minY >= SpringboardMetrics.edgeGap)
        #expect(folderMetrics.pageSize.height == expectedPageHeight)
        #expect(!Self.isStretched(folderMetrics, in: metrics))
    }

    @Test("leaving the Dock no room, a folder of four rows still stretches 30 points down, as macOS 15 did")
    func standaloneShorterFolderStillStretches() {
        let metrics = Self.mainMetrics(dockOrientation: .bottom, reservesDockRoom: false)
        let folderMetrics = SpringboardFolderMetrics(metrics: metrics, applicationCount: 28, isDragging: false)
        let expectedBottom: CGFloat = 94
        let expectedPageHeight: CGFloat = 744
        #expect(folderMetrics.rowCount == 4)
        #expect(folderMetrics.folderFrame.minY == expectedBottom)
        #expect(folderMetrics.pageSize.height == expectedPageHeight)
        #expect(Self.isStretched(folderMetrics, in: metrics))
    }

    @Test("leaving a bottom Dock its room, a full folder stretches down to the Dock, as macOS 15 did")
    func injectedFullFolderStretchesAsMacOS15Did() {
        let metrics = Self.mainMetrics(dockOrientation: .bottom, reservesDockRoom: true)
        let folderMetrics = SpringboardFolderMetrics(metrics: metrics, applicationCount: 35, isDragging: false)
        let dockTop: CGFloat = 79
        #expect(folderMetrics.folderFrame.minY == dockTop)
        #expect(Self.isStretched(folderMetrics, in: metrics))
    }

    @Test("leaving a side Dock its room, a full folder still stretches to the screen's bottom edge, as macOS 15 did")
    func injectedSideDockFolderStillReachesTheBottom() {
        let metrics = Self.mainMetrics(dockOrientation: .left, reservesDockRoom: true)
        let folderMetrics = SpringboardFolderMetrics(metrics: metrics, applicationCount: 35, isDragging: false)
        let expectedBottom: CGFloat = 2
        #expect(folderMetrics.folderFrame.minY == expectedBottom)
        #expect(Self.isStretched(folderMetrics, in: metrics))
    }
}
