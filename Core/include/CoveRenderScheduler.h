#import <Foundation/Foundation.h>
#import "CoveDocument.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^CoveRenderCompletion)(NSInteger pageIndex,
                                     NSUInteger generation,
                                     CGImageRef _Nullable image,
                                     NSError * _Nullable error);

@interface CoveRenderScheduler : NSObject

@property (nonatomic, readonly) NSUInteger currentGeneration;

- (instancetype)initWithDocumentURL:(NSURL *)url
                        workerCount:(NSUInteger)workerCount;
- (instancetype)initWithDocumentURL:(NSURL *)url
                        workerCount:(NSUInteger)workerCount
                       reflowLayout:(CoveReflowLayout)layout;
- (instancetype)initWithSource:(CoveDocumentSource *)source workerCount:(NSUInteger)workerCount NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (NSUInteger)beginNewGeneration;

- (void)requestPageAtIndex:(NSInteger)index
                     scale:(CGFloat)scale
                  rotation:(NSInteger)rotation
                generation:(NSUInteger)generation
           visiblePriority:(BOOL)visiblePriority
                  distance:(NSInteger)distance
                completion:(CoveRenderCompletion)completion;

// Invalidates pending work and asks workers to exit after any in-flight MuPDF call.
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
