#import "CoveDocument.h"

#import <mupdf/fitz.h>
#ifdef COVE_DJVU
#import "CoveDjVuDocument.h"
#endif

#include <climits>
#include <sys/stat.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <mutex>

#ifdef COVE_BUNDLED_FONTS
extern "C" BOOL CovePrepareBundledFonts(void);
#endif

const CoveReflowLayout CoveDefaultReflowLayout = {
    { FZ_LAYOUT_A5_W, FZ_LAYOUT_A5_H }, FZ_LAYOUT_A5_EM, 0, 0, -1
};

NSErrorDomain const CoveDocumentErrorDomain = @"com.ankopala.cove.document";

// Each document, render worker and search worker has its own MuPDF store.
// Page bitmaps and retained display lists have separate budgets.
static const size_t CoveMuPDFStoreLimit = 32 * 1024 * 1024;

// MuPDF's HarfBuzz allocator uses a process-wide context pointer even when
// each worker opens its own document. All contexts must share the same locks.
static std::mutex CoveMuPDFMutexes[FZ_LOCK_MAX];
static const fz_locks_context CoveMuPDFLocks = {
    nullptr,
    [](void *, int index) { CoveMuPDFMutexes[index].lock(); },
    [](void *, int index) { CoveMuPDFMutexes[index].unlock(); }
};

// No Objective-C objects with ARC-managed lifetimes are created inside this
// function. MuPDF's fz_try/fz_catch longjmp must never cross an ARC/Swift frame.
extern "C" int cove_epub_page_bounds(fz_context *, fz_document *, int, fz_rect *);
extern "C" int cove_epub_progression_rtl(fz_document *);
extern "C" void cove_epub_notice(fz_document *, char *, size_t);
struct cove_labels;
extern "C" cove_labels *cove_page_labels(fz_context *, fz_page *, fz_stext_page *, int selecting);
extern "C" fz_point cove_label_point(cove_labels *, fz_point);
extern "C" int cove_label_quads(cove_labels *, fz_quad, fz_quad **);
extern "C" fz_stext_page *cove_page_text(fz_context *, fz_page *, fz_matrix *);
extern "C" void cove_epub_prepare_search(fz_context *, fz_page *, fz_stext_page *);
extern "C" int cove_epub_anchor(fz_context *, fz_document *, int *, int64_t *, int *, float *);

// Keep streams and buffers inside their owning MuPDF context. Only the
// serialized chapter counts cross thread boundaries.
static fz_document *CoveOpenIndexed(fz_context *ctx, const char *path,
                                    const unsigned char *bytes, size_t length)
{
    fz_stream *file = NULL, *index = NULL;
    fz_document *doc = NULL;
    fz_var(file);
    fz_var(index);
    fz_try(ctx) {
        file = fz_open_file(ctx, path);
        index = fz_open_memory(ctx, bytes, length);
        doc = fz_open_accelerated_document_with_stream(ctx, path, file, index);
    }
    fz_always(ctx) {
        fz_drop_stream(ctx, index);
        fz_drop_stream(ctx, file);
    }
    fz_catch(ctx) { fz_rethrow(ctx); }
    return doc;
}

static NSData *CoveChapterIndex(fz_context *ctx, fz_document *doc)
{
    fz_buffer *buffer = NULL;
    unsigned char *bytes = NULL;
    size_t length = 0;
    fz_var(buffer);
    fz_try(ctx) {
        if (fz_document_supports_accelerator(ctx, doc)) {
            buffer = fz_new_buffer(ctx, 512);
            // The document handler takes ownership of the output.
            fz_output_accelerator(ctx, doc, fz_new_output_with_buffer(ctx, buffer));
            length = fz_buffer_storage(ctx, buffer, &bytes);
        }
    }
    fz_catch(ctx) {
        fz_report_error(ctx);
        fz_drop_buffer(ctx, buffer);
        return nil;
    }
    NSData *data = length ? [NSData dataWithBytes:bytes length:length] : nil;
    fz_drop_buffer(ctx, buffer);
    return data;
}

