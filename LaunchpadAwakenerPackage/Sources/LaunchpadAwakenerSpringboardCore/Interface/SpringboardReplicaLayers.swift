import CoreGraphics
import CoreText
import Foundation
import QuartzCore

// The Dock's `EC*` layer classes, written again in plain Core Animation for a process that is not the
// Dock. Every rule below — rounding, ordering, which properties are set and which are left alone — is
// taken from the 27.2 Dock as `/Volumes/RE/Dock/27.2/Notes/ECLayerReuse.md` sections 1 and 5 record it,
// so that the springboard draws the same pixels with either set. None of these layers opens a
// transaction: whether a change animates is the caller's transaction's business, as with the Dock's.

// MARK: - Layer factory

/// The springboard's layers without the Dock: the replicas below.
package struct ReplicaSpringboardLayerFactory: SpringboardLayerFactory {
    package init() {}

    package func makePageGridLayer(source: SpringboardGridSource, rowCount: Int, columnCount: Int, scaleFactor: Float) -> CALayer? {
        SpringboardReplicaPageGridLayer(source: source, rowCount: rowCount, columnCount: columnCount, scaleFactor: scaleFactor)
    }

    package func layoutPageGridLayer(_ gridLayer: CALayer) {
        (gridLayer as? SpringboardReplicaPageGridLayer)?.layout()
    }

    package func makeThumbnailGridLayer(source: SpringboardThumbnailSource, rowCount: Int, columnCount: Int, spacing: UInt, scaleFactor: Float) -> CALayer? {
        SpringboardReplicaThumbnailGridLayer(source: source, rowCount: rowCount, columnCount: columnCount, spacing: spacing, scaleFactor: scaleFactor)
    }

    package func layoutThumbnailGridLayer(_ gridLayer: CALayer) {
        (gridLayer as? SpringboardReplicaThumbnailGridLayer)?.layout()
    }

    package func invalidateThumbnailGridLayer(_ gridLayer: CALayer, source: SpringboardThumbnailSource) {
        (gridLayer as? SpringboardReplicaThumbnailGridLayer)?.invalidateContent()
    }

    package func scrollThumbnailGridLayer(_ gridLayer: CALayer, toAvailableSpace: Bool) {
        guard let thumbnailGridLayer = gridLayer as? SpringboardReplicaThumbnailGridLayer else { return }
        if toAvailableSpace {
            thumbnailGridLayer.scrollToAvailableSpace()
        } else {
            thumbnailGridLayer.scrollToTop()
        }
    }

    package func makeTextLayer(withShadow: Bool) -> CATextLayer {
        withShadow ? SpringboardReplicaShadowTextLayer() : SpringboardReplicaTextLayer()
    }

    package func setTextShadow(of textLayer: CATextLayer, color: CGColor, offset: CGSize, blur: CGFloat) {
        guard let shadowTextLayer = textLayer as? SpringboardReplicaShadowTextLayer else { return }
        shadowTextLayer.textShadowColor = color
        shadowTextLayer.textShadowOffset = offset
        shadowTextLayer.textShadowBlur = blur
    }

    package func applySelectionMaterial(to layer: CALayer) {
        let material = SpringboardReplicaMaterial.layerMaterial(control: 3, appearance: 1)
        layer.backgroundColor = material.color
        layer.compositingFilter = material.compositingFilterName
    }

    package func makeStatusLabelLayer(scaleFactor: Float, appearance: SpringboardBadgeAppearance) -> CALayer? {
        ReplicaStatusLabelLayer(scaleFactor: scaleFactor, appearance: appearance)
    }

    package func setStatusLabel(_ label: String, of statusLabelLayer: CALayer, in iconFrame: CGRect) {
        guard let replicaStatusLabelLayer = statusLabelLayer as? ReplicaStatusLabelLayer else { return }
        replicaStatusLabelLayer.setLabel(label)
        replicaStatusLabelLayer.layout(forIconFrame: iconFrame)
    }

    package func setAppearance(_ appearance: SpringboardBadgeAppearance, ofStatusLabelLayer statusLabelLayer: CALayer) {
        (statusLabelLayer as? ReplicaStatusLabelLayer)?.appearance = appearance
    }
}

// MARK: - Materials

