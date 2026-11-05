#import "FacetProviderTrampoline.h"
#import <TargetConditionals.h>

#if __has_include(<UIKit/UIKit.h>) && (TARGET_OS_IOS || TARGET_OS_TV || TARGET_OS_SIMULATOR)
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>

NSArray * _Nullable CWCallProviderSafely(id provider, id view) {
    @try {
        SEL sel = @selector(associatedDataFor:);
        if (![provider respondsToSelector:sel]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id result = [provider performSelector:sel withObject:view];
#pragma clang diagnostic pop
        if ([result isKindOfClass:[NSArray class]]) {
            return (NSArray *)result;
        }
        return nil;
    } @catch (NSException *exception) {
        NSLog(@"[FacetSDK][ProviderTrampoline] NSException caught from provider %@: %@ — %@",
              NSStringFromClass([provider class]),
              exception.name,
              exception.reason ?: @"(no reason)");
        return nil;
    }
}

static NSString * _Nullable CWPlainText(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)value;
        return s.length > 0 ? s : nil;
    }
    if ([value isKindOfClass:[NSAttributedString class]]) {
        NSString *s = [(NSAttributedString *)value string];
        return s.length > 0 ? s : nil;
    }
    return nil;
}

NSString * _Nullable CWExtractTextSafely(id view) {
    if (!view) return nil;
    // Skip standard UIKit text classes — the SDK already handles them.
    if ([view isKindOfClass:[UILabel class]] ||
        [view isKindOfClass:[UITextField class]] ||
        [view isKindOfClass:[UITextView class]]) {
        return nil;
    }

    static SEL selectors[4];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        selectors[0] = @selector(text);
        selectors[1] = @selector(attributedText);
        selectors[2] = NSSelectorFromString(@"attributedString");
        selectors[3] = NSSelectorFromString(@"string");
    });

    @try {
        for (int i = 0; i < 4; i++) {
            if (![view respondsToSelector:selectors[i]]) continue;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            id result = [view performSelector:selectors[i]];
#pragma clang diagnostic pop
            NSString *text = CWPlainText(result);
            if (text) return text;
        }
    } @catch (NSException *exception) {
        NSLog(@"[FacetSDK][ExtractText] NSException from %@: %@ — %@",
              NSStringFromClass([view class]),
              exception.name,
              exception.reason ?: @"(no reason)");
    }
    return nil;
}

static id _Nullable CWValueIfResponds(id object, NSString *key) {
    if (![object respondsToSelector:NSSelectorFromString(key)]) return nil;
    return [object valueForKey:key];
}

/// UIColor, or a CGColor stored under CoreText's key (YYText writes both).
static UIColor * _Nullable CWColorValue(id value) {
    if ([value isKindOfClass:[UIColor class]]) return value;
    if (value && CFGetTypeID((__bridge CFTypeRef)value) == CGColorGetTypeID()) {
        return [UIColor colorWithCGColor:(__bridge CGColorRef)value];
    }
    return nil;
}

/// UIFont, or a CTFont (toll-free bridged).
static UIFont * _Nullable CWFontValue(id value) {
    if ([value isKindOfClass:[UIFont class]]) return value;
    if (value && CFGetTypeID((__bridge CFTypeRef)value) == CTFontGetTypeID()) {
        return (__bridge UIFont *)(__bridge CTFontRef)value;
    }
    return nil;
}

