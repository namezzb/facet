#import "FacetSampleBufferCapture.h"

#if __has_include(<UIKit/UIKit.h>) && __has_include(<AVFoundation/AVFoundation.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static IMP FacetOriginalEnqueueSampleBufferIMP = NULL;
static const void *FacetSampleBufferBoxKey = &FacetSampleBufferBoxKey;
static const void *FacetOriginalContentsKey = &FacetOriginalContentsKey;
static const void *FacetOriginalContentsGravityKey = &FacetOriginalContentsGravityKey;

@interface FacetSampleBufferBox : NSObject
- (instancetype)initWithSampleBuffer:(CMSampleBufferRef)sampleBuffer;
- (CMSampleBufferRef _Nullable)copySampleBuffer CF_RETURNS_RETAINED;
@end

@implementation FacetSampleBufferBox {
    CMSampleBufferRef _sampleBuffer;
}

- (instancetype)initWithSampleBuffer:(CMSampleBufferRef)sampleBuffer {
    self = [super init];
    if (self && sampleBuffer) {
        _sampleBuffer = (CMSampleBufferRef)CFRetain(sampleBuffer);
    }
    return self;
}

- (void)dealloc {
    if (_sampleBuffer) {
        CFRelease(_sampleBuffer);
        _sampleBuffer = NULL;
    }
}

- (CMSampleBufferRef _Nullable)copySampleBuffer {
    if (!_sampleBuffer) return NULL;
    return (CMSampleBufferRef)CFRetain(_sampleBuffer);
}

@end

static CIContext *FacetSharedCIContext(void) {
    static CIContext *context;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        context = [CIContext contextWithOptions:nil];
    });
    return context;
}

static CGImageRef _Nullable FacetCopyCGImageFromImageBuffer(CVImageBufferRef imageBuffer) CF_RETURNS_RETAINED {
    if (!imageBuffer) return NULL;
    CIImage *image = [CIImage imageWithCVImageBuffer:imageBuffer];
    if (!image) return NULL;
    return [FacetSharedCIContext() createCGImage:image fromRect:image.extent];
}

static CMSampleBufferRef _Nullable FacetCopyLastSampleBufferForLayer(AVSampleBufferDisplayLayer *layer) CF_RETURNS_RETAINED {
    FacetSampleBufferBox *box = objc_getAssociatedObject(layer, FacetSampleBufferBoxKey);
    return [box copySampleBuffer];
}

static void FacetSwizzledEnqueueSampleBuffer(AVSampleBufferDisplayLayer *self, SEL _cmd, CMSampleBufferRef sampleBuffer) {
    if (sampleBuffer) {
        FacetSampleBufferBox *box = [[FacetSampleBufferBox alloc] initWithSampleBuffer:sampleBuffer];
        objc_setAssociatedObject(self, FacetSampleBufferBoxKey, box, OBJC_ASSOCIATION_RETAIN);
    }
    if (FacetOriginalEnqueueSampleBufferIMP) {
        ((void (*)(id, SEL, CMSampleBufferRef))FacetOriginalEnqueueSampleBufferIMP)(self, _cmd, sampleBuffer);
    }
}

static void FacetCollectSampleBufferLayers(CALayer *layer, NSMutableArray<AVSampleBufferDisplayLayer *> *result) {
    if ([layer isKindOfClass:AVSampleBufferDisplayLayer.class]) {
        [result addObject:(AVSampleBufferDisplayLayer *)layer];
    }
    for (CALayer *sublayer in layer.sublayers ?: @[]) {
        FacetCollectSampleBufferLayers(sublayer, result);
    }
}

