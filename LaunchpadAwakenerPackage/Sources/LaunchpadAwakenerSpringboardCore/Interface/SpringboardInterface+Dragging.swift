import CoreGraphics
import Foundation
import QuartzCore
import UniformTypeIdentifiers

/// One icon being dragged; macOS 15's `ECSBDragCapture` with its stack of `ECSB*DragState`s, flattened.
///
/// The item's layer leaves its grid for the top of the container and follows the pointer, 1.1 times
/// larger. The page it is over is kept as an arrangement — that page's items in their new order, the
/// dragged one included — and the other icons are moved to match. Nothing is written until the drop.
@MainActor
final class SpringboardDragSession {
    let item: LaunchpadItem
    let itemLayer: SpringboardItemLayer
    let sourceContext: SpringboardInterface.GridContext
    let sourcePageIndex: Int
    let sourceItemIndex: Int
    /// For an application dragged out of a folder, the folder, and the main page it is on: unless that
    /// folder is open, a cancel sends the icon back into the folder's icon there.
    let sourceFolderIdentifier: LaunchpadItemIdentifier?
    let sourceFolderPageIndex: Int?
    /// The pointer's offset from the dragged cell's centre.
    let grabOffset: CGPoint

    var context: SpringboardInterface.GridContext
    var pageIndex: Int
    /// The current page's items as rearranged so far, the dragged one at `currentIndex`.
    var arrangement: [LaunchpadItem]
    /// The layers of `arrangement`; nil where the dragged item is.
    var arrangedLayers: [SpringboardItemLayer?]
    var currentIndex: Int
    var hasRearranged = false
    /// Whether the dragged icon has been over the open folder's panel; leaving it then closes the folder.
    var wasInsideFolderPanel: Bool
    /// For an icon carried into an iOS-style folder held open, while it has not reached the panel yet: how
    /// far from the panel it was carried in. The small panel opens in the middle of the main pages, away
    /// from the folder's icon, so the icon starts outside it; it leaves the folder only by moving half a
    /// cell farther away than that.
    var folderPanelApproachDistance: CGFloat?
    /// Whether the current page — of the springboard or the open folder — was added past the last one
    /// during this drag.
    var isOnNewLastPage = false

    /// Set once the icon is let go: the drop is animating, and input waits until it ends.
    var isEnding = false
    /// A release that came while a folder was opening or closing; carried out once it has.
    var pendingDrop: (location: CGPoint, timestamp: UInt64)?
    /// Set from leaving a folder until its icon is back on the main page, 250 ms after it closed.
    var isWaitingForFolderToClose = false
    /// Set while a dragged search result waits for the results to fade out and its page to come in, as
    /// 15's `-[ECSBDragCapture _cancelFiltering]` (15.5 `0x1000B414C`) made it wait: the icon follows the
    /// pointer, nothing else responds.
    var isLeavingSearch = false
    /// An Escape that came while leaving the search; carried out once the page is in.
    var isCancelPending = false
    /// Whether the drag has arranged the main page around itself while starting from a folder: a search
    /// result joining the page, or an icon carried out of the folder. A cancel back into that folder puts
    /// the main page back as stored.
    var hasArrangedMainPage = false

    /// The main page as it was when a folder opened under the dragged icon: its icons, with a gap where
    /// the dragged one was. If the drag ends in the folder, the gap stays until the folder closes.
    var mainPageArrangement: (pageIndex: Int, arrangedLayers: [SpringboardItemLayer?])?
    /// The application held over until a new folder opened around it, with the folder's name; the folder
    /// is stored only by the drop.
    var unsavedFolderTarget: (application: LaunchpadApplication, title: String)?
    /// Set once the drag has left the new folder it started in with one application: the drop dissolves
    /// that folder in the stored layout as well.
    var dissolvesSourceFolder = false

    /// The Dock as a place to drop the icon, asked for once as the drag starts; see
    /// `SpringboardInterface+DockDropping.swift`.
    let dockDropTarget: (any SpringboardDockDropTarget)?
    /// Set while the pointer is on the Dock: the Dock has the icon, which rides above it dimmed to half,
    /// and nothing in the springboard responds to where it is.
    var isOverDock = false
    /// The Dock keeping a gap open for the dragged application; nil off the Dock, for a folder, or where
    /// the Dock cannot.
    var dockDrag: (any SpringboardDockDrag)?
    /// The window above the Dock the icon rides in for the whole drag, made as it is picked up, and the
    /// layer in it laid out like ``SpringboardInterface/containerLayer``; nil where the host offers none.
    var dragWindow: (window: any SpringboardDragWindow, containerLayer: CALayer)?
    /// What letting go on the Dock did, from the release there until the springboard has put the icon back.
    var dockDropResult: SpringboardDockDropResult?

    var lastLocation: CGPoint
    var lastTimestamp: UInt64
    var hoverTarget: (index: Int, itemLayer: SpringboardItemLayer)?
    var settleTask: Task<Void, Never>?
    var springLoadingTask: Task<Void, Never>?
    var edgeTask: Task<Void, Never>?
    var edgeDirection: Int?

    /// - Parameter origin: Where the item really is; the drag starts from there. For a search result that
    ///   is not the results it was picked up in.
    init(
        item: LaunchpadItem,
        itemLayer: SpringboardItemLayer,
        context: SpringboardInterface.GridContext,
        pageIndex: Int,
        itemIndex: Int,
        arrangement: [LaunchpadItem],
        arrangedLayers: [SpringboardItemLayer?],
        grabOffset: CGPoint,
        location: CGPoint,
        timestamp: UInt64,
        origin: SpringboardDragging.Location,
        dockDropTarget: (any SpringboardDockDropTarget)?
    ) {
        self.item = item
        self.dockDropTarget = dockDropTarget
        self.itemLayer = itemLayer
        switch origin {
        case let .mainPage(originPageIndex, originItemIndex):
            sourceContext = .main
            sourcePageIndex = originPageIndex
            sourceItemIndex = originItemIndex
            sourceFolderIdentifier = nil
            sourceFolderPageIndex = nil
        case let .folder(folderIdentifier, mainPageIndex, folderPageIndex, indexInFolder):
            sourceContext = .folder
            sourcePageIndex = folderPageIndex
            sourceItemIndex = indexInFolder
            sourceFolderIdentifier = folderIdentifier
            sourceFolderPageIndex = mainPageIndex
        }
        self.grabOffset = grabOffset
        self.context = context
        self.pageIndex = pageIndex
        self.arrangement = arrangement
        self.arrangedLayers = arrangedLayers
        currentIndex = itemIndex
        wasInsideFolderPanel = context == .folder
        lastLocation = location
        lastTimestamp = timestamp
    }

