import CoreGraphics
import Foundation
import ObjCRuntimeToolbox
import OSToolbox
import QuartzCore

/// `ECGridLayer`, a grid laid out row by row from the top left, its cells sized from its bounds.
@RuntimeClassProxy("ECGridLayer")
protocol DockGridLayer {
    /// Sizes cells from the bounds and asks the source for the item count once, right away. The source
    /// is held weakly.
    init?(layerSource: NSObject, rows: Int, columns: Int, scaleFactor: Float, layoutRTL: Bool)
    /// Not `layoutSublayers`, so Core Animation never calls it by itself.
    func layout()
}

/// `ECImageGridLayer`, the grid of a folder icon's thumbnails. Unlike `ECGridLayer` it asks for the item
/// count again after `layerSourceInvalidated:`.
@RuntimeClassProxy("ECImageGridLayer")
protocol DockImageGridLayer {
    init?(layerSource: NSObject, rows: Int, columns: Int, spacing: UInt, scaleFactor: Float, layoutRTL: Bool)
    func layout()
    /// Makes the grid ask its source for the item count and every item again, then lay out.
    func layerSourceInvalidated(_ source: AnyObject)
    /// Scrolls the thumbnails up to show the row after the last one, as 15 did while an icon was held
    /// over a folder.
    func scrollToAvailableSpace()
    func scrollToTop()
}

/// `ECShadowTextLayer`, which draws its shadow with the text rather than as a layer shadow; the layer
/// scales the shadow by 0.6 × its contents scale when drawing on a Retina display.
@RuntimeClassProxy("ECShadowTextLayer")
protocol DockShadowTextLayer {
    init?()
    /// A `CGColor`, which the Dock declares as an object.
    func setTextShadowColor(_ color: AnyObject)
    func setTextShadowOffset(_ offset: CGSize)
    func setTextShadowBlur(_ blur: CGFloat)
}

/// `ECTextLayer`, the Dock's text layer without a drawn shadow.
@RuntimeClassProxy("ECTextLayer")
protocol DockTextLayer {
    init?()
}

/// The Dock's category on `CALayer` that 15's selection highlight used (`setMaterialControl:3 appearance:1`).
@RuntimeClassProxy("CALayer")
protocol DockLayerMaterial {
    /// Sets the colour and compositing filter of a control material.
    func setMaterialControl(_ materialControl: UInt, appearance: UInt)
}

/// `ECStatusLabelLayer`, the badge on a Dock tile and, in macOS 15, on a Launchpad icon.
@RuntimeClassProxy("ECStatusLabelLayer")
protocol DockStatusLabelLayer {
    /// `maxSize` is the width of the icon the badge is drawn for; it is scaled to the icon it is laid out on.
    init?(maxSize: Double, scaleFactor: Float, rightToLeft: Bool)
    /// An `ECStatusLabelDescription`; drawn again only when it differs from the one shown.
    func setLabelDescription(_ labelDescription: AnyObject)
    /// Places the badge on the icon at `frame`, a rectangle in the badge's superlayer.
    func layoutForFrame(_ frame: CGRect)
}

/// `ECStatusLabelDescription`, a badge's label and where it goes on the icon.
@RuntimeClassProxy("ECStatusLabelDescription")
protocol DockStatusLabelDescription {
    /// On the icon's top right corner, as every badge from an application or Notification Center is.
    init?(defaultPositioningAndString: NSString)
}

/// The Dock's own layer classes, used as macOS 15's Launchpad used them.
///
/// Every signature here is in ``DockHostInterface/requiredMethods``, so by the time any of this runs
/// the Dock has been checked to match — except the badge's, ``statusLabelMethods``, which are checked on first
/// use: a Dock without them only loses the springboard's badges.
@Loggable(subsystem: "com.MxIris.LaunchpadAwakener", category: "DockLayerFactory")
enum DockLayerFactory {
    // MARK: - Signatures

    static let requiredMethods: [DockMethodSignature] =
        DockMethodSignature.signatures(
            ofClassNamed: DockGridLayerImplementation.runtimeClassName,
            requirements: DockGridLayerImplementation.methodRequirements
        )
        + DockMethodSignature.signatures(
            ofClassNamed: DockImageGridLayerImplementation.runtimeClassName,
            requirements: DockImageGridLayerImplementation.methodRequirements
        )
        + DockMethodSignature.signatures(
            ofClassNamed: DockShadowTextLayerImplementation.runtimeClassName,
            requirements: DockShadowTextLayerImplementation.methodRequirements
        )
        + DockMethodSignature.signatures(
            ofClassNamed: DockTextLayerImplementation.runtimeClassName,
            requirements: DockTextLayerImplementation.methodRequirements
        )
        + DockMethodSignature.signatures(
            ofClassNamed: DockLayerMaterialImplementation.runtimeClassName,
            requirements: DockLayerMaterialImplementation.methodRequirements
        )

    /// The badge's methods, not in ``DockHostInterface/requiredMethods``.
    static let statusLabelMethods: [DockMethodSignature] =
        DockMethodSignature.signatures(
            ofClassNamed: DockStatusLabelLayerImplementation.runtimeClassName,
            requirements: DockStatusLabelLayerImplementation.methodRequirements
        )
        + DockMethodSignature.signatures(
            ofClassNamed: DockStatusLabelDescriptionImplementation.runtimeClassName,
            requirements: DockStatusLabelDescriptionImplementation.methodRequirements
        )

    /// Whether the running Dock has the badge's methods with the signatures they were written against.
    static let isStatusLabelAvailable: Bool = checkStatusLabelMethods()

