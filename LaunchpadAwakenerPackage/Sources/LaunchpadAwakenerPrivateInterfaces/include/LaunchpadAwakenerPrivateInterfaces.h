// The private Objective-C interfaces of system frameworks that the springboard and its hosts call
// directly. Each class is exported by its framework and the SDK has a stub to link against; the methods
// are declared exactly as the running system implements them, checked on macOS 26.6.2 and 27.2 (the
// glass classes on 26.6.2 and 27.2.1).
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

NS_ASSUME_NONNULL_END
