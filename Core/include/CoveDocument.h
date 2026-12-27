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
    CoveDocumentErrorInvalidQuery = 6,
    CoveDocumentErrorInvalidSelection = 7,
};

// MuPDF text coordinates use a top-left origin. A match can contain multiple
// quads when one search hit wraps across lines.
@interface CoveSearchQuad : NSObject
@property (nonatomic, readonly) CGPoint upperLeft;
@property (nonatomic, readonly) CGPoint upperRight;
@property (nonatomic, readonly) CGPoint lowerLeft;
@property (nonatomic, readonly) CGPoint lowerRight;
- (instancetype)initWithUpperLeft:(CGPoint)upperLeft
                       upperRight:(CGPoint)upperRight
                         lowerLeft:(CGPoint)lowerLeft
                        lowerRight:(CGPoint)lowerRight NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface CoveSearchMatch : NSObject
@property (nonatomic, readonly) NSInteger pageIndex;
@property (nonatomic, readonly) CGRect pageBounds;
@property (nonatomic, readonly, copy) NSArray<CoveSearchQuad *> *quads;
- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                            quads:(NSArray<CoveSearchQuad *> *)quads NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface CoveLinkDestination : NSObject
@property (nonatomic, readonly) NSInteger pageIndex;
@property (nonatomic, readonly) CGPoint point;
@property (nonatomic, readonly) BOOL hasPosition;
@property (nonatomic, readonly, getter=isExternal) BOOL external;
- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                            point:(CGPoint)point
                      hasPosition:(BOOL)hasPosition
                         external:(BOOL)external NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface CoveOutlineItem : NSObject
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *uri;
@property (nonatomic, readonly) NSInteger pageIndex;
@property (nonatomic, readonly, getter=isOpen) BOOL open;
@property (nonatomic, readonly, copy) NSArray<CoveOutlineItem *> *children;
- (instancetype)initWithTitle:(NSString *)title
                          uri:(NSString *)uri
                    pageIndex:(NSInteger)pageIndex
                         open:(BOOL)open
                     children:(NSArray<CoveOutlineItem *> *)children NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface CovePageLink : NSObject
@property (nonatomic, readonly) NSInteger pageIndex;
@property (nonatomic, readonly) CGRect pageBounds;
@property (nonatomic, readonly) CGRect bounds;
@property (nonatomic, readonly, copy) NSString *uri;
@property (nonatomic, readonly, getter=isExternal) BOOL external;
- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                           bounds:(CGRect)bounds
                              uri:(NSString *)uri
                         external:(BOOL)external NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface CoveTextSelection : NSObject
@property (nonatomic, readonly) NSInteger pageIndex;
@property (nonatomic, readonly) CGRect pageBounds;
@property (nonatomic, readonly) CGPoint startPoint;
@property (nonatomic, readonly) CGPoint endPoint;
@property (nonatomic, readonly, copy) NSArray<CoveSearchQuad *> *quads;
@property (nonatomic, readonly, copy) NSString *text;
- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                       startPoint:(CGPoint)startPoint
                         endPoint:(CGPoint)endPoint
                            quads:(NSArray<CoveSearchQuad *> *)quads
                             text:(NSString *)text NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@protocol CovePageSource <NSObject>
@property (nonatomic, readonly) NSInteger pageCount;
- (CGSize)pageSizeAtIndex:(NSInteger)index
                 rotation:(NSInteger)rotation
                    error:(NSError **)error;

// Rotation is clockwise in degrees and must be a multiple of 90.
// The returned image owns its pixel memory independently of the decoder.
- (nullable CGImageRef)renderPageAtIndex:(NSInteger)index
                                   scale:(CGFloat)scale
                                rotation:(NSInteger)rotation
                                   error:(NSError **)error CF_RETURNS_RETAINED;

- (void)close;
@end

// A negative chapter denotes an unavailable anchor. Only chapter and offset
// persist across layouts. Page and baseline are specific to the open document.
typedef struct {
    NSInteger chapter;
    int64_t offset;
    NSInteger page;
    CGFloat baseline;
} CoveEPUBAnchor;

// Passed by value so independent MuPDF contexts use the same pagination.
typedef struct {
    CGSize pageSize;
    CGFloat fontSize;
    // Zero keeps the book's line height or @page rule, independently.
    NSInteger lineHeightPercent;
    NSInteger pageMarginPoints;
    // -1 preserves publisher CSS. Zero explicitly removes paragraph indentation.
    NSInteger firstLineIndentEm;
} CoveReflowLayout;

FOUNDATION_EXPORT const CoveReflowLayout CoveDefaultReflowLayout;

// Immutable input for independently opened worker documents.
@interface CoveDocumentSource : NSObject
- (instancetype)initWithURL:(NSURL *)url layout:(CoveReflowLayout)layout;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface CoveDocument : NSObject <CovePageSource>
@property (nonatomic, readonly) CoveDocumentSource *workerSource;
@property (nonatomic, readonly) CoveReflowLayout reflowLayout;
/// True only for an EPUB spine with explicit right-to-left page progression.
@property (nonatomic, readonly) BOOL epubProgressionRTL;
/// Static reading limitations declared by the book, if any.
@property (nonatomic, readonly, nullable, copy) NSString *epubReadingNotice;
@property (nonatomic, readonly) BOOL supportsTextSelection;

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                         error:(NSError **)error;
- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                  reflowLayout:(CoveReflowLayout)layout
                                         error:(NSError **)error;
// Called synchronously between chapters, never retained by the document.
- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                  reflowLayout:(CoveReflowLayout)layout
                                     cancelled:(BOOL (NS_NOESCAPE ^ _Nullable)(void))cancelled
                                         error:(NSError **)error;
- (nullable instancetype)initWithSource:(CoveDocumentSource *)source
                              cancelled:(BOOL (NS_NOESCAPE ^ _Nullable)(void))cancelled
                                  error:(NSError **)error NS_DESIGNATED_INITIALIZER;
- (CoveEPUBAnchor)epubAnchorAtPage:(NSInteger)page y:(CGFloat)y NS_SWIFT_NAME(epubAnchor(page:y:));
- (CoveEPUBAnchor)resolveEPUBChapter:(NSInteger)chapter offset:(int64_t)offset NS_SWIFT_NAME(resolveEPUB(chapter:offset:));

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

// Case-insensitive MuPDF text search. Returned quads are in unscaled page
// coordinates with a top-left origin; pageBounds preserves non-zero origins.
- (nullable NSArray<CoveSearchMatch *> *)searchPageAtIndex:(NSInteger)index
                                                     query:(NSString *)query
                                                     error:(NSError **)error;

- (CGRect)pageBoundsAtIndex:(NSInteger)index error:(NSError **)error;
- (nullable NSArray<CoveOutlineItem *> *)outlineWithError:(NSError **)error;
- (nullable NSArray<CovePageLink *> *)linksOnPageAtIndex:(NSInteger)index
                                                   error:(NSError **)error;
- (nullable CoveLinkDestination *)resolveLinkDestination:(NSString *)uri
                                                   error:(NSError **)error;

// Start/end and returned quads use unscaled, top-left page coordinates.
- (nullable CoveTextSelection *)selectTextAtIndex:(NSInteger)index
                                        fromPoint:(CGPoint)startPoint
                                          toPoint:(CGPoint)endPoint
                                            error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
