#import <Foundation/Foundation.h>

// UIKit 才有走查采集器；macOS 上 `swift build` 也要编得过（两个构建都得跑）。
#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface VirtualViewCollectorDescriptor : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, assign, readonly) NSInteger priority;
- (instancetype)initWithIdentifier:(NSString *)identifier
                       displayName:(NSString *)displayName
                          priority:(NSInteger)priority NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

/** `VirtualViewNode.kind` 的取值，与快照里 `kindData.kind` 一致。 */
FOUNDATION_EXPORT NSString *const VirtualViewKindText;
FOUNDATION_EXPORT NSString *const VirtualViewKindImage;
FOUNDATION_EXPORT NSString *const VirtualViewKindControl;
FOUNDATION_EXPORT NSString *const VirtualViewKindInput;
FOUNDATION_EXPORT NSString *const VirtualViewKindContainer;

/**
 * 宿主 UIView 里一个不是 UIView 的元素（自绘内容、预渲染卡片里的图文……），由业务 VirtualViewCollector 报给 Facet，
 * 快照里成为宿主下的虚拟子节点（`virtual: true`）。
 *
 * 样式属性都可选，初始化后按需设置：采集器直接读元素的属性填（不按像素估算），与原生 View 的同名字段同口径，
 * 尺寸是 pt。读不到就留 nil，Facet 不会替它猜。
 */
@interface VirtualViewNode : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly) NSString *className;
@property (nonatomic, assign, readonly) CGRect frame;
@property (nonatomic, copy, readonly) NSArray<VirtualViewNode *> *children;
@property (nonatomic, copy, readonly, nullable) NSString *text;
@property (nonatomic, copy, readonly, nullable) NSString *accessibilityLabel;
@property (nonatomic, assign, readonly) BOOL clickable;
@property (nonatomic, assign, readonly) BOOL longClickable;
@property (nonatomic, assign, readonly) BOOL enabled;
@property (nonatomic, assign, readonly) BOOL selected;
@property (nonatomic, assign, readonly) BOOL focused;
@property (nonatomic, assign, readonly) BOOL scrollable;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *properties;
/** 元素是什么，取 VirtualViewKind* 常量；nil 时按类名推断。 */
@property (nonatomic, copy, nullable) NSString *kind;
@property (nonatomic, strong, nullable) UIColor *textColor;
/** 字号，pt。 */
@property (nonatomic, strong, nullable) NSNumber *textSize;
/** 字重，100–900。 */
@property (nonatomic, strong, nullable) NSNumber *textWeight;
@property (nonatomic, strong, nullable) UIColor *backgroundColor;
/** 圆角，pt；只在四角一致时填。 */
@property (nonatomic, strong, nullable) NSNumber *cornerRadius;
/** 图片地址（kind 是 image 时）。 */
@property (nonatomic, copy, nullable) NSString *imageURL;
/** 挂在这个元素上的关联数据：分类名 → 字段（如 `facet.design-tokens` → `{textStyle.fontSize: {token, via, soft}}`），
 *  格式与 ViewDataProvider 报给 UIView 的一样。 */
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSDictionary<NSString *, id> *> *associatedData;
- (instancetype)initWithIdentifier:(NSString *)identifier
                          className:(NSString *)className
                              frame:(CGRect)frame
                           children:(NSArray<VirtualViewNode *> *)children
                               text:(nullable NSString *)text
                 accessibilityLabel:(nullable NSString *)accessibilityLabel
                          clickable:(BOOL)clickable
                      longClickable:(BOOL)longClickable
                            enabled:(BOOL)enabled
                           selected:(BOOL)selected
                            focused:(BOOL)focused
                         scrollable:(BOOL)scrollable
                         properties:(NSDictionary<NSString *, id> *)properties NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface VirtualViewCollectorContext : NSObject
@end

/** Minimal business extension contract; Facet owns projection and snapshot lifecycle. */
@protocol VirtualViewCollector <NSObject>
@property (nonatomic, readonly) VirtualViewCollectorDescriptor *descriptor;
- (BOOL)canCollectView:(UIView *)view;
- (NSArray<VirtualViewNode *> *)collectSubtreeForHost:(UIView *)host
                                               context:(VirtualViewCollectorContext *)context;
@end

NS_ASSUME_NONNULL_END

#endif
