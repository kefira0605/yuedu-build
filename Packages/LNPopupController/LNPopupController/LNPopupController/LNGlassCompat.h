//
//  LNGlassCompat.h
//  LNPopupController
//
//  Built against an SDK older than iOS 26, UIKit has no Liquid Glass types at all, yet the
//  library references them throughout. This declares stand-ins so the sources type-check.
//  They are renamed with objc_runtime_name so the running iOS 26 system class of the same
//  name is never shadowed; LNPopupEnvironmentHasGlass() answers NO in this configuration, so
//  none of these stand-ins is ever asked to do anything.
//

#ifndef LNGlassCompat_h
#define LNGlassCompat_h

#import <UIKit/UIKit.h>

#if __IPHONE_OS_VERSION_MAX_ALLOWED < 260000

typedef NS_ENUM(NSInteger, UIGlassEffectStyle) {
	UIGlassEffectStyleRegular = 0,
	UIGlassEffectStyleClear = 1,
};

__attribute__((objc_runtime_name("LNYueduGlassEffectStandIn")))
@interface UIGlassEffect : UIVisualEffect

+ (instancetype)effectWithStyle:(UIGlassEffectStyle)style;
@property (nonatomic, assign) BOOL isInteractive;

@end

__attribute__((objc_runtime_name("LNYueduCornerRadiusStandIn")))
@interface UICornerRadius : NSObject

+ (instancetype)fixedRadius:(CGFloat)radius;

@end

__attribute__((objc_runtime_name("LNYueduCornerConfigurationStandIn")))
@interface UICornerConfiguration : NSObject

+ (instancetype)capsuleConfiguration;
+ (instancetype)configurationWithRadius:(UICornerRadius*)radius;
+ (instancetype)configurationWithUniformRadius:(UICornerRadius*)radius;

@end

#endif

#endif /* LNGlassCompat_h */
