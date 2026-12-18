import Foundation
import ObjCRuntimeToolbox
@testable import LaunchpadAwakenerPayloadCore
import Testing

// The macros derive each selector and type encoding from a Swift declaration; these pin what they
// derive to the encodings read from the 27.2 Dock's Objective-C metadata, the same from 26.0 to 27.2.
// A Swift type that encodes differently — `CGFloat` for a `float`, `Int` for an `unsigned int` — fails
// here on the development machine instead of switching the payload off inside the Dock.

@Suite("Hook signatures")
struct PayloadHookSignatureTests {
    @Test func spotlightHookMatchesTheDock() throws {
        let descriptor = try #require(SpotlightHooks.descriptors().first)

        #expect(SpotlightHooks.descriptors().count == 1)
        #expect(descriptor.className == "Spotlight")
        #expect(NSStringFromSelector(descriptor.selector) == "sendLaunchAppsBrowsing")
        #expect(descriptor.isInstanceMethod)
        #expect(ObjCTypeEncodingNormalization.matches(descriptor.expectedTypeEncoding, "v16@0:8"))
    }

    @Test func eventHandlerHookMatchesTheDock() throws {
        let descriptor = try #require(DockAppEventHandlerHooks.descriptors().first)

        #expect(DockAppEventHandlerHooks.descriptors().count == 1)
        #expect(descriptor.className == "DockAppEventHandler")
        #expect(NSStringFromSelector(descriptor.selector) == "handleDockBarEvent:type:")
        #expect(descriptor.isInstanceMethod)
        #expect(ObjCTypeEncodingNormalization.matches(descriptor.expectedTypeEncoding, "v24@0:8@16I20"))
    }

    /// Keeping the Dock on its display is something the springboard can do without, so a Dock that changed
    /// that method must still get the hooks that open the springboard: an atomic batch that held all of them
    /// would install none.
    @Test func keepingTheDockOnItsDisplayIsABatchOfItsOwn() {
        let requiredClassNames = PayloadHooks.springboardDescriptors().map(\.className)

        #expect(requiredClassNames.contains("Spotlight"))
        #expect(requiredClassNames.contains("DockAppEventHandler"))
        #expect(!requiredClassNames.contains("DockVisibility"))
        #expect(PayloadHooks.optionalDescriptors().map(\.className) == ["DockVisibility"])
    }

    @Test func dockVisibilityHookMatchesTheDock() throws {
        let descriptor = try #require(DockVisibilityHooks.descriptors().first)

        #expect(DockVisibilityHooks.descriptors().count == 1)
        #expect(descriptor.className == "DockVisibility")
        #expect(NSStringFromSelector(descriptor.selector) == "forceDockOntoDisplay:")
        #expect(descriptor.isInstanceMethod)
        #expect(ObjCTypeEncodingNormalization.matches(descriptor.expectedTypeEncoding, "v20@0:8I16"))
    }

    /// The Dock's own icon path, which the Launchpad icon on the Apps tile is substituted on.
    ///
    /// Two spellings, because macOS 27 moved the glass compositing filter off `Tile` and onto every icon
    /// setter as a trailing argument. The offsets are not the 26 ones plus eight: in `v36@0:8@16B24@28`,
    /// which is the replacement setters' 27 encoding, the `BOOL` takes four bytes. Which is the reason
    /// these are read out of the Dock rather than worked out from the 26 ones.
    @Test func dockIconHooksMatchTheDock() throws {
        let withCompositingFilter = try #require(DockTileIconHooksWithCompositingFilter.descriptors().first)
        #expect(DockTileIconHooksWithCompositingFilter.descriptors().count == 1)
        #expect(withCompositingFilter.className == "Tile")
        #expect(
            NSStringFromSelector(withCompositingFilter.selector)
                == "setImage:preferredGlassBackgroundStyle:glassCompositingFilter:"
        )
        #expect(withCompositingFilter.isInstanceMethod)
        #expect(ObjCTypeEncodingNormalization.matches(withCompositingFilter.expectedTypeEncoding, "v40@0:8@16q24@32"))

