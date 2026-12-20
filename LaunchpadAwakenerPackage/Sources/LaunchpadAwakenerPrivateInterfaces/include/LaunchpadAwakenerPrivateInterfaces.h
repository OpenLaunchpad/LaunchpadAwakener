// The private Objective-C interfaces of system frameworks that the springboard and its hosts call
// directly, and LaunchServices' private C functions. Each class and function is exported by its framework
// and the SDK has a stub to link against; they are declared exactly as the running system implements them,
// checked on macOS 26.6.2 and 27.2 (the glass classes and the LaunchServices functions on 26.6.2 and
// 27.2.1).
//
// Nothing here is checked again at run time: a declaration that stops matching a future macOS calls
// the method with the wrong signature. Calls into the Dock's own classes, which no framework exports,
// keep their run-time checks in LaunchpadAwakenerPayloadCore.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

// MARK: - IconFoundation

/// A colour IconServices tints icons with.
@interface IFColor : NSObject

/// A system colour, the way the Dock picks one for a named tint.
- (nullable instancetype)initWithSystemColor:(NSInteger)systemColor
                                  appearance:(NSInteger)appearance
                                    contrast:(NSInteger)contrast
                                    vibrancy:(NSInteger)vibrancy
    NS_SWIFT_NAME(init(systemColor:appearance:contrast:vibrancy:));

/// A system colour for whatever appearance it is drawn in: CalendarUIKit fills the Calendar's weekday with
/// system colour 13 in the tinted appearance. In the 26.6 and 27.2.1 dyld shared caches (`initWithSystemColor:`,
/// `(long long)`); called on 27.2.1 in `SystemPrivateInterfaceTests`.
- (nullable instancetype)initWithSystemColor:(NSInteger)systemColor NS_SWIFT_NAME(init(systemColor:));

- (nullable instancetype)initWithCGColor:(CGColorRef)color NS_SWIFT_NAME(init(cgColor:));

/// The colour as Core Graphics draws it; a tint colours the standalone app's badges in the tinted styles.
/// Checked in the 26.6 and 27.2.1 dyld shared caches (`^{CGColor=}16@0:8`).
@property (readonly, nullable) CGColorRef cgColor;

/// White, which the Clock's plug-in fills its hands with in the dark and tinted appearances. Checked on 26.6.2
/// and 27.2.1 (`@16@0:8`).
@property (class, readonly) IFColor *white;

@end

/// A bitmap IconServices composes a layered icon from. Checked on 26.6.2 and 27.2.1
/// (`@32@0:8^{CGImage=}16d24`).
@interface IFImage : NSObject

- (instancetype)initWithCGImage:(CGImageRef)image scale:(double)scale NS_SWIFT_NAME(init(cgImage:scale:));

@end

/// The canvas IconServices draws an icon of one size and scale on. In the 26.6 and 27.2.1 dyld shared caches;
/// read on 27.2.1 in `SystemPrivateInterfaceTests`.
@interface IFImageSpecification : NSObject

/// In points.
@property (readonly) CGSize size;
@property (readonly) double scale;

@end

/// The sizes IconServices draws icons at. CalendarUIKit draws the Calendar's text on the canvas it gives for a
/// descriptor's size and scale. In the 26.6 and 27.2.1 dyld shared caches.
@interface IFIconSpecification : NSObject

+ (nullable instancetype)defaultIconSpecification NS_SWIFT_NAME(defaultIconSpecification());

- (nullable IFImageSpecification *)imageSpecificationForSize:(CGSize)size scale:(double)scale
    NS_SWIFT_NAME(imageSpecification(forSize:scale:));

@end

// MARK: - IconServices

/// What an icon is rendered for: its size, scale and style.
@interface ISImageDescriptor : NSObject <NSCopying>

@property (nonatomic) CGSize size;
@property (nonatomic) double scale;
@property (nonatomic) NSInteger appearance;
@property (nonatomic) NSInteger appearanceVariant;
@property (nonatomic) NSUInteger background;
@property (nonatomic, strong, nullable) IFColor *tintColor;

@end

/// A rendered icon image; the concrete class varies.
@protocol ISImage <NSObject>

@property (readonly, nullable) CGImageRef CGImage NS_SWIFT_NAME(cgImage);

@end

/// An icon. A class cluster: `+alloc` hands out an `ISIconFactory`, whose `-initWithURL:` returns the
/// concrete icon for the file.
@interface ISIcon : NSObject

