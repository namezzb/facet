#import "FacetInputInjector.h"

#if __has_include(<UIKit/UIKit.h>)

#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kFacetInputErrorDomain = @"com.facet.input";
static const NSTimeInterval kFacetDragTouchDelay = 0.01;

#ifdef __LP64__
typedef double FacetIOHIDFloat;
#else
typedef float FacetIOHIDFloat;
#endif

typedef CFTypeRef FacetIOHIDEventRef;
typedef uint32_t FacetIOOptionBits;
typedef uint32_t FacetIOHIDEventField;
typedef uint32_t FacetIOHIDDigitizerTransducerType;

#define FacetIOHIDEventFieldBase(type) ((type) << 16)
enum { kFacetIOHIDEventTypeDigitizer = 11 };

enum {
    kFacetIOHIDDigitizerTransducerTypeFinger = 2,
    kFacetIOHIDDigitizerTransducerTypeHand = 3
};

enum {
    kFacetIOHIDDigitizerEventRange = 0x00000001,
    kFacetIOHIDDigitizerEventTouch = 0x00000002,
    kFacetIOHIDDigitizerEventPosition = 0x00000004
};

enum {
    kFacetIOHIDEventFieldDigitizerIsDisplayIntegrated = FacetIOHIDEventFieldBase(kFacetIOHIDEventTypeDigitizer) + 25
};

typedef FacetIOHIDEventRef (*FacetFnIOHIDEventCreateDigitizerEvent)(
    CFAllocatorRef allocator, uint64_t timeStamp, FacetIOHIDDigitizerTransducerType type,
    uint32_t index, uint32_t identity, uint32_t eventMask, uint32_t buttonMask,
    FacetIOHIDFloat x, FacetIOHIDFloat y, FacetIOHIDFloat z,
    FacetIOHIDFloat tipPressure, FacetIOHIDFloat barrelPressure,
    Boolean range, Boolean touch, FacetIOOptionBits options);

typedef FacetIOHIDEventRef (*FacetFnIOHIDEventCreateDigitizerFingerEventWithQuality)(
    CFAllocatorRef allocator, uint64_t timeStamp,
    uint32_t index, uint32_t identity, uint32_t eventMask,
    FacetIOHIDFloat x, FacetIOHIDFloat y, FacetIOHIDFloat z,
    FacetIOHIDFloat tipPressure, FacetIOHIDFloat twist,
    FacetIOHIDFloat minorRadius, FacetIOHIDFloat majorRadius,
    FacetIOHIDFloat quality, FacetIOHIDFloat density, FacetIOHIDFloat irregularity,
    Boolean range, Boolean touch, FacetIOOptionBits options);

typedef void (*FacetFnIOHIDEventAppendEvent)(FacetIOHIDEventRef parent, FacetIOHIDEventRef child);
typedef void (*FacetFnIOHIDEventAppendEventOpts)(FacetIOHIDEventRef parent, FacetIOHIDEventRef child, FacetIOOptionBits options);
typedef void (*FacetFnIOHIDEventSetIntegerValue)(FacetIOHIDEventRef event, FacetIOHIDEventField field, int value);

static FacetFnIOHIDEventCreateDigitizerEvent gFacetIOHIDCreateDigitizer = NULL;
static FacetFnIOHIDEventCreateDigitizerFingerEventWithQuality gFacetIOHIDCreateFingerQ = NULL;
static FacetFnIOHIDEventAppendEvent gFacetIOHIDAppend = NULL;
static FacetFnIOHIDEventAppendEventOpts gFacetIOHIDAppendOpts = NULL;
static FacetFnIOHIDEventSetIntegerValue gFacetIOHIDSetInt = NULL;
static BOOL gFacetIOHIDLoadAttempted = NO;

static NSError *FacetInputError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:kFacetInputErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @""}];
}

static SEL FacetSel(NSString *name) {
    return NSSelectorFromString(name);
}