        let withoutCompositingFilter = try #require(DockTileIconHooksWithoutCompositingFilter.descriptors().first)
        #expect(DockTileIconHooksWithoutCompositingFilter.descriptors().count == 1)
        #expect(withoutCompositingFilter.className == "Tile")
        #expect(NSStringFromSelector(withoutCompositingFilter.selector) == "setImage:preferredGlassBackgroundStyle:")
        #expect(withoutCompositingFilter.isInstanceMethod)
        #expect(ObjCTypeEncodingNormalization.matches(withoutCompositingFilter.expectedTypeEncoding, "v32@0:8@16q24"))
    }

    /// macOS 27 has both spellings and calls both, but application icons go only through the one with the
    /// filter. Taking the other first would install cleanly, report success, and never see an application
    /// icon — so this order is the whole feature on 27.
    @Test("the icon setter with the compositing filter is tried first")
    func dockIconHookPrefersTheSpellingApplicationIconsTravel() throws {
        let firstCandidate = try #require(DockTileIconHooks.candidates.first?.first)

        #expect(
            NSStringFromSelector(firstCandidate.selector)
                == "setImage:preferredGlassBackgroundStyle:glassCompositingFilter:"
        )
    }

    /// Notification Center's badges, as the Dock handles them. The same encodings in every Dock from 26.0 to
    /// 27.2, read from each build's Objective-C metadata; the argument is the XPC dictionary usernoted sent.
    @Test func notificationCenterBadgeHooksMatchTheDock() {
        let descriptors = DockNotificationBadgeHooks.descriptors()

        #expect(descriptors.map(\.className) == ["DockNotificationCenterBadgeConnection", "DockNotificationCenterBadgeConnection"])
        #expect(Set(descriptors.map { NSStringFromSelector($0.selector) }) == ["_handleDockBadgeSet:", "_handleDisabledBadgesSet:"])
        for descriptor in descriptors {
            #expect(descriptor.isInstanceMethod)
            #expect(ObjCTypeEncodingNormalization.matches(descriptor.expectedTypeEncoding, "v24@0:8@16"))
        }
        #expect(PayloadHooks.badgeDescriptors().count == 2)
    }

    /// Three batches, not two. A Dock that changed its icon setter must still keep the Dock on its display,
    /// and a Dock that changed `forceDockOntoDisplay:` must still be able to show the Launchpad icon.
    @Test("the Apps tile's icon is a batch of its own")
    func theAppsTileIconIsABatchOfItsOwn() {
        #expect(!PayloadHooks.springboardDescriptors().map(\.className).contains("Tile"))
        #expect(!PayloadHooks.optionalDescriptors().map(\.className).contains("Tile"))
    }
}

/// The selectors `requirements` name and the encodings derived for them, against the ones read from the Dock.
/// A class method's selector is recorded with a leading `+`.
private func expectRequirements(
    _ requirements: [RuntimeClassProxySupport.MethodRequirement],
    toMatch recordedEncodings: [String: String],
    sourceLocation: SourceLocation = #_sourceLocation
) {
    let methodNames = requirements.map { requirement in
        (requirement.isInstanceMethod ? "" : "+") + NSStringFromSelector(requirement.selector)
    }
    #expect(Set(methodNames) == Set(recordedEncodings.keys), sourceLocation: sourceLocation)
    for (methodName, requirement) in zip(methodNames, requirements) {
        let recordedEncoding = recordedEncodings[methodName] ?? "none"
        #expect(
            ObjCTypeEncodingNormalization.matches(requirement.typeEncoding, recordedEncoding),
            "\(methodName): derived \(requirement.typeEncoding), the Dock has \(recordedEncoding)",
            sourceLocation: sourceLocation
        )
    }
}

@Suite("Proxy signatures")
struct DockProxySignatureTests {
    @Test func layerKitWindow() {
        #expect(DockLayerKitWindowImplementation.runtimeClassName == "WALayerKitWindow")
        expectRequirements(DockLayerKitWindowImplementation.methodRequirements, toMatch: [
            "initWithFrame:connection:display:tags:level:": "@68@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16I48I52Q56i64",
            "layer": "@16@0:8",
            "wid": "I16@0:8",
            "order:otherWindow:": "v24@0:8i16I20",
        ])
    }

    @Test func dockBar() {
        #expect(DockBarGeometryImplementation.runtimeClassName == "DockBar")
        expectRequirements(DockBarGeometryImplementation.methodRequirements, toMatch: [
            "rect": "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
            "display": "@16@0:8",
            "environment": "@16@0:8",
            "desiredTileSize": "f16@0:8",
            "tileSize": "f16@0:8",
        ])
        #expect(DockBarVisibilityAccessImplementation.runtimeClassName == "DockBar")
        expectRequirements(DockBarVisibilityAccessImplementation.methodRequirements, toMatch: [
            "visibilityController": "@16@0:8",
        ])
    }

