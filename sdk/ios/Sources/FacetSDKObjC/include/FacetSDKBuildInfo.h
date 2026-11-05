#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// SDK 包版本：CocoaPods 构建由 podspec 经 `FACET_SDK_PACKAGE_VERSION` 注入（MTL 发布为
/// `MUPP_VERSION_NAME`），SwiftPM 构建没有这条宏，返回 nil。
FOUNDATION_EXPORT NSString *_Nullable FacetSDKPackageVersion(void);

NS_ASSUME_NONNULL_END
