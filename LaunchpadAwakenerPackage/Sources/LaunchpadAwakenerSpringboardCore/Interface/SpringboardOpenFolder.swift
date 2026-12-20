import CoreGraphics
import QuartzCore

/// An open folder's panel, whichever the iOS folders option picks: macOS 15's full-width
/// ``SpringboardFolderPanel``, or the 3 × 3 ``SpringboardIOSFolderPanel``. The interface opens, closes, hit-tests and renames
/// through this, never asking which one it has.
///
/// Points handed in are in the folder layer's superlayer, the container; ``panelFrame`` is in the folder
/// layer.
@MainActor
protocol SpringboardOpenFolder: AnyObject {
    /// The folder as last stored.
    var folder: LaunchpadFolder { get }
    var pages: SpringboardPagedGrids { get }
    /// Hangs on the container layer while the folder shows.
    var folderLayer: CALayer { get }
    /// The panel the pages show in, in the folder layer: a drag whose icon leaves it leaves the folder.
    var panelFrame: CGRect { get }
    /// Rows on one of the panel's pages, for an empty page added while dragging.
    var rowCount: Int { get }
    /// Whether the folder was made moments before; see ``SpringboardFolderPanel/isNew``.
    var isNew: Bool { get }
    /// Whether the main pages are out of sight while this panel shows: macOS 15's panel fades them to 0,
    /// the iOS one only blurs and tints them. The springboard's entrance, exit and pinch move only what shows.
    var hidesMainPages: Bool { get }
    var titleLayer: SpringboardLabelLayer { get }
    var titleEditorLayer: SpringboardTitleEditorLayer { get }

    /// Takes the folder as stored now, after an edit; keeps the page shown.
    func update(with newFolder: LaunchpadFolder, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void)
    /// Takes `newFolder` and rebuilds the pages from it, on `pageIndex`.
    func reload(with newFolder: LaunchpadFolder, pageIndex: Int, itemLayerWasFilled: @escaping (SpringboardItemLayer) -> Void)
    func setTitle(_ title: String)

    func isInsidePanel(_ point: CGPoint) -> Bool
    /// Whether a press at `point` starts renaming.
    func isOnTitle(_ point: CGPoint) -> Bool
    /// Whether a press at `point` stays with the editor while the folder is renamed.
    func isInTitleEditor(_ point: CGPoint) -> Bool
    /// `point` in the editor's own coordinates.
    func pointInTitleEditor(_ point: CGPoint) -> CGPoint

    /// Puts the panel up already open over `folderItemLayer`, with nothing animated, for a springboard
    /// reopening with this folder open.
    func showOpen(over folderItemLayer: SpringboardItemLayer, springboardLayer: CALayer, containerLayer: CALayer)
    /// Opens the panel out of `folderItemLayer`, adding the folder layer to `containerLayer`.
    /// `completion` gets whether it finished opening: a close started meanwhile turns it back instead.
    func animateOpen(
        from folderItemLayer: SpringboardItemLayer,
        springboardLayer: CALayer,
        containerLayer: CALayer,
        completion: @escaping @MainActor (_ didFinishOpening: Bool) -> Void
    )
    /// Closes the panel into `folderItemLayer`, or fades it where there is none, from wherever an opening
    /// has got to; `completion` runs once the panel is gone and the folder icon is back.
    func animateClose(to folderItemLayer: SpringboardItemLayer?, springboardLayer: CALayer, completion: @escaping @MainActor () -> Void)
    /// Takes the panel away at once and gives the springboard back as it was before the folder opened.
    func removeAtOnce(springboardLayer: CALayer)
}
