import Foundation
import LaunchpadAwakenerSpringboardCore
import Testing

/// The springboard reopens where it was left, as macOS 15's Launchpad did, within the layout as it is now.
@Suite("Reopening where the springboard was left")
struct SpringboardPositionTests {
    private static func application(_ rowIdentifier: Int64) -> LaunchpadApplication {
        LaunchpadApplication(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Application \(rowIdentifier)",
            bundleIdentifier: "com.example.application\(rowIdentifier)",
            bookmarkData: nil,
            legacyIconPNGData: nil
        )
    }

    /// A folder of `pageCount` pages with one application on each.
    private static func folder(_ rowIdentifier: Int64, pageCount: Int) -> LaunchpadFolder {
        LaunchpadFolder(
            identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifier),
            title: "Folder \(rowIdentifier)",
            pages: (0..<pageCount).map { pageIndex in
                let rowIdentifierOnPage = rowIdentifier * 100 + Int64(pageIndex)
                return LaunchpadFolderPage(
                    identifier: LaunchpadItemIdentifier(rowIdentifier: rowIdentifierOnPage),
                    applications: [application(rowIdentifierOnPage + 50)]
                )
            }
        )
    }

    private static let folderIdentifier = LaunchpadItemIdentifier(rowIdentifier: 50)

    /// Three pages; folder #50, three pages long, sits on the second.
    private static let layout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [.application(application(10)), .application(application(11))]),
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 2), items: [.application(application(12)), .folder(folder(50, pageCount: 3))]),
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 3), items: [.application(application(13))]),
    ])

    @Test("the first showing opens on the first page with nothing open")
    func firstShowing() {
        let resolution = SpringboardPosition.firstPage.resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 0)
        #expect(resolution.folder == nil)
    }

    @Test("reopens on the page it was left on")
    func pageLeftOn() {
        let resolution = SpringboardPosition(mainPageIndex: 2).resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 2)
        #expect(resolution.folder == nil)
    }

    @Test("a page gone since gives way to the last page")
    func pageGoneSince() {
        let resolution = SpringboardPosition(mainPageIndex: 5).resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 2)
    }

    @Test("reopens with the folder that was open, on the folder's page it was left on")
    func folderLeftOpen() {
        let position = SpringboardPosition(mainPageIndex: 1, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folderIdentifier, pageIndex: 2, pageStyle: .launchpad15))

        let resolution = position.resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 1)
        #expect(resolution.folder?.identifier == Self.folderIdentifier)
        #expect(resolution.folderPageIndex == 2)
    }

    @Test("an open folder that moved since opens over the page it sits on now")
    func folderMovedSince() {
        let position = SpringboardPosition(mainPageIndex: 0, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folderIdentifier, pageIndex: 0, pageStyle: .launchpad15))

        let resolution = position.resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 1)
        #expect(resolution.folder?.identifier == Self.folderIdentifier)
    }

    @Test("an open folder that lost pages since opens on its last page")
    func folderLostPagesSince() {
        let position = SpringboardPosition(mainPageIndex: 1, openFolder: SpringboardPosition.OpenFolder(identifier: Self.folderIdentifier, pageIndex: 7, pageStyle: .launchpad15))

        let resolution = position.resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.folderPageIndex == 2)
    }

    @Test("an open folder gone since leaves only the page it was on")
    func folderGoneSince() {
        let missingFolder = SpringboardPosition.OpenFolder(identifier: LaunchpadItemIdentifier(rowIdentifier: 99), pageIndex: 1, pageStyle: .launchpad15)

        let resolution = SpringboardPosition(mainPageIndex: 2, openFolder: missingFolder).resolved(in: Self.layout, style: .launchpad15)

        #expect(resolution.mainPageIndex == 2)
        #expect(resolution.folder == nil)
    }

    // MARK: - Switching styles

    /// A folder of two stored pages, twenty applications and five: display pages of applications 0–8,
    /// 9–17 and 18–24, so the second stored page starts on the third display page.
    private static let twoPageFolderIdentifier = LaunchpadItemIdentifier(rowIdentifier: 70)

    private static let twoPageFolderLayout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [
            .folder(LaunchpadFolder(
                identifier: twoPageFolderIdentifier,
                title: "Two pages",
                pages: [
                    LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 71), applications: (700 ..< 720).map { application($0) }),
                    LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 72), applications: (720 ..< 725).map { application($0) }),
                ]
            )),
        ]),
    ])

    private static func folderPageIndex(leftOn pageIndex: Int, in pageStyle: SpringboardStyle, reopenedIn style: SpringboardStyle) -> Int {
        let position = SpringboardPosition(openFolder: SpringboardPosition.OpenFolder(identifier: twoPageFolderIdentifier, pageIndex: pageIndex, pageStyle: pageStyle))
        return position.resolved(in: twoPageFolderLayout, style: style).folderPageIndex
    }

    @Test("a stored page reopens in the iOS style on the display page holding its first application")
    func storedPageInIOSStyle() {
        #expect(Self.folderPageIndex(leftOn: 0, in: .launchpad15, reopenedIn: .ios) == 0)
        #expect(Self.folderPageIndex(leftOn: 1, in: .launchpad15, reopenedIn: .ios) == 2)
    }

    @Test("a display page reopens in macOS 15's style on the stored page holding its first application")
    func displayPageInLaunchpad15Style() {
        #expect(Self.folderPageIndex(leftOn: 0, in: .ios, reopenedIn: .launchpad15) == 0)
        #expect(Self.folderPageIndex(leftOn: 1, in: .ios, reopenedIn: .launchpad15) == 0)
        #expect(Self.folderPageIndex(leftOn: 2, in: .ios, reopenedIn: .launchpad15) == 0)
    }

    /// A folder whose first stored page holds five applications and its second twenty: the second display
    /// page (applications 9–17) starts on the second stored page.
    private static let shortFirstPageFolderLayout = LaunchpadLayout(pages: [
        LaunchpadPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 1), items: [
            .folder(LaunchpadFolder(
                identifier: twoPageFolderIdentifier,
                title: "Short first page",
                pages: [
                    LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 71), applications: (700 ..< 705).map { application($0) }),
                    LaunchpadFolderPage(identifier: LaunchpadItemIdentifier(rowIdentifier: 72), applications: (705 ..< 725).map { application($0) }),
                ]
            )),
        ]),
    ])

    @Test("a display page whose first application is on a later stored page reopens there in macOS 15's style")
    func displayPageReopensOnLaterStoredPage() {
        func storedPageIndex(leftOn pageIndex: Int) -> Int {
            let position = SpringboardPosition(openFolder: SpringboardPosition.OpenFolder(identifier: Self.twoPageFolderIdentifier, pageIndex: pageIndex, pageStyle: .ios))
            return position.resolved(in: Self.shortFirstPageFolderLayout, style: .launchpad15).folderPageIndex
        }
        #expect(storedPageIndex(leftOn: 0) == 0)
        #expect(storedPageIndex(leftOn: 1) == 1)
        #expect(storedPageIndex(leftOn: 2) == 1)
    }

    @Test("a page the folder no longer has opens on the first page in the other style, the last in the same")
    func missingPageAcrossStyles() {
        #expect(Self.folderPageIndex(leftOn: 4, in: .launchpad15, reopenedIn: .ios) == 0)
        #expect(Self.folderPageIndex(leftOn: 7, in: .ios, reopenedIn: .launchpad15) == 0)
        #expect(Self.folderPageIndex(leftOn: 7, in: .ios, reopenedIn: .ios) == 2)
        #expect(Self.folderPageIndex(leftOn: 7, in: .launchpad15, reopenedIn: .launchpad15) == 1)
    }

    @Test("a folder page is kept as it was when only the glass or the badges changed since")
    func keepsFolderPageIndexWhenOnlyGlassOrBadgesChanged() {
        // Display pages both times.
        #expect(Self.folderPageIndex(leftOn: 2, in: .ios, reopenedIn: [.iOSFolders]) == 2)
        #expect(Self.folderPageIndex(leftOn: 2, in: [.iOSFolders], reopenedIn: [.iOSFolders, .glass, .iOSBadges]) == 2)
        // Stored pages both times.
        #expect(Self.folderPageIndex(leftOn: 1, in: .launchpad15, reopenedIn: [.glass, .iOSBadges, .iOSOpeningAnimation]) == 1)
        #expect(Self.folderPageIndex(leftOn: 1, in: [.glass], reopenedIn: .launchpad15) == 1)
    }

    @Test("a folder page is converted between stored and display pages when the iOS folders option changed, whatever else did")
    func convertsFolderPageIndexWhenIOSFoldersChanged() {
        #expect(Self.folderPageIndex(leftOn: 1, in: [.glass, .iOSBadges], reopenedIn: [.iOSFolders]) == 2)
        #expect(Self.folderPageIndex(leftOn: 1, in: [.iOSOpeningAnimation], reopenedIn: .ios) == 2)
        #expect(Self.folderPageIndex(leftOn: 2, in: [.iOSFolders], reopenedIn: [.glass, .iOSBadges, .iOSOpeningAnimation]) == 0)
        let leftOnDisplayPage = SpringboardPosition(openFolder: SpringboardPosition.OpenFolder(identifier: Self.twoPageFolderIdentifier, pageIndex: 2, pageStyle: [.iOSFolders]))
        #expect(leftOnDisplayPage.description.contains("display page 3"))
        let leftOnStoredPage = SpringboardPosition(openFolder: SpringboardPosition.OpenFolder(identifier: Self.twoPageFolderIdentifier, pageIndex: 1, pageStyle: [.glass, .iOSBadges, .iOSOpeningAnimation]))
        #expect(!leftOnStoredPage.description.contains("display page"))
    }

    @Test("an empty layout opens on the first page")
    func emptyLayout() {
        let resolution = SpringboardPosition(mainPageIndex: 3).resolved(in: .empty, style: .launchpad15)

        #expect(resolution.mainPageIndex == 0)
        #expect(resolution.folder == nil)
    }
}
