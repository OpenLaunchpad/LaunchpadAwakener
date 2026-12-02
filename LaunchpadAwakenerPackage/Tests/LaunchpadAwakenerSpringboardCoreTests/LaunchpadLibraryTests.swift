import Foundation
import LaunchpadAwakenerSpringboardCore
import Testing
import TestingSupport

@Suite("Keeping the layout in line with what is installed")
struct LaunchpadLibraryTests {
    /// Checks bookmarks the way the Dock does, but asks LaunchServices for nothing: what it knows depends
    /// on the machine running the tests.
    private static func configuration(in directoryURL: URL, legacyDatabaseURL: URL?, itemsPerPage: Int = 35) -> LaunchpadLibrary.Configuration {
        LaunchpadLibrary.Configuration(
            databaseURL: directoryURL.appendingPathComponent("Store/Launchpad.db"),
            legacyDatabaseURL: legacyDatabaseURL,
            searchDirectories: [directoryURL.appendingPathComponent("Applications", isDirectory: true)],
            exclusionList: .standard,
            itemsPerPage: itemsPerPage,
            installedBundleURLs: { _ in [] }
        )
    }

    /// LaunchServices knowing a copy of every application, somewhere outside the search directories.
    private static func installedEverywhere(bundleIdentifier: String) -> [URL] {
        [URL(fileURLWithPath: "/Installed/\(bundleIdentifier).app", isDirectory: true)]
    }

    private static func installApplications(_ fixtures: [ApplicationBundleFixture], in directoryURL: URL) throws {
        for fixture in fixtures {
            try fixture.write(in: directoryURL.appendingPathComponent("Applications", isDirectory: true))
        }
    }

    private static func startedLibrary(configuration: LaunchpadLibrary.Configuration) async -> LaunchpadLayout {
        let library = LaunchpadLibrary(configuration: configuration, layoutHandler: { _ in })
        await library.start(watchesApplicationDirectories: false)
        return await library.layout
    }