    /// Reaching the Apps tile and asking the Dock to draw it again. Unchanged from 26.0 to 27.2.
    ///
    /// Deliberately absent from ``DockHostInterface/requiredMethods``: a Dock that changed any of these
    /// should lose the Launchpad icon on its Apps tile, not the whole replica — which is what putting them
    /// in that list would do.
    @Test func appsTileAccess() {
        #expect(DockTileIconAccessImplementation.runtimeClassName == "Tile")
        expectRequirements(DockTileIconAccessImplementation.methodRequirements, toMatch: [
            "fileURL": "@16@0:8",
            "render": "v16@0:8",
        ])
        #expect(DockBarTileListImplementation.runtimeClassName == "DockBar")
        expectRequirements(DockBarTileListImplementation.methodRequirements, toMatch: [
            "tiles": "@16@0:8",
        ])

        let requiredSelectorNames = Set(DockHostInterface.requiredMethods.map(\.selectorName))
        #expect(requiredSelectorNames.isDisjoint(with: ["fileURL", "render", "tiles"]))
    }

    @Test func displayDescriptor() {
        #expect(DockDisplayDescriptorImplementation.runtimeClassName == "DisplayDescriptor")
        expectRequirements(DockDisplayDescriptorImplementation.methodRequirements, toMatch: [
            "notchBounds": "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
        ])
        // Checked on first use rather than before the hooks: without it only the choice of display goes.
        #expect(DockDisplayIdentityImplementation.runtimeClassName == "DisplayDescriptor")
        expectRequirements(DockDisplayIdentityImplementation.methodRequirements, toMatch: [
            "identifier": "I16@0:8",
        ])
    }

    @Test func visibilityController() {
        #expect(DockVisibilityControllerImplementation.runtimeClassName == "DockVisibility")
        expectRequirements(DockVisibilityControllerImplementation.methodRequirements, toMatch: [
            "setOverrideShowType:": "v24@0:8Q16",
            "removeOverrideShowType:": "v24@0:8Q16",
            "forceDockHiddenWithReason:": "v24@0:8@16",
            "removeForceDockHiddenWithReason:": "v24@0:8@16",
        ])
    }

    @Test func layerClasses() {
        #expect(DockGridLayerImplementation.runtimeClassName == "ECGridLayer")
        expectRequirements(DockGridLayerImplementation.methodRequirements, toMatch: [
            "initWithLayerSource:rows:columns:scaleFactor:layoutRTL:": "@48@0:8@16q24q32f40B44",
            "layout": "v16@0:8",
        ])
        #expect(DockImageGridLayerImplementation.runtimeClassName == "ECImageGridLayer")
        expectRequirements(DockImageGridLayerImplementation.methodRequirements, toMatch: [
            "initWithLayerSource:rows:columns:spacing:scaleFactor:layoutRTL:": "@56@0:8@16q24q32Q40f48B52",
            "layout": "v16@0:8",
            "layerSourceInvalidated:": "v24@0:8@16",
            "scrollToAvailableSpace": "v16@0:8",
            "scrollToTop": "v16@0:8",
        ])
        #expect(DockShadowTextLayerImplementation.runtimeClassName == "ECShadowTextLayer")
        expectRequirements(DockShadowTextLayerImplementation.methodRequirements, toMatch: [
            "init": "@16@0:8",
            "setTextShadowColor:": "v24@0:8@16",
            "setTextShadowOffset:": "v32@0:8{CGSize=dd}16",
            "setTextShadowBlur:": "v24@0:8d16",
        ])
        #expect(DockTextLayerImplementation.runtimeClassName == "ECTextLayer")
        expectRequirements(DockTextLayerImplementation.methodRequirements, toMatch: [
            "init": "@16@0:8",
        ])
        #expect(DockLayerMaterialImplementation.runtimeClassName == "CALayer")
        expectRequirements(DockLayerMaterialImplementation.methodRequirements, toMatch: [
            "setMaterialControl:appearance:": "v32@0:8Q16Q24",
        ])
    }

