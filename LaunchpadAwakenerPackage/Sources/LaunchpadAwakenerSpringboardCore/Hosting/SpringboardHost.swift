import CoreGraphics
import Foundation
import os
import QuartzCore

// MARK: - The host

/// What the springboard needs from the process it is drawn in: the Dock, which the payload is injected
/// into, or the standalone app.
///
/// Each process has exactly one, chosen once by ``SpringboardHostSystem/bootstrap(host:)`` before the
/// springboard first shows — the way swift-log's `LoggingSystem.bootstrap` chooses a backend. The
/// requirements read off the main actor are `nonisolated`: Core Animation copies item layers on its own
/// threads, and the layout library is set up before the main actor ever runs springboard code.
@MainActor
package protocol SpringboardHost: AnyObject, Sendable {
    /// The Dock's own `EC*` layer classes, or stand-ins drawn the same way.
    nonisolated var layerFactory: any SpringboardLayerFactory { get }
    /// Where macOS 15's `springboard-*` keys are read: the Dock's own defaults inside the Dock,
    /// `com.apple.dock` elsewhere.
    nonisolated var preferences: UserDefaults { get }
    /// Where the layout library keeps its database and what it imports on its first start.
    nonisolated var libraryConfiguration: LaunchpadLibrary.Configuration { get }
    /// The bundle macOS 15's own resources come from — the Dock's, where Launchpad lived: the search
    /// field's and the close box's images, the languages the springboard speaks, and words such as
    /// "Untitled". Nil leaves the images out and the words in English.
    nonisolated var resourceBundle: Bundle? { get }

    /// The display the Dock is on; nil where the host cannot tell. The springboard opens there, as macOS 15's
    /// did; see ``SpringboardDisplay``.
    var dockDisplayIdentifier: CGDirectDisplayID? { get }
    /// The room the Dock takes at the edge of the display, and the camera housing at the top of it.
    func dockGeometry(onDisplay displayIdentifier: CGDirectDisplayID) -> SpringboardDockGeometry
    /// Whether the springboard leaves the Dock its room at the edge of the display, as macOS 15 did because
    /// the Dock showed above it there. False where the springboard's window covers the Dock, or where the Dock
    /// hides itself and the host cannot keep it out.
    var reservesDockRoom: Bool { get }
    /// The style application icons are drawn in; nil draws the default style.
    var iconStyle: SpringboardIconStyle? { get }
    /// Deletes applications; nil keeps close boxes out of jiggle mode.
    var applicationUninstaller: (any SpringboardApplicationUninstaller)? { get }
    /// Reports applications' badges and which applications have them turned off; nil shows no badges.
    var badgeSource: (any SpringboardBadgeSource)? { get }

    /// A full-screen window above every application window, not yet on screen; nil when none can be made.
    func makeWindow(onDisplay displayIdentifier: CGDirectDisplayID) -> (any SpringboardWindow)?
    /// The wallpaper as it is now, for macOS 15's blurred background; nil leaves 15's gradient.
    func wallpaperImage(onDisplay displayIdentifier: CGDirectDisplayID) -> CGImage?
    /// Accessibility's Reduce Motion, which macOS 15 honoured by fading without scaling or flying: the
    /// system's setting wherever the springboard really shows.
    var reducesMotion: Bool { get }
    /// Whether `springboard-background` set to `glass` means anything here. Where it does not, the
    /// springboard keeps 15's blurred wallpaper rather than a stand-in blur of whatever is behind it.
    var offersGlassBackground: Bool { get }
    /// The glass behind the pages when `springboard-background` is `glass`; nil leaves the stand-in blur.
    func makeGlassBackground(frame: CGRect, scale: CGFloat, backdropGroupName: String) -> (any SpringboardGlassBackground)?
    /// A text field another process hosts so that input methods work in it; nil edits the field in place.
    func makeHostedTextField(configuration: SpringboardHostedTextFieldConfiguration) -> (any SpringboardHostedTextField)?
    /// The confirmation asked before deleting an application, shown by another process the way 15's Dock had
    /// its ecap service show it; nil where no other process shows it, and the springboard draws its own.
    func makeHostedDeletionConfirmation(configuration: SpringboardHostedDeletionConfirmationConfiguration) -> (any SpringboardHostedDeletionConfirmation)?
    /// The system's input methods for the fields edited in place, where the host's window takes the
    /// keyboard itself; nil where they are out of reach, as in the Dock.
    var inputMethod: (any SpringboardInputMethod)? { get }
    /// Whether a click at `globalPoint` — top-left origin, as `CGEvent.location` — belongs to a Dock drawn
    /// above the springboard.
    func isOnDock(_ globalPoint: CGPoint) -> Bool
    /// Keeps the Dock on screen or slides it away, as macOS 15 did while the springboard showed. Called
    /// with the whole state wanted, again whenever it may have changed; a host asks the Dock only for what
    /// changed. Does nothing where the Dock is out of reach or covered by the springboard's window.
    func setDockVisibility(_ visibility: SpringboardDockVisibility)
    /// The Dock as a place to drop an icon dragged out of the springboard, as on macOS 15; nil where the
    /// Dock cannot take one: covered by the springboard's window, or out of reach.
    var dockDropTarget: (any SpringboardDockDropTarget)? { get }
}

