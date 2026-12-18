import CoreGraphics
@testable import LaunchpadAwakenerSpringboardCore
import Testing

/// The iOS style's open folder: a 3 × 3 panel of the main grid's cells, sized with the iPhone's formula
/// (`-[SBHIconManager configureFloatyFolderConfiguration:]`, iOS 27.2 `0x1C4CA1544`), centred in the
/// springboard, its corners rounded in the iPad's proportion.
@Suite("iOS folder geometry")
struct SpringboardIOSFolderMetricsTests {
    /// The main example of the macOS 15.5 specification: cells 167 × 151, icons 104, a 1470 × 867
    /// springboard.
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

    /// A notched screen with the Dock on the left and a denser grid.
    private static let notchedMetrics = SpringboardMetrics(
        SpringboardMetrics.Input(
            screenSize: CGSize(width: 1512, height: 982),
            dockOrientation: .left,
            dockThickness: 79,
            notchHeight: 32,
            rowCount: 6,
            columnCount: 8,
            zoomStyle: 0,
            labelLineHeight: 16
        )
    )

    @Test("the panel is three cells of the main grid wide plus one column gap, three high plus 52")
    func sizesPanelFromMainGridCells() {
        let metrics = Self.mainMetrics
        #expect(metrics.cellSize == CGSize(width: 167, height: 151))
        #expect(metrics.iconSide == 104)
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: metrics)
        #expect(folderMetrics.panelFrame.size == CGSize(width: 3 * 167 + (167 - 104), height: 3 * 151 + 16 + 36))
        #expect(folderMetrics.panelFrame.size == CGSize(width: 564, height: 505))

        let notchedMetrics = Self.notchedMetrics
        let notchedFolderMetrics = SpringboardIOSFolderMetrics(metrics: notchedMetrics)
        let cellSize = notchedMetrics.cellSize
        #expect(notchedFolderMetrics.panelFrame.width == 3 * cellSize.width + (cellSize.width - notchedMetrics.iconSide))
        #expect(notchedFolderMetrics.panelFrame.height == 3 * cellSize.height + 52)
    }

    @Test("pages are 3 × 3 cells, sit on the page-dot band, inset half a column gap and one panel apart")
    func laysPagesOutInsidePanel() {
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: Self.mainMetrics)
        #expect(folderMetrics.pageFrame(at: 0) == CGRect(x: 31, y: 36, width: 501, height: 453))
        #expect(folderMetrics.pageFrame(at: 1) == CGRect(x: 31 + 564, y: 36, width: 501, height: 453))
        #expect(folderMetrics.scrollValue(forPageAt: 2) == CGFloat(2 * 564))
        // The labels band is left above the top row.
        #expect(folderMetrics.panelFrame.height - folderMetrics.pageFrame(at: 0).maxY == SpringboardIOSFolderMetrics.labelsBand)
    }

    @Test("the panel is centred over the main grid's pages across, and in the springboard below a notch")
    func centersPanelInSpringboard() {
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: Self.mainMetrics)
        // 148 + (1174 − 564) / 2 = 453, (867 − 505) / 2 = 181, in the springboard layer.
        #expect(folderMetrics.panelFrame == CGRect(x: 453, y: 181, width: 564, height: 505))

        // A Dock on the left widens the left margin; the panel stays over the pages, not the whole screen.
        let notchedMetrics = Self.notchedMetrics
        #expect(notchedMetrics.leftMargin != notchedMetrics.rightMargin)
        let panelFrame = SpringboardIOSFolderMetrics(metrics: notchedMetrics).panelFrame
        let springboardSize = notchedMetrics.springboardFrame.size
        let leftGap = panelFrame.minX - notchedMetrics.leftMargin
        let rightGap = springboardSize.width - notchedMetrics.rightMargin - panelFrame.maxX
        let bottomGap = panelFrame.minY
        let topGap = springboardSize.height - notchedMetrics.input.notchHeight - panelFrame.maxY
        #expect(abs(leftGap - rightGap) <= 1)
        #expect(abs(bottomGap - topGap) <= 1)
        #expect(panelFrame.minX == panelFrame.minX.rounded(.down) && panelFrame.minY == panelFrame.minY.rounded(.down))
    }

    @Test("the corner radius is the panel's width times 55/487, the iPad's proportion")
    func scalesCornerRadiusWithPanelWidth() {
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: Self.mainMetrics)
        #expect(abs(folderMetrics.panelCornerRadius - 564 * 55 / 487) < 0.0001)

        let notchedFolderMetrics = SpringboardIOSFolderMetrics(metrics: Self.notchedMetrics)
        #expect(notchedFolderMetrics.panelFrame.width != folderMetrics.panelFrame.width)
        #expect(abs(notchedFolderMetrics.panelCornerRadius / notchedFolderMetrics.panelFrame.width - 55.0 / 487) < 0.0001)
        // An iPad's 487-point folder has 55-point corners.
        #expect(abs(487 * SpringboardIOSFolderMetrics.cornerRadiusPerWidth - 55) < 0.0001)
    }

    @Test("the title is one 34-point Bold line, inset 15 from the panel's sides, 8 points above it")
    func placesTitleLeftAlignedAbovePanel() {
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: Self.mainMetrics)
        let titleLineHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.iOSFolderTitleFont)
        #expect(titleLineHeight >= 34)
        #expect(folderMetrics.titleFrame == CGRect(x: 453 + 15, y: 181 + 505 + 8, width: 564 - 30, height: titleLineHeight))
        #expect(SpringboardIOSFolderMetrics.titleFontSize == 34)
        #expect(SpringboardIOSFolderMetrics.titleMinimumFontSize == 20)
    }

    @Test("the page dots are 15's strip, as wide as the panel and centred in its bottom 36 points")
    func placesPageDotsInBottomBand() {
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: Self.mainMetrics)
        // (36 − 15) / 2, truncated as 15 truncated its strip's position.
        #expect(folderMetrics.pageControlFrame == CGRect(x: 453, y: 181 + 10, width: 564, height: SpringboardMetrics.pagerControlHeight))
        #expect(folderMetrics.pageControlFrame.maxY <= folderMetrics.panelFrame.minY + SpringboardIOSFolderMetrics.pageControlBand)
    }

    @Test(
        "the closed folder's mini grid scales the 76-point icon's 11-point cells and 3-point gaps",
        arguments: [(76.0, 11.0, 3.0), (152.0, 22.0, 6.0), (38.0, 5.5, 1.5)]
    )
    func scalesThumbnailCellsFromIconSide(iconSide: Double, expectedSide: Double, expectedSpacing: Double) {
        let cell = SpringboardIOSFolderMetrics.thumbnailCell(forIconSide: CGFloat(iconSide))
        #expect(abs(cell.side - CGFloat(expectedSide)) < 0.0001)
        #expect(abs(cell.spacing - CGFloat(expectedSpacing)) < 0.0001)
    }

    @Test("a 104-point icon's mini grid is 104 × 11/76 with 104 × 3/76 between cells")
    func scalesThumbnailCellsForMacIcon() {
        let cell = SpringboardIOSFolderMetrics.thumbnailCell(forIconSide: 104)
        #expect(abs(cell.side - 104 * 11 / 76) < 0.0001)
        #expect(abs(cell.spacing - 104 * 3 / 76) < 0.0001)
    }
}