/// 图层在 root 坐标系里是否还有可见的一块。
///
/// 与 Swift 侧 `LayerVisibility.visibleRect(of:in:)` 是同一条判据，两边必须一致改
/// —— 只改一边会变成「AVPlayerLayer 不再拖慢采集，AVSampleBufferDisplayLayer 仍然拖」
/// 这种按播放器实现而异的怪行为。判据本身的理由见那边的注释。
static BOOL FacetLayerIntersectsVisibleArea(CALayer *layer, CALayer *root) {
    CGRect bounds = layer.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return NO;

    CGRect rect = [layer convertRect:bounds toLayer:root];
    BOOL reachedRoot = (layer == root);
    for (CALayer *ancestor = layer.superlayer; ancestor != nil; ancestor = ancestor.superlayer) {
        if (ancestor == root) { reachedRoot = YES; break; }
        if (ancestor.masksToBounds) {
            rect = CGRectIntersection(rect, [ancestor convertRect:ancestor.bounds toLayer:root]);
            if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) return NO;
        }
    }
    if (!reachedRoot) return NO;

    CGRect clipped = CGRectIntersection(rect, root.bounds);
    return !CGRectIsEmpty(clipped);
}

static NSString *FacetContentsGravityForVideoGravity(AVLayerVideoGravity videoGravity) {
    if ([videoGravity isEqualToString:AVLayerVideoGravityResize]) return kCAGravityResize;
    if ([videoGravity isEqualToString:AVLayerVideoGravityResizeAspectFill]) return kCAGravityResizeAspectFill;
    return kCAGravityResizeAspect;
}

void FacetSampleBufferCaptureInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method method = class_getInstanceMethod(AVSampleBufferDisplayLayer.class, @selector(enqueueSampleBuffer:));
        if (!method) return;
        FacetOriginalEnqueueSampleBufferIMP = method_setImplementation(method, (IMP)FacetSwizzledEnqueueSampleBuffer);
    });
}

NSArray<CALayer *> *FacetSampleBufferCaptureApplyLastFrame(UIWindow *window) {
    FacetSampleBufferCaptureInstall();
    if (!window) return @[];

    NSMutableArray<AVSampleBufferDisplayLayer *> *layers = [NSMutableArray array];
    FacetCollectSampleBufferLayers(window.layer, layers);
    if (layers.count == 0) return @[];

    NSMutableArray<CALayer *> *patched = [NSMutableArray array];
    for (AVSampleBufferDisplayLayer *layer in layers) {
        // 可见性先判：不可见的图层 patch 了也画不出来，却会让调用方以为「这一帧有视频」
        // 而把采集降到 5fps。几何判定远比拷贝 sample buffer 便宜，排在它前面。
        if (!FacetLayerIntersectsVisibleArea(layer, window.layer)) continue;

        CMSampleBufferRef sampleBuffer = FacetCopyLastSampleBufferForLayer(layer);
        if (!sampleBuffer) continue;

        CVImageBufferRef imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
        CGImageRef cgImage = FacetCopyCGImageFromImageBuffer(imageBuffer);
        CFRelease(sampleBuffer);
        if (!cgImage) continue;

        id previousContents = layer.contents ?: (id)NSNull.null;
        objc_setAssociatedObject(layer, FacetOriginalContentsKey, previousContents, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(layer, FacetOriginalContentsGravityKey, layer.contentsGravity ?: kCAGravityResize, OBJC_ASSOCIATION_COPY_NONATOMIC);

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.contents = (__bridge id)cgImage;
        layer.contentsGravity = FacetContentsGravityForVideoGravity(layer.videoGravity);
        [CATransaction commit];

        [patched addObject:layer];
        CGImageRelease(cgImage);
    }
    return patched;
}

void FacetSampleBufferCaptureRestoreLayers(NSArray<CALayer *> *layers) {
    if (layers.count == 0) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in layers) {
        id previousContents = objc_getAssociatedObject(layer, FacetOriginalContentsKey);
        if (previousContents) {
            layer.contents = (previousContents == NSNull.null) ? nil : previousContents;
            objc_setAssociatedObject(layer, FacetOriginalContentsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        NSString *previousGravity = objc_getAssociatedObject(layer, FacetOriginalContentsGravityKey);
        if (previousGravity) {
            layer.contentsGravity = previousGravity;
            objc_setAssociatedObject(layer, FacetOriginalContentsGravityKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
    }
    [CATransaction commit];
}

#else

void FacetSampleBufferCaptureInstall(void) {
}

NSArray *FacetSampleBufferCaptureApplyLastFrame(id window) {
    return @[];
}

void FacetSampleBufferCaptureRestoreLayers(NSArray *layers) {
}

#endif
