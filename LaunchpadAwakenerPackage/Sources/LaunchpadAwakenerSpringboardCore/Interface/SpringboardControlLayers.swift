import CoreGraphics
import CoreText
import Foundation
import QuartzCore

/// The page dots; macOS 15's `ECPagerControlLayer` with one `ECPagerIndicatorLayer` per page.
///
/// 8-point white dots, the current one opaque and the rest at 20 %, hidden when there is only one page
/// (`pagerControlVisibility` 2). The colour change rides the page-change transaction, so it fades with
/// the scroll.
final class SpringboardPagerControlLayer: CALayer {
    private var dotLayers: [CALayer] = []
    private var indicatorFrames: [CGRect] = []

    override init() {
        super.init()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// - Parameter centeringWidth: The width the dots centre in; the springboard's when nil.
    func configure(pageCount: Int, currentPageIndex: Int, metrics: SpringboardMetrics, centeringWidth: CGFloat? = nil) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = pageCount <= 1
        while dotLayers.count < pageCount {
            let dotLayer = CALayer()
            dotLayer.cornerRadius = SpringboardMetrics.pagerDotSide / 2
            addSublayer(dotLayer)
            dotLayers.append(dotLayer)
        }
        while dotLayers.count > pageCount {
            dotLayers.removeLast().removeFromSuperlayer()
        }
        indicatorFrames = (0..<pageCount).map { metrics.pagerIndicatorFrame(at: $0, pageCount: pageCount, centeringWidth: centeringWidth) }
        for (indicatorIndex, dotLayer) in dotLayers.enumerated() {
            dotLayer.frame = metrics.pagerDotFrame(inIndicatorFrame: indicatorFrames[indicatorIndex])
        }
        CATransaction.commit()
        setCurrentPageIndex(currentPageIndex)
    }

    /// Recolours the dots inside the caller's transaction.
    func setCurrentPageIndex(_ currentPageIndex: Int) {
        for (indicatorIndex, dotLayer) in dotLayers.enumerated() {
            dotLayer.backgroundColor = CGColor(gray: 1, alpha: indicatorIndex == currentPageIndex ? 1 : 0.2)
        }
    }

    /// The page whose indicator is under `point`, a point in this layer.
    func pageIndex(at point: CGPoint) -> Int? {
        guard !isHidden else { return nil }
        return indicatorFrames.firstIndex { $0.contains(point) }
    }
}

/// The search field; macOS 15's `ECTextInputLayer`, drawn locally.
///
/// 15 hosted a real text field from another process; here the Dock's key events are edited with
/// ``SpringboardFieldEditor``, which means no input method — see the decision log. Looks follow 15: the
/// capsule `ectl_search_background`, the loupe and the placeholder centred together until the field is
/// clicked into or typed in, then the loupe at the left, the text after it and the clear button at the
/// right (`-[ECTextInputLayer layout]`, `0x1000086F0`). With the focus, a white caret blinks where it
/// stands, or the selection shows; text wider than the field scrolls to keep the caret in view, as the
/// hosted field's did.
///
/// The glass option's ``SpringboardSearchCapsuleLayer`` builds on it, keeping its text area and clear button
/// and arranging the rest its own way in ``layOutField()``.
class SpringboardSearchFieldLayer: CALayer {
    static let loupeSide: CGFloat = 12
    static let clearButtonSide: CGFloat = 14
    /// Where the text starts once the field is active: the loupe at 7, 12 wide, then 8.
    static let textOriginX: CGFloat = 27