/// The host this process chose.
package enum SpringboardHostSystem {
    private static let chosenHost = OSAllocatedUnfairLock<(any SpringboardHost)?>(initialState: nil)
    /// The host until one is chosen; tests reach it to give it a window.
    static let detachedHost = DetachedSpringboardHost()

    /// Chooses this process's host. Call once, before the springboard first shows; a second call traps.
    package static func bootstrap(host: some SpringboardHost) {
        chosenHost.withLock { currentHost in
            precondition(currentHost == nil, "The springboard's host can only be chosen once")
            currentHost = host
        }
    }

    /// The chosen host; until one is chosen — in unit tests, for one — a host with no window, no
    /// wallpaper and no hosted fields.
    package static var host: any SpringboardHost {
        chosenHost.withLock { $0 } ?? detachedHost
    }

    package static var layerFactory: any SpringboardLayerFactory {
        host.layerFactory
    }

    package static var preferences: UserDefaults {
        host.preferences
    }
}

// MARK: - What the host provides

/// The Dock's `EC*` layer classes as the springboard uses them, or layers drawn the same way.
///
/// Grids are plain `CALayer`s to their callers, who size and place them; only the factory that made a
/// grid lays it out, fills it or scrolls it.
package protocol SpringboardLayerFactory: Sendable {
    /// One page, its cells sized from its bounds and filled from the top left, row by row
    /// (`ECGridLayer`). It asks `source` for the item count once, now, and holds `source` weakly.
    func makePageGridLayer(source: SpringboardGridSource, rowCount: Int, columnCount: Int, scaleFactor: Float) -> CALayer?
    /// Lays out and fills a page grid's items; Core Animation never does it by itself.
    func layoutPageGridLayer(_ gridLayer: CALayer)

    /// A folder icon's thumbnails (`ECImageGridLayer`), holding `source` weakly.
    func makeThumbnailGridLayer(source: SpringboardThumbnailSource, rowCount: Int, columnCount: Int, spacing: UInt, scaleFactor: Float) -> CALayer?
    func layoutThumbnailGridLayer(_ gridLayer: CALayer)
    /// Asks `source` for the item count and every item again, then lays out.
    func invalidateThumbnailGridLayer(_ gridLayer: CALayer, source: SpringboardThumbnailSource)
    /// Shows the slot after the last item, as while an icon is held over the folder, or scrolls back to
    /// the top; animated if the current transaction animates.
    func scrollThumbnailGridLayer(_ gridLayer: CALayer, toAvailableSpace: Bool)

    /// A text layer; with a shadow, the shadow is drawn with the text rather than as a layer shadow
    /// (`ECShadowTextLayer`).
    func makeTextLayer(withShadow: Bool) -> CATextLayer
    /// The shadow of a text layer made with one, in points.
    func setTextShadow(of textLayer: CATextLayer, color: CGColor, offset: CGSize, blur: CGFloat)
    /// macOS 15's selection highlight: grey 232/255 that darkens whatever lies behind it
    /// (`-[CALayer setMaterialControl:3 appearance:1]`).
    func applySelectionMaterial(to layer: CALayer)

    /// macOS 15's badge (`ECStatusLabelLayer`, made the way `-[ECSBItemLayer setStatus:]`, 15.5 `0x100021638`,
    /// made it: at most 128 units across); nil where the Dock's class does not match, and the springboard shows
    /// no badges. The Dock draws it in its own colours; a replica takes them from `appearance`.
    func makeStatusLabelLayer(scaleFactor: Float, appearance: SpringboardBadgeAppearance) -> CALayer?
    /// Shows `label` on a badge made by ``makeStatusLabelLayer(scaleFactor:appearance:)`` and places it on the
    /// icon at `iconFrame`, a rectangle in the badge's superlayer, as `-[ECStatusLabelLayer layoutForFrame:]`
    /// places it: on the icon's top right corner, its own size. Laying it out again with the same label only
    /// moves it.
    func setStatusLabel(_ label: String, of statusLabelLayer: CALayer, in iconFrame: CGRect)
    /// Gives a badge made by ``makeStatusLabelLayer(scaleFactor:appearance:)`` the colours of a new `appearance`,
    /// as when the icon style changes while it shows. The Dock's own badge follows the Dock's settings by itself.
    func setAppearance(_ appearance: SpringboardBadgeAppearance, ofStatusLabelLayer statusLabelLayer: CALayer)
}

