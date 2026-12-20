import CoreGraphics
import CoreText
import Foundation
import QuartzCore

/// An open folder; macOS 15's `ECSBGroupLayer`.
///
/// A rounded panel of white 97 % at half opacity, corner radius 36, holding the folder's pages on the
/// Dock's `ECGridLayer`, its own page dots, and the title above it in Light 28
/// (`-[ECSBGroupLayer initWithGroup:groupPager:layoutRTL:]`, 15.5 `0x10004BE70`). Opening grows the
/// panel out of the folder icon's square while the pictures fly out of its thumbnails into their cells;
/// closing reverses it (`animatedShow` `0x10004E0E4`, `animatedHide` `0x10004E63C`), each in one
/// transaction of default 0.25 s implicit animations.
///
/// The panel only tints what lies behind it. 15 made it a `CABackdropLayer` and gave it a blur of 30 and
/// a saturation of 1.8, but as `backgroundFilters`, which a backdrop does not apply: macOS 15.5 shows the
/// main grid sharp through the panel while it fades out behind it, only washed by the white. Its
/// "frosting" is the blurred wallpaper behind it.
///
/// With the glass option on, the white gives way to glass: a ``SpringboardGlassLayer`` as large as the folder
/// layer, under the masked pages and outside the mask, since its rim and highlight reach past the shape and the
/// mask would clip them. Its shape is set wherever the mask's is, in the same transaction, so it grows and
/// shrinks by the same implicit animations and turns back with them.
@MainActor
final class SpringboardFolderPanel: SpringboardOpenFolder {
    static let animationDuration: CFTimeInterval = 0.25

    private(set) var folder: LaunchpadFolder
    let folderMetrics: SpringboardFolderMetrics
    let pages: SpringboardPagedGrids
    /// Shares the springboard layer's coordinate space.
    let folderLayer = CALayer()
    /// Holds the pages and their dots, clipped to the panel's shape by ``maskLayer``.
    let maskContainerLayer = CALayer()
    let maskLayer = CALayer()
    /// The panel's white, as it grows and shrinks; left out with the glass.
    let tintLayer = CALayer()
    /// The panel's glass, with the glass option on; nil with it off, when the panel is white.
    let glassLayer: SpringboardGlassLayer?
    let titleLayer = SpringboardLabelLayer(font: SpringboardTypography.folderTitleFont)
    let titleEditorLayer = SpringboardTitleEditorLayer()
    private let scale: CGFloat
    /// Set once the panel starts to close, which may be while it is still opening.
    private(set) var isClosing = false
    /// Set once the panel has been taken away at once; a close it cut short then leaves the folder icon
    /// alone, which may be under a panel opened since.
    private var isRemovedAtOnce = false
    /// Whether the folder was made moments before — opened by holding over an application, or by itself
    /// after a quick drop — as 15's `-[ECSBGroup isNewGroup]` was. A drag leaving such a folder one
    /// application dissolves it; any other folder stays until empty.
    let isNew: Bool
    /// Open, the panel fades the main pages to 0 and shrinks them to 0.95
    /// (see ``showOpen(over:springboardLayer:containerLayer:)``).
    var hidesMainPages: Bool { true }

    /// - Parameter pageIndex: The folder's page to show first; a springboard reopening with this folder
    ///   open shows the page it was left on.
    /// - Parameter isNew: Whether the folder was made moments before; one not stored yet always is.
    /// - Parameter usesGlass: Whether the panel is glass, as the glass option has it, or 15's white.
    init(
        folder: LaunchpadFolder,
        metrics: SpringboardMetrics,
        scale: CGFloat,
        pageIndex: Int = 0,
        isNew: Bool = false,
        usesGlass: Bool = false,
        itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void
    ) {
        self.folder = folder
        glassLayer = usesGlass ? SpringboardGlassLayer(appearance: .system, groupName: SpringboardIOSFolderPanel.glassGroupName) : nil
        self.isNew = isNew || folder.isUnsaved
        self.scale = scale
        let folderMetrics = SpringboardFolderMetrics(metrics: metrics, applicationCount: folder.applications.count, isDragging: false)
        self.folderMetrics = folderMetrics
        pages = SpringboardPagedGrids(
            metrics: metrics,
            scale: scale,
            folderStyle: .launchpad15,
            pageStride: folderMetrics.folderFrame.width,
            pageFrame: { folderMetrics.pageFrame(at: $0) }
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderLayer.frame = folderMetrics.folderFrame
        folderLayer.masksToBounds = false
        folderLayer.allowsGroupOpacity = false
        maskContainerLayer.frame = folderLayer.bounds
        maskContainerLayer.mask = maskLayer
        maskLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
        maskLayer.cornerCurve = .continuous
        tintLayer.backgroundColor = SpringboardItemLayer.folderBackdropColor
        tintLayer.cornerCurve = .continuous
        setPanelShape(frame: folderMetrics.panelFrame, cornerRadius: SpringboardFolderMetrics.panelCornerRadius)
        pages.scrollLayer.frame = folderMetrics.scrollFrame
        pages.pagerControlLayer.frame = folderMetrics.pagerControlFrame
        if let glassLayer {
            glassLayer.frame = folderLayer.bounds
            folderLayer.addSublayer(glassLayer)
        } else {
            maskContainerLayer.addSublayer(tintLayer)
        }
        maskContainerLayer.addSublayer(pages.scrollLayer)
        maskContainerLayer.addSublayer(pages.pagerControlLayer)
        folderLayer.addSublayer(maskContainerLayer)

        titleLayer.setString(folder.title, contentsScale: scale)
        titleLayer.frame = folderMetrics.titleFrame(forTitleSize: titleLayer.preferredSize)
        titleEditorLayer.configure(scale: scale)
        titleEditorLayer.frame = titleEditingFrame
        titleEditorLayer.isHidden = true
        folderLayer.addSublayer(titleLayer)
        folderLayer.addSublayer(titleEditorLayer)
        CATransaction.commit()

        showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pageIndex)
    }