/// The Dock's `-[CALayer setMaterialControl:appearance:]` (27.2 `0x1000A5328`): a grey and a plus-darker
/// or plus-lighter compositing filter, decided by the two arguments alone.
package enum SpringboardReplicaMaterial {
    /// The grey of each control, in 255ths, for the dark appearance (plus-darker) and the light one
    /// (plus-lighter): 27.2's tables at `0x100258880` and `0x1002588A0`.
    private static let plusDarkerGreys: [CGFloat] = [76, 128, 198, 232]
    private static let plusLighterGreys: [CGFloat] = [229, 124, 65, 35]

    package static func layerMaterial(control: Int, appearance: Int) -> (color: CGColor, compositingFilterName: String) {
        let isPlusDarker = appearance == 1
        let greys = isPlusDarker ? plusDarkerGreys : plusLighterGreys
        let grey = greys.indices.contains(control) ? greys[control] / 255 : 0
        // sRGB, not generic grey: the Dock builds the colour with `CGColorSpaceCreateWithName(kCGColorSpaceSRGB)`.
        let color = CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)
        return (color, isPlusDarker ? "plusD" : "plusL")
    }
}

// MARK: - ECGridLayer

/// `ECGridLayer` made with rows and columns: cells sized from the bounds, items filled all at once and
/// placed row by row from the top left, with no spacing (ECLayerReuse.md 1.1 and 5.4).
///
/// The item count is asked for once, on creation; a page whose items change gets a new grid, as with the
/// Dock's. The source is held weakly and must be kept by the caller.
final class SpringboardReplicaPageGridLayer: CALayer {
    private weak var source: SpringboardGridSource?
    private let rowCount: Int
    private let columnCount: Int
    private let scaleFactor: Float
    /// What the source answered on creation, the only time it is asked.
    private var numberOfItems = 0
    /// Masks to the grid's bounds; its only sublayer is ``itemsLayer``.
    let clipLayer = CALayer()
    let itemsLayer = CALayer()
    /// The item layers in data order.
    private(set) var itemLayers: [CALayer] = []
    /// The items whose content was last set; content is set again only when this is not all of them.
    private var filledItemRange = NSRange(location: 0, length: 0)

    init(source: SpringboardGridSource, rowCount: Int, columnCount: Int, scaleFactor: Float) {
        self.source = source
        self.rowCount = max(rowCount, 1)
        self.columnCount = max(columnCount, 1)
        self.scaleFactor = scaleFactor
        super.init()
        clipLayer.masksToBounds = true
        addSublayer(clipLayer)
        clipLayer.addSublayer(itemsLayer)
        numberOfItems = Int(source.numberOfItems(forLayer: self))
    }

    override init(layer: Any) {
        let modelLayer = layer as? SpringboardReplicaPageGridLayer
        self.source = modelLayer?.source
        self.rowCount = modelLayer?.rowCount ?? 1
        self.columnCount = modelLayer?.columnCount ?? 1
        self.scaleFactor = modelLayer?.scaleFactor ?? 1
        super.init(layer: layer)
        numberOfItems = modelLayer?.numberOfItems ?? 0
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// `-[ECGridLayer layout]`: not `layoutSublayers`, so Core Animation never calls it by itself.
    func layout() {
        clipLayer.frame = bounds
        itemsLayer.frame = bounds
        layoutItemLayers()
    }

    private func layoutItemLayers() {
        guard let source else { return }
        let itemCount = numberOfItems
        let itemsBounds = itemsLayer.bounds
        // `(int)(height / rows)`: truncated toward zero.
        let rowHeight = CGFloat(Int(itemsBounds.height / CGFloat(rowCount)))
        let columnWidth = CGFloat(Int(itemsBounds.width / CGFloat(columnCount)))
        while itemLayers.count > itemCount {
            itemLayers.removeLast().removeFromSuperlayer()
        }
        while itemLayers.count < itemCount {
            let newLayer = source.makeLayer(forLayer: self)
            newLayer.bounds = CGRect(x: 0, y: 0, width: columnWidth, height: rowHeight)
            // Every new layer goes to the bottom, so the first item is on top.
            itemsLayer.insertSublayer(newLayer, at: 0)
            itemLayers.append(newLayer)
        }
        let allItems = NSRange(location: 0, length: itemCount)
        if filledItemRange != allItems {
            filledItemRange = allItems
            source.setContent(inLayers: itemLayers as NSArray, withDataRange: allItems, forLayer: self, usingScaleFactor: scaleFactor)
        }
        var center = CGPoint(x: columnWidth / 2, y: CGFloat(Int(itemsBounds.height)) - rowHeight / 2)
        let itemBounds = CGRect(x: 0, y: 0, width: columnWidth, height: rowHeight)
        for (itemIndex, itemLayer) in itemLayers.enumerated() {
            itemLayer.position = center
            itemLayer.bounds = itemBounds
            if (itemIndex + 1) % columnCount == 0 {
                center = CGPoint(x: columnWidth / 2, y: center.y - rowHeight)
            } else {
                center.x += columnWidth
            }
        }
    }
}

// MARK: - ECImageGridLayer

/// `ECImageGridLayer`, the grid of a folder icon's thumbnails: items in a scroll layer, each a cell less
/// the spacing, as many as the source has — more than rows × columns scroll out of sight below
/// (ECLayerReuse.md 5.1). Unlike the page grid it asks the source for the count again after
/// ``invalidateContent()``.
final class SpringboardReplicaThumbnailGridLayer: CALayer {
    private weak var source: SpringboardThumbnailSource?
    private let rowCount: Int
    private let columnCount: Int
    private let spacing: UInt
    private let scaleFactor: Float
    /// Clips by default and scrolls both ways, as `CAScrollLayer`'s defaults are; nothing else is set.
    let itemsLayer = CAScrollLayer()
    private(set) var itemLayers: [CALayer] = []
    /// nil until the source is asked, and again after an invalidation.
    private var numberOfItems: Int?
    private var filledItemRange = NSRange(location: 0, length: 0)
    private var rowHeight: CGFloat = 0
    private var columnWidth: CGFloat = 0

