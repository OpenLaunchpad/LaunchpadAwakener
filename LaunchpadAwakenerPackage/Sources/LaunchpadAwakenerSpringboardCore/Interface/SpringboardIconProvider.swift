import CoreGraphics
import Foundation
import ImageIO
import LaunchpadAwakenerPrivateInterfaces
import OSToolbox

/// Wraps a value that is only ever touched by one thread at a time but cannot say so to the compiler.
package struct UncheckedSendableBox<Value>: @unchecked Sendable {
    package let value: Value

    package init(value: Value) {
        self.value = value
    }
}

/// How icons are drawn: IconServices, replaced in tests. Both run on the render queue.
struct SpringboardIconRendering: Sendable {
    /// The icon of the bundle at a URL, for a descriptor.
    var makeIconImage: @Sendable (URL, NSObject) -> CGImage?
    /// The Calendar's icon for the day a date falls on in a calendar, for a descriptor.
    var makeCalendarImage: @Sendable (Date, Calendar, NSObject) -> CGImage?
    /// The Clock's icon at an hour and minute, with the second hand when a second is given, for a descriptor.
    var makeClockImage: @Sendable (_ hour: Int, _ minute: Int, _ second: Int?, NSObject) -> CGImage?

    static let system = SpringboardIconRendering(
        makeIconImage: { bundleURL, descriptor in
            IconServicesBridge.makeIconImage(forFileAt: bundleURL, descriptor: descriptor)
        },
        makeCalendarImage: { date, calendar, descriptor in
            LiveIconRenderer.makeCalendarImage(for: date, calendar: calendar, descriptor: descriptor)
        },
        makeClockImage: { hour, minute, second, descriptor in
            LiveIconRenderer.makeClockImage(hour: hour, minute: minute, second: second, descriptor: descriptor)
        }
    )
}

/// Application icons in the Dock's current icon style, rendered off the main thread and kept.
///
/// macOS 15 cached rendered icons in its database; macOS 27 icons follow the user's icon style, so
/// they are rendered here instead and cached per style. Until an icon is ready, the icon macOS 15
/// cached stands in for it.
///
/// Live icons (``LiveIconRenderer``) are cached by what they show as well: asked again once the day has
/// changed, the Calendar's is rendered anew, and the one for the day before stands in until it is ready; the
/// Clock's likewise each minute, or each second while its second hand shows.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "SpringboardIconProvider")
@MainActor
final class SpringboardIconProvider {
    static let shared = SpringboardIconProvider()

    private struct CacheKey: Hashable {
        let bundlePath: String
        let pixelSide: Int
        let style: UInt8
        /// The tinted styles' tint, which those styles draw icons in; nil in the others.
        let tint: String?
        /// What a live icon shows, such as the Calendar's day or the Clock's minute, and the icon appearance it was
        /// drawn in; nil for every other icon.
        let liveContent: String?

        /// Whether `other` is the same icon at the same size and style, perhaps showing something else.
        func isSameIcon(as other: CacheKey) -> Bool {
            bundlePath == other.bundlePath && pixelSide == other.pixelSide && style == other.style && tint == other.tint
        }
    }

    /// What a live icon is rendered for.
    private enum LiveRequest: Sendable {
        case calendar(date: Date, calendar: Calendar)
        case clock(hour: Int, minute: Int, second: Int?)
    }

    private let renderQueue = DispatchQueue(label: "com.MxIris.LaunchpadAwakener.IconRendering", qos: .userInitiated)
    private let rendering: SpringboardIconRendering
    /// The time live icons show; replaced in tests.
    private let now: () -> Date
    /// The calendar the Calendar's icon is told in; replaced in tests.
    private let currentCalendar: () -> Calendar
    /// The host's icon style; replaced in tests.
    private let currentIconStyle: () -> SpringboardIconStyle?
    private var images: [CacheKey: CGImage] = [:]
    private var pendingKeys: Set<CacheKey> = []
    private var prefetchStartDate: Date?
    private var renderFailureCount = 0
    private var currentStyle: UInt8 = 0
    /// The current tint, as a cache key takes it.
    private var currentTint: String?
    /// Whether the host's icon style has been read yet; the first reading is logged whatever it is.
    private var hasReadIconStyle = false
    /// The Dock's descriptor for the current style, copied for every icon.
    private var iconDescriptorTemplate: NSObject?
    /// How many times the icon appearance has changed; live icons are cached by it, so a change redraws them even
    /// when the style number stays the same, as it does for a new tint.
    private var iconAppearanceGeneration = 0