static void FacetLoadIOKit(void) {
    if (gFacetIOHIDLoadAttempted) return;
    gFacetIOHIDLoadAttempted = YES;
    void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!handle) return;
    gFacetIOHIDCreateDigitizer = (FacetFnIOHIDEventCreateDigitizerEvent)dlsym(handle, "IOHIDEventCreateDigitizerEvent");
    gFacetIOHIDCreateFingerQ = (FacetFnIOHIDEventCreateDigitizerFingerEventWithQuality)dlsym(handle, "IOHIDEventCreateDigitizerFingerEventWithQuality");
    gFacetIOHIDAppend = (FacetFnIOHIDEventAppendEvent)dlsym(handle, "IOHIDEventAppendEvent");
    gFacetIOHIDAppendOpts = (FacetFnIOHIDEventAppendEventOpts)dlsym(handle, "IOHIDEventAppendEvent");
    gFacetIOHIDSetInt = (FacetFnIOHIDEventSetIntegerValue)dlsym(handle, "IOHIDEventSetIntegerValue");
}

static FacetIOHIDEventRef FacetCreateHIDEventForTouches(NSArray<UITouch *> *touches) {
    FacetLoadIOKit();
    if (!gFacetIOHIDCreateDigitizer || !gFacetIOHIDCreateFingerQ || !gFacetIOHIDAppend) return NULL;

    // IOHIDEventCreateDigitizerEvent / …FingerEventWithQuality 的 timeStamp 形参是
    // uint64_t(mach absolute time),直接传。历史上误声明成 AbsoluteTime {hi;lo} 结构体
    // 并拆包,在小端 ARM64 按值传参会把高低 32 位对调 → 垃圾时间戳,导致 UIScrollView
    // 从事件时间戳算出的 fling 末速度恒为 0(位置不受影响,故 tap/swipe 仍工作)。
    uint64_t timeStamp = mach_absolute_time();

    FacetIOHIDEventRef handEvent = gFacetIOHIDCreateDigitizer(
        kCFAllocatorDefault,
        timeStamp,
        kFacetIOHIDDigitizerTransducerTypeHand,
        0,
        0,
        kFacetIOHIDDigitizerEventTouch,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        true,
        0);
    if (!handEvent) return NULL;
    if (gFacetIOHIDSetInt) {
        gFacetIOHIDSetInt(handEvent, kFacetIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);
    }

    NSUInteger index = 0;
    for (UITouch *touch in touches) {
        UITouchPhase phase = touch.phase;
        uint32_t eventMask = phase == UITouchPhaseMoved
            ? kFacetIOHIDDigitizerEventPosition
            : (kFacetIOHIDDigitizerEventRange | kFacetIOHIDDigitizerEventTouch);
        Boolean isTouching = (phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled) ? false : true;
        CGPoint location = [touch locationInView:touch.window];

        FacetIOHIDEventRef finger = gFacetIOHIDCreateFingerQ(
            kCFAllocatorDefault,
            timeStamp,
            (uint32_t)index + 1,
            2,
            eventMask,
            (FacetIOHIDFloat)location.x,
            (FacetIOHIDFloat)location.y,
            0.0,
            0.0,
            0.0,
            5.0,
            5.0,
            1.0,
            1.0,
            1.0,
            isTouching,
            isTouching,
            0);
        if (finger) {
            if (gFacetIOHIDSetInt) {
                gFacetIOHIDSetInt(finger, kFacetIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);
            }
            if (gFacetIOHIDAppendOpts) {
                gFacetIOHIDAppendOpts(handEvent, finger, 0);
            } else if (gFacetIOHIDAppend) {
                gFacetIOHIDAppend(handEvent, finger);
            }
            CFRelease(finger);
        }
        index += 1;
    }
    return handEvent;
}

static void FacetTouchSetWindow(UITouch *touch, UIWindow *window) {
    SEL selector = FacetSel(@"setWindow:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(touch, selector, window);
    }
}

static void FacetTouchSetTapCount(UITouch *touch, NSUInteger tapCount) {
    SEL selector = FacetSel(@"setTapCount:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(touch, selector, tapCount);
    }
}

static void FacetTouchSetIsTap(UITouch *touch, BOOL isTap) {
    SEL selector = FacetSel(@"setIsTap:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(touch, selector, isTap);
    }
}