    let backgroundLayer = CALayer()
    let loupeLayer = CALayer()
    let placeholderLayer = SpringboardHostSystem.layerFactory.makeTextLayer(withShadow: false)
    let textLayer = SpringboardHostSystem.layerFactory.makeTextLayer(withShadow: false)
    let clearButtonLayer = CALayer()
    /// The typed text's area, which clips it once it scrolls.
    let clippingLayer = CALayer()
    private let selectionLayer = CALayer()
    private let caretLayer = CALayer()
    private(set) var editing = SpringboardTextEditing(selectingAllOf: "")
    private var textLine = SpringboardTextLine(text: "", font: SpringboardTypography.searchFont)
    /// How far the text has scrolled to the left, once it is wider than its area.
    private var scrollOffset: CGFloat = 0
    /// Where the line starts in the clipping layer, as last laid out.
    private var lineStartX: CGFloat = 0

    override init() {
        super.init()
        backgroundLayer.contentsCenter = CGRect(x: 0.5, y: 0, width: 0, height: 1)
        loupeLayer.contentsGravity = .resizeAspect
        clearButtonLayer.contentsGravity = .resizeAspect
        clearButtonLayer.opacity = 0.3
        for textLayerToStyle in [placeholderLayer, textLayer] {
            textLayerToStyle.font = SpringboardTypography.searchFont
            textLayerToStyle.fontSize = CTFontGetSize(SpringboardTypography.searchFont)
            textLayerToStyle.alignmentMode = .left
            textLayerToStyle.truncationMode = .start
        }
        placeholderLayer.foregroundColor = CGColor(gray: 1, alpha: 0.36)
        placeholderLayer.string = SpringboardStrings.search
        textLayer.foregroundColor = CGColor(gray: 1, alpha: 1)
        // Placed by hand, so that the caret and the selection fall exactly between its characters.
        textLayer.truncationMode = .none
        textLayer.isWrapped = false
        textLayer.disableTextCrossfade()
        caretLayer.backgroundColor = CGColor(gray: 1, alpha: 1)
        caretLayer.isHidden = true
        selectionLayer.backgroundColor = SpringboardTitleEditorLayer.selectionColor
        selectionLayer.isHidden = true
        clippingLayer.masksToBounds = true
        clippingLayer.addSublayer(selectionLayer)
        clippingLayer.addSublayer(textLayer)
        clippingLayer.addSublayer(caretLayer)
        for sublayer in [backgroundLayer, loupeLayer, placeholderLayer, clippingLayer, clearButtonLayer] {
            addSublayer(sublayer)
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    var text: String {
        editing.text
    }

    /// The text area's size for a field `fieldSize` big: what the text input helper's field fills.
    static func hostedTextAreaSize(forFieldSize fieldSize: CGSize) -> CGSize {
        CGSize(width: fieldSize.width - textOriginX - 25 + 2, height: fieldSize.height)
    }

    /// The text area of a field at `fieldFrame`, in the same coordinates: where the hosted field goes.
    static func hostedTextAreaFrame(inFieldFrame fieldFrame: CGRect) -> CGRect {
        CGRect(
            origin: CGPoint(x: fieldFrame.minX + textOriginX - 1, y: fieldFrame.minY),
            size: hostedTextAreaSize(forFieldSize: fieldFrame.size)
        )
    }

    /// The text area in this layer's coordinates: where the hosted field goes.
    var hostedTextAreaFrame: CGRect {
        Self.hostedTextAreaFrame(inFieldFrame: bounds)
    }

    /// The field as the text input helper hosts it, for input methods. While it is set it shows the text,
    /// the caret and the selection; this layer keeps the capsule, the loupe, the placeholder and the clear
    /// button.
    var hostedTextLayer: CALayer? {
        didSet {
            guard hostedTextLayer !== oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            oldValue?.removeFromSuperlayer()
            if let hostedTextLayer {
                hostedTextLayer.frame = hostedTextAreaFrame
                insertSublayer(hostedTextLayer, below: clearButtonLayer)
            }
            clippingLayer.isHidden = hostedTextLayer != nil
            CATransaction.commit()
        }
    }

    /// An input method is composing text in the hosted field: the placeholder keeps out of its way.
    var isComposingInHostedField = false {
        didSet {
            guard isComposingInHostedField != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeholderLayer.isHidden = !editing.displayText.isEmpty || isComposingInHostedField
            CATransaction.commit()
        }
    }

    /// The first layout places everything; only later ones animate between the two arrangements.
    var hasLaidOut = false

    /// Clicked into or typed in: the loupe and the placeholder sit at the left even with nothing typed
    /// (`-[ECTextInputLayer setTextFieldActive:]`, 15.5 `0x100031700`).
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            setNeedsLayout()
        }
    }

