#import <Foundation/Foundation.h>

#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>
#import "FacetVirtualViewCollector.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSArray<id<VirtualViewCollector>> *FacetVirtualViewCollectorFactoryCreateAll(void);
FOUNDATION_EXPORT BOOL FacetVirtualViewCollectorCanCollect(id<VirtualViewCollector> collector, UIView *view);
FOUNDATION_EXPORT NSArray<VirtualViewNode *> *_Nullable
    FacetVirtualViewCollectorCollect(id<VirtualViewCollector> collector, UIView *view);

NS_ASSUME_NONNULL_END

#endif
