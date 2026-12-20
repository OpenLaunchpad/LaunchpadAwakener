import CoreGraphics
import Foundation
import LaunchpadAwakenerShared
import OSToolbox
import QuartzCore

/// Shows, hides and drives the springboard; the counterpart of macOS 15's `Springboard`.
///
/// A full-screen window that keeps input and never lets go is what made the earlier macOS 26 attempt
/// unrecoverable, so three ways out are always available: Escape, the kill-switch file, and — in
/// development builds — closing by itself after `idleDismissInterval` without input.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "SpringboardController")
@MainActor
package final class SpringboardController {
    package static let shared = SpringboardController()

    /// While this file exists, every entry falls back to the system's Apps and a showing springboard
    /// closes on its next event. Creating it over ssh is the way out when the screen is unusable.
    package nonisolated static let killSwitchPath = KillSwitchIdentity.path

    package nonisolated static var isDisabledByKillSwitch: Bool {
        FileManager.default.fileExists(atPath: killSwitchPath)
    }

    #if DEBUG
    private static let idleDismissInterval: TimeInterval = 20
    #endif

    /// 15's launch animation: a copy of the icon grows to twice its size and fades from 0.9 to 0.1
    /// (`-[Springboard performOpenAnimationForRunnable:withImage:atFrame:toFrame:]`, `0x1000918C8`).
    private static let launchAnimationDuration: CFTimeInterval = 0.25

    /// The springboard on screen and taking input; nil once it starts to hide.
    private var window: (any SpringboardWindow)?
    private(set) var interface: SpringboardInterface?
    /// A springboard fading out: no longer taking input, removed once its exit animation ends.
    private var hidingWindow: (any SpringboardWindow)?
    private var hidingInterface: SpringboardInterface?
    /// The latest layout from ``LaunchpadServices/library``; empty until the library has loaded.
    private var layout: LaunchpadLayout = .empty
    /// Bumped on every input and every hide, so a stale idle timer cannot hide a later showing.
    private var idleGeneration = 0
    /// Where the springboard was when it last hid; the next showing opens there.
    private var lastPosition = SpringboardPosition.firstPage
    /// When a click on the Dock last closed the springboard, until the next request to open Apps;
    /// see ``SpringboardEntry``.
    private var lastDockClickDismissal: ContinuousClock.Instant?
    /// Which left-button events are the Dock's: those of a gesture that began on it, until the button comes up.
    private var dockGestures = SpringboardDockGestureTracker()
    private let dockDragPassThrough = SpringboardPointerPassThrough()

    /// A pinch in progress: whether it opens, and how visible it has made the springboard.
    private var pinch: (isOpening: Bool, visibility: Double)?
    private var visibilitySpring: SpringboardVisibilitySpring?
    private var springTimer: DispatchSourceTimer?

    /// How long after the displays change the icons for the display the springboard opens on are rendered:
    /// the Dock settles on its display from its own reconfiguration callback, in no set order with this one.
    private static let displayChangeSettlingDelay: TimeInterval = 1
    /// Bumped on every display change, so only the last of a burst renders icons.
    private var displayChangeGeneration = 0

    private init() {
        SpringboardIconProvider.shared.iconDidBecomeAvailable = { bundleURL in
            SpringboardController.shared.interface?.iconDidBecomeAvailable(forApplicationAt: bundleURL)
        }
        observeDisplayReconfiguration()
    }

    package var isVisible: Bool {
        window?.isOrderedIn ?? false
    }

    /// Answers a request to open Apps: the Launchpad key, a hot corner, the Apps icon in the Dock.
    package func toggle(reason: String) {
        let sinceDockClickDismissal = lastDockClickDismissal.map { ContinuousClock.now - $0 }
        lastDockClickDismissal = nil
        switch SpringboardEntry.response(isVisible: isVisible, sinceDockClickDismissal: sinceDockClickDismissal) {
        case .show:
            show(reason: reason)
        case .hide:
            hide(reason: reason)
        case .stayHidden:
            #log(.info, "Stays hidden (\(reason, privacy: .public)): the click on the Dock that closed it was on Apps")
        }
    }

    // MARK: - Showing and hiding

    /// Shows the springboard; `animated` false leaves it fully transparent for a pinch to reveal.
    package func show(reason: String, animated: Bool = true) {
        guard !isVisible else { return }
        // The Dock is told once the new springboard is up: letting it go here only to hold it again a
        // moment later would start it sliding.
        finishHiding(updatingDockVisibility: false)
        let displayIdentifier = SpringboardDisplay.current
        guard let newWindow = SpringboardHostSystem.host.makeWindow(onDisplay: displayIdentifier) else {
            #log(.error, "Could not create the springboard window on display \(displayIdentifier, privacy: .public)")
            updateDockVisibility()
            return
        }
        SpringboardIconProvider.shared.refreshIconStyle()
        clearRecentlyAddedMarksOfLaunchedApplications()
        let metrics = Self.metrics(onDisplay: displayIdentifier)
        let backgroundStyle = SpringboardHostSystem.host.offersGlassBackground ? SpringboardPreferences.backgroundStyle : .wallpaper
        // 15 captured the wallpaper afresh each time it opened.
        let wallpaperImage = backgroundStyle == .wallpaper ? SpringboardHostSystem.host.wallpaperImage(onDisplay: displayIdentifier) : nil
        // Read once, like the style: changing a key while it shows changes the next showing.
        let flyInPreferences = SpringboardPreferences.flyInConfiguration
        for ignoredKey in flyInPreferences.ignoredKeys {
            #log(.default, "\(ignoredKey.logDescription, privacy: .public); the fly-in keeps its standard value")
        }
        let newInterface = SpringboardInterface(
            layout: layout,
            metrics: metrics,
            scale: newWindow.backingScaleFactor,
            rootLayer: newWindow.rootLayer,
            // Read once: the showing keeps it, however the preference changes while it shows.
            style: SpringboardPreferences.style,
            flyInConfiguration: flyInPreferences.configuration,
            backgroundStyle: backgroundStyle,
            wallpaperImage: wallpaperImage,
            position: lastPosition,
            applyEdit: { edit in
                Task {
                    await LaunchpadServices.library.apply(edit)
                }
            }
        )
        newInterface.setVisibility(0)
        window = newWindow
        interface = newInterface
        newInterface.startBadges(from: SpringboardHostSystem.host.badgeSource)
        newInterface.startLiveIcons()
        // A gesture on the Dock from an earlier showing ended while nothing was watching.
        dockGestures.reset()
        newInterface.folderOpennessDidChange = { [weak self] in
            self?.updateDockVisibility()
        }
        SpringboardHostSystem.host.inputMethod?.client = newInterface
        newWindow.orderIn()
        updateDockVisibility()
        if animated {
            newInterface.animateEntrance(duration: SpringboardPreferences.showAnimationDuration)
        }
        restartIdleTimer()
        let displayBounds = newWindow.displayBounds
        // The container is y-up from the display's bottom left; the screen is y-down from the top left.
        newInterface.screenTopLeft = { rectInContainer in
            CGPoint(x: displayBounds.minX + rectInContainer.minX, y: displayBounds.minY + displayBounds.height - rectInContainer.maxY)
        }
        newInterface.beginRemoteSearchField()
        let backgroundDescription = switch backgroundStyle {
        case .wallpaper:
            wallpaperImage.map { "the wallpaper, \($0.width)×\($0.height) pixels" } ?? "15's gradient"
        case .glass:
            newInterface.background?.isGlass == true ? "the Dock's glass, variant \(SpringboardPreferences.glassVariant)" : "the stand-in blur"
        }
        #log(.info, "Shown (\(reason, privacy: .public)) on display \(displayIdentifier, privacy: .public) at \(newInterface.position.description, privacy: .public) over \(backgroundDescription, privacy: .public) with style \(newInterface.style.description, privacy: .public)\(flyInPreferences.shownLogSuffix, privacy: .public): \(newInterface.geometryDescription, privacy: .public)")
        #if DEBUG
        SpringboardSelfCheck.logShownBackground(of: newInterface, rootLayer: newWindow.rootLayer)
        #endif
    }

    /// Hides the springboard. Input goes back at once, as in 15; the window leaves when the exit
    /// animation ends. `returningToPreviousApplication` is false when something else takes the keyboard
    /// next: an application opened from the springboard, or the standalone app's settings.
    package func hide(reason: String, animated: Bool = true, returningToPreviousApplication: Bool = true) {
        guard let currentWindow = window, let currentInterface = interface else { return }
        window = nil
        interface = nil
        // A folder the preparation takes away must not reach the Dock half-way through: the Dock is told
        // once, below, when the exit animation starts.
        currentInterface.folderOpennessDidChange = nil
        idleGeneration += 1
        stopPinch()
        currentInterface.prepareForHiding()
        if let inputMethod = SpringboardHostSystem.host.inputMethod, inputMethod.client === currentInterface {
            inputMethod.client = nil
        }
        // After the preparation: a drag it cancels may take a folder it had opened away with it.
        lastPosition = currentInterface.position
        currentWindow.releaseKeyFocus(returningToPreviousApplication: returningToPreviousApplication)
        hidingWindow = currentWindow
        hidingInterface = currentInterface
        // A Dock slid away for an open folder comes back with the exit animation.
        updateDockVisibility()
        if animated {
            currentInterface.animateExit(duration: SpringboardPreferences.hideAnimationDuration) { [weak self] in
                guard let self, self.hidingWindow === currentWindow else { return }
                self.finishHiding()
            }
        } else {
            finishHiding()
        }
        #log(.info, "Hidden (\(reason, privacy: .public)) on \(self.lastPosition.description, privacy: .public)")
    }

    /// Removes a springboard that is fading out, now, and gives the Dock back its own behaviour.
    private func finishHiding(updatingDockVisibility: Bool = true) {
        guard let hidingWindow else { return }
        hidingWindow.orderOut()
        hidingInterface?.tearDown()
        self.hidingWindow = nil
        hidingInterface = nil
        if updatingDockVisibility {
            self.updateDockVisibility()
        }
    }

    /// Tells the host where the Dock should be now; see ``SpringboardDockVisibility``.
    private func updateDockVisibility() {
        SpringboardHostSystem.host.setDockVisibility(
            SpringboardDockVisibility(
                isShowing: window != nil,
                isHiding: hidingWindow != nil,
                isFolderOpen: interface?.isFolderOpen ?? false
            )
        )
    }

    /// Takes a new layout from the library — after an edit, or after applications came or went — and
    /// renders its icons ahead of time. A showing springboard takes it once nothing is moving.
    func updateLayout(_ newLayout: LaunchpadLayout) {
        layout = newLayout
        interface?.replaceLayout(newLayout)
        let displayIdentifier = SpringboardDisplay.current
        prefetchIcons(onDisplay: displayIdentifier)
        #if DEBUG
        SpringboardSelfCheck.runOnce(
            layout: newLayout,
            metrics: Self.metrics(onDisplay: displayIdentifier),
            scale: SpringboardDisplay.backingScaleFactor(of: displayIdentifier),
            displayIdentifier: displayIdentifier
        )
        #endif
    }

    /// Renders the icons at the size they take on `displayIdentifier`, ahead of the springboard opening there:
    /// for every new layout, and once the Dock has moved to another display or the displays have changed.
    /// Icons already rendered at that size are not rendered again.
    package func prefetchIcons(onDisplay displayIdentifier: CGDirectDisplayID) {
        let metrics = Self.metrics(onDisplay: displayIdentifier)
        let scale = SpringboardDisplay.backingScaleFactor(of: displayIdentifier)
        let iconProvider = SpringboardIconProvider.shared
        iconProvider.refreshIconStyle()
        let applications = layout.applications.filter { $0.bundleURL != nil }
        iconProvider.prefetchIcons(for: applications, pointSide: metrics.iconSide, scale: scale)
        #log(.info, "Prefetching \(applications.count, privacy: .public) icon(s) at \(Int(metrics.iconSide), privacy: .public) points, scale \(scale, privacy: .public), for display \(displayIdentifier, privacy: .public)")
    }

    /// The geometry on `displayIdentifier`, leaving the Dock its room only where the host says the springboard
    /// does: opening, the self-check and prefetching icons all lay out by it.
    private static func metrics(onDisplay displayIdentifier: CGDirectDisplayID) -> SpringboardMetrics {
        let host = SpringboardHostSystem.host
        return SpringboardMetrics(
            SpringboardMetrics.Input(
                screenSize: CGDisplayBounds(displayIdentifier).size,
                dockGeometry: host.dockGeometry(onDisplay: displayIdentifier),
                reservesDockRoom: host.reservesDockRoom,
                rowCount: SpringboardPreferences.rowCount,
                columnCount: SpringboardPreferences.columnCount,
                zoomStyle: SpringboardPreferences.zoomStyle,
                labelLineHeight: SpringboardTypography.lineHeight(of: SpringboardTypography.labelFont)
            )
        )
    }

    // MARK: - Displays

    /// Whether the Dock may move to `targetDisplay` now: not while the springboard shows, whose window and
    /// room for the Dock are on the Dock's display. macOS 15's `-[DockVisibility forceDockOntoDisplay:]`
    /// (15.5 `0x1000551AC`), through which the pointer at another display's bottom edge moves the Dock, returned
    /// at once while Launchpad was visible; 26 and 27 dropped that check along with Launchpad.
    package func allowsDockToChangeDisplay(to targetDisplay: CGDirectDisplayID) -> Bool {
        guard window == nil else {
            #log(.info, "Kept the Dock on its display while the springboard shows; it was asked to move to display \(targetDisplay, privacy: .public)")
            return false
        }
        return true
    }

    /// The Dock was asked to move to `targetDisplay`: renders the icons for the display the springboard will
    /// open on once it has. The Dock moves on the main queue after the call that asked it to (27.2
    /// `0x100035694` and 26.6.2 `0x10005D800` queue the move), so this queues behind it.
    package func dockWillChangeDisplay(to targetDisplay: CGDirectDisplayID) {
        guard targetDisplay != SpringboardDisplay.current else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                SpringboardController.shared.prefetchIcons(onDisplay: SpringboardDisplay.current)
            }
        }
    }

    /// Hears about every display change from Quartz, on the thread that takes the process's window-server
    /// events; the work is done on the main actor. Registered once, for the life of the process.
    private func observeDisplayReconfiguration() {
        let result = CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
            guard SpringboardDisplay.reportsFinishedReconfiguration(flags) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SpringboardController.shared.displaysDidChange()
                }
            }
        }, nil)
        if result != .success {
            #log(.error, "Could not watch for display changes: error \(result.rawValue, privacy: .public)")
        }
    }

    /// A display came or went, or one changed its mode or place. As in macOS 15, whose Dock hid Launchpad on
    /// the first callback after a change (15.5 `sub_10010CEB4`, `setVisible:NO reason:@"display reconfig"`)
    /// whichever display it was, the springboard goes at once: its window may be on a display that is gone or
    /// no longer its size. Once the Dock has settled on a display, the icons are rendered for it.
    private func displaysDidChange() {
        if window != nil {
            hide(reason: "the displays changed", animated: false)
        } else {
            finishHiding()
        }
        displayChangeGeneration += 1
        let scheduledGeneration = displayChangeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.displayChangeSettlingDelay) {
            MainActor.assumeIsolated {
                let controller = SpringboardController.shared
                guard controller.displayChangeGeneration == scheduledGeneration else { return }
                controller.prefetchIcons(onDisplay: SpringboardDisplay.current)
            }
        }
    }

    // MARK: - Input

    /// Called for every event the Dock receives. Returns whether the springboard consumed it; anything
    /// not consumed goes on to the Dock as usual.
    package func handle(_ inputEvent: SpringboardInputEvent) -> Bool {
        switch inputEvent.kind {
        case .dockSwipe(let dockSwipe):
            handlePinch(dockSwipe)
            return false
        case .systemGestureCancelled:
            endPinch(isCancelled: true, intendedProgress: 0, velocity: 0)
            return false
        default:
            break
        }

        guard isVisible, let window, let interface else { return false }
        if Self.isDisabledByKillSwitch {
            hide(reason: "kill switch", animated: false)
            return false
        }

        let windowPoint = window.windowPoint(fromGlobalPoint: inputEvent.location)
        let containerPoint = CGPoint(x: windowPoint.x, y: window.displayBounds.height - windowPoint.y)
        switch inputEvent.kind {
        case let .keyDown(keyCode, characters, _):
            restartIdleTimer()
            perform(interface.handleKeyDown(keyCode: keyCode, characters: characters, modifierFlags: inputEvent.modifierFlags))
            return true
        case .keyUp:
            interface.handleKeyUp()
            return true
        case .modifiersChanged:
            interface.handleModifiersChanged(inputEvent.modifierFlags)
            return true
        case let .mouseDown(.left, clickCount):
            // Presses on the Dock stay the Dock's, as they did over macOS 15's Launchpad, and so does the
            // rest of the gesture; see ``SpringboardDockGesture``.
            let isOnDock = isInsideDockBar(inputEvent.location)
            dockGestures.press(at: inputEvent.location, isOnDock: isOnDock)
            guard !isOnDock else { return false }
            restartIdleTimer()
            perform(interface.handleMouseDown(at: containerPoint, timestamp: inputEvent.timestamp, modifierFlags: inputEvent.modifierFlags, clickCount: clickCount))
            return true
        case .mouseDragged(.left):
            restartIdleTimer()
            guard !dockGestures.drag(to: inputEvent.location) else { return false }
            perform(interface.handleMouseDragged(to: containerPoint, timestamp: inputEvent.timestamp))
            return true
        case .mouseUp(.left):
            switch dockGestures.release() {
            case .dockClick:
                closeAfterDockClick()
                return false
            case .dockDrag:
                // A drag of a Dock icon leaves the springboard up, as 15's did: only a click opens something.
                return false
            case .springboard:
                break
            }
            guard interface.dragSession != nil || !isInsideDockBar(inputEvent.location) else {
                closeAfterDockClick()
                return false
            }
            perform(interface.handleMouseUp(at: containerPoint, timestamp: inputEvent.timestamp))
            return true
        case .scrollWheel(let scrollWheel):
            guard !isInsideDockBar(inputEvent.location) else { return false }
            restartIdleTimer()
            perform(interface.handleScrollWheel(scrollWheel, timestamp: inputEvent.timestamp))
            return true
        case .navigationSwipe(let navigationSwipe):
            #if DEBUG
            #log(.info, "Navigation swipe: motion \(navigationSwipe.motion, privacy: .public), direction flag \(navigationSwipe.directionFlag, privacy: .public)")
            #endif
            restartIdleTimer()
            perform(interface.handleNavigationSwipe(navigationSwipe))
            // 15's pager turned the page and still answered that it had not handled the gesture.
            return false
        case .mouseDown, .mouseUp, .mouseDragged:
            return !isInsideDockBar(inputEvent.location)
        case let .keyFocusNotification(code, otherProcessIdentifier):
            handleKeyFocusNotification(code: code, otherProcessIdentifier: otherProcessIdentifier, interface: interface)
            // The Dock has its own use for these.
            return false
        case .mouseMoved, .other, .dockSwipe, .systemGestureCancelled:
            return false
        }
    }

    /// Called by the host's event hook just before the Dock handles an event the springboard left to it. Returns
    /// whether ``dockDidHandleEvent()`` must follow once the Dock is done with the event.
    ///
    /// A drag event of a gesture that began on the Dock may start the Dock dragging one of its icons, which goes
    /// on until the button comes up before the Dock returns; the springboard's window lets the pointer through
    /// meanwhile — see ``SpringboardPointerPassThrough``.
    package func dockWillHandle(_ inputEvent: SpringboardInputEvent) -> Bool {
        guard dockGestures.isDockGestureInProgress, inputEvent.kind == .mouseDragged(.left) else { return false }
        dockDragPassThrough.begin(with: window ?? hidingWindow)
        return true
    }

    /// Called once the Dock is done with an event ``dockWillHandle(_:)`` answered true for.
    package func dockDidHandleEvent() {
        dockDragPassThrough.end()
    }

    /// The window server says the keyboard left: another application took it — clicked on another display,
    /// say — or something was called up over the springboard. Hides the springboard where 15 hid Launchpad;
    /// see ``SpringboardKeyFocus``.
    private func handleKeyFocusNotification(code: Int64, otherProcessIdentifier: Int64, interface: SpringboardInterface) {
        let hidesSpringboard = SpringboardKeyFocus.hidesSpringboard(
            notificationCode: code,
            isEditingText: interface.isEditingText,
            isAskingToDelete: interface.deletionQuestion != nil
        )
        #log(.info, "Key focus notification 0x\(String(code, radix: 16), privacy: .public), other process \(otherProcessIdentifier, privacy: .public): \(hidesSpringboard ? "hiding" : "staying", privacy: .public)")
        guard hidesSpringboard else { return }
        // Whoever took the keyboard keeps it.
        hide(reason: "lost key focus", returningToPreviousApplication: false)
    }

    private func perform(_ action: SpringboardInterface.Action) {
        switch action {
        case .none:
            break
        case .dismiss(let reason):
            hide(reason: reason)
        case let .launch(application, iconFrame, iconImage):
            launch(application, iconFrame: iconFrame, iconImage: iconImage)
        }
    }

    /// Drops the blue dot of every marked application launched from elsewhere since it came. Spotlight is
    /// asked in the background, never on the way to showing; the library publishes the result, which a
    /// showing springboard takes once nothing moves.
    private func clearRecentlyAddedMarksOfLaunchedApplications() {
        let markedApplications = layout.applications.filter(\.isRecentlyAdded)
        guard !markedApplications.isEmpty else { return }
        Task.detached(priority: .utility) {
            let launchedBundleIdentifiers = RecentlyAddedApplications.launchedBundleIdentifiers(
                among: markedApplications,
                hasBeenLaunched: RecentlyAddedApplications.hasBeenLaunched(applicationAt:)
            )
            guard !launchedBundleIdentifiers.isEmpty else { return }
            await LaunchpadServices.library.clearRecentlyAdded(forBundleIdentifiers: launchedBundleIdentifiers)
        }
    }

    /// Opens the application and closes the springboard, with 15's icon animation playing over the exit.
    private func launch(_ application: LaunchpadApplication, iconFrame: CGRect, iconImage: Any?) {
        if application.isRecentlyAdded {
            Task {
                await LaunchpadServices.library.clearRecentlyAdded(forBundleIdentifiers: [application.bundleIdentifier])
            }
        }
        if let bundleURL = application.bundleURL {
            ApplicationLauncher.launchApplication(at: bundleURL)
        } else {
            ApplicationLauncher.launchApplication(withBundleIdentifier: application.bundleIdentifier)
        }
        if let window, let interface, iconImage != nil, !iconFrame.isEmpty, !SpringboardPreferences.reducesMotion {
            // On the window's root layer, so the springboard fading out does not take it along. The model
            // holds the starting state: a frame drawn before the animation applies must not show the copy
            // already doubled — that flashed a faint square around the icon.
            let launchingIconLayer = CALayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            launchingIconLayer.frame = interface.containerLayer.convert(iconFrame, to: window.rootLayer)
            launchingIconLayer.contents = iconImage
            launchingIconLayer.contentsGravity = .resizeAspect
            launchingIconLayer.opacity = 0.9
            window.rootLayer.addSublayer(launchingIconLayer)
            CATransaction.commit()

            let scaleAnimation = CABasicAnimation(keyPath: "transform.scale")
            scaleAnimation.fromValue = 1
            scaleAnimation.toValue = 2
            let opacityAnimation = CABasicAnimation(keyPath: "opacity")
            opacityAnimation.fromValue = 0.9
            opacityAnimation.toValue = 0.1
            let launchAnimation = CAAnimationGroup()
            launchAnimation.animations = [scaleAnimation, opacityAnimation]
            launchAnimation.duration = Self.launchAnimationDuration
            launchAnimation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            launchAnimation.fillMode = .forwards
            launchAnimation.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                MainActor.assumeIsolated {
                    launchingIconLayer.removeFromSuperlayer()
                }
            }
            launchingIconLayer.add(launchAnimation, forKey: "launch")
            CATransaction.commit()
        }
        // The launched application takes the keyboard; handing it back to the one before would race it.
        hide(reason: "launching \(application.title)", returningToPreviousApplication: false)
    }

    /// Whatever the click on the Dock opens takes key focus, so close afterwards, as macOS 15's Launchpad
    /// closed when something was opened from the Dock. A click on Apps asks to open Apps a moment later; that
    /// request must not open the springboard again.
    private func closeAfterDockClick() {
        lastDockClickDismissal = .now
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                SpringboardController.shared.hide(reason: "clicked the Dock")
            }
        }
    }

    private func isInsideDockBar(_ location: CGPoint) -> Bool {
        SpringboardHostSystem.host.isOnDock(location)
    }

    private func restartIdleTimer() {
        idleGeneration += 1
        #if DEBUG
        let scheduledGeneration = idleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDismissInterval) {
            MainActor.assumeIsolated {
                let controller = SpringboardController.shared
                guard controller.idleGeneration == scheduledGeneration else { return }
                controller.hide(reason: "idle")
            }
        }
        #endif
    }

    // MARK: - Pinch

    /// The thumb-and-three-fingers pinch, read from the DockSwipe events the Dock still receives. macOS 27
    /// recognises this pinch in Spotlight, so the springboard only takes it over once Spotlight's own is
    /// turned off; otherwise both would open.
    private func handlePinch(_ dockSwipe: SpringboardInputEvent.DockSwipe) {
        guard dockSwipe.motion == SpringboardInputEvent.DockSwipe.pinchMotion else { return }
        #if DEBUG
        #log(.info, "Pinch event: phase \(dockSwipe.phase, privacy: .public), progress \(dockSwipe.progress, privacy: .public), velocity \(dockSwipe.velocity, privacy: .public), direction flag \(dockSwipe.directionFlag, privacy: .public)")
        #endif
        guard SpringboardPreferences.isSpotlightPinchDisabled, !Self.isDisabledByKillSwitch else { return }

        let intendedProgress = SpringboardPinch.intendedProgress(rawProgress: dockSwipe.progress, directionFlag: dockSwipe.directionFlag)
        if dockSwipe.hasEnded {
            endPinch(isCancelled: dockSwipe.isCancelled, intendedProgress: intendedProgress, velocity: dockSwipe.velocity)
            return
        }
        if dockSwipe.hasBegun, pinch == nil {
            beginPinch(isPinchingIn: SpringboardPinch.isPinchingIn(rawProgress: dockSwipe.progress, directionFlag: dockSwipe.directionFlag))
        }
        guard var currentPinch = pinch, let interface else { return }
        currentPinch.visibility = SpringboardPinch.visibility(forIntendedProgress: intendedProgress, isOpening: currentPinch.isOpening)
        pinch = currentPinch
        interface.setVisibility(currentPinch.visibility)
    }

    /// Pinching in opens a hidden springboard; spreading closes a shown one. Anything else is ignored,
    /// as is a new gesture while the last one is still settling.
    private func beginPinch(isPinchingIn: Bool) {
        guard springTimer == nil else { return }
        if isPinchingIn, !isVisible {
            show(reason: "pinch", animated: false)
            guard isVisible else { return }
            pinch = (isOpening: true, visibility: 0)
        } else if !isPinchingIn, isVisible, interface?.dragSession == nil {
            pinch = (isOpening: false, visibility: 1)
        }
    }

    /// Lets go: a completed pinch springs the rest of the way; an abandoned opening leaves with the
    /// normal exit animation, an abandoned closing snaps back (`-[LPSpringboard fluidGestureEnd:]`, `0x1000B12A4`).
    private func endPinch(isCancelled: Bool, intendedProgress: Double, velocity: Double) {
        guard let currentPinch = pinch else { return }
        pinch = nil
        let completes = SpringboardPinch.completes(isCancelled: isCancelled, intendedProgress: intendedProgress, isOpening: currentPinch.isOpening)
        switch (currentPinch.isOpening, completes) {
        case (true, true):
            runVisibilitySpring(from: currentPinch.visibility, velocity: velocity, target: 1) {}
        case (true, false):
            hide(reason: "pinch abandoned")
        case (false, true):
            window?.releaseKeyFocus(returningToPreviousApplication: true)
            runVisibilitySpring(from: currentPinch.visibility, velocity: velocity, target: 0) { [weak self] in
                self?.hide(reason: "spread", animated: false)
            }
        case (false, false):
            interface?.setVisibility(1)
        }
    }

    /// Steps the spring 60 times a second until it settles, then runs `completion`.
    private func runVisibilitySpring(from visibility: Double, velocity: Double, target: Double, completion: @escaping @MainActor () -> Void) {
        stopSpring()
        visibilitySpring = SpringboardVisibilitySpring(visibility: visibility, velocity: velocity, target: target)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_666))
        timer.setEventHandler {
            MainActor.assumeIsolated {
                let controller = SpringboardController.shared
                guard var spring = controller.visibilitySpring, let interface = controller.interface else {
                    controller.stopSpring()
                    return
                }
                spring.step()
                controller.visibilitySpring = spring
                interface.setVisibility(spring.visibility)
                CATransaction.flush()
                if spring.isFinished {
                    controller.stopSpring()
                    completion()
                }
            }
        }
        springTimer = timer
        timer.resume()
    }

    private func stopSpring() {
        springTimer?.cancel()
        springTimer = nil
        visibilitySpring = nil
    }

    private func stopPinch() {
        pinch = nil
        stopSpring()
    }
}