static void FacetTouchSetPhase(UITouch *touch, UITouchPhase phase) {
    SEL selector = FacetSel(@"setPhase:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(touch, selector, (NSUInteger)phase);
    }
}

static void FacetTouchSetTimestamp(UITouch *touch, NSTimeInterval timestamp) {
    SEL selector = FacetSel(@"setTimestamp:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(touch, selector, timestamp);
    }
}

static void FacetTouchSetView(UITouch *touch, UIView *view) {
    SEL selector = FacetSel(@"setView:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(touch, selector, view);
    }
}

static void FacetTouchSetGestureView(UITouch *touch, UIView *view) {
    SEL selector = FacetSel(@"setGestureView:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(touch, selector, view);
    }
}

static void FacetTouchSetIsFirstTouchForView(UITouch *touch, BOOL isFirst) {
    SEL selector = FacetSel(@"_setIsFirstTouchForView:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(touch, selector, isFirst);
    }
}

static void FacetTouchSetLocationInWindow(UITouch *touch, CGPoint point, BOOL resetPrevious) {
    SEL selector = FacetSel(@"_setLocationInWindow:resetPrevious:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, selector, point, resetPrevious);
        return;
    }
    selector = FacetSel(@"setLocationInWindow:");
    if ([touch respondsToSelector:selector]) {
        ((void (*)(id, SEL, CGPoint))objc_msgSend)(touch, selector, point);
    }
}

static void FacetTouchSetPhaseAndUpdateTimestamp(UITouch *touch, UITouchPhase phase) {
    FacetTouchSetTimestamp(touch, NSProcessInfo.processInfo.systemUptime);
    FacetTouchSetPhase(touch, phase);
}

static void FacetTouchUpdateLocation(UITouch *touch, CGPoint pointInWindow) {
    FacetTouchSetTimestamp(touch, NSProcessInfo.processInfo.systemUptime);
    FacetTouchSetLocationInWindow(touch, pointInWindow, NO);
}

static void FacetAttachHIDEventToTouch(UITouch *touch, FacetIOHIDEventRef hidEvent) {
    SEL selector = FacetSel(@"_setHidEvent:");
    if (![touch respondsToSelector:selector]) {
        selector = FacetSel(@"_setHIDEvent:");
        if (![touch respondsToSelector:selector]) return;
    }
    ((void (*)(id, SEL, FacetIOHIDEventRef))objc_msgSend)(touch, selector, hidEvent);
}

static void FacetAttachHIDEventToEvent(UIEvent *event, FacetIOHIDEventRef hidEvent) {
    SEL selector = FacetSel(@"_setHIDEvent:");
    if (![event respondsToSelector:selector]) {
        selector = FacetSel(@"_setHidEvent:");
        if (![event respondsToSelector:selector]) return;
    }
    ((void (*)(id, SEL, FacetIOHIDEventRef))objc_msgSend)(event, selector, hidEvent);
}

static void FacetTouchAttachFreshHIDEvent(UITouch *touch) {
    FacetIOHIDEventRef event = FacetCreateHIDEventForTouches(@[touch]);
    if (!event) return;
    FacetAttachHIDEventToTouch(touch, event);
    CFRelease(event);
}

static UIEvent *FacetGetClearedTouchesEvent(void) {
    SEL touchesEventSelector = FacetSel(@"_touchesEvent");
    UIApplication *application = UIApplication.sharedApplication;
    if (![application respondsToSelector:touchesEventSelector]) return nil;
    UIEvent *event = ((id (*)(id, SEL))objc_msgSend)(application, touchesEventSelector);
    if (!event) return nil;

    SEL clearSelector = FacetSel(@"_clearTouches");
    if ([event respondsToSelector:clearSelector]) {
        ((void (*)(id, SEL))objc_msgSend)(event, clearSelector);
    }
    return event;
}

