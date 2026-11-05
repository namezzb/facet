#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void FacetPopupShieldApplyPersistedConfig(void);
/// -1 means baseline, 0/1 is a non-persistent override, evaluated on each interception.
void FacetPopupShieldSetOverrideCallback(int (*_Nullable callback)(void));
/// 计数器不合并：两类拦截回答的是不同的诊断问题，探针分别用着。
int FacetPopupShieldPasteboardBlockedCount(void);
int FacetPopupShieldPermissionDeniedCount(void);
/** 解释一个持久化开关：键不存在 = 放行。与 Swift 侧同默认，见 .m 的说明。 */
_Bool FacetPopupShieldStoredFlag(NSString *key);
/**
 * 当前**运行时**是否真的在拦（有效临时覆盖或持久化基线），供诊断与跨语言一致性测试。
 * 与 Swift 侧 `PopupShieldStore.get().enabled` 必须一致——两边各自解释 UserDefaults
 * 曾经分歧过：接口报「没拦截」而运行时在拦，权限弹窗根本不呈现。
 */
_Bool FacetPopupShieldActive(void);
/// 拦截回调。参数是被拦的类别（permission / pasteboard），toast 据此说清是哪一类。
void FacetPopupShieldSetInterceptCallback(void (*_Nullable callback)(const char *));
/// planning/188 §4.4.1 #2 —— 放行模式下的权限弹窗**预告信号**（同一套 swizzle 两用）。
/// 参数是权限类别（att / location / camera-microphone / …）。
void FacetPopupShieldSetPermissionSignalCallback(void (*_Nullable callback)(const char *));

NS_ASSUME_NONNULL_END
