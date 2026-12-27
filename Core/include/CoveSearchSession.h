#import <Foundation/Foundation.h>
#import "CoveDocument.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^CoveSearchPageProgress)(NSUInteger generation,
                                       NSInteger pageIndex,
                                       NSArray<CoveSearchMatch *> *matches);
typedef void (^CoveSearchCompletion)(NSUInteger generation,
                                     NSInteger scannedPages,
                                     NSInteger matchCount,
                                     NSError * _Nullable error);

// A single sequential search worker with its own MuPDF document/context.
// Starting a new search invalidates every earlier generation.
@interface CoveSearchSession : NSObject

- (instancetype)initWithDocumentURL:(NSURL *)url;
- (instancetype)initWithDocumentURL:(NSURL *)url
                       reflowLayout:(CoveReflowLayout)layout;
- (instancetype)initWithSource:(CoveDocumentSource *)source NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (NSUInteger)searchForString:(NSString *)query
                 pageProgress:(CoveSearchPageProgress)pageProgress
                   completion:(CoveSearchCompletion)completion;

- (void)cancel;
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