    init(source: SpringboardThumbnailSource, rowCount: Int, columnCount: Int, spacing: UInt, scaleFactor: Float) {
        self.source = source
        self.rowCount = max(rowCount, 1)
        self.columnCount = max(columnCount, 1)
        self.spacing = spacing
        self.scaleFactor = scaleFactor
        super.init()
        addSublayer(itemsLayer)
    }

    override init(layer: Any) {
        let modelLayer = layer as? SpringboardReplicaThumbnailGridLayer
        self.source = modelLayer?.source
        self.rowCount = modelLayer?.rowCount ?? 1
        self.columnCount = modelLayer?.columnCount ?? 1
        self.spacing = modelLayer?.spacing ?? 0
        self.scaleFactor = modelLayer?.scaleFactor ?? 1
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Moves the scroll layer half the spacing left and up — the half truncated to a whole point — then
    /// lays the items out. The scroll position is kept.
    func layout() {
        let halfSpacing = CGFloat(Int32(CGFloat(spacing) * 0.5))
        itemsLayer.frame = CGRect(x: bounds.minX - halfSpacing, y: bounds.minY + halfSpacing, width: bounds.width, height: bounds.height)
        layoutItemLayers()
    }

    /// `-layerSourceInvalidated:`: the count and every item are asked for again. The scroll position is kept.
    func invalidateContent() {
        numberOfItems = nil
        filledItemRange = NSRange(location: 0, length: 0)
        layout()
    }

    func scrollToTop() {
        itemsLayer.scroll(to: CGPoint.zero)
    }

    /// Scrolls the items up to show the slot after the last one — a whole row more when the last row is
    /// full. A grid with fewer items than cells stays where it is.
    func scrollToAvailableSpace() {
        guard let itemCount = numberOfItems else { return }
        let capacity = columnCount * rowCount
        guard itemCount >= capacity else { return }
        var extraRowCount = Int((Float(itemCount - capacity) / Float(columnCount)).rounded(.up))
        if itemCount % columnCount == 0 {
            extraRowCount += 1
        }
        itemsLayer.scroll(to: CGPoint(x: 0, y: -rowHeight * CGFloat(extraRowCount)))
    }

    private func layoutItemLayers() {
        guard let source else { return }
        let itemCount: Int
        if let numberOfItems {
            itemCount = numberOfItems
        } else {
            itemCount = Int(source.numberOfItems(forLayer: self))
            numberOfItems = itemCount
        }
        let itemsBounds = itemsLayer.bounds
        rowHeight = CGFloat(Int32(itemsBounds.height / CGFloat(rowCount)))
        columnWidth = CGFloat(Int32(itemsBounds.width / CGFloat(columnCount)))
        let spacingSide = CGFloat(spacing)
        let itemBounds = CGRect(x: 0, y: 0, width: max(columnWidth - spacingSide, 0), height: max(rowHeight - spacingSide, 0))
        while itemLayers.count > itemCount {
            itemLayers.removeLast().removeFromSuperlayer()
        }
        while itemLayers.count < itemCount {
            let newLayer = source.makeLayer(forLayer: self)
            itemLayers.append(newLayer)
            newLayer.bounds = itemBounds
            itemsLayer.insertSublayer(newLayer, at: 0)
        }
        let allItems = NSRange(location: 0, length: itemCount)
        if filledItemRange != allItems {
            filledItemRange = allItems
            if itemCount > 0 {
                source.setContent(inLayers: itemLayers as NSArray, withDataRange: allItems, forLayer: self, usingScaleFactor: scaleFactor)
            }
        }
        // The half spacing here is exact, unlike the one in `layout()`.
        let rowStartX = spacingSide / 2 + columnWidth / 2
        var center = CGPoint(x: rowStartX, y: CGFloat(Int64(itemsBounds.height)) - rowHeight / 2 - spacingSide / 2)
        for (itemIndex, itemLayer) in itemLayers.enumerated() {
            itemLayer.position = center
            itemLayer.bounds = itemBounds
            if (itemIndex + 1) % columnCount == 0 {
                center = CGPoint(x: rowStartX, y: center.y - rowHeight)
            } else {
                center.x += columnWidth
            }
        }
    }
}

// MARK: - ECTextLayer and ECShadowTextLayer

/// `ECTextLayer`: a text layer, left-aligned, that lets fonts be quantized to subpixels when it draws —
/// and sets nothing else (ECLayerReuse.md 5.3).
class SpringboardReplicaTextLayer: CATextLayer {
    override init() {
        super.init()
        alignmentMode = .left
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(in context: CGContext) {
        context.setAllowsFontSubpixelQuantization(true)
        super.draw(in: context)
    }
}

/// `ECShadowTextLayer`: the shadow is drawn with the text, its offset and blur — stored in points —
/// scaled by the contents scale, times 0.6 on a Retina display (ECLayerReuse.md 5.3).
final class SpringboardReplicaShadowTextLayer: SpringboardReplicaTextLayer {
    /// Opaque black in generic grey, as `CGColorCreateGenericGray(0, 1)` makes it, unless set.
    var textShadowColor: CGColor? = CGColor(gray: 0, alpha: 1)
    /// Stored without redrawing, as the Dock's setters store it.
    var textShadowOffset = CGSize(width: 0, height: 1)
    var textShadowBlur: CGFloat = 0
    var textShadowHidden = false {
        didSet {
            guard textShadowHidden != oldValue else { return }
            setNeedsDisplay()
        }
    }