- (nullable instancetype)initWithURL:(NSURL *)url NS_SWIFT_NAME(init(url:));

- (void)prepareImagesForImageDescriptors:(NSArray<ISImageDescriptor *> *)imageDescriptors
    NS_SWIFT_NAME(prepareImages(forImageDescriptors:));

- (nullable id<ISImage>)imageForImageDescriptor:(ISImageDescriptor *)imageDescriptor
    NS_SWIFT_NAME(image(forImageDescriptor:));

@end

// The layered icon the Clock's Dock tile plug-in composes (`-[ClockDockTile getLayerGroupOfHand:withAngle:]`,
// `-[ClockDockImageView drawRect:]`): each hand an image in a layer element, each element in a layer group of
// its own, the groups over the clock face's type. Every method below was checked on 26.6.2 and 27.2.1.

/// One image of a layered icon, and how it is drawn in each appearance.
@interface ISIconLayerElement : NSObject

/// `@24@0:8@16`.
- (instancetype)initWithImages:(NSArray<IFImage *> *)images NS_SWIFT_NAME(init(images:));

/// `v24@0:8d16`.
- (void)setOpacity:(double)opacity;
/// `v32@0:8d16q24`; the appearance as `ISImageDescriptor.appearance` counts it.
- (void)setOpacity:(double)opacity forAppearance:(NSInteger)appearance NS_SWIFT_NAME(setOpacity(_:forAppearance:));
/// `v32@0:8@16q24`.
- (void)setFillColor:(IFColor *)fillColor forAppearance:(NSInteger)appearance NS_SWIFT_NAME(setFillColor(_:forAppearance:));
/// `v20@0:8B16`.
- (void)setHasEffects:(BOOL)hasEffects;

@end

/// A group of layer elements, drawn with one shadow and one specular highlight.
@interface ISIconLayerGroup : NSObject

/// `v24@0:8d16`.
- (void)setOpacity:(double)opacity;
/// `v20@0:8B16`.
- (void)setHasOverlappingChildSpecularsCombined:(BOOL)combined;
/// `v20@0:8B16`.
- (void)setHasSpecular:(BOOL)hasSpecular;
/// `v24@0:8d16`.
- (void)setShadow:(double)shadow;
/// `v24@0:8q16`.
- (void)setShadowStyle:(NSInteger)shadowStyle;
/// `v24@0:8@16`.
- (void)setLayers:(NSArray<ISIconLayerElement *> *)layers;

// What the Calendar's icon sets on its groups as well (`-[CUIKIcon prepareImagesForImageDescriptors:]`). In the
// 26.6 and 27.2.1 dyld shared caches with these types; called on 27.2.1 in `SystemPrivateInterfaceTests`.

- (void)setTranslucency:(double)translucency;
- (void)setTranslucency:(double)translucency forAppearance:(NSInteger)appearance
    NS_SWIFT_NAME(setTranslucency(_:forAppearance:));
- (void)setShadow:(double)shadow forAppearance:(NSInteger)appearance NS_SWIFT_NAME(setShadow(_:forAppearance:));
- (void)setShadowStyle:(NSInteger)shadowStyle forAppearance:(NSInteger)appearance
    NS_SWIFT_NAME(setShadowStyle(_:forAppearance:));
/// Only on 27: 26.6 has no `specularPlacement`. Check `instancesRespondToSelector:` before calling it.
- (void)setSpecularPlacement:(NSInteger)specularPlacement;

@end

@interface ISIcon (LayeredIcon)

/// The icon of `typeIdentifier` with `layerGroups` drawn over it, an `ISLayeredIcon`. On `ISIconFactory`,
/// which `+alloc` hands out (`@32@0:8@16@24`).
- (nullable instancetype)initWithTypeIdentifier:(NSString *)typeIdentifier
                                    layerGroups:(NSArray<ISIconLayerGroup *> *)layerGroups
    NS_SWIFT_NAME(init(typeIdentifier:layerGroups:));

@end

// MARK: - CoreUI

/// An image out of an asset catalog. Only ever handed out by `CUICatalog`, never made here.
@interface CUINamedImage : NSObject

/// `^{CGImage=}16@0:8`, checked on 26.6.2 and 27.2.1.
@property (readonly, nullable) CGImageRef image;

@end

/// Reads a compiled asset catalog (`Assets.car`) without AppKit: the Clock's plug-in keeps its hands in one.
@interface CUICatalog : NSObject

