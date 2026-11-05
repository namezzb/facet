#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Calls [provider associatedDataForView:view] inside @try/@catch.
/// Returns the NSArray result, or nil if an NSException was thrown.
NSArray * _Nullable CWCallProviderSafely(id provider, id view);

/// Safely extract text from a view that is NOT a standard UILabel/UITextField/UITextView
/// by probing known text selectors (text, attributedText, attributedString, string)
/// inside @try/@catch.  Returns the best plain-text candidate, or nil.
NSString * _Nullable CWExtractTextSafely(id view);

/// Text style of a view that is NOT a standard UILabel/UITextField/UITextView but renders text itself
/// (YYLabel and similar), probed by duck typing inside @try/@catch. Keys, each present only when found:
/// - "font" (UIFont) and "color" (UIColor): the first run of `attributedText`, else the `font` / `textColor` properties;
/// - "paragraph" (NSParagraphStyle): the first run's paragraph style;
/// - "numberOfLines", "textAlignment" (NSNumber): KVC on the view;
/// - "lineCount", "truncated" (NSNumber) and "textRect" (NSValue CGRect in the view's coordinates):
///   from a `textLayout` object exposing `rowCount` / `truncatedLine` / `textBoundingRect` (YYTextLayout),
///   plus "textBoundingSize" (NSValue CGSize) and "verticalAlignment" (NSNumber, YYLabel's textVerticalAlignment)
///   to place that rect inside the view.
/// Returns nil when nothing was found.
NSDictionary<NSString *, id> * _Nullable CWExtractTextStyleSafely(id view);

NS_ASSUME_NONNULL_END

#if __has_include(<UIKit/UIKit.h>)
#import <UIKit/UIKit.h>
/// Wraps -[UILabel textRectForBounds:limitedToNumberOfLines:] in @try/@catch.
/// Returns YES on success (outRect filled), NO if an NSException was thrown.
BOOL CWTextRectSafely(UILabel * _Nonnull label, CGRect bounds, NSInteger numberOfLines, CGRect * _Nonnull outRect);
/// Wraps -[UILabel sizeThatFits:] in @try/@catch.
/// Returns YES on success (outSize filled), NO if an NSException was thrown.
BOOL CWSizeThatFitsSafely(UILabel * _Nonnull label, CGSize size, CGSize * _Nonnull outSize);
#endif