    /// Whether the Clock's icon shows the second hand, and so changes each second rather than each minute. Set by
    /// the showing, which knows its style and reads the preference (``SpringboardPreferences/showsClockSecondHand(style:in:)``).
    var clockShowsSecondHand = false

    /// Called when an icon that was missing becomes available, with the bundle it belongs to.
    var iconDidBecomeAvailable: ((URL) -> Void)?

    /// What colours a replica of the Dock's badge in the current style.
    private(set) var badgeAppearance = SpringboardBadgeAppearance.standard

    init(
        rendering: SpringboardIconRendering = .system,
        now: @escaping () -> Date = { Date() },
        currentCalendar: @escaping () -> Calendar = { LiveIconRenderer.calendarInSystemLanguage() },
        currentIconStyle: @escaping () -> SpringboardIconStyle? = { SpringboardHostSystem.host.iconStyle }
    ) {
        self.rendering = rendering
        self.now = now
        self.currentCalendar = currentCalendar
        self.currentIconStyle = currentIconStyle
    }

    /// Reads the host's icon style; call before a batch of requests, such as on every show.
    func refreshIconStyle() {
        let iconStyle = currentIconStyle()
        if let iconStyle, iconStyle.style != currentStyle || !hasReadIconStyle {
            // The descriptor's variant and background say whether icons are drawn whole: a background asks for
            // an image to blend over a Dock tile's glass, which the springboard does not draw.
            let descriptor = iconStyle.iconDescriptor as? ISImageDescriptor
            #log(.info, "Icon style is now \(iconStyle.style, privacy: .public): variant \(descriptor?.appearanceVariant ?? -1, privacy: .public), background \(descriptor.map { Int($0.background) } ?? -1, privacy: .public)\(iconStyle.tintColor == nil ? "" : ", tinted", privacy: .public)")
        }
        hasReadIconStyle = true
        currentStyle = iconStyle?.style ?? 0
        currentTint = iconStyle?.tintColor.map { tintColor in
            "\(tintColor.colorSpace?.name.map { $0 as String } ?? "") \(tintColor.components ?? [])"
        }
        iconDescriptorTemplate = iconStyle?.iconDescriptor
        badgeAppearance = .current(iconStyle: iconStyle)
    }

    /// The icon appearance has changed while icons show: reads the new style and redraws the live icons the next
    /// time they are asked for. Other icons are redrawn only when their style number or tint changes.
    func iconAppearanceDidChange() {
        iconAppearanceGeneration += 1
        refreshIconStyle()
    }

    /// The icon, if it is ready; otherwise starts rendering it and returns nil. A live icon showing something
    /// else meanwhile, such as the Calendar's for the day before, is returned until the new one is ready.
    func icon(forApplicationAt bundleURL: URL, bundleIdentifier: String, pointSide: CGFloat, scale: CGFloat) -> CGImage? {
        let liveRequest = liveRequest(forBundleIdentifier: bundleIdentifier)
        let cacheKey = CacheKey(
            bundlePath: bundleURL.path,
            pixelSide: Int((pointSide * scale).rounded()),
            style: currentStyle,
            tint: currentTint,
            liveContent: liveRequest.map(content(of:))
        )
        if let image = images[cacheKey] {
            return image
        }
        render(cacheKey, bundleURL: bundleURL, liveRequest: liveRequest, pointSide: pointSide, scale: scale)
        guard liveRequest != nil else { return nil }
        return images.first { $0.key.isSameIcon(as: cacheKey) }?.value
    }

    /// Renders icons ahead of the first showing.
    func prefetchIcons(for applications: [LaunchpadApplication], pointSide: CGFloat, scale: CGFloat) {
        let pendingCountBefore = pendingKeys.count
        for application in applications {
            guard let bundleURL = application.bundleURL else { continue }
            _ = icon(forApplicationAt: bundleURL, bundleIdentifier: application.bundleIdentifier, pointSide: pointSide, scale: scale)
        }
        if pendingKeys.count > pendingCountBefore, prefetchStartDate == nil {
            prefetchStartDate = Date()
            renderFailureCount = 0
        }
    }