    private func showPages(itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void, pageIndex: Int) {
        pages.showPages(
            folder.pages.map { $0.applications.map(LaunchpadItem.application) },
            rowCount: folderMetrics.rowCount,
            pageIndex: pageIndex,
            itemLayerWasFilled: itemLayerWasFilled
        )
    }

    /// Takes the folder as stored now, after an edit; keeps the page shown.
    func update(with newFolder: LaunchpadFolder, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void) {
        let isContentChanged = newFolder.pages != folder.pages
        folder = newFolder
        setTitle(newFolder.title)
        if isContentChanged {
            showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pages.currentPageIndex)
        }
    }

    /// Rebuilds the pages from the folder as it is, on `pageIndex`.
    func reloadPages(pageIndex: Int, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void) {
        showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pageIndex)
    }

    /// Takes `newFolder` and rebuilds the pages from it, on `pageIndex`.
    func reload(with newFolder: LaunchpadFolder, pageIndex: Int, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void) {
        folder = newFolder
        setTitle(newFolder.title)
        showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pageIndex)
    }

    func setTitle(_ title: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.setString(title, contentsScale: scale)
        titleLayer.frame = folderMetrics.titleFrame(forTitleSize: titleLayer.preferredSize)
        titleEditorLayer.frame = titleEditingFrame
        CATransaction.commit()
    }

    /// The editor's box while the folder is renamed: the title widened by 200 points on each side, as 15's
    /// `labelEditLayer` was.
    var titleEditingFrame: CGRect {
        titleLayer.frame.insetBy(dx: -SpringboardFolderMetrics.titleEditingOutset, dy: 0)
    }

    var panelFrame: CGRect {
        folderMetrics.panelFrame
    }

    var rowCount: Int {
        folderMetrics.rowCount
    }

    // MARK: - Hit testing, in the folder layer's superlayer

    func pointInFolder(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - folderLayer.frame.minX, y: point.y - folderLayer.frame.minY)
    }

    func isInsidePanel(_ point: CGPoint) -> Bool {
        folderMetrics.panelFrame.contains(pointInFolder(point))
    }

    /// Whether a press at `point` lands on the title itself, its text and 2 points around it — the only
    /// place a press started renaming in 15 (`-[ECSBGroup leftMouseDown:in:]`, 15.5 `0x1000A368C`, took
    /// presses on its `labelLayer` alone). The wider editor's box stayed hidden until renaming began.
    func isOnTitle(_ point: CGPoint) -> Bool {
        titleLayer.frame.contains(pointInFolder(point))
    }

    /// Whether a press at `point` stays with the editor while the folder is renamed: 15's text field took
    /// every press inside its box (`-[ECTextInputLayer leftMouseDown:]`, 15.5 `0x100065AB8`).
    func isInTitleEditor(_ point: CGPoint) -> Bool {
        titleEditingFrame.contains(pointInFolder(point))
    }

    /// `point` in the editor's own coordinates.
    func pointInTitleEditor(_ point: CGPoint) -> CGPoint {
        let folderPoint = pointInFolder(point)
        return CGPoint(x: folderPoint.x - titleEditorLayer.frame.minX, y: folderPoint.y - titleEditorLayer.frame.minY)
    }

    // MARK: - Opening and closing

    /// How many of the first page's icons a folder icon shows as thumbnails.
    static let thumbnailCount = 9

    /// Puts the panel up already open over `folderItemLayer`, with nothing animated: the state
    /// ``animateOpen(from:springboardLayer:containerLayer:completion:)`` ends in, for a springboard
    /// reopening with this folder open. The springboard's entrance then grows the panel instead of the
    /// pages, as 15's did (`-[Springboard prepareForEnterAnimation]`, 15.5 `0x10002D57C`).
    func showOpen(over folderItemLayer: SpringboardItemLayer, springboardLayer: CALayer, containerLayer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.addSublayer(folderLayer)
        folderItemLayer.opacity = 0
        springboardLayer.opacity = 0
        if !SpringboardPreferences.reducesMotion {
            springboardLayer.transform = CATransform3DMakeScale(0.95, 0.95, 1)
        }
        CATransaction.commit()
    }

    /// Grows the panel out of `folderItemLayer`'s square while the first page's pictures fly out of its
    /// thumbnails into their cells and their titles fade in under them, as 15's `prepareForAnimatedShow`
    /// (15.5 `0x10004DECC`) and `animatedShow` (`0x10004E0E4`) did. Everything moves by implicit
    /// animations in one transaction, so the pictures keep pace with the panel. `containerLayer` is the
    /// folder layer's superlayer; `springboardLayer` fades to 0 and shrinks to 0.95 meanwhile, as 15's
    /// main grid did. With Reduce Motion the panel appears at once and the pages only fade, as in 15.
    ///
    /// The panel may start to close before it has opened, as 15's did; closing then turns every animation
    /// back from wherever it has got to, and the opening never finishes: the page dots stay out and the
    /// pictures stay with the closing. `completion` gets whether the panel finished opening.
    func animateOpen(
        from folderItemLayer: SpringboardItemLayer,
        springboardLayer: CALayer,
        containerLayer: CALayer,
        completion: @escaping @MainActor (_ didFinishOpening: Bool) -> Void
    ) {
        let isAnimated = !SpringboardPreferences.reducesMotion
        let backdropRect = rectInFolder(folderItemLayer.folderBackdropFrame, of: folderItemLayer, springboardLayer: springboardLayer)
        let folderCellRect = rectInFolder(folderItemLayer.bounds, of: folderItemLayer, springboardLayer: springboardLayer)
        let thumbnailGridRect = rectInFolder(folderItemLayer.thumbnailGridFrame, of: folderItemLayer, springboardLayer: springboardLayer)
        let firstPageItemLayers = pages.pageGrids.first?.itemLayers ?? []
        let titleFrame = titleLayer.frame
        let scrollPosition = pages.scrollLayer.position
        // The grid has placed its items; lay them out now, so that the titles have their sizes.
        firstPageItemLayers.forEach { $0.layoutIfNeeded() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.addSublayer(folderLayer)
        if isAnimated {
            setPanelShape(frame: backdropRect, cornerRadius: folderItemLayer.folderCornerRadius)
            titleLayer.frame = Self.titleFrameOverFolder(cellRect: folderCellRect, titleSize: titleFrame.size)
            titleLayer.opacity = 0
            // 15's pages hung from a container shrunk onto the folder's cell, by its bottom left corner,
            // and came out with it.
            pages.scrollLayer.position = CGPoint(x: scrollPosition.x + folderCellRect.minX, y: scrollPosition.y + folderCellRect.minY)
            minimize(firstPageItemLayers, intoThumbnailGrid: thumbnailGridRect)
            // The pictures fly out without their badges (`-[ECSBGroupLayer _showItemElements:]`, 15.5 `0x10004D07C`).
            firstPageItemLayers.forEach { $0.showsStatusLabel = false }
        }
        pages.pagerControlLayer.opacity = 0
        folderItemLayer.opacity = 0
        CATransaction.commit()
        // Core Animation does not animate a change to a layer it has never committed, and every layer
        // of the panel is new: put the starting state on screen first.
        CATransaction.flush()

        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.animationDuration)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                // A close started meanwhile, replacing these animations: the panel is the close's now.
                guard !self.isClosing else {
                    completion(false)
                    return
                }
                // The page dots and the badges come back together (15.5 `0x10004E2C0`).
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.1)
                self.pages.pagerControlLayer.opacity = 1
                firstPageItemLayers.forEach { $0.showsStatusLabel = true }
                CATransaction.commit()
                // The pictures are full size and in place again; 15's `_removeItemLayerFilters`.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for itemLayer in firstPageItemLayers {
                    itemLayer.imageLayer.minificationFilter = .linear
                    itemLayer.isPictureAndTitleLayoutSuspended = false
                }
                CATransaction.commit()
                completion(true)
            }
        }
        springboardLayer.opacity = 0
        if isAnimated {
            setPanelShape(frame: folderMetrics.panelFrame, cornerRadius: SpringboardFolderMetrics.panelCornerRadius)
            titleLayer.frame = titleFrame
            titleLayer.opacity = 1
            springboardLayer.transform = CATransform3DMakeScale(0.95, 0.95, 1)
            pages.scrollLayer.position = scrollPosition
            for itemLayer in firstPageItemLayers {
                itemLayer.opacity = 1
                itemLayer.imageLayer.frame = itemLayer.iconFrame
                itemLayer.labelLayer.frame = itemLayer.restingLabelFrame
                itemLayer.labelLayer.opacity = 1
            }
        }
        CATransaction.commit()
    }

    /// The reverse of opening, as 15's `animatedHide` (15.5 `GroupLayer_animatedHideBlock` `0x10004E63C`)
    /// did: the pages slide with the container shrinking onto the folder's cell, the first page's pictures
    /// fly into the thumbnails with their titles fading under them, and the title and the page dots fade
    /// back over and under the icon. 15 did this to the first page even when another one showed; that one
    /// only slides away under the shrinking panel. `completion` runs once the panel is gone and the folder
    /// icon is back. A panel still opening turns back from where it is: every implicit animation here starts
    /// from what is on screen.
    func animateClose(to folderItemLayer: SpringboardItemLayer?, springboardLayer: CALayer, completion: @escaping @MainActor () -> Void) {
        isClosing = true
        let isAnimated = !SpringboardPreferences.reducesMotion
        let firstPageItemLayers = Self.itemLayersInPanel(pages.pageGrids.first?.itemLayers ?? [], folderLayer: folderLayer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !isAnimated {
            // The panel goes at once; only the pages fade back.
            folderLayer.opacity = 0
        } else if folderItemLayer != nil {
            // The pictures fly into the thumbnails without their badges, which go at once
            // (`GroupLayer_animatedHideBlock`, 15.5 `0x10004E63C`).
            firstPageItemLayers.forEach { $0.showsStatusLabel = false }
        }
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.animationDuration)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                // Taken away at once meanwhile: the folder icon may be under a panel opened since.
                guard !self.isRemovedAtOnce else {
                    completion()
                    return
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.folderLayer.removeFromSuperlayer()
                folderItemLayer?.opacity = 1
                CATransaction.commit()
                self.pages.tearDown()
                completion()
            }
        }
        if isAnimated, let folderItemLayer {
            let backdropRect = rectInFolder(folderItemLayer.folderBackdropFrame, of: folderItemLayer, springboardLayer: springboardLayer)
            let folderCellRect = rectInFolder(folderItemLayer.bounds, of: folderItemLayer, springboardLayer: springboardLayer)
            let thumbnailGridRect = rectInFolder(folderItemLayer.thumbnailGridFrame, of: folderItemLayer, springboardLayer: springboardLayer)
            setPanelShape(frame: backdropRect, cornerRadius: folderItemLayer.folderCornerRadius)
            let scrollPosition = pages.scrollLayer.position
            pages.scrollLayer.position = CGPoint(x: scrollPosition.x + folderCellRect.minX, y: scrollPosition.y + folderCellRect.minY)
            let pagerControlSize = pages.pagerControlLayer.bounds.size
            pages.pagerControlLayer.frame = CGRect(
                x: folderCellRect.midX - pagerControlSize.width / 2,
                y: folderCellRect.minY,
                width: pagerControlSize.width,
                height: pagerControlSize.height
            )
            titleLayer.frame = Self.titleFrameOverFolder(cellRect: folderCellRect, titleSize: titleLayer.bounds.size)
            // After the pages have moved, so that the pictures land on the thumbnails wherever the pages end up.
            minimize(firstPageItemLayers, intoThumbnailGrid: thumbnailGridRect)
        } else {
            folderLayer.opacity = 0
        }
        titleLayer.opacity = 0
        pages.pagerControlLayer.opacity = 0
        springboardLayer.opacity = 1
        springboardLayer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    /// Puts the panel's shape — the mask that clips the pages, and the white or the glass under them — at
    /// `frame`, in the folder layer, rounded by `cornerRadius`. All of them move by the current transaction's
    /// implicit animations, together.
    private func setPanelShape(frame: CGRect, cornerRadius: CGFloat) {
        for panelLayer in [tintLayer, maskLayer] {
            panelLayer.frame = frame
            panelLayer.cornerRadius = cornerRadius
        }
        glassLayer?.shapeFrame = frame
        glassLayer?.shapeCornerRadius = cornerRadius
    }

    /// Takes the panel away at once and brings the main pages back to full size and opacity.
    func removeAtOnce(springboardLayer: CALayer) {
        isRemovedAtOnce = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderLayer.removeFromSuperlayer()
        springboardLayer.opacity = 1
        springboardLayer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    /// The icons of a page that are still in the panel. The grid keeps listing an icon a drag took out of
    /// the folder; closing must not fly that one into the thumbnails or fade it, or it vanishes in hand.
    static func itemLayersInPanel<ItemLayer: CALayer>(_ itemLayers: [ItemLayer], folderLayer: CALayer) -> [ItemLayer] {
        itemLayers.filter { itemLayer in
            var ancestorLayer = itemLayer.superlayer
            while let currentLayer = ancestorLayer {
                if currentLayer === folderLayer {
                    return true
                }
                ancestorLayer = currentLayer.superlayer
            }
            return false
        }
    }

    /// `rect`, in `itemLayer`, as it will be in the folder layer once the springboard is back at full
    /// size — the springboard's 0.95 scale is only ever an animation away.
    private func rectInFolder(_ rect: CGRect, of itemLayer: CALayer, springboardLayer: CALayer) -> CGRect {
        let rectInSpringboard = itemLayer.convert(rect, to: springboardLayer)
        let springboardOrigin = CGPoint(
            x: springboardLayer.position.x - springboardLayer.bounds.width * springboardLayer.anchorPoint.x,
            y: springboardLayer.position.y - springboardLayer.bounds.height * springboardLayer.anchorPoint.y
        )
        return rectInSpringboard.offsetBy(dx: springboardOrigin.x - folderLayer.frame.minX, dy: springboardOrigin.y - folderLayer.frame.minY)
    }

    /// 15's `_minimizeItemLayers` (15.5 `0x10004D93C`): each picture of the first page over its thumbnail
    /// in the folder icon's grid, `thumbnailGridRect` in the folder layer, and each title just under its
    /// picture, faded; the icons after the ninth fade as a whole. Only the pictures and titles move, inside
    /// cells that stay put, and shrunk pictures are filtered with Lanczos. Layout leaves them there until
    /// the panel is open again.
    private func minimize(_ itemLayers: [SpringboardItemLayer], intoThumbnailGrid thumbnailGridRect: CGRect) {
        let iconFrames = Self.minimizedIconFrames(count: itemLayers.count, thumbnailGridFrame: thumbnailGridRect, columnCount: folderMetrics.columnCount)
        let lanczosFilter = QuartzCorePrivate.stringConstant(named: "kCAFilterLanczos").map(CALayerContentsFilter.init(rawValue:)) ?? .trilinear
        for (itemIndex, itemLayer) in itemLayers.enumerated() {
            itemLayer.isPictureAndTitleLayoutSuspended = true
            let iconFrame = iconFrames[itemIndex]
            let labelFrame = Self.minimizedLabelFrame(under: iconFrame, labelSize: itemLayer.restingLabelFrame.size)
            itemLayer.imageLayer.frame = folderLayer.convert(iconFrame, to: itemLayer.jitterLayer)
            itemLayer.labelLayer.frame = folderLayer.convert(labelFrame, to: itemLayer.jitterLayer)
            itemLayer.labelLayer.opacity = 0
            if itemIndex < Self.thumbnailCount {
                itemLayer.imageLayer.minificationFilter = lanczosFilter
            } else {
                itemLayer.opacity = 0
                itemLayer.imageLayer.minificationFilter = .linear
            }
        }
    }

    /// Where 15 put the pictures of a folder's first page while the panel was shut
    /// (`-[ECSBGroupLayer _minimizeItemLayers]`, 15.5 `0x10004D93C`), in the coordinates of
    /// `thumbnailGridFrame`, y up. The first nine lie on the folder icon's 3 × 3 thumbnails: cells a third
    /// of the grid wide and high, truncated, inset by 2 points. The rest carry on the way 15's loop did —
    /// the tenth under the grid's first column, then from the fourth column of the second row on,
    /// `columnCount` to a row — and are never seen there, since they fade.
    static func minimizedIconFrames(count: Int, thumbnailGridFrame: CGRect, columnCount: Int) -> [CGRect] {
        let cellWidth = floor(thumbnailGridFrame.width / 3)
        let cellHeight = floor(thumbnailGridFrame.height / 3)
        var iconFrames: [CGRect] = []
        iconFrames.reserveCapacity(count)
        // 15 counted the cells of a row apart from the column it placed at, which drift apart after the ninth.
        var cellCountInRow = 0
        var column = 0
        var row = 0
        var isPastThumbnails = false
        for itemIndex in 0..<count {
            iconFrames.append(CGRect(
                x: thumbnailGridFrame.minX + 2 + CGFloat(column) * cellWidth,
                y: thumbnailGridFrame.maxY + 2 - CGFloat(row + 1) * cellHeight,
                width: cellWidth - 4,
                height: cellHeight - 4
            ))
            let rowLength: Int
            if itemIndex < thumbnailCount {
                rowLength = 3
            } else if !isPastThumbnails {
                isPastThumbnails = true
                cellCountInRow = 2
                column = 3
                row = 1
                continue
            } else {
                rowLength = columnCount
            }
            cellCountInRow += 1
            if cellCountInRow == rowLength {
                cellCountInRow = 0
                column = 0
                row += 1
            } else {
                column += 1
            }
        }
        return iconFrames
    }

    /// A title's place under its minimized picture: centred on it, truncated to a whole point, its top on
    /// the picture's bottom (`_minimizeItemLayers`).
    static func minimizedLabelFrame(under iconFrame: CGRect, labelSize: CGSize) -> CGRect {
        CGRect(
            x: (iconFrame.minX + iconFrame.width / 2 - labelSize.width / 2).rounded(.towardZero),
            y: iconFrame.minY - labelSize.height,
            width: labelSize.width,
            height: labelSize.height
        )
    }

    /// Where 15 put the title while the panel was shut: centred over the folder's cell, its bottom on the
    /// top of the cell (`_minimizePagerElements`, 15.5 `0x10004D6BC`).
    static func titleFrameOverFolder(cellRect: CGRect, titleSize: CGSize) -> CGRect {
        CGRect(x: cellRect.midX - titleSize.width / 2, y: cellRect.maxY, width: titleSize.width, height: titleSize.height)
    }
}

