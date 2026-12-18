import Foundation

/// Where a badge came from, in the order the Dock prefers them (`-[Tile statusLabel]`).
package enum BadgeLabelSource: Int, CaseIterable, Sendable {
    /// The application's own `NSDockTile.badgeLabel`, read from LaunchServices' `StatusLabel`.
    case application = 0
    /// The application's Dock tile plug-in; nothing fills it yet.
    case dockTilePlugIn = 1
    /// Notification Center's badge count for the application.
    case notificationCenter = 2
}

/// What a host's badge source reports: some labels changed, or the set of applications whose badges are
/// turned off did.
package struct BadgeLabelUpdate: Sendable, Equatable {
    package enum Change: Sendable, Equatable {
        /// One application's label from one source; nil or an empty string removes it.
        case label(String?, bundleIdentifier: String, source: BadgeLabelSource)
        /// Every application whose badges the user turned off; replaces the previous set.
        case disabledBundleIdentifiers(Set<String>)
        /// Every label a source has now; labels missing from `labels` are removed.
        case replaceAll(source: BadgeLabelSource, labels: [String: String])
    }

    package let changes: [Change]

    package init(changes: [Change]) {
        self.changes = changes
    }

    /// The ``Change/label(_:bundleIdentifier:source:)`` changes that turn `oldLabels` into `newLabels`, for a
    /// source that reads every label again and reports only what changed: labels new or different first, then
    /// labels gone, each in bundle identifier order.
    package static func labelChanges(
        from oldLabels: [String: String],
        to newLabels: [String: String],
        source: BadgeLabelSource
    ) -> [Change] {
        var changes: [Change] = []
        for (bundleIdentifier, label) in newLabels.sorted(by: { $0.key < $1.key }) where oldLabels[bundleIdentifier] != label {
            changes.append(.label(label, bundleIdentifier: bundleIdentifier, source: source))
        }
        for bundleIdentifier in oldLabels.keys.sorted() where newLabels[bundleIdentifier] == nil {
            changes.append(.label(nil, bundleIdentifier: bundleIdentifier, source: source))
        }
        return changes
    }
}