    override init() {
        super.init()
    }

    override init(layer: Any) {
        super.init(layer: layer)
        guard let modelLayer = layer as? SpringboardReplicaShadowTextLayer else { return }
        textShadowColor = modelLayer.textShadowColor
        textShadowOffset = modelLayer.textShadowOffset
        textShadowBlur = modelLayer.textShadowBlur
        textShadowHidden = modelLayer.textShadowHidden
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// How many device pixels the shadow moves and blurs per point: the contents scale, times 0.6 above 1.
    static func shadowScale(forContentsScale contentsScale: CGFloat) -> CGFloat {
        contentsScale > 1 ? contentsScale * 0.6 : contentsScale
    }

    override func draw(in context: CGContext) {
        if !textShadowHidden, let textShadowColor {
            let shadowScale = Self.shadowScale(forContentsScale: contentsScale)
            context.setShadow(
                offset: CGSize(width: textShadowOffset.width * shadowScale, height: textShadowOffset.height * shadowScale),
                blur: textShadowBlur * shadowScale,
                color: textShadowColor
            )
        }
        super.draw(in: context)
    }
}

// MARK: - ECStatusLabelLayer

/// What decides the colours the Dock draws a badge in: the icon style and its tint, and — in the default
/// styles alone — two accessibility settings and whether the Dock is dark. The pill's colour is
/// `-[ECStatusLabelLayer updateBadgeColor]`'s (27.2 `0x1000A1AE0`), the text's `_renderBadgeImage`'s
/// (`0x1000103D4`).
package struct SpringboardBadgeAppearance: Equatable {
    /// `IconStyle`, as ``SpringboardIconStyle/style``: 0 and 1 default, 2 and 3 clear, 4 and 5 tinted.
    package var iconStyle: UInt8
    /// The tinted styles' tint.
    package var tintColor: CGColor?
    /// Accessibility's Increase Contrast.
    package var increasesContrast: Bool
    /// Accessibility's Reduce Transparency.
    package var reducesTransparency: Bool
    /// Whether the Dock is dark, as with the dark appearance.
    package var isDark: Bool

    package init(iconStyle: UInt8 = 0, tintColor: CGColor? = nil, increasesContrast: Bool = false, reducesTransparency: Bool = false, isDark: Bool = false) {
        self.iconStyle = iconStyle
        self.tintColor = tintColor
        self.increasesContrast = increasesContrast
        self.reducesTransparency = reducesTransparency
        self.isDark = isDark
    }

    /// The default style, light, with neither accessibility setting.
    package static var standard: SpringboardBadgeAppearance {
        SpringboardBadgeAppearance()
    }

    /// The appearance now: `iconStyle`'s style and tint, the accessibility settings from `com.apple.universalaccess`,
    /// and the system's appearance.
    static func current(iconStyle: SpringboardIconStyle?) -> SpringboardBadgeAppearance {
        let accessibilityPreferences = UserDefaults(suiteName: "com.apple.universalaccess")
        return SpringboardBadgeAppearance(
            iconStyle: iconStyle?.style ?? 0,
            tintColor: iconStyle?.tintColor,
            increasesContrast: accessibilityPreferences?.bool(forKey: "increaseContrast") ?? false,
            reducesTransparency: accessibilityPreferences?.bool(forKey: "reduceTransparency") ?? false,
            isDark: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        )
    }

    /// The pill: the Dock's red, opaque — and darker when dark — with increased contrast or reduced
    /// transparency; white in the clear styles; the tint brightened by −0.5 under white at 0.9 in the tinted
    /// light style, and by 0.1 in the tinted dark one. A tinted style without a tint, which the Dock would leave
    /// without a pill, takes the red.
    package var backgroundColor: CGColor {
        switch iconStyle {
        case 2, 3:
            return CGColor(gray: 1, alpha: 1)
        case 4:
            let tintedColor = tintColor.flatMap(SpringboardColorMatrix.sourceOver(red: 1, green: 1, blue: 1, alpha: 0.9)
                .concatenating(.brightness(-0.5))
                .apply(to:))
            if let tintedColor { return tintedColor }
        case 5:
            if let tintedColor = tintColor.flatMap(SpringboardColorMatrix.brightness(0.1).apply(to:)) { return tintedColor }
        default:
            break
        }
        guard increasesContrast || reducesTransparency else {
            return CGColor(srgbRed: 1, green: 0.2314, blue: 0.1882, alpha: 0.92)
        }
        return isDark ? CGColor(srgbRed: 0.843, green: 0, blue: 0.082, alpha: 1) : CGColor(srgbRed: 1, green: 0.259, blue: 0.212, alpha: 1)
    }

    /// The text: white; grey 0.35 in the clear styles; the tint brightened by −0.5 in the tinted light style, and
    /// darkened by plus-darker 0.55 in the tinted dark one. A tinted style without a tint takes white.
    package var textColor: CGColor {
        switch iconStyle {
        case 2, 3:
            return CGColor(gray: 0.35, alpha: 1)
        case 4:
            if let tintedColor = tintColor.flatMap(SpringboardColorMatrix.brightness(-0.5).apply(to:)) { return tintedColor }
        case 5:
            if let tintedColor = tintColor.flatMap(SpringboardColorMatrix.plusDarker(red: 0, green: 0, blue: 0, alpha: 0.55).apply(to:)) { return tintedColor }
        default:
            break
        }
        return CGColor(gray: 1, alpha: 1)
    }
}

/// Core Animation's `CAColorMatrix`, as the Dock turns a tint into a badge's colours: four rows — red, green,
/// blue, alpha — of four factors and an offset each. The constructors are QuartzCore's (27.2.1
/// `CAColorMatrixMakeBrightness`, `CAColorMatrixMakePlusD`, `CAColorMatrixMakeColorSourceOver`, and
/// `CA::concat` for `CAColorMatrixConcat`), in `Float` as there.
struct SpringboardColorMatrix: Equatable {
    /// Row by row, five entries each.
    var entries: [Float]

