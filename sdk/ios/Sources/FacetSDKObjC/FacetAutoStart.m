#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Dummy class ensures -ObjC linker flag force-loads this object file.
@interface FacetAutoStartAnchor : NSObject
@end
@implementation FacetAutoStartAnchor
@end

__attribute__((constructor))
static void FacetAutoStart(void) {
    if ([[NSBundle mainBundle].infoDictionary[@"FacetAutoStartDisabled"] boolValue]) return;
    if ([NSProcessInfo.processInfo.environment[@"FACET_AUTO_START_DISABLED"] boolValue]) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"FacetAutoStart");
        if (!cls) return;
        SEL sel = NSSelectorFromString(@"performAutoStart");
        if (![cls respondsToSelector:sel]) return;
        ((void (*)(id, SEL))objc_msgSend)(cls, sel);
    });
}