    func cancelTimers() {
        settleTask?.cancel()
        springLoadingTask?.cancel()
        edgeTask?.cancel()
        edgeDirection = nil
    }

    /// Leaves the Dock as it was and takes the window above it away: the drag is over. The icon must have
    /// left that window already.
    func endDockInteraction() {
        dockDrag?.cancel()
        dockDrag = nil
        dragWindow?.window.orderOut()
        dragWindow = nil
    }
}

extension SpringboardInterface {
    // MARK: - Starting

    func beginDrag(
        of itemLayer: SpringboardItemLayer,
        context: GridContext,
        pageIndex: Int,
        itemIndex: Int,
        startLocation: CGPoint,
        location: CGPoint,
        timestamp: UInt64
    ) {
        guard
            !isAnimatingFolder,
            let item = itemLayer.item,
            let pageGrid = pages(for: context).currentPageGrid,
            let itemSuperlayer = itemLayer.superlayer
        else {
            itemLayer.isDarkened = false
            return
        }
        // The drag starts from where the item really is: a search result from its application's place.
        let origin: SpringboardDragging.Location
        if isShowingSearchResults {
            guard let resultOrigin = SpringboardDragging.location(of: item.identifier, in: layout) else {
                itemLayer.isDarkened = false
                return
            }
            origin = resultOrigin
        } else if context == .folder, let folderPanel {
            origin = .folder(folderPanel.folder.identifier, mainPageIndex: mainPages.currentPageIndex, pageIndex: pageIndex, itemIndex: itemIndex)
        } else {
            origin = .mainPage(pageIndex: pageIndex, itemIndex: itemIndex)
        }
        let frameInContainer = itemSuperlayer.convert(itemLayer.frame, to: containerLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Picked up while the iOS style still flies the icons in: it follows the pointer from now on.
        let wasFlying = SpringboardFlyIn.stopFlying(itemLayer)
        itemLayer.removeFromSuperlayer()
        itemLayer.frame = frameInContainer
        containerLayer.addSublayer(itemLayer)
        CATransaction.commit()
        CATransaction.begin()
        // Magnified with the default animation, a flying icon would set out from where its flight shows it
        // until the next commit, and slide in from there; it grows at once instead.
        if wasFlying {
            CATransaction.setDisableActions(true)
        }
        itemLayer.isMagnified = true
        CATransaction.commit()
        // In jiggle mode 15 stopped the icon being dragged from shaking until it was put down.
        itemLayer.isHeldStill = true

        var arrangedLayers: [SpringboardItemLayer?] = pageGrid.itemLayers
        if arrangedLayers.indices.contains(itemIndex) {
            arrangedLayers[itemIndex] = nil
        }
        dragSession = SpringboardDragSession(
            item: item,
            itemLayer: itemLayer,
            context: context,
            pageIndex: pageIndex,
            itemIndex: itemIndex,
            arrangement: pageGrid.items,
            arrangedLayers: arrangedLayers,
            grabOffset: CGPoint(x: frameInContainer.midX - startLocation.x, y: frameInContainer.midY - startLocation.y),
            location: location,
            timestamp: timestamp,
            origin: origin,
            dockDropTarget: resolveDockDropTarget()
        )
        carryDraggedIconAboveDock()
        if isShowingSearchResults {
            leaveSearchForDraggedResult()
        }
        continueDrag(to: location, timestamp: timestamp)
    }

    /// The first move of a dragged search result ends the search, as 15's did (`-[ECSBDragCapture
    /// _cancelFiltering]`, 15.5 `0x1000B414C`, and its completion blocks `0x1000B42B8` and `0x1000B4388`):
    /// the results fade out, the search is cleared, the page shown before it comes back with the result's
    /// application after its other items, and the page fades in.
    private func leaveSearchForDraggedResult() {
        guard let dragSession else { return }
        dragSession.isLeavingSearch = true
        // Wherever it ends up, the application moves from where it is.
        dragSession.hasRearranged = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dragSession === dragSession, dragSession.isLeavingSearch else { return }
                self.joinPageBeforeSearch(dragSession)
            }
        }
        mainPages.scrollLayer.opacity = 0
        CATransaction.commit()
    }

    private func joinPageBeforeSearch(_ dragSession: SpringboardDragSession) {
        clearSearch()
        // The application's own icons leave the pages, as 15 took them out (`removeItemLayer:`); the
        // dragged icon stands for it. A folder it is in keeps showing it until the drop.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for itemLayer in mainPages.itemLayers where itemLayer.item?.identifier == dragSession.item.identifier {
            itemLayer.removeFromSuperlayer()
        }
        CATransaction.commit()
        if let pageGrid = mainPages.currentPageGrid {
            let joined = SpringboardDragging.arrangement(
                joining: dragSession.item,
                page: zip(pageGrid.items, pageGrid.itemLayers).map { (item: $0, layer: $1) },
                capacity: pageGrid.capacity
            )
            dragSession.context = .main
            dragSession.pageIndex = mainPages.currentPageIndex
            dragSession.arrangement = joined.items
            dragSession.arrangedLayers = joined.layers
            dragSession.currentIndex = joined.index
            dragSession.hasArrangedMainPage = true
            animateArrangement()
        }
        dragSession.isLeavingSearch = false
        mainPages.scrollLayer.opacity = 1
        if dragSession.isCancelPending {
            cancelDrag()
        } else if dragSession.pendingDrop != nil {
            performPendingDrop()
        } else {
            // 15 left the page alone until the next move; a pointer still moving fast keeps it so.
            evaluateDragOnceSettled()
        }
    }

    // MARK: - Moving

    func continueDrag(to location: CGPoint, timestamp: UInt64) {
        guard let dragSession, !dragSession.isEnding else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dragSession.itemLayer.position = CGPoint(x: location.x + dragSession.grabOffset.x, y: location.y + dragSession.grabOffset.y)
        CATransaction.commit()

        let speed = SpringboardDragging.speed(
            from: dragSession.lastLocation,
            to: location,
            elapsedNanoseconds: timestamp > dragSession.lastTimestamp ? timestamp - dragSession.lastTimestamp : 0
        )
        dragSession.lastLocation = location
        dragSession.lastTimestamp = timestamp
        // On the Dock the icon is the Dock's; the springboard responds again once it is back.
        if trackDock(at: location) {
            return
        }
        // Every move is looked at, as 15 asked for the drag's state on each (`-[ECSBDragCapture
        // leftMouseDragged:in:]`, 15.5 `0x1000B6058`); while the pointer is fast, only what that undoes happens
        // now, and anything new once the pointer slows down or rests.
        if speed >= SpringboardDragging.settlingSpeedThreshold {
            evaluateDrag(appliesNewState: false)
            evaluateDragOnceSettled()
        } else {
            dragSession.settleTask?.cancel()
            evaluateDrag(appliesNewState: true)
        }
    }

    /// Responds to where the dragged icon is once no move has come for the settling delay.
    private func evaluateDragOnceSettled() {
        guard let dragSession else { return }
        dragSession.settleTask?.cancel()
        dragSession.settleTask = Task { [weak self] in
            try? await Task.sleep(for: SpringboardDragging.settlingDelay)
            guard !Task.isCancelled else { return }
            self?.evaluateDrag(appliesNewState: true)
        }
    }

    /// Decides what the dragged icon's position means, in 15's order (`-[ECSBDragCapture
    /// _dragStateForEvent:itemFrame:]`, 15.5 `0x1000B50B0`): leaving the open folder, an edge, another icon
    /// to drop onto, then a new place on the page. Reaching another icon's picture holds the dragged one over
    /// it; from the next move on, a new place is looked for as if it were not, so the icon held over gives
    /// way once the dragged one is more than a cell from its own place — past the middle of a neighbour.
    ///
    /// - Parameter appliesNewState: False while the pointer moves fast: what 15 undid as it looked —
    ///   letting go of an icon held over for another cell, giving up a page turn back over the grid —
    ///   still happens, but nothing new starts. 15 cancelled those inside the state lookup and put off only
    ///   applying the state it returned.
    private func evaluateDrag(appliesNewState: Bool) {
        guard
            let dragSession,
            !dragSession.isEnding,
            !dragSession.isWaitingForFolderToClose,
            !dragSession.isLeavingSearch,
            !dragSession.isOverDock,
            !isAnimatingFolder
        else { return }
        let cellCenter = dragSession.itemLayer.position

        if let folderPanel {
            let iconRect = rectInContainer(dragSession.itemLayer.iconFrame, of: dragSession.itemLayer)
            let panelRect = panelRectInContainer(of: folderPanel)
            if iconRect.intersects(panelRect) {
                dragSession.wasInsideFolderPanel = true
                dragSession.folderPanelApproachDistance = nil
            } else if let approachDistance = dragSession.folderPanelApproachDistance {
                // Carried into an iOS-style folder from outside its panel: nothing on the panel's pages
                // responds until the icon is over it, and moving away leaves.
                if appliesNewState, Self.distance(from: cellCenter, to: panelRect) > approachDistance + metrics.cellSize.width / 2 {
                    leaveFolder()
                }
                return
            } else if dragSession.wasInsideFolderPanel {
                if appliesNewState {
                    leaveFolder()
                }
                return
            }
        }

        let pages = pages(for: dragSession.context)
        guard let pageGrid = pages.currentPageGrid else { return }
        let gridFrame = pageGrid.gridLayer.convert(pageGrid.gridLayer.bounds, to: containerLayer)
        let edgeDirection: Int? = cellCenter.x < gridFrame.minX ? -1 : (cellCenter.x > gridFrame.maxX ? 1 : nil)
        if let edgeDirection {
            // With a turn waiting at this edge, 15 kept looking for a new place below; one found replaced
            // the turn, and the next move asked for it again.
            guard dragSession.edgeDirection == edgeDirection else {
                if appliesNewState {
                    scheduleEdgePageTurn(direction: edgeDirection)
                }
                return
            }
        } else {
            cancelEdgePageTurn()
        }

        let pointFromTopLeft = pageGrid.pointFromTopLeft(containerLayer.convert(cellCenter, to: pageGrid.gridLayer))
        // An item pushed past a full page waits to spill over; the grid ends at its capacity.
        let itemCount = min(dragSession.arrangement.count, pageGrid.capacity)
        let targetIndex = SpringboardDragging.itemIndex(
            at: pointFromTopLeft,
            cellSize: pageGrid.cellSize,
            columnCount: pageGrid.columnCount,
            itemCount: itemCount,
            currentIndex: nil,
            usesHysteresis: false
        )
        if targetIndex == dragSession.currentIndex {
            // Back over its own cell, the icon holds over nothing. 15 kept the hold there, and letting go
            // made a folder with an icon the pointer had left.
            endHover()
        } else if let hoverTarget = dragSession.hoverTarget {
            // 15 kept holding over an icon while the dragged one stayed in that icon's cell, on its picture or
            // not, and let go of it for any other cell — then looked for a new place below, never for another
            // icon to hold over in the same move.
            if hoverTarget.index != targetIndex {
                endHover()
            }
        } else if dragSession.context == .main, folderPanel == nil, case .application = dragSession.item,
                  dragSession.arrangedLayers.indices.contains(targetIndex),
                  let targetLayer = dragSession.arrangedLayers[targetIndex],
                  targetLayer.convert(targetLayer.iconFrame, to: containerLayer).contains(cellCenter)
        {
            if appliesNewState {
                hover(over: targetIndex, targetLayer: targetLayer)
            }
            return
        }

        // Held over another icon or not, the others make room once the icon is more than a cell from its
        // place; making room ends a hold, and a turn waiting at an edge, as 15's `ECSBMoveItemDragState`
        // replaced its `OpenGroup` or `ChangePage` state.
        let newIndex = SpringboardDragging.itemIndex(
            at: pointFromTopLeft,
            cellSize: pageGrid.cellSize,
            columnCount: pageGrid.columnCount,
            itemCount: itemCount,
            currentIndex: dragSession.currentIndex,
            usesHysteresis: true
        )
        if appliesNewState, newIndex != dragSession.currentIndex {
            endHover()
            cancelEdgePageTurn()
            moveDraggedItem(to: newIndex)
        }
    }

    /// The open folder's panel, in the container.
    private func panelRectInContainer(of folderPanel: any SpringboardOpenFolder) -> CGRect {
        folderPanel.folderLayer.convert(folderPanel.panelFrame, to: containerLayer)
    }

    /// How far `point` is from `rect`; 0 inside it.
    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let horizontalDistance = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let verticalDistance = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(horizontalDistance, verticalDistance)
    }

    private func moveDraggedItem(to newIndex: Int) {
        guard let dragSession else { return }
        let item = dragSession.arrangement.remove(at: dragSession.currentIndex)
        dragSession.arrangement.insert(item, at: newIndex)
        let layer = dragSession.arrangedLayers.remove(at: dragSession.currentIndex)
        dragSession.arrangedLayers.insert(layer, at: newIndex)
        dragSession.currentIndex = newIndex
        dragSession.hasRearranged = true
        animateArrangement()
    }

    /// Moves every icon of the current page to its place in the arrangement, making room in 0.4 s unless
    /// told otherwise; icons pushed past the page's capacity hide until they spill over on the drop.
    func animateArrangement(duration: CFTimeInterval = SpringboardDragging.makeRoomDuration, completion: (@MainActor () -> Void)? = nil) {
        guard let dragSession, let pageGrid = pages(for: dragSession.context).currentPageGrid else {
            completion?()
            return
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        if let completion {
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated {
                    completion()
                }
            }
        }
        for (index, layer) in dragSession.arrangedLayers.enumerated() {
            guard let layer else { continue }
            // Not `frame`: an icon may be scaled at this moment, a folder dissolving for one.
            layer.setUntransformedFrame(pageGrid.cellFrame(at: index))
            layer.opacity = index < pageGrid.capacity ? 1 : 0
        }
        CATransaction.commit()
    }

    // MARK: - Dropping onto another icon

    private func hover(over targetIndex: Int, targetLayer: SpringboardItemLayer) {
        guard let dragSession, dragSession.hoverTarget?.index != targetIndex else { return }
        endHover()
        dragSession.hoverTarget = (targetIndex, targetLayer)
        targetLayer.isDropTarget = true
        // 15 stopped the icon held over from shaking, and let it shake again once left.
        targetLayer.isHeldStill = true
        dragSession.itemLayer.isMagnified = false
        dragSession.itemLayer.labelLayer.opacity = 0
        // Holding on opens a folder, or turns an application into a new folder and opens that.
        dragSession.springLoadingTask = Task { [weak self] in
            try? await Task.sleep(for: SpringboardDragging.springLoadingDelay)
            guard !Task.isCancelled, let self else { return }
            switch targetLayer.item {
            case .folder(let folder):
                self.springLoad(folder, folderItemLayer: targetLayer)
            case .application(let application):
                self.springLoadNewFolder(around: application, targetLayer: targetLayer)
            case .none:
                break
            }
        }
    }

    func endHover() {
        guard let dragSession, let hoverTarget = dragSession.hoverTarget else { return }
        dragSession.springLoadingTask?.cancel()
        dragSession.hoverTarget = nil
        hoverTarget.itemLayer.isDropTarget = false
        hoverTarget.itemLayer.isHeldStill = false
        dragSession.itemLayer.isMagnified = true
    }

    /// Opens a held-over folder and carries the dragged icon into it, placed after the last item of its
    /// first page. The dragged icon's cell on the main page stays empty meanwhile, as 15 left it.
    private func springLoad(_ folder: LaunchpadFolder, folderItemLayer: SpringboardItemLayer) {
        guard let dragSession, folderPanel == nil, !isAnimatingFolder else { return }
        endHover()
        cancelEdgePageTurn()
        dragSession.mainPageArrangement = (dragSession.pageIndex, dragSession.arrangedLayers)
        openFolder(folder, from: folderItemLayer) { [weak self] in
            self?.carryDraggedItemIntoOpenFolder()
        }
        keepDraggedIconOnTop()
    }

    /// Once a folder opened under the dragged icon: the icon belongs to the folder's current page now,
    /// after its last item.
    func carryDraggedItemIntoOpenFolder() {
        guard let dragSession, !dragSession.isEnding, let folderPanel, let currentPage = folderPanel.pages.currentPageGrid else { return }
        // An application carried back into its own folder — a search result held over it — leaves its own
        // icons there; the dragged one stands for it, as on the main pages.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for itemLayer in folderPanel.pages.itemLayers where itemLayer.item?.identifier == dragSession.item.identifier {
            itemLayer.removeFromSuperlayer()
        }
        CATransaction.commit()
        let joined = SpringboardDragging.arrangement(
            joining: dragSession.item,
            page: zip(currentPage.items, currentPage.itemLayers).map { (item: $0, layer: $1) },
            capacity: currentPage.capacity
        )
        dragSession.context = .folder
        dragSession.pageIndex = folderPanel.pages.currentPageIndex
        dragSession.isOnNewLastPage = false
        dragSession.arrangement = joined.items
        dragSession.arrangedLayers = joined.layers
        dragSession.currentIndex = joined.index
        dragSession.wasInsideFolderPanel = true
        dragSession.folderPanelApproachDistance = nil
        if style.contains(.iOSFolders) {
            // The small panel opened in the middle, most likely away from the icon: until the icon gets
            // over it, moving off does not count as leaving it.
            let iconRect = rectInContainer(dragSession.itemLayer.iconFrame, of: dragSession.itemLayer)
            let panelRect = panelRectInContainer(of: folderPanel)
            if !iconRect.intersects(panelRect) {
                dragSession.folderPanelApproachDistance = Self.distance(from: dragSession.itemLayer.position, to: panelRect)
            }
        }
        dragSession.hasRearranged = true
        keepDraggedIconOnTop()
        performPendingDrop()
    }

    /// Puts the dragged icon back on top of everything, the open folder's panel included. In the window
    /// above the Dock it is on top of everything already.
    func keepDraggedIconOnTop() {
        guard let dragSession, dragSession.dragWindow == nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.addSublayer(dragSession.itemLayer)
        CATransaction.commit()
    }

    /// Carries out a release that came while a folder was opening or closing.
    func performPendingDrop() {
        guard let dragSession, let pendingDrop = dragSession.pendingDrop else { return }
        dragSession.pendingDrop = nil
        endDrag(at: pendingDrop.location, timestamp: pendingDrop.timestamp)
    }

    /// The dragged icon left the open folder: close it and carry the icon to the end of the main page —
    /// onto its last cell when the page is full (`-[ECSBCloseGroupDragState beginTransition]`,
    /// 15.5 `0x10011FE08`). 250 ms after the folder has closed, the main page closes the gap the icon may
    /// have left there, and a folder left empty — or a new one left one application — dissolves into it.
    /// A folder jiggling hands its jiggling on to the main pages, as 15's did.
    private func leaveFolder() {
        guard let dragSession, let folderPanel else { return }
        cancelEdgePageTurn()
        let folderItemLayer = self.folderItemLayer(of: folderPanel.folder)
        let remainingApplications = folderPanel.folder.applications.filter { $0.identifier != dragSession.item.identifier }
        // 15 took a folder away only once empty, and a new one once a drag left it one application
        // (`-[ECSBGroup canBeRemoved]`, 15.5 `0x1000A1DA0`, counting the dragged one still in it).
        let dissolves = remainingApplications.isEmpty || (folderPanel.isNew && remainingApplications.count <= 1)
        // A new folder the drag started in is stored already: the drop dissolves it there too. One made
        // during this drag never was, and leaves nothing to undo.
        if dissolves, !remainingApplications.isEmpty, dragSession.sourceContext == .folder,
           dragSession.sourceFolderIdentifier == folderPanel.folder.identifier
        {
            dragSession.dissolvesSourceFolder = true
        }
        // The main pages carry on as the folder was (`beginTransition` reads the folder's `deleting`
        // before closing it and gives it to the main pager).
        let wasJiggling = folderPanel.pages.isJiggling
        if let folderItemLayer, remainingApplications.count != folderPanel.folder.applications.count {
            // The folder's icon shows the folder without the dragged application as it closes, as 15
            // refreshed it (`-[ECSBGroupLayer prepareForAnimatedHide]`, 15.5 `0x10004E404`).
            let remainingFolder = folderPanel.folder.removing(dragSession.item.identifier)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            folderItemLayer.configure(with: .folder(remainingFolder), metrics: metrics, scale: scale)
            putIcons(in: folderItemLayer)
            folderItemLayer.layoutIfNeeded()
            CATransaction.commit()
        }
        // The main page as a drag left it when the folder opened — this drag, or the one whose drop opened
        // the folder by itself; its gap is dropped below. This drag now moves the main page, so the gap no
        // longer waits for the folder to close.
        let mainPageArrangement = dragSession.mainPageArrangement ?? mainPagePlaceholder
        mainPagePlaceholder = nil
        dragSession.isWaitingForFolderToClose = true
        dragSession.folderPanelApproachDistance = nil
        dragSession.unsavedFolderTarget = nil
        dragSession.mainPageArrangement = nil
        closeFolder()
        mainPages.isJiggling = wasJiggling

        if let mainPage = mainPages.currentPageGrid {
            var arrangement: [LaunchpadItem]
            var arrangedLayers: [SpringboardItemLayer?]
            if let mainPageArrangement, mainPageArrangement.pageIndex == mainPages.currentPageIndex {
                let stashedLayers = mainPageArrangement.arrangedLayers.compactMap { $0 }.filter { $0.item != nil }
                arrangedLayers = stashedLayers
                arrangement = stashedLayers.compactMap(\.item)
            } else {
                arrangement = mainPage.items
                arrangedLayers = mainPage.itemLayers
            }
            if let draggedIndex = arrangement.firstIndex(where: { $0.identifier == dragSession.item.identifier }) {
                arrangement.remove(at: draggedIndex)
                arrangedLayers.remove(at: draggedIndex)
            }
            if dissolves, let folderItemLayer, let folderIndex = arrangedLayers.firstIndex(where: { $0 === folderItemLayer }) {
                if let remainingApplication = remainingApplications.first {
                    arrangement[folderIndex] = .application(remainingApplication)
                } else {
                    arrangement.remove(at: folderIndex)
                    arrangedLayers.remove(at: folderIndex)
                }
            }
            let insertionIndex = min(arrangement.count, mainPage.capacity - 1)
            arrangement.insert(dragSession.item, at: insertionIndex)
            arrangedLayers.insert(nil, at: insertionIndex)
            dragSession.context = .main
            dragSession.pageIndex = mainPages.currentPageIndex
            dragSession.isOnNewLastPage = mainPages.currentPageIndex >= layout.pages.count
            dragSession.arrangement = arrangement
            dragSession.arrangedLayers = arrangedLayers
            dragSession.currentIndex = insertionIndex
            dragSession.wasInsideFolderPanel = false
            dragSession.hasRearranged = true
            dragSession.hasArrangedMainPage = true
        }

        // The panel closes in 0.25 s; 250 ms later the main page moves (`Pager_hideGroupAfter250ms`).
        DispatchQueue.main.asyncAfter(deadline: .now() + SpringboardFolderPanel.animationDuration + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.dragSession === dragSession, !dragSession.isEnding else { return }
                dragSession.isWaitingForFolderToClose = false
                self.animateArrangement(duration: SpringboardFolderPanel.animationDuration)
                if dissolves, let folderItemLayer {
                    self.dissolveFolderIcon(folderItemLayer, into: remainingApplications.first)
                }
                self.performPendingDrop()
            }
        }
    }

    private func removeDraggedItemFromArrangement() {
        guard let dragSession else { return }
        dragSession.arrangement.remove(at: dragSession.currentIndex)
        dragSession.arrangedLayers.remove(at: dragSession.currentIndex)
        dragSession.currentIndex = dragSession.arrangement.count
        animateArrangement()
    }

    // MARK: - Edges

    private func scheduleEdgePageTurn(direction: Int) {
        guard let dragSession, dragSession.edgeDirection != direction else { return }
        endHover()
        cancelEdgePageTurn()
        dragSession.edgeDirection = direction
        dragSession.edgeTask = Task { [weak self] in
            try? await Task.sleep(for: SpringboardDragging.edgePageTurnDelay)
            var isFirstTurn = true
            while !Task.isCancelled {
                self?.turnPageWhileDragging(direction: direction, isFirstTurn: isFirstTurn)
                isFirstTurn = false
                try? await Task.sleep(for: SpringboardDragging.edgePageTurnRepeatInterval)
            }
        }
    }

    func cancelEdgePageTurn() {
        dragSession?.edgeTask?.cancel()
        dragSession?.edgeDirection = nil
    }

    /// Carries the dragged icon to the end of the neighbouring page, of the springboard or the open folder.
    ///
    /// Past the last page, 15's first turn of a hold asked its pager for a page that was not there, which
    /// it ignored, so the icon only went to the end of its own page; the turns repeated after it add a
    /// page if this one holds anything else (`ChangePageDragState_timerTick_700ms_750ms`, 15.5
    /// `0x10004FDAC`; a folder's by `-[ECSBGroup addPageForPager:]`, `0x1000A31CC`). A folder not stored
    /// yet turns no page.
    ///
    /// - Parameter isFirstTurn: Whether this is the first turn since the icon reached the edge.
    func turnPageWhileDragging(direction: Int, isFirstTurn: Bool) {
        guard let dragSession, !isAnimatingFolder else { return }
        if dragSession.context == .folder, folderPanel?.folder.isUnsaved ?? true {
            return
        }
        let pages = pages(for: dragSession.context)
        let targetPageIndex = dragSession.pageIndex + direction
        guard targetPageIndex >= 0 else { return }
        if targetPageIndex >= pages.pageGrids.count {
            if isFirstTurn {
                let lastIndex = min(dragSession.arrangement.count, pages.currentPageGrid?.capacity ?? dragSession.arrangement.count) - 1
                if lastIndex >= 0, lastIndex != dragSession.currentIndex {
                    moveDraggedItem(to: lastIndex)
                }
                return
            }
            guard dragSession.arrangement.count > 1 else { return }
            if dragSession.context == .folder, style.contains(.iOSFolders), let folderPanel {
                // The iOS panel's display pages follow the stored order: a page past the last one is a
                // place of its own only when the folder's other applications fill every page shown.
                let otherApplicationPages = SpringboardFolderDisplayPages(
                    folder: folderPanel.folder,
                    leavingOut: dragSession.item.identifier,
                    addsEmptyPageWhenFull: true
                )
                guard otherApplicationPages.pages.count > pages.pageGrids.count else { return }
            }
            let rowCount = dragSession.context == .folder ? folderPanel?.rowCount ?? metrics.input.rowCount : metrics.input.rowCount
            pages.appendEmptyPage(rowCount: rowCount) { [weak self] itemLayer in
                self?.putIcons(in: itemLayer)
            }
        }
        removeDraggedItemFromArrangement()
        pages.turn(toPageAt: targetPageIndex)
        guard let targetPage = pages.currentPageGrid else { return }
        let joined = SpringboardDragging.arrangement(
            joining: dragSession.item,
            page: zip(targetPage.items, targetPage.itemLayers).map { (item: $0, layer: $1) },
            capacity: targetPage.capacity
        )
        dragSession.arrangement = joined.items
        dragSession.arrangedLayers = joined.layers
        dragSession.currentIndex = joined.index
        dragSession.pageIndex = pages.currentPageIndex
        if dragSession.context == .folder, style.contains(.iOSFolders) {
            // The iOS panel shows display pages, not stored ones; its drops map through them and never read this.
            dragSession.isOnNewLastPage = false
        } else {
            let storedPageCount = dragSession.context == .main ? layout.pages.count : folderPanel?.folder.pages.count ?? 0
            dragSession.isOnNewLastPage = targetPageIndex >= storedPageCount
        }
        dragSession.hasRearranged = true
        animateArrangement()
    }


    // MARK: - Dropping

    func endDrag(at location: CGPoint, timestamp: UInt64) {
        guard let dragSession, !dragSession.isEnding else { return }
        // The Dock takes a release on it at once, whatever the springboard is still busy with.
        if dragSession.isOverDock, dragSession.dockDropResult == nil {
            dropOnDock(at: location)
        }
        // A release while a folder opens or closes, or while the search goes, waits for it to finish, as
        // 15's did.
        if isAnimatingFolder || dragSession.isWaitingForFolderToClose || dragSession.isLeavingSearch {
            dragSession.pendingDrop = (location, timestamp)
            return
        }
        dragSession.cancelTimers()
        if let dockDropResult = dragSession.dockDropResult {
            finishDropOnDock(dockDropResult)
            return
        }

        if let hoverTarget = dragSession.hoverTarget, let targetItem = hoverTarget.itemLayer.item {
            dragSession.isEnding = true
            switch targetItem {
            case .application(let targetApplication):
                let title = defaultFolderName(for: targetApplication)
                applyEdit(storedEdit(forDrop: .makeFolder(merging: dragSession.item.identifier, with: targetApplication.identifier, title: title)))
                dropIntoNewFolder(around: targetApplication, targetLayer: hoverTarget.itemLayer, title: title)
            case .folder(let folder):
                applyEdit(storedEdit(forDrop: .moveIntoFolder(dragSession.item.identifier, folder: folder.identifier)))
                dropIntoFolder(folder, folderItemLayer: hoverTarget.itemLayer)
            }
            return
        }

        guard dragSession.hasRearranged || dragSession.context != dragSession.sourceContext else {
            cancelDrag()
            return
        }
        guard let edit = editForDrop(), let pageGrid = pages(for: dragSession.context).currentPageGrid else {
            cancelDrag()
            return
        }
        dragSession.isEnding = true
        applyEdit(storedEdit(forDrop: edit))
        let targetIndex = min(dragSession.currentIndex, max(pageGrid.capacity - 1, 0))
        let cellFrameInGrid = pageGrid.cellFrame(at: targetIndex)
        let gridLayer = pageGrid.gridLayer
        // The layer the grid keeps its items in; it covers the grid exactly.
        let itemsLayer = pageGrid.itemLayers.first?.superlayer ?? gridLayer
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                // Back into the grid until the stored layout replaces the page.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                dragSession.itemLayer.removeFromSuperlayer()
                dragSession.itemLayer.transform = CATransform3DIdentity
                dragSession.itemLayer.frame = cellFrameInGrid
                itemsLayer.addSublayer(dragSession.itemLayer)
                CATransaction.commit()
                self.finishDrag()
            }
        }
        dragSession.itemLayer.isMagnified = false
        dragSession.itemLayer.isDarkened = false
        let targetFrame = gridLayer.convert(cellFrameInGrid, to: containerLayer)
        dragSession.itemLayer.position = CGPoint(x: targetFrame.midX, y: targetFrame.midY)
        CATransaction.commit()
    }

    /// `edit` as the drop stores it: when the drag left the new folder it started in with one application,
    /// that folder is dissolved in the same go, as the springboard showed it dissolving.
    private func storedEdit(forDrop edit: LaunchpadEdit) -> LaunchpadEdit {
        guard let dragSession, dragSession.dissolvesSourceFolder else { return edit }
        return .dissolvingFolder(of: dragSession.item.identifier, after: edit)
    }

    /// What the drop writes, from where the dragged item ended up.
    private func editForDrop() -> LaunchpadEdit? {
        guard let dragSession else { return nil }
        let itemIdentifier = dragSession.item.identifier
        switch dragSession.context {
        case .main:
            if dragSession.isOnNewLastPage {
                return .moveToNewLastPage(itemIdentifier)
            }
            guard layout.pages.indices.contains(dragSession.pageIndex) else { return nil }
            let pageIdentifier = layout.pages[dragSession.pageIndex].identifier
            if dragSession.sourceContext == .folder {
                return .moveOutOfFolder(itemIdentifier, toIndex: dragSession.currentIndex, onPage: pageIdentifier)
            }
            return .move(itemIdentifier, toIndex: dragSession.currentIndex, onPage: pageIdentifier)
        case .folder:
            if let unsavedFolderTarget = dragSession.unsavedFolderTarget {
                // Released in a folder opened by holding over an application: the folder is made now, in
                // the order its panel shows.
                return .makeFolder(
                    merging: itemIdentifier,
                    with: unsavedFolderTarget.application.identifier,
                    title: unsavedFolderTarget.title,
                    draggedItemIndex: dragSession.currentIndex == 0 ? 0 : 1
                )
            }
            guard let folderPanel else { return nil }
            if style.contains(.iOSFolders) {
                return editForDrop(inIOSFolder: folderPanel.folder)
            }
            if dragSession.isOnNewLastPage {
                return .moveToNewFolderPage(itemIdentifier, folder: folderPanel.folder.identifier)
            }
            guard folderPanel.folder.pages.indices.contains(dragSession.pageIndex) else { return nil }
            return .move(itemIdentifier, toIndex: dragSession.currentIndex, onPage: folderPanel.folder.pages[dragSession.pageIndex].identifier)
        }
    }

    /// A drop in the iOS panel, stored where it showed. The panel shows the folder in display pages
    /// of nine over its stored pages; the drop's place is counted along the folder's other applications and
    /// mapped back to a stored page and index (``SpringboardFolderDisplayPages``).
    private func editForDrop(inIOSFolder folder: LaunchpadFolder) -> LaunchpadEdit? {
        guard let dragSession else { return nil }
        let itemIdentifier = dragSession.item.identifier
        let otherApplicationPages = SpringboardFolderDisplayPages(folder: folder, leavingOut: itemIdentifier, addsEmptyPageWhenFull: true)
        let place = Self.placeAmongOtherApplications(of: dragSession, otherApplications: otherApplicationPages.applications)
        let itemsPerDisplayPage = SpringboardFolderDisplayPages.itemsPerDisplayPage
        guard let storedPosition = otherApplicationPages.storedPosition(
            forDisplayPage: place / itemsPerDisplayPage,
            slot: place % itemsPerDisplayPage,
            storedItemsPerPage: metrics.input.rowCount * metrics.input.columnCount
        ) else {
            return .moveToNewFolderPage(itemIdentifier, folder: folder.identifier)
        }
        return .move(itemIdentifier, toIndex: storedPosition.index, onPage: storedPosition.pageIdentifier)
    }

    /// The dragged application's place among the folder's other applications, `otherApplications` in
    /// stored order, as the page it is on shows it: just after the icon before it, or, first on the page,
    /// just before the icon after it. Its display page and slot alone would be one place off on a page
    /// after the one it came from, which still counts it until the drop.
    private static func placeAmongOtherApplications(of dragSession: SpringboardDragSession, otherApplications: [LaunchpadApplication]) -> Int {
        let arrangement = dragSession.arrangement
        let currentIndex = dragSession.currentIndex
        func place(at arrangementIndex: Int) -> Int? {
            guard arrangement.indices.contains(arrangementIndex) else { return nil }
            return otherApplications.firstIndex { $0.identifier == arrangement[arrangementIndex].identifier }
        }
        if let previousPlace = place(at: currentIndex - 1) {
            return previousPlace + 1
        }
        if let nextPlace = place(at: currentIndex + 1) {
            return nextPlace
        }
        // Alone on its page: one added past the last.
        return min(SpringboardFolderDisplayPages.itemsPerDisplayPage * dragSession.pageIndex + currentIndex, otherApplications.count)
    }

    /// 15 named a new folder after the target application's category, or "Untitled".
    func defaultFolderName(for application: LaunchpadApplication) -> String {
        if
            let bundleURL = application.bundleURL,
            let categoryIdentifier = Bundle(url: bundleURL)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String,
            let categoryDescription = UTType(categoryIdentifier)?.localizedDescription
        {
            return categoryDescription
        }
        return Self.untitledFolderName(in: SpringboardHostSystem.host.resourceBundle)
    }

    /// "Untitled" in the Dock's language, from the Dock's own strings; in English without them.
    static func untitledFolderName(in resourceBundle: Bundle?, forPreferences preferences: [String] = Locale.preferredLanguages) -> String {
        SpringboardLocalization.string(forKey: "Untitled", defaultValue: "Untitled", in: resourceBundle, forPreferences: preferences)
    }

    /// Escape, or a drop that changed nothing: everything slides back where it was. A folder the drag
    /// opened closes as usual while the main page is rebuilt from the stored layout. A drop already
    /// animating is left to finish.
    ///
    /// - Parameter slidingBack: False for a release on the Dock, after which 15 put the icon back in its
    ///   place at once (`cancelDrag:0` from `-[ECSBDragCapture leftMouseUp:in:]`, 15.5 `0x1000B65B0`).
    func cancelDrag(slidingBack: Bool = true) {
        guard let dragSession, !dragSession.isEnding else { return }
        // While a dragged search result leaves the search, the cancel waits until its page is in, as 15's
        // waited (`sub_1000B4388`).
        if dragSession.isLeavingSearch {
            dragSession.isCancelPending = true
            return
        }
        dragSession.isEnding = true
        dragSession.cancelTimers()
        // The Dock closes its gap, and the icon is at full opacity again as it goes home.
        leaveDock()
        dragSession.mainPageArrangement = nil
        dragSession.unsavedFolderTarget = nil
        endHover()
        var closingFolder: LaunchpadFolder?
        let (route, closesOpenFolder) = SpringboardDragging.cancelRoute(
            sourceFolder: dragSession.sourceFolderIdentifier,
            openFolder: folderPanel?.folder.identifier,
            hasRearranged: dragSession.hasRearranged
        )
        if let folderPanel, closesOpenFolder {
            closingFolder = folderPanel.folder
            if isAnimatingFolder {
                dismissFolderImmediately()
            } else {
                closeFolder()
            }
        }
        if route == .folderIcon {
            // Dragged out of a folder that has closed since — another one may have opened meanwhile — or
            // out of a closed one as a search result: back into the folder's icon, as 15 did.
            showMainPages(pageIndex: dragSession.sourceFolderPageIndex ?? mainPages.currentPageIndex)
            if let closingFolder, folderPanel != nil {
                hideFolderIcon(of: closingFolder)
            }
            let folderIconLayer = mainPages.itemLayers.first { $0.item?.identifier == dragSession.sourceFolderIdentifier }
                ?? mainPages.itemLayers.first { itemLayer in
                    guard case .folder(let folder) = itemLayer.item else { return false }
                    return folder.applications.contains { $0.identifier == dragSession.item.identifier }
                }
            guard let folderIconLayer, slidingBack else {
                dragSession.itemLayer.removeFromSuperlayer()
                finishDrag()
                return
            }
            slideDraggedLayer(intoFolderIcon: folderIconLayer) { [weak self] in
                self?.finishDrag()
            }
            return
        }
        // Rebuild the pages the drag started on from the stored layout, then send the icon home.
        let sourcePages = pages(for: route == .openFolderCell ? .folder : .main)
        if route == .mainPageCell {
            showMainPages(pageIndex: dragSession.sourcePageIndex)
            if let closingFolder, folderPanel != nil {
                // The closing panel shrinks onto the rebuilt page's icon of its folder, shown once it has.
                hideFolderIcon(of: closingFolder)
            }
        } else if let folderPanel {
            // The folder as stored: the open one may be a copy without the dragged application, opened by
            // holding the icon over it after it had left.
            folderPanel.reload(with: storedFolder(for: folderPanel.folder, in: layout) ?? folderPanel.folder, pageIndex: dragSession.sourcePageIndex) { [weak self] itemLayer in
                self?.putIcons(in: itemLayer)
            }
            if dragSession.hasArrangedMainPage {
                // The main page behind is still arranged around the drag — a search result joined it, or
                // the icon left this folder and came back: it goes back to the stored layout too.
                showMainPages(pageIndex: mainPages.currentPageIndex)
                hideFolderIcon(of: folderPanel.folder)
            }
        }
        guard
            slidingBack,
            let homeGrid = sourcePages.currentPageGrid,
            homeGrid.itemLayers.indices.contains(dragSession.sourceItemIndex)
        else {
            // The rebuilt page shows the icon in its place already.
            dragSession.itemLayer.removeFromSuperlayer()
            finishDrag()
            return
        }
        let homeLayer = homeGrid.itemLayers[dragSession.sourceItemIndex]
        let homeFrame = homeGrid.gridLayer.convert(homeGrid.cellFrame(at: dragSession.sourceItemIndex), to: containerLayer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        homeLayer.opacity = 0
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                homeLayer.opacity = 1
                dragSession.itemLayer.removeFromSuperlayer()
                CATransaction.commit()
                self.finishDrag()
            }
        }
        dragSession.itemLayer.isMagnified = false
        dragSession.itemLayer.isDarkened = false
        dragSession.itemLayer.position = CGPoint(x: homeFrame.midX, y: homeFrame.midY)
        CATransaction.commit()
    }

    /// Sends the dragged icon back into a closed folder's icon: it slides there, shrinking to a
    /// thumbnail's size and fading to half (`-[ECSBBeginningDragState _restoreItemLayer:…]`, 15.5
    /// `0x10010D574`), then goes.
    private func slideDraggedLayer(intoFolderIcon folderIconLayer: SpringboardItemLayer, completion: @escaping @MainActor () -> Void) {
        guard let dragSession else { return }
        let folderIconRect = folderIconLayer.convert(folderIconLayer.iconFrame, to: containerLayer)
        let thumbnailScale = SpringboardItemLayer.thumbnailSide(forIconSide: metrics.iconSide) / max(metrics.iconSide, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                dragSession.itemLayer.removeFromSuperlayer()
                completion()
            }
        }
        dragSession.itemLayer.position = CGPoint(x: folderIconRect.midX, y: folderIconRect.midY)
        dragSession.itemLayer.transform = CATransform3DMakeScale(thumbnailScale, thumbnailScale, 1)
        dragSession.itemLayer.opacity = 0.5
        CATransaction.commit()
    }

    /// Ends the drag. One that ended in a folder it opened leaves the main page with its gap until that
    /// folder closes.
    func finishDrag() {
        // A drag ending with the icon on the Dock — a search result's, as the springboard goes — leaves the
        // Dock as it was.
        leaveDock(animated: false)
        if let dragSession, let mainPageArrangement = dragSession.mainPageArrangement, folderPanel != nil {
            mainPagePlaceholder = mainPageArrangement
        }
        // Put down, the icon shakes again if its pages are in jiggle mode.
        dragSession?.itemLayer.isHeldStill = false
        dragSession?.cancelTimers()
        dragSession?.endDockInteraction()
        dragSession = nil
        applyPendingLayoutIfIdle()
    }
}
