#import "FacetPopupShieldBridge.h"
#import <TargetConditionals.h>
#import <Foundation/Foundation.h>

/**
 * 键不存在 = **放行**，必须与 Swift 侧 `ControlStores.bool(forKey:)` 同默认。
 *
 * 曾经这里返回 YES 而 Swift 返回 NO：`getPopupShield` 报「没拦截」，运行时却在拦。
 * 后果不是「配置显示错了」这么轻——权限弹窗根本不呈现，watcher 的同意类规则永远
 * 等不到目标，而 alert-policy 的冲突检测读的正是 Swift 那个值，也判不出矛盾，
 * 现场表现成「什么都没发生」且无处可查。
 *
 * 刻意放在平台分支**之外**：这是纯粹的取值规则，与是否有 UIKit 无关，放外面才能在
 * 任何平台的单测里钉住——上一次分歧正是因为它藏在 iOS-only 分支里，没有测试够得着。
 */
_Bool FacetPopupShieldStoredFlag(NSString *key) {
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    if (!value) return NO;
    if ([value respondsToSelector:@selector(boolValue)]) return [value boolValue];
    return NO;
}

#if __has_include(<UIKit/UIKit.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

/// 与 Swift 侧 `PopupShieldStore.enabledKey` 必须同名。
static NSString *const kFacetPopupShieldEnabledKey = @"com.facet.sdk.popupShield.enabled";

/// 一个开关同时管权限请求与剪贴板读取（合并前是两个正交 flag）。
static int (*gFacetOverrideCallback)(void) = NULL;
static BOOL FacetShieldIsActive(void) {
    int (*callback)(void) = __atomic_load_n(&gFacetOverrideCallback, __ATOMIC_ACQUIRE);
    int override = callback ? callback() : -1;
    return override >= 0 ? override == 1 : FacetPopupShieldStoredFlag(kFacetPopupShieldEnabledKey);
}
void FacetPopupShieldSetOverrideCallback(int (*callback)(void)) {
    __atomic_store_n(&gFacetOverrideCallback, callback, __ATOMIC_RELEASE);
}
// 计数器**不合并**：它们是诊断口径，「剪贴板被吞了几次」与「权限被拒了几次」回答的是
// 不同的问题，RequestHandler / WebSocketServer 的 before/after 探针分别用着。
static int gFacetPasteboardBlockedCount = 0;
static int gFacetPermissionDeniedCount = 0;
static NSMutableDictionary<NSString *, NSValue *> *gFacetPasteboardOriginals = nil;
static void (*gFacetInterceptCallback)(const char *) = NULL;
// planning/188 §4.4.1 #2 —— 同一套 swizzle 两用：拦截模式下 deny，放行模式下**发预告信号**。
// 这是最强的一类信号：不仅知道「要弹了」，还知道弹的是哪一类。
static void (*gFacetPermissionSignalCallback)(const char *) = NULL;

/**
 * 带 kind 而不是无参：合并成一个开关之后，用户打开它同时也关掉了剪贴板，而剪贴板被吞是
 * 完全静默的（读到 nil，没有任何异常）。toast 必须说清楚**这次被拦的是哪一类**，否则
 * 「开了开关 → 剪贴板读不到 → 无处可查」正是合并引入的新坑。
 */
static void FacetNotifyIntercept(const char *kind) {
    void (*cb)(const char *) = __atomic_load_n(&gFacetInterceptCallback, __ATOMIC_ACQUIRE);
    if (cb) cb(kind);
}

static void FacetSignalPermission(const char *kind) {
    void (*cb)(const char *) = __atomic_load_n(&gFacetPermissionSignalCallback, __ATOMIC_ACQUIRE);
    if (cb) cb(kind);
}

static IMP FacetPasteboardOrig(SEL sel) {
    NSValue *value = gFacetPasteboardOriginals[NSStringFromSelector(sel)];
    return value ? (IMP)value.pointerValue : NULL;
}

static id FacetPbIdGetter(id self, SEL _cmd) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        return nil;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    return orig ? ((id (*)(id, SEL))orig)(self, _cmd) : nil;
}

