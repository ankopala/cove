#import "CoveDocument.h"

@interface CoveDjVuDocument : NSObject <CovePageSource>
- (nullable instancetype)initWithContentsOfURL:(nonnull NSURL *)url error:(NSError *_Nullable *_Nullable)error;
@end