    /// macOS 15's badge, the Dock's own `ECStatusLabelLayer`, as `-[DOCKTileLayer setStatusLabel:]` makes it. The
    /// same encodings in every Dock from 26.0 to 27.2. Checked on first use rather than before the hooks: a Dock
    /// that changed them only loses the springboard's badges.
    @Test func statusLabelLayer() {
        #expect(DockStatusLabelLayerImplementation.runtimeClassName == "ECStatusLabelLayer")
        expectRequirements(DockStatusLabelLayerImplementation.methodRequirements, toMatch: [
            "initWithMaxSize:scaleFactor:rightToLeft:": "@32@0:8d16f24B28",
            "setLabelDescription:": "v24@0:8@16",
            "layoutForFrame:": "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16",
        ])
        #expect(DockStatusLabelDescriptionImplementation.runtimeClassName == "ECStatusLabelDescription")
        expectRequirements(DockStatusLabelDescriptionImplementation.methodRequirements, toMatch: [
            "initWithDefaultPositioningAndString:": "@24@0:8@16",
        ])
        #expect(DockLayerFactory.statusLabelMethods.count == 4)
        let requiredClassNames = Set(DockHostInterface.requiredMethods.map(\.className))
        #expect(requiredClassNames.isDisjoint(with: ["ECStatusLabelLayer", "ECStatusLabelDescription"]))
    }

    @Test func glass() {
        #expect(DockGlassMaterialLayerControllerImplementation.runtimeClassName == "DockGlassMaterialLayerController")
        expectRequirements(DockGlassMaterialLayerControllerImplementation.methodRequirements, toMatch: [
            "initWithVariant:adaptive:": "@28@0:8q16B24",
            "+currentDockMaterialEnvironmentWithColorScheme:": "@24@0:8q16",
            "rootLayer": "@16@0:8",
            "updateUsingLayoutConfiguration:environment:": "v32@0:8@16@24",
        ])
        #expect(DockGlassMaterialLayoutConfigurationImplementation.runtimeClassName == "DockGlassMaterialLayoutConfiguration")
        expectRequirements(DockGlassMaterialLayoutConfigurationImplementation.methodRequirements, toMatch: [
            "setFrame:": "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16",
            "setElements:": "v24@0:8@16",
        ])
        #expect(DockSignedDistanceFieldElementImplementation.runtimeClassName == "DockSDFElement")
        expectRequirements(DockSignedDistanceFieldElementImplementation.methodRequirements, toMatch: [
            "setUntransformedFrame:": "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16",
            "setCornerRadius:": "v24@0:8d16",
        ])
        #expect(DockGlassMaterialEnvironmentImplementation.runtimeClassName == "DockGlassMaterialEnvironment")
        expectRequirements(DockGlassMaterialEnvironmentImplementation.methodRequirements, toMatch: [
            "setBackdropGroupName:": "v24@0:8@16",
            "setDisplayScale:": "v24@0:8d16",
        ])
    }

    /// What the environment hands out, checked on each object's own class when it is reached.
    @Test func reachedThroughTheEnvironment() {
        expectRequirements(DockEnvironmentIconAppearanceAccessImplementation.methodRequirements, toMatch: [
            "iconAppearanceMonitor": "@16@0:8",
        ])
        expectRequirements(DockIconAppearanceMonitorImplementation.methodRequirements, toMatch: [
            "appearance": "@16@0:8",
        ])
        expectRequirements(DockIconAppearanceImplementation.methodRequirements, toMatch: [
            "iconDescription": "@16@0:8",
            "mitigatedIconDescription": "@16@0:8",
            "style": "C16@0:8",
        ])
        expectRequirements(DockEnvironmentUninstallerAccessImplementation.methodRequirements, toMatch: [
            "applicationUninstaller": "@16@0:8",
        ])
        expectRequirements(DockApplicationUninstallingImplementation.methodRequirements, toMatch: [
            "uninstallabilityOfFileAtURL:": "i24@0:8@16",
            "uninstallBundleAtURL:handler:": "v32@0:8@16@?24",
        ])
    }