/// The window the springboard is drawn in.
@MainActor
package protocol SpringboardWindow: AnyObject {
    /// Global coordinates with a top-left origin.
    var displayBounds: CGRect { get }
    var backingScaleFactor: CGFloat { get }
    var rootLayer: CALayer { get }
    var isOrderedIn: Bool { get }

    /// Converts a global point (top-left origin) into the window's coordinates.
    func windowPoint(fromGlobalPoint globalPoint: CGPoint) -> CGPoint
    /// Puts the window on screen above every application window and takes the keyboard.
    func orderIn()
    /// Gives the keyboard back without closing, as 15 did the moment its exit animation started.
    /// `returningToPreviousApplication` is false when an application was just opened from the springboard:
    /// that application takes the keyboard itself, so a host that made itself the active application must
    /// not hand it to the one that was active before.
    func releaseKeyFocus(returningToPreviousApplication: Bool)
    func orderOut()
    /// Lets pointer events, and drops, through to whatever lies below the window, or makes it take them again.
    /// Set while the Dock drags one of its own icons, so the icon lands where it would with no springboard up;
    /// see ``SpringboardPointerPassThrough``. Only a window on the Dock's own connection has that happen.
    func setPassesPointerEventsThrough(_ passesThrough: Bool)
}

/// Where the Dock sits and how much room 15's layout leaves it.
package struct SpringboardDockGeometry: Sendable, Equatable {
    package var orientation: DockOrientation
    /// The room 15's layout leaves the Dock, worked out from the Dock's tiles, in points: 79 at the default
    /// size. The Dock's own, as the host reports it; whether the springboard leaves it that room is the host's
    /// ``SpringboardHost/reservesDockRoom``.
    package var thickness: CGFloat
    /// The camera housing's height on the display; zero without one.
    package var notchHeight: CGFloat

    package init(orientation: DockOrientation, thickness: CGFloat, notchHeight: CGFloat) {
        self.orientation = orientation
        self.thickness = thickness
        self.notchHeight = notchHeight
    }

    /// A Dock at the bottom at its default size, on a display without a camera housing.
    package static let standard = SpringboardDockGeometry(orientation: .bottom, thickness: SpringboardMetrics.defaultDockThickness, notchHeight: 0)

    /// The room left when the springboard leaves the Dock none: nothing at the bottom edge, the camera
    /// housing as it is. Bottom rather than the Dock's own edge, because a side Dock only shrinks the zoom
    /// factor for narrowing the grid, and a Dock that takes no room narrows nothing.
    package var withoutRoom: SpringboardDockGeometry {
        SpringboardDockGeometry(orientation: .bottom, thickness: 0, notchHeight: notchHeight)
    }
}