/// `@32@0:8@16^@24`, checked on 26.6.2 and 27.2.1.
- (nullable instancetype)initWithURL:(NSURL *)url error:(NSError **)error NS_SWIFT_NAME(init(url:));

/// The image named `name` closest to `scaleFactor`; nil when the catalog has none of that name.
/// `@32@0:8@16d24`, checked on 26.6.2 and 27.2.1.
- (nullable CUINamedImage *)imageWithName:(NSString *)name scaleFactor:(double)scaleFactor
    NS_SWIFT_NAME(image(withName:scaleFactor:));

/// The rendition of the image named `name` for the appearance named `appearanceName` (`NSAppearanceNameAqua`,
/// `NSAppearanceNameDarkAqua`), closest to `scaleFactor`; nil when the catalog has no rendition of that name for
/// that appearance — an image with a single rendition included. `@40@0:8@16d24@32`, checked on 26.6.2 and 27.2.1.
- (nullable CUINamedImage *)imageWithName:(NSString *)name scaleFactor:(double)scaleFactor appearanceName:(NSString *)appearanceName
    NS_SWIFT_NAME(image(withName:scaleFactor:appearanceName:));

@end

// MARK: - libsystem_featureflags

/// Whether the feature `feature` of `domain` is on, as `os_feature_enabled(domain, feature)` asks: the flags in
/// `/System/Library/FeatureFlags/Domain/<domain>.plist`. CalendarUIKit gives the Calendar's icon its 27 look only
/// with SwiftUI's `Calistoga` on. Exported by libSystem on 26.6 and 27.2.1.
bool _os_feature_enabled_impl(const char *domain, const char *feature);

// MARK: - SkyLight

/// The icon appearance the user chose in System Settings, as the window server holds it.
@interface SLSIconAppearanceConfiguration : NSObject

+ (nullable instancetype)fetchCurrentIconAppearanceConfiguration
    NS_SWIFT_NAME(fetchCurrentIconAppearanceConfiguration());

/// 0 automatic, 1 light, 2 dark; 3 automatic clear, 4 and 5 clear light and dark; 6 automatic tinted,
/// 7 and 8 tinted.
@property (readonly) uint32_t iconAppearanceTheme;
/// Non-zero is dark.
@property (readonly) uint32_t appearanceTheme;
/// 0 follows the accent colour, 1 the hardware one, 2…9 red to graphite, 10 `otherIconTintColor`.
@property (readonly) uint32_t iconTintColorName;
@property (readonly, nullable) CGColorRef otherIconTintColor;

@end

/// The notification centre on which SkyLight tells this process of changes the window server coordinates across
/// processes — among them the icon appearance, which AppKit passes on as
/// `NSWorkspaceIconAppearanceConfigurationDidChangeNotification`. SkyLight posts to it from the notification
/// handler every window server connection registers (`_CGSConnectionInitialize`), so only a process with a
/// connection hears anything. Exported on 26.6.2 and 27.2.1.
NSNotificationCenter *SLSCoordinatedLocalNotificationCenter(void);

/// Posted on `SLSCoordinatedLocalNotificationCenter()` once `-[SLSIconAppearanceConfiguration save]` has stored a
/// new icon appearance. Exported on 26.6.2 and 27.2.1.
extern NSNotificationName const kSLSCoordinatedIconAppearanceConfigurationChangeNotificationName;

// MARK: - QuartzCore

/// A filter `CALayer.filters` accepts in the render server.
@interface CAFilter : NSObject

/// Never nil, even for a type the system does not have: such a filter has no inputs.
+ (nullable instancetype)filterWithType:(NSString *)type NS_SWIFT_NAME(init(type:));

/// The names of the inputs this filter's type takes; empty for a type the system does not have.
@property (readonly, copy) NSArray<NSString *> *inputKeys;

@end

// The classes the glass is built from (`SpringboardGlassLayer`), the ones `NSGlassEffectView` builds on
// macOS 26 and 27. Weakly linked, so that a system without them still loads the payload and the
// standalone app: check `NSClassFromString` before touching one.

/// Draws what lies behind it, in the same window or, window-server aware, on screen, through its filters.
__attribute__((weak_import))
@interface CABackdropLayer : CALayer

/// Backdrops in one group share one capture of what lies behind them.
@property (copy, nullable) NSString *groupName;
/// The resolution it captures at, as a fraction of the layer's.
@property double scale;
@property double marginWidth;
/// Whether the window server fills it from everything on screen; otherwise only this window's own
/// layers beneath it.
@property BOOL windowServerAware;