    /// Typing goes to the field, shown by the blinking caret or the selection.
    var hasFocus = false {
        didSet {
            guard hasFocus != oldValue else { return }
            updateCaretAndSelectionVisibility()
            restartBlinking()
            setNeedsLayout()
        }
    }

    private func updateCaretAndSelectionVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caretLayer.isHidden = !hasFocus || editing.displaysSelection
        selectionLayer.isHidden = !hasFocus || !editing.displaysSelection
        CATransaction.commit()
    }

    /// Shown in full at once, as after each key typed, then blinking.
    private func restartBlinking() {
        caretLayer.removeAnimation(forKey: "blink")
        guard hasFocus, !editing.displaysSelection else { return }
        let blinkAnimation = CABasicAnimation(keyPath: "opacity")
        blinkAnimation.fromValue = 1
        blinkAnimation.toValue = 0
        blinkAnimation.duration = 0.5
        blinkAnimation.autoreverses = true
        blinkAnimation.repeatCount = .infinity
        caretLayer.add(blinkAnimation, forKey: "blink")
    }

    func configure(scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentsScale = scale
        backgroundLayer.contents = SpringboardTextures.image(named: "ectl_search_background", scale: scale)
        loupeLayer.contents = SpringboardTextures.image(named: "ectl_search_loupe", scale: scale)
        clearButtonLayer.contents = SpringboardTextures.image(named: "ectl_search_close", scale: scale)
        for sublayer in [backgroundLayer, loupeLayer, placeholderLayer, textLayer, clearButtonLayer] {
            sublayer.contentsScale = scale
        }
        CATransaction.commit()
        show(SpringboardTextEditing(selectingAllOf: ""))
    }

    /// Shows `newEditing`: its text, and its caret or selection. The layout animates between the empty
    /// and the active arrangement as 15's did.
    func show(_ newEditing: SpringboardTextEditing) {
        if newEditing.displayText != editing.displayText || newEditing.displayMarkedRange != editing.displayMarkedRange || textLayer.string == nil {
            textLayer.string = newEditing.displayString(font: SpringboardTypography.searchFont, color: textLayer.foregroundColor)
            textLine = SpringboardTextLine(text: newEditing.displayText, font: SpringboardTypography.searchFont)
        }
        editing = newEditing
        placeholderLayer.isHidden = !newEditing.displayText.isEmpty || isComposingInHostedField
        clearButtonLayer.isHidden = newEditing.text.isEmpty
        updateCaretAndSelectionVisibility()
        restartBlinking()
        setNeedsLayout()
    }

    /// Where a click at `point`, a point in this layer, puts the caret.
    func caretOffset(at point: CGPoint) -> Int {
        layoutIfNeeded()
        return textLine.caretOffset(nearestTo: point.x - clippingLayer.frame.minX - lineStartX)
    }

    /// The character under `point`, a point in this layer, whose word a double-click selects.
    func characterOffset(at point: CGPoint) -> Int {
        layoutIfNeeded()
        return textLine.characterOffset(at: point.x - clippingLayer.frame.minX - lineStartX)
    }

    /// The caret's frame in this layer, as laid out: where an input method puts its candidates.
    var caretFrame: CGRect {
        layoutIfNeeded()
        return caretLayer.convert(caretLayer.bounds, to: self)
    }

    /// Where a line starts in an area `areaWidth` wide, and how far it has scrolled: at the area's start
    /// while it fits, and otherwise scrolled from `scrollOffset` by as little as keeps the caret, `caretX`
    /// from the start of the line, in view.
    static func linePlacement(lineWidth: CGFloat, caretX: CGFloat, areaWidth: CGFloat, scrollOffset: CGFloat) -> (lineStartX: CGFloat, scrollOffset: CGFloat) {
        let caretWidth = SpringboardTitleEditorLayer.caretWidth
        guard lineWidth + caretWidth > areaWidth else { return (0, 0) }
        let caretInViewOffset = min(max(scrollOffset, caretX + caretWidth - areaWidth), caretX)
        let newScrollOffset = min(max(caretInViewOffset, 0), lineWidth + caretWidth - areaWidth)
        return (-newScrollOffset.rounded(), newScrollOffset)
    }

    /// Whether `point`, a point in this layer, is on the clear button.
    func isOnClearButton(_ point: CGPoint) -> Bool {
        !clearButtonLayer.isHidden && clearButtonLayer.frame.insetBy(dx: -4, dy: -4).contains(point)
    }

    var isClearButtonPressed = false {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clearButtonLayer.opacity = isClearButtonPressed ? 1 : 0.3
            CATransaction.commit()
        }
    }

    /// The field as it shows now, in this layer, which presses in the field land in: the whole layer here,
    /// the capsule's current shape with the glass option.
    var shownFieldFrame: CGRect {
        bounds
    }

    override final func layoutSublayers() {
        super.layoutSublayers()
        layOutField()
    }

    /// macOS 15's arrangement: the capsule texture filling the layer, the loupe and the placeholder centred
    /// together or at the left, the text area after the loupe and the clear button at the right.
    func layOutField() {
        let width = bounds.width
        let height = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = bounds
        hostedTextLayer?.frame = hostedTextAreaFrame
        let textHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.searchFont)
        let loupeY = (height / 2 - 5).rounded() - 1
        clearButtonLayer.frame = CGRect(
            x: width - 20,
            y: (height / 2 - 6).rounded() - 1,
            width: Self.clearButtonSide,
            height: Self.clearButtonSide
        )
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setDisableActions(!hasLaidOut)
        hasLaidOut = true
        let textWidth = width - Self.textOriginX - 25
        if text.isEmpty, !isActive {
            let placeholderWidth = SpringboardTypography.width(of: SpringboardStrings.search, in: SpringboardTypography.searchFont)
            let placeholderX = width / 2 - placeholderWidth / 2 + 12
            placeholderLayer.frame = CGRect(x: placeholderX, y: 4, width: placeholderWidth + 2, height: textHeight)
            loupeLayer.frame = CGRect(x: placeholderX - 20, y: loupeY, width: Self.loupeSide, height: Self.loupeSide)
        } else {
            placeholderLayer.frame = CGRect(x: Self.textOriginX, y: 4, width: textWidth, height: textHeight)
            loupeLayer.frame = CGRect(x: 7, y: loupeY, width: Self.loupeSide, height: Self.loupeSide)
        }
        CATransaction.commit()

        // The caret is 2 points wide and 19 high, inset 3 from top and bottom, as macOS 15.5 shows it; the
        // selection stands as tall.
        layOutText(in: CGRect(x: Self.textOriginX - 1, y: 3, width: textWidth + 2, height: height - 6))
    }

    /// Places the typed text, the caret and the selection in a text area at `clippingFrame`, scrolling the
    /// text to keep the caret in view; at once, never animated.
    func layOutText(in clippingFrame: CGRect) {
        let textHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.searchFont)
        let textWidth = clippingFrame.width - 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clippingLayer.frame = clippingFrame
        let caretX = textLine.caretX(atOffset: editing.displayCaretOffset)
        (lineStartX, scrollOffset) = Self.linePlacement(lineWidth: textLine.width, caretX: caretX, areaWidth: textWidth, scrollOffset: scrollOffset)
        let textStartX = 1 + lineStartX
        textLayer.frame = CGRect(x: textStartX, y: 1, width: ceil(textLine.width) + SpringboardTitleEditorLayer.caretWidth, height: textHeight)
        caretLayer.frame = CGRect(x: textStartX + caretX - 1, y: 0, width: 2, height: clippingLayer.bounds.height)
        let selectionStartX = textLine.caretX(atOffset: editing.displaySelectedRange.lowerBound)
        let selectionEndX = textLine.caretX(atOffset: editing.displaySelectedRange.upperBound)
        selectionLayer.frame = CGRect(x: textStartX + selectionStartX, y: 0, width: selectionEndX - selectionStartX, height: clippingLayer.bounds.height)
        CATransaction.commit()
    }
}