/// Where macOS 15 wanted the Dock while the springboard showed.
///
/// Opening the springboard kept the Dock on screen, even a Dock set to hide itself
/// (`-[LPSpringboard setVisible:slow:forGaming:reason:]`, 15.5 `0x1000B0434`, set the Dock's show override).
/// An open folder slid it away, from the moment the panel started to open to the moment it started to
/// close (`-[Springboard groupShownForItem:atIndex:]` `0x100093500` and `groupHiddenForItem:`
/// `0x1000935A4`): a five-row folder's panel reaches down to where the Dock was. As the springboard started
/// to go, the Dock came back with the exit animation (`0x10009173C`), and the override was let go once that
/// animation had ended (`0x1000B079C`).
package enum SpringboardDockVisibility: Sendable, Equatable {
    /// As the user set it up: the springboard is away.
    case unchanged
    /// On screen, even if set to hide itself: the springboard shows its pages, or is going.
    case keptVisible
    /// Slid away: a folder is open.
    case hidden

    /// - Parameters:
    ///   - isShowing: The springboard is on screen and taking input.
    ///   - isHiding: The springboard's exit animation is playing.
    ///   - isFolderOpen: The showing springboard has a folder open that is not closing.
    package init(isShowing: Bool, isHiding: Bool, isFolderOpen: Bool) {
        if isShowing {
            self = isFolderOpen ? .hidden : .keptVisible
        } else {
            self = isHiding ? .keptVisible : .unchanged
        }
    }
}

/// The icon style the Dock draws in (`IconAppearance`).
package struct SpringboardIconStyle {
    /// An `ISImageDescriptor` set up for the style, as the Dock's `mitigatedIconDescription` for icons with no
    /// glass beneath them — never asking for a background; copied, never changed, for every icon. Its images
    /// are drawn whole, with no compositing filter.
    package let iconDescriptor: NSObject
    /// `IconStyle`: 0 and 1 default, 2 and 3 clear, 4 and 5 tinted — light and dark each.
    package let style: UInt8
    /// The tinted styles' tint, as the descriptor holds it: the replica of the Dock's badge, the iOS style's
    /// badges and the Clock's second hand are coloured from it, in either host. Nil in the other styles.
    package let tintColor: CGColor?

    package init(iconDescriptor: NSObject, style: UInt8, tintColor: CGColor? = nil) {
        self.iconDescriptor = iconDescriptor
        self.style = style
        self.tintColor = tintColor
    }
}

/// Deletes applications from jiggle mode, as 15's Launchpad did with the Dock's uninstaller.
@MainActor
package protocol SpringboardApplicationUninstaller: AnyObject {
    /// Whether the application gets a close box.
    func canUninstall(applicationAt bundleURL: URL) -> Bool
    /// Deletes the application; `completion` runs on the main actor with whether it went.
    func uninstall(applicationAt bundleURL: URL, completion: @escaping @MainActor @Sendable (Bool) -> Void)
}

/// Where the springboard's badges come from: the labels applications set on their Dock tiles, and
/// Notification Center's counts, reported as ``BadgeLabelUpdate``s that a ``BadgeLabelStore`` merges.
@MainActor
package protocol SpringboardBadgeSource: AnyObject {
    /// Starts reporting: first everything known now, then each change, until ``stop()``. Called when the
    /// springboard shows.
    func start(update: @escaping @MainActor (BadgeLabelUpdate) -> Void)
    /// Stops reporting and drops `update`. Called when the springboard is torn down.
    func stop()
}

/// The Dock under an icon dragged out of the springboard, as macOS 15's Launchpad handed a dragged icon to
/// the Dock (`-[Springboard didDragItem:withEvent:andLayer:]`, 15.5 `0x1000936BC`, and
/// `didEndDragOfItem:withEvent:andLayer:`, `0x100093AD4`): on the Dock the icon rides above it, dimmed to
/// half, and the Dock opens a gap for an application, where letting go keeps it.
@MainActor
package protocol SpringboardDockDropTarget: AnyObject {
    /// Whether `globalPoint` — top-left origin, as `CGEvent.location` — is on the Dock.
    func contains(_ globalPoint: CGPoint) -> Bool
    /// A transparent window above the Dock, not yet on screen, for the dragged icon to ride in while it is
    /// on the Dock; nil where none can be made, and the icon stays under the Dock.
    func makeDragWindow() -> (any SpringboardDragWindow)?
    /// The pointer brought an application onto the Dock: the Dock opens a gap for it under the pointer, as
    /// for an application dragged in from the Finder. Nil where it cannot; letting go there then does
    /// nothing.
    func beginDrag(ofApplicationAt bundleURL: URL, at globalPoint: CGPoint) -> (any SpringboardDockDrag)?
}