    /// Adds `amount` to red, green and blue.
    static func brightness(_ amount: Float) -> SpringboardColorMatrix {
        SpringboardColorMatrix(entries: [
            1, 0, 0, 0, amount,
            0, 1, 0, 0, amount,
            0, 0, 1, 0, amount,
            0, 0, 0, 1, 0,
        ])
    }

    /// Multiplies red, green and blue by `factor`, as a colour times a grey of `factor` would.
    static func multiplying(by factor: Float) -> SpringboardColorMatrix {
        SpringboardColorMatrix(entries: [
            factor, 0, 0, 0, 0,
            0, factor, 0, 0, 0,
            0, 0, factor, 0, 0,
            0, 0, 0, 1, 0,
        ])
    }

    /// Plus-darker with a colour: each channel less `alpha` × (1 − the colour's), the alpha more `alpha`.
    static func plusDarker(red: Float, green: Float, blue: Float, alpha: Float) -> SpringboardColorMatrix {
        SpringboardColorMatrix(entries: [
            1, 0, 0, 0, alpha * red - alpha,
            0, 1, 0, 0, alpha * green - alpha,
            0, 0, 1, 0, alpha * blue - alpha,
            0, 0, 0, 1, alpha,
        ])
    }

    /// A colour at `alpha` laid over the colour.
    static func sourceOver(red: Float, green: Float, blue: Float, alpha: Float) -> SpringboardColorMatrix {
        let remainder = 1 - alpha
        return SpringboardColorMatrix(entries: [
            remainder, 0, 0, 0, alpha * red,
            0, remainder, 0, 0, alpha * green,
            0, 0, remainder, 0, alpha * blue,
            0, 0, 0, remainder, alpha,
        ])
    }

