#import "FacetSDKBuildInfo.h"

NSString *FacetSDKPackageVersion(void) {
#ifdef FACET_SDK_PACKAGE_VERSION
    return @FACET_SDK_PACKAGE_VERSION;
#else
    return nil;
#endif
}