/// A transparent window above the Dock, covering the display the springboard shows on, that carries the
/// dragged icon while it is on the Dock. macOS 15 carried every dragged icon in such a window, at the
/// dragging level (`-[ECSBDragCapture _beginDragOfItemLayerWithEvent:itemFrame:]`, 15.5 `0x1000B4B98`).
@MainActor
package protocol SpringboardDragWindow: AnyObject {
    /// Covers the display; what is put in it is drawn above the Dock.
    var rootLayer: CALayer { get }
    func orderIn()
    func orderOut()
}

/// An application held over the Dock, the Dock keeping a gap open for it under the pointer.
@MainActor
package protocol SpringboardDockDrag: AnyObject {
    /// The pointer moved, still on the Dock: the gap follows it.
    func move(to globalPoint: CGPoint)
    /// Let go on the Dock. The drag is over either way, and the Dock is as it was apart from what the
    /// result says.
    func drop(at globalPoint: CGPoint) -> SpringboardDockDropResult
    /// The pointer left the Dock, the drag was cancelled or the springboard is going: the gap closes and
    /// the Dock is as it was. Does nothing once the drag is over.
    func cancel()
}

/// What letting go of an application on the Dock did.
package enum SpringboardDockDropResult: Equatable, Sendable {
    /// The Dock kept the application where it had opened the gap.
    case kept
    /// Let go on the Trash, which macOS 15 answered by asking to delete the application.
    case trash
    /// Nothing: the Dock had no gap there, or could not take the application.
    case none
}

/// A glass behind the pages, kept alive for as long as it shows.
@MainActor
package protocol SpringboardGlassBackground: AnyObject {
    var rootLayer: CALayer { get }
}

/// What a hosted text field starts with.
package struct SpringboardHostedTextFieldConfiguration: Sendable, Equatable {
    package let isSearchField: Bool
    package let string: String
    package let selectsAll: Bool
    /// The text area's size, which the hosted field fills.
    package let size: CGSize
    package let fontSize: CGFloat
    /// The text area's top-left corner on screen, from the top left of the main display.
    package let screenTopLeft: CGPoint
    /// The font's weight, on Core Text's scale (Bold is 0.4); nil for macOS 15's Light.
    package let fontWeight: CGFloat?
    /// How the text lines up; nil for macOS 15's: natural in the search field, centred in a folder's name.
    package let alignment: Alignment?

    /// How a hosted field's text lines up.
    package enum Alignment: Sendable, Equatable {
        /// From the text area's left edge, as the iOS style's folder name is set.
        case left
        case center
    }

    package init(
        isSearchField: Bool,
        string: String,
        selectsAll: Bool,
        size: CGSize,
        fontSize: CGFloat,
        screenTopLeft: CGPoint,
        fontWeight: CGFloat? = nil,
        alignment: Alignment? = nil
    ) {
        self.isSearchField = isSearchField
        self.string = string
        self.selectsAll = selectsAll
        self.size = size
        self.fontSize = fontSize
        self.screenTopLeft = screenTopLeft
        self.fontWeight = fontWeight
        self.alignment = alignment
    }
}