    /// `first`, then this, as one matrix.
    func concatenating(_ first: SpringboardColorMatrix) -> SpringboardColorMatrix {
        var product = [Float](repeating: 0, count: 20)
        for row in 0..<4 {
            for column in 0..<5 {
                var sum: Float = column == 4 ? entries[row * 5 + 4] : 0
                for inner in 0..<4 {
                    sum += entries[row * 5 + inner] * first.entries[inner * 5 + column]
                }
                product[row * 5 + column] = sum
            }
        }
        return SpringboardColorMatrix(entries: product)
    }

    /// The colour through the matrix, as the Dock applies it (27.2 `sub_1000E27F0`): an RGB colour's components
    /// as they are, a grey one's grey for all three, the result generic RGB — clamped here to 0…1. Nil for a
    /// colour in any other model, as there.
    func apply(to color: CGColor) -> CGColor? {
        guard let components = color.components, let model = color.colorSpace?.model else { return nil }
        let channels: [Float]
        switch model {
        case .rgb where components.count >= 3:
            channels = [Float(components[0]), Float(components[1]), Float(components[2]), components.count > 3 ? Float(components[3]) : 1]
        case .monochrome where !components.isEmpty:
            let grey = Float(components[0])
            channels = [grey, grey, grey, components.count > 1 ? Float(components[1]) : 1]
        default:
            return nil
        }
        let results = (0..<4).map { row in
            let sum = entries[row * 5 + 4] + (0..<4).reduce(Float(0)) { partialSum, inner in
                partialSum + channels[inner] * entries[row * 5 + inner]
            }
            return CGFloat(min(max(sum, 0), 1))
        }
        return CGColor(red: results[0], green: results[1], blue: results[2], alpha: results[3])
    }
}

/// `ECStatusLabelLayer` as the 27.2 Dock draws it: a pill — two soft shadows under it — with the label in white
/// on the Dock's red, its size worked out for an icon 128 units across and scaled to whichever icon it is laid
/// out on, as `-[ECSBItemLayer setStatus:]` (15.5 `0x100021638`) made it on macOS 15's icons.
///
/// The text is drawn into an image 54 units high and as wide as the text plus 20, at least 54
/// (`_renderBadgeImage`, 27.2 `0x1000103D4`): system font 25, centred, one unit left for a lone "1", truncated in
/// the middle beyond 129.28 units. The pill behind it is 4 units narrower and 50 high, its ends round
/// (`layoutForFrame:`, `0x1000101BC`; `_createLayers`, `0x1000A1D58`). Where it goes on the icon comes from the
/// description's default positioning (``normalizedFrame(badgeSize:)``).
///
/// Two things differ from the Dock's: the text is measured with `CTLineGetTypographicBounds` rather than the
/// private `CTLineGetDefaultBounds`, and the truncation token is "…" rather than the Dock's localized `ellipsis`.
final class ReplicaStatusLabelLayer: CALayer {
    /// The width of the icon the badge is drawn for, as the Dock makes every one (`initWithMaxSize:128`).
    static let maximumSize: CGFloat = 128
    static let badgeHeight: CGFloat = 54
    static let minimumBadgeWidth: CGFloat = 54
    /// The room beside the text, both sides together.
    static let textPadding: CGFloat = 20
    static let backgroundHeight: CGFloat = 50
    /// How much narrower the pill is than the image.
    static let backgroundWidthInset: CGFloat = 4
    /// The default positioning (`-[ECStatusLabelDescription normalizedBounds:normalizedCenter:]`, 27.2
    /// `0x1000487F0`, positioning 1, left to right): centred on the icon's top right corner, kept inside a box
    /// 1.01 of the icon wide and 1.02 high from its bottom left.
    static let normalizedBounds = CGRect(x: 0, y: 0, width: 1.01, height: 1.02)
    static let normalizedCenter = CGPoint(x: 1, y: 1)
    /// How wide the text may be before it is truncated: the badge's width across the normalized bounds.
    static var maximumTextWidth: CGFloat {
        maximumSize * (normalizedBounds.width - normalizedBounds.minX)
    }

    /// `CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 25, NULL)` (`+[ECStatusLabelLayer initialize]`,
    /// 27.2 `0x100010094`).
    nonisolated(unsafe) static let font: CTFont = CTFontCreateUIFontForLanguage(.system, 25, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 25, nil)

