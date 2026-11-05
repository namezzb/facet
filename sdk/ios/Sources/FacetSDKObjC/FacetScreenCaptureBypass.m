#import "FacetScreenCaptureBypass.h"
#import <TargetConditionals.h>
#import <objc/runtime.h>
#import <stdatomic.h>

static atomic_bool gFacetScreenCaptureBypassEnabled = false;

BOOL FacetScreenCaptureBypassIsEnabled(void) {
    return atomic_load_explicit(&gFacetScreenCaptureBypassEnabled, memory_order_acquire);
}

BOOL FacetScreenCaptureBypassFilterCapturedValue(BOOL originalValue) {
    return FacetScreenCaptureBypassIsEnabled() ? NO : originalValue;
}

NSInteger FacetScreenCaptureBypassFilterSceneCaptureState(NSInteger originalValue) {
    // UISceneCaptureStateInactive == 0。这里刻意不用 iOS 17 类型，让同一函数可在 macOS
    // SwiftPM 单测与 iOS 13 最低部署目标里编译；真正 swizzle 只在 selector 存在时安装。
    return FacetScreenCaptureBypassIsEnabled() ? 0 : originalValue;
}

#if __has_include(<UIKit/UIKit.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
#import <UIKit/UIKit.h>

static BOOL (*gFacetOriginalIsCaptured)(id, SEL) = NULL;
static NSInteger (*gFacetOriginalSceneCaptureState)(id, SEL) = NULL;
static NSInteger (*gFacetOriginalIntegerTraitValue)(id, SEL, Class) = NULL;
static Class gFacetSceneCaptureTraitClass = Nil;

static BOOL FacetScreenIsCaptured(id self, SEL selector) {
    BOOL original = gFacetOriginalIsCaptured
        ? gFacetOriginalIsCaptured(self, selector)
        : NO;
    return FacetScreenCaptureBypassFilterCapturedValue(original);
}

static NSInteger FacetTraitSceneCaptureState(id self, SEL selector) {
    NSInteger original = gFacetOriginalSceneCaptureState
        ? gFacetOriginalSceneCaptureState(self, selector)
        : 0;
    return FacetScreenCaptureBypassFilterSceneCaptureState(original);
}

static NSInteger FacetIntegerTraitValue(id self, SEL selector, Class trait) {
    NSInteger original = gFacetOriginalIntegerTraitValue
        ? gFacetOriginalIntegerTraitValue(self, selector, trait)
        : 0;
    if (trait == gFacetSceneCaptureTraitClass) {
        return FacetScreenCaptureBypassFilterSceneCaptureState(original);
    }
    return original;
}

void FacetScreenCaptureBypassInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method captured = class_getInstanceMethod(UIScreen.class, @selector(isCaptured));
        if (captured) {
            gFacetOriginalIsCaptured = (BOOL (*)(id, SEL))method_getImplementation(captured);
            method_setImplementation(captured, (IMP)FacetScreenIsCaptured);
        }

        // iOS 17+ 的公开替代面。用字符串取 selector，避免最低部署目标较低时产生
        // availability 链接问题；系统没有该方法就保持空操作。
        Class traitCollection = NSClassFromString(@"UITraitCollection");
        gFacetSceneCaptureTraitClass = NSClassFromString(@"UITraitSceneCaptureState");
        SEL sceneCaptureState = NSSelectorFromString(@"sceneCaptureState");
        Method sceneCapture = class_getInstanceMethod(traitCollection, sceneCaptureState);
        if (sceneCapture) {
            gFacetOriginalSceneCaptureState =
                (NSInteger (*)(id, SEL))method_getImplementation(sceneCapture);
            method_setImplementation(sceneCapture, (IMP)FacetTraitSceneCaptureState);
        }

        // SwiftUI 的 `@Environment(\.isSceneCaptured)` 可能直接按 trait definition 取值，
        // 不一定经过上面的 convenience property；两条公开读取面必须一起遮蔽。
        SEL integerTraitValue = NSSelectorFromString(@"valueForNSIntegerTrait:");
        Method traitValue = class_getInstanceMethod(traitCollection, integerTraitValue);
        if (traitValue && gFacetSceneCaptureTraitClass) {
            gFacetOriginalIntegerTraitValue =
                (NSInteger (*)(id, SEL, Class))method_getImplementation(traitValue);
            method_setImplementation(traitValue, (IMP)FacetIntegerTraitValue);
        }
    });
}

static void FacetNotifyCaptureStateChanged(void) {
    void (^notify)(void) = ^{
        // 旧式防录屏通常监听这个通知再读取 UIScreen.isCaptured。主动重发一次，覆盖
        // 「Facet 连上前录屏已经开始」的时序；关闭时同样让宿主立刻恢复保护。
        for (UIScreen *screen in UIScreen.screens) {
            [NSNotificationCenter.defaultCenter
                postNotificationName:UIScreenCapturedDidChangeNotification
                object:screen];
        }
    };
    if (NSThread.isMainThread) notify(); else dispatch_async(dispatch_get_main_queue(), notify);
}

#else

void FacetScreenCaptureBypassInstall(void) {
}

#endif

void FacetScreenCaptureBypassSetEnabled(BOOL enabled) {
    FacetScreenCaptureBypassInstall();
    BOOL previous = atomic_exchange_explicit(
        &gFacetScreenCaptureBypassEnabled,
        enabled,
        memory_order_acq_rel
    );
    if (previous == enabled) return;

#if __has_include(<UIKit/UIKit.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
    FacetNotifyCaptureStateChanged();
#endif
}
