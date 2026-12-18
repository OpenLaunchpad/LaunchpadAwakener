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

- (nullable instancetype)initWithCGColor:(CGColorRef)color NS_SWIFT_NAME(init(cgColor:));

/// The colour as Core Graphics draws it; a tint colours the standalone app's badges in the tinted styles.
/// Checked in the 26.6 and 27.2.1 dyld shared caches (`^{CGColor=}16@0:8`).
@property (readonly, nullable) CGColorRef cgColor;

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

// MARK: - CalendarUIKit

/// The Calendar's icon for a day, which CalendarUIKit adds to `ISIcon`; Calendar's Dock tile plug-in
/// (`-[CalDockImageView drawRect:]`) draws it with format 0. Returns a `CUIKIcon` that renders like any other
/// icon. Only there once CalendarUIKit is loaded, which linking it sees to. Checked on 26.6.2 and 27.2.1
/// (`@40@0:8@16@24q32`).
@interface ISIcon (CalendarUIKit)

- (nullable instancetype)initWithDate:(NSDate *)date calendar:(NSCalendar *)calendar format:(NSInteger)format
    NS_SWIFT_NAME(init(date:calendar:format:));

@end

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
