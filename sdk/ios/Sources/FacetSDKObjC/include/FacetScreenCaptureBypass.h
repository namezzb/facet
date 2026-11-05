#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 安装两代 iOS 录屏状态 getter 的一次性代理；安装本身不改变返回值。
void FacetScreenCaptureBypassInstall(void);
/// 开启时把宿主读到的 capture state 遮蔽为「未录屏」；关闭后立即恢复系统原值。
void FacetScreenCaptureBypassSetEnabled(BOOL enabled);
BOOL FacetScreenCaptureBypassIsEnabled(void);

/// 测试/诊断入口：使用当前 bypass 状态过滤两代系统返回值。
BOOL FacetScreenCaptureBypassFilterCapturedValue(BOOL originalValue);
NSInteger FacetScreenCaptureBypassFilterSceneCaptureState(NSInteger originalValue);

NS_ASSUME_NONNULL_END
