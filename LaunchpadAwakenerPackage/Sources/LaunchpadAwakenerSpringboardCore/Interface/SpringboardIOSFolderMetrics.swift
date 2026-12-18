import CoreGraphics
import Foundation

/// The geometry of an open folder in the iOS style: a 3 × 3 panel the way an iPhone sizes its folders
/// (`-[SBHIconManager configureFloatyFolderConfiguration:]`, iOS 27.2 `0x1C4CA1544`), built from the main
/// grid's cells so the icons inside are as large as those on the pages.
///
/// With the main grid's cell `w` × `h` and icon side `i`, the column gap is `s = w − i`; the panel is
/// `3w + s` wide and `3h + 16 + 36` high (16 for the labels, 36 for the page dots), its corners the iPad's
/// 55 points per 487 of width. ``panelFrame``, ``titleFrame`` and ``pageControlFrame`` are in the
/// springboard layer, origin at the bottom left, y up, like ``SpringboardMetrics/searchFieldFrame``;
/// ``pageFrame(at:)`` is inside the panel, whose pages scroll one panel width apart.
package struct SpringboardIOSFolderMetrics: Sendable, Equatable {
    package static let columnCount = 3
    package static let rowCount = 3
    package static let itemsPerPage = columnCount * rowCount
    package static let titleFontSize: CGFloat = 34
    /// The title shrinks down to this size before it is truncated.
    package static let titleMinimumFontSize: CGFloat = 20
    /// Between each side of the panel and the title.
    package static let titleLeadingInset: CGFloat = 15
    /// Between the title's bottom and the panel's top.
    package static let titleGapAbovePanel: CGFloat = 8
    /// Room iOS adds for icon labels; here the cells already hold their labels, so it is left above the
    /// top row.
    package static let labelsBand: CGFloat = 16
    /// The band at the bottom of the panel the page dots sit in.
    package static let pageControlBand: CGFloat = 36
    /// An iPad's 487-point folder has 55-point corners.
    package static let cornerRadiusPerWidth: CGFloat = 55 / 487

    /// The glass panel, in the springboard layer.
    package let panelFrame: CGRect
    package let panelCornerRadius: CGFloat
    /// One line of the title at its full size, left-aligned over the panel, in the springboard layer.
    package let titleFrame: CGRect
    /// 15's page-dot strip, as wide as the panel and centred in its bottom band, in the springboard layer.
    package let pageControlFrame: CGRect
    /// A page of 3 × 3 of the main grid's cells.
    package let pageSize: CGSize
    /// Half the column gap, truncated: between the panel's left side and the first column.
    private let pageLeftInset: CGFloat

    package init(metrics: SpringboardMetrics) {
        let cellSize = metrics.cellSize
        let columnGap = cellSize.width - metrics.iconSide
        pageSize = CGSize(width: CGFloat(Self.columnCount) * cellSize.width, height: CGFloat(Self.rowCount) * cellSize.height)
        let panelSize = CGSize(
            width: pageSize.width + columnGap,
            height: pageSize.height + Self.labelsBand + Self.pageControlBand
        )
        pageLeftInset = CGFloat(Int(columnGap / 2))

        // Across, centred over the main grid's pages, which leave room for a Dock at the side; up and down,
        // centred in the springboard below a notch, as 15 centred its folder.
        let springboardSize = metrics.springboardFrame.size
        let pagesMidX = metrics.leftMargin + metrics.pageSize.width / 2
        panelFrame = CGRect(
            x: CGFloat(Int(pagesMidX - panelSize.width / 2)),
            y: CGFloat(Int((springboardSize.height - metrics.input.notchHeight - panelSize.height) / 2)),
            width: panelSize.width,
            height: panelSize.height
        )
        panelCornerRadius = panelSize.width * Self.cornerRadiusPerWidth

        let titleLineHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.iOSFolderTitleFont)
        titleFrame = CGRect(
            x: panelFrame.minX + Self.titleLeadingInset,
            y: panelFrame.maxY + Self.titleGapAbovePanel,
            width: panelFrame.width - 2 * Self.titleLeadingInset,
            height: titleLineHeight
        )
        pageControlFrame = CGRect(
            x: panelFrame.minX,
            y: panelFrame.minY + CGFloat(Int((Self.pageControlBand - SpringboardMetrics.pagerControlHeight) / 2)),
            width: panelFrame.width,
            height: SpringboardMetrics.pagerControlHeight
        )
    }

    /// Page `pageIndex` inside the panel: on top of the page-dot band, half a column gap in from the left,
    /// pages one panel width apart so the panel's edges clip the neighbours.
    package func pageFrame(at pageIndex: Int) -> CGRect {
        CGRect(
            x: pageLeftInset + CGFloat(pageIndex) * panelFrame.width,
            y: Self.pageControlBand,
            width: pageSize.width,
            height: pageSize.height
        )
    }

    /// The scroll position that shows page `pageIndex`.
    package func scrollValue(forPageAt pageIndex: Int) -> CGFloat {
        panelFrame.width * CGFloat(pageIndex)
    }

    /// The closed folder icon's mini grid for an icon side `iconSide`: the 76-point iPhone icon's 11-point
    /// cells and 3-point gaps (iOS 27.2 `0x1C4CA16A8`), scaled to the icon.
    package static func thumbnailCell(forIconSide iconSide: CGFloat) -> (side: CGFloat, spacing: CGFloat) {
        (side: iconSide * 11 / 76, spacing: iconSide * 3 / 76)
    }

    /// The closed folder icon's nine mini cells on its plate `plateFrame`, in the plate's coordinates, y
    /// up: ``thumbnailCell(forIconSide:)`` for the plate's width, three by three, centred on the plate, in
    /// reading order — top row first, left to right. An opening folder's first page grows out of them.
    package static func thumbnailFrames(inPlate plateFrame: CGRect) -> [CGRect] {
        let cell = thumbnailCell(forIconSide: plateFrame.width)
        let gridSide = CGFloat(columnCount) * cell.side + CGFloat(columnCount - 1) * cell.spacing
        let gridOrigin = CGPoint(x: plateFrame.midX - gridSide / 2, y: plateFrame.midY - gridSide / 2)
        return (0 ..< itemsPerPage).map { slot in
            let row = CGFloat(slot / columnCount)
            let column = CGFloat(slot % columnCount)
            return CGRect(
                x: gridOrigin.x + column * (cell.side + cell.spacing),
                y: gridOrigin.y + gridSide - (row + 1) * cell.side - row * cell.spacing,
                width: cell.side,
                height: cell.side
            )
        }
    }
}