/// The badges the springboard shows, merged as the Dock merges a tile's: each application has at most one
/// label per source, and shows the first non-empty one in ``BadgeLabelSource`` order unless the user turned
/// its badges off. A folder shows the sum of its applications' numeric labels, as 15.5's
/// `-[LPGroup _recalculateStatusLabel]` did.
///
/// Bundle identifiers are matched without regard to case — LaunchServices, Notification Center and the
/// layout library each spell them their own way — and are kept lowercased.
package struct BadgeLabelStore: Sendable, Equatable {
    private var labelsBySource: [BadgeLabelSource: [String: String]] = [:]
    private var disabledBundleIdentifiers: Set<String> = []

    package init() {}

    /// Applies `update` and returns the lowercased bundle identifiers whose shown label changed — its text, or the
    /// source it came from, which decides how it is written (``displayLabel(forBundleIdentifier:)``).
    @discardableResult
    package mutating func apply(_ update: BadgeLabelUpdate) -> Set<String> {
        // Every application whose label any change may touch, so that only their labels are compared.
        var affectedBundleIdentifiers: Set<String> = []
        var disabledAfterEarlierChanges = disabledBundleIdentifiers
        for change in update.changes {
            switch change {
            case .label(_, let bundleIdentifier, _):
                affectedBundleIdentifiers.insert(Self.key(for: bundleIdentifier))
            case .disabledBundleIdentifiers(let bundleIdentifiers):
                let newDisabledBundleIdentifiers = Set(bundleIdentifiers.map(Self.key(for:)))
                affectedBundleIdentifiers.formUnion(newDisabledBundleIdentifiers.symmetricDifference(disabledAfterEarlierChanges))
                disabledAfterEarlierChanges = newDisabledBundleIdentifiers
            case .replaceAll(let source, let labels):
                affectedBundleIdentifiers.formUnion(labelsBySource[source, default: [:]].keys)
                affectedBundleIdentifiers.formUnion(labels.keys.map(Self.key(for:)))
            }
        }
        let labelsBefore = Dictionary(uniqueKeysWithValues: affectedBundleIdentifiers.map { bundleIdentifier in
            (bundleIdentifier, shownLabel(forKey: bundleIdentifier))
        })

        for change in update.changes {
            switch change {
            case .label(let label, let bundleIdentifier, let source):
                labelsBySource[source, default: [:]][Self.key(for: bundleIdentifier)] = Self.nonEmpty(label)
            case .disabledBundleIdentifiers(let bundleIdentifiers):
                disabledBundleIdentifiers = Set(bundleIdentifiers.map(Self.key(for:)))
            case .replaceAll(let source, let labels):
                var newLabels: [String: String] = [:]
                for (bundleIdentifier, label) in labels {
                    newLabels[Self.key(for: bundleIdentifier)] = Self.nonEmpty(label)
                }
                labelsBySource[source] = newLabels
            }
        }

        return Set(labelsBefore.compactMap { bundleIdentifier, labelBefore in
            shownLabel(forKey: bundleIdentifier) != labelBefore ? bundleIdentifier : nil
        })
    }

    /// The label an application shows; nil when it shows none.
    package func label(forBundleIdentifier bundleIdentifier: String) -> String? {
        shownLabel(forKey: Self.key(for: bundleIdentifier))?.label
    }

    /// The label an application shows, written as the Dock writes it on its tile: the application's own label
    /// as it set it, and Notification Center's count with `NSNumberFormatter`'s decimal style — the current
    /// locale's grouping separators — as `-[DockNotificationCenterBadgeConnection _handleDockBadgeSet:]` (27.2
    /// `0x1000AE13C`) formats the count usernoted sends. Nil when it shows none.
    package func displayLabel(forBundleIdentifier bundleIdentifier: String) -> String? {
        guard let shownLabel = shownLabel(forKey: Self.key(for: bundleIdentifier)) else {
            return nil
        }
        guard shownLabel.source == .notificationCenter, let count = Self.count(in: shownLabel.label) else {
            return shownLabel.label
        }
        return NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)
    }

    /// The sum of the numeric labels of `bundleIdentifiers`; nil when it is 0.
    ///
    /// A label counts only when it is made of decimal digits alone; others, such as "!", add nothing. macOS 15's
    /// Launchpad showed the sum as plain digits (`-[LPGroup _recalculateStatusLabel]`, 15.5 `0x10000EE18`,
    /// wrote it with `-[NSNumber description]`).
    package func folderCount(forBundleIdentifiers bundleIdentifiers: [String]) -> Int? {
        var sum = 0
        for bundleIdentifier in bundleIdentifiers {
            guard let label = label(forBundleIdentifier: bundleIdentifier), let count = Self.count(in: label) else {
                continue
            }
            let (newSum, overflowed) = sum.addingReportingOverflow(count)
            sum = overflowed ? Int.max : newSum
        }
        return sum > 0 ? sum : nil
    }

    /// ``folderCount(forBundleIdentifiers:)`` written with the current locale's grouping separators, as iOS
    /// writes a folder's badge; nil when it is 0.
    package func folderLabel(forBundleIdentifiers bundleIdentifiers: [String]) -> String? {
        folderCount(forBundleIdentifiers: bundleIdentifiers).map { sum in
            sum.formatted(.number.grouping(.automatic).locale(.autoupdatingCurrent))
        }
    }

    /// A label an application shows and the source it came from.
    private struct ShownLabel: Equatable {
        let label: String
        let source: BadgeLabelSource
    }

    private func shownLabel(forKey key: String) -> ShownLabel? {
        guard !disabledBundleIdentifiers.contains(key) else {
            return nil
        }
        for source in BadgeLabelSource.allCases {
            if let label = labelsBySource[source]?[key] {
                return ShownLabel(label: label, source: source)
            }
        }
        return nil
    }

    private static func key(for bundleIdentifier: String) -> String {
        bundleIdentifier.lowercased()
    }

    private static func nonEmpty(_ label: String?) -> String? {
        guard let label, !label.isEmpty else {
            return nil
        }
        return label
    }

    /// The count a label stands for, when it is made of decimal digits alone.
    private static func count(in label: String) -> Int? {
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        guard !trimmedLabel.isEmpty, trimmedLabel.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else {
            return nil
        }
        return Int(trimmedLabel)
    }
}