/// Renaming a folder: the title's text, edited as in a text field, with a caret or a selection.
///
/// 15 hosted a real text field from another process here, as in the search field; this edits the
/// Dock's key events directly with ``SpringboardTextEditing``, so there is no input method, copying or
/// undo. The text is centred while it fits and scrolls to keep the caret in view once it does not, as a
/// text field's does, and what is typed shows at once. The selection, the caret and their height follow
/// 15.5's field as a screenshot of it measures: an opaque blue selection, a 2-point white caret, both as
/// tall as the font. The iOS style's editor (``Appearance/ios``) looks like its title instead: Bold 34
/// from the left, on a translucent backing.
final class SpringboardTitleEditorLayer: CALayer {
    /// The selection's colour in 15.5's rename field: the selected-text colour of its dark text fields.
    static let selectionColor = CGColor(srgbRed: 63 / 255, green: 99 / 255, blue: 139 / 255, alpha: 1)
    static let caretWidth: CGFloat = 2

    /// How the editor looks, here and in the field the text input helper hosts in it.
    struct Appearance {
        let font: CTFont
        /// From the text area's left edge; otherwise centred while the text fits.
        let isLeftAligned: Bool
        /// From the editor's sides to the text area.
        let horizontalTextInset: CGFloat
        /// The rounded backing behind the text, or nil for none.
        let backingColor: CGColor?
        let backingCornerRadius: CGFloat
        /// The weight and alignment the hosted field is asked for; nil leaves the helper's field as 15's.
        let hostedFontWeight: CGFloat?
        let hostedAlignment: SpringboardHostedTextFieldConfiguration.Alignment?