    /// The colours of the pill and the text. A new appearance — the icon style has changed while the badge shows —
    /// recolours the pill and draws the text again, as `-[ECStatusLabelLayer updateBadgeColor]` does in the Dock.
    var appearance: SpringboardBadgeAppearance {
        didSet {
            guard appearance != oldValue else { return }
            backgroundLayer.backgroundColor = appearance.backgroundColor
            if label != nil {
                renderImage()
            }
        }
    }
    let scaleFactor: Float
    /// The text, drawn into an image of its own.
    let imageLayer = CALayer()
    let backgroundLayer = CALayer()
    private let shadowLayer = CALayer()
    private let secondShadowLayer = CALayer()
    private(set) var label: String?
    /// The image's width in units, ``minimumBadgeWidth`` or more.
    private(set) var badgeWidth: CGFloat = minimumBadgeWidth
    private var normalizedFrame = CGRect.zero
    private var backgroundNormalizedFrame = CGRect.zero
    /// The icon frame last laid out for, which a new label is laid out for again.
    private var lastIconFrame = CGRect.zero

    init(scaleFactor: Float, appearance: SpringboardBadgeAppearance) {
        self.scaleFactor = scaleFactor
        self.appearance = appearance
        super.init()
        imageLayer.minificationFilter = .trilinear
        imageLayer.minificationFilterBias = -0.5
        imageLayer.contentsGravity = .resizeAspect
        backgroundLayer.backgroundColor = appearance.backgroundColor
        for (layer, radius, offset) in [(shadowLayer, CGFloat(3), CGSize(width: 0, height: -1)), (secondShadowLayer, CGFloat(1.75), CGSize.zero)] {
            layer.shadowOpacity = 0.2
            layer.shadowRadius = radius
            layer.shadowOffset = offset
            layer.shadowColor = CGColor(gray: 0, alpha: 1)
        }
        sublayers = [shadowLayer, secondShadowLayer, backgroundLayer, imageLayer]
    }

    override init(layer: Any) {
        let modelLayer = layer as? ReplicaStatusLabelLayer
        appearance = modelLayer?.appearance ?? .standard
        scaleFactor = modelLayer?.scaleFactor ?? 1
        super.init(layer: layer)
        label = modelLayer?.label
        badgeWidth = modelLayer?.badgeWidth ?? Self.minimumBadgeWidth
        normalizedFrame = modelLayer?.normalizedFrame ?? .zero
        backgroundNormalizedFrame = modelLayer?.backgroundNormalizedFrame ?? .zero
        lastIconFrame = modelLayer?.lastIconFrame ?? .zero
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Draws `label` and lays the badge out again for the icon it was last laid out for; does nothing when it
    /// shows `label` already (`-[ECStatusLabelLayer setLabelDescription:]`, 27.2 `0x100010350`).
    func setLabel(_ newLabel: String) {
        guard newLabel != label else { return }
        label = newLabel
        renderImage()
        layout(forIconFrame: lastIconFrame)
    }

    /// Puts the badge on the icon at `iconFrame`, a rectangle in the superlayer: the badge's normalized frame
    /// scaled to the icon, every part rounded (27.2 `sub_1000A1A28`), the image filling it and the pill centred
    /// in it.
    func layout(forIconFrame iconFrame: CGRect) {
        lastIconFrame = iconFrame
        let badgeFrame = Self.denormalize(normalizedFrame, in: iconFrame)
        frame = badgeFrame
        imageLayer.frame = CGRect(origin: .zero, size: badgeFrame.size)
        let backgroundSize = Self.denormalize(backgroundNormalizedFrame, in: iconFrame).size
        let backgroundFrame = CGRect(
            x: (badgeFrame.width - backgroundSize.width) * 0.5,
            y: (badgeFrame.height - backgroundSize.height) * 0.5,
            width: backgroundSize.width,
            height: backgroundSize.height
        )
        let cornerRadius = backgroundSize.height * 0.5
        // The Dock's shadow layers cast their bounds' shadow (`shadowPathIsBounds`), rounded like the pill.
        let shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: backgroundSize), cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        for layer in [backgroundLayer, shadowLayer, secondShadowLayer] {
            layer.frame = backgroundFrame
            layer.cornerRadius = cornerRadius
        }
        shadowLayer.shadowPath = shadowPath
        secondShadowLayer.shadowPath = shadowPath
    }

    /// Where a badge `badgeWidth` units wide goes on the icon at `iconFrame`.
    static func badgeFrame(badgeWidth: CGFloat, iconFrame: CGRect) -> CGRect {
        denormalize(normalizedFrame(badgeSize: CGSize(width: badgeWidth, height: badgeHeight)), in: iconFrame)
    }