static NSInteger FacetPbIntegerGetter(id self, SEL _cmd) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        return 0;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    return orig ? ((NSInteger (*)(id, SEL))orig)(self, _cmd) : 0;
}

static BOOL FacetPbBoolGetter(id self, SEL _cmd) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        return NO;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    return orig ? ((BOOL (*)(id, SEL))orig)(self, _cmd) : NO;
}

static id FacetPbIdGetterArg(id self, SEL _cmd, id arg) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        return nil;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    return orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, arg) : nil;
}

static void FacetPbDetect2(id self, SEL _cmd, id patterns, void (^completion)(NSSet *_Nullable, NSError *_Nullable)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        if (completion) completion([NSSet set], nil);
        return;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, patterns, completion);
}

static void FacetPbDetect3(id self, SEL _cmd, id patterns, id itemSet, void (^completion)(NSArray *_Nullable, NSError *_Nullable)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        if (completion) completion(@[], nil);
        return;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    if (orig) ((void (*)(id, SEL, id, id, id))orig)(self, _cmd, patterns, itemSet, completion);
}

static void FacetPbDetectValues2(id self, SEL _cmd, id patterns, void (^completion)(NSDictionary *_Nullable, NSError *_Nullable)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPasteboardBlockedCount, 1);
        FacetNotifyIntercept("pasteboard");
        if (completion) completion(@{}, nil);
        return;
    }
    IMP orig = FacetPasteboardOrig(_cmd);
    if (orig) ((void (*)(id, SEL, id, id))orig)(self, _cmd, patterns, completion);
}

static void FacetPbInstallOne(Class cls, SEL sel, IMP replacement) {
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    NSString *key = NSStringFromSelector(sel);
    if (gFacetPasteboardOriginals[key]) return;
    IMP orig = method_setImplementation(method, replacement);
    if (orig) gFacetPasteboardOriginals[key] = [NSValue valueWithPointer:orig];
}

static void FacetInstallPasteboardSwizzlesOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFacetPasteboardOriginals = [NSMutableDictionary dictionary];
        Class cls = object_getClass([UIPasteboard generalPasteboard]) ?: UIPasteboard.class;

        for (NSString *name in @[@"string", @"strings", @"URL", @"URLs", @"image", @"images", @"color", @"colors", @"items"]) {
            FacetPbInstallOne(cls, NSSelectorFromString(name), (IMP)FacetPbIdGetter);
        }
        FacetPbInstallOne(cls, @selector(numberOfItems), (IMP)FacetPbIntegerGetter);
        for (NSString *name in @[@"hasStrings", @"hasURLs", @"hasImages", @"hasColors"]) {
            FacetPbInstallOne(cls, NSSelectorFromString(name), (IMP)FacetPbBoolGetter);
        }
        FacetPbInstallOne(cls, @selector(valueForPasteboardType:), (IMP)FacetPbIdGetterArg);
        FacetPbInstallOne(cls, @selector(dataForPasteboardType:), (IMP)FacetPbIdGetterArg);
        FacetPbInstallOne(cls, NSSelectorFromString(@"detectPatternsForPatterns:completionHandler:"), (IMP)FacetPbDetect2);
        FacetPbInstallOne(cls, NSSelectorFromString(@"detectPatternsForPatterns:inItemSet:completionHandler:"), (IMP)FacetPbDetect3);
        FacetPbInstallOne(cls, NSSelectorFromString(@"detectValuesForPatterns:completionHandler:"), (IMP)FacetPbDetectValues2);
    });
}

static void (*gFacetOrigATT)(id, SEL, void (^)(NSUInteger)) = NULL;
static void (*gFacetOrigUNNotif)(id, SEL, NSUInteger, void (^)(BOOL, NSError *)) = NULL;
static void (*gFacetOrigAVCapture)(id, SEL, id, void (^)(BOOL)) = NULL;
static void (*gFacetOrigAudioRecord)(id, SEL, void (^)(BOOL)) = NULL;
static void (*gFacetOrigPhotos)(id, SEL, void (^)(NSInteger)) = NULL;
static void (*gFacetOrigPhotosLevel)(id, SEL, NSInteger, void (^)(NSInteger)) = NULL;
static void (*gFacetOrigContacts)(id, SEL, NSInteger, void (^)(BOOL, NSError *)) = NULL;
static void (*gFacetOrigEKEntity)(id, SEL, NSInteger, void (^)(BOOL, NSError *)) = NULL;
static void (*gFacetOrigEKFull)(id, SEL, void (^)(BOOL, NSError *)) = NULL;
static void (*gFacetOrigCLWhenInUse)(id, SEL) = NULL;
static void (*gFacetOrigCLAlways)(id, SEL) = NULL;

