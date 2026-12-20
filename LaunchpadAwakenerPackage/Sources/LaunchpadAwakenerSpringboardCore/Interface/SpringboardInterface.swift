import CoreGraphics
import CoreText
import Foundation
import ObjectiveC
import OSToolbox
import QuartzCore

/// The main interface — pages, page dots, search, folders — and what input does to it; macOS 15's
/// `ECSBSpringboard` and `ECSBLayer`, with the behaviour of `Springboard` and `ECSBPager`.
///
/// Points handed in are in the container layer: the full screen, origin at the bottom left, y up — the
/// convention every frame in ``SpringboardMetrics`` uses.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "SpringboardInterface")
@MainActor
final class SpringboardInterface {
    enum Action {
        case none
        case dismiss(reason: String)
        /// Launch, starting the launch animation from `iconFrame` (in the container) with `iconImage`.
        case launch(LaunchpadApplication, iconFrame: CGRect, iconImage: Any?)
    }

    /// Where a press happened: the main pages, or the open folder's.
    enum GridContext {
        case main
        case folder
    }

    /// How long the typed search waits for the next key before searching (`-[ECSBLayer observeValueForKeyPath:…]`).
    private static let searchDelay: Duration = .milliseconds(150)

    let containerLayer = CALayer()
    private(set) var layout: LaunchpadLayout
    let metrics: SpringboardMetrics
    /// The style this showing was opened with: read once per showing, so switching it while the
    /// springboard shows changes only the next one.
    let style: SpringboardStyle
    /// The iOS opening animation's numbers for this showing, read once like ``style``.
    let flyInConfiguration: SpringboardFlyIn.Configuration
    let scale: CGFloat
    /// Stores an edit; the new layout comes back through ``replaceLayout(_:)``.
    let applyEdit: (LaunchpadEdit) -> Void
    let springboardLayer = CALayer()
    /// Glass over whatever is behind the window, where 15 had the blurred wallpaper; nil off screen.
    private(set) var background: SpringboardBackground?
    let mainPages: SpringboardPagedGrids
    /// The glass capsule with the glass option on, macOS 15's textured field with it off.
    let searchFieldLayer: SpringboardSearchFieldLayer
    private let noResultsLayer = SpringboardNoResultsLayer()

