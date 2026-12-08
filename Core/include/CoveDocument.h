#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const CoveDocumentErrorDomain;

typedef NS_ERROR_ENUM(CoveDocumentErrorDomain, CoveDocumentError) {
    CoveDocumentErrorInvalidURL = 1,
    CoveDocumentErrorEngine = 2,
    CoveDocumentErrorInvalidPage = 3,
    CoveDocumentErrorInvalidRenderOptions = 4,
    CoveDocumentErrorClosed = 5,
};

@interface CoveDocument : NSObject

@property (nonatomic, readonly) NSInteger pageCount;

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                         error:(NSError **)error NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

- (CGSize)pageSizeAtIndex:(NSInteger)index
                 rotation:(NSInteger)rotation
                    error:(NSError **)error;

// Rotation is clockwise in degrees and must be a multiple of 90.
// The returned image owns its pixel memory independently of MuPDF.
- (nullable CGImageRef)renderPageAtIndex:(NSInteger)index
                                   scale:(CGFloat)scale
                                rotation:(NSInteger)rotation
                                   error:(NSError **)error CF_RETURNS_RETAINED;

- (void)close;

@end

NS_ASSUME_NONNULL_END