/// The search field with the glass option on: a glass capsule, 30 high with round ends, holding macOS 15's loupe and
/// "Search" in Medium 12 (iOS's `SBHSearchPillView`, with glass in place of its blur).
///
/// The layer itself always has the expanded capsule's frame; the glass's shape is what changes. Collapsed,
/// the shape is only as wide as the loupe, 3 points and the word, with 11.5 at each end, centred. Clicked
/// into, typed in or composed in, it widens to the whole layer in a quarter of a second, the loupe moving
/// to the left end and the word to where text starts; it narrows again once the field is empty and without
/// the focus. The text area and the clear button are macOS 15's, in a 25-point field centred on the
/// capsule's height, so the text input helper hosts its field where 15's would be, whatever the shape
/// shows.
final class SpringboardSearchCapsuleLayer: SpringboardSearchFieldLayer {
    /// How long the capsule takes to widen or narrow.
    static let resizeDuration: CFTimeInterval = 0.25
    /// From the capsule's top and bottom to macOS 15's 25-point field inside it.
    static let fieldInset = (SpringboardMetrics.searchCapsuleHeight - SpringboardMetrics.searchFieldSize.height) / 2

    let glassLayer: SpringboardGlassLayer

    init(glassAppearance: SpringboardGlassLayer.Appearance) {
        glassLayer = SpringboardGlassLayer(appearance: glassAppearance, groupName: SpringboardGlassLayer.springboardGroupName)
        super.init()
        backgroundLayer.removeFromSuperlayer()
        insertSublayer(glassLayer, at: 0)
        placeholderLayer.font = SpringboardTypography.searchCapsulePlaceholderFont
        placeholderLayer.fontSize = CTFontGetSize(SpringboardTypography.searchCapsulePlaceholderFont)
        placeholderLayer.truncationMode = .end
        placeholderLayer.foregroundColor = CGColor(gray: 1, alpha: 0.6)
    }