    private var pageIndexBeforeSearch = 0
    private var selectedItemIndex: Int?
    /// The layer showing the selection, which may sit on a page no longer in front.
    private weak var selectedItemLayer: SpringboardItemLayer?
    /// What is typed in the search field, with its selection and undo history.
    private var searchEditor = SpringboardFieldEditor(editing: SpringboardTextEditing(selectingAllOf: ""))
    private var searchText: String {
        searchEditor.text
    }
    /// What the search field holds, its selection included.
    var searchFieldEditing: SpringboardTextEditing {
        searchEditor.editing
    }
    private(set) var isShowingSearchResults = false
    private var searchTask: Task<Void, Never>?
    /// The search field as the text input helper hosts it, for input methods. While it is hosted, the keys
    /// the field takes and the clicks in it go there, and its text comes back here; otherwise, or when the
    /// helper is not there, the field is edited here.
    private(set) var remoteSearchField: (any SpringboardHostedTextField)?
    /// The open folder's name as the helper hosts it while it is renamed. The helper hosts one field at a
    /// time; renaming never overlaps typing a search.
    private var remoteRenameField: (any SpringboardHostedTextField)?
    /// Where a rectangle of the container lies on screen: its top-left corner, from the top left of the
    /// main display, which the helper places its field at for input methods' candidate windows. Set by the
    /// controller, which knows the display; without it no field is hosted.
    var screenTopLeft: ((CGRect) -> CGPoint)?
    /// Set once the springboard starts to go: no field is hosted again.
    private var isGoing = false
    /// Whether the exit animation is playing: an entrance then starts from where it has got to.
    private var isExiting = false
    /// Bumped by every entrance and exit, so an exit turned round does not finish hiding.
    private var showingGeneration = 0
    /// Runs `finish` `delay` seconds after the iOS style's exit starts; tests replace it to run it themselves.
    var scheduleExitFinish: (_ delay: CFTimeInterval, _ finish: @escaping @MainActor () -> Void) -> Void = { delay, finish in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                finish()
            }
        }
    }

    /// The open folder's panel: macOS 15's full-width one, or with the iOS folders option the 3 × 3 one.
    private(set) var folderPanel: (any SpringboardOpenFolder)? {
        didSet { reportFolderOpenness() }
    }
    /// True while a folder opens or closes; input and layout changes wait.
    private(set) var isAnimatingFolder = false
    /// True while a folder's panel opens, until it has opened or starts to close. A press outside it or
    /// Escape closes it meanwhile, as 15's did.
    private var isOpeningFolder = false
    /// True from the moment a folder starts to close until its panel is gone.
    private var isClosingFolder = false {
        didSet { reportFolderOpenness() }
    }
    /// Whether a folder is open: from the moment its panel starts to open until the moment it starts to
    /// close. macOS 15 kept the Dock out of the way for exactly that long; see ``SpringboardDockVisibility``.
    var isFolderOpen: Bool {
        folderPanel != nil && !isClosingFolder
    }
    /// Called whenever ``isFolderOpen`` changes; set by the controller, which tells the host.
    var folderOpennessDidChange: (@MainActor () -> Void)?
    /// Whether text is being edited, as macOS 15's `-[ECSBSpringboard activeTextInputLayer]` (15.5 `0x1000F286C`)
    /// had it: the search field has the focus or text in it, or a folder's name is being edited.
    var isEditingText: Bool {
        searchFieldLayer.hasFocus || !searchText.isEmpty || renaming != nil
    }
    private var reportedFolderOpenness = false
    /// The open folder's name while it is being renamed, with the selection.
    private var renaming: SpringboardFieldEditor?
    /// The latest stored layout, waiting until nothing it would disturb is moving.
    private(set) var pendingLayout: LaunchpadLayout?
    /// The main page as a drag that ended in a folder left it — its icons with a gap where the dragged one
    /// was — kept until 250 ms after that folder closes, when the gap closes (`Pager_hideGroupAfter250ms`,
    /// 15.5 `0x100058B88`). Until then the main pages are not rebuilt.
    var mainPagePlaceholder: (pageIndex: Int, arrangedLayers: [SpringboardItemLayer?])?

    private enum PointerTracking {
        case none
        case icon(context: GridContext, pageIndex: Int, itemIndex: Int, itemLayer: SpringboardItemLayer, startLocation: CGPoint, startTimestamp: UInt64)
        case background(context: GridContext, startLocation: CGPoint, startScrollValue: CGFloat, startTimestamp: UInt64, isDragging: Bool)
        case pagerIndicator(context: GridContext, pageIndex: Int)
        case clearButton
        /// A press in the search field, which drags out a selection as in the rename field.
        case searchField(doubleClickedWord: Range<Int>?)
        case folderTitle
        /// A press outside the folder that shows or opens; the release closes it, wherever it comes.
        case outsideFolder
        /// A press in the rename field, which drags out a selection: by character, or by word from
        /// `doubleClickedWord` after a double-click.
        case titleEditor(doubleClickedWord: Range<Int>?)
        /// A press on a close box in jiggle mode; releasing on it asks to delete the application.
        case closeBox(itemLayer: SpringboardItemLayer, context: GridContext)
    }

    private var pointerTracking: PointerTracking = .none
    /// The confirmation asked before deleting an application; while it is asked it takes all input.
    var deletionQuestion: SpringboardDeletionQuestion?
    /// Makes the popover another process shows for a deletion: the host's, replaced in tests.
    var makeHostedDeletionConfirmation: (SpringboardHostedDeletionConfirmationConfiguration) -> (any SpringboardHostedDeletionConfirmation)? = { configuration in
        SpringboardHostSystem.host.makeHostedDeletionConfirmation(configuration: configuration)
    }
    /// What the Dock's uninstaller answered for each bundle path, asked once per showing.
    var deletabilityByBundlePath: [String: Bool] = [:]
    /// Set while an icon is being dragged; see `SpringboardInterface+Dragging.swift`.
    var dragSession: SpringboardDragSession?
    /// The Dock as a place to drop a dragged icon: the host's, replaced in tests. Asked once per drag.
    var resolveDockDropTarget: () -> (any SpringboardDockDropTarget)? = {
        SpringboardHostSystem.host.dockDropTarget
    }
    /// What deletes applications: the host's, replaced in tests.
    var resolveApplicationUninstaller: () -> (any SpringboardApplicationUninstaller)? = {
        SpringboardHostSystem.host.applicationUninstaller
    }

    /// Fires once a press on an icon has been held long enough to switch jiggle mode.
    private var longPressTask: Task<Void, Never>?
    /// The icon whose long press switched jiggle mode; its release neither launches nor opens.
    private var longPressedItemLayer: SpringboardItemLayer?
    private var optionKeyJiggle = SpringboardOptionKeyJiggle()

    /// The host's badge source while this showing has it started; see ``startBadges(from:)``.
    private var badgeSource: (any SpringboardBadgeSource)?
    /// The showing that started the host's badge source last, and so stops it. A springboard torn down after
    /// another took the source over leaves it running for that one.
    private static weak var badgeSourceOwner: SpringboardInterface?
    /// Whether a showing has the host's badge source started and not yet torn down.
    static var isBadgeSourceStarted: Bool {
        badgeSourceOwner != nil
    }
    /// Every badge the source has reported, merged as the Dock merges a tile's.
    private(set) var badgeLabels = BadgeLabelStore()
    /// Where the icons come from: the shared provider, replaced in tests.
    let iconProvider: SpringboardIconProvider
    /// Keeps the live icons up to date while this showing is on screen; see
    /// ``startLiveIcons(notificationCenter:iconAppearanceNotificationCenter:clockPreferences:)``.
    private(set) var liveIcons: SpringboardLiveIcons?

    /// The pages in front: the open folder's, or the main ones. Jiggle mode is theirs, as 15's
    /// `-[ECSBPager setDeleting:]` gave it to the shown folder rather than the main pages.
    var frontPages: SpringboardPagedGrids {
        folderPanel?.pages ?? mainPages
    }

    /// - Parameters:
    ///   - style: Which of the four iOS options are on, as read when the showing opened; none is macOS 15's
    ///     Launchpad.
    ///   - flyInConfiguration: The iOS opening animation's numbers, as read when the showing opened.
    ///   - backgroundStyle: What goes behind the pages; nil for nothing. The Dock's glass may only be asked
    ///     for once the Dock is up, so the off-screen self-check goes without.
    ///   - wallpaperImage: The wallpaper as captured on opening, for the wallpaper style; nil falls back to
    ///     15's own gradient.
    ///   - position: Where to open: the page, and the folder open over it, that the last showing was left on.
    ///   - iconProvider: Where the icons come from; tests give their own.
    init(
        layout: LaunchpadLayout,
        metrics: SpringboardMetrics,
        scale: CGFloat,
        rootLayer: CALayer,
        style: SpringboardStyle = .launchpad15,
        flyInConfiguration: SpringboardFlyIn.Configuration = .standard,
        backgroundStyle: SpringboardBackground.Style? = .wallpaper,
        wallpaperImage: CGImage? = nil,
        position: SpringboardPosition = .firstPage,
        iconProvider: SpringboardIconProvider = .shared,
        applyEdit: @escaping (LaunchpadEdit) -> Void
    ) {
        self.layout = layout
        self.iconProvider = iconProvider
        self.metrics = metrics
        self.style = style
        self.flyInConfiguration = flyInConfiguration
        self.scale = scale
        searchFieldLayer = style.contains(.glass) ? SpringboardSearchCapsuleLayer(glassAppearance: .system) : SpringboardSearchFieldLayer()
        self.applyEdit = applyEdit
        mainPages = SpringboardPagedGrids(
            metrics: metrics,
            scale: scale,
            folderStyle: style,
            pageStride: metrics.springboardFrame.width,
            pageFrame: { metrics.pageFrame(at: $0) }
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The screen, not the root layer's bounds: the Dock's window has not sized its root layer yet, and
        // anything sized from it — the background — comes out empty.
        containerLayer.frame = CGRect(origin: .zero, size: metrics.input.screenSize)
        // Keep y up inside, whatever the window's root layer does.
        containerLayer.isGeometryFlipped = rootLayer.contentsAreFlipped()
        if backgroundStyle == .glass {
            // Fading as a group would draw everything off screen, where the glass has nothing behind it;
            // the Command-Tab switcher turns both off for its glass too.
            containerLayer.allowsGroupOpacity = false
            containerLayer.setValue(false, forKey: "allowsGroupBlending")
        }

        if let backgroundStyle {
            let background = SpringboardBackground(style: backgroundStyle, frame: containerLayer.bounds, scale: scale, wallpaperImage: wallpaperImage)
            containerLayer.addSublayer(background.layer)
            self.background = background
        }

        springboardLayer.frame = metrics.springboardFrame
        springboardLayer.masksToBounds = false
        mainPages.scrollLayer.frame = metrics.scrollFrame
        mainPages.pagerControlLayer.frame = metrics.pagerControlFrame
        searchFieldLayer.frame = Self.searchFieldLayerFrame(style: style, metrics: metrics)
        searchFieldLayer.configure(scale: scale)
        noResultsLayer.layout(in: metrics.pageFrame(at: 0).offsetBy(dx: metrics.scrollFrame.minX, dy: metrics.scrollFrame.minY), scale: scale)

        springboardLayer.addSublayer(noResultsLayer)
        springboardLayer.addSublayer(mainPages.scrollLayer)
        springboardLayer.addSublayer(mainPages.pagerControlLayer)
        springboardLayer.addSublayer(searchFieldLayer)
        containerLayer.addSublayer(springboardLayer)
        rootLayer.addSublayer(containerLayer)
        CATransaction.commit()

        mainPages.currentPageDidChange = { [weak self] in
            self?.select(itemAt: nil)
        }
        mainPages.itemLayerWillJiggle = { [weak self] itemLayer in
            self?.prepareCloseBox(for: itemLayer)
        }
        restore(position)
    }

    // MARK: - Position

    /// Where the springboard stands now, for the next showing to open there. Search results count as the
    /// page they replaced, since 15 cleared the search once it had hidden and went back to that page
    /// (`-[ECSBSpringboard clearFilteredItems]`, 15.5 `0x1000F2B9C`). A folder already closing, or one a
    /// drag made that is not stored yet, counts as closed.
    var position: SpringboardPosition {
        let mainPageIndex = isShowingSearchResults ? pageIndexBeforeSearch : mainPages.currentPageIndex
        guard let folderPanel, !isClosingFolder, !folderPanel.folder.isUnsaved else {
            return SpringboardPosition(mainPageIndex: mainPageIndex)
        }
        return SpringboardPosition(
            mainPageIndex: mainPageIndex,
            openFolder: SpringboardPosition.OpenFolder(identifier: folderPanel.folder.identifier, pageIndex: folderPanel.pages.currentPageIndex, pageStyle: style)
        )
    }

    /// Shows the page `position` names and opens its folder over it, all without animation, so that the
    /// entrance plays on whichever is in front.
    private func restore(_ position: SpringboardPosition) {
        let resolution = position.resolved(in: layout, style: style)
        showMainPages(pageIndex: resolution.mainPageIndex)
        guard let folder = resolution.folder, let folderItemLayer = folderItemLayer(of: folder) else { return }
        let restoredFolderPanel = makeFolderPanel(for: folder, pageIndex: resolution.folderPageIndex)
        folderPanel = restoredFolderPanel
        restoredFolderPanel.showOpen(over: folderItemLayer, springboardLayer: springboardLayer, containerLayer: containerLayer)
    }

    // MARK: - Showing and hiding

    /// Whether the main pages show while the springboard does: macOS 15's folder panel fades them out, the
    /// iOS one leaves them in sight behind it.
    private var showsMainPages: Bool {
        folderPanel?.hidesMainPages != true
    }

    /// Whether the icons of the page in front fly in and out and spread with a pinch: with the iOS opening
    /// animation, unless an open folder hides them or Reduce Motion is on.
    private func fliesMainPages(reducesMotion: Bool) -> Bool {
        style.contains(.iOSOpeningAnimation) && showsMainPages && !reducesMotion
    }

    /// What grows and shrinks from 1.05 as the springboard appears, each about its own centre: an open
    /// folder, and the pages as well where they show and the iOS opening animation does not fly them instead.
    private var scalingLayers: [CALayer] {
        var layers: [CALayer] = []
        if let folderPanel {
            layers.append(folderPanel.folderLayer)
        }
        if showsMainPages, !style.contains(.iOSOpeningAnimation) {
            layers.append(springboardLayer)
        }
        return layers
    }

    /// Sets how far shown the springboard is, without animation; a pinch drives it frame by frame. The
    /// whole thing fades with it. Without the iOS opening animation the pages shrink from 1.05 to their size
    /// as well, as 15's did (`-[LPSpringboard _animateToVisibility:]`, 15.5 `0x1000B209C`). With it the
    /// visibility is the spread instead: the icons of the page in front come in from farther out — 0.7 of
    /// their distance as standard — and the page clears from a blur of 10 and fades in by its square, as
    /// flying out has them under ``flyInConfiguration``, but with no depth (see ``SpringboardFlyIn``). An open folder still shrinks from 1.05 either way; macOS 15's panel hides
    /// the pages, which then neither spread nor shrink. With Reduce Motion everything only fades.
    func setVisibility(_ visibility: Double, reducesMotion: Bool = SpringboardPreferences.reducesMotion) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.opacity = Float(min(max(visibility, 0), 1))
        if !reducesMotion {
            let gridScale = SpringboardPinch.gridScale(forVisibility: visibility)
            for scaledLayer in scalingLayers {
                scaledLayer.transform = CATransform3DMakeScale(gridScale, gridScale, 1)
            }
            if fliesMainPages(reducesMotion: reducesMotion), let pageGrid = mainPages.currentPageGrid, let iconAreaLayer = pageGrid.itemLayers.first?.superlayer {
                SpringboardFlyIn.setSpread(
                    CGFloat(visibility),
                    of: pageGrid.itemLayers,
                    in: iconAreaLayer,
                    page: pageGrid.gridLayer,
                    screenSize: metrics.input.screenSize,
                    configuration: flyInConfiguration
                )
            }
        }
        CATransaction.commit()
    }

    /// Plays the entrance from hidden, or from wherever an exit still playing has got to. 15's: fade in
    /// while the pages shrink from 1.05, ease-in (`-[Springboard performEnterAnimation:]`, `0x10002E1C8`).
    /// The iOS opening animation fades in the same way, but instead of shrinking the pages flies the icons of
    /// the page in front in from around the screen (see ``SpringboardFlyIn``). A folder reopened over them
    /// shrinks from 1.05 as in 15 either way; behind macOS 15's panel the pages are hidden, so nothing flies.
    /// With Reduce Motion everything only fades.
    func animateEntrance(duration: CFTimeInterval, reducesMotion: Bool = SpringboardPreferences.reducesMotion) {
        // Turning an exit round, everything goes back from where it shows now; from hidden, it starts hidden.
        let turnsExitRound = isExiting
        isExiting = false
        showingGeneration += 1
        if !turnsExitRound {
            setVisibility(0, reducesMotion: reducesMotion)
        }
        let fliesIn = fliesMainPages(reducesMotion: reducesMotion)
        // The icons fly in place of the pages shrinking; an open folder over them still shrinks.
        let scaledLayers = scalingLayers
        if fliesIn, folderPanel == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            springboardLayer.transform = CATransform3DIdentity
            CATransaction.commit()
        }
        // Every layer here is new: the start has to be committed before anything animates from it.
        CATransaction.flush()
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeIn))
        containerLayer.opacity = 1
        for scaledLayer in scaledLayers {
            scaledLayer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
        if fliesIn, let pageGrid = mainPages.currentPageGrid, let iconAreaLayer = pageGrid.itemLayers.first?.superlayer {
            SpringboardFlyIn.animate(
                .entering,
                of: pageGrid.itemLayers,
                in: iconAreaLayer,
                page: pageGrid.gridLayer,
                screenSize: metrics.input.screenSize,
                fromCurrentState: turnsExitRound,
                configuration: flyInConfiguration
            )
        }
    }

    /// Plays the exit, then calls `completion` unless an entrance has turned it round meanwhile. 15's: fade
    /// out while the pages grow to 1.05, ease-out (`-[Springboard performExitAnimation:]`, `0x1000303C4`).
    /// The iOS opening animation fades out the same way, but instead of growing the pages flies the icons of
    /// the page in front out from wherever they are (see ``SpringboardFlyIn``). An open folder over them grows
    /// to 1.05 either way; behind macOS 15's panel the pages are hidden, so nothing flies. It finishes when
    /// the fade ends, as 15's does: the springs still settling by then no longer show, and an invisible
    /// window over the whole screen would only swallow clicks. With Reduce Motion everything only fades.
    func animateExit(
        duration: CFTimeInterval,
        reducesMotion: Bool = SpringboardPreferences.reducesMotion,
        completion: @escaping @MainActor () -> Void
    ) {
        isExiting = true
        showingGeneration += 1
        let exitGeneration = showingGeneration
        let finish: @MainActor () -> Void = { [weak self] in
            if let self, self.showingGeneration != exitGeneration { return }
            completion()
        }
        let fliesOut = fliesMainPages(reducesMotion: reducesMotion)
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        if !fliesOut {
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated {
                    finish()
                }
            }
        }
        if !reducesMotion {
            // The icons fly out in place of the pages growing; an open folder over them still grows.
            for scaledLayer in scalingLayers {
                scaledLayer.transform = CATransform3DMakeScale(1.05, 1.05, 1)
            }
        }
        containerLayer.opacity = 0
        CATransaction.commit()
        guard fliesOut else { return }

        if let pageGrid = mainPages.currentPageGrid, let iconAreaLayer = pageGrid.itemLayers.first?.superlayer {
            SpringboardFlyIn.animate(
                .exiting,
                of: pageGrid.itemLayers,
                in: iconAreaLayer,
                page: pageGrid.gridLayer,
                screenSize: metrics.input.screenSize,
                fromCurrentState: true,
                configuration: flyInConfiguration
            )
        }
        scheduleExitFinish(duration, finish)
    }

    /// Ends whatever is in progress as the springboard starts to go: a drag is cancelled, a new name
    /// is kept, a pending search is dropped.
    func prepareForHiding() {
        isGoing = true
        // 15 took the deletion confirmation down as Launchpad started to go, as if Cancel had been pressed
        // (`-[Springboard setVisible:slow:forGaming:reason:]`, 15.5 `0x100091764`).
        answerDeletionPanel(.cancel)
        if let dragSession {
            // Under the springboard, the dragged icon goes with everything else.
            bringDraggedIconIntoSpringboard()
            if dragSession.isLeavingSearch {
                // Going now: a search result still on its way out of the search fades out with everything
                // else where it is, and the next showing opens on the page shown before the search, as
                // `position` counts it.
                dragSession.isLeavingSearch = false
                dragSession.isEnding = true
                finishDrag()
            } else {
                cancelDrag()
            }
        }
        commitRenaming()
        // Composing text is committed, and the helper lets its field go.
        endRemoteSearchField()
        commitInputMethodComposition()
        searchTask?.cancel()
        cancelLongPress()
    }

    func tearDown() {
        stopBadges()
        liveIcons?.stop()
        liveIcons = nil
        for itemLayer in shownItemLayers {
            itemLayer.removeClockSecondHand()
        }
        // A popover another process shows would outlive the springboard.
        answerDeletionPanel(.cancel)
        searchTask?.cancel()
        cancelLongPress()
        mainPages.tearDown()
        folderPanel?.pages.tearDown()
        dragSession?.cancelTimers()
        // A gap the Dock holds open, or the window above it, would outlive the springboard.
        dragSession?.itemLayer.removeFromSuperlayer()
        dragSession?.endDockInteraction()
        containerLayer.removeFromSuperlayer()
    }

    var pageCount: Int {
        mainPages.pageGrids.count
    }

    /// Whether nothing is in motion that a new layout would disturb.
    var isIdle: Bool {
        dragSession == nil && !isAnimatingFolder
    }

    // MARK: - Pages

    func showMainPages(pageIndex: Int) {
        mainPages.showPages(layout.pages.map(\.items), rowCount: metrics.input.rowCount, pageIndex: pageIndex) { [weak self] itemLayer in
            self?.putIcons(in: itemLayer)
        }
        isShowingSearchResults = false
        select(itemAt: nil)
    }

    func putIcons(in itemLayer: SpringboardItemLayer) {
        guard let item = itemLayer.item else { return }
        // Before the thumbnails: the glass option decides the folder's plate. The grid already made the item
        // layer in this style; this covers one made elsewhere.
        itemLayer.folderStyle = style
        switch item {
        case .application(let application):
            itemLayer.setApplicationIcon(icon(for: application, side: metrics.iconSide))
            putClockSecondHand(in: itemLayer, for: application)
        case .folder(let folder):
            let thumbnailSide = SpringboardItemLayer.thumbnailSide(forIconSide: metrics.iconSide)
            itemLayer.setFolderThumbnails((folder.pages.first?.applications ?? []).map { icon(for: $0, side: thumbnailSide) })
        }
        putBadge(in: itemLayer)
    }

    private func icon(for application: LaunchpadApplication, side: CGFloat) -> CGImage? {
        if let bundleURL = application.bundleURL, let icon = iconProvider.icon(forApplicationAt: bundleURL, bundleIdentifier: application.bundleIdentifier, pointSide: side, scale: scale) {
            return icon
        }
        return SpringboardIconProvider.legacyIcon(from: application.legacyIconPNGData)
    }

    /// With the iOS badges option the Clock sweeps a second hand of its own over its picture, from the current
    /// second; each time the Clock's icon is put — each minute, and after a clock, time zone or appearance change —
    /// the sweep starts anew from the time then, and its colour follows the icon style. Every other icon, and the
    /// Clock without the option, has none.
    private func putClockSecondHand(in itemLayer: SpringboardItemLayer, for application: LaunchpadApplication) {
        guard style.contains(.iOSBadges), LiveIconRenderer.kind(forBundleIdentifier: application.bundleIdentifier) == .clock else {
            itemLayer.removeClockSecondHand()
            return
        }
        itemLayer.showClockSecondHand(appearance: iconProvider.badgeAppearance, sweepingFrom: Date())
    }

    /// Puts a newly rendered icon into every item that shows it.
    func iconDidBecomeAvailable(forApplicationAt bundleURL: URL) {
        putIcons(inItemsShowing: { $0.bundleURL == bundleURL })
    }

    /// Puts the icons again into every item showing an application `isShown` picks: the application itself, or a
    /// folder with it among the thumbnails of its first page — on the pages, in the open folder, being dragged or
    /// waiting in the gap a drag left.
    private func putIcons(inItemsShowing isShown: (LaunchpadApplication) -> Bool) {
        for itemLayer in shownItemLayers {
            switch itemLayer.item {
            case .application(let application) where isShown(application):
                putIcons(in: itemLayer)
            case .folder(let folder) where (folder.pages.first?.applications ?? []).contains(where: isShown):
                putIcons(in: itemLayer)
            default:
                break
            }
        }
    }

    // MARK: - Live icons

    /// Keeps the live icons — the Calendar's day, the Clock's time — up to date while this showing is on screen:
    /// each minute (each second while the Clock's second hand shows), and whenever the day, the clock, the time
    /// zone or the language changes, they are asked for again, and whatever has changed is rendered anew. A new icon
    /// appearance redraws every icon in it. ``tearDown()`` stops it.
    ///
    /// - Parameter clockPreferences: Where the Clock's second-hand preference is read, without the iOS badges option
    ///   only.
    func startLiveIcons(
        notificationCenter: NotificationCenter = .default,
        iconAppearanceNotificationCenter: NotificationCenter = SpringboardLiveIcons.systemIconAppearanceNotificationCenter,
        clockPreferences: UserDefaults? = SpringboardPreferences.clockPreferences
    ) {
        liveIcons?.stop()
        let style = style
        let showsSecondHand = {
            clockPreferences.map { SpringboardPreferences.showsClockSecondHand(style: style, in: $0) } ?? false
        }
        let newLiveIcons = SpringboardLiveIcons(
            notificationCenter: notificationCenter,
            iconAppearanceNotificationCenter: iconAppearanceNotificationCenter,
            showsSecondHand: showsSecondHand
        ) { [weak self] change in
            self?.refreshLiveIcons(after: change, showsSecondHand: showsSecondHand())
        }
        liveIcons = newLiveIcons
        newLiveIcons.start()
        // The icons put so far may not show the second hand the preference asks for.
        refreshLiveIcons(after: .time, showsSecondHand: showsSecondHand())
    }

    private func refreshLiveIcons(after change: SpringboardLiveIcons.Change, showsSecondHand: Bool) {
        iconProvider.clockShowsSecondHand = showsSecondHand
        switch change {
        case .time:
            putIcons(inItemsShowing: { LiveIconRenderer.kind(forBundleIdentifier: $0.bundleIdentifier) != nil })
        case .iconAppearance:
            iconProvider.iconAppearanceDidChange()
            putIcons(inItemsShowing: { _ in true })
        }
    }

    /// Takes the layout as stored after an edit or a reconciliation. Waits while something is moving; while
    /// the main page keeps a drag's gap, only the open folder takes it.
    func replaceLayout(_ newLayout: LaunchpadLayout) {
        guard isIdle else {
            pendingLayout = newLayout
            return
        }
        if mainPagePlaceholder != nil {
            pendingLayout = newLayout
            updateOpenFolder(from: newLayout)
            return
        }
        pendingLayout = nil
        guard newLayout != layout else { return }
        layout = newLayout
        if isShowingSearchResults {
            showSearchResults()
        } else {
            showMainPages(pageIndex: mainPages.currentPageIndex)
        }
        updateOpenFolder(from: newLayout)
    }

    /// Gives the open folder its stored state; closes it if the folder is gone.
    private func updateOpenFolder(from newLayout: LaunchpadLayout) {
        guard let folderPanel else { return }
        guard let updatedFolder = storedFolder(for: folderPanel.folder, in: newLayout) else {
            // Not stored yet: the drop that makes it is still to come.
            guard !folderPanel.folder.isUnsaved else { return }
            // The folder is gone — emptied or dissolved by the edit.
            folderPanel.removeAtOnce(springboardLayer: springboardLayer)
            folderPanel.pages.tearDown()
            self.folderPanel = nil
            // Nothing will close for the gap to wait for.
            closeMainPagePlaceholderNow()
            return
        }
        folderPanel.update(with: updatedFolder) { [weak self] itemLayer in
            self?.putIcons(in: itemLayer)
        }
        hideFolderIcon(of: updatedFolder)
    }

    /// `folder` as stored in `newLayout`. A folder still unsaved is found by its first application,
    /// the one the folder was made around.
    func storedFolder(for folder: LaunchpadFolder, in newLayout: LaunchpadLayout) -> LaunchpadFolder? {
        if let sameFolder = newLayout.folders.first(where: { $0.identifier == folder.identifier }) {
            return sameFolder
        }
        guard folder.isUnsaved, let firstApplication = folder.applications.first else { return nil }
        return newLayout.folders.first { storedFolder in
            storedFolder.applications.contains { $0.identifier == firstApplication.identifier }
        }
    }

    func applyPendingLayoutIfIdle() {
        if let pendingLayout, isIdle {
            replaceLayout(pendingLayout)
        }
    }

    /// The main page's icon of `folder`; for a folder made by dragging, the icon it was made in, until the
    /// main page is rebuilt.
    func folderItemLayer(of folder: LaunchpadFolder) -> SpringboardItemLayer? {
        mainPages.itemLayers.first { $0.item?.identifier == folder.identifier }
            ?? mainPages.itemLayers.first { $0.item?.identifier == .unsavedFolder }
    }

    func hideFolderIcon(of folder: LaunchpadFolder) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderItemLayer(of: folder)?.opacity = 0
        CATransaction.commit()
    }

    func pages(for context: GridContext) -> SpringboardPagedGrids {
        switch context {
        case .main: mainPages
        case .folder: folderPanel?.pages ?? mainPages
        }
    }

    // MARK: - Badges

    /// Starts `source` reporting the badges to this showing, as the springboard shows; ``tearDown()`` stops it.
    /// Nil shows no badges.
    func startBadges(from source: (any SpringboardBadgeSource)?) {
        guard let source else { return }
        badgeSource = source
        Self.badgeSourceOwner = self
        source.start { [weak self] update in
            self?.applyBadgeUpdate(update)
        }
    }

    private func stopBadges() {
        guard let badgeSource else { return }
        self.badgeSource = nil
        guard Self.badgeSourceOwner === self else { return }
        Self.badgeSourceOwner = nil
        badgeSource.stop()
    }

    /// Takes an update from the badge source and gives a new badge to every icon it changed: the applications it
    /// names, wherever they show, and the folders holding them.
    ///
    /// With the iOS badges option a change pops its badges in and out; a source's whole report — which every source sends as it
    /// starts, as a showing opens — does not, so that the badges already there appear with their icons.
    func applyBadgeUpdate(_ update: BadgeLabelUpdate) {
        let changedBundleIdentifiers = badgeLabels.apply(update)
        guard !changedBundleIdentifiers.isEmpty else { return }
        let isWholeReport = update.changes.contains { change in
            if case .replaceAll = change { true } else { false }
        }
        for itemLayer in shownItemLayers {
            switch itemLayer.item {
            case .application(let application) where changedBundleIdentifiers.contains(application.bundleIdentifier.lowercased()):
                putBadge(in: itemLayer, animated: !isWholeReport)
            case .folder(let folder) where folder.applications.contains(where: { changedBundleIdentifiers.contains($0.bundleIdentifier.lowercased()) }):
                putBadge(in: itemLayer, animated: !isWholeReport)
            default:
                break
            }
        }
    }

    /// Every icon on screen, each once: the main pages', the open folder's, and one being dragged or waiting in
    /// the gap a drag left.
    private var shownItemLayers: [SpringboardItemLayer] {
        var itemLayers = mainPages.itemLayers + (folderPanel?.pages.itemLayers ?? [])
        if let draggedItemLayer = dragSession?.itemLayer {
            itemLayers.append(draggedItemLayer)
        }
        itemLayers += mainPagePlaceholder?.arrangedLayers.compactMap { $0 } ?? []
        var seenItemLayers: Set<ObjectIdentifier> = []
        return itemLayers.filter { seenItemLayers.insert(ObjectIdentifier($0)).inserted }
    }

    /// An application's badge as the Dock writes it, or a folder's: the sum of its applications' numeric badges, on
    /// every page — plain, as 15's `-[LPGroup _recalculateStatusLabel]` (15.5 `0x10000EE18`) wrote it, or with the
    /// current locale's grouping separators with the iOS badges option, as iOS writes it. With that option a badge
    /// the source has just changed is `animated`; one put as the icon is filled in, or from a whole report, is not.
    /// The option alone decides, in an open folder of either kind as on the main pages.
    private func putBadge(in itemLayer: SpringboardItemLayer, animated: Bool = false) {
        let label: String? = switch itemLayer.item {
        case .application(let application):
            badgeLabels.displayLabel(forBundleIdentifier: application.bundleIdentifier)
        case .folder(let folder):
            if style.contains(.iOSBadges) {
                badgeLabels.folderLabel(forBundleIdentifiers: folder.applications.map(\.bundleIdentifier))
            } else {
                badgeLabels.folderCount(forBundleIdentifiers: folder.applications.map(\.bundleIdentifier)).map { String($0) }
            }
        case nil:
            nil
        }
        itemLayer.setStatusLabel(label, style: style, appearance: iconProvider.badgeAppearance, animated: animated)
    }

    /// How many icons on the main pages show a badge, and the first few of their titles with the badge.
    var badgeSummary: String {
        let badgedItemLayers = mainPages.itemLayers.filter { $0.statusLabel != nil }
        let examples = badgedItemLayers.prefix(5).map { itemLayer in
            "\(itemLayer.item?.title ?? "?") \(itemLayer.statusLabel ?? "")"
        }
        return "\(badgedItemLayers.count) of \(mainPages.itemLayers.count) item(s) show a badge" + (examples.isEmpty ? "" : ": " + examples.joined(separator: ", "))
    }

    // MARK: - Selection

    /// Selects an item on the page in front, an open folder's or the main one's; nil selects nothing.
    private func select(itemAt itemIndex: Int?) {
        selectedItemLayer?.isSelected = false
        selectedItemLayer = nil
        selectedItemIndex = nil
        guard let itemIndex, currentItemLayers.indices.contains(itemIndex) else { return }
        let itemLayer = currentItemLayers[itemIndex]
        itemLayer.isSelected = true
        selectedItemLayer = itemLayer
        selectedItemIndex = itemIndex
    }

    private var currentItemLayers: [SpringboardItemLayer] {
        frontPages.currentPageGrid?.itemLayers ?? []
    }

    private var currentItems: [LaunchpadItem] {
        frontPages.currentPageGrid?.items ?? []
    }

    // MARK: - Folders

    private func reportFolderOpenness() {
        guard isFolderOpen != reportedFolderOpenness else { return }
        reportedFolderOpenness = isFolderOpen
        folderOpennessDidChange?()
    }

    /// - Parameter isNew: Whether the folder was made moments before, as one a quick drop opens by itself;
    ///   see ``SpringboardFolderPanel/isNew``.
    func openFolder(_ folder: LaunchpadFolder, from folderItemLayer: SpringboardItemLayer, isNew: Bool = false, completion: (@MainActor () -> Void)? = nil) {
        guard folderPanel == nil, !isAnimatingFolder else { return }
        select(itemAt: nil)
        let newFolderPanel = makeFolderPanel(for: folder, isNew: isNew)
        folderPanel = newFolderPanel
        newFolderPanel.pages.currentPageDidChange = { [weak self] in
            self?.select(itemAt: nil)
        }
        newFolderPanel.pages.itemLayerWillJiggle = { [weak self] itemLayer in
            self?.prepareCloseBox(for: itemLayer)
        }
        isAnimatingFolder = true
        isOpeningFolder = true
        newFolderPanel.animateOpen(from: folderItemLayer, springboardLayer: springboardLayer, containerLayer: containerLayer) { [weak self] didFinishOpening in
            // Closed or taken away before it had opened: what waited for it to open no longer applies,
            // and whatever ended it looks after the rest.
            guard let self, didFinishOpening, self.folderPanel === newFolderPanel else { return }
            self.isOpeningFolder = false
            self.isAnimatingFolder = false
            completion?()
            self.applyPendingLayoutIfIdle()
        }
    }

    /// A panel for `folder`: the 3 × 3 one with the iOS folders option, macOS 15's full-width one without it.
    /// The glass option alone picks the material: glass for either; with it off, macOS 15's blur for the 3 × 3
    /// panel and 15's white for the full-width one.
    private func makeFolderPanel(for folder: LaunchpadFolder, pageIndex: Int = 0, isNew: Bool = false) -> any SpringboardOpenFolder {
        let itemLayerWasFilled: (SpringboardItemLayer) -> Void = { [weak self] itemLayer in
            self?.putIcons(in: itemLayer)
        }
        if style.contains(.iOSFolders) {
            return SpringboardIOSFolderPanel(
                folder: folder,
                metrics: metrics,
                scale: scale,
                pageIndex: pageIndex,
                isNew: isNew,
                usesGlass: style.contains(.glass),
                itemLayerWasFilled: itemLayerWasFilled
            )
        }
        return SpringboardFolderPanel(
            folder: folder,
            metrics: metrics,
            scale: scale,
            pageIndex: pageIndex,
            isNew: isNew,
            usesGlass: style.contains(.glass),
            itemLayerWasFilled: itemLayerWasFilled
        )
    }

    /// Closes the open folder; one still opening turns back from where it is, as 15's did
    /// (`-[ECSBPager hideGroup]`, 15.5 `0x100058350`, kept out only a second close).
    func closeFolder(animated: Bool = true, completion: (@MainActor () -> Void)? = nil) {
        guard let folderPanel, !isAnimatingFolder || isOpeningFolder else { return }
        isOpeningFolder = false
        commitRenaming()
        // 15 ended the folder's jiggling at once, before its panel closed (`-[ECSBPager hideGroup]`,
        // 15.5 `0x100058350`).
        folderPanel.pages.isJiggling = false
        let closingFolder = folderPanel.folder
        let folderItemLayer = folderItemLayer(of: closingFolder)
        isAnimatingFolder = true
        isClosingFolder = true
        let finish: @MainActor () -> Void = { [weak self, weak folderPanel] in
            // Taken away at once while it closed (see ``dismissFolderImmediately()``): another folder may
            // have opened since, and this close has nothing left to finish.
            guard let self, let folderPanel, self.folderPanel === folderPanel else { return }
            self.folderPanel = nil
            self.isClosingFolder = false
            // The selection was the folder's; 15 left the main pages with none (`-[ECSBPager hideGroup]`).
            self.select(itemAt: nil)
            // The page may have been rebuilt meanwhile; show the folder's icon on the page as it is now.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.folderItemLayer(of: closingFolder)?.opacity = 1
            CATransaction.commit()
            completion?()
            guard self.mainPagePlaceholder != nil else {
                self.isAnimatingFolder = false
                self.applyPendingLayoutIfIdle()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated {
                    self?.closeMainPagePlaceholder()
                }
            }
        }
        guard animated else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            folderPanel.removeAtOnce(springboardLayer: springboardLayer)
            folderItemLayer?.opacity = 1
            CATransaction.commit()
            folderPanel.pages.tearDown()
            finish()
            return
        }
        folderPanel.animateClose(to: folderItemLayer, springboardLayer: springboardLayer, completion: finish)
    }

    /// Closes the gap a drag left on the main page without waiting for a folder to close; input waits
    /// meanwhile, as during a folder's animation.
    func closeMainPagePlaceholderNow() {
        guard mainPagePlaceholder != nil else { return }
        isAnimatingFolder = true
        closeMainPagePlaceholder()
    }

    /// 250 ms after the folder closed, the gap a drag left on the main page closes with the default
    /// animation; then the stored layout may rebuild the page.
    private func closeMainPagePlaceholder() {
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.mainPagePlaceholder = nil
            self.isAnimatingFolder = false
            self.applyPendingLayoutIfIdle()
        }
        guard let placeholder = mainPagePlaceholder, mainPages.pageGrids.indices.contains(placeholder.pageIndex) else {
            finish()
            return
        }
        let pageGrid = mainPages.pageGrids[placeholder.pageIndex]
        CATransaction.begin()
        CATransaction.setAnimationDuration(SpringboardFolderPanel.animationDuration)
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                finish()
            }
        }
        for (index, itemLayer) in placeholder.arrangedLayers.compactMap({ $0 }).enumerated() {
            itemLayer.setUntransformedFrame(pageGrid.cellFrame(at: index))
            itemLayer.opacity = index < pageGrid.capacity ? 1 : 0
        }
        CATransaction.commit()
    }

    /// Takes an open, opening or closing folder away at once, for a drag cancelled while it moved.
    func dismissFolderImmediately() {
        guard let folderPanel else { return }
        let dismissedFolder = folderPanel.folder
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderPanel.removeAtOnce(springboardLayer: springboardLayer)
        if let dismissedFolderItemLayer = folderItemLayer(of: dismissedFolder) {
            // A close under way was crossfading the iOS-style panel into the icon.
            dismissedFolderItemLayer.removeAnimation(forKey: SpringboardIOSFolderPanel.fadeAnimationKey)
            dismissedFolderItemLayer.opacity = 1
        }
        CATransaction.commit()
        folderPanel.pages.tearDown()
        self.folderPanel = nil
        isOpeningFolder = false
        isClosingFolder = false
        isAnimatingFolder = false
    }

    // MARK: - Renaming

    /// Starts renaming with the whole name selected, as 15's field did.
    private func startRenaming() {
        guard let folderPanel, renaming == nil else { return }
        let editor = SpringboardFieldEditor(editing: SpringboardTextEditing(selectingAllOf: folderPanel.folder.title))
        renaming = editor
        // 15 took the focus from the search field while a title was edited.
        setSearchFieldFocus(false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderPanel.titleLayer.isHidden = true
        folderPanel.titleEditorLayer.isHidden = false
        folderPanel.titleEditorLayer.show(editor.editing)
        CATransaction.commit()
        beginRemoteRenameField()
    }

    /// Ends renaming and stores the new name; an empty name keeps the old one, as in 15.
    func commitRenaming() {
        guard let folderPanel, var renaming else { return }
        // A name still being composed when the renaming ends is taken as typed, as a text field takes it.
        if renaming.editing.hasMarkedText {
            renaming.commitMarkedText()
            SpringboardHostSystem.host.inputMethod?.discardComposition()
        }
        self.renaming = nil
        let folder = folderPanel.folder
        let newTitle = renaming.text.trimmingCharacters(in: .whitespaces)
        // Text an input method was still composing — the renaming ended by a click elsewhere — comes in
        // with the helper's final answer, and the name is stored again with it. The answer may come after
        // this interface has gone, so the store is reached without it.
        let applyEdit = applyEdit
        endRemoteRenameField { [weak self] endedString, wasHosted in
            guard let lateTitle = SpringboardRenaming.lateTitle(
                endedString: endedString,
                committedTitle: newTitle,
                previousTitle: folder.title,
                wasHosted: wasHosted
            ) else { return }
            applyEdit(.renameFolder(folder.identifier, title: lateTitle))
            self?.showLateRename(lateTitle, of: folder)
        }
        endRenaming(in: folderPanel)
        guard !newTitle.isEmpty, newTitle != folderPanel.folder.title else { return }
        folderPanel.setTitle(newTitle)
        folderItemLayer(of: folderPanel.folder)?.labelLayer.setString(newTitle, contentsScale: scale)
        applyEdit(.renameFolder(folderPanel.folder.identifier, title: newTitle))
    }

    /// Shows the name stored late — text still composing when the renaming ended — on the folder's icon
    /// and, while it is open, its panel.
    private func showLateRename(_ lateTitle: String, of folder: LaunchpadFolder) {
        if let folderPanel, folderPanel.folder.identifier == folder.identifier {
            folderPanel.setTitle(lateTitle)
        }
        folderItemLayer(of: folder)?.labelLayer.setString(lateTitle, contentsScale: scale)
    }

    private func endRenaming(in folderPanel: any SpringboardOpenFolder) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        folderPanel.titleEditorLayer.isHidden = true
        folderPanel.titleLayer.isHidden = false
        CATransaction.commit()
    }

    private func handleRenamingKeyDown(keyCode: Int64, characters: String, modifierFlags: CGEventFlags) {
        guard var editor = renaming, let command = SpringboardTextEditingCommand(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags) else { return }
        guard command != .endEditing else {
            commitRenaming()
            return
        }
        editor.apply(command, pasteboard: SystemPasteboard())
        showRenaming(editor)
    }

    private func showRenaming(_ editor: SpringboardFieldEditor) {
        renaming = editor
        folderPanel?.titleEditorLayer.show(editor.editing)
    }

    /// A press in the rename field, at `editorPoint` in the editor's coordinates: one click puts the caret
    /// there, or with Shift moves the selection's end there; two select a word, three the whole name.
    private func pressInRenameField(at editorPoint: CGPoint, clickCount: Int64, extendsSelection: Bool) {
        // The hosted field places its caret and selects with its own field editor.
        if forwardToRemoteRenameField(isMouseEvent: true) {
            pointerTracking = .titleEditor(doubleClickedWord: nil)
            return
        }
        guard let folderPanel, var editor = renaming else { return }
        let editorLayer = folderPanel.titleEditorLayer
        let doubleClickedWord = Self.press(
            in: &editor,
            clickCount: clickCount,
            extendsSelection: extendsSelection,
            caretOffset: editorLayer.caretOffset(at: editorPoint),
            characterOffset: editorLayer.characterOffset(at: editorPoint)
        )
        pointerTracking = clickCount >= 3 ? .none : .titleEditor(doubleClickedWord: doubleClickedWord)
        showRenaming(editor)
    }

    /// What a press does in a field: one click puts the caret there, or with Shift moves the selection's
    /// end there; two select a word, three everything. Returns the word a double-click selected.
    private static func press(in editor: inout SpringboardFieldEditor, clickCount: Int64, extendsSelection: Bool, caretOffset: Int, characterOffset: Int) -> Range<Int>? {
        var doubleClickedWord: Range<Int>?
        editor.select { editing in
            switch clickCount {
            case ...1:
                editing.placeCaret(at: caretOffset, extendingSelection: extendsSelection)
            case 2:
                let wordRange = editing.wordRange(atCharacterOffset: characterOffset)
                editing.select(wordRange)
                doubleClickedWord = wordRange
            default:
                editing.selectAll()
            }
        }
        return doubleClickedWord
    }

    /// A drag from a press in a field moves the selection's end with it, by character, or by word after a
    /// double-click, always keeping the word double-clicked.
    private static func drag(in editor: inout SpringboardFieldEditor, doubleClickedWord: Range<Int>?, caretOffset: Int, characterOffset: Int) {
        editor.select { editing in
            if let doubleClickedWord {
                let draggedWord = editing.wordRange(atCharacterOffset: characterOffset)
                editing.select(
                    min(doubleClickedWord.lowerBound, draggedWord.lowerBound)..<max(doubleClickedWord.upperBound, draggedWord.upperBound),
                    caretAtStart: draggedWord.lowerBound < doubleClickedWord.lowerBound
                )
            } else {
                editing.placeCaret(at: caretOffset, extendingSelection: true)
            }
        }
    }

    /// A drag from a press in the rename field moves the selection's end with it, by character, or by
    /// word after a double-click, always keeping the word double-clicked.
    private func dragInRenameField(to editorPoint: CGPoint, doubleClickedWord: Range<Int>?) {
        guard let folderPanel, var editor = renaming else { return }
        let editorLayer = folderPanel.titleEditorLayer
        Self.drag(in: &editor, doubleClickedWord: doubleClickedWord, caretOffset: editorLayer.caretOffset(at: editorPoint), characterOffset: editorLayer.characterOffset(at: editorPoint))
        showRenaming(editor)
    }

    // MARK: - Search

    private func searchTextDidChange() {
        searchFieldLayer.show(searchEditor.editing)
        searchTask?.cancel()
        guard !searchText.isEmpty else {
            clearSearchResults()
            return
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: Self.searchDelay)
            guard !Task.isCancelled else { return }
            self?.showSearchResults()
        }
    }

    private func showSearchResults() {
        if !isShowingSearchResults {
            pageIndexBeforeSearch = mainPages.currentPageIndex
        }
        let results = SpringboardSearch.applications(matching: searchText, in: layout) { $0.fileName }
        let itemsPerPage = metrics.input.rowCount * metrics.input.columnCount
        let resultPages = stride(from: 0, to: results.count, by: itemsPerPage).map { pageStart in
            results[pageStart..<min(pageStart + itemsPerPage, results.count)].map(LaunchpadItem.application)
        }
        mainPages.showPages(
            resultPages,
            rowCount: metrics.input.rowCount,
            pageIndex: 0,
            centeredRowOffset: { [metrics] itemCount in metrics.centeredRowOffset(forItemCount: itemCount) }
        ) { [weak self] itemLayer in
            self?.putIcons(in: itemLayer)
        }
        isShowingSearchResults = true
        select(itemAt: nil)
        CATransaction.begin()
        CATransaction.setDisableActions(!results.isEmpty)
        noResultsLayer.opacity = results.isEmpty ? 1 : 0
        CATransaction.commit()
        if !results.isEmpty {
            select(itemAt: 0)
        }
    }

    private func clearSearchResults() {
        guard isShowingSearchResults else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        noResultsLayer.opacity = 0
        CATransaction.commit()
        showMainPages(pageIndex: pageIndexBeforeSearch)
    }

    func clearSearch() {
        searchEditor = SpringboardFieldEditor(editing: SpringboardTextEditing(selectingAllOf: ""))
        remoteSearchField?.setString("")
        searchTextDidChange()
    }

    /// The search field layer's frame in the springboard layer: with the glass option, the capsule as it is once
    /// expanded, the shape inside it narrowing and widening; without it, 15's field.
    private static func searchFieldLayerFrame(style: SpringboardStyle, metrics: SpringboardMetrics) -> CGRect {
        style.contains(.glass) ? metrics.searchCapsuleExpandedFrame : metrics.searchFieldFrame
    }

    /// Where a press is the search field's, in the springboard layer: 15's whole field, or the capsule as
    /// wide as it shows now.
    private var searchFieldPressFrame: CGRect {
        guard style.contains(.glass) else { return metrics.searchFieldFrame }
        return searchFieldLayer.shownFieldFrame.offsetBy(dx: metrics.searchCapsuleExpandedFrame.minX, dy: metrics.searchCapsuleExpandedFrame.minY)
    }

    // MARK: - The hosted search field

    /// The search field's text area in the container, where the hosted field shows. Taken from the metrics,
    /// not from the layers: an open folder, an opening pinch or the entrance scale the springboard a
    /// while, and the helper keeps the place it is given. The capsule, with the glass option, gives the area of
    /// its expanded shape, collapsed or not.
    var searchFieldTextAreaFrame: CGRect {
        let fieldFrame = Self.searchFieldLayerFrame(style: style, metrics: metrics)
            .offsetBy(dx: metrics.springboardFrame.minX, dy: metrics.springboardFrame.minY)
        guard style.contains(.glass) else { return SpringboardSearchFieldLayer.hostedTextAreaFrame(inFieldFrame: fieldFrame) }
        return SpringboardSearchCapsuleLayer.hostedTextAreaFrame(inCapsuleFrame: fieldFrame)
    }

    /// Shows the hosted field in the search field, or goes back to drawing the text here.
    func hostSearchField(in hostLayer: CALayer?) {
        searchFieldLayer.hostedTextLayer = hostLayer
        if hostLayer == nil {
            searchFieldLayer.isComposingInHostedField = false
        }
        searchFieldLayer.show(searchEditor.editing)
    }

    /// Has the text input helper host the search field, so that input methods work in it, as 15's Dock had
    /// its ecti service host it. Until the helper answers, and if it never does, the field is edited here.
    func beginRemoteSearchField() {
        guard !isGoing, remoteSearchField == nil, let screenTopLeft else { return }
        let textArea = searchFieldTextAreaFrame
        guard let field = SpringboardHostSystem.host.makeHostedTextField(configuration: SpringboardHostedTextFieldConfiguration(
            isSearchField: true,
            string: searchText,
            selectsAll: false,
            size: textArea.size,
            fontSize: CTFontGetSize(SpringboardTypography.searchFont),
            screenTopLeft: screenTopLeft(textArea)
        )) else { return }
        field.hostLayerDidChange = { [weak self] hostLayer in
            self?.hostSearchField(in: hostLayer)
        }
        field.stringDidChange = { [weak self] (string: String, _: Bool) in
            self?.remoteSearchFieldDidChange(to: string)
        }
        field.currentString = { [weak self] in
            self?.searchText ?? ""
        }
        field.setFocus(searchFieldLayer.hasFocus)
        remoteSearchField = field
        field.begin()
    }

    private func endRemoteSearchField() {
        remoteSearchField?.end()
        remoteSearchField = nil
    }

    /// The hosted field's text changed: search it, as typing here does.
    func remoteSearchFieldDidChange(to string: String) {
        let isComposing = remoteSearchField?.isComposing == true
        searchFieldLayer.isComposingInHostedField = isComposing
        if isComposing {
            activateSearchField()
        }
        guard string != searchText else { return }
        var editing = SpringboardTextEditing(selectingAllOf: string)
        editing.placeCaret(at: string.count, extendingSelection: false)
        searchEditor = SpringboardFieldEditor(editing: editing)
        activateSearchField()
        searchTextDidChange()
    }

    /// The hosted search field takes the event being handled; false when it is not hosted.
    private func forwardToRemoteSearchField(isMouseEvent: Bool = false) -> Bool {
        Self.forward(to: remoteSearchField, isMouseEvent: isMouseEvent)
    }

    /// The hosted rename field takes the event being handled; false when it is not hosted.
    private func forwardToRemoteRenameField(isMouseEvent: Bool = false) -> Bool {
        Self.forward(to: remoteRenameField, isMouseEvent: isMouseEvent)
    }

    private static func forward(to field: (any SpringboardHostedTextField)?, isMouseEvent: Bool) -> Bool {
        guard let field, field.isHosted else { return false }
        return isMouseEvent ? field.forwardCurrentMouseEvent() : field.forwardCurrentKeyEvent()
    }

    // MARK: - The hosted rename field

    /// Has the helper host the folder's name while it is renamed, the search field giving the helper up
    /// meanwhile; until it answers, and if it never does, the name is edited here.
    private func beginRemoteRenameField() {
        guard !isGoing, let screenTopLeft, let configuration = renameFieldConfiguration(screenTopLeft: screenTopLeft) else { return }
        endRemoteSearchField()
        guard let field = SpringboardHostSystem.host.makeHostedTextField(configuration: configuration) else { return }
        field.hostLayerDidChange = { [weak self] hostLayer in
            self?.folderPanel?.titleEditorLayer.hostedTextLayer = hostLayer
        }
        field.stringDidChange = { [weak self] (string: String, isEditingComplete: Bool) in
            self?.remoteRenameFieldDidChange(to: string, isEditingComplete: isEditingComplete)
        }
        field.currentString = { [weak self] in
            self?.renaming?.text ?? ""
        }
        field.setFocus(true)
        remoteRenameField = field
        field.begin()
    }

    /// The field the helper is asked to host while the open folder is renamed: over the editor's text area,
    /// in its font, weight and alignment — the iOS style's Bold from the left, 15's Light centred, for
    /// which it asks nothing beyond the size. Nil when no folder is being renamed.
    func renameFieldConfiguration(screenTopLeft: (CGRect) -> CGPoint) -> SpringboardHostedTextFieldConfiguration? {
        guard let folderPanel, let renaming else { return nil }
        let editorLayer = folderPanel.titleEditorLayer
        let appearance = editorLayer.appearance
        let textArea = editorLayer.convert(editorLayer.hostedTextAreaFrame, to: containerLayer)
        return SpringboardHostedTextFieldConfiguration(
            isSearchField: false,
            string: renaming.text,
            selectsAll: true,
            size: textArea.size,
            fontSize: CTFontGetSize(appearance.font),
            screenTopLeft: screenTopLeft(textArea),
            fontWeight: appearance.hostedFontWeight,
            alignment: appearance.hostedAlignment
        )
    }

    /// Lets the helper's rename field go, and has it host the search field again. `finalString` gets the
    /// name as the helper ended it, with any text still composing committed, and whether the helper was
    /// hosting the field when it ended.
    private func endRemoteRenameField(finalString: (@MainActor (_ endedString: String, _ wasHosted: Bool) -> Void)? = nil) {
        guard let remoteRenameField else { return }
        remoteRenameField.end(finalString: finalString)
        self.remoteRenameField = nil
        beginRemoteSearchField()
    }

    /// The hosted name changed; Return, Enter or Escape there ends the renaming, keeping the text, as
    /// 15's field did.
    private func remoteRenameFieldDidChange(to string: String, isEditingComplete: Bool) {
        guard renaming != nil else { return }
        var editing = SpringboardTextEditing(selectingAllOf: string)
        editing.placeCaret(at: string.count, extendingSelection: false)
        renaming = SpringboardFieldEditor(editing: editing)
        if isEditingComplete {
            commitRenaming()
        }
    }

    /// The editing command a key gives the search field, or nil when the key is not the field's. As 15's
    /// `-[ECSBLayer keyDown:]` (15.5 `0x100081AB0`) sent them: never Tab, Return, Enter, Escape, Up or
    /// Down; Left only while the field has the focus, Right only then and with something typed;
    /// Command-arrows turn the pages of results. Any other key activates the field first.
    private func searchFieldCommand(keyCode: Int64, characters: String, modifierFlags: CGEventFlags) -> SpringboardTextEditingCommand? {
        let hasCommand = modifierFlags.contains(.maskCommand)
        switch keyCode {
        case SpringboardKeyCode.tab, SpringboardKeyCode.returnKey, SpringboardKeyCode.keypadEnter, SpringboardKeyCode.escape,
             SpringboardKeyCode.upArrow, SpringboardKeyCode.downArrow:
            return nil
        case SpringboardKeyCode.leftArrow:
            guard searchFieldLayer.hasFocus, !hasCommand else { return nil }
        case SpringboardKeyCode.rightArrow:
            guard searchFieldLayer.hasFocus, !hasCommand, !searchText.isEmpty else { return nil }
        default:
            break
        }
        guard let command = SpringboardTextEditingCommand(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags), command != .endEditing else { return nil }
        return command
    }

    private func applySearchFieldCommand(_ command: SpringboardTextEditingCommand) {
        activateSearchField()
        let textBefore = searchText
        searchEditor.apply(command, pasteboard: SystemPasteboard())
        if searchText != textBefore {
            searchTextDidChange()
        } else {
            searchFieldLayer.show(searchEditor.editing)
        }
    }

    /// A press in the search field, at `fieldPoint` in the field's coordinates.
    private func pressInSearchField(at fieldPoint: CGPoint, clickCount: Int64, extendsSelection: Bool) {
        activateSearchField()
        // The hosted field places its caret and selects with its own field editor.
        if forwardToRemoteSearchField(isMouseEvent: true) {
            pointerTracking = .searchField(doubleClickedWord: nil)
            return
        }
        let doubleClickedWord = Self.press(
            in: &searchEditor,
            clickCount: clickCount,
            extendsSelection: extendsSelection,
            caretOffset: searchFieldLayer.caretOffset(at: fieldPoint),
            characterOffset: searchFieldLayer.characterOffset(at: fieldPoint)
        )
        pointerTracking = clickCount >= 3 ? .none : .searchField(doubleClickedWord: doubleClickedWord)
        searchFieldLayer.show(searchEditor.editing)
    }

    /// A click into the field or a typed key makes it active, the loupe and the placeholder moving to the
    /// left, and gives it the focus, with a blinking caret (`-[ECSBLayer leftMouseDown:in:]`, 15.5
    /// `0x100082AB4`; `-[ECSBLayer keyDown:]`, `0x100081AB0`).
    private func activateSearchField() {
        searchFieldLayer.isActive = true
        searchFieldLayer.hasFocus = true
        remoteSearchField?.setFocus(true)
    }

    /// Without the focus and with nothing typed, the field goes back to its inactive look (`sub_100064748`).
    private func setSearchFieldFocus(_ hasFocus: Bool) {
        guard hasFocus else {
            searchFieldLayer.hasFocus = false
            remoteSearchField?.setFocus(false)
            if searchText.isEmpty {
                searchFieldLayer.isActive = false
            }
            return
        }
        activateSearchField()
    }

    // MARK: - Keys

    func handleKeyDown(keyCode: Int64, characters: String, modifierFlags: CGEventFlags) -> Action {
        if deletionQuestion != nil {
            if let choice = SpringboardDeletionChoice(keyCode: keyCode, characters: characters, hasCommand: modifierFlags.contains(.maskCommand)) {
                answerDeletionPanel(choice)
            }
            return .none
        }
        // Escape reaches a folder still opening and closes it, as 15's did (`-[Springboard performCancel]`,
        // 15.5 `0x1000985E8`, had no check for an opening); every other key waits until it has opened.
        let isEscapeWhileOpening = isOpeningFolder && dragSession == nil && keyCode == SpringboardKeyCode.escape
        guard !isAnimatingFolder || isEscapeWhileOpening else { return .none }
        if let renaming {
            // 15 forwarded every key to the rename field (`-[Springboard keyDown:]`, 15.5 `0x100092250`).
            let renamingCommand = SpringboardTextEditingCommand(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags)
            if !forwardToRemoteRenameField(),
               !offerKeyToInputMethod(isComposing: renaming.editing.hasMarkedText, command: renamingCommand) {
                handleRenamingKeyDown(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags)
            }
            return .none
        }
        // While an input method composes text in the hosted search field, every key is the input
        // method's, Return and Escape included, as 15's field took them all (`-[ECSBLayer keyDown:]`).
        if folderPanel == nil, remoteSearchField?.isComposing == true, forwardToRemoteSearchField() {
            return .none
        }
        // The same while the host's own input methods compose in the search field.
        if folderPanel == nil, searchEditor.editing.hasMarkedText, offerKeyToInputMethod(isComposing: true, command: nil) {
            return .none
        }
        // 15's order for Escape: cancel a drag, end jiggle mode, close a folder, clear the search, then
        // close Launchpad.
        if keyCode == SpringboardKeyCode.escape {
            if dragSession != nil {
                cancelDrag()
                return .none
            }
            if frontPages.isJiggling {
                frontPages.isJiggling = false
                return .none
            }
            if folderPanel != nil {
                closeFolder()
                return .none
            }
            guard searchText.isEmpty else {
                clearSearch()
                return .none
            }
            return .dismiss(reason: "escape")
        }
        guard dragSession == nil else { return .none }

        if folderPanel == nil, let searchCommand = searchFieldCommand(keyCode: keyCode, characters: characters, modifierFlags: modifierFlags) {
            if forwardToRemoteSearchField() {
                activateSearchField()
            } else if offerKeyToInputMethod(isComposing: false, command: searchCommand) {
                // Typed or composed through the input method, which called back into the field.
            } else {
                applySearchFieldCommand(searchCommand)
            }
            return .none
        }
        let pages = frontPages
        if let keyCommand = SpringboardKeyCommand(
            keyCode: keyCode,
            hasCommand: modifierFlags.contains(.maskCommand),
            isInFolder: folderPanel != nil,
            hasSelection: selectedItemIndex != nil,
            canTurnBackward: pages.currentPageIndex > 0,
            canTurnForward: pages.currentPageIndex < pages.pageGrids.count - 1
        ) {
            return perform(keyCommand)
        }
        guard folderPanel == nil else { return .none }

        if keyCode == SpringboardKeyCode.tab {
            // 15 moved the focus into the field and out again.
            setSearchFieldFocus(!searchFieldLayer.hasFocus)
        }
        return .none
    }

    /// Holding Option jiggles the icons in front, and letting it go stops them
    /// (`-[ECSBSpringboard flagsChanged:]`, 15.5 `0x1000F37AC`).
    /// A key let go: its key-down's way. A key that went to the hosted search field goes up there too.
    func handleKeyUp() {
        _ = forwardToRemoteRenameField() || forwardToRemoteSearchField()
    }

    func handleModifiersChanged(_ modifierFlags: CGEventFlags) {
        // Input methods switch modes on modifiers alone, Shift for one.
        if renaming != nil {
            _ = forwardToRemoteRenameField() || offerKeyToInputMethod(isComposing: true, command: nil)
        } else if folderPanel == nil, searchFieldLayer.hasFocus || remoteSearchField?.isComposing == true || searchEditor.editing.hasMarkedText {
            _ = forwardToRemoteSearchField() || offerKeyToInputMethod(isComposing: true, command: nil)
        }
        guard renaming == nil, deletionQuestion == nil else { return }
        let pages = frontPages
        pages.isJiggling = optionKeyJiggle.isJiggling(afterOptionIsDown: modifierFlags.contains(.maskAlternate), isJiggling: pages.isJiggling)
    }

    private func perform(_ keyCommand: SpringboardKeyCommand) -> Action {
        switch keyCommand {
        case .navigate(let direction):
            navigate(direction)
        case .turnPage(let pageOffset):
            turnPageKeepingSelection(by: pageOffset)
        case .performSelectedItem(let opensFoldersOnly):
            return actionForSelectedItem(opensFoldersOnly: opensFoldersOnly)
        case .closeFolderSelectingIt:
            closeFolderSelectingIt()
        }
        return .none
    }

    private func navigate(_ direction: SpringboardNavigation.Direction) {
        select(itemAt: SpringboardNavigation.selectedIndex(
            after: direction,
            from: selectedItemIndex,
            itemCount: currentItems.count,
            columnCount: metrics.input.columnCount
        ))
    }

    /// Command-arrows turn the page in front; a selection moves to the new page's first item.
    private func turnPageKeepingSelection(by pageOffset: Int) {
        let hadSelection = selectedItemIndex != nil
        let pages = frontPages
        pages.turn(toPageAt: pages.currentPageIndex + pageOffset)
        if hadSelection, !currentItems.isEmpty {
            select(itemAt: 0)
        }
    }

    /// Command-Up in a folder: it closes, and once it has, it is the selection on the main page
    /// (15.5 `0x10006A914`).
    private func closeFolderSelectingIt() {
        guard let folderIdentifier = folderPanel?.folder.identifier else { return }
        closeFolder { [weak self] in
            guard let self else { return }
            self.select(itemAt: self.currentItems.firstIndex { item in
                if case .folder(let folder) = item { folder.identifier == folderIdentifier } else { false }
            })
        }
    }

    /// Return launches the selected application or opens the selected folder; Command-Down only opens.
    private func actionForSelectedItem(opensFoldersOnly: Bool = false) -> Action {
        guard let selectedItemIndex, currentItems.indices.contains(selectedItemIndex), currentItemLayers.indices.contains(selectedItemIndex) else { return .none }
        let itemLayer = currentItemLayers[selectedItemIndex]
        switch currentItems[selectedItemIndex] {
        case .application(let application):
            guard !opensFoldersOnly else { return .none }
            return launchAction(for: application, itemLayer: itemLayer)
        case .folder(let folder):
            // Opened from the keyboard, a folder selects its first item once open (15.5 `0x10005A410`).
            openFolder(folder, from: itemLayer) { [weak self] in
                self?.select(itemAt: 0)
            }
            return .none
        }
    }

    private func launchAction(for application: LaunchpadApplication, itemLayer: SpringboardItemLayer) -> Action {
        .launch(application, iconFrame: itemLayer.imageLayer.convert(itemLayer.imageLayer.bounds, to: containerLayer), iconImage: itemLayer.imageLayer.contents)
    }

    // MARK: - Pointer

    /// - Parameter clickCount: 2 for the second press of a double-click, and so on.
    func handleMouseDown(at containerPoint: CGPoint, timestamp: UInt64, modifierFlags: CGEventFlags = [], clickCount: Int64 = 1) -> Action {
        if deletionQuestion != nil {
            pressWhileAskingToDelete(at: containerPoint)
            return .none
        }
        // A press while a drop is still settling waits, as one during a folder's animation does.
        guard dragSession == nil else { return .none }
        if isOpeningFolder, let folderPanel {
            // A folder still opening closes as an open one does, on the release of a press outside it,
            // turning back from where it is: 15's main pages took that press while a folder showed, opening or
            // not (`-[ECSBLayer leftMouseDown:]`, 15.5 `0x100081FB4`). A press on a covered main-page icon's
            // picture did nothing meanwhile (`-[ECSBEventHandler leftMouseDown:inLayer:ofPage:]`,
            // `0x10006E7EC`), and one on the panel or its title waits until it has opened. With the iOS
            // folders option the main pages stay in sight around the small panel, so a press on one of their
            // icons closes the folder there as anywhere else outside the panel.
            let isOutside = !folderPanel.isInsidePanel(containerPoint) && !folderPanel.isOnTitle(containerPoint)
            let isOnCoveredIcon = !style.contains(.iOSFolders) && isOnMainPageIcon(containerPoint)
            pointerTracking = isOutside && !isOnCoveredIcon ? .outsideFolder : .none
            return .none
        }
        guard !isAnimatingFolder else { return .none }
        // A press anywhere takes what is being composed as typed, as a click does in a text field.
        commitInputMethodComposition()
        cancelLongPress()
        mainPages.cancelPendingWheelSettle()
        folderPanel?.pages.cancelPendingWheelSettle()

        if let folderPanel {
            if renaming != nil {
                // 15's text field took every press inside its box; any other press ends the renaming.
                guard !folderPanel.isInTitleEditor(containerPoint) else {
                    pressInRenameField(
                        at: folderPanel.pointInTitleEditor(containerPoint),
                        clickCount: clickCount,
                        extendsSelection: modifierFlags.contains(.maskShift)
                    )
                    return .none
                }
                commitRenaming()
            }
            if folderPanel.isOnTitle(containerPoint) {
                pointerTracking = .folderTitle
                return .none
            }
            guard folderPanel.isInsidePanel(containerPoint) else {
                // 15 closed an open folder on the release of a press outside it, wherever the pointer went
                // meanwhile: its main pages took the press while a folder showed (`-[ECSBLayer
                // leftMouseDown:]`, 15.5 `0x100081FB4`) and closed the folder on the release (`leftMouseUp:`,
                // `0x10008217C`). A press beside the title's text closed it too.
                pointerTracking = .outsideFolder
                return .none
            }
            return beginPress(at: containerPoint, timestamp: timestamp, context: .folder, modifierFlags: modifierFlags)
        }

        let springboardPoint = springboardLayer.convert(containerPoint, from: containerLayer)
        if searchFieldPressFrame.contains(springboardPoint) {
            let fieldPoint = springboardLayer.convert(springboardPoint, to: searchFieldLayer)
            if searchFieldLayer.isOnClearButton(fieldPoint) {
                searchFieldLayer.isClearButtonPressed = true
                pointerTracking = .clearButton
            } else {
                pressInSearchField(at: fieldPoint, clickCount: clickCount, extendsSelection: modifierFlags.contains(.maskShift))
            }
            return .none
        }
        return beginPress(at: containerPoint, timestamp: timestamp, context: .main, modifierFlags: modifierFlags)
    }

    /// Whether `containerPoint` lands on the picture of an icon on the main page shown.
    private func isOnMainPageIcon(_ containerPoint: CGPoint) -> Bool {
        let pointInPagesSuperlayer = containerLayer.convert(containerPoint, to: mainPages.scrollLayer.superlayer)
        guard let (pageGrid, gridPoint) = mainPages.pointInCurrentGrid(pointInPagesSuperlayer), let hit = pageGrid.item(at: gridPoint) else {
            return false
        }
        return hit.isOnIcon
    }

    private func beginPress(at containerPoint: CGPoint, timestamp: UInt64, context: GridContext, modifierFlags: CGEventFlags) -> Action {
        let pages = pages(for: context)
        let pointInPagesSuperlayer = containerLayer.convert(containerPoint, to: pages.scrollLayer.superlayer)
        if let pageIndex = pages.pageIndexOfIndicator(at: pointInPagesSuperlayer) {
            pointerTracking = .pagerIndicator(context: context, pageIndex: pageIndex)
            return .none
        }
        if let (pageGrid, gridPoint) = pages.pointInCurrentGrid(pointInPagesSuperlayer), let hit = pageGrid.item(at: gridPoint), hit.itemLayer.isBeingDeleted {
            pointerTracking = .background(context: context, startLocation: containerPoint, startScrollValue: pages.scrollValue, startTimestamp: timestamp, isDragging: false)
            return .none
        }
        if let (pageGrid, gridPoint) = pages.pointInCurrentGrid(pointInPagesSuperlayer), let hit = pageGrid.item(at: gridPoint),
           hit.itemLayer.isOnCloseBox(hit.itemLayer.convert(containerPoint, from: containerLayer))
        {
            hit.itemLayer.isCloseBoxPressed = true
            pointerTracking = .closeBox(itemLayer: hit.itemLayer, context: context)
            return .none
        }
        if let (pageGrid, gridPoint) = pages.pointInCurrentGrid(pointInPagesSuperlayer), let hit = pageGrid.item(at: gridPoint), hit.isOnIcon {
            hit.itemLayer.isDarkened = true
            pointerTracking = .icon(context: context, pageIndex: pages.currentPageIndex, itemIndex: hit.index, itemLayer: hit.itemLayer, startLocation: containerPoint, startTimestamp: timestamp)
            scheduleLongPress(on: hit.itemLayer, context: context, isShiftDown: modifierFlags.contains(.maskShift))
            return .none
        }
        pointerTracking = .background(context: context, startLocation: containerPoint, startScrollValue: pages.scrollValue, startTimestamp: timestamp, isDragging: false)
        return .none
    }

    /// A press held on an icon switches jiggle mode for the pages in front (15's `deletingTimer`,
    /// `sub_10006F06C`): the icon grows to 1.1 and keeps still until it is let go.
    private func scheduleLongPress(on itemLayer: SpringboardItemLayer, context: GridContext, isShiftDown: Bool) {
        cancelLongPress()
        longPressTask = Task { [weak self] in
            try? await Task.sleep(for: SpringboardJiggle.longPressDuration(isShiftDown: isShiftDown))
            guard !Task.isCancelled, let self else { return }
            self.longPressTask = nil
            guard case let .icon(_, _, _, pressedLayer, _, _) = self.pointerTracking, pressedLayer === itemLayer else { return }
            let pages = self.pages(for: context)
            pages.isJiggling.toggle()
            itemLayer.isMagnified = true
            itemLayer.isHeldStill = true
            self.longPressedItemLayer = itemLayer
        }
    }

    private func cancelLongPress() {
        longPressTask?.cancel()
        longPressTask = nil
    }

    func handleMouseDragged(to containerPoint: CGPoint, timestamp: UInt64) -> Action {
        if dragSession != nil {
            continueDrag(to: containerPoint, timestamp: timestamp)
            return .none
        }
        switch pointerTracking {
        case let .icon(context, pageIndex, itemIndex, itemLayer, startLocation, _):
            // 15 started dragging an icon after 3 points in either direction, no long press needed.
            guard
                abs(containerPoint.x - startLocation.x) >= SpringboardPaging.dragThreshold
                    || abs(containerPoint.y - startLocation.y) >= SpringboardPaging.dragThreshold
            else { return .none }
            pointerTracking = .none
            // A drag takes over the icon, held still and enlarged, whether or not its long press fired.
            cancelLongPress()
            longPressedItemLayer = nil
            beginDrag(of: itemLayer, context: context, pageIndex: pageIndex, itemIndex: itemIndex, startLocation: startLocation, location: containerPoint, timestamp: timestamp)
            return .none
        case let .background(context, startLocation, startScrollValue, startTimestamp, isDragging):
            let horizontalMovement = containerPoint.x - startLocation.x
            let hasStartedDragging = isDragging || abs(horizontalMovement) >= SpringboardPaging.dragThreshold
            pointerTracking = .background(context: context, startLocation: startLocation, startScrollValue: startScrollValue, startTimestamp: startTimestamp, isDragging: hasStartedDragging)
            if hasStartedDragging {
                pages(for: context).follow(scrollValue: startScrollValue - horizontalMovement)
            }
            return .none
        case .clearButton:
            let fieldPoint = containerLayer.convert(containerPoint, to: searchFieldLayer)
            searchFieldLayer.isClearButtonPressed = searchFieldLayer.isOnClearButton(fieldPoint)
            return .none
        case let .titleEditor(doubleClickedWord):
            if forwardToRemoteRenameField(isMouseEvent: true) {
                return .none
            }
            if let folderPanel {
                dragInRenameField(to: folderPanel.pointInTitleEditor(containerPoint), doubleClickedWord: doubleClickedWord)
            }
            return .none
        case let .closeBox(itemLayer, _):
            // As 15's button did, it shows pressed only while the pointer is on it.
            itemLayer.isCloseBoxPressed = itemLayer.isOnCloseBox(itemLayer.convert(containerPoint, from: containerLayer))
            return .none
        case let .searchField(doubleClickedWord):
            if forwardToRemoteSearchField(isMouseEvent: true) {
                return .none
            }
            Self.drag(
                in: &searchEditor,
                doubleClickedWord: doubleClickedWord,
                caretOffset: searchFieldLayer.caretOffset(at: containerLayer.convert(containerPoint, to: searchFieldLayer)),
                characterOffset: searchFieldLayer.characterOffset(at: containerLayer.convert(containerPoint, to: searchFieldLayer))
            )
            searchFieldLayer.show(searchEditor.editing)
            return .none
        case .none, .pagerIndicator, .folderTitle, .outsideFolder:
            return .none
        }
    }

    func handleMouseUp(at containerPoint: CGPoint, timestamp: UInt64) -> Action {
        if dragSession != nil {
            endDrag(at: containerPoint, timestamp: timestamp)
            return .none
        }
        defer { pointerTracking = .none }
        switch pointerTracking {
        case let .icon(context, pageIndex, itemIndex, itemLayer, _, _):
            cancelLongPress()
            itemLayer.isDarkened = false
            if longPressedItemLayer === itemLayer {
                // 15 neither launched nor opened what a long press had switched jiggle mode on.
                longPressedItemLayer = nil
                itemLayer.isMagnified = false
                itemLayer.isHeldStill = false
                return .none
            }
            let pages = pages(for: context)
            guard
                pageIndex == pages.currentPageIndex,
                let (pageGrid, gridPoint) = pages.pointInCurrentGrid(containerLayer.convert(containerPoint, to: pages.scrollLayer.superlayer)),
                let hit = pageGrid.item(at: gridPoint),
                hit.index == itemIndex,
                hit.isOnIcon
            else { return .none }
            switch hit.itemLayer.item {
            case .application(let application):
                // Even in jiggle mode, as in 15.
                return launchAction(for: application, itemLayer: hit.itemLayer)
            case .folder(let folder):
                // 15 took jiggle mode from the main pages into the folder it opened, and the main pages
                // were still once it closed (`-[ECSBEventHandler leftMouseUp:inLayer:ofPage:]`, 15.5
                // `0x10006F408`).
                let isJiggling = pages.isJiggling
                pages.isJiggling = false
                openFolder(folder, from: hit.itemLayer)
                folderPanel?.pages.isJiggling = isJiggling
                return .none
            case .none:
                return .none
            }
        case let .background(context, startLocation, startScrollValue, startTimestamp, isDragging):
            guard isDragging else {
                guard context == .main else { return .none }
                let movement = hypot(containerPoint.x - startLocation.x, containerPoint.y - startLocation.y)
                guard movement < SpringboardPaging.dragThreshold else { return .none }
                // 15 ended jiggle mode on a click on the background, and otherwise closed, search or not
                // (`cancelActionWithEvent:sender:`).
                guard !mainPages.isJiggling else {
                    mainPages.isJiggling = false
                    return .none
                }
                return .dismiss(reason: "clicked outside the icons")
            }
            pages(for: context).settleDrag(startScrollValue: startScrollValue, startTimestamp: startTimestamp, endTimestamp: timestamp)
            return .none
        case let .pagerIndicator(context, pageIndex):
            let pages = pages(for: context)
            if pages.pageIndexOfIndicator(at: containerLayer.convert(containerPoint, to: pages.scrollLayer.superlayer)) == pageIndex {
                pages.turn(toPageAt: pageIndex)
            }
            return .none
        case .clearButton:
            let wasPressed = searchFieldLayer.isClearButtonPressed
            searchFieldLayer.isClearButtonPressed = false
            if wasPressed {
                clearSearch()
            }
            return .none
        case .folderTitle:
            // The press was the title's, so 15 started renaming wherever it was let go
            // (`-[ECSBGroup leftMouseUp:in:]`, 15.5 `0x1000A36F0`).
            if SpringboardPreferences.allowsRenamingFolders {
                startRenaming()
            }
            return .none
        case .outsideFolder:
            // Open or still opening, the folder closes now.
            closeFolder()
            return .none
        case let .closeBox(itemLayer, context):
            // Let go on the close box: 15 asked before deleting (`-[ECSBItemLayer leftMouseUp:in:]`,
            // 15.5 `0x100062994`).
            let wasPressed = itemLayer.isCloseBoxPressed
            itemLayer.isCloseBoxPressed = false
            if wasPressed {
                presentDeletionPanel(for: itemLayer, context: context)
            }
            return .none
        case .searchField:
            _ = forwardToRemoteSearchField(isMouseEvent: true)
            return .none
        case .titleEditor:
            _ = forwardToRemoteRenameField(isMouseEvent: true)
            return .none
        case .none:
            return .none
        }
    }

    // MARK: - Scroll wheel and trackpad

    func handleScrollWheel(_ scrollWheel: SpringboardInputEvent.ScrollWheel, timestamp: UInt64) -> Action {
        guard !isAnimatingFolder, dragSession == nil, deletionQuestion == nil else { return .none }
        pages(for: folderPanel == nil ? .main : .folder).handleScrollWheel(scrollWheel, timestamp: timestamp)
        return .none
    }

    /// A three-finger swipe turns the pages in front one page, as 15's pager did for the main pages and
    /// an open folder alike.
    func handleNavigationSwipe(_ navigationSwipe: SpringboardInputEvent.NavigationSwipe) -> Action {
        guard !isAnimatingFolder, dragSession == nil, deletionQuestion == nil, let pageOffset = navigationSwipe.pageOffset else { return .none }
        frontPages.turn(toPageAt: frontPages.currentPageIndex + pageOffset)
        return .none
    }

    // MARK: - Log

    /// What the Dock's grid made of the first page, for the log: classes, counts and a few frames.
    var firstPageSummary: String {
        guard let firstGrid = mainPages.pageGrids.first else { return "no pages" }
        let itemLayers = firstGrid.itemLayers
        itemLayers.forEach { $0.layoutIfNeeded() }
        func describe(_ itemLayer: SpringboardItemLayer?) -> String {
            guard let itemLayer else { return "none" }
            return "cell \(NSStringFromRect(itemLayer.frame)) icon \(NSStringFromRect(itemLayer.iconFrame)) label \(NSStringFromRect(itemLayer.labelLayer.frame)) \"\(itemLayer.item?.title ?? "")\""
        }
        let gridClassName = String(cString: object_getClassName(firstGrid.gridLayer))
        let textClassName = String(cString: object_getClassName(itemLayers.first?.labelLayer.textLayer ?? CATextLayer()))
        let iconCount = itemLayers.filter { $0.imageLayer.contents != nil }.count
        let folderSummary = itemLayers.first(where: \.isFolder).map { folderLayer in
            "folder \"\(folderLayer.item?.title ?? "")\" square \(NSStringFromRect(folderLayer.folderBackdropFrame)) with \(folderLayer.thumbnailLayers.count) thumbnail layer(s), first \(folderLayer.thumbnailLayers.first.map { NSStringFromRect($0.frame) } ?? "none")"
        } ?? "no folder"
        return "grid \(gridClassName) \(NSStringFromRect(firstGrid.gridLayer.frame)), \(itemLayers.count)/\(firstGrid.items.count) items, titles \(textClassName), \(iconCount) with an image; first \(describe(itemLayers.first)); last \(describe(itemLayers.last)); \(folderSummary)"
    }

    /// The search field, for the self-check's log: with the glass option, the capsule collapsed and expanded in
    /// the springboard layer and whether its glass could be built; without it, 15's field.
    var searchFieldDescription: String {
        guard style.contains(.glass) else {
            return "search field \(NSStringFromRect(metrics.searchFieldFrame)), macOS 15's"
        }
        let placeholderWidth = SpringboardTypography.width(of: SpringboardStrings.search, in: SpringboardTypography.searchCapsulePlaceholderFont)
        let isGlass = (searchFieldLayer as? SpringboardSearchCapsuleLayer)?.glassLayer.isGlass ?? false
        return "search capsule collapsed \(NSStringFromRect(metrics.searchCapsuleCollapsedFrame(placeholderWidth: placeholderWidth))) expanded \(NSStringFromRect(metrics.searchCapsuleExpandedFrame)), \(isGlass ? "glass" : "no glass, macOS 15's blur instead")"
    }

    /// The geometry, for the log: where the grid starts, and the room it leaves the Dock — not the Dock's own
    /// geometry, which the standalone app's self-check logs on its own.
    var geometryDescription: String {
        "springboard \(NSStringFromRect(metrics.springboardFrame)), page \(Int(metrics.pageSize.width))×\(Int(metrics.pageSize.height)), cell \(Int(metrics.cellSize.width))×\(Int(metrics.cellSize.height)), icon \(Int(metrics.iconSide)), \(pageCount) page(s), Dock room \(metrics.input.dockOrientation.rawValue) \(Int(metrics.input.dockThickness)), notch \(Int(metrics.input.notchHeight))"
    }
}

