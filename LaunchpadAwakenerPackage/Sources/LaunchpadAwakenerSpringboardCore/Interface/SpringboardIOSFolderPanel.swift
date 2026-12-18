import CoreGraphics
import CoreText
import Foundation
import LaunchpadAwakenerPrivateInterfaces
import QuartzCore

/// An open folder in the iOS style: an iPhone's 3 × 3 folder, sized from the main grid's cells (see
/// ``SpringboardIOSFolderMetrics``), its applications in display pages of nine (see
/// ``SpringboardFolderDisplayPages``).
///
/// Opening grows the panel out of the folder icon's plate on SpringBoard's folder spring, each axis by its
/// own amount, its corners with it (`SBHFolderOpenSettings`, iOS 27.2 `0x1C4CCB218`: mass 1, stiffness
/// 341.51, damping 36.96, linear). The shown page's icons grow out of the plate's mini cells into their
/// cells on the same spring. Behind it the main pages blur by 9 under a 25 % tint (the recipe
/// `folderExpandedBackgroundHome`), reaching it within 0.1 s, and neither shrink nor fade. The title, the
/// icons' titles and the page dots fade in 0.1 s later, over 0.25 s. A recording of the iOS 27.2 simulator
/// gave these timings: the panel settles in about 0.3 s and nothing changes after about 0.5 s, the spring's
/// settling duration.
///
/// Closing runs the same spring back to the plate from wherever it shows, but the panel crossfades into
/// the folder icon between 0.05 and 0.15 s, while the spring is still three quarters of the way; the
/// recording shows the panel back on the icon in about 0.15 s. The labels go within 0.1 s and the blur
/// and tint within 0.15 s, from the start. A close while it opens turns everything back from what shows.
/// With Reduce Motion the panel and the blur behind it only fade.
///
/// The panel is glass, a ``SpringboardGlassLayer`` in ``backgroundLayer`` whose shape rides the same spring as
/// ``maskLayer``, which clips the pages: the backdrop, the shape and the size's filter inputs move together.
/// Where the glass cannot be built it is macOS 15's blur with the panel's corners, moving the same way. The
/// glass has a backdrop group of its own, apart from the main pages' glass, which lies beneath it.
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

    // MARK: Layers

    private(set) var folder: LaunchpadFolder
    let folderMetrics: SpringboardIOSFolderMetrics
    let pages: SpringboardPagedGrids
    /// As large as the springboard layer and over it, so the metrics' frames hold in it unchanged.
    let folderLayer = CALayer()
    /// The panel's glass, as large as the folder layer; its shape is the panel's.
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
    let isNew: Bool

    var panelFrame: CGRect {
        folderMetrics.panelFrame
    }

    var rowCount: Int {
        SpringboardIOSFolderMetrics.rowCount
    }

    /// - Parameter pageIndex: The display page to show first.
    /// - Parameter isNew: Whether the folder was made moments before; one not stored yet always is.
    init(
        folder: LaunchpadFolder,
        metrics: SpringboardMetrics,
        scale: CGFloat,
        pageIndex: Int = 0,
        isNew: Bool = false,
        reducesMotion: Bool = SpringboardPreferences.reducesMotion,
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
        backgroundLayer = Self.makeBackgroundLayer(components: glassComponents)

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

    /// The panel's glass, in the system's appearance; macOS 15's blur with the same corners where it cannot
    /// be built.
    private static func makeBackgroundLayer(components: SpringboardGlassLayer.Components) -> SpringboardGlassLayer {
        SpringboardGlassLayer(appearance: .system, groupName: glassGroupName, components: components)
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
            // Where everything starts: the panel on the plate, the pictures on its mini cells, the titles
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
        CATransaction.commit()
    }

    // MARK: - Geometry

    private static var lanczosFilter: CALayerContentsFilter {
        QuartzCorePrivate.stringConstant(named: "kCAFilterLanczos").map(CALayerContentsFilter.init(rawValue:)) ?? .trilinear
    }

    /// `rect`, in `itemLayer`, in the folder layer, which lies over the springboard layer at rest.
    private func rectInFolder(_ rect: CGRect, of itemLayer: CALayer, springboardLayer: CALayer) -> CGRect {
        let rectInSpringboard = itemLayer.convert(rect, to: springboardLayer)
        let springboardOrigin = CGPoint(
            x: springboardLayer.position.x - springboardLayer.bounds.width * springboardLayer.anchorPoint.x,
            y: springboardLayer.position.y - springboardLayer.bounds.height * springboardLayer.anchorPoint.y
        )
        return rectInSpringboard.offsetBy(dx: springboardOrigin.x - folderLayer.frame.minX, dy: springboardOrigin.y - folderLayer.frame.minY)
    }

    /// Where each icon's picture and title go while the panel is shut, in its jitter layer: the picture on
    /// its mini cell of the plate `plateFrame` (in the folder layer), the title centred under it, as 15's
    /// `_minimizeItemLayers` put it. A display page has at most nine icons, one to a mini cell.
    private func minimizedFrames(of itemLayers: [SpringboardItemLayer], onPlate plateFrame: CGRect) -> [(icon: CGRect, label: CGRect)] {
        let thumbnailFrames = SpringboardIOSFolderMetrics.thumbnailFrames(inPlate: plateFrame)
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
