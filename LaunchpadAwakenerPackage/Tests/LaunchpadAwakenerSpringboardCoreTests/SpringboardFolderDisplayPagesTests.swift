import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import Testing
import TestingSupport

/// The iOS style shows a folder in pages of nine over the stored folder, whose pages stay as large as a
/// page of the main grid; a drop on a shown page is mapped back to a stored page and index the existing
/// edits take.
@Suite("Folder display pages")
struct SpringboardFolderDisplayPagesTests {
    // MARK: - Fixtures

    private static func application(_ title: String, rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: title,
            bundleIdentifier: "com.example.\(title.lowercased())",
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    /// A folder whose stored pages hold `pageTitles`; pages are numbered from 100, applications from 1.
    private static func folder(pageTitles: [[String]]) -> LaunchpadFolder {
        var nextRowIdentifier: Int64 = 0
        return LaunchpadFolder(
            identifier: LaunchpadItemIdentifier(rowIdentifier: 50),
            title: "Tools",
            pages: pageTitles.enumerated().map { pageIndex, titles in
                LaunchpadFolderPage(
                    identifier: pageIdentifier(pageIndex),
                    applications: titles.map { title in
                        nextRowIdentifier += 1
                        return application(title, rowIdentifier: nextRowIdentifier)
                    }
                )
            }
        )
    }

    private static func pageIdentifier(_ pageIndex: Int) -> LaunchpadItemIdentifier {
        LaunchpadItemIdentifier(rowIdentifier: Int64(100 + pageIndex))
    }

    private static func titles(_ count: Int, startingAt first: Int = 1) -> [String] {
        (first..<(first + count)).map { "App\($0)" }
    }

    private static func pageTitles(of displayPages: SpringboardFolderDisplayPages) -> [[String]] {
        displayPages.pages.map { page in page.map(\.title) }
    }

    private static func identifier(of title: String, in folder: LaunchpadFolder) throws -> LaunchpadItemIdentifier {
        try #require(folder.applications.first { $0.title == title }?.identifier)
    }

    // MARK: - Pages

    @Test("the stored pages are read one after another, in their order")
    func flattensStoredPagesInOrder() {
        let folder = Self.folder(pageTitles: [["A", "B", "C"], ["D"], ["E", "F"]])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)

        #expect(displayPages.applications.map(\.title) == ["A", "B", "C", "D", "E", "F"])
        #expect(Self.pageTitles(of: displayPages) == [["A", "B", "C", "D", "E", "F"]])
    }

    @Test("the applications are cut into pages of nine, whatever size the stored pages are")
    func splitsIntoPagesOfNine() {
        #expect(SpringboardFolderDisplayPages.itemsPerDisplayPage == 9)
        // Two stored pages of a 5 × 3 main grid's 15, the second partly filled.
        let folder = Self.folder(pageTitles: [Self.titles(15), Self.titles(5, startingAt: 16)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)

        #expect(displayPages.pages.map(\.count) == [9, 9, 2])
        #expect(Self.pageTitles(of: displayPages)[1].first == "App10")
        #expect(Self.pageTitles(of: displayPages)[2] == ["App19", "App20"])
    }

    @Test("a folder of exactly nine shows one page, or a second, empty one while something is dragged into it")
    func addsEmptyDisplayPageWhileDraggingIntoFullFolder() {
        let fullFolder = Self.folder(pageTitles: [Self.titles(9)])
        #expect(SpringboardFolderDisplayPages(folder: fullFolder, addsEmptyPageWhenFull: false).pages.map(\.count) == [9])
        let draggingPages = SpringboardFolderDisplayPages(folder: fullFolder, addsEmptyPageWhenFull: true)
        #expect(draggingPages.pages.map(\.count) == [9, 0])

        // The empty page takes a drop: after the last application.
        let position = draggingPages.storedPosition(forDisplayPage: 1, slot: 0, storedItemsPerPage: 35)
        #expect(position?.pageIdentifier == Self.pageIdentifier(0))
        #expect(position?.index == 9)

        // A last page with room left needs no extra page.
        let roomyFolder = Self.folder(pageTitles: [Self.titles(10)])
        #expect(SpringboardFolderDisplayPages(folder: roomyFolder, addsEmptyPageWhenFull: true).pages.map(\.count) == [9, 1])
    }

    @Test("an empty folder shows one empty page and has nowhere stored to drop into")
    func showsEmptyFolderAsOneEmptyPage() {
        let folder = Self.folder(pageTitles: [])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: true)

        #expect(displayPages.pages.map(\.count) == [0])
        #expect(displayPages.storedPosition(forDisplayPage: 0, slot: 0, storedItemsPerPage: 35) == nil)
    }

