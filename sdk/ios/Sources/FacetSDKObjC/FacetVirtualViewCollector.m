#import "FacetVirtualViewCollector.h"

#if __has_include(<UIKit/UIKit.h>)

@implementation VirtualViewCollectorDescriptor
- (instancetype)initWithIdentifier:(NSString *)identifier
                       displayName:(NSString *)displayName
                          priority:(NSInteger)priority {
    NSParameterAssert(identifier.length > 0);
    NSParameterAssert(displayName.length > 0);
    if (self = [super init]) {
        _identifier = [identifier copy];
        _displayName = [displayName copy];
        _priority = priority;
    }
    return self;
}
@end

NSString *const VirtualViewKindText = @"text";
NSString *const VirtualViewKindImage = @"image";
NSString *const VirtualViewKindControl = @"control";
NSString *const VirtualViewKindInput = @"input";
NSString *const VirtualViewKindContainer = @"container";

@implementation VirtualViewNode
- (instancetype)initWithIdentifier:(NSString *)identifier
                          className:(NSString *)className
                              frame:(CGRect)frame
                           children:(NSArray<VirtualViewNode *> *)children
                               text:(NSString *)text
                 accessibilityLabel:(NSString *)accessibilityLabel
                          clickable:(BOOL)clickable
                      longClickable:(BOOL)longClickable
                            enabled:(BOOL)enabled
                           selected:(BOOL)selected
                            focused:(BOOL)focused
                         scrollable:(BOOL)scrollable
                         properties:(NSDictionary<NSString *,id> *)properties {
    if (self = [super init]) {
        _identifier = [identifier copy];
        _className = [className copy];
        _frame = frame;
        _children = [children copy] ?: @[];
        _text = [text copy];
        _accessibilityLabel = [accessibilityLabel copy];
        _clickable = clickable;
        _longClickable = longClickable;
        _enabled = enabled;
        _selected = selected;
        _focused = focused;
        _scrollable = scrollable;
        _properties = [properties copy] ?: @{};
    }
    return self;
}
@end

@implementation VirtualViewCollectorContext
@end

#endif
