import Foundation

/// The pages an open folder shows with the iOS folders option: its applications in stored order, stored pages one
/// after another, cut into pages of nine.
///
/// The store keeps a folder's pages as large as a page of the main grid, and the iOS panel leaves them
/// so — switching the option or editing in the organizer never rearranges a folder. These display pages are
/// a view over the stored ones, and ``storedPosition(forDisplayPage:slot:storedItemsPerPage:)`` maps a
/// drop on them back to the stored page and index the existing edits (`LaunchpadEdit.move`) take.
///
/// The edits take the dragged application out before placing it, so a drag inside the folder builds its
/// display pages ``init(folder:leavingOut:addsEmptyPageWhenFull:)`` without it: slots and indices then
/// count the other applications only, and a stored page the dragged one leaves empty is still there to
/// drop onto.
package struct SpringboardFolderDisplayPages: Sendable, Equatable {
    package static let itemsPerDisplayPage = SpringboardIOSFolderMetrics.itemsPerPage

    /// A stored page, as many applications as it holds without the one left out.
    private struct StoredPage: Sendable, Equatable {
        let identifier: LaunchpadItemIdentifier
        let applicationCount: Int
    }

    /// Every application shown, in stored order.
    package let applications: [LaunchpadApplication]
    /// ``applications`` in pages of ``itemsPerDisplayPage``; at least one, empty for an empty folder.
    package let pages: [[LaunchpadApplication]]
    private let storedPages: [StoredPage]

    /// - Parameters:
    ///   - leftOutApplicationIdentifier: The application being dragged, which the edits take out before
    ///     placing it; nil when nothing in the folder is.
    ///   - addsEmptyPageWhenFull: While dragging, a last page that is full gets an empty page after it to
    ///     drag onto, as iOS adds one.
    package init(folder: LaunchpadFolder, leavingOut leftOutApplicationIdentifier: LaunchpadItemIdentifier? = nil, addsEmptyPageWhenFull: Bool) {
        let storedApplications = folder.pages.map { page in
            page.applications.filter { $0.identifier != leftOutApplicationIdentifier }
        }
        storedPages = zip(folder.pages, storedApplications).map { page, applications in
            StoredPage(identifier: page.identifier, applicationCount: applications.count)
        }
        let shownApplications = storedApplications.flatMap(\.self)
        var pages = stride(from: 0, to: shownApplications.count, by: Self.itemsPerDisplayPage).map { start in
            Array(shownApplications[start..<min(start + Self.itemsPerDisplayPage, shownApplications.count)])
        }
        if pages.isEmpty || (addsEmptyPageWhenFull && shownApplications.count % Self.itemsPerDisplayPage == 0) {
            pages.append([])
        }
        applications = shownApplications
        self.pages = pages
    }

    /// Where a drop at `slot` of display page `displayPageIndex` goes in the stored folder: the
    /// `9 · displayPageIndex + slot`th application, counted along the stored pages. A drop between two
    /// stored pages goes to the end of the earlier one, or, when it holds `storedItemsPerPage` already, to
    /// the start of the later one; a full stored page that takes a drop spills over the way the store
    /// tidies up. A slot past a page's last cell is that cell, as an icon joining a full page takes it; a
    /// position past the last application is just after it.
    ///
    /// - Returns: The stored page and index for `LaunchpadEdit.move`; nil for a folder with no stored page.
    package func storedPosition(forDisplayPage displayPageIndex: Int, slot: Int, storedItemsPerPage: Int) -> (pageIdentifier: LaunchpadItemIdentifier, index: Int)? {
        guard let lastStoredPage = storedPages.last else { return nil }
        let clampedSlot = min(max(slot, 0), Self.itemsPerDisplayPage - 1)
        let flatIndex = min(Self.itemsPerDisplayPage * max(displayPageIndex, 0) + clampedSlot, applications.count)

        var pageStart = 0
        for storedPage in storedPages {
            let pageEnd = pageStart + storedPage.applicationCount
            if flatIndex < pageEnd || (flatIndex == pageEnd && storedPage.applicationCount < storedItemsPerPage) {
                return (storedPage.identifier, flatIndex - pageStart)
            }
            pageStart = pageEnd
        }
        // Past the end of a full last page: after its last application, for the store to spill over.
        return (lastStoredPage.identifier, lastStoredPage.applicationCount)
    }

    /// The display page and slot of `index` on the stored page `pageIdentifier`, the reverse of
    /// ``storedPosition(forDisplayPage:slot:storedItemsPerPage:)``; nil when the folder has no such page.
    package func displayPosition(forStoredPage pageIdentifier: LaunchpadItemIdentifier, index: Int) -> (displayPageIndex: Int, slot: Int)? {
        var pageStart = 0
        for storedPage in storedPages {
            if storedPage.identifier == pageIdentifier {
                let flatIndex = pageStart + min(max(index, 0), storedPage.applicationCount)
                return (flatIndex / Self.itemsPerDisplayPage, flatIndex % Self.itemsPerDisplayPage)
            }
            pageStart += storedPage.applicationCount
        }
        return nil
    }
}
