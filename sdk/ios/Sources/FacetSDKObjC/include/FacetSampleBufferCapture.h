#import <Foundation/Foundation.h>
#import <TargetConditionals.h>

#if __has_include(<UIKit/UIKit.h>) && __has_include(<QuartzCore/QuartzCore.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

void FacetSampleBufferCaptureInstall(void);
NSArray<CALayer *> *FacetSampleBufferCaptureApplyLastFrame(UIWindow *window);
void FacetSampleBufferCaptureRestoreLayers(NSArray<CALayer *> *layers);

NS_ASSUME_NONNULL_END

#else

void FacetSampleBufferCaptureInstall(void);
NSArray *FacetSampleBufferCaptureApplyLastFrame(id window);
void FacetSampleBufferCaptureRestoreLayers(NSArray *layers);

#endif
