#import "FacetVirtualViewCollectorBridge.h"

#if __has_include(<UIKit/UIKit.h>)
#import <objc/message.h>

NSArray<id<VirtualViewCollector>> *FacetVirtualViewCollectorFactoryCreateAll(void) {
    Class factory = NSClassFromString(@"VirtualViewCollectorFactory");
    SEL selector = NSSelectorFromString(@"createAll");
    if (!factory || ![factory respondsToSelector:selector]) return @[];
    @try {
        id raw = ((id (*)(id, SEL))objc_msgSend)(factory, selector);
        if (![raw isKindOfClass:NSArray.class]) return @[];
        NSArray *values = raw;
        NSMutableArray<id<VirtualViewCollector>> *collectors = [NSMutableArray arrayWithCapacity:values.count];
        NSMutableSet<NSString *> *ids = [NSMutableSet setWithCapacity:values.count];
        for (id value in values) {
            if (![value conformsToProtocol:@protocol(VirtualViewCollector)]) return @[];
            id<VirtualViewCollector> collector = value;
            VirtualViewCollectorDescriptor *descriptor = collector.descriptor;
            if (descriptor.identifier.length == 0 || descriptor.displayName.length == 0 ||
                [ids containsObject:descriptor.identifier]) return @[];
            [ids addObject:descriptor.identifier];
            [collectors addObject:collector];
        }
        return collectors;
    } @catch (__unused NSException *exception) {
        return @[];
    }
}

BOOL FacetVirtualViewCollectorCanCollect(id<VirtualViewCollector> collector, UIView *view) {
    @try {
        return [collector canCollectView:view];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

NSArray<VirtualViewNode *> *FacetVirtualViewCollectorCollect(
    id<VirtualViewCollector> collector,
    UIView *view
) {
    @try {
        return [collector collectSubtreeForHost:view context:[VirtualViewCollectorContext new]] ?: @[];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

#endif