    /// A descriptor for icons `pointSide` points across at `scale`, in the current icon style.
    func makeIconDescriptor(pointSide: CGFloat, scale: CGFloat) -> NSObject? {
        IconServicesBridge.makeDescriptor(copying: iconDescriptorTemplate, pointSize: pointSide, scale: scale)
    }

    private func liveRequest(forBundleIdentifier bundleIdentifier: String) -> LiveRequest? {
        switch LiveIconRenderer.kind(forBundleIdentifier: bundleIdentifier) {
        case .calendar:
            return .calendar(date: now(), calendar: currentCalendar())
        case .clock:
            let time = currentCalendar().dateComponents([.hour, .minute, .second], from: now())
            return .clock(hour: time.hour ?? 0, minute: time.minute ?? 0, second: clockShowsSecondHand ? time.second ?? 0 : nil)
        case nil:
            return nil
        }
    }

    private func content(of liveRequest: LiveRequest) -> String {
        let shownContent = switch liveRequest {
        case .calendar(let date, let calendar):
            LiveIconRenderer.calendarContent(for: date, calendar: calendar)
        case .clock(let hour, let minute, let second):
            LiveIconRenderer.clockContent(hour: hour, minute: minute, second: second, locale: LiveIconRenderer.systemLocale())
        }
        return "\(shownContent) appearance \(iconAppearanceGeneration)"
    }

    private func render(_ cacheKey: CacheKey, bundleURL: URL, liveRequest: LiveRequest?, pointSide: CGFloat, scale: CGFloat) {
        guard pendingKeys.insert(cacheKey).inserted else { return }
        guard let descriptor = makeIconDescriptor(pointSide: pointSide, scale: scale) else {
            pendingKeys.remove(cacheKey)
            return
        }
        let descriptorBox = UncheckedSendableBox(value: descriptor)
        let rendering = rendering
        renderQueue.async {
            var image: CGImage?
            var liveIconFailed = false
            switch liveRequest {
            case .calendar(let date, let calendar):
                image = rendering.makeCalendarImage(date, calendar, descriptorBox.value)
                liveIconFailed = image == nil
            case .clock(let hour, let minute, let second):
                image = rendering.makeClockImage(hour, minute, second, descriptorBox.value)
                liveIconFailed = image == nil
            case nil:
                break
            }
            if image == nil {
                image = rendering.makeIconImage(bundleURL, descriptorBox.value)
            }
            let imageBox = UncheckedSendableBox(value: image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finishRendering(cacheKey, bundleURL: bundleURL, image: imageBox.value, liveIconFailed: liveIconFailed)
                }
            }
        }
    }

    private func finishRendering(_ cacheKey: CacheKey, bundleURL: URL, image: CGImage?, liveIconFailed: Bool) {
        pendingKeys.remove(cacheKey)
        if liveIconFailed {
            // The static icon stands in until what the icon shows changes: the next day, the next minute.
            #log(.error, "No live icon for \(bundleURL.path, privacy: .public) showing \(cacheKey.liveContent ?? "", privacy: .public); the static icon stands in")
        }
        if let image {
            if cacheKey.liveContent != nil {
                // What the icon showed before is of no more use.
                images = images.filter { !$0.key.isSameIcon(as: cacheKey) }
            }
            images[cacheKey] = image
            iconDidBecomeAvailable?(bundleURL)
        } else {
            renderFailureCount += 1
            logFailure(for: bundleURL)
        }
        logPrefetchCompletionIfDone()
    }

    private func logPrefetchCompletionIfDone() {
        guard pendingKeys.isEmpty, let prefetchStartDate else { return }
        self.prefetchStartDate = nil
        #log(.info, "Icons ready: \(self.images.count, privacy: .public) cached, \(self.renderFailureCount, privacy: .public) failed, \(String(format: "%.2f", Date().timeIntervalSince(prefetchStartDate)), privacy: .public) s")
    }

    private func logFailure(for bundleURL: URL) {
        #log(.error, "No icon for \(bundleURL.path, privacy: .public)")
    }

    /// The 256-point PNG macOS 15 cached, decoded.
    static func legacyIcon(from pngData: Data?) -> CGImage? {
        guard let pngData, let imageSource = CGImageSourceCreateWithData(pngData as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    }
}