@end

/// What a signed distance field layer draws of its field.
__attribute__((weak_import))
@interface CASDFEffect : NSObject
@end

/// Puts out the field itself, between `minimum` and `maximum`, for a filter to read by the layer's name.
__attribute__((weak_import))
@interface CASDFOutputEffect : CASDFEffect

@property double minimum;
@property double maximum;

@end

/// Lights the field's edge from two sides, a key light and a fill light: the highlight `NSGlassEffectView` puts
/// over its glass while its window is key. Each light reaches `height` into the shape and `spread` radians
/// around the direction `angle` points (0 is to the right), at strength `amount`. Signatures checked on 26.6.2
/// (25G83) and 27.2.1 (26B131).
__attribute__((weak_import))
@interface CASDFKeyFillHighlightEffect : CASDFEffect

@property (nullable) CGColorRef keyColor;
@property double keyHeight;
@property double keyAngle;
@property double keySpread;
@property double keyAmount;
@property double keyHeightScale;
@property double keyHeightOffset;
@property double keySpreadScale;
@property double keySpreadOffset;
@property (nullable) CGColorRef fillColor;
@property double fillHeight;
@property double fillAngle;
@property double fillSpread;
@property double fillAmount;
@property double fillHeightScale;
@property double fillHeightOffset;
@property double fillSpreadScale;
@property double fillSpreadOffset;
@property double curvature;
@property BOOL global;
/// 27 only: 26.6.2's effect has none of the three diffuse scales. Check `respondsToSelector:` before setting one.
@property double diffuseHeightScale;
@property double diffuseAmountScale;
@property double diffuseSpreadScale;

@end

/// A signed distance field made of its `CASDFElementLayer` sublayers.
__attribute__((weak_import))
@interface CASDFLayer : CALayer

@property (strong, nullable) CASDFEffect *effect;
/// How far the elements' fields blend into each other where they meet.
@property double smoothness;

@end

/// One shape of a `CASDFLayer`'s field: its bounds, rounded by `cornerRadius` and `cornerCurve`, joined
/// to the others by union.
__attribute__((weak_import))
@interface CASDFElementLayer : CALayer
@end

/// A render server context, identified across processes by `contextId`.
@interface CAContext : NSObject

@property (readonly) uint32_t contextId;

@end

/// Shows the layers of a context in another process.
@interface CALayerHost : CALayer

@property uint32_t contextId;

@end

// MARK: - LaunchServices

// LaunchServices' C functions for the running applications' information, which `lsappinfo` prints. The SDK's
// LaunchServices.tbd exports them; the signatures were read from the 27.2.1 disassembly and the mangled C++
// names behind them, and checked by calling them on 27.2.1 and 26.6.2.

CF_IMPLICIT_BRIDGING_ENABLED

/// A login session; `kLSDefaultSessionID`, -2, is the caller's.
typedef int LSSessionID;
/// An application LaunchServices knows to be running, as `lsappinfo` prints `ASN:0x0-0x71071:`.
typedef const struct CF_BRIDGED_TYPE(id) __LSASN *LSASNRef;

/// The applications running in `sessionID`, as `LSASNRef`s.
CF_RETURNS_RETAINED
CFArrayRef _Nullable _LSCopyRunningApplicationArray(LSSessionID sessionID);

/// One item of a running application's information, such as `CFBundleIdentifier` or `StatusLabel` — the
/// dictionary `{label = "3"}` AppKit writes for `NSDockTile.badgeLabel`. Nil when the application or the key
/// is missing.
CF_RETURNS_RETAINED
CFTypeRef _Nullable _LSCopyApplicationInformationItem(LSSessionID sessionID, LSASNRef application, CFStringRef key);

/// Sets one item of a running application's information; 0 on success, -600 for a process LaunchServices
/// has not checked in. Setting `StatusLabel` sends no change notification: launchservicesd broadcasts only
/// the keys in its own table of special keys.
OSStatus _LSSetApplicationInformationItem(LSSessionID sessionID,
                                          LSASNRef application,
                                          CFStringRef key,
                                          CFTypeRef _Nullable value,
                                          CFDictionaryRef _Nullable * _Nullable newInformation);

/// The calling process. A process that has not checked in with LaunchServices gets a placeholder that
/// setting an item fails for.
LSASNRef _Nullable _LSGetCurrentApplicationASN(void);

CF_IMPLICIT_BRIDGING_DISABLED

NS_ASSUME_NONNULL_END