static void FacetPmAtt(id self, SEL _cmd, void (^completion)(NSUInteger)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(3);
        return;
    }
    FacetSignalPermission("att");
    if (gFacetOrigATT) gFacetOrigATT(self, _cmd, completion);
}

static void FacetPmUN(id self, SEL _cmd, NSUInteger options, void (^completion)(BOOL, NSError *)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO, nil);
        return;
    }
    FacetSignalPermission("notifications");
    if (gFacetOrigUNNotif) gFacetOrigUNNotif(self, _cmd, options, completion);
}

static void FacetPmAVCapture(id self, SEL _cmd, id mediaType, void (^completion)(BOOL)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO);
        return;
    }
    FacetSignalPermission("camera-microphone");
    if (gFacetOrigAVCapture) gFacetOrigAVCapture(self, _cmd, mediaType, completion);
}

static void FacetPmAudioRecord(id self, SEL _cmd, void (^completion)(BOOL)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO);
        return;
    }
    FacetSignalPermission("microphone");
    if (gFacetOrigAudioRecord) gFacetOrigAudioRecord(self, _cmd, completion);
}

static void FacetPmPhotos(id self, SEL _cmd, void (^completion)(NSInteger)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(2);
        return;
    }
    FacetSignalPermission("photos");
    if (gFacetOrigPhotos) gFacetOrigPhotos(self, _cmd, completion);
}

static void FacetPmPhotosLevel(id self, SEL _cmd, NSInteger level, void (^completion)(NSInteger)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(2);
        return;
    }
    FacetSignalPermission("photos");
    if (gFacetOrigPhotosLevel) gFacetOrigPhotosLevel(self, _cmd, level, completion);
}

static void FacetPmContacts(id self, SEL _cmd, NSInteger entityType, void (^completion)(BOOL, NSError *)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO, nil);
        return;
    }
    FacetSignalPermission("contacts");
    if (gFacetOrigContacts) gFacetOrigContacts(self, _cmd, entityType, completion);
}

static void FacetPmEKEntity(id self, SEL _cmd, NSInteger entityType, void (^completion)(BOOL, NSError *)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO, nil);
        return;
    }
    FacetSignalPermission("calendar");
    if (gFacetOrigEKEntity) gFacetOrigEKEntity(self, _cmd, entityType, completion);
}

static void FacetPmEKFull(id self, SEL _cmd, void (^completion)(BOOL, NSError *)) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        if (completion) completion(NO, nil);
        return;
    }
    FacetSignalPermission("calendar");
    if (gFacetOrigEKFull) gFacetOrigEKFull(self, _cmd, completion);
}

static void FacetPmCLWhenInUse(id self, SEL _cmd) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        return;
    }
    FacetSignalPermission("location");
    if (gFacetOrigCLWhenInUse) gFacetOrigCLWhenInUse(self, _cmd);
}

static void FacetPmCLAlways(id self, SEL _cmd) {
    if (FacetShieldIsActive()) {
        __sync_add_and_fetch(&gFacetPermissionDeniedCount, 1);
        FacetNotifyIntercept("permission");
        return;
    }
    FacetSignalPermission("location");
    if (gFacetOrigCLAlways) gFacetOrigCLAlways(self, _cmd);
}

static IMP FacetInstallMethod(NSString *className, NSString *selectorName, BOOL isClassMethod, IMP replacement) {
    Class cls = NSClassFromString(className);
    if (!cls) return NULL;
    SEL sel = NSSelectorFromString(selectorName);
    Method method = isClassMethod ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!method) return NULL;
    return method_setImplementation(method, replacement);
}

static void FacetInstallPermissionSwizzlesOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gFacetOrigATT = (void *)FacetInstallMethod(@"ATTrackingManager", @"requestTrackingAuthorizationWithCompletionHandler:", YES, (IMP)FacetPmAtt);
        gFacetOrigUNNotif = (void *)FacetInstallMethod(@"UNUserNotificationCenter", @"requestAuthorizationWithOptions:completionHandler:", NO, (IMP)FacetPmUN);
        gFacetOrigAVCapture = (void *)FacetInstallMethod(@"AVCaptureDevice", @"requestAccessForMediaType:completionHandler:", YES, (IMP)FacetPmAVCapture);
        gFacetOrigAudioRecord = (void *)FacetInstallMethod(@"AVAudioSession", @"requestRecordPermission:", NO, (IMP)FacetPmAudioRecord);
        gFacetOrigPhotos = (void *)FacetInstallMethod(@"PHPhotoLibrary", @"requestAuthorization:", YES, (IMP)FacetPmPhotos);
        gFacetOrigPhotosLevel = (void *)FacetInstallMethod(@"PHPhotoLibrary", @"requestAuthorizationForAccessLevel:handler:", YES, (IMP)FacetPmPhotosLevel);
        gFacetOrigContacts = (void *)FacetInstallMethod(@"CNContactStore", @"requestAccessForEntityType:completionHandler:", NO, (IMP)FacetPmContacts);
        gFacetOrigEKEntity = (void *)FacetInstallMethod(@"EKEventStore", @"requestAccessToEntityType:completion:", NO, (IMP)FacetPmEKEntity);
        gFacetOrigEKFull = (void *)FacetInstallMethod(@"EKEventStore", @"requestFullAccessToEventsWithCompletion:", NO, (IMP)FacetPmEKFull);
        gFacetOrigCLWhenInUse = (void *)FacetInstallMethod(@"CLLocationManager", @"requestWhenInUseAuthorization", NO, (IMP)FacetPmCLWhenInUse);
        gFacetOrigCLAlways = (void *)FacetInstallMethod(@"CLLocationManager", @"requestAlwaysAuthorization", NO, (IMP)FacetPmCLAlways);
    });
}

void FacetPopupShieldApplyPersistedConfig(void) {
    // 两条 install 分支**不能跟着开关一起合并**：
    // 剪贴板 swizzle 只在拦截时有用，装了不拦纯属白搭；权限 swizzle 则是两用的——
    // 放行模式下要靠它发 188 §4.4.1 的 L1 预告信号，所以只要信号回调在场就得装。
    // A temporarily disabled override may expire back to an enabled baseline.
    BOOL needsHooks = FacetShieldIsActive() || FacetPopupShieldStoredFlag(kFacetPopupShieldEnabledKey);
    if (needsHooks) FacetInstallPasteboardSwizzlesOnce();
    if (needsHooks || __atomic_load_n(&gFacetPermissionSignalCallback, __ATOMIC_ACQUIRE)) {
        FacetInstallPermissionSwizzlesOnce();
    }
}

int FacetPopupShieldPasteboardBlockedCount(void) {
    return gFacetPasteboardBlockedCount;
}

int FacetPopupShieldPermissionDeniedCount(void) {
    return gFacetPermissionDeniedCount;
}

_Bool FacetPopupShieldActive(void) {
    return FacetShieldIsActive();
}

void FacetPopupShieldSetPermissionSignalCallback(void (*callback)(const char *)) {
    __atomic_store_n(&gFacetPermissionSignalCallback, callback, __ATOMIC_RELEASE);
}

void FacetPopupShieldSetInterceptCallback(void (*callback)(const char *)) {
    __atomic_store_n(&gFacetInterceptCallback, callback, __ATOMIC_RELEASE);
}

#else

void FacetPopupShieldSetOverrideCallback(int (*callback)(void)) {}

void FacetPopupShieldApplyPersistedConfig(void) {
}

int FacetPopupShieldPasteboardBlockedCount(void) {
    return 0;
}

int FacetPopupShieldPermissionDeniedCount(void) {
    return 0;
}

_Bool FacetPopupShieldActive(void) {
    return 0;
}

void FacetPopupShieldSetInterceptCallback(void (*callback)(const char *)) {
}

void FacetPopupShieldSetPermissionSignalCallback(void (*callback)(const char *)) {
}

#endif
