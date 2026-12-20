import CoreGraphics
import CoreText
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import QuartzCore

/// An open folder with the iOS folders option: an iPhone's 3 × 3 folder, sized from the main grid's cells (see
/// ``SpringboardIOSFolderMetrics``), its applications in display pages of nine (see
/// ``SpringboardFolderDisplayPages``).
///
/// Opening grows the panel out of the folder icon's plate on SpringBoard's folder spring, each axis by its
/// own amount, its corners with it (`SBHFolderOpenSettings`, iOS 27.2 `0x1C4CCB218`: mass 1, stiffness
/// 341.51, damping 36.96, linear). The shown page's icons grow out of the plate's thumbnails into their
/// cells on the same spring. Behind it the main pages blur by 9 under a 25 % tint (the recipe
/// `folderExpandedBackgroundHome`), reaching it within 0.1 s, and neither shrink nor fade. The title, the
/// icons' titles and the page dots fade in 0.1 s later, over 0.25 s. A recording of the iOS 27.2 simulator
/// gave these timings: the panel settles in about 0.3 s and nothing changes after about 0.5 s, the spring's
/// settling duration.
///
/// Closing runs the same spring back to the plate from wherever it shows, and the folder icon zooms back
/// with it, as iOS zooms its folder icon down from the panel: the icon's plate and thumbnail grid start
/// scaled, each axis on its own, onto the panel's shape and spring home on the same spring, so the plate lies
/// on the panel's shape throughout (its glass rim and corners scale with it); each thumbnail whose slot has
/// an icon on the panel's page rides that icon's picture, as iOS's `_SBInnerFolderIconZoomAnimator` does.
/// The panel crossfades into the icon between 0.05 and 0.15 s, and the close is done then, the panel gone;
/// the icon goes on landing, at about 0.3 s, and settles by 0.5 s. Its title stays at home, unscaled, and
/// fades in with it. The labels go within 0.1 s and the blur and tint within 0.15 s, from the start. A close
/// while it opens turns everything back from what shows. With Reduce Motion, or with no folder icon to
/// close onto, the panel and the blur behind it only fade.
///
/// With the glass option the panel is glass, a ``SpringboardGlassLayer`` in ``backgroundLayer`` whose shape rides
/// the same spring as ``maskLayer``, which clips the pages: the backdrop, the shape and the size's filter inputs
/// move together. Without it, or where the glass cannot be built, it is macOS 15's blur with the panel's
/// corners, moving the same way: macOS 15 has no such panel to take a material from. The background has a
/// backdrop group of its own, apart from the main pages' glass, which lies beneath it.
@MainActor
final class SpringboardIOSFolderPanel: SpringboardOpenFolder {
    // MARK: Timing

    nonisolated static let springMass: CGFloat = 1
    nonisolated static let springStiffness: CGFloat = 341.51
    nonisolated static let springDamping: CGFloat = 36.96
    /// How long the springboard takes to blur and tint as the folder opens.
    static let springboardCoverInDuration: CFTimeInterval = 0.1
    /// How long the blur and tint take to go as the folder closes, from the start.
    static let springboardCoverOutDuration: CFTimeInterval = 0.15
    static let labelsFadeInDelay: CFTimeInterval = 0.1
    static let labelsFadeInDuration: CFTimeInterval = 0.25
    static let labelsFadeOutDuration: CFTimeInterval = 0.1
    /// When the closing panel starts to give way to the folder icon, and how long it takes.
    static let closingCrossfadeDelay: CFTimeInterval = 0.05
    static let closingCrossfadeDuration: CFTimeInterval = 0.1
    /// Reduce Motion's fade, in and out.
    static let reducedMotionFadeDuration: CFTimeInterval = 0.25

    // MARK: The springboard behind

    static let springboardBlurRadius: CGFloat = 9
    /// iOS's `folderExpandedBackgroundHome` tint: white 0.157 — a dark grey — at 25 %.
    static let springboardTintColor = CGColor(gray: 0.157, alpha: 1)
    static let springboardTintOpacity: Float = 0.25
    /// The blur's own name, so it is never mistaken for another blur on the springboard layer.
    static let springboardBlurFilterName = "springboardFolderBlur"
    static let springboardBlurRadiusKeyPath = "filters.\(springboardBlurFilterName).inputRadius"

    // MARK: Animation keys

    static let positionAnimationKey = "SpringboardIOSFolderPanel.position"
    static let boundsAnimationKey = "SpringboardIOSFolderPanel.bounds"
    static let cornerRadiusAnimationKey = "SpringboardIOSFolderPanel.cornerRadius"
    static let fadeAnimationKey = "SpringboardIOSFolderPanel.fade"
    static let blurAnimationKey = "SpringboardIOSFolderPanel.blur"
    /// The folder icon's plate zooming back from the panel as the folder closes: on the plate's layers'
    /// transform.
    static let zoomAnimationKey = "SpringboardIOSFolderPanel.zoom"
    /// The folder icon's thumbnails riding the closing panel's icons inside the zoom.
    static let zoomPositionAnimationKey = "SpringboardIOSFolderPanel.zoomPosition"
    static let zoomBoundsAnimationKey = "SpringboardIOSFolderPanel.zoomBounds"
    /// Keeps the thumbnails scrolled out of the grid out of sight while the zoom lifts the grid's clipping.
    static let zoomHiddenAnimationKey = "SpringboardIOSFolderPanel.zoomHidden"

    // MARK: Layers