NSDictionary<NSString *, id> * _Nullable CWExtractTextStyleSafely(id view) {
    if (!view) return nil;
    if ([view isKindOfClass:[UILabel class]] ||
        [view isKindOfClass:[UITextField class]] ||
        [view isKindOfClass:[UITextView class]]) {
        return nil;
    }
    NSMutableDictionary<NSString *, id> *out = [NSMutableDictionary dictionary];
    @try {
        id attributed = CWValueIfResponds(view, @"attributedText");
        if ([attributed isKindOfClass:[NSAttributedString class]] && [(NSAttributedString *)attributed length] > 0) {
            NSDictionary *attrs = [(NSAttributedString *)attributed attributesAtIndex:0 effectiveRange:NULL];
            UIFont *font = CWFontValue(attrs[NSFontAttributeName]);
            UIColor *color = CWColorValue(attrs[NSForegroundColorAttributeName]) ?: CWColorValue(attrs[(__bridge NSString *)kCTForegroundColorAttributeName]);
            if (font) out[@"font"] = font;
            if (color) out[@"color"] = color;
            if ([attrs[NSParagraphStyleAttributeName] isKindOfClass:[NSParagraphStyle class]]) out[@"paragraph"] = attrs[NSParagraphStyleAttributeName];
        }
        if (!out[@"font"]) {
            UIFont *font = CWFontValue(CWValueIfResponds(view, @"font"));
            if (font) out[@"font"] = font;
        }
        if (!out[@"color"]) {
            UIColor *color = CWColorValue(CWValueIfResponds(view, @"textColor"));
            if (color) out[@"color"] = color;
        }
        if (!out[@"font"] && !out[@"color"]) return nil;

        id lines = CWValueIfResponds(view, @"numberOfLines");
        if ([lines isKindOfClass:[NSNumber class]]) out[@"numberOfLines"] = lines;
        id alignment = CWValueIfResponds(view, @"textAlignment");
        if ([alignment isKindOfClass:[NSNumber class]]) out[@"textAlignment"] = alignment;

        id layout = CWValueIfResponds(view, @"textLayout");
        id rows = layout ? CWValueIfResponds(layout, @"rowCount") : nil;
        // 还没排版（0 行）时行数、截断与文字区域都不可信，不报
        if ([rows isKindOfClass:[NSNumber class]] && [(NSNumber *)rows integerValue] > 0) {
            out[@"lineCount"] = rows;
            if ([layout respondsToSelector:NSSelectorFromString(@"truncatedLine")]) {
                out[@"truncated"] = @([layout valueForKey:@"truncatedLine"] != nil);
            }
            id rect = CWValueIfResponds(layout, @"textBoundingRect");
            if ([rect isKindOfClass:[NSValue class]]) out[@"textRect"] = rect;
            id size = CWValueIfResponds(layout, @"textBoundingSize");
            if ([size isKindOfClass:[NSValue class]]) out[@"textBoundingSize"] = size;
        }
        // YYLabel 按 textVerticalAlignment 把排版结果放进自己的 bounds（0 上 / 1 中 / 2 下）
        id vertical = CWValueIfResponds(view, @"textVerticalAlignment");
        if ([vertical isKindOfClass:[NSNumber class]]) out[@"verticalAlignment"] = vertical;
    } @catch (NSException *exception) {
        NSLog(@"[FacetSDK][ExtractTextStyle] NSException from %@: %@ — %@",
              NSStringFromClass([view class]),
              exception.name,
              exception.reason ?: @"(no reason)");
        return out.count ? out : nil;
    }
    return out;
}

BOOL CWTextRectSafely(UILabel *label, CGRect bounds, NSInteger numberOfLines, CGRect *outRect) {
    @try {
        *outRect = [label textRectForBounds:bounds limitedToNumberOfLines:numberOfLines];
        return YES;
    } @catch (NSException *exception) {
        NSLog(@"[FacetSDK][TextRect] NSException from %@: %@ — %@",
              NSStringFromClass([label class]),
              exception.name,
              exception.reason ?: @"(no reason)");
        return NO;
    }
}

BOOL CWSizeThatFitsSafely(UILabel *label, CGSize size, CGSize *outSize) {
    @try {
        *outSize = [label sizeThatFits:size];
        return YES;
    } @catch (NSException *exception) {
        NSLog(@"[FacetSDK][SizeThatFits] NSException from %@: %@ — %@",
              NSStringFromClass([label class]),
              exception.name,
              exception.reason ?: @"(no reason)");
        return NO;
    }
}

#else

NSArray * _Nullable CWCallProviderSafely(id provider, id view) {
    return nil;
}

NSString * _Nullable CWExtractTextSafely(id view) {
    return nil;
}

NSDictionary<NSString *, id> * _Nullable CWExtractTextStyleSafely(id view) {
    return nil;
}

#endif