// MARK: - Input methods

/// The host's own input methods, where it has them (the standalone app): they type into the field
/// edited here, and what they compose shows underlined in place of the selection until they commit it.
extension SpringboardInterface: SpringboardInputMethodClient {
    /// Offers the key being handled to the host's input methods — every key while they compose, and
    /// otherwise only a key that types — and returns whether they took it.
    fileprivate func offerKeyToInputMethod(isComposing: Bool, command: SpringboardTextEditingCommand?) -> Bool {
        guard let inputMethod = SpringboardHostSystem.host.inputMethod else { return false }
        if !isComposing {
            guard case .insert = command else { return false }
        }
        return inputMethod.handleCurrentEvent()
    }

    /// Takes what either field is composing as typed. The input methods are told unless they asked for it.
    fileprivate func commitInputMethodComposition(tellingInputMethod: Bool = true) {
        var didCommit = false
        if var editor = renaming, editor.editing.hasMarkedText {
            editor.commitMarkedText()
            showRenaming(editor)
            didCommit = true
        }
        if searchEditor.editing.hasMarkedText {
            let textBefore = searchText
            searchEditor.commitMarkedText()
            if searchText != textBefore {
                searchTextDidChange()
            } else {
                searchFieldLayer.show(searchEditor.editing)
            }
            didCommit = true
        }
        if didCommit, tellingInputMethod {
            SpringboardHostSystem.host.inputMethod?.discardComposition()
        }
    }

