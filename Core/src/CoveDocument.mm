#import "CoveDocument.h"

#import <mupdf/fitz.h>

#include <cstdio>

NSErrorDomain const CoveDocumentErrorDomain = @"com.ankopala.cove.document";

// No Objective-C objects with ARC-managed lifetimes are created inside this
// function. MuPDF's fz_try/fz_catch longjmp must never cross an ARC/Swift frame.
static BOOL CoveOpenDocument(const char *path,
                             fz_context **contextOut,
                             fz_document **documentOut,
                             NSInteger *pageCountOut,
                             char *errorBuffer,
                             size_t errorBufferSize)
{
    fz_context *context = fz_new_context(NULL, NULL, FZ_STORE_UNLIMITED);
    fz_document *document = NULL;
    int pageCount = 0;

    if (context == NULL) {
        snprintf(errorBuffer, errorBufferSize, "Unable to create a MuPDF context.");
        return NO;
    }

    fz_var(document);
    fz_var(pageCount);

    fz_try(context)
    {
        fz_register_document_handlers(context);
        document = fz_open_document(context, path);
        pageCount = fz_count_pages(context, document);
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        fz_drop_document(context, document);
        fz_drop_context(context);
        return NO;
    }

    *contextOut = context;
    *documentOut = document;
    *pageCountOut = pageCount;
    return YES;
}

static NSInteger CoveNormalizedRotation(NSInteger rotation)
{
    NSInteger normalized = rotation % 360;
    return normalized < 0 ? normalized + 360 : normalized;
}

static BOOL CovePageSize(fz_context *context,
                         fz_document *document,
                         NSInteger index,
                         NSInteger rotation,
                         double *widthOut,
                         double *heightOut,
                         char *errorBuffer,
                         size_t errorBufferSize)
{
    fz_page *page = NULL;
    double width = 0;
    double height = 0;

    fz_var(page);
    fz_var(width);
    fz_var(height);

    fz_try(context)
    {
        page = fz_load_page(context, document, (int)index);
        fz_rect bounds = fz_bound_page(context, page);
        bounds = fz_transform_rect(bounds, fz_rotate((float)rotation));
        width = bounds.x1 - bounds.x0;
        height = bounds.y1 - bounds.y0;
    }
    fz_always(context)
    {
        fz_drop_page(context, page);
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        return NO;
    }

    *widthOut = width;
    *heightOut = height;
    return YES;
}

static BOOL CoveRenderPage(fz_context *context,
                           fz_document *document,
                           NSInteger index,
                           CGFloat scale,
                           NSInteger rotation,
                           fz_pixmap **pixmapOut,
                           char *errorBuffer,
                           size_t errorBufferSize)
{
    fz_pixmap *pixmap = NULL;
    fz_matrix transform = fz_pre_rotate(fz_scale(scale, scale), (float)rotation);

    fz_var(pixmap);

    fz_try(context)
    {
        pixmap = fz_new_pixmap_from_page_number(
            context, document, (int)index, transform, fz_device_rgb(context), 0);
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        fz_drop_pixmap(context, pixmap);
        return NO;
    }

    *pixmapOut = pixmap;
    return YES;
}

static CGImageRef CoveCreateCGImage(fz_pixmap *pixmap)
{
    if (pixmap == NULL || pixmap->n != 3 || pixmap->w <= 0 || pixmap->h <= 0) {
        return NULL;
    }

    size_t dataLength = (size_t)pixmap->stride * (size_t)pixmap->h;
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, pixmap->samples, dataLength);
    if (data == NULL) {
        return NULL;
    }

    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = NULL;
    if (provider != NULL && colorSpace != NULL) {
        image = CGImageCreate((size_t)pixmap->w,
                              (size_t)pixmap->h,
                              8,
                              24,
                              (size_t)pixmap->stride,
                              colorSpace,
                              kCGBitmapByteOrderDefault,
                              provider,
                              NULL,
                              false,
                              kCGRenderingIntentDefault);
    }

    if (colorSpace != NULL) {
        CGColorSpaceRelease(colorSpace);
    }
    if (provider != NULL) {
        CGDataProviderRelease(provider);
    }
    CFRelease(data);
    return image;
}

