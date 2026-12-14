#ifdef COVE_DJVU
#import "CoveDjVuDocument.h"
#include <ddjvuapi.h>
#include <cmath>
#include <memory>

static void fail(NSError **error, NSString *message, CoveDocumentError code = CoveDocumentErrorEngine)
{
    if (error) *error = [NSError errorWithDomain:CoveDocumentErrorDomain code:code
                                        userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation CoveDjVuDocument {
    ddjvu_context_t *_context;
    ddjvu_document_t *_document;
    NSInteger _pageCount;
}

@synthesize pageCount = _pageCount;

// Each reader/worker owns its decoder. Feed only the supplied file, never
// resolve additional streams relative to a path provided by a document.
- (void)waitForMessage
{
    ddjvu_message_wait(_context);
    while (ddjvu_message_t *message = ddjvu_message_peek(_context)) {
        if (message->m_any.tag == DDJVU_NEWSTREAM && message->m_newstream.streamid != 0)
            ddjvu_stream_close(_document, message->m_newstream.streamid, 1);
        ddjvu_message_pop(_context);
    }
}

- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)error
{
    self = [super init];
    if (!self) return nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:error];
    if (!data) return nil;
    if (data.length < 16 || memcmp(data.bytes, "AT&TFORM", 8) || data.length > INT_MAX) {
        fail(error, @"Invalid or oversized DjVu file.");
        return nil;
    }
    _context = ddjvu_context_create("Cove");
    if (_context) _document = ddjvu_document_create(_context, nullptr, 0);
    if (!_document) {
        fail(error, @"Cannot initialize DjVuLibre.");
        return nil;
    }
    ddjvu_stream_write(_document, 0, (const char *)data.bytes, data.length);
    ddjvu_stream_close(_document, 0, 0);
    while (!ddjvu_document_decoding_done(_document)) [self waitForMessage];
    if (ddjvu_document_decoding_error(_document) || (_pageCount = ddjvu_document_get_pagenum(_document)) <= 0) {
        fail(error, @"Cannot decode the DjVu document.");
        return nil;
    }
    auto type = ddjvu_document_get_type(_document);
    if (type != DDJVU_DOCTYPE_SINGLEPAGE && type != DDJVU_DOCTYPE_BUNDLED) {
        fail(error, @"Open a single-page or bundled DjVu document. External volumes are unsupported.");
        return nil;
    }
    return self;
}

- (CGSize)pageSizeAtIndex:(NSInteger)index rotation:(NSInteger)rotation error:(NSError **)error
{
    if (!_document || index < 0 || index >= _pageCount || rotation % 90) {
        fail(error, @"Invalid DjVu page or rotation.", !_document ? CoveDocumentErrorClosed :
             (rotation % 90 ? CoveDocumentErrorInvalidRenderOptions : CoveDocumentErrorInvalidPage));
        return CGSizeZero;
    }
    ddjvu_pageinfo_t info = {};
    ddjvu_status_t status;
    while ((status = ddjvu_document_get_pageinfo(_document, (int)index, &info)) < DDJVU_JOB_OK)
        [self waitForMessage];
    if (status != DDJVU_JOB_OK || info.width <= 0 || info.height <= 0 || info.dpi <= 0) {
        fail(error, @"Cannot read DjVu page dimensions.");
        return CGSizeZero;
    }
    const double points = 72.0 / info.dpi;
    return rotation % 180 ? CGSizeMake(info.height * points, info.width * points)
                          : CGSizeMake(info.width * points, info.height * points);
}

- (CGImageRef)renderPageAtIndex:(NSInteger)index scale:(CGFloat)scale rotation:(NSInteger)rotation
                          error:(NSError **)error
{
    CGSize size = [self pageSizeAtIndex:index rotation:rotation error:error];
    if (!size.width) return nullptr;
    double w = ceil(size.width * scale), h = ceil(size.height * scale);
    if (!(scale > 0 && scale <= 64 && w * h <= 64000000 && w <= 32768 && h <= 32768)) {
        fail(error, @"Invalid or oversized DjVu render.", CoveDocumentErrorInvalidRenderOptions);
        return nullptr;
    }
    auto release = [](ddjvu_page_t *p) { ddjvu_page_release(p); };
    std::unique_ptr<ddjvu_page_t, decltype(release)> page(
        ddjvu_page_create_by_pageno(_document, (int)index), release);
    while (page && !ddjvu_page_decoding_done(page.get())) [self waitForMessage];
    if (!page || ddjvu_page_decoding_error(page.get())) {
        fail(error, @"Cannot decode DjVu page.");
        return nullptr;
    }
    // DjVuLibre rotates counterclockwise relative to the encoded raster.
    int turns = ddjvu_page_get_rotation(page.get()) + 4 - (rotation % 360) / 90;
    ddjvu_page_set_rotation(page.get(), (ddjvu_page_rotation_t)(turns % 4));
    ddjvu_rect_t rect = {0, 0, (unsigned)w, (unsigned)h};
    size_t stride = rect.w * 3;
    NSMutableData *pixels = [NSMutableData dataWithLength:stride * rect.h];
    auto format = ddjvu_format_create(DDJVU_FORMAT_RGB24, 0, nullptr);
    if (!format || !pixels) {
        if (format) ddjvu_format_release(format);
        fail(error, @"Cannot allocate DjVu pixels.");
        return nullptr;
    }
    ddjvu_format_set_row_order(format, 1);
    int ok = ddjvu_page_render(page.get(), DDJVU_RENDER_COLOR, &rect, &rect, format,
                               stride, (char *)pixels.mutableBytes);
    ddjvu_format_release(format);
    CGImageRef image = nullptr;
    if (ok) {
        auto provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
        auto space = CGColorSpaceCreateDeviceRGB();
        image = CGImageCreate(rect.w, rect.h, 8, 24, stride, space, kCGImageAlphaNone,
                              provider, nullptr, true, kCGRenderingIntentDefault);
        CGColorSpaceRelease(space);
        CGDataProviderRelease(provider);
    }
    if (!image) fail(error, @"Cannot render DjVu page.");
    return image;
}

- (void)close
{
    if (_document) ddjvu_document_release(_document);
    if (_context) ddjvu_context_release(_context);
    _document = nullptr;
    _context = nullptr;
    _pageCount = 0;
}

- (void)dealloc { [self close]; }
@end
#endif