static UIView *FacetResolvePassthroughHit(UIView *initialHit, CGPoint pointInWindow, UIWindow *window) {
    UIView *hit = initialHit;
    while (hit && [NSStringFromClass([hit class]) containsString:@"Passthrough"]) {
        UIView *next = nil;
        for (UIView *subview in [hit.subviews reverseObjectEnumerator]) {
            if (subview.hidden || subview.alpha <= 0.01) continue;
            CGPoint subPoint = [subview convertPoint:pointInWindow fromView:window];
            if (![subview pointInside:subPoint withEvent:nil]) continue;
            UIView *subHit = [subview hitTest:subPoint withEvent:nil];
            if (subHit) { next = subHit; break; }
        }
        if (!next) break;
        hit = next;
    }
    return hit;
}

static UITouch *FacetMakeTouch(CGPoint pointInWindow, UIWindow *window, BOOL isTap) {
    UITouch *touch = [[UITouch alloc] init];
    if (!touch) return nil;

    FacetTouchSetWindow(touch, window);
    FacetTouchSetTapCount(touch, 1);
    FacetTouchSetLocationInWindow(touch, pointInWindow, YES);

    UIView *rawHit = [window hitTest:pointInWindow withEvent:nil] ?: window;
    UIView *hitView = FacetResolvePassthroughHit(rawHit, pointInWindow, window);
    FacetTouchSetView(touch, hitView);
    FacetTouchSetPhase(touch, UITouchPhaseBegan);
    FacetTouchSetIsFirstTouchForView(touch, YES);
    FacetTouchSetTimestamp(touch, NSProcessInfo.processInfo.systemUptime);
    FacetTouchSetGestureView(touch, hitView);
    FacetTouchSetIsTap(touch, isTap);
    FacetTouchAttachFreshHIDEvent(touch);
    return touch;
}

static UIEvent *FacetMakeEventForTouches(NSArray<UITouch *> *touches) {
    UIEvent *event = FacetGetClearedTouchesEvent();
    if (!event) return nil;

    FacetIOHIDEventRef hidEvent = FacetCreateHIDEventForTouches(touches);
    if (hidEvent) {
        FacetAttachHIDEventToEvent(event, hidEvent);
        CFRelease(hidEvent);
    }

    SEL addSelector = FacetSel(@"_addTouch:forDelayedDelivery:");
    if ([event respondsToSelector:addSelector]) {
        for (UITouch *touch in touches) {
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(event, addSelector, touch, NO);
        }
    }
    return event;
}

static void FacetSendEventForTouch(UITouch *touch) {
    UIEvent *event = FacetMakeEventForTouches(@[touch]);
    if (!event) return;
    [UIApplication.sharedApplication sendEvent:event];
}

static void FacetSpinRunLoop(NSTimeInterval seconds) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false);
}

@implementation FacetInputInjector {
    NSMutableDictionary<NSString *, UITouch *> *_activeTouches;
}

+ (instancetype)shared {
    static FacetInputInjector *sharedInstance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[self alloc] init];
    });
    return sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _activeTouches = [NSMutableDictionary new];
    }
    return self;
}

- (BOOL)tapAtPoint:(CGPoint)pointInWindow window:(UIWindow *)window error:(NSError **)error {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector tap must run on the main thread");
    if (!window) {
        if (error) *error = FacetInputError(1, @"no window");
        return NO;
    }
    UITouch *touch = FacetMakeTouch(pointInWindow, window, YES);
    if (!touch) {
        if (error) *error = FacetInputError(2, @"failed to construct touch");
        return NO;
    }

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseBegan);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseEnded);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    return YES;
}

- (BOOL)doubleTapAtPoint:(CGPoint)pointInWindow
              intervalMs:(NSInteger)intervalMs
                  window:(UIWindow *)window
                   error:(NSError **)error {
    NSError *firstError = nil;
    if (![self tapAtPoint:pointInWindow window:window error:&firstError]) {
        if (error) *error = firstError;
        return NO;
    }
    NSInteger interval = MAX(20, MIN(240, intervalMs > 0 ? intervalMs : 80));
    FacetSpinRunLoop(interval / 1000.0);
    return [self tapAtPoint:pointInWindow window:window error:error];
}