    private(set) var folder: LaunchpadFolder
    let folderMetrics: SpringboardIOSFolderMetrics
    let pages: SpringboardPagedGrids
    /// As large as the springboard layer and over it, so the metrics' frames hold in it unchanged.
    let folderLayer = CALayer()
    /// The panel's glass, or 15's blur, as large as the folder layer; its shape is the panel's.
    let backgroundLayer: SpringboardGlassLayer
    /// Clips the pages and their dots to the panel's shape, which it takes from ``maskLayer``.
    private let maskContainerLayer = CALayer()
    let maskLayer = CALayer()
    let titleLayer = SpringboardLabelLayer(font: SpringboardTypography.iOSFolderTitleFont)
    let titleEditorLayer = SpringboardTitleEditorLayer(appearance: .ios)
    /// The tint over the main pages while the folder shows; on the springboard layer, above the pages.
    let springboardTintLayer = CALayer()
    private let scale: CGFloat
    /// Whether the panel and the blur behind it only fade; read when the panel is made.
    var reducesMotion: Bool
    /// Set once the panel starts to close, which may be while it is still opening.
    private(set) var isClosing = false
    /// Set once the panel has been taken away at once; a close it cut short then leaves the springboard
    /// and the folder icon alone, which may belong to a panel opened since.
    private var isRemovedAtOnce = false
    /// The zoom this panel's close left on the folder icon, and the icon; taking the panel away at once
    /// takes the zoom with it, unless the icon has another one since.
    private var folderIconZoom: SpringboardFolderIconZoom?
    private weak var zoomedFolderItemLayer: SpringboardItemLayer?
    let isNew: Bool
    /// Open, the panel leaves the main pages in sight behind it, blurred and tinted.
    var hidesMainPages: Bool { false }

    var panelFrame: CGRect {
        folderMetrics.panelFrame
    }

    var rowCount: Int {
        SpringboardIOSFolderMetrics.rowCount
    }