static BOOL CoveOpenDocument(const char *path, const unsigned char *bytes, size_t length,
                             CoveReflowLayout layout,
                             BOOL (^cancelled)(void),
                             fz_context **contextOut,
                             fz_document **documentOut,
                             NSInteger *pageCountOut,
                             char *errorBuffer,
                             size_t errorBufferSize)
{
#ifdef COVE_BUNDLED_FONTS
    if (!CovePrepareBundledFonts()) {
        snprintf(errorBuffer, errorBufferSize, "Missing or invalid bundled Source Han Serif font.");
        return NO;
    }
#endif
    fz_context *context = fz_new_context(NULL, &CoveMuPDFLocks, CoveMuPDFStoreLimit);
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
        document = bytes ? CoveOpenIndexed(context, path, bytes, length) : fz_open_document(context, path);
        // Keep page indices identical across the window, render and search
        // contexts, including after a resize or a reading-history restore.
        if (fz_is_document_reflowable(context, document)) {
            if (layout.lineHeightPercent || layout.pageMarginPoints || layout.firstLineIndentEm >= 0) {
                // Keep publisher styles enabled. Integer CSS values are locale independent.
                char css[256] = {};
                size_t used = 0;
                if (layout.pageMarginPoints) {
                    used = snprintf(css, sizeof(css), "@page { margin: %ldpt !important; }",
                                    (long)layout.pageMarginPoints);
                }
                if (layout.lineHeightPercent) {
                    used += snprintf(css + used, sizeof(css) - used,
                                     "body, div, p, li, blockquote, dt, dd { line-height: %ld%% !important; }",
                                     (long)layout.lineHeightPercent);
                }
                if (layout.firstLineIndentEm >= 0) {
                    snprintf(css + used, sizeof(css) - used, "p { text-indent: %ldem !important; }",
                             (long)layout.firstLineIndentEm);
                }
                fz_style_document(context, document, 1, css);
            }
            fz_layout_document(context, document, layout.pageSize.width, layout.pageSize.height, layout.fontSize);
        }
        if (cancelled) {
            // Same traversal as fz_count_pages. EPUB lays out each chapter on
            // first access, so stop before starting another obsolete chapter.
            int chapters = fz_count_chapters(context, document);
            for (int chapter = 0; chapter < chapters; ++chapter) {
                if (cancelled()) {
                    pageCount = -1;
                    break;
                }
                int count = fz_count_chapter_pages(context, document, chapter);
                if (count < 0 || count > INT_MAX - pageCount)
                    fz_throw(context, FZ_ERROR_LIMIT, "Invalid chapter page count");
                pageCount += count;
            }
        } else {
            pageCount = fz_count_pages(context, document);
        }
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_convert_error(context, NULL));
        fz_drop_document(context, document);
        fz_drop_context(context);
        return NO;
    }

    if (pageCount < 0) {
        fz_drop_document(context, document);
        fz_drop_context(context);
        *pageCountOut = -1;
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
        fz_rect bounds;
        if (!cove_epub_page_bounds(context, document, (int)index, &bounds)) {
            page = fz_load_page(context, document, (int)index);
            bounds = fz_bound_page(context, page);
        }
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

// Thread-confined, most recently used first. Each entry owns one reference.
struct CoveListEntry {
    NSInteger page;
    fz_display_list *list;
};
static constexpr int CoveListLimit = 4;

static BOOL CoveRenderPage(fz_context *context,
                           fz_document *document,
                           CoveListEntry *entries,
                           NSInteger index,
                           CGFloat scale,
                           NSInteger rotation,
                           fz_pixmap **pixmapOut,
                           char *errorBuffer,
                           size_t errorBufferSize)
{
    fz_pixmap *pixmap = NULL;
    fz_matrix transform = fz_pre_rotate(fz_scale(scale, scale), (float)rotation);
    int slot = 0;
    while (slot < CoveListLimit && entries[slot].list && entries[slot].page != index) {
        ++slot;
    }
    const bool hit = slot < CoveListLimit && entries[slot].list;
    fz_display_list *list = hit ? entries[slot].list : NULL;

    fz_var(pixmap);
    fz_var(list);

    fz_try(context)
    {
        if (!hit) {
            list = fz_new_display_list_from_page_number(context, document, (int)index);
        }
        pixmap = fz_new_pixmap_from_display_list(context, list, transform, fz_device_rgb(context), 0);
    }
    fz_catch(context)
    {
        // A page that cannot be recorded or replayed may still draw directly.
        fz_report_error(context);
        fz_drop_pixmap(context, pixmap);
        if (hit) {
            for (int i = slot; i + 1 < CoveListLimit; ++i) {
                entries[i] = entries[i + 1];
            }
            entries[CoveListLimit - 1] = {};
        }
        fz_drop_display_list(context, list);
        fz_try(context)
        {
            *pixmapOut = fz_new_pixmap_from_page_number(
                context, document, (int)index, transform, fz_device_rgb(context), 0);
        }
        fz_catch(context)
        {
            snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
            return NO;
        }
        return YES;
    }

    if (slot == CoveListLimit) {
        --slot;
        fz_drop_display_list(context, entries[slot].list);
    }
    memmove(entries + 1, entries, slot * sizeof(*entries));
    entries[0] = {index, list};
    *pixmapOut = pixmap;
    return YES;
}

typedef struct
{
    fz_quad *quads;
    int *hitMarks;
    cove_labels *labels;
    int quadCount;
    int quadCapacity;
    int hitCount;
    int allocationFailed;
} CoveSearchBuffer;

static int CoveAppendSearchQuads(CoveSearchBuffer *buffer, int quadCount, fz_quad *quads)
{
    if (quadCount <= 0) {
        return 0;
    }
    if (buffer->quadCount > 1000000 || quadCount > 1000000 - buffer->quadCount) {
        buffer->allocationFailed = 1;
        return 1;
    }

    int required = buffer->quadCount + quadCount;
    if (required > buffer->quadCapacity) {
        int capacity = buffer->quadCapacity == 0 ? 64 : buffer->quadCapacity;
        while (capacity < required) {
            capacity *= 2;
        }
        fz_quad *expandedQuads = (fz_quad *)realloc(buffer->quads, (size_t)capacity * sizeof(fz_quad));
        if (expandedQuads == NULL) {
            buffer->allocationFailed = 1;
            return 1;
        }
        buffer->quads = expandedQuads;
        int *expandedMarks = (int *)realloc(buffer->hitMarks, (size_t)capacity * sizeof(int));
        if (expandedMarks == NULL) {
            buffer->allocationFailed = 1;
            return 1;
        }
        buffer->hitMarks = expandedMarks;
        buffer->quadCapacity = capacity;
    }

    for (int index = 0; index < quadCount; index++) {
        buffer->quads[buffer->quadCount + index] = quads[index];
        buffer->hitMarks[buffer->quadCount + index] = buffer->hitCount;
    }
    buffer->quadCount = required;
    return 0;
}

static int CoveCollectSearchHit(fz_context *, void *opaque, int quadCount, fz_quad *quads)
{
    CoveSearchBuffer *buffer = (CoveSearchBuffer *)opaque;
    if (quadCount <= 0) return 0;
    if (buffer->labels) {
        for (int i = 0; i < quadCount; ++i) {
            fz_quad *pieces;
            int count = cove_label_quads(buffer->labels, quads[i], &pieces);
            if (CoveAppendSearchQuads(buffer, count, pieces)) return 1;
        }
    } else if (CoveAppendSearchQuads(buffer, quadCount, quads)) {
        return 1;
    }
    buffer->hitCount += 1;
    return 0;
}

static void CoveFreeSearchBuffer(CoveSearchBuffer *buffer)
{
    free(buffer->quads);
    free(buffer->hitMarks);
    memset(buffer, 0, sizeof(*buffer));
}

// Font ascenders can extend past a borderless EPUB page. Clip highlights
// in page coordinates after converting vertical labels to their visual runs.
static int CoveClipHighlights(fz_quad *quads, int *marks, int count, fz_rect bounds)
{
    int kept = 0;
    for (int i = 0; i < count; ++i) {
        fz_quad q = quads[i];
        if (fz_is_empty_rect(fz_intersect_rect(fz_rect_from_quad(q), bounds))) continue;
        fz_point *corners[] = { &q.ul, &q.ur, &q.ll, &q.lr };
        for (fz_point *point : corners) {
            point->x = fz_clamp(point->x, bounds.x0, bounds.x1);
            point->y = fz_clamp(point->y, bounds.y0, bounds.y1);
        }
        if (marks) marks[kept] = marks[i];
        quads[kept++] = q;
    }
    return kept;
}

// This function deliberately contains no Objective-C or C++ objects with
// destructors. The callback uses C allocation so fz_try/fz_catch remains safe.
static BOOL CoveSearchPage(fz_context *context,
                           fz_document *document,
                           NSInteger index,
                           const char *query,
                           CoveSearchBuffer *bufferOut,
                           fz_rect *pageBoundsOut,
                           char *errorBuffer,
                           size_t errorBufferSize)
{
    fz_page *page = NULL;
    fz_stext_page *text = NULL;
    fz_rect pageBounds = fz_empty_rect;
    CoveSearchBuffer buffer;
    memset(&buffer, 0, sizeof(buffer));

    fz_var(page);
    fz_var(text);
    fz_var(pageBounds);
    fz_var(buffer.quads);
    fz_var(buffer.hitMarks);
    fz_var(buffer.quadCount);
    fz_var(buffer.quadCapacity);
    fz_var(buffer.hitCount);
    fz_var(buffer.allocationFailed);

    fz_try(context)
    {
        page = fz_load_page(context, document, (int)index);
        pageBounds = fz_bound_page(context, page);
        fz_matrix toPage;
        text = cove_page_text(context, page, &toPage);
        buffer.labels = cove_page_labels(context, page, text, 0);
        cove_epub_prepare_search(context, page, text);
        fz_search_stext_page_cb(context, text, query, CoveCollectSearchHit, &buffer);
        buffer.labels = nullptr;
        if (!fz_is_identity(toPage)) {
            for (int i = 0; i < buffer.quadCount; ++i)
                buffer.quads[i] = fz_transform_quad(buffer.quads[i], toPage);
        }
        if (fz_is_document_reflowable(context, document))
            buffer.quadCount = CoveClipHighlights(buffer.quads, buffer.hitMarks, buffer.quadCount, pageBounds);
    }
    fz_always(context)
    {
        fz_drop_stext_page(context, text);
        fz_drop_page(context, page);
    }
    fz_catch(context)
    {
        CoveFreeSearchBuffer(&buffer);
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        return NO;
    }

    if (buffer.allocationFailed) {
        CoveFreeSearchBuffer(&buffer);
        snprintf(errorBuffer, errorBufferSize, "Too many search hits or insufficient memory.");
        return NO;
    }

    *bufferOut = buffer;
    *pageBoundsOut = pageBounds;
    return YES;
}

static BOOL CoveLoadOutline(fz_context *context,
                            fz_document *document,
                            fz_outline **outlineOut,
                            char *errorBuffer,
                            size_t errorBufferSize)
{
    fz_outline *outline = NULL;
    fz_var(outline);
    fz_try(context)
    {
        outline = fz_load_outline(context, document);
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        fz_drop_outline(context, outline);
        return NO;
    }
    *outlineOut = outline;
    return YES;
}

static BOOL CoveLoadLinks(fz_context *context,
                          fz_document *document,
                          NSInteger index,
                          fz_link **linksOut,
                          fz_rect *pageBoundsOut,
                          char *errorBuffer,
                          size_t errorBufferSize)
{
    fz_page *page = NULL;
    fz_link *links = NULL;
    fz_rect pageBounds = fz_empty_rect;
    fz_var(page);
    fz_var(links);
    fz_var(pageBounds);
    fz_try(context)
    {
        page = fz_load_page(context, document, (int)index);
        pageBounds = fz_bound_page(context, page);
        links = fz_load_links(context, page);
    }
    fz_always(context)
    {
        fz_drop_page(context, page);
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        fz_drop_link(context, links);
        return NO;
    }
    *linksOut = links;
    *pageBoundsOut = pageBounds;
    return YES;
}

static BOOL CovePageBounds(fz_context *context,
                           fz_document *document,
                           NSInteger index,
                           fz_rect *boundsOut,
                           char *errorBuffer,
                           size_t errorBufferSize)
{
    fz_page *page = NULL;
    fz_rect bounds = fz_empty_rect;
    fz_var(page);
    fz_var(bounds);
    fz_try(context)
    {
        page = fz_load_page(context, document, (int)index);
        bounds = fz_bound_page(context, page);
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
    *boundsOut = bounds;
    return YES;
}

static NSInteger CovePageNumber(fz_context *context, fz_document *document, fz_location location)
{
    NSInteger number = -1;
    fz_var(number);
    fz_try(context)
    {
        number = fz_page_number_from_location(context, document, location);
    }
    fz_catch(context)
    {
        return -1;
    }
    return number;
}

static BOOL CoveResolveLink(fz_context *context,
                            fz_document *document,
                            const char *uri,
                            fz_link_dest *destinationOut,
                            NSInteger *pageIndexOut,
                            char *errorBuffer,
                            size_t errorBufferSize)
{
    fz_link_dest destination = fz_make_link_dest_none();
    NSInteger pageIndex = -1;
    fz_var(destination);
    fz_var(pageIndex);
    fz_try(context)
    {
        destination = fz_resolve_link_dest(context, document, uri);
        if (destination.loc.chapter >= 0 && destination.loc.page >= 0) {
            pageIndex = fz_page_number_from_location(context, document, destination.loc);
        }
    }
    fz_catch(context)
    {
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        return NO;
    }
    *destinationOut = destination;
    *pageIndexOut = pageIndex;
    return YES;
}

typedef struct
{
    fz_quad *quads;
    int quadCount;
    char *text;
    fz_rect pageBounds;
} CoveSelectionBuffer;

static void CoveFreeSelectionBuffer(fz_context *context, CoveSelectionBuffer *buffer)
{
    free(buffer->quads);
    if (buffer->text != NULL) {
        fz_free(context, buffer->text);
    }
    memset(buffer, 0, sizeof(*buffer));
}

static BOOL CoveSelectText(fz_context *context,
                           fz_document *document,
                           NSInteger index,
                           CGPoint startPoint,
                           CGPoint endPoint,
                           CoveSelectionBuffer *selectionOut,
                           char *errorBuffer,
                           size_t errorBufferSize)
{
    const int maximumQuads = 16384;
    fz_page *page = NULL;
    fz_stext_page *text = NULL;
    CoveSelectionBuffer selection;
    memset(&selection, 0, sizeof(selection));

    fz_var(page);
    fz_var(text);
    fz_var(selection.quads);
    fz_var(selection.quadCount);
    fz_var(selection.text);
    fz_var(selection.pageBounds);

    fz_try(context)
    {
        page = fz_load_page(context, document, (int)index);
        selection.pageBounds = fz_bound_page(context, page);
        fz_matrix toPage;
        text = cove_page_text(context, page, &toPage);
        selection.quads = (fz_quad *)calloc((size_t)maximumQuads, sizeof(fz_quad));
        if (selection.quads == NULL) {
            fz_throw(context, FZ_ERROR_SYSTEM, "Unable to allocate text-selection geometry.");
        }
        fz_point start = fz_make_point((float)startPoint.x, (float)startPoint.y);
        fz_point end = fz_make_point((float)endPoint.x, (float)endPoint.y);
        fz_matrix toText = fz_invert_matrix(toPage);
        start = fz_transform_point(start, toText);
        end = fz_transform_point(end, toText);
        cove_labels *labels = cove_page_labels(context, page, text, 1);
        // Either endpoint may be a logical page boundary in a multi-page
        // selection, including on vertical EPUB pages.
        if (startPoint.x == selection.pageBounds.x0 && startPoint.y == selection.pageBounds.y0)
            start = fz_make_point(text->mediabox.x0, text->mediabox.y0);
        else if (labels)
            start = cove_label_point(labels, start);
        if (endPoint.x == selection.pageBounds.x1 && endPoint.y == selection.pageBounds.y1)
            end = fz_make_point(text->mediabox.x1, text->mediabox.y1);
        else if (labels)
            end = cove_label_point(labels, end);
        selection.quadCount = fz_highlight_selection(
            context, text, start, end, selection.quads, maximumQuads);
        if (labels && selection.quadCount > 0) {
            int count = selection.quadCount;
            fz_quad *logical = (fz_quad *)fz_pool_alloc(context, text->pool, count * sizeof(fz_quad));
            memcpy(logical, selection.quads, count * sizeof(fz_quad));
            selection.quadCount = 0;
            for (int i = 0; i < count; ++i) {
                fz_quad *pieces;
                int n = cove_label_quads(labels, logical[i], &pieces);
                if (n >= maximumQuads - selection.quadCount) {
                    selection.quadCount = maximumQuads;
                    break;
                }
                memcpy(selection.quads + selection.quadCount, pieces, n * sizeof(fz_quad));
                selection.quadCount += n;
            }
        }
        for (int i = 0; i < selection.quadCount && i < maximumQuads; ++i)
            selection.quads[i] = fz_transform_quad(selection.quads[i], toPage);
        if (selection.quadCount < maximumQuads && fz_is_document_reflowable(context, document))
            selection.quadCount = CoveClipHighlights(selection.quads, nullptr, selection.quadCount, selection.pageBounds);
        selection.text = fz_copy_selection(context, text, start, end, 0);
    }
    fz_always(context)
    {
        fz_drop_stext_page(context, text);
        fz_drop_page(context, page);
    }
    fz_catch(context)
    {
        CoveFreeSelectionBuffer(context, &selection);
        snprintf(errorBuffer, errorBufferSize, "%s", fz_caught_message(context));
        return NO;
    }

    if (selection.quadCount >= maximumQuads) {
        CoveFreeSelectionBuffer(context, &selection);
        snprintf(errorBuffer, errorBufferSize, "The text selection is too large to display safely.");
        return NO;
    }
    *selectionOut = selection;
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

@implementation CoveSearchQuad

- (instancetype)initWithUpperLeft:(CGPoint)upperLeft
                       upperRight:(CGPoint)upperRight
                         lowerLeft:(CGPoint)lowerLeft
                        lowerRight:(CGPoint)lowerRight
{
    self = [super init];
    if (self != nil) {
        _upperLeft = upperLeft;
        _upperRight = upperRight;
        _lowerLeft = lowerLeft;
        _lowerRight = lowerRight;
    }
    return self;
}

@end

@implementation CoveSearchMatch

- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                            quads:(NSArray<CoveSearchQuad *> *)quads
{
    self = [super init];
    if (self != nil) {
        _pageIndex = pageIndex;
        _pageBounds = pageBounds;
        _quads = [quads copy];
    }
    return self;
}

@end

@implementation CoveLinkDestination

- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                            point:(CGPoint)point
                      hasPosition:(BOOL)hasPosition
                         external:(BOOL)external
{
    self = [super init];
    if (self != nil) {
        _pageIndex = pageIndex;
        _point = point;
        _hasPosition = hasPosition;
        _external = external;
    }
    return self;
}

@end

@implementation CoveOutlineItem

- (instancetype)initWithTitle:(NSString *)title
                          uri:(NSString *)uri
                    pageIndex:(NSInteger)pageIndex
                         open:(BOOL)open
                     children:(NSArray<CoveOutlineItem *> *)children
{
    self = [super init];
    if (self != nil) {
        _title = [title copy];
        _uri = [uri copy];
        _pageIndex = pageIndex;
        _open = open;
        _children = [children copy];
    }
    return self;
}

@end

@implementation CovePageLink

- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                           bounds:(CGRect)bounds
                              uri:(NSString *)uri
                         external:(BOOL)external
{
    self = [super init];
    if (self != nil) {
        _pageIndex = pageIndex;
        _pageBounds = pageBounds;
        _bounds = bounds;
        _uri = [uri copy];
        _external = external;
    }
    return self;
}

@end

@implementation CoveTextSelection

- (instancetype)initWithPageIndex:(NSInteger)pageIndex
                       pageBounds:(CGRect)pageBounds
                       startPoint:(CGPoint)startPoint
                         endPoint:(CGPoint)endPoint
                            quads:(NSArray<CoveSearchQuad *> *)quads
                             text:(NSString *)text
{
    self = [super init];
    if (self != nil) {
        _pageIndex = pageIndex;
        _pageBounds = pageBounds;
        _startPoint = startPoint;
        _endPoint = endPoint;
        _quads = [quads copy];
        _text = [text copy];
    }
    return self;
}

@end

static NSString *CoveStringFromUTF8(const char *value)
{
    if (value == NULL) {
        return @"";
    }
    return [NSString stringWithUTF8String:value] ?: @"";
}

static CGRect CoveCGRectFromRect(fz_rect rect)
{
    return CGRectMake(rect.x0, rect.y0, rect.x1 - rect.x0, rect.y1 - rect.y0);
}

static NSArray<CoveSearchQuad *> *CoveQuadsFromBuffer(const fz_quad *quads, int count)
{
    NSMutableArray<CoveSearchQuad *> *values = [[NSMutableArray alloc] initWithCapacity:(NSUInteger)count];
    for (int index = 0; index < count; index++) {
        fz_quad quad = quads[index];
        CoveSearchQuad *value = [[CoveSearchQuad alloc]
            initWithUpperLeft:CGPointMake(quad.ul.x, quad.ul.y)
            upperRight:CGPointMake(quad.ur.x, quad.ur.y)
            lowerLeft:CGPointMake(quad.ll.x, quad.ll.y)
            lowerRight:CGPointMake(quad.lr.x, quad.lr.y)];
        [values addObject:value];
    }
    return values;
}

static NSArray<CoveOutlineItem *> *CoveConvertOutline(fz_context *context,
                                                       fz_document *document,
                                                       fz_outline *outline)
{
    NSMutableArray<CoveOutlineItem *> *items = [[NSMutableArray alloc] init];
    for (fz_outline *node = outline; node != NULL; node = node->next) {
        NSInteger pageIndex = -1;
        if (node->page.chapter >= 0 && node->page.page >= 0) {
            pageIndex = CovePageNumber(context, document, node->page);
        }
        NSArray<CoveOutlineItem *> *children = CoveConvertOutline(context, document, node->down);
        CoveOutlineItem *item = [[CoveOutlineItem alloc]
            initWithTitle:CoveStringFromUTF8(node->title)
            uri:CoveStringFromUTF8(node->uri)
            pageIndex:pageIndex
            open:node->is_open != 0
            children:children];
        [items addObject:item];
    }
    return items;
}

@interface CoveDocumentSource ()
@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly) CoveReflowLayout layout;
@property (nonatomic, copy) NSData *chapterIndex;
@end

@implementation CoveDocumentSource {
    struct stat _identity;
}

- (instancetype)initWithURL:(NSURL *)url layout:(CoveReflowLayout)layout
{
    if ((self = [super init])) {
        _url = [url copy];
        _layout = layout;
        if (url.isFileURL && [url.pathExtension.lowercaseString isEqualToString:@"epub"])
            stat(url.fileSystemRepresentation, &_identity);
    }
    return self;
}

- (BOOL)matchesFile
{
    struct stat now;
    return S_ISREG(_identity.st_mode) && stat(_url.fileSystemRepresentation, &now) == 0 &&
        now.st_dev == _identity.st_dev && now.st_ino == _identity.st_ino && now.st_size == _identity.st_size &&
        now.st_mtimespec.tv_sec == _identity.st_mtimespec.tv_sec &&
        now.st_mtimespec.tv_nsec == _identity.st_mtimespec.tv_nsec &&
        now.st_ctimespec.tv_sec == _identity.st_ctimespec.tv_sec &&
        now.st_ctimespec.tv_nsec == _identity.st_ctimespec.tv_nsec;
}
@end

@implementation CoveDocument {
    id<CovePageSource> _alternate;
    fz_context *_context;
    fz_document *_document;
    CoveListEntry _lists[CoveListLimit];
    NSInteger _pageCount;
}

@synthesize pageCount = _pageCount;

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                         error:(NSError **)error
{
    return [self initWithContentsOfURL:url reflowLayout:CoveDefaultReflowLayout error:error];
}

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                  reflowLayout:(CoveReflowLayout)layout
                                         error:(NSError **)error
{
    return [self initWithContentsOfURL:url reflowLayout:layout cancelled:nil error:error];
}

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
                                  reflowLayout:(CoveReflowLayout)layout
                                     cancelled:(BOOL (NS_NOESCAPE ^ _Nullable)(void))cancelled
                                         error:(NSError **)error
{
    CoveDocumentSource *source = [[CoveDocumentSource alloc] initWithURL:url layout:layout];
    self = [self initWithSource:source cancelled:cancelled error:error];
    if (self && _document && [source matchesFile])
        source.chapterIndex = CoveChapterIndex(_context, _document);
    return self;
}

- (nullable instancetype)initWithSource:(CoveDocumentSource *)source
                              cancelled:(BOOL (NS_NOESCAPE ^ _Nullable)(void))cancelled
                                  error:(NSError **)error
{
    NSURL *url = source.url;
    CoveReflowLayout layout = source.layout;
    CGSize size = layout.pageSize;
    CGFloat fontSize = layout.fontSize;
    if (!(size.width >= 100 && size.width <= 4096 && size.height >= 100 && size.height <= 4096 &&
          fontSize >= 6 && fontSize <= 72 &&
          (layout.lineHeightPercent == 0 || (layout.lineHeightPercent >= 100 && layout.lineHeightPercent <= 250)) &&
          layout.pageMarginPoints >= 0 && layout.pageMarginPoints <= 32 &&
          layout.firstLineIndentEm >= -1 && layout.firstLineIndentEm <= 2)) {
        if (error) *error = CoveDocumentMakeError(CoveDocumentErrorInvalidRenderOptions, @"Invalid reflow layout.");
        return nil;
    }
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

    _workerSource = source;
    _reflowLayout = layout;
#ifdef COVE_DJVU
    NSString *extension = url.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"djvu"] || [extension isEqualToString:@"djv"]) {
        _alternate = [[CoveDjVuDocument alloc] initWithContentsOfURL:url error:error];
        if (!_alternate) return nil;
        _pageCount = _alternate.pageCount;
        return self;
    }
#endif

    fz_context *context = NULL;
    fz_document *document = NULL;
    NSInteger pageCount = 0;
    char errorMessage[2048] = {0};

    NSData *index = source.chapterIndex && [source matchesFile] ? source.chapterIndex : nil;
    BOOL opened = CoveOpenDocument(url.fileSystemRepresentation, (const unsigned char *)index.bytes, index.length,
                                   layout, cancelled, &context, &document, &pageCount, errorMessage, sizeof(errorMessage));
    // If the file changed during open or the indexed open failed, retry normally.
    if (index && pageCount != -1 && (!opened || ![source matchesFile])) {
        if (opened) {
            fz_drop_document(context, document);
            fz_drop_context(context);
        }
        opened = CoveOpenDocument(url.fileSystemRepresentation, NULL, 0, layout, cancelled,
                                  &context, &document, &pageCount, errorMessage, sizeof(errorMessage));
    }
    if (!opened) {
        if (pageCount == -1) {
            if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
            return nil;
        }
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
    _epubProgressionRTL = cove_epub_progression_rtl(document);
    char notice[256] = {};
    cove_epub_notice(document, notice, sizeof(notice));
    if (notice[0]) {
        _epubReadingNotice = [[NSString stringWithUTF8String:notice]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    }
    return self;
}

- (CoveEPUBAnchor)anchorForChapter:(int)chapter offset:(int64_t)offset page:(int)page y:(float)y
{
    CoveEPUBAnchor missing = { -1, -1, -1, 0 };
    if (!_context || !_document) return missing;
    int found = 0;
    fz_var(found);
    fz_try(_context) {
        found = cove_epub_anchor(_context, _document, &chapter, &offset, &page, &y);
    }
    fz_catch(_context) {
        fz_report_error(_context);
        return missing;
    }
    if (!found || page < 0 || page >= _pageCount || !std::isfinite(y)) return missing;
    return { chapter, offset, page, y };
}

- (CoveEPUBAnchor)epubAnchorAtPage:(NSInteger)page y:(CGFloat)y
{
    if (page < 0 || page >= _pageCount || !std::isfinite(y)) return { -1, -1, -1, 0 };
    return [self anchorForChapter:-1 offset:-1 page:(int)page y:y];
}

- (CoveEPUBAnchor)resolveEPUBChapter:(NSInteger)chapter offset:(int64_t)offset
{
    if (chapter < 0 || chapter > INT_MAX || offset < 0) return { -1, -1, -1, 0 };
    return [self anchorForChapter:(int)chapter offset:offset page:0 y:0];
}

- (BOOL)supportsTextSelection { return _context != NULL; }

- (CGSize)pageSizeAtIndex:(NSInteger)index
                 rotation:(NSInteger)rotation
                    error:(NSError **)error
{
    if (_alternate) return [_alternate pageSizeAtIndex:index rotation:rotation error:error];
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
    if (_alternate) return [_alternate renderPageAtIndex:index scale:scale rotation:rotation error:error];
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
                                   _lists,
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

- (NSArray<CoveSearchMatch *> *)searchPageAtIndex:(NSInteger)index
                                            query:(NSString *)query
                                            error:(NSError **)error
{
    if (_alternate) return @[];
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return nil;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return nil;
    }
    const char *utf8Query = query.UTF8String;
    if (query.length == 0 || utf8Query == NULL || utf8Query[0] == '\0') {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidQuery, @"The search query is empty.");
        }
        return nil;
    }

    CoveSearchBuffer buffer;
    fz_rect pageBounds = fz_empty_rect;
    char errorMessage[2048] = {0};
    BOOL searched = CoveSearchPage(_context,
                                   _document,
                                   index,
                                   utf8Query,
                                   &buffer,
                                   &pageBounds,
                                   errorMessage,
                                   sizeof(errorMessage));
    if (!searched) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not search the page.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return nil;
    }

    CGRect bounds = CGRectMake(pageBounds.x0,
                               pageBounds.y0,
                               pageBounds.x1 - pageBounds.x0,
                               pageBounds.y1 - pageBounds.y0);
    NSMutableArray<CoveSearchMatch *> *matches = [[NSMutableArray alloc] init];
    int quadIndex = 0;
    while (quadIndex < buffer.quadCount) {
        int hitMark = buffer.hitMarks[quadIndex];
        NSMutableArray<CoveSearchQuad *> *quads = [[NSMutableArray alloc] init];
        while (quadIndex < buffer.quadCount && buffer.hitMarks[quadIndex] == hitMark) {
            fz_quad quad = buffer.quads[quadIndex];
            CoveSearchQuad *value = [[CoveSearchQuad alloc]
                initWithUpperLeft:CGPointMake(quad.ul.x, quad.ul.y)
                upperRight:CGPointMake(quad.ur.x, quad.ur.y)
                lowerLeft:CGPointMake(quad.ll.x, quad.ll.y)
                lowerRight:CGPointMake(quad.lr.x, quad.lr.y)];
            [quads addObject:value];
            quadIndex += 1;
        }
        CoveSearchMatch *match = [[CoveSearchMatch alloc] initWithPageIndex:index
                                                                 pageBounds:bounds
                                                                      quads:quads];
        [matches addObject:match];
    }
    CoveFreeSearchBuffer(&buffer);
    return matches;
}