    /// A badge's frame as a fraction of the icon (27.2 `sub_1000A1F50`): its size over ``maximumSize``, centred on
    /// ``normalizedCenter``, then moved back inside ``normalizedBounds`` — left or down first, then right or up.
    static func normalizedFrame(badgeSize: CGSize) -> CGRect {
        let size = CGSize(width: badgeSize.width / maximumSize, height: badgeSize.height / maximumSize)
        var origin = CGPoint(x: normalizedCenter.x - size.width * 0.5, y: normalizedCenter.y - size.height * 0.5)
        if origin.x < normalizedBounds.minX {
            origin.x = normalizedBounds.minX
        } else if origin.x + size.width > normalizedBounds.maxX {
            origin.x = normalizedBounds.maxX - size.width
        }
        if origin.y < normalizedBounds.minY {
            origin.y = normalizedBounds.minY
        } else if origin.y + size.height > normalizedBounds.maxY {
            origin.y = normalizedBounds.maxY - size.height
        }
        return CGRect(origin: origin, size: size)
    }

    /// `normalizedFrame` scaled to `frame`, each part rounded half away from zero (27.2 `sub_1000A1A28`).
    static func denormalize(_ normalizedFrame: CGRect, in frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + (normalizedFrame.minX * frame.width).rounded(),
            y: frame.minY + (normalizedFrame.minY * frame.height).rounded(),
            width: (normalizedFrame.width * frame.width).rounded(),
            height: (normalizedFrame.height * frame.height).rounded()
        )
    }

    /// How wide `label` is drawn, in units: rounded to a whole unit, at most ``maximumTextWidth``.
    static func textWidth(of label: String) -> CGFloat {
        guard let line = makeTruncatedLine(label, color: CGColor(gray: 1, alpha: 1)) else { return 0 }
        return measure(line).width
    }

    // MARK: - Drawing

    private func renderImage() {
        guard
            let label,
            let line = Self.makeTruncatedLine(label, color: appearance.textColor)
        else {
            imageLayer.contents = nil
            isHidden = true
            return
        }
        let (textWidth, ascent) = Self.measure(line)
        badgeWidth = max(textWidth + Self.textPadding, Self.minimumBadgeWidth)
        let wholeBadgeWidth = CGFloat(UInt64(badgeWidth))
        let pixelWidth = Int(scaleFactor * Float(wholeBadgeWidth))
        let pixelHeight = Int(scaleFactor * Float(Self.badgeHeight))
        // A lone "1" sits a unit left of centre.
        let textOffset: CGFloat = label == "1" ? -1 : 0
        let textPosition = CGPoint(
            x: textOffset + (wholeBadgeWidth * 0.5 - textWidth * 0.5).rounded(.up),
            y: CGFloat(Int(Self.badgeHeight * 0.5 - ascent * 0.5) + 4)
        )
        guard
            pixelWidth > 0, pixelHeight > 0,
            let context = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: (4 * pixelWidth + 63) & ~63,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else {
            imageLayer.contents = nil
            isHidden = true
            return
        }
        context.scaleBy(x: CGFloat(scaleFactor), y: CGFloat(scaleFactor))
        context.clear(CGRect(x: 0, y: 0, width: wholeBadgeWidth, height: Self.badgeHeight))
        context.setBlendMode(.copy)
        context.textPosition = textPosition
        CTLineDraw(line, context)
        imageLayer.contents = context.makeImage()
        isHidden = false
        normalizedFrame = Self.normalizedFrame(badgeSize: CGSize(width: badgeWidth, height: Self.badgeHeight))
        backgroundNormalizedFrame = Self.normalizedFrame(badgeSize: CGSize(width: badgeWidth - Self.backgroundWidthInset, height: Self.backgroundHeight))
    }

    /// `label` in the badge's font and `color`, cut in the middle beyond ``maximumTextWidth``.
    private static func makeTruncatedLine(_ label: String, color: CGColor) -> CTLine? {
        let attributes = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
            kCTBaselineReferenceInfoAttributeName: [kCTBaselineReferenceFont: kCTBaselineOriginalFont] as CFDictionary,
        ] as CFDictionary
        guard
            let attributedLabel = CFAttributedStringCreate(nil, label as CFString, attributes),
            let attributedToken = CFAttributedStringCreate(nil, "…" as CFString, attributes)
        else { return nil }
        let line = CTLineCreateWithAttributedString(attributedLabel)
        let token = CTLineCreateWithAttributedString(attributedToken)
        return CTLineCreateTruncatedLine(line, Double(maximumTextWidth), .middle, token)
    }

    /// The line's width — rounded to a whole unit, at most ``maximumTextWidth`` — and its ascent.
    private static func measure(_ line: CTLine) -> (width: CGFloat, ascent: CGFloat) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return (min(CGFloat(Int(width + 0.5)), maximumTextWidth), ascent)
    }
}