    /// - Parameter pageIndex: The display page to show first.
    /// - Parameter isNew: Whether the folder was made moments before; one not stored yet always is.
    /// - Parameter usesGlass: Whether the background is glass, as the glass option has it, or 15's blur.
    init(
        folder: LaunchpadFolder,
        metrics: SpringboardMetrics,
        scale: CGFloat,
        pageIndex: Int = 0,
        isNew: Bool = false,
        reducesMotion: Bool = SpringboardPreferences.reducesMotion,
        usesGlass: Bool = true,
        glassComponents: SpringboardGlassLayer.Components = .system,
        itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void
    ) {
        self.folder = folder
        self.isNew = isNew || folder.isUnsaved
        self.scale = scale
        self.reducesMotion = reducesMotion
        let folderMetrics = SpringboardIOSFolderMetrics(metrics: metrics)
        self.folderMetrics = folderMetrics
        pages = SpringboardPagedGrids(
            metrics: metrics,
            scale: scale,
            folderStyle: .ios,
            columnCount: SpringboardIOSFolderMetrics.columnCount,
            pagerCenteringWidth: folderMetrics.panelFrame.width,
            pageStride: folderMetrics.panelFrame.width,
            pageFrame: { folderMetrics.pageFrame(at: $0) }
        )
        backgroundLayer = Self.makeBackgroundLayer(usesGlass: usesGlass, components: glassComponents)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderLayer.frame = metrics.springboardFrame
        folderLayer.masksToBounds = false
        // Each layer fades on its own: a group would be drawn off screen, where the glass has nothing
        // behind it to blur.
        folderLayer.allowsGroupOpacity = false
        maskContainerLayer.frame = folderLayer.bounds
        backgroundLayer.frame = folderLayer.bounds
        maskContainerLayer.mask = maskLayer
        maskLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
        maskLayer.cornerCurve = .continuous
        setShape(frame: folderMetrics.panelFrame, cornerRadius: folderMetrics.panelCornerRadius)
        pages.scrollLayer.frame = folderMetrics.panelFrame
        pages.pagerControlLayer.frame = folderMetrics.pageControlFrame
        maskContainerLayer.addSublayer(pages.scrollLayer)
        maskContainerLayer.addSublayer(pages.pagerControlLayer)
        folderLayer.addSublayer(backgroundLayer)
        folderLayer.addSublayer(maskContainerLayer)

        titleLayer.isLeftAligned = true
        titleEditorLayer.configure(scale: scale)
        titleEditorLayer.isHidden = true
        folderLayer.addSublayer(titleLayer)
        folderLayer.addSublayer(titleEditorLayer)

        springboardTintLayer.backgroundColor = Self.springboardTintColor
        springboardTintLayer.opacity = 0
        CATransaction.commit()

        setTitle(folder.title)
        showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pageIndex)
    }

    /// The backdrop group of the panel's glass, apart from the springboard's.
    static let glassGroupName = "\(SpringboardGlassLayer.springboardGroupName).folder"

    /// The panel's glass, in the system's appearance, macOS 15's blur with the same corners where it cannot be
    /// built; or that blur from the start, with the glass option off. Chosen, the blur is not reported as a
    /// glass that failed.
    private static func makeBackgroundLayer(usesGlass: Bool, components: SpringboardGlassLayer.Components) -> SpringboardGlassLayer {
        SpringboardGlassLayer(appearance: .system, groupName: glassGroupName, material: usesGlass ? .glass(components) : .blur)
    }

    private func showPages(itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void, pageIndex: Int) {
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)
        pages.showPages(
            displayPages.pages.map { $0.map(LaunchpadItem.application) },
            rowCount: SpringboardIOSFolderMetrics.rowCount,
            pageIndex: pageIndex,
            itemLayerWasFilled: itemLayerWasFilled
        )
    }

    func update(with newFolder: LaunchpadFolder, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void) {
        let isContentChanged = newFolder.pages != folder.pages
        folder = newFolder
        setTitle(newFolder.title)
        if isContentChanged {
            showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pages.currentPageIndex)
        }
    }

    func reload(with newFolder: LaunchpadFolder, pageIndex: Int, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void) {
        folder = newFolder
        setTitle(newFolder.title)
        showPages(itemLayerWasFilled: itemLayerWasFilled, pageIndex: pageIndex)
    }

    // MARK: - Title

    /// Sets the title in Bold 34, left-aligned above the panel, shrinking it down to 20 points when it is
    /// wider than the panel less its insets, as iOS's `SBFolderTitleTextField` shrinks; past that it is
    /// truncated.
    func setTitle(_ title: String) {
        let availableWidth = folderMetrics.titleFrame.width
        let fullSize = SpringboardIOSFolderMetrics.titleFontSize
        let fullWidth = SpringboardTypography.width(of: title, in: SpringboardTypography.iOSFolderTitleFont)
        let fontSize = fullWidth > availableWidth
            ? max(floor(fullSize * availableWidth / fullWidth), SpringboardIOSFolderMetrics.titleMinimumFontSize)
            : fullSize
        let font = fontSize == fullSize
            ? SpringboardTypography.iOSFolderTitleFont
            : SpringboardTypography.systemFont(size: fontSize, weight: SpringboardTypography.boldWeight)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleLayer.setFont(font)
        titleLayer.setString(title, contentsScale: scale)
        let inset = SpringboardLabelLayer.textInset
        let titleSize = titleLayer.preferredSize
        // The label draws its line from the top, 2 points in, and keeps 5 points below it for the shadow:
        // the line's bottom sits on the metrics' title frame, 8 points above the panel.
        titleLayer.frame = CGRect(
            x: folderMetrics.titleFrame.minX - inset,
            y: folderMetrics.titleFrame.minY - (titleSize.height - SpringboardTypography.lineHeight(of: font) - inset),
            width: min(titleSize.width, availableWidth + 2 * inset),
            height: titleSize.height
        )
        titleEditorLayer.frame = titleEditingFrame
        CATransaction.commit()
    }

    /// The editor's box while the folder is renamed: as wide as the panel, its text 15 points in where the
    /// title's starts, and as tall as the title at its full Bold 34 — a title shrunk to fit is edited at
    /// full size — its line's bottom where the title's is.
    var titleEditingFrame: CGRect {
        let inset = SpringboardLabelLayer.textInset
        let font = SpringboardTypography.iOSFolderTitleFont
        let height = SpringboardLabelLayer.preferredSize(of: "", font: font).height
        let textInset = titleEditorLayer.appearance.horizontalTextInset
        return CGRect(
            x: folderMetrics.titleFrame.minX - textInset,
            y: folderMetrics.titleFrame.minY - (height - SpringboardTypography.lineHeight(of: font) - inset),
            width: folderMetrics.titleFrame.width + 2 * textInset,
            height: height
        )
    }

    // MARK: - Hit testing, in the folder layer's superlayer

    func pointInFolder(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - folderLayer.frame.minX, y: point.y - folderLayer.frame.minY)
    }

    func isInsidePanel(_ point: CGPoint) -> Bool {
        folderMetrics.panelFrame.contains(pointInFolder(point))
    }

    func isOnTitle(_ point: CGPoint) -> Bool {
        titleLayer.frame.contains(pointInFolder(point))
    }

    func isInTitleEditor(_ point: CGPoint) -> Bool {
        titleEditingFrame.contains(pointInFolder(point))
    }

    func pointInTitleEditor(_ point: CGPoint) -> CGPoint {
        let folderPoint = pointInFolder(point)
        return CGPoint(x: folderPoint.x - titleEditorLayer.frame.minX, y: folderPoint.y - titleEditorLayer.frame.minY)
    }

    // MARK: - Opening and closing

    /// Puts the panel up already open over `folderItemLayer`, the main pages blurred and tinted behind it,
    /// with nothing animated: the state ``animateOpen(from:springboardLayer:containerLayer:completion:)``
    /// ends in.
    func showOpen(over folderItemLayer: SpringboardItemLayer, springboardLayer: CALayer, containerLayer: CALayer) {
        Self.endIconZoom(on: folderItemLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.addSublayer(folderLayer)
        folderItemLayer.opacity = 0
        coverSpringboard(springboardLayer)
        setSpringboardCover(of: springboardLayer, blurRadius: Self.springboardBlurRadius, tintOpacity: Self.springboardTintOpacity)
        CATransaction.commit()
    }

    func animateOpen(
        from folderItemLayer: SpringboardItemLayer,
        springboardLayer: CALayer,
        containerLayer: CALayer,
        completion: @escaping @MainActor (_ didFinishOpening: Bool) -> Void
    ) {
        // A close a moment ago may still be zooming the icon back; the panel grows out of it at rest.
        Self.endIconZoom(on: folderItemLayer)
        let plateFrame = rectInFolder(folderItemLayer.folderBackdropFrame, of: folderItemLayer, springboardLayer: springboardLayer)
        let plateCornerRadius = folderItemLayer.folderCornerRadius
        let shownItemLayers = pages.currentPageGrid?.itemLayers ?? []
        // The grid has placed its items; lay them out now, so that the titles have their sizes.
        shownItemLayers.forEach { $0.layoutIfNeeded() }
        let minimizedFrames = minimizedFrames(of: shownItemLayers, onPlate: plateFrame)
        let fadingLayers: [CALayer] = [titleLayer, pages.pagerControlLayer] + shownItemLayers.map(\.labelLayer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.addSublayer(folderLayer)
        folderItemLayer.opacity = 0
        coverSpringboard(springboardLayer)
        if reducesMotion {
            folderLayer.opacity = 0
        } else {
            // Where everything starts: the panel on the plate, the pictures on its thumbnails, the titles
            // and the dots out. The pictures grow out without their badges, which come back once the panel
            // is open.
            setShape(frame: plateFrame, cornerRadius: plateCornerRadius)
            for (itemLayer, minimizedFrame) in zip(shownItemLayers, minimizedFrames) {
                itemLayer.showsStatusLabel = false
                itemLayer.isPictureAndTitleLayoutSuspended = true
                itemLayer.imageLayer.minificationFilter = Self.lanczosFilter
                itemLayer.imageLayer.frame = minimizedFrame.icon
                itemLayer.labelLayer.frame = minimizedFrame.label
            }
            fadingLayers.forEach { $0.opacity = 0 }
        }
        CATransaction.commit()
        // Core Animation does not animate a layer it has never committed, and every layer of the panel is
        // new: put it on screen first.
        CATransaction.flush()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                // A close started meanwhile, replacing these animations: the panel is the close's now.
                guard !self.isClosing else {
                    completion(false)
                    return
                }
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.1)
                shownItemLayers.forEach { $0.showsStatusLabel = true }
                CATransaction.commit()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for itemLayer in shownItemLayers {
                    itemLayer.imageLayer.minificationFilter = .linear
                    itemLayer.isPictureAndTitleLayoutSuspended = false
                }
                CATransaction.commit()
                completion(true)
            }
        }
        if reducesMotion {
            fade(folderLayer, from: 0, to: 1, duration: Self.reducedMotionFadeDuration, timing: .easeInEaseOut)
            animateSpringboardCover(
                of: springboardLayer,
                to: (Self.springboardBlurRadius, Self.springboardTintOpacity),
                duration: Self.reducedMotionFadeDuration,
                timing: .easeInEaseOut
            )
        } else {
            animateShape(
                from: (plateFrame, plateCornerRadius),
                to: (folderMetrics.panelFrame, folderMetrics.panelCornerRadius)
            )
            for (itemLayer, minimizedFrame) in zip(shownItemLayers, minimizedFrames) {
                Self.springFrame(of: itemLayer.imageLayer, from: minimizedFrame.icon, to: itemLayer.iconFrame)
                Self.springFrame(of: itemLayer.labelLayer, from: minimizedFrame.label, to: itemLayer.restingLabelFrame)
            }
            for fadingLayer in fadingLayers {
                fade(fadingLayer, from: 0, to: 1, duration: Self.labelsFadeInDuration, delay: Self.labelsFadeInDelay, timing: .easeIn)
            }
            animateSpringboardCover(
                of: springboardLayer,
                to: (Self.springboardBlurRadius, Self.springboardTintOpacity),
                duration: Self.springboardCoverInDuration,
                timing: .easeOut
            )
        }
        CATransaction.commit()
    }

    func animateClose(to folderItemLayer: SpringboardItemLayer?, springboardLayer: CALayer, completion: @escaping @MainActor () -> Void) {
        isClosing = true
        let shownItemLayers = SpringboardFolderPanel.itemLayersInPanel(pages.currentPageGrid?.itemLayers ?? [], folderLayer: folderLayer)
        let fadingLayers: [CALayer] = [titleLayer, pages.pagerControlLayer] + shownItemLayers.map(\.labelLayer)
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            guard !self.isRemovedAtOnce else {
                completion()
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.folderLayer.removeFromSuperlayer()
            self.uncoverSpringboard(springboardLayer)
            folderItemLayer?.removeAnimation(forKey: Self.fadeAnimationKey)
            folderItemLayer?.opacity = 1
            CATransaction.commit()
            self.pages.tearDown()
            completion()
        }

        guard !reducesMotion, let folderItemLayer else {
            // The panel fades where it is; so does the blur, and the folder icon comes back.
            let duration = reducesMotion ? Self.reducedMotionFadeDuration : Self.springboardCoverOutDuration
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated(finish)
            }
            fade(folderLayer, to: 0, duration: duration, timing: .easeInEaseOut)
            if let folderItemLayer {
                fade(folderItemLayer, to: 1, duration: duration, timing: .easeInEaseOut)
            }
            animateSpringboardCover(of: springboardLayer, to: (0, 0), duration: duration, timing: .easeInEaseOut)
            CATransaction.commit()
            return
        }

        let plateFrame = rectInFolder(folderItemLayer.folderBackdropFrame, of: folderItemLayer, springboardLayer: springboardLayer)
        let minimizedFrames = minimizedFrames(of: shownItemLayers, onPlate: plateFrame)
        // Where the shape and the pictures start from, which the folder icon zooms back from with them.
        let startShapeFrame = Self.shown(maskLayer).frame
        let startPictureFrames = shownItemLayers.map { itemLayer in
            itemLayer.jitterLayer.convert(Self.shown(itemLayer.imageLayer).frame, to: folderLayer)
        }

        // The spring runs on past the crossfade; nothing waits for it.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shownItemLayers.forEach { $0.showsStatusLabel = false }
        for itemLayer in shownItemLayers {
            itemLayer.isPictureAndTitleLayoutSuspended = true
            itemLayer.imageLayer.minificationFilter = Self.lanczosFilter
        }
        animateShape(from: nil, to: (plateFrame, folderItemLayer.folderCornerRadius))
        for (itemLayer, minimizedFrame) in zip(shownItemLayers, minimizedFrames) {
            Self.springFrame(of: itemLayer.imageLayer, from: nil, to: minimizedFrame.icon)
            Self.springFrame(of: itemLayer.labelLayer, from: nil, to: minimizedFrame.label)
        }
        zoomFolderIcon(
            folderItemLayer,
            fromShape: startShapeFrame,
            ontoPlate: plateFrame,
            pictureFrames: startPictureFrames,
            springboardLayer: springboardLayer
        )
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated(finish)
        }
        for fadingLayer in fadingLayers {
            fade(fadingLayer, to: 0, duration: Self.labelsFadeOutDuration, timing: .easeOut)
        }
        animateSpringboardCover(of: springboardLayer, to: (0, 0), duration: Self.springboardCoverOutDuration, timing: .easeOut)
        fade(folderLayer, to: 0, duration: Self.closingCrossfadeDuration, delay: Self.closingCrossfadeDelay, timing: .linear)
        fade(folderItemLayer, from: 0, to: 1, duration: Self.closingCrossfadeDuration, delay: Self.closingCrossfadeDelay, timing: .linear)
        CATransaction.commit()
    }

    func removeAtOnce(springboardLayer: CALayer) {
        isRemovedAtOnce = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderLayer.removeFromSuperlayer()
        uncoverSpringboard(springboardLayer)
        if let zoomedFolderItemLayer, let folderIconZoom {
            Self.endIconZoom(on: zoomedFolderItemLayer, onlyIf: folderIconZoom)
        }
        CATransaction.commit()
    }

    // MARK: - Geometry

    private static var lanczosFilter: CALayerContentsFilter {
        QuartzCorePrivate.stringConstant(named: "kCAFilterLanczos").map(CALayerContentsFilter.init(rawValue:)) ?? .trilinear
    }

    /// `rect`, in `itemLayer`, in the folder layer, which lies over the springboard layer at rest.
    private func rectInFolder(_ rect: CGRect, of itemLayer: CALayer, springboardLayer: CALayer) -> CGRect {
        let rectInSpringboard = itemLayer.convert(rect, to: springboardLayer)
        let offset = folderOffset(fromSpringboard: springboardLayer)
        return rectInSpringboard.offsetBy(dx: offset.dx, dy: offset.dy)
    }

    /// `rect`, in the folder layer, in `layer`: the way back of ``rectInFolder(_:of:springboardLayer:)``.
    private func rectFromFolder(_ rect: CGRect, to layer: CALayer, springboardLayer: CALayer) -> CGRect {
        let offset = folderOffset(fromSpringboard: springboardLayer)
        return springboardLayer.convert(rect.offsetBy(dx: -offset.dx, dy: -offset.dy), to: layer)
    }

    /// How far a point in the springboard layer's untransformed space is from the same place in the folder
    /// layer.
    private func folderOffset(fromSpringboard springboardLayer: CALayer) -> CGVector {
        let springboardOrigin = CGPoint(
            x: springboardLayer.position.x - springboardLayer.bounds.width * springboardLayer.anchorPoint.x,
            y: springboardLayer.position.y - springboardLayer.bounds.height * springboardLayer.anchorPoint.y
        )
        return CGVector(dx: springboardOrigin.x - folderLayer.frame.minX, dy: springboardOrigin.y - folderLayer.frame.minY)
    }

    /// Where each icon's picture and title go while the panel is shut, in its jitter layer: the picture on
    /// its thumbnail on the plate `plateFrame` (in the folder layer), the title centred under it, as 15's
    /// `_minimizeItemLayers` put it. A display page has at most nine icons, one to a thumbnail.
    private func minimizedFrames(of itemLayers: [SpringboardItemLayer], onPlate plateFrame: CGRect) -> [(icon: CGRect, label: CGRect)] {
        let thumbnailFrames = SpringboardFolderMetrics.thumbnailFrames(inBackdrop: plateFrame)
        return itemLayers.enumerated().map { itemIndex, itemLayer in
            let iconFrame = thumbnailFrames[min(itemIndex, thumbnailFrames.count - 1)]
            let labelFrame = SpringboardFolderPanel.minimizedLabelFrame(under: iconFrame, labelSize: itemLayer.restingLabelFrame.size)
            return (folderLayer.convert(iconFrame, to: itemLayer.jitterLayer), folderLayer.convert(labelFrame, to: itemLayer.jitterLayer))
        }
    }

    // MARK: - Animating

    /// A layer as it shows now: its presentation copy, or the layer itself before it has been shown.
    private static func shown(_ layer: CALayer) -> CALayer {
        layer.presentation() ?? layer
    }

    /// SpringBoard's folder spring on `keyPath`, lasting until it settles.
    nonisolated static func springAnimation(keyPath: String) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = springMass
        animation.stiffness = springStiffness
        animation.damping = springDamping
        animation.initialVelocity = 0
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.duration = animation.settlingDuration
        return animation
    }

    /// Puts the panel's shape — the glass and the mask that clips the pages — at `frame`, rounded by
    /// `cornerRadius`, at once. The caller's transaction disables actions.
    private func setShape(frame: CGRect, cornerRadius: CGFloat) {
        maskLayer.frame = frame
        maskLayer.cornerRadius = cornerRadius
        backgroundLayer.shapeFrame = frame
        backgroundLayer.shapeCornerRadius = cornerRadius
    }

    /// Springs the panel's shape to `end`, from `start` or, when nil, from wherever it shows now: the mask
    /// by its frame and corners, the glass by everything of it that follows the shape.
    private func animateShape(from start: (frame: CGRect, cornerRadius: CGFloat)?, to end: (frame: CGRect, cornerRadius: CGFloat)) {
        let startCornerRadius = start?.cornerRadius ?? Self.shown(maskLayer).cornerRadius
        Self.springFrame(of: maskLayer, from: start?.frame, to: end.frame)
        maskLayer.cornerRadius = end.cornerRadius
        let cornerRadius = Self.springAnimation(keyPath: "cornerRadius")
        cornerRadius.fromValue = startCornerRadius
        cornerRadius.toValue = end.cornerRadius
        maskLayer.add(cornerRadius, forKey: Self.cornerRadiusAnimationKey)

        backgroundLayer.animateShape(
            from: start.map { SpringboardGlassLayer.Shape(frame: $0.frame, cornerRadius: $0.cornerRadius) },
            to: SpringboardGlassLayer.Shape(frame: end.frame, cornerRadius: end.cornerRadius),
            animation: Self.springAnimation(keyPath:)
        )
    }

    /// Springs `layer` to `endFrame` by its position and bounds — each axis on its own — from `startFrame`
    /// or, when nil, from wherever it shows now. The layer has no transform.
    private static func springFrame(of layer: CALayer, from startFrame: CGRect?, to endFrame: CGRect) {
        let shownLayer = shown(layer)
        let startBounds = startFrame.map { CGRect(origin: layer.bounds.origin, size: $0.size) } ?? shownLayer.bounds
        let startPosition = startFrame.map { position(ofFrame: $0, anchorPoint: layer.anchorPoint) } ?? shownLayer.position
        layer.frame = endFrame

        let position = springAnimation(keyPath: "position")
        position.fromValue = NSValue(point: startPosition)
        position.toValue = NSValue(point: layer.position)
        layer.add(position, forKey: positionAnimationKey)
        let bounds = springAnimation(keyPath: "bounds")
        bounds.fromValue = NSValue(rect: startBounds)
        bounds.toValue = NSValue(rect: layer.bounds)
        layer.add(bounds, forKey: boundsAnimationKey)
    }

    private static func position(ofFrame frame: CGRect, anchorPoint: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + anchorPoint.x * frame.width, y: frame.minY + anchorPoint.y * frame.height)
    }

    /// Fades `layer` to `endOpacity` from `startOpacity`, or from what it shows now when nil, after
    /// `delay`, showing the start until then.
    private func fade(
        _ layer: CALayer,
        from startOpacity: Float? = nil,
        to endOpacity: Float,
        duration: CFTimeInterval,
        delay: CFTimeInterval = 0,
        timing: CAMediaTimingFunctionName
    ) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = startOpacity ?? Self.shown(layer).opacity
        fade.toValue = endOpacity
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: timing)
        if delay > 0 {
            fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            fade.fillMode = .backwards
        }
        layer.opacity = endOpacity
        layer.add(fade, forKey: Self.fadeAnimationKey)
    }

    // MARK: - Zooming the folder icon

    /// How often the thumbnails' path through the zoom is sampled, per second.
    private static let zoomSampleRate: CFTimeInterval = 120

    /// How much of SpringBoard's folder spring is still to go `time` seconds in: 1 at the start, falling to
    /// 0 as it settles. The spring starts at rest, so this is its step response turned over; its damping
    /// ratio is within a millionth of 1, where the critically damped form holds.
    nonisolated static func springRemainingFraction(at time: CFTimeInterval) -> CGFloat {
        let naturalFrequency = (springStiffness / springMass).squareRoot()
        let dampingRatio = springDamping / (2 * (springStiffness * springMass).squareRoot())
        let time = CGFloat(time)
        if abs(dampingRatio - 1) < 1e-6 {
            return (1 + naturalFrequency * time) * exp(-naturalFrequency * time)
        }
        if dampingRatio < 1 {
            let dampedFrequency = naturalFrequency * (1 - dampingRatio * dampingRatio).squareRoot()
            let decay = exp(-dampingRatio * naturalFrequency * time)
            return decay * (cos(dampedFrequency * time) + dampingRatio * naturalFrequency / dampedFrequency * sin(dampedFrequency * time))
        }
        let spread = naturalFrequency * (dampingRatio * dampingRatio - 1).squareRoot()
        let slowRate = -dampingRatio * naturalFrequency + spread
        let fastRate = -dampingRatio * naturalFrequency - spread
        return (fastRate * exp(slowRate * time) - slowRate * exp(fastRate * time)) / (fastRate - slowRate)
    }

    /// Zooms `folderItemLayer`'s plate back from the closing panel, as iOS zooms its folder icon: the plate,
    /// its darkening and its thumbnail grid start scaled per axis from the plate `plateFrame` onto the panel's
    /// shape `startShapeFrame` (both in the folder layer) and spring home on the panel's spring, so the plate
    /// lies on the panel's shape throughout. Each thumbnail whose slot has an icon on the panel's page rides
    /// that icon's picture, which starts at `pictureFrames[slot]` and springs onto the thumbnail; the others
    /// scale with the grid, and those scrolled out of the grid stay out of sight. The title, the badge and the
    /// rest of the item are left alone. Called inside the transaction that starts the panel's spring.
    private func zoomFolderIcon(
        _ folderItemLayer: SpringboardItemLayer,
        fromShape startShapeFrame: CGRect,
        ontoPlate plateFrame: CGRect,
        pictureFrames: [CGRect],
        springboardLayer: CALayer
    ) {
        Self.endIconZoom(on: folderItemLayer)
        let jitterLayer = folderItemLayer.jitterLayer
        let startShape = rectFromFolder(startShapeFrame, to: jitterLayer, springboardLayer: springboardLayer)
        let plate = rectFromFolder(plateFrame, to: jitterLayer, springboardLayer: springboardLayer)
        guard plate.width > 0, plate.height > 0, startShape.width > 0, startShape.height > 0 else { return }
        let zoom = SpringboardFolderIconZoom(
            startScale: CGSize(width: startShape.width / plate.width, height: startShape.height / plate.height),
            startOffset: CGVector(dx: startShape.midX - plate.midX, dy: startShape.midY - plate.midY),
            plateCenter: CGPoint(x: plate.midX, y: plate.midY)
        )
        let duration = Self.springAnimation(keyPath: "transform").duration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak folderItemLayer] in
            MainActor.assumeIsolated {
                guard let folderItemLayer else { return }
                Self.endIconZoom(on: folderItemLayer, onlyIf: zoom)
            }
        }
        let plateLayers = [folderItemLayer.backdropLayer, folderItemLayer.plateDarkeningLayer, folderItemLayer.thumbnailGridLayer]
            .compactMap(\.self)
            .filter { $0.superlayer === jitterLayer }
        for plateLayer in plateLayers {
            let transform = Self.springAnimation(keyPath: "transform")
            transform.fromValue = NSValue(caTransform3D: zoom.startTransform(of: plateLayer))
            transform.toValue = NSValue(caTransform3D: plateLayer.transform)
            plateLayer.add(transform, forKey: Self.zoomAnimationKey)
        }
        if let gridLayer = folderItemLayer.thumbnailGridLayer, gridLayer.superlayer === jitterLayer {
            let thumbnailLayers = folderItemLayer.thumbnailLayers
            zoom.unclippedLayers = Self.clippingLayers(between: gridLayer, and: thumbnailLayers)
            zoom.unclippedLayers.forEach { $0.masksToBounds = false }
            let visibleGridFrame = gridLayer.convert(gridLayer.bounds, to: jitterLayer).insetBy(dx: 1, dy: 1)
            for (slot, thumbnailLayer) in thumbnailLayers.enumerated() {
                guard let itemsLayer = thumbnailLayer.superlayer else { continue }
                let restFrame = itemsLayer.convert(thumbnailLayer.frame, to: jitterLayer)
                if pictureFrames.indices.contains(slot) {
                    let startPictureFrame = rectFromFolder(pictureFrames[slot], to: jitterLayer, springboardLayer: springboardLayer)
                    zoomThumbnail(thumbnailLayer, from: startPictureFrame, to: restFrame, in: jitterLayer, along: zoom, duration: duration)
                } else if !visibleGridFrame.intersects(restFrame) {
                    // Hidden until `endIconZoom` puts the clipping back in the same transaction: the zoom's
                    // end reaches the main thread a frame or more after it shows, and a hiding that ended
                    // with the zoom would show these thumbnails below the plate for that frame.
                    let hidden = CABasicAnimation(keyPath: "opacity")
                    hidden.fromValue = 0
                    hidden.toValue = 0
                    hidden.duration = duration
                    hidden.fillMode = .forwards
                    hidden.isRemovedOnCompletion = false
                    thumbnailLayer.add(hidden, forKey: Self.zoomHiddenAnimationKey)
                }
            }
        }
        CATransaction.commit()
        folderItemLayer.folderIconZoom = zoom
        folderIconZoom = zoom
        zoomedFolderItemLayer = folderItemLayer
    }

    /// Takes `thumbnailLayer` from `startPictureFrame` to `restFrame` (both in `jitterLayer`) as the closing
    /// panel's icon goes, on the panel's spring, while the grid it is in zooms along `zoom`: keyframes of its
    /// position and bounds that undo the zoom at each instant. Its model frame is left as it is.
    private func zoomThumbnail(
        _ thumbnailLayer: CALayer,
        from startPictureFrame: CGRect,
        to restFrame: CGRect,
        in jitterLayer: CALayer,
        along zoom: SpringboardFolderIconZoom,
        duration: CFTimeInterval
    ) {
        guard let itemsLayer = thumbnailLayer.superlayer else { return }
        let sampleCount = max(Int((duration * Self.zoomSampleRate).rounded(.up)), 1)
        var positions: [NSValue] = []
        var bounds: [NSValue] = []
        var keyTimes: [NSNumber] = []
        for sampleIndex in 0 ... sampleCount {
            let fraction = CGFloat(sampleIndex) / CGFloat(sampleCount)
            keyTimes.append(NSNumber(value: Double(fraction)))
            guard sampleIndex < sampleCount else {
                positions.append(NSValue(point: thumbnailLayer.position))
                bounds.append(NSValue(rect: thumbnailLayer.bounds))
                continue
            }
            let remaining = Self.springRemainingFraction(at: duration * Double(fraction))
            let shownFrame = CGRect(
                x: restFrame.minX + (startPictureFrame.minX - restFrame.minX) * remaining,
                y: restFrame.minY + (startPictureFrame.minY - restFrame.minY) * remaining,
                width: restFrame.width + (startPictureFrame.width - restFrame.width) * remaining,
                height: restFrame.height + (startPictureFrame.height - restFrame.height) * remaining
            )
            let unzoomedFrame = jitterLayer.convert(zoom.unzoomed(shownFrame, remaining: remaining), to: itemsLayer)
            positions.append(NSValue(point: Self.position(ofFrame: unzoomedFrame, anchorPoint: thumbnailLayer.anchorPoint)))
            bounds.append(NSValue(rect: CGRect(origin: thumbnailLayer.bounds.origin, size: unzoomedFrame.size)))
        }
        for (keyPath, values, key) in [("position", positions, Self.zoomPositionAnimationKey), ("bounds", bounds, Self.zoomBoundsAnimationKey)] {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.keyTimes = keyTimes
            animation.calculationMode = .linear
            animation.duration = duration
            thumbnailLayer.add(animation, forKey: key)
        }
    }

    /// The grid and every layer between it and the thumbnails that clips, top down.
    private static func clippingLayers(between gridLayer: CALayer, and thumbnailLayers: [CALayer]) -> [CALayer] {
        var layers: [CALayer] = [gridLayer]
        for thumbnailLayer in thumbnailLayers {
            var ancestorLayer = thumbnailLayer.superlayer
            while let currentLayer = ancestorLayer, currentLayer !== gridLayer {
                if !layers.contains(where: { $0 === currentLayer }) {
                    layers.append(currentLayer)
                }
                ancestorLayer = currentLayer.superlayer
            }
        }
        return layers.filter(\.masksToBounds)
    }

    /// Takes the zoom off `folderItemLayer` at once — its plate and thumbnails at rest, the grid clipping
    /// again — or, given `zoom`, only if that is still the icon's zoom.
    static func endIconZoom(on folderItemLayer: SpringboardItemLayer, onlyIf zoom: SpringboardFolderIconZoom? = nil) {
        guard let currentZoom = folderItemLayer.folderIconZoom, zoom == nil || zoom === currentZoom else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for plateLayer in [folderItemLayer.backdropLayer, folderItemLayer.plateDarkeningLayer, folderItemLayer.thumbnailGridLayer].compactMap(\.self) {
            plateLayer.removeAnimation(forKey: zoomAnimationKey)
        }
        for thumbnailLayer in folderItemLayer.thumbnailLayers {
            for key in [zoomPositionAnimationKey, zoomBoundsAnimationKey, zoomHiddenAnimationKey] {
                thumbnailLayer.removeAnimation(forKey: key)
            }
        }
        currentZoom.unclippedLayers.forEach { $0.masksToBounds = true }
        folderItemLayer.folderIconZoom = nil
        CATransaction.commit()
    }

    // MARK: - The springboard behind

    /// Puts the blur and the tint on the springboard layer, at nothing, unless they are there.
    private func coverSpringboard(_ springboardLayer: CALayer) {
        if springboardTintLayer.superlayer !== springboardLayer {
            springboardTintLayer.frame = springboardLayer.bounds
            springboardLayer.addSublayer(springboardTintLayer)
        }
        if Self.springboardBlurFilter(of: springboardLayer) == nil, let blurFilter = Self.makeSpringboardBlurFilter() {
            springboardLayer.filters = (springboardLayer.filters ?? []) + [blurFilter]
        }
    }

    /// Takes the blur and the tint off the springboard layer and stops them changing.
    private func uncoverSpringboard(_ springboardLayer: CALayer) {
        springboardTintLayer.removeAnimation(forKey: Self.fadeAnimationKey)
        springboardTintLayer.opacity = 0
        springboardTintLayer.removeFromSuperlayer()
        springboardLayer.removeAnimation(forKey: Self.blurAnimationKey)
        guard Self.springboardBlurFilter(of: springboardLayer) != nil else { return }
        let remainingFilters = (springboardLayer.filters ?? []).filter {
            ($0 as? NSObject)?.value(forKey: "name") as? String != Self.springboardBlurFilterName
        }
        springboardLayer.filters = remainingFilters.isEmpty ? nil : remainingFilters
    }

    private func setSpringboardCover(of springboardLayer: CALayer, blurRadius: CGFloat, tintOpacity: Float) {
        if Self.springboardBlurFilter(of: springboardLayer) != nil {
            springboardLayer.setValue(blurRadius, forKeyPath: Self.springboardBlurRadiusKeyPath)
        }
        springboardTintLayer.opacity = tintOpacity
    }

    /// Takes the blur and the tint from what shows now to `end`.
    private func animateSpringboardCover(
        of springboardLayer: CALayer,
        to end: (blurRadius: CGFloat, tintOpacity: Float),
        duration: CFTimeInterval,
        timing: CAMediaTimingFunctionName
    ) {
        if Self.springboardBlurFilter(of: springboardLayer) != nil {
            let blur = CABasicAnimation(keyPath: Self.springboardBlurRadiusKeyPath)
            blur.fromValue = Self.currentBlurRadius(of: springboardLayer)
            blur.toValue = end.blurRadius
            blur.duration = duration
            blur.timingFunction = CAMediaTimingFunction(name: timing)
            springboardLayer.setValue(end.blurRadius, forKeyPath: Self.springboardBlurRadiusKeyPath)
            springboardLayer.add(blur, forKey: Self.blurAnimationKey)
        }
        fade(springboardTintLayer, to: end.tintOpacity, duration: duration, timing: timing)
    }

    /// A Gaussian blur at radius 0, named ``springboardBlurFilterName``; nil if the system has none.
    private static func makeSpringboardBlurFilter() -> CAFilter? {
        guard
            let filterType = QuartzCorePrivate.stringConstant(named: "kCAFilterGaussianBlur"),
            let filter = CAFilter(type: filterType),
            filter.inputKeys.contains("inputRadius")
        else { return nil }
        filter.setValue(springboardBlurFilterName, forKey: "name")
        filter.setValue(0, forKey: "inputRadius")
        return filter
    }

    private static func springboardBlurFilter(of layer: CALayer) -> NSObject? {
        (layer.filters ?? []).lazy
            .compactMap { $0 as? NSObject }
            .first { $0.value(forKey: "name") as? String == springboardBlurFilterName }
    }

    /// The blur radius the springboard layer shows now.
    private static func currentBlurRadius(of springboardLayer: CALayer) -> CGFloat {
        let radius = springboardBlurFilter(of: shown(springboardLayer))?.value(forKey: "inputRadius")
            ?? springboardBlurFilter(of: springboardLayer)?.value(forKey: "inputRadius")
        return (radius as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }
}