    private static func checkStatusLabelMethods() -> Bool {
        let mismatchedNames = statusLabelMethods.compactMap { signature in
            signature.isPresent ? nil : signature.methodName
        }
        guard mismatchedNames.isEmpty else {
            #log(.error, "The Dock's badge layer is missing or changed (\(mismatchedNames.joined(separator: ", "), privacy: .public)); the springboard shows no badges")
            return false
        }
        return true
    }

    // MARK: - ECGridLayer

    /// A grid laid out row by row from the top left, its cells sized from its bounds. `source` must
    /// answer `numberOfItemsForLayer:`, `makeLayerForLayer:` and
    /// `setContentInLayers:withDataRange:forLayer:usingScaleFactor:`, and must outlive the grid.
    static func makeGridLayer(source: NSObject, rowCount: Int, columnCount: Int, scaleFactor: Float) -> CALayer? {
        DockGridLayerImplementation(
            layerSource: source,
            rows: rowCount,
            columns: columnCount,
            scaleFactor: scaleFactor,
            layoutRTL: false
        )?.host as? CALayer
    }

    static func layoutGridLayer(_ gridLayer: CALayer) {
        DockGridLayerImplementation(gridLayer)?.layout()
    }

    // MARK: - ECImageGridLayer

    static func makeImageGridLayer(source: NSObject, rowCount: Int, columnCount: Int, spacing: UInt, scaleFactor: Float) -> CALayer? {
        DockImageGridLayerImplementation(
            layerSource: source,
            rows: rowCount,
            columns: columnCount,
            spacing: spacing,
            scaleFactor: scaleFactor,
            layoutRTL: false
        )?.host as? CALayer
    }

    static func layoutImageGridLayer(_ gridLayer: CALayer) {
        DockImageGridLayerImplementation(gridLayer)?.layout()
    }

    /// Makes the grid ask its source for the item count and every item again, then lay out.
    static func invalidateImageGridLayer(_ gridLayer: CALayer, source: NSObject) {
        DockImageGridLayerImplementation(gridLayer)?.layerSourceInvalidated(source)
    }

    /// Scrolls the grid's items so the slot after the last item shows (`toAvailableSpace`), or back to
    /// the top; animated if the current transaction animates.
    static func scrollImageGridLayer(_ gridLayer: CALayer, toAvailableSpace: Bool) {
        guard let imageGridLayer = DockImageGridLayerImplementation(gridLayer) else { return }
        if toAvailableSpace {
            imageGridLayer.scrollToAvailableSpace()
        } else {
            imageGridLayer.scrollToTop()
        }
    }

    // MARK: - ECTextLayer and ECShadowTextLayer

    /// A Dock text layer; `ECShadowTextLayer` draws its shadow with the text rather than as a layer
    /// shadow. Falls back to a plain `CATextLayer` only if the class is missing.
    static func makeTextLayer(withShadow: Bool) -> CATextLayer {
        let textLayer = withShadow ? DockShadowTextLayerImplementation()?.host : DockTextLayerImplementation()?.host
        return textLayer as? CATextLayer ?? CATextLayer()
    }

    /// The text shadow of an `ECShadowTextLayer`, in points; does nothing to any other text layer.
    static func setTextShadow(of shadowTextLayer: CATextLayer, color: CGColor, offset: CGSize, blur: CGFloat) {
        guard let dockShadowTextLayer = DockShadowTextLayerImplementation(shadowTextLayer) else { return }
        dockShadowTextLayer.setTextShadowColor(color)
        dockShadowTextLayer.setTextShadowOffset(offset)
        dockShadowTextLayer.setTextShadowBlur(blur)
    }

    // MARK: - ECStatusLabelLayer

    /// The width of the icon a badge is drawn for, which `-[DOCKTileLayer setStatusLabel:]` (27.2) and 15's
    /// `-[ECSBItemLayer setStatus:]` (15.5 `0x100021638`) both make it with.
    static let statusLabelMaximumSize: Double = 128

    /// A badge, left to right, the way 15's `-[ECSBItemLayer setStatus:]` made one; nil where the Dock's badge
    /// methods do not match.
    static func makeStatusLabelLayer(scaleFactor: Float) -> CALayer? {
        guard isStatusLabelAvailable else { return nil }
        return DockStatusLabelLayerImplementation(maxSize: statusLabelMaximumSize, scaleFactor: scaleFactor, rightToLeft: false)?.host as? CALayer
    }

    /// Shows `label` on a badge made by ``makeStatusLabelLayer(scaleFactor:)``, positioned by default, and lays
    /// it out on the icon at `iconFrame`, as 15's `-[ECSBItemLayer layout]` (`0x100020A14`) laid it out on its
    /// picture's frame. The Dock draws the label again only when it changed.
    static func setStatusLabel(_ label: String, of statusLabelLayer: CALayer, in iconFrame: CGRect) {
        guard
            isStatusLabelAvailable,
            let dockStatusLabelLayer = DockStatusLabelLayerImplementation(statusLabelLayer),
            let labelDescription = DockStatusLabelDescriptionImplementation(defaultPositioningAndString: label as NSString)?.host
        else { return }
        dockStatusLabelLayer.setLabelDescription(labelDescription)
        dockStatusLabelLayer.layoutForFrame(iconFrame)
    }

    // MARK: - Materials

    /// The Dock's `-[CALayer setMaterialControl:appearance:]`: sets the colour and compositing filter
    /// of a control material, as 15's selection highlight did with control 3, appearance 1.
    static func setMaterialControl(_ materialControl: UInt, appearance: UInt, of layer: CALayer) {
        DockLayerMaterialImplementation(layer)?.setMaterialControl(materialControl, appearance: appearance)
    }
}