    override init(layer: Any) {
        glassLayer = (layer as? SpringboardSearchCapsuleLayer)?.glassLayer
            ?? SpringboardGlassLayer(appearance: .light, groupName: SpringboardGlassLayer.springboardGroupName)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// The text area of a capsule at `capsuleFrame`, in the same coordinates: 15's, in the 25-point field
    /// centred on the capsule's height.
    static func hostedTextAreaFrame(inCapsuleFrame capsuleFrame: CGRect) -> CGRect {
        hostedTextAreaFrame(inFieldFrame: capsuleFrame.insetBy(dx: 0, dy: fieldInset))
    }

    override var hostedTextAreaFrame: CGRect {
        Self.hostedTextAreaFrame(inCapsuleFrame: bounds)
    }

    override var isComposingInHostedField: Bool {
        didSet {
            guard isComposingInHostedField != oldValue else { return }
            setNeedsLayout()
        }
    }

    /// Wide while the field has the focus, holds text, or has text being composed in it.
    var isExpanded: Bool {
        hasFocus || !editing.displayText.isEmpty || isComposingInHostedField
    }

    private var placeholderWidth: CGFloat {
        SpringboardTypography.width(of: SpringboardStrings.search, in: SpringboardTypography.searchCapsulePlaceholderFont)
    }

    /// The collapsed capsule in this layer: centred, as wide as its contents.
    var collapsedFrame: CGRect {
        let width = SpringboardMetrics.searchCapsuleCollapsedWidth(placeholderWidth: placeholderWidth)
        return CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: bounds.height)
    }