/// A springboard text field another process hosts so that input methods work in it, shown in the
/// springboard through a layer. Until it is hosted, and once it no longer is, the springboard edits the
/// field itself.
@MainActor
package protocol SpringboardHostedTextField: AnyObject {
    var configuration: SpringboardHostedTextFieldConfiguration { get }
    /// Called with the layer showing the hosted field once it is hosted, and with nil when it goes.
    var hostLayerDidChange: ((CALayer?) -> Void)? { get set }
    /// Called with the hosted field's text, and whether Return, Enter or Escape ended the editing.
    var stringDidChange: ((String, Bool) -> Void)? { get set }
    /// What the springboard's own editing holds now, to bring a late-hosted field up to date.
    var currentString: (() -> String)? { get set }
    var isHosted: Bool { get }
    /// Whether an input method is composing text in it: every key is the field's then.
    var isComposing: Bool { get }

    func begin()
    /// Commits any composing text and lets the hosted field go. `finalString` gets the text as the field
    /// ended, and whether it was hosted here when it ended.
    func end(finalString: (@MainActor (_ endedString: String, _ wasHosted: Bool) -> Void)?)
    func setString(_ string: String)
    /// Without the focus the hosted field shows no caret, as 15's did not.
    func setFocus(_ newHasFocus: Bool)
    /// Hands it the key or modifier event being handled; returns whether it went.
    func forwardCurrentKeyEvent() -> Bool
    /// Hands it the mouse event being handled, placed as it falls on the field; returns whether it went.
    func forwardCurrentMouseEvent() -> Bool
}

extension SpringboardHostedTextField {
    /// Lets the hosted field go without asking for its final text.
    func end() {
        end(finalString: nil)
    }
}

/// What the confirmation asked before deleting an application shows, and where.
package struct SpringboardHostedDeletionConfirmationConfiguration {
    /// The icon as the springboard draws it; nil leaves the other process the bundle's own icon.
    package let icon: CGImage?
    package let bundleURL: URL
    package let message: String
    package let cancelButtonTitle: String
    package let deleteButtonTitle: String
    /// The icon's centre on screen, from the top left of the main display; the popover hangs below it.
    package let screenIconCenter: CGPoint

    package init(icon: CGImage?, bundleURL: URL, message: String, cancelButtonTitle: String, deleteButtonTitle: String, screenIconCenter: CGPoint) {
        self.icon = icon
        self.bundleURL = bundleURL
        self.message = message
        self.cancelButtonTitle = cancelButtonTitle
        self.deleteButtonTitle = deleteButtonTitle
        self.screenIconCenter = screenIconCenter
    }
}

/// macOS 15's confirmation for deleting an application, shown by another process: a popover whose own
/// window goes on screen over the springboard's, as the Dock's ecap service showed it. Clicks on it never
/// reach the springboard; the keys still do, and the springboard answers them itself. Only the springboard
/// closes it.
@MainActor
package protocol SpringboardHostedDeletionConfirmation: AnyObject {
    var configuration: SpringboardHostedDeletionConfirmationConfiguration { get }
    /// Called with the button pressed in the popover, which stays up until it is dismissed.
    var answerHandler: ((SpringboardDeletionChoice) -> Void)? { get set }
    /// Called when the popover could not be shown; the springboard asks with its own instead.
    var presentationDidFail: (() -> Void)? { get set }
    /// Called when the popover went away by itself, with the process that showed it.
    var interruptionHandler: (() -> Void)? { get set }

    func present()
    /// Closes the popover, however the question was answered.
    func dismiss()
}

/// The system's input methods, for a host whose own window takes the keyboard: the springboard offers
/// them the keys that would type into a field, and every key while they compose.
@MainActor
package protocol SpringboardInputMethod: AnyObject {
    /// The showing springboard, whose field the input methods type into.
    var client: (any SpringboardInputMethodClient)? { get set }
    /// Offers the key or modifier event being handled to the input methods; returns whether they took it.
    /// A key they turn into a command, such as moving the caret, is not taken: it stays the springboard's.
    func handleCurrentEvent() -> Bool
    /// Tells the input methods that what they were composing was taken as typed, by a click elsewhere or
    /// the field going away, so that they start afresh.
    func discardComposition()
}