    @Test("the first start imports macOS 15's layout and adds applications installed since")
    func firstStartImportsAndAddsNewApplications() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications(
                [
                    ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                    ApplicationBundleFixture(name: "Beta", bundleIdentifier: "com.example.beta"),
                    ApplicationBundleFixture(name: "Gamma", bundleIdentifier: "com.example.gamma"),
                ],
                in: directoryURL
            )
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(
                pages: [[
                    .application(title: "Beta", bundleIdentifier: "com.example.beta"),
                    .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                ]]
            ).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Beta", "Alpha", "Gamma"]])
        }
    }

    @Test("applications no longer installed are dropped, and so is a page they leave empty")
    func uninstalledApplicationsAreDropped() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications([ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha")], in: directoryURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(
                pages: [
                    [
                        .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                        .folder(title: "Gone", pages: [[.application(title: "Omega", bundleIdentifier: "com.example.omega")]]),
                    ],
                    [.application(title: "Zeta", bundleIdentifier: "com.example.zeta")],
                ]
            ).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Alpha"]])
        }
    }

    @Test("an application installed somewhere discovery does not look keeps its place")
    func applicationsInstalledElsewhereStay() async throws {
        try await withTemporaryDirectory { directoryURL in
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[.application(title: "Elsewhere", bundleIdentifier: "com.example.elsewhere")]])
                .write(to: legacyDatabaseURL)
            var configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
            configuration.installedBundleURLs = { bundleIdentifier in
                bundleIdentifier == "com.example.elsewhere" ? [URL(fileURLWithPath: "/Elsewhere/Elsewhere.app", isDirectory: true)] : []
            }

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.applications.map(\.title) == ["Elsewhere"])
        }
    }

    /// Mos, ChatGPT, Xcodes and PixelSnap were each replaced in place by a build with another bundle
    /// identifier. The old entry's bookmark still led to a bundle, so it counted as installed and stayed,
    /// while the new identifier was added beside it: the same application twice.
    @Test("an application replaced in place by one with another identifier is listed once, under the new one")
    func applicationReplacedInPlaceIsListedOnce() async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let bundleURL = try ApplicationBundleFixture(name: "Mos", bundleIdentifier: "com.example.mos.fork").write(in: applicationsURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Mos", bundleIdentifier: "com.example.mos", bookmarkData: try bundleURL.bookmarkData()),
                .application(title: "Mos", bundleIdentifier: "com.example.mos.fork", bookmarkData: try bundleURL.bookmarkData()),
            ]]).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.applications.map(\.bundleIdentifier) == ["com.example.mos.fork"])
        }
    }

    /// Xcode-16.4.0 stayed after it was deleted, because other Xcodes with the same identifier were
    /// still installed — each of them already in the layout under its own entry.
    @Test("a deleted application leaves even when other copies with its identifier are installed, each already listed")
    func deletedCopyLeavesWhenTheOtherCopiesAreListed() async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let releaseURL = try ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let betaURL = try ApplicationBundleFixture(name: "Tool-Beta", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let deletedURL = try ApplicationBundleFixture(name: "Tool-Old", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let deletedBookmarkData = try deletedURL.bookmarkData()
            try FileManager.default.removeItem(at: deletedURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: try releaseURL.bookmarkData()),
                .application(title: "Tool-Beta", bundleIdentifier: "com.example.tool", bookmarkData: try betaURL.bookmarkData()),
                .application(title: "Tool-Old", bundleIdentifier: "com.example.tool", bookmarkData: deletedBookmarkData),
            ]]).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.applications.map(\.title) == ["Tool", "Tool-Beta"])
        }
    }

    /// IDA 9.2 to 9.5 and two of the three Xcodes were installed but never shown: their identifier was
    /// already in the layout.
    @Test("each installed copy of an application gets its own entry")
    func unlistedCopiesAreAdded() async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let releaseURL = try ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            try ApplicationBundleFixture(name: "Tool-Beta", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            try ApplicationBundleFixture(name: "Tool-Nightly", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: try releaseURL.bookmarkData()),
            ]]).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.applications.map(\.title) == ["Tool", "Tool-Beta", "Tool-Nightly"])
            #expect(layout.applications.map { $0.bundleURL?.standardizedFileURL.lastPathComponent } == ["Tool.app", "Tool-Beta.app", "Tool-Nightly.app"])
        }
    }

    /// Updaters and the App Store put a new bundle where the old one was; the bookmark still finds it there.
    @Test("an application updated by a new bundle at the same path keeps its place")
    func updatedApplicationKeepsItsPlace() async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let bundleURL = try ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let bookmarkData = try bundleURL.bookmarkData()
            try FileManager.default.removeItem(at: bundleURL)
            try ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .folder(title: "Tools", pages: [[
                    .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: bookmarkData),
                    .application(title: "Other", bundleIdentifier: "com.example.other"),
                ]]),
            ]]).write(to: legacyDatabaseURL)
            var configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
            configuration.installedBundleURLs = Self.installedEverywhere(bundleIdentifier:)

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.folders.first?.applications.map(\.title) == ["Tool", "Other"])
            #expect(layout.applications.count == 2)
        }
    }

    /// Tool first on a page of three, its bookmark leading to `Applications/Tool.app`, in a started library.
    private static func startedLibraryWithToolFirst(
        in directoryURL: URL,
        missingApplicationGracePeriod: Duration = .seconds(10)
    ) async throws -> LaunchpadLibrary {
        let toolURL = try toolFixture.write(in: directoryURL.appendingPathComponent("Applications", isDirectory: true))
        try installApplications(
            [
                ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                ApplicationBundleFixture(name: "Omega", bundleIdentifier: "com.example.omega"),
            ],
            in: directoryURL
        )
        let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
        try LegacyLaunchpadDatabaseFixture(pages: [[
            .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: try toolURL.bookmarkData()),
            .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
            .application(title: "Omega", bundleIdentifier: "com.example.omega"),
        ]]).write(to: legacyDatabaseURL)
        var configuration = configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
        configuration.missingApplicationGracePeriod = missingApplicationGracePeriod
        let library = LaunchpadLibrary(configuration: configuration, layoutHandler: { _ in })
        await library.start(watchesApplicationDirectories: false)
        return library
    }

    private static let toolFixture = ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool")

    private static func pageTitles(of library: LaunchpadLibrary) async -> [[String]] {
        await library.layout.pages.map { page in page.items.map(\.title) }
    }

    /// What the path of an application holds while Finder replaces it.
    enum ReplacementGap: Sendable, CaseIterable {
        /// The old bundle is gone and the new one not there yet.
        case nothingAtThePath
        /// The new bundle is being copied and has no Info.plist yet.
        case bundleWithoutInformationDictionary

        func leave(at bundleURL: URL) throws {
            try FileManager.default.removeItem(at: bundleURL)
            if self == .bundleWithoutInformationDictionary {
                try FileManager.default.createDirectory(at: bundleURL.appendingPathComponent("Contents", isDirectory: true), withIntermediateDirectories: true)
            }
        }
    }

    /// Finder replacing an application takes seconds, and the directories report changes all along: the
    /// layout was reconciled halfway, the entry dropped there, and the finished bundle added at the end of
    /// the last page as a new application.
    @Test("an application replaced by Finder keeps its place, even when the layout is reconciled halfway", arguments: ReplacementGap.allCases)
    func applicationReplacedByFinderKeepsItsPlace(gap: ReplacementGap) async throws {
        try await withTemporaryDirectory { directoryURL in
            let library = try await Self.startedLibraryWithToolFirst(in: directoryURL)
            let toolURL = directoryURL.appendingPathComponent("Applications/Tool.app", isDirectory: true)
            #expect(await Self.pageTitles(of: library) == [["Tool", "Alpha", "Omega"]])

            try gap.leave(at: toolURL)
            await library.reconcileNow()
            #expect(await Self.pageTitles(of: library) == [["Tool", "Alpha", "Omega"]])
            try? FileManager.default.removeItem(at: toolURL)
            try Self.toolFixture.write(in: toolURL.deletingLastPathComponent())
            await library.reconcileNow()

            let layout = await library.layout
            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Tool", "Alpha", "Omega"]])
            #expect(layout.applications.first?.bundleURL?.standardizedFileURL.path == toolURL.standardizedFileURL.path)
        }
    }

    /// With only folders at the top level, the replaced application came out of its folder and went to
    /// the end of the last page.
    @Test("an application replaced by Finder stays in its folder", arguments: ReplacementGap.allCases)
    func applicationReplacedByFinderStaysInItsFolder(gap: ReplacementGap) async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let toolURL = try Self.toolFixture.write(in: applicationsURL)
            try Self.installApplications(
                [
                    ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                    ApplicationBundleFixture(name: "Omega", bundleIdentifier: "com.example.omega"),
                ],
                in: directoryURL
            )
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .folder(title: "Tools", pages: [[
                    .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                    .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: try toolURL.bookmarkData()),
                ]]),
                .folder(title: "Others", pages: [[.application(title: "Omega", bundleIdentifier: "com.example.omega")]]),
            ]]).write(to: legacyDatabaseURL)
            let library = LaunchpadLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL), layoutHandler: { _ in })
            await library.start(watchesApplicationDirectories: false)

            try gap.leave(at: toolURL)
            await library.reconcileNow()
            try? FileManager.default.removeItem(at: toolURL)
            try Self.toolFixture.write(in: applicationsURL)
            await library.reconcileNow()

            let layout = await library.layout
            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Tools", "Others"]])
            #expect(layout.folders.map { folder in folder.applications.map(\.title) } == [["Alpha", "Tool"], ["Omega"]])
        }
    }

    /// Copying a large application in takes longer than the grace period.
    @Test("a bundle still being copied in keeps its entry past the grace period")
    func bundleBeingCopiedKeepsItsEntryPastTheGracePeriod() async throws {
        try await withTemporaryDirectory { directoryURL in
            let library = try await Self.startedLibraryWithToolFirst(in: directoryURL, missingApplicationGracePeriod: .zero)
            let toolURL = directoryURL.appendingPathComponent("Applications/Tool.app", isDirectory: true)

            try ReplacementGap.bundleWithoutInformationDictionary.leave(at: toolURL)
            await library.reconcileNow()
            #expect(await Self.pageTitles(of: library) == [["Tool", "Alpha", "Omega"]])
            try FileManager.default.removeItem(at: toolURL)
            try Self.toolFixture.write(in: toolURL.deletingLastPathComponent())
            await library.reconcileNow()

            #expect(await Self.pageTitles(of: library) == [["Tool", "Alpha", "Omega"]])
        }
    }

    @Test("an application deleted for good leaves once the grace period is over, without another change in the directories")
    func deletedApplicationLeavesAfterTheGracePeriod() async throws {
        try await withTemporaryDirectory { directoryURL in
            let library = try await Self.startedLibraryWithToolFirst(in: directoryURL, missingApplicationGracePeriod: .seconds(1))

            try FileManager.default.removeItem(at: directoryURL.appendingPathComponent("Applications/Tool.app", isDirectory: true))
            await library.reconcileNow()
            #expect(await Self.pageTitles(of: library) == [["Tool", "Alpha", "Omega"]])

            let deadline = ContinuousClock.now + .seconds(10)
            while await Self.pageTitles(of: library) != [["Alpha", "Omega"]], ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(await Self.pageTitles(of: library) == [["Alpha", "Omega"]])
        }
    }

    /// The bookmark could lead to either bundle when the old one is moved away — to the Trash — rather than
    /// deleted: it leads to the one at the path it recorded.
    @Test("an application whose old bundle was moved away rather than deleted keeps its place under the new bundle")
    func applicationReplacedAfterMovingTheOldBundleAwayKeepsItsPlace() async throws {
        try await withTemporaryDirectory { directoryURL in
            let library = try await Self.startedLibraryWithToolFirst(in: directoryURL)
            let toolURL = directoryURL.appendingPathComponent("Applications/Tool.app", isDirectory: true)

            let trashURL = directoryURL.appendingPathComponent("Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trashURL, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: toolURL, to: trashURL.appendingPathComponent("Tool.app", isDirectory: true))
            try Self.toolFixture.write(in: toolURL.deletingLastPathComponent())
            await library.reconcileNow()

            let layout = await library.layout
            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Tool", "Alpha", "Omega"]])
            #expect(layout.applications.first?.bundleURL?.standardizedFileURL.path == toolURL.standardizedFileURL.path)
        }
    }

    /// Deleting an application in Finder moves it to the Trash, where its bookmark still finds it: the
    /// entry stayed, opening the copy in the Trash, until the Trash was emptied.
    @Test("an application moved to the Trash leaves the layout")
    func applicationMovedToTheTrashLeaves() async throws {
        try await withTemporaryDirectory { directoryURL in
            let library = try await Self.startedLibraryWithToolFirst(in: directoryURL, missingApplicationGracePeriod: .zero)
            var trashedURL: NSURL?
            try FileManager.default.trashItem(at: directoryURL.appendingPathComponent("Applications/Tool.app", isDirectory: true), resultingItemURL: &trashedURL)
            defer {
                if let trashedURL = trashedURL as URL? {
                    try? FileManager.default.removeItem(at: trashedURL)
                }
            }

            await library.reconcileNow()

            let layout = await library.layout
            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Alpha", "Omega"]])
            #expect(layout.applications.first?.bundleURL?.path.contains(".Trash") != true)
        }
    }

    @Test("copies of one application each open their own bundle")
    func copiesOpenTheirOwnBundles() async throws {
        try await withTemporaryDirectory { directoryURL in
            let applicationsURL = directoryURL.appendingPathComponent("Applications", isDirectory: true)
            let releaseURL = try ApplicationBundleFixture(name: "Tool", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let betaURL = try ApplicationBundleFixture(name: "Tool-Beta", bundleIdentifier: "com.example.tool").write(in: applicationsURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Tool-Beta", bundleIdentifier: "com.example.tool", bookmarkData: try betaURL.bookmarkData()),
                .application(title: "Tool", bundleIdentifier: "com.example.tool", bookmarkData: try releaseURL.bookmarkData()),
            ]]).write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL))

            #expect(layout.applications.map { $0.bundleURL?.standardizedFileURL.lastPathComponent } == ["Tool-Beta.app", "Tool.app"])
        }
    }

    /// The test MacBook's layout holds App Cleaner & Uninstaller, which macOS 15's exclusion rules keep
    /// discovery from adding (its name has "Uninstall" in it). It is in the layout all the same, and an
    /// early version of the launcher rule took it out; it must stay.
    @Test("an application already in the layout stays, even where macOS 15's exclusion rules would have kept it out")
    func placedApplicationsMatchingMacOS15ExclusionsStay() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications([
                ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                ApplicationBundleFixture(name: "App Cleaner & Uninstaller", bundleIdentifier: "com.nektony.App-Cleaner-SIII"),
            ], in: directoryURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                .application(title: "App Cleaner & Uninstaller", bundleIdentifier: "com.nektony.App-Cleaner-SIII"),
            ]]).write(to: legacyDatabaseURL)
            var configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
            configuration.installedBundleURLs = Self.installedEverywhere(bundleIdentifier:)
            try #require(configuration.exclusionList.excludes(bundleIdentifier: "com.nektony.App-Cleaner-SIII", name: "App Cleaner & Uninstaller"))

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.applications.map(\.title) == ["Alpha", "App Cleaner & Uninstaller"])
        }
    }

    /// Installing the standalone Launchpad put it into the injected one's layout before it was excluded.
    @Test("a launcher of Apps or of the standalone Launchpad leaves the layout, even though it is still installed")
    func launchersLeave() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications([
                ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                ApplicationBundleFixture(name: "Launchpad", bundleIdentifier: "com.MxIris.LaunchpadAwakener.Launchpad.debug"),
            ], in: directoryURL)
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                .application(title: "Launchpad", bundleIdentifier: "com.MxIris.LaunchpadAwakener.Launchpad.debug"),
            ]]).write(to: legacyDatabaseURL)
            var configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
            configuration.installedBundleURLs = Self.installedEverywhere(bundleIdentifier:)

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.applications.map(\.title) == ["Alpha"])
        }
    }

    @Test("the standalone Launchpad is kept out of every layout, in its debug and release builds", arguments: ["com.MxIris.LaunchpadAwakener.Launchpad", "com.MxIris.LaunchpadAwakener.Launchpad.debug"])
    func standaloneLaunchpadIsExcluded(bundleIdentifier: String) {
        #expect(ApplicationExclusionList.standard.excludes(bundleIdentifier: bundleIdentifier, name: "Launchpad"))
        #expect(!ApplicationExclusionList.standard.excludes(bundleIdentifier: "com.MxIris.LaunchpadAwakener", name: "LaunchpadAwakener"))
    }

    @Test("without a macOS 15 layout, the default first page comes first and the rest follows by name")
    func defaultLayoutWithoutLegacyDatabase() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications(
                [
                    ApplicationBundleFixture(name: "Zed", bundleIdentifier: "com.example.zed"),
                    ApplicationBundleFixture(name: "Terminal", bundleIdentifier: "com.example.terminal"),
                    ApplicationBundleFixture(name: "Mail", bundleIdentifier: "com.example.mail"),
                    ApplicationBundleFixture(name: "Browser", bundleIdentifier: "com.example.browser"),
                    ApplicationBundleFixture(name: "Archive", bundleIdentifier: "com.example.archive"),
                ],
                in: directoryURL
            )
            var configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: nil, itemsPerPage: 4)
            configuration.defaultMainPage = [
                .application(bundleIdentifier: "com.example.not-installed"),
                .application(bundleIdentifier: "com.example.browser"),
                .application(bundleIdentifier: "com.example.mail"),
                .folder(title: "Other", applicationBundleIdentifiers: ["com.example.terminal", "com.example.not-installed-either"]),
            ]

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Browser", "Mail", "Other", "Archive"], ["Zed"]])
            #expect(layout.folders.first?.applications.map(\.title) == ["Terminal"])
        }
    }

    @Test("a later start keeps the stored layout instead of importing again")
    func laterStartsDoNotImportAgain() async throws {
        try await withTemporaryDirectory { directoryURL in
            try Self.installApplications(
                [
                    ApplicationBundleFixture(name: "Alpha", bundleIdentifier: "com.example.alpha"),
                    ApplicationBundleFixture(name: "Beta", bundleIdentifier: "com.example.beta"),
                ],
                in: directoryURL
            )
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[.application(title: "Alpha", bundleIdentifier: "com.example.alpha")]])
                .write(to: legacyDatabaseURL)
            let configuration = Self.configuration(in: directoryURL, legacyDatabaseURL: legacyDatabaseURL)
            _ = await Self.startedLibrary(configuration: configuration)
            try FileManager.default.removeItem(at: legacyDatabaseURL)
            try LegacyLaunchpadDatabaseFixture(pages: [[.application(title: "Beta", bundleIdentifier: "com.example.beta")]])
                .write(to: legacyDatabaseURL)

            let layout = await Self.startedLibrary(configuration: configuration)

            #expect(layout.pages.map { page in page.items.map(\.title) } == [["Alpha", "Beta"]])
        }
    }
}