        /// 15's rename field: Light 28, centred, with nothing behind it; its text area 6 points in.
        static var launchpad15: Appearance {
            Appearance(
                font: SpringboardTypography.folderTitleFont,
                isLeftAligned: false,
                horizontalTextInset: SpringboardLabelLayer.textInset + 4,
                backingColor: nil,
                backingCornerRadius: 0,
                hostedFontWeight: nil,
                hostedAlignment: nil
            )
        }

        /// The iOS style's, as iOS's `SBFolderTitleTextField` shows its edit UI: the title's Bold 34 from
        /// the left, 15 points into a backing as wide as the panel, a translucent white rounded by 14
        /// (`_setRoundedRectBackgroundCornerRadius:` in `-[SBFolderTitleTextField initWithFrame:]`, iOS
        /// 27.2 `0x1C4B4D280`; 15 is its iPad text inset). Unlike iOS's it does not shrink a long name; it
        /// scrolls, as 15's does.
        static var ios: Appearance {
            Appearance(
                font: SpringboardTypography.iOSFolderTitleFont,
                isLeftAligned: true,
                horizontalTextInset: SpringboardIOSFolderMetrics.titleLeadingInset,
                backingColor: CGColor(gray: 1, alpha: 0.2),
                backingCornerRadius: 14,
                hostedFontWeight: SpringboardTypography.boldWeight,
                hostedAlignment: .left
            )
        }
    }