- (BOOL)longPressAtPoint:(CGPoint)pointInWindow
              durationMs:(NSInteger)durationMs
                  window:(UIWindow *)window
                   error:(NSError **)error {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector longPress must run on the main thread");
    if (!window) {
        if (error) *error = FacetInputError(1, @"no window");
        return NO;
    }
    NSInteger duration = MAX(50, MIN(8000, durationMs > 0 ? durationMs : 600));
    NSTimeInterval durationSeconds = duration / 1000.0;
    UITouch *touch = FacetMakeTouch(pointInWindow, window, NO);
    if (!touch) {
        if (error) *error = FacetInputError(2, @"failed to construct touch");
        return NO;
    }

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseBegan);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    FacetSpinRunLoop(kFacetDragTouchDelay);

    for (NSTimeInterval spent = kFacetDragTouchDelay; spent < durationSeconds; spent += kFacetDragTouchDelay) {
        FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseStationary);
        FacetTouchAttachFreshHIDEvent(touch);
        FacetSendEventForTouch(touch);
        FacetSpinRunLoop(kFacetDragTouchDelay);
    }

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseEnded);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    return YES;
}

- (BOOL)swipeFrom:(CGPoint)fromPoint
               to:(CGPoint)toPoint
       durationMs:(NSInteger)durationMs
            steps:(NSInteger)steps
      holdAtEndMs:(NSInteger)holdAtEndMs
           window:(UIWindow *)window
            error:(NSError **)error {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector swipe must run on the main thread");
    if (!window) {
        if (error) *error = FacetInputError(1, @"no window");
        return NO;
    }
    NSInteger duration = MAX(50, MIN(5000, durationMs > 0 ? durationMs : 250));
    NSInteger stepCount = MAX(2, MIN(240, steps > 0 ? steps : (NSInteger)ceil(duration / 16.0)));
    NSInteger holdMs = MAX(0, MIN(3000, holdAtEndMs));
    UITouch *touch = FacetMakeTouch(fromPoint, window, NO);
    if (!touch) {
        if (error) *error = FacetInputError(2, @"failed to construct touch");
        return NO;
    }

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseBegan);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    FacetSpinRunLoop(kFacetDragTouchDelay);

    for (NSInteger index = 1; index <= stepCount; index += 1) {
        double progress = (double)index / (double)stepCount;
        CGPoint point = CGPointMake(
            fromPoint.x + (toPoint.x - fromPoint.x) * progress,
            fromPoint.y + (toPoint.y - fromPoint.y) * progress);
        FacetTouchUpdateLocation(touch, point);
        FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseMoved);
        FacetTouchAttachFreshHIDEvent(touch);
        FacetSendEventForTouch(touch);
        FacetSpinRunLoop(MAX(kFacetDragTouchDelay, (duration / 1000.0) / (double)stepCount));
    }

    if (holdMs > 0) {
        NSTimeInterval holdSeconds = holdMs / 1000.0;
        for (NSTimeInterval spent = 0; spent < holdSeconds; spent += kFacetDragTouchDelay) {
            FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseStationary);
            FacetTouchAttachFreshHIDEvent(touch);
            FacetSendEventForTouch(touch);
            FacetSpinRunLoop(kFacetDragTouchDelay);
        }
    }

    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseEnded);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    return YES;
}

- (BOOL)streamTouchBeganAtPoint:(CGPoint)pointInWindow
                        touchId:(NSString *)touchId
                         window:(UIWindow *)window
                          error:(NSError **)error {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector streamTouchBegan must run on the main thread");
    if (!window) {
        if (error) *error = FacetInputError(1, @"no window");
        return NO;
    }
    if (touchId.length == 0) {
        if (error) *error = FacetInputError(3, @"empty touchId");
        return NO;
    }
    UITouch *touch = FacetMakeTouch(pointInWindow, window, NO);
    if (!touch) {
        if (error) *error = FacetInputError(2, @"failed to construct touch");
        return NO;
    }
    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseBegan);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    _activeTouches[touchId] = touch;
    return YES;
}

