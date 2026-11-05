#import <Foundation/Foundation.h>

#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface FacetInputInjector : NSObject

+ (instancetype)shared;

- (BOOL)tapAtPoint:(CGPoint)pointInWindow
            window:(UIWindow *)window
             error:(NSError *_Nullable *_Nullable)error;

- (BOOL)doubleTapAtPoint:(CGPoint)pointInWindow
              intervalMs:(NSInteger)intervalMs
                  window:(UIWindow *)window
                   error:(NSError *_Nullable *_Nullable)error;

- (BOOL)longPressAtPoint:(CGPoint)pointInWindow
              durationMs:(NSInteger)durationMs
                  window:(UIWindow *)window
                   error:(NSError *_Nullable *_Nullable)error;

- (BOOL)swipeFrom:(CGPoint)fromPoint
               to:(CGPoint)toPoint
       durationMs:(NSInteger)durationMs
            steps:(NSInteger)steps
      holdAtEndMs:(NSInteger)holdAtEndMs
           window:(UIWindow *)window
            error:(NSError *_Nullable *_Nullable)error;

- (BOOL)streamTouchBeganAtPoint:(CGPoint)pointInWindow
                        touchId:(NSString *)touchId
                         window:(UIWindow *)window
                          error:(NSError *_Nullable *_Nullable)error;

- (void)streamTouchMovedToPoint:(CGPoint)pointInWindow touchId:(NSString *)touchId;

- (void)streamTouchEndedAtPoint:(CGPoint)pointInWindow touchId:(NSString *)touchId;

- (void)cancelAllStreamingTouches;

@end

NS_ASSUME_NONNULL_END

#endif