    // MARK: - From a shown slot to a stored position

    @Test("slot k of shown page p is the (9p + k)th application, found on the stored page it falls on")
    func mapsDisplaySlotToStoredPosition() {
        let folder = Self.folder(pageTitles: [Self.titles(12), Self.titles(12, startingAt: 13)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)

        // Flat 9 · 1 + 4 = 13: the second application of the second stored page.
        let position = displayPages.storedPosition(forDisplayPage: 1, slot: 4, storedItemsPerPage: 35)
        #expect(position?.pageIdentifier == Self.pageIdentifier(1))
        #expect(position?.index == 1)

        // Flat 3: inside the first stored page.
        let firstPagePosition = displayPages.storedPosition(forDisplayPage: 0, slot: 3, storedItemsPerPage: 35)
        #expect(firstPagePosition?.pageIdentifier == Self.pageIdentifier(0))
        #expect(firstPagePosition?.index == 3)

        // Back again.
        let shown = displayPages.displayPosition(forStoredPage: Self.pageIdentifier(1), index: 1)
        #expect(shown?.displayPageIndex == 1)
        #expect(shown?.slot == 4)
        #expect(displayPages.displayPosition(forStoredPage: LaunchpadItemIdentifier(rowIdentifier: 999), index: 0) == nil)
    }

    @Test("a drop between two stored pages goes to the end of the earlier one while it has room")
    func putsBoundaryDropAtEndOfEarlierPage() {
        let folder = Self.folder(pageTitles: [Self.titles(5), Self.titles(5, startingAt: 6)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)

        let position = displayPages.storedPosition(forDisplayPage: 0, slot: 5, storedItemsPerPage: 35)
        #expect(position?.pageIdentifier == Self.pageIdentifier(0))
        #expect(position?.index == 5)
    }

    @Test("a drop between two stored pages goes to the start of the later one when the earlier is full")
    func putsBoundaryDropOnLaterPageWhenEarlierIsFull() {
        let folder = Self.folder(pageTitles: [Self.titles(5), Self.titles(3, startingAt: 6)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)

        let position = displayPages.storedPosition(forDisplayPage: 0, slot: 5, storedItemsPerPage: 5)
        #expect(position?.pageIdentifier == Self.pageIdentifier(1))
        #expect(position?.index == 0)
    }

    @Test("an empty stored page takes a drop at its boundary when the page before it is full")
    func dropsOntoEmptyStoredPage() {
        let folder = Self.folder(pageTitles: [Self.titles(3), [], Self.titles(2, startingAt: 4)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)
        #expect(displayPages.pages.map(\.count) == [5])

        let fullBefore = displayPages.storedPosition(forDisplayPage: 0, slot: 3, storedItemsPerPage: 3)
        #expect(fullBefore?.pageIdentifier == Self.pageIdentifier(1))
        #expect(fullBefore?.index == 0)

        let roomBefore = displayPages.storedPosition(forDisplayPage: 0, slot: 3, storedItemsPerPage: 35)
        #expect(roomBefore?.pageIdentifier == Self.pageIdentifier(0))
        #expect(roomBefore?.index == 3)
    }

    @Test("a drop past the last application goes after it; slots and pages out of range are pulled in")
    func putsDropPastLastItemAtEnd() {
        let folder = Self.folder(pageTitles: [Self.titles(5), Self.titles(6, startingAt: 6)])
        let displayPages = SpringboardFolderDisplayPages(folder: folder, addsEmptyPageWhenFull: false)
        #expect(displayPages.pages.map(\.count) == [9, 2])

        for (displayPageIndex, slot) in [(1, 2), (1, 8), (1, 40), (5, 0)] {
            let position = displayPages.storedPosition(forDisplayPage: displayPageIndex, slot: slot, storedItemsPerPage: 35)
            #expect(position?.pageIdentifier == Self.pageIdentifier(1))
            #expect(position?.index == 6)
        }
        // A slot past the end of a full shown page is its last cell, as 15 put an icon joining a full page.
        let lastCell = displayPages.storedPosition(forDisplayPage: 0, slot: 12, storedItemsPerPage: 35)
        #expect(lastCell?.pageIdentifier == Self.pageIdentifier(1))
        #expect(lastCell?.index == 3)
        let first = displayPages.storedPosition(forDisplayPage: -1, slot: -3, storedItemsPerPage: 35)
        #expect(first?.pageIdentifier == Self.pageIdentifier(0))
        #expect(first?.index == 0)
    }

    @Test("the dragged application is left out, as the edits take it out before placing it")
    func leavesDraggedApplicationOut() throws {
        let folder = Self.folder(pageTitles: [["A", "B", "C"], ["D", "E"]])
        let draggedIdentifier = try Self.identifier(of: "B", in: folder)
        let displayPages = SpringboardFolderDisplayPages(folder: folder, leavingOut: draggedIdentifier, addsEmptyPageWhenFull: false)

        #expect(Self.pageTitles(of: displayPages) == [["A", "C", "D", "E"]])
        // Between D and E.
        let position = displayPages.storedPosition(forDisplayPage: 0, slot: 3, storedItemsPerPage: 3)
        #expect(position?.pageIdentifier == Self.pageIdentifier(1))
        #expect(position?.index == 1)
    }

    @Test("a stored page the dragged application leaves empty still takes the drop")
    func keepsPageEmptiedByDraggedApplication() throws {
        let folder = Self.folder(pageTitles: [["A", "B", "C"], ["D"]])
        let draggedIdentifier = try Self.identifier(of: "D", in: folder)
        let displayPages = SpringboardFolderDisplayPages(folder: folder, leavingOut: draggedIdentifier, addsEmptyPageWhenFull: false)

        let position = displayPages.storedPosition(forDisplayPage: 0, slot: 3, storedItemsPerPage: 3)
        #expect(position?.pageIdentifier == Self.pageIdentifier(1))
        #expect(position?.index == 0)
    }

    // MARK: - Through the store

    /// A store with one root page holding a folder whose pages hold `pageTitles`.
    private static func makeStore(in directoryURL: URL, folderPageTitles pageTitles: [[String]]) throws -> LaunchpadStore {
        let store = try LaunchpadStore(databaseURL: directoryURL.appendingPathComponent("Launchpad.db"))
        let rootPage = try store.appendPage(to: store.rootIdentifier)
        let folder = try store.appendFolder(titled: "Tools", to: rootPage)
        for (pageIndex, titles) in pageTitles.enumerated() {
            let folderPage = pageIndex == 0 ? folder.firstPage : try store.appendPage(to: folder.folder)
            for title in titles {
                try store.appendApplication(LaunchpadApplicationRecord(title: title, bundleIdentifier: "com.example.\(title.lowercased())"), to: folderPage)
            }
        }
        return store
    }

    @Test(
        "a drop stored through the mapping reads back where it was shown",
        arguments: [
            // From the first stored page onto the second.
            ("App2", 1, 7),
            // From the last to the very front, spilling the first stored page over.
            ("App20", 0, 0),
            // Onto the boundary between the two stored pages.
            ("App1", 1, 5),
            // Past the last application.
            ("App3", 2, 5),
        ]
    )
    func storesDropWhereItWasShown(moving title: String, displayPage displayPageIndex: Int, slot: Int) throws {
        try withTemporaryDirectory { directoryURL in
            let itemsPerPage = 15
            let store = try Self.makeStore(in: directoryURL, folderPageTitles: [Self.titles(15), Self.titles(5, startingAt: 16)])
            let folder = try #require(try store.layout().folders.first)
            let draggedIdentifier = try Self.identifier(of: title, in: folder)
            let displayPages = SpringboardFolderDisplayPages(folder: folder, leavingOut: draggedIdentifier, addsEmptyPageWhenFull: true)
            var expectedOrder = displayPages.applications.map(\.title)
            let flatIndex = min(SpringboardFolderDisplayPages.itemsPerDisplayPage * displayPageIndex + slot, expectedOrder.count)
            expectedOrder.insert(title, at: flatIndex)

            let position = try #require(displayPages.storedPosition(forDisplayPage: displayPageIndex, slot: slot, storedItemsPerPage: itemsPerPage))
            try store.moveItem(draggedIdentifier, toIndex: position.index, onPage: position.pageIdentifier, itemsPerPage: itemsPerPage)

            let storedFolder = try #require(try store.layout().folders.first)
            #expect(storedFolder.applications.map(\.title) == expectedOrder)
            #expect(storedFolder.pages.allSatisfy { $0.applications.count <= itemsPerPage })
        }
    }
}