    /// Dragging onto the Dock, checked on its own as the payload starts: a mismatch switches only that off.
    /// The same in 26.6.2, whose declarations were read alongside.
    @Test func droppingOntoTheDock() {
        #expect(DockBarDropReceptionImplementation.runtimeClassName == "DockBar")
        expectRequirements(DockBarDropReceptionImplementation.methodRequirements, toMatch: [
            "inBarRect": "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
            "animationThread": "@16@0:8",
            "trashTile": "@16@0:8",
            "dummyTile": "@16@0:8",
            "dummyTileInDock": "B16@0:8",
            "setFDragging:": "v20@0:8B16",
            "findTileAtLocation:checkExactBounds:shouldLock:": "@40@0:8{CGPoint=dd}16B32B36",
            "accessingLockedEventQueue:": "v24@0:8@?16",
            "makeDirty": "v16@0:8",
        ])
        #expect(DockAnimationThreadWakingImplementation.runtimeClassName == "DockAnimationThread")
        expectRequirements(DockAnimationThreadWakingImplementation.methodRequirements, toMatch: [
            "wakeup": "v16@0:8",
            "updateLastMouseEventTimestampToNow": "v16@0:8",
        ])
        #expect(DockEventQueueDraggingImplementation.runtimeClassName == "DockEventQueue")
        expectRequirements(DockEventQueueDraggingImplementation.methodRequirements, toMatch: [
            "addDragEnterWithFlags:": "v24@0:8Q16",
            "addDragLeave": "B16@0:8",
            "setEventMousePosition:": "v32@0:8{CGPoint=dd}16",
            "addDragDropAtMousePoint:tiles:": "v40@0:8{CGPoint=dd}16@32",
        ])
        #expect(DockDragControllerContentsImplementation.runtimeClassName == "DragController")
        expectRequirements(DockDragControllerContentsImplementation.methodRequirements, toMatch: [
            "setCurrentDragContents:": "v24@0:8Q16",
        ])
        #expect(DockFileTileMakingImplementation.runtimeClassName == "DOCKFileTileFactory")
        expectRequirements(DockFileTileMakingImplementation.methodRequirements, toMatch: [
            "+tileForDock:url:bookmark:": "@40@0:8@16@24@32",
        ])
        #expect(DockTileGeometryImplementation.runtimeClassName == "Tile")
        expectRequirements(DockTileGeometryImplementation.methodRequirements, toMatch: [
            "axFrame": "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
        ])
        #expect(DockDropTarget.requiredMethods.count == 18)
    }

    /// Asking usernoted to resend every badge, checked on first use: a mismatch only skips the resend. The
    /// same from 26.0 to 27.2, as is the ivar it sends on, which is read by name and type before every resend.
    @Test func notificationCenterBadgeConnection() {
        #expect(DockNotificationCenterBadgeConnectionAccessImplementation.runtimeClassName == "DockNotificationCenterBadgeConnection")
        expectRequirements(DockNotificationCenterBadgeConnectionAccessImplementation.methodRequirements, toMatch: [
            "_send_connection_authentication": "v16@0:8",
        ])
        #expect(LiveDockBadgeConnection.connectionInstanceVariableName == "_connection")
        #expect(LiveDockBadgeConnection.connectionInstanceVariableTypeEncoding == "@\"NSObject<OS_xpc_object>\"")
    }

    /// The methods checked before any hook goes in: the 23 the replica calls, each recorded once, so the
    /// log's `Checked 23 Dock method(s)` keeps meaning what the implementation note says it means.
    @Test func requiredMethodsAreTheOnesTheReplicaCalls() {
        let names = DockHostInterface.requiredMethods.map { "\($0.className) \($0.selectorName)" }

        #expect(names.count == 23)
        #expect(Set(names) == [
            "WALayerKitWindow initWithFrame:connection:display:tags:level:",
            "WALayerKitWindow layer",
            "WALayerKitWindow wid",
            "WALayerKitWindow order:otherWindow:",
            "DockBar rect",
            "DockBar display",
            "DockBar environment",
            "DockBar desiredTileSize",
            "DockBar tileSize",
            "DisplayDescriptor notchBounds",
            "ECGridLayer initWithLayerSource:rows:columns:scaleFactor:layoutRTL:",
            "ECGridLayer layout",
            "ECShadowTextLayer init",
            "ECShadowTextLayer setTextShadowColor:",
            "ECShadowTextLayer setTextShadowOffset:",
            "ECShadowTextLayer setTextShadowBlur:",
            "ECTextLayer init",
            "CALayer setMaterialControl:appearance:",
            "ECImageGridLayer initWithLayerSource:rows:columns:spacing:scaleFactor:layoutRTL:",
            "ECImageGridLayer layout",
            "ECImageGridLayer layerSourceInvalidated:",
            "ECImageGridLayer scrollToAvailableSpace",
            "ECImageGridLayer scrollToTop",
        ])
    }
}