/// The springboard's side of the input methods: the field taking text — the folder's name while it is
/// renamed, the search field otherwise. Ranges count UTF-16 units of the field's text as shown, with what
/// is being composed in place of the selection, as AppKit's text input does.
@MainActor
package protocol SpringboardInputMethodClient: AnyObject {
    /// The field's text as shown; nil while no field takes text.
    var inputMethodText: String? { get }
    var inputMethodSelectedRange: NSRange { get }
    /// What is being composed; nil while nothing is.
    var inputMethodMarkedRange: NSRange? { get }
    /// Typed or committed text, in place of the selection or the composed text.
    func inputMethodInsert(_ text: String)
    func inputMethodSetMarkedText(_ text: String, selectedUTF16Range: NSRange)
    /// Takes what was being composed as typed (`unmarkText`).
    func inputMethodCommitMarkedText()
    /// Where the caret is, for the input method's candidate window: points, from the bottom left of the
    /// display the springboard shows on.
    func inputMethodCaretRect() -> CGRect?
}

// MARK: - Until a host is chosen

/// The host until one is chosen, as in unit tests: no window or badges unless a test gives it them, no
/// wallpaper, no glass, no hosted fields or deletion confirmation, no uninstaller and none of the Dock's
/// resources, a Dock of the default size that takes no drops, and the replicas of the Dock's layer classes.
final class DetachedSpringboardHost: SpringboardHost {
    nonisolated init() {}

    /// Makes the window a test shows the springboard in; nil, as until a test sets it, makes none.
    var windowFactory: ((CGDirectDisplayID) -> (any SpringboardWindow)?)?
    /// The badge source a test gives the springboard; nil, as until a test sets it, shows no badges.
    var testBadgeSource: (any SpringboardBadgeSource)?

    nonisolated var layerFactory: any SpringboardLayerFactory {
        ReplicaSpringboardLayerFactory()
    }

    nonisolated var preferences: UserDefaults {
        .standard
    }

    nonisolated var libraryConfiguration: LaunchpadLibrary.Configuration {
        .standard(itemsPerPage: SpringboardPreferences.itemsPerPage)
    }

    nonisolated var resourceBundle: Bundle? {
        nil
    }

    var dockDisplayIdentifier: CGDirectDisplayID? {
        nil
    }

    func dockGeometry(onDisplay displayIdentifier: CGDirectDisplayID) -> SpringboardDockGeometry {
        .standard
    }

    /// Whether the springboard leaves the Dock its room; true, keeping 15's grid, unless a test sets it.
    var testReservesDockRoom = true

    var reservesDockRoom: Bool {
        testReservesDockRoom
    }

    var iconStyle: SpringboardIconStyle? {
        nil
    }

    var applicationUninstaller: (any SpringboardApplicationUninstaller)? {
        nil
    }

    var badgeSource: (any SpringboardBadgeSource)? {
        testBadgeSource
    }

    func makeWindow(onDisplay displayIdentifier: CGDirectDisplayID) -> (any SpringboardWindow)? {
        windowFactory?(displayIdentifier)
    }

    func wallpaperImage(onDisplay displayIdentifier: CGDirectDisplayID) -> CGImage? {
        nil
    }

    /// Reduce Motion as a test sets it; off until then, whatever the machine running the tests says. GitHub's
    /// macOS runners turn it on (`actions/runner-images`' `configure-system.sh`), and a test of an animation
    /// must see the same animation there as on a development machine.
    var testReducesMotion = false

    var reducesMotion: Bool {
        testReducesMotion
    }

    var offersGlassBackground: Bool {
        false
    }

    func makeGlassBackground(frame: CGRect, scale: CGFloat, backdropGroupName: String) -> (any SpringboardGlassBackground)? {
        nil
    }

    func makeHostedTextField(configuration: SpringboardHostedTextFieldConfiguration) -> (any SpringboardHostedTextField)? {
        nil
    }

    func makeHostedDeletionConfirmation(configuration: SpringboardHostedDeletionConfirmationConfiguration) -> (any SpringboardHostedDeletionConfirmation)? {
        nil
    }

    var inputMethod: (any SpringboardInputMethod)? {
        nil
    }

    func isOnDock(_ globalPoint: CGPoint) -> Bool {
        false
    }

    func setDockVisibility(_ visibility: SpringboardDockVisibility) {}

    var dockDropTarget: (any SpringboardDockDropTarget)? {
        nil
    }
}