/// A folder icon zooming back from a closing iOS-style panel, as iOS zooms its folder icon down from the
/// panel's frame: its plate starts scaled per axis onto the panel's shape and springs home. In the coordinates
/// of the plate's superlayer, the jitter layer, the zoom at an instant with a fraction `remaining` of the spring
/// still to go maps a point `p` to `plateCenter + startOffset·remaining + scale·(p − plateCenter)`, with each
/// axis's scale `1 + (startScale − 1)·remaining`: it takes the plate onto the panel's shape as that shrinks.
@MainActor
final class SpringboardFolderIconZoom {
    /// The panel's shape over the plate, per axis, at the start.
    let startScale: CGSize
    /// From the plate's centre to the panel shape's, at the start.
    let startOffset: CGVector
    let plateCenter: CGPoint
    /// The layers the zoom stopped clipping, so the thumbnails can ride outside the grid; they clip again
    /// once it ends.
    var unclippedLayers: [CALayer] = []

    init(startScale: CGSize, startOffset: CGVector, plateCenter: CGPoint) {
        self.startScale = startScale
        self.startOffset = startOffset
        self.plateCenter = plateCenter
    }

    /// The transform that puts `plateLayer`, a sublayer of the jitter layer, where the zoom starts: its own
    /// transform, then the start's scale about its anchor and the move that makes that a scale about the
    /// plate's centre, carried onto the panel shape's centre.
    func startTransform(of plateLayer: CALayer) -> CATransform3D {
        let anchor = plateLayer.position
        let translation = CGVector(
            dx: startOffset.dx + (startScale.width - 1) * (anchor.x - plateCenter.x),
            dy: startOffset.dy + (startScale.height - 1) * (anchor.y - plateCenter.y)
        )
        let scaled = CATransform3DConcat(plateLayer.transform, CATransform3DMakeScale(startScale.width, startScale.height, 1))
        return CATransform3DConcat(scaled, CATransform3DMakeTranslation(translation.dx, translation.dy, 0))
    }

    /// Where something must lie, unzoomed, to show at `shownFrame` with a fraction `remaining` of the spring
    /// still to go; both in the jitter layer.
    func unzoomed(_ shownFrame: CGRect, remaining: CGFloat) -> CGRect {
        let scale = CGSize(width: 1 + (startScale.width - 1) * remaining, height: 1 + (startScale.height - 1) * remaining)
        let offset = CGVector(dx: startOffset.dx * remaining, dy: startOffset.dy * remaining)
        return CGRect(
            x: plateCenter.x + (shownFrame.minX - plateCenter.x - offset.dx) / scale.width,
            y: plateCenter.y + (shownFrame.minY - plateCenter.y - offset.dy) / scale.height,
            width: shownFrame.width / scale.width,
            height: shownFrame.height / scale.height
        )
    }
}