    let appearance: Appearance
    /// The rounded backing behind the text, when the appearance has one.
    private(set) var backingLayer: CALayer?
    /// The area the text shows in, which clips it once it scrolls.
    private let clippingLayer = CALayer()
    private let selectionLayer = CALayer()
    let textLayer = SpringboardHostSystem.layerFactory.makeTextLayer(withShadow: true)
    private let caretLayer = CALayer()
    private(set) var editing = SpringboardTextEditing(selectingAllOf: "")
    private var textLine: SpringboardTextLine
    /// How far the text has scrolled to the left, once it is wider than its area.
    private var scrollOffset: CGFloat = 0
    /// Where the line starts in the clipping layer, as last laid out.
    private var lineStartX: CGFloat = 0

    override convenience init() {
        self.init(appearance: .launchpad15)
    }

    init(appearance: Appearance) {
        self.appearance = appearance
        textLine = SpringboardTextLine(text: "", font: appearance.font)
        super.init()
        if let backingColor = appearance.backingColor {
            let backingLayer = CALayer()
            backingLayer.backgroundColor = backingColor
            backingLayer.cornerRadius = appearance.backingCornerRadius
            backingLayer.cornerCurve = .continuous
            addSublayer(backingLayer)
            self.backingLayer = backingLayer
        }
        clippingLayer.masksToBounds = true
        selectionLayer.backgroundColor = Self.selectionColor
        selectionLayer.isHidden = true
        textLayer.font = appearance.font
        textLayer.fontSize = CTFontGetSize(appearance.font)
        textLayer.foregroundColor = CGColor(gray: 1, alpha: 1)
        // Placed by hand, so that the caret and the selection fall exactly between its characters.
        textLayer.alignmentMode = .left
        textLayer.truncationMode = .none
        textLayer.isWrapped = false
        SpringboardHostSystem.layerFactory.setTextShadow(of: textLayer, color: CGColor(gray: 0, alpha: 0.2), offset: CGSize(width: 0, height: -1), blur: 2)
        textLayer.disableTextCrossfade()
        caretLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
        clippingLayer.addSublayer(selectionLayer)
        clippingLayer.addSublayer(textLayer)
        clippingLayer.addSublayer(caretLayer)
        addSublayer(clippingLayer)
    }

