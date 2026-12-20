import Foundation

/// Where the springboard stands: the main page it shows, and the folder open over it with that folder's
/// page.
///
/// macOS 15 built its Launchpad once for the Dock's lifetime, and hiding left both alone — it only cleared
/// the search, the selection and jiggle mode (`-[Springboard _cleanupBeforeExitAnimation]`, 15.5
/// `0x100030768`; `_cleanupAfterExitAnimation:openCount:`, `0x100030EF8`; `-[ECSBSpringboard setVisible:]`,
/// `0x10002E610`) — so it reopened where it had been left. This payload builds the springboard afresh for
/// every showing and carries a position from one to the next instead. Like 15's, it lives in memory only:
/// the Dock starting again starts on the first page.
package struct SpringboardPosition: Equatable, Sendable, CustomStringConvertible {
    package struct OpenFolder: Equatable, Sendable {
        package var identifier: LaunchpadItemIdentifier
        package var pageIndex: Int
        /// The style whose pages ``pageIndex`` counts: macOS 15's panel shows the stored pages, the iOS panel
        /// display pages of nine (see ``SpringboardFolderDisplayPages``). Only its ``SpringboardStyle/iOSFolders``
        /// counts: the other options leave the panel's pages alone.
        package var pageStyle: SpringboardStyle

        package init(identifier: LaunchpadItemIdentifier, pageIndex: Int, pageStyle: SpringboardStyle) {
            self.identifier = identifier
            self.pageIndex = pageIndex
            self.pageStyle = pageStyle
        }
    }

    /// What a position comes to in a layout that may have changed since it was taken.
    package struct Resolution: Equatable, Sendable {
        package var mainPageIndex: Int
        /// The folder to open over the main page, as the layout has it now; nil for none.
        package var folder: LaunchpadFolder?
        /// The folder's page to open on, among the pages the style it is resolved for shows.
        package var folderPageIndex: Int
    }

    package var mainPageIndex: Int
    package var openFolder: OpenFolder?

    package init(mainPageIndex: Int = 0, openFolder: OpenFolder? = nil) {
        self.mainPageIndex = mainPageIndex
        self.openFolder = openFolder
    }

    /// The first page with nothing open: where the springboard starts once the Dock has started.
    package static let firstPage = SpringboardPosition()

    /// The page and the folder to show in `layout`, in `style`. A folder still there opens on its page —
    /// clamped to the pages it has now — over the page it sits on; a folder gone since leaves the main page
    /// alone; a page gone since gives way to the last one. A folder left open in the other folder style —
    /// the iOS folders option switched since — opens on the page that holds the first application of the
    /// page it was left on; one left on a page it no longer has, or on an empty one, opens on its first page.
    /// A change of the other options alone keeps the page.
    package func resolved(in layout: LaunchpadLayout, style: SpringboardStyle) -> Resolution {
        if let openFolder {
            for (pageIndex, page) in layout.pages.enumerated() {
                for case .folder(let folder) in page.items where folder.identifier == openFolder.identifier {
                    return Resolution(
                        mainPageIndex: pageIndex,
                        folder: folder,
                        folderPageIndex: Self.folderPageIndex(of: openFolder, in: folder, style: style)
                    )
                }
            }
        }
        let lastPageIndex = max(layout.pages.count - 1, 0)
        return Resolution(mainPageIndex: min(max(mainPageIndex, 0), lastPageIndex), folder: nil, folderPageIndex: 0)
    }

    /// `openFolder`'s page among the pages `folder` shows in `style`.
    private static func folderPageIndex(of openFolder: OpenFolder, in folder: LaunchpadFolder, style: SpringboardStyle) -> Int {
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)
        switch (openFolder.pageStyle.contains(.iOSFolders), style.contains(.iOSFolders)) {
        case (false, false):
            return min(max(openFolder.pageIndex, 0), max(folder.pages.count - 1, 0))
        case (true, true):
            return min(max(openFolder.pageIndex, 0), displayPages.pages.count - 1)
        case (false, true):
            guard folder.pages.indices.contains(openFolder.pageIndex) else { return 0 }
            let storedPage = folder.pages[openFolder.pageIndex]
            guard !storedPage.applications.isEmpty,
                  let displayPosition = displayPages.displayPosition(forStoredPage: storedPage.identifier, index: 0)
            else { return 0 }
            return displayPosition.displayPageIndex
        case (true, false):
            guard displayPages.pages.indices.contains(openFolder.pageIndex),
                  let firstApplication = displayPages.pages[openFolder.pageIndex].first
            else { return 0 }
            return folder.pages.firstIndex { storedPage in
                storedPage.applications.contains { $0.identifier == firstApplication.identifier }
            } ?? 0
        }
    }

    package var description: String {
        guard let openFolder else { return "page \(mainPageIndex + 1)" }
        let folderPageName = openFolder.pageStyle.contains(.iOSFolders) ? "display page" : "page"
        return "page \(mainPageIndex + 1), folder \(openFolder.identifier) open on its \(folderPageName) \(openFolder.pageIndex + 1)"
    }
}