- (void)streamTouchMovedToPoint:(CGPoint)pointInWindow touchId:(NSString *)touchId {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector streamTouchMoved must run on the main thread");
    UITouch *touch = _activeTouches[touchId];
    if (!touch) return;
    FacetTouchUpdateLocation(touch, pointInWindow);
    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseMoved);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
}

- (void)streamTouchEndedAtPoint:(CGPoint)pointInWindow touchId:(NSString *)touchId {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector streamTouchEnded must run on the main thread");
    UITouch *touch = _activeTouches[touchId];
    if (!touch) return;
    FacetTouchUpdateLocation(touch, pointInWindow);
    FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseEnded);
    FacetTouchAttachFreshHIDEvent(touch);
    FacetSendEventForTouch(touch);
    [_activeTouches removeObjectForKey:touchId];
}

- (void)cancelAllStreamingTouches {
    NSAssert(NSThread.isMainThread, @"FacetInputInjector cancelAll must run on the main thread");
    for (NSString *touchId in _activeTouches.allKeys) {
        UITouch *touch = _activeTouches[touchId];
        FacetTouchSetPhaseAndUpdateTimestamp(touch, UITouchPhaseCancelled);
        FacetTouchAttachFreshHIDEvent(touch);
        FacetSendEventForTouch(touch);
    }
    [_activeTouches removeAllObjects];
}

@end

int32_t FacetInputTapAtPoint(CGFloat x, CGFloat y, UIWindow *window) {
    NSError *error = nil;
    return [[FacetInputInjector shared] tapAtPoint:CGPointMake(x, y) window:window error:&error] ? 1 : 0;
}

int32_t FacetInputDoubleTapAtPoint(CGFloat x, CGFloat y, int32_t intervalMs, UIWindow *window) {
    NSError *error = nil;
    return [[FacetInputInjector shared] doubleTapAtPoint:CGPointMake(x, y)
                                               intervalMs:(NSInteger)intervalMs
                                                   window:window
                                                    error:&error] ? 1 : 0;
}

int32_t FacetInputLongPressAtPoint(CGFloat x, CGFloat y, int32_t durationMs, UIWindow *window) {
    NSError *error = nil;
    return [[FacetInputInjector shared] longPressAtPoint:CGPointMake(x, y)
                                               durationMs:(NSInteger)durationMs
                                                   window:window
                                                    error:&error] ? 1 : 0;
}

int32_t FacetInputSwipe(CGFloat fromX,
                         CGFloat fromY,
                         CGFloat toX,
                         CGFloat toY,
                         int32_t durationMs,
                         int32_t steps,
                         int32_t holdAtEndMs,
                         UIWindow *window) {
    NSError *error = nil;
    return [[FacetInputInjector shared] swipeFrom:CGPointMake(fromX, fromY)
                                                to:CGPointMake(toX, toY)
                                        durationMs:(NSInteger)durationMs
                                             steps:(NSInteger)steps
                                       holdAtEndMs:(NSInteger)holdAtEndMs
                                            window:window
                                             error:&error] ? 1 : 0;
}

int32_t FacetInputStreamTouchBegan(CGFloat x, CGFloat y, NSString *touchId, UIWindow *window) {
    NSError *error = nil;
    return [[FacetInputInjector shared] streamTouchBeganAtPoint:CGPointMake(x, y)
                                                         touchId:touchId
                                                          window:window
                                                           error:&error] ? 1 : 0;
}

int32_t FacetInputStreamTouchMoved(CGFloat x, CGFloat y, NSString *touchId) {
    [[FacetInputInjector shared] streamTouchMovedToPoint:CGPointMake(x, y) touchId:touchId];
    return 1;
}

int32_t FacetInputStreamTouchEnded(CGFloat x, CGFloat y, NSString *touchId) {
    [[FacetInputInjector shared] streamTouchEndedAtPoint:CGPointMake(x, y) touchId:touchId];
    return 1;
}

void FacetInputCancelAllStreamingTouches(void) {
    [[FacetInputInjector shared] cancelAllStreamingTouches];
}

#endif