    /// The field taking text: the name while a folder is renamed, the search field while none is open.
    private var inputMethodEditing: SpringboardTextEditing? {
        if let renaming {
            return renaming.editing
        }
        return folderPanel == nil ? searchEditor.editing : nil
    }

    var inputMethodText: String? {
        inputMethodEditing?.displayText
    }

    var inputMethodSelectedRange: NSRange {
        guard let editing = inputMethodEditing else { return NSRange(location: NSNotFound, length: 0) }
        return editing.displayUTF16Range(ofCharacters: editing.displaySelectedRange)
    }

    var inputMethodMarkedRange: NSRange? {
        guard let editing = inputMethodEditing, let markedRange = editing.displayMarkedRange else { return nil }
        return editing.displayUTF16Range(ofCharacters: markedRange)
    }

    func inputMethodInsert(_ text: String) {
        if var editor = renaming {
            editor.apply(.insert(text), pasteboard: SystemPasteboard())
            showRenaming(editor)
        } else if folderPanel == nil {
            applySearchFieldCommand(.insert(text))
        }
    }

    func inputMethodSetMarkedText(_ text: String, selectedUTF16Range: NSRange) {
        let selectedRange = SpringboardTextEditing.characterRange(ofUTF16Range: selectedUTF16Range, in: text)
        if var editor = renaming {
            editor.setMarkedText(text, selectedRange: selectedRange)
            showRenaming(editor)
        } else if folderPanel == nil {
            activateSearchField()
            searchEditor.setMarkedText(text, selectedRange: selectedRange)
            searchFieldLayer.show(searchEditor.editing)
        }
    }

    func inputMethodCommitMarkedText() {
        commitInputMethodComposition(tellingInputMethod: false)
    }

    func inputMethodCaretRect() -> CGRect? {
        if renaming != nil, let folderPanel {
            let editorLayer = folderPanel.titleEditorLayer
            return editorLayer.convert(editorLayer.caretFrame, to: containerLayer)
        }
        guard folderPanel == nil else { return nil }
        return searchFieldLayer.convert(searchFieldLayer.caretFrame, to: containerLayer)
    }
}