    override init(layer: Any) {
        let editorLayer = layer as? SpringboardTitleEditorLayer
        appearance = editorLayer?.appearance ?? .launchpad15
        textLine = editorLayer?.textLine ?? SpringboardTextLine(text: "", font: appearance.font)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(scale: CGFloat) {
        contentsScale = scale
        textLayer.contentsScale = scale
    }

    /// Where the hosted field goes, in this layer: the whole editor in 15's style, whose field centres the
    /// text; in the iOS style the text area, a point wider on each side, so that the field's text starts
    /// where this layer's does, as in the search field.
    var hostedTextAreaFrame: CGRect {
        guard appearance.isLeftAligned else { return bounds }
        return bounds.insetBy(dx: appearance.horizontalTextInset - 1, dy: 0)
    }

    /// The field as the text input helper hosts it, for input methods. While it is set it shows the text,
    /// the caret and the selection instead of this layer.
    var hostedTextLayer: CALayer? {
        didSet {
            guard hostedTextLayer !== oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            oldValue?.removeFromSuperlayer()
            if let hostedTextLayer {
                hostedTextLayer.frame = hostedTextAreaFrame
                addSublayer(hostedTextLayer)
            }
            clippingLayer.isHidden = hostedTextLayer != nil
            CATransaction.commit()
        }
    }

    /// Shows `newEditing`: its text, and its selection or else its caret, which shows in full at once and
    /// then blinks, as after each key in a text field.
    func show(_ newEditing: SpringboardTextEditing) {
        if newEditing.displayText != editing.displayText || newEditing.displayMarkedRange != editing.displayMarkedRange || textLayer.string == nil {
            textLayer.string = newEditing.displayString(font: appearance.font, color: textLayer.foregroundColor)
            textLine = SpringboardTextLine(text: newEditing.displayText, font: appearance.font)
        }
        editing = newEditing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.isHidden = !newEditing.displaysSelection
        caretLayer.isHidden = newEditing.displaysSelection
        CATransaction.commit()
        restartBlinking()
        setNeedsLayout()
    }

    private func restartBlinking() {
        caretLayer.removeAnimation(forKey: "blink")
        guard !editing.displaysSelection else { return }
        let blinkAnimation = CABasicAnimation(keyPath: "opacity")
        blinkAnimation.fromValue = 1
        blinkAnimation.toValue = 0
        blinkAnimation.duration = 0.5
        blinkAnimation.autoreverses = true
        blinkAnimation.repeatCount = .infinity
        caretLayer.add(blinkAnimation, forKey: "blink")
    }

    /// Where a line `lineWidth` wide starts in an area `areaWidth` wide, and how far it has scrolled. While
    /// it fits it is centred, trailing spaces hanging past the middle, as in a centred text field; once it
    /// does not, it scrolls from `scrollOffset` by as little as keeps the caret, `caretX` from the start of
    /// the line, in view.
    /// A left-aligned line (`isLeftAligned`) starts at the area's left edge while it fits.
    static func linePlacement(lineWidth: CGFloat, trailingWhitespaceWidth: CGFloat, caretX: CGFloat, areaWidth: CGFloat, scrollOffset: CGFloat, isLeftAligned: Bool = false) -> (lineStartX: CGFloat, scrollOffset: CGFloat) {
        guard lineWidth + caretWidth > areaWidth else {
            return (isLeftAligned ? 0 : ((areaWidth - (lineWidth - trailingWhitespaceWidth)) / 2).rounded(), 0)
        }
        let caretInViewOffset = min(max(scrollOffset, caretX + caretWidth - areaWidth), caretX)
        let newScrollOffset = min(max(caretInViewOffset, 0), lineWidth + caretWidth - areaWidth)
        return (-newScrollOffset.rounded(), newScrollOffset)
    }

    /// Where a click at `point`, a point in this layer, puts the caret.
    func caretOffset(at point: CGPoint) -> Int {
        layoutIfNeeded()
        return textLine.caretOffset(nearestTo: point.x - clippingLayer.frame.minX - lineStartX)
    }

    /// The character under `point`, a point in this layer, whose word a double-click selects.
    func characterOffset(at point: CGPoint) -> Int {
        layoutIfNeeded()
        return textLine.characterOffset(at: point.x - clippingLayer.frame.minX - lineStartX)
    }

    /// The caret's frame in this layer, as laid out: where an input method puts its candidates.
    var caretFrame: CGRect {
        layoutIfNeeded()
        return caretLayer.convert(caretLayer.bounds, to: self)
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = SpringboardLabelLayer.textInset
        // A left-aligned line's caret at its start hangs half its width before the text; the area reaches
        // that far, so that the caret is not clipped, and the line starts that far into it.
        let caretOverhang = appearance.isLeftAligned ? Self.caretWidth / 2 : 0
        clippingLayer.frame = bounds.insetBy(dx: appearance.horizontalTextInset - caretOverhang, dy: inset)
        let caretX = textLine.caretX(atOffset: editing.displayCaretOffset)
        (lineStartX, scrollOffset) = Self.linePlacement(
            lineWidth: textLine.width,
            trailingWhitespaceWidth: textLine.trailingWhitespaceWidth,
            caretX: caretX,
            areaWidth: clippingLayer.bounds.width - caretOverhang,
            scrollOffset: scrollOffset,
            isLeftAligned: appearance.isLeftAligned
        )
        lineStartX += caretOverhang
        // Core Text sets the line from the top of the text layer.
        let lineBottom = clippingLayer.bounds.maxY - textLine.height
        // The backing reaches as far below the line as above it; the room left for the shadow stays out.
        backingLayer?.frame = CGRect(x: 0, y: clippingLayer.frame.minY + lineBottom - inset, width: bounds.width, height: bounds.maxY - (clippingLayer.frame.minY + lineBottom - inset))
        textLayer.frame = CGRect(x: lineStartX, y: 0, width: ceil(textLine.width) + Self.caretWidth, height: clippingLayer.bounds.height)
        caretLayer.frame = CGRect(x: lineStartX + caretX - Self.caretWidth / 2, y: lineBottom, width: Self.caretWidth, height: textLine.height)
        let selectionStartX = textLine.caretX(atOffset: editing.displaySelectedRange.lowerBound)
        let selectionEndX = textLine.caretX(atOffset: editing.displaySelectedRange.upperBound)
        selectionLayer.frame = CGRect(x: lineStartX + selectionStartX, y: lineBottom, width: selectionEndX - selectionStartX, height: textLine.height)
        CATransaction.commit()
    }
}