- (CGRect)pageBoundsAtIndex:(NSInteger)index error:(NSError **)error
{
    if (_alternate) return (CGRect){CGPointZero, [_alternate pageSizeAtIndex:index rotation:0 error:error]};
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return CGRectZero;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return CGRectZero;
    }
    fz_rect bounds = fz_empty_rect;
    char errorMessage[2048] = {0};
    BOOL measured = CovePageBounds(_context, _document, index, &bounds, errorMessage, sizeof(errorMessage));
    if (!measured) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not measure the page.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return CGRectZero;
    }
    return CoveCGRectFromRect(bounds);
}

- (NSArray<CoveOutlineItem *> *)outlineWithError:(NSError **)error
{
    if (_alternate) return @[];
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return nil;
    }
    fz_outline *outline = NULL;
    char errorMessage[2048] = {0};
    BOOL loaded = CoveLoadOutline(_context, _document, &outline, errorMessage, sizeof(errorMessage));
    if (!loaded) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not load the outline.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return nil;
    }
    NSArray<CoveOutlineItem *> *items = CoveConvertOutline(_context, _document, outline);
    fz_drop_outline(_context, outline);
    return items;
}

- (NSArray<CovePageLink *> *)linksOnPageAtIndex:(NSInteger)index error:(NSError **)error
{
    if (_alternate) return @[];
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return nil;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return nil;
    }

    fz_link *links = NULL;
    fz_rect pageBounds = fz_empty_rect;
    char errorMessage[2048] = {0};
    BOOL loaded = CoveLoadLinks(
        _context, _document, index, &links, &pageBounds, errorMessage, sizeof(errorMessage));
    if (!loaded) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not load page links.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return nil;
    }

    NSMutableArray<CovePageLink *> *values = [[NSMutableArray alloc] init];
    for (fz_link *link = links; link != NULL; link = link->next) {
        // A soft break inside an EPUB link can yield a zero-width hit area.
        if (fz_is_empty_rect(link->rect)) continue;
        NSString *uri = CoveStringFromUTF8(link->uri);
        CovePageLink *value = [[CovePageLink alloc]
            initWithPageIndex:index
            pageBounds:CoveCGRectFromRect(pageBounds)
            bounds:CoveCGRectFromRect(link->rect)
            uri:uri
            external:fz_is_external_link(_context, link->uri) != 0];
        [values addObject:value];
    }
    fz_drop_link(_context, links);
    return values;
}