@Suite("Editing through the library")
struct LaunchpadLibraryEditingTests {
    @Test("an edit is stored and the new layout is published")
    func editIsStoredAndPublished() async throws {
        try await withTemporaryDirectory { directoryURL in
            for (name, bundleIdentifier) in [("Alpha", "com.example.alpha"), ("Beta", "com.example.beta")] {
                try ApplicationBundleFixture(name: name, bundleIdentifier: bundleIdentifier)
                    .write(in: directoryURL.appendingPathComponent("Applications", isDirectory: true))
            }
            let legacyDatabaseURL = directoryURL.appendingPathComponent("legacy.db")
            try LegacyLaunchpadDatabaseFixture(pages: [[
                .application(title: "Alpha", bundleIdentifier: "com.example.alpha"),
                .application(title: "Beta", bundleIdentifier: "com.example.beta"),
            ]]).write(to: legacyDatabaseURL)
            let configuration = LaunchpadLibrary.Configuration(
                databaseURL: directoryURL.appendingPathComponent("Store/Launchpad.db"),
                legacyDatabaseURL: legacyDatabaseURL,
                searchDirectories: [directoryURL.appendingPathComponent("Applications", isDirectory: true)],
                exclusionList: .standard,
                itemsPerPage: 35,
                installedBundleURLs: { _ in [] }
            )
            let library = LaunchpadLibrary(configuration: configuration, layoutHandler: { _ in })
            await library.start(watchesApplicationDirectories: false)
            let applications = await library.layout.applications

            let isStored = await library.apply(.makeFolder(merging: applications[1].identifier, with: applications[0].identifier, title: "Pair"))

            #expect(isStored)
            #expect(await library.layout.folders.map(\.title) == ["Pair"])
            let reopenedStore = try LaunchpadStore(databaseURL: configuration.databaseURL)
            #expect(try reopenedStore.layout().folders.first?.applications.map(\.title) == ["Alpha", "Beta"])
        }
    }
}