    override var shownFieldFrame: CGRect {
        isExpanded ? bounds : collapsedFrame
    }

    override func layOutField() {
        let width = bounds.width
        let height = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassLayer.frame = bounds
        hostedTextLayer?.frame = hostedTextAreaFrame
        clearButtonLayer.frame = CGRect(
            x: width - 20,
            y: (height / 2 - 6).rounded() - 1,
            width: Self.clearButtonSide,
            height: Self.clearButtonSide
        )
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.resizeDuration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        CATransaction.setDisableActions(!hasLaidOut)
        hasLaidOut = true
        let isExpanded = isExpanded
        let shapeFrame = isExpanded ? bounds : collapsedFrame
        glassLayer.shapeFrame = shapeFrame
        glassLayer.shapeCornerRadius = height / 2
        let loupeSide = SpringboardMetrics.searchCapsuleLoupeSide
        let loupeX = shapeFrame.minX + SpringboardMetrics.searchCapsuleHorizontalPadding
        loupeLayer.frame = CGRect(x: loupeX, y: (height - loupeSide) / 2, width: loupeSide, height: loupeSide)
        let placeholderHeight = SpringboardTypography.lineHeight(of: SpringboardTypography.searchCapsulePlaceholderFont)
        let textWidth = width - Self.textOriginX - 25
        placeholderLayer.frame = CGRect(
            x: isExpanded ? Self.textOriginX : loupeX + loupeSide + SpringboardMetrics.searchCapsuleLoupeSpacing,
            y: (height - placeholderHeight) / 2,
            width: isExpanded ? textWidth : placeholderWidth + 2,
            height: placeholderHeight
        )
        CATransaction.commit()

        layOutText(in: CGRect(x: Self.textOriginX - 1, y: Self.fieldInset + 3, width: textWidth + 2, height: height - 2 * Self.fieldInset - 6))
    }
}

/// "No Results", in 15's large grey shadowed type over the page area.
final class SpringboardNoResultsLayer: CALayer {
    private let textLayer = SpringboardHostSystem.layerFactory.makeTextLayer(withShadow: true)

    override init() {
        super.init()
        textLayer.string = SpringboardStrings.noResults
        textLayer.font = SpringboardTypography.noResultsFont
        textLayer.fontSize = CTFontGetSize(SpringboardTypography.noResultsFont)
        textLayer.foregroundColor = CGColor(red: 0.2039, green: 0.2039, blue: 0.2039, alpha: 1)
        textLayer.alignmentMode = .center
        textLayer.compositingFilter = QuartzCorePrivate.stringConstant(named: "kCAFilterPlusL")
        SpringboardHostSystem.layerFactory.setTextShadow(of: textLayer, color: CGColor(gray: 0, alpha: 0.2), offset: CGSize(width: 0, height: -1), blur: 2)
        // Core Animation's private `allowsGroupBlending`, which 15 turned off for this container.
        setValue(false, forKey: "allowsGroupBlending")
        addSublayer(textLayer)
        opacity = 0
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Centres the text in `pageFrame`, sized to the text plus 10 points.
    func layout(in pageFrame: CGRect, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textLayer.contentsScale = scale
        let textSize = CGSize(
            width: SpringboardTypography.width(of: SpringboardStrings.noResults, in: SpringboardTypography.noResultsFont) + 10,
            height: SpringboardTypography.lineHeight(of: SpringboardTypography.noResultsFont) + 10
        )
        frame = CGRect(
            x: (pageFrame.midX - textSize.width / 2).rounded(),
            y: (pageFrame.midY - textSize.height / 2).rounded(),
            width: textSize.width,
            height: textSize.height
        )
        textLayer.frame = bounds
        CATransaction.commit()
    }
}