static void CoveCloseDocument(fz_context *context, fz_document *document)
{
    if (context != NULL) {
        fz_drop_document(context, document);
        fz_drop_context(context);
    }
}

static NSError *CoveDocumentMakeError(CoveDocumentError code, NSString *message)
{
    return [NSError errorWithDomain:CoveDocumentErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation CoveDocument {
    fz_context *_context;
    fz_document *_document;
    NSInteger _pageCount;
}

@synthesize pageCount = _pageCount;

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                         error:(NSError **)error
{
    if (!url.isFileURL) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:CoveDocumentErrorDomain
                                         code:CoveDocumentErrorInvalidURL
                                     userInfo:@{NSLocalizedDescriptionKey: @"Cove requires a local file URL."}];
        }
        return nil;
    }

    self = [super init];
    if (self == nil) {
        return nil;
    }

    fz_context *context = NULL;
    fz_document *document = NULL;
    NSInteger pageCount = 0;
    char errorMessage[2048] = {0};

    BOOL opened = CoveOpenDocument(url.fileSystemRepresentation,
                                   &context,
                                   &document,
                                   &pageCount,
                                   errorMessage,
                                   sizeof(errorMessage));
    if (!opened) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not open the document.";
            *error = [NSError errorWithDomain:CoveDocumentErrorDomain
                                         code:CoveDocumentErrorEngine
                                     userInfo:@{NSLocalizedDescriptionKey: message}];
        }
        return nil;
    }

    _context = context;
    _document = document;
    _pageCount = pageCount;
    return self;
}

- (CGSize)pageSizeAtIndex:(NSInteger)index
                 rotation:(NSInteger)rotation
                    error:(NSError **)error
{
    NSInteger normalizedRotation = CoveNormalizedRotation(rotation);
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return CGSizeZero;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return CGSizeZero;
    }
    if (normalizedRotation % 90 != 0) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidRenderOptions, @"Rotation must be a multiple of 90 degrees.");
        }
        return CGSizeZero;
    }

    double width = 0;
    double height = 0;
    char errorMessage[2048] = {0};
    BOOL measured = CovePageSize(_context,
                                 _document,
                                 index,
                                 normalizedRotation,
                                 &width,
                                 &height,
                                 errorMessage,
                                 sizeof(errorMessage));
    if (!measured) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not measure the page.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return CGSizeZero;
    }
    return CGSizeMake(width, height);
}

- (CGImageRef)renderPageAtIndex:(NSInteger)index
                          scale:(CGFloat)scale
                       rotation:(NSInteger)rotation
                          error:(NSError **)error
{
    NSInteger normalizedRotation = CoveNormalizedRotation(rotation);
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return NULL;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return NULL;
    }
    if (normalizedRotation % 90 != 0 || scale <= 0 || scale > 64 || scale != scale) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidRenderOptions, @"Scale or rotation is invalid.");
        }
        return NULL;
    }

    fz_pixmap *pixmap = NULL;
    char errorMessage[2048] = {0};
    BOOL rendered = CoveRenderPage(_context,
                                   _document,
                                   index,
                                   scale,
                                   normalizedRotation,
                                   &pixmap,
                                   errorMessage,
                                   sizeof(errorMessage));
    if (!rendered) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not render the page.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return NULL;
    }

    CGImageRef image = CoveCreateCGImage(pixmap);
    fz_drop_pixmap(_context, pixmap);
    if (image == NULL && error != NULL) {
        *error = CoveDocumentMakeError(CoveDocumentErrorEngine, @"Unable to create an independent CGImage.");
    }
    return image;
}

- (void)close
{
    fz_context *context = _context;
    fz_document *document = _document;
    _context = NULL;
    _document = NULL;
    _pageCount = 0;
    CoveCloseDocument(context, document);
}

- (void)dealloc
{
    [self close];
}

@end