- (CoveLinkDestination *)resolveLinkDestination:(NSString *)uri error:(NSError **)error
{
    if (_alternate) {
        if (error) *error = CoveDocumentMakeError(CoveDocumentErrorEngine, @"DjVu links are unsupported.");
        return nil;
    }
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return nil;
    }
    const char *utf8URI = uri.UTF8String;
    if (utf8URI == NULL || utf8URI[0] == '\0') {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidURL, @"The link destination is empty.");
        }
        return nil;
    }

    fz_link_dest destination = fz_make_link_dest_none();
    NSInteger pageIndex = -1;
    char errorMessage[2048] = {0};
    BOOL resolved = CoveResolveLink(
        _context, _document, utf8URI, &destination, &pageIndex, errorMessage, sizeof(errorMessage));
    if (!resolved) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not resolve the link.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return nil;
    }
    BOOL hasPosition = destination.type == FZ_LINK_DEST_XYZ
        && std::isfinite(destination.x) && std::isfinite(destination.y);
    return [[CoveLinkDestination alloc]
        initWithPageIndex:pageIndex
        point:CGPointMake(destination.x, destination.y)
        hasPosition:hasPosition
        external:fz_is_external_link(_context, utf8URI) != 0];
}

- (CoveTextSelection *)selectTextAtIndex:(NSInteger)index
                               fromPoint:(CGPoint)startPoint
                                 toPoint:(CGPoint)endPoint
                                   error:(NSError **)error
{
    if (_alternate) {
        if (error) *error = CoveDocumentMakeError(CoveDocumentErrorInvalidSelection, @"DjVu text selection is unsupported.");
        return nil;
    }
    if (_context == NULL || _document == NULL) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorClosed, @"The document is closed.");
        }
        return nil;
    }
    if (index < 0 || index >= _pageCount) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidPage, @"The page index is out of range.");
        }
        return nil;
    }
    if (!std::isfinite(startPoint.x) || !std::isfinite(startPoint.y)
        || !std::isfinite(endPoint.x) || !std::isfinite(endPoint.y)) {
        if (error != NULL) {
            *error = CoveDocumentMakeError(CoveDocumentErrorInvalidSelection, @"The selection coordinates are invalid.");
        }
        return nil;
    }

    CoveSelectionBuffer selection;
    memset(&selection, 0, sizeof(selection));
    char errorMessage[2048] = {0};
    BOOL selected = CoveSelectText(
        _context, _document, index, startPoint, endPoint, &selection, errorMessage, sizeof(errorMessage));
    if (!selected) {
        if (error != NULL) {
            NSString *message = [NSString stringWithUTF8String:errorMessage] ?: @"MuPDF could not select text.";
            *error = CoveDocumentMakeError(CoveDocumentErrorEngine, message);
        }
        return nil;
    }

    NSString *text = CoveStringFromUTF8(selection.text);
    CoveTextSelection *value = [[CoveTextSelection alloc]
        initWithPageIndex:index
        pageBounds:CoveCGRectFromRect(selection.pageBounds)
        startPoint:startPoint
        endPoint:endPoint
        quads:CoveQuadsFromBuffer(selection.quads, selection.quadCount)
        text:text];
    CoveFreeSelectionBuffer(_context, &selection);
    return value;
}

- (void)close
{
    [_alternate close];
    _alternate = nil;
    fz_context *context = _context;
    fz_document *document = _document;
    for (auto &entry : _lists) {
        if (entry.list) {
            fz_drop_display_list(context, entry.list);
            entry = {};
        }
    }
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
