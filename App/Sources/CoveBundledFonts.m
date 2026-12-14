#import <Foundation/Foundation.h>

// Compile the pinned MuPDF lookup table into the app instead of pulling
// noto.o and its 24 MiB TTC dependency from each slice of libmupdf.a.
// Keep all upstream script, language, family and collection index mappings.
#define _binary_SourceHanSerif_Regular_ttc CoveHanPlaceholder
#define _binary_SourceHanSerif_Regular_ttc_size CoveHanPlaceholderSize
const unsigned char CoveHanPlaceholder[] = { 0 };
const unsigned int CoveHanPlaceholderSize = 0;
#include "../../third_party/mupdf/source/fitz/noto.c"
#undef _binary_SourceHanSerif_Regular_ttc
#undef _binary_SourceHanSerif_Regular_ttc_size

// Called before creating any context, including on render and search workers.
// MuPDF borrows builtin font bytes, so the mapping must outlive every context.
BOOL CovePrepareBundledFonts(void)
{
    static dispatch_once_t once;
    static NSData *collection;
    static unsigned int length;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"SourceHanSerif-Regular" withExtension:@"ttc"];
        if (!url) return;
        NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedAlways error:nil];
        if (data.length < 12 || data.length > INT_MAX || memcmp(data.bytes, "ttcf", 4)) return;
        for (font_entry *entry = inbuilt_fonts; entry->script != END_OF_DATA; ++entry) {
            if (entry->data == CoveHanPlaceholder) {
                collection = data;
                length = (unsigned int)data.length;
                entry->data = collection.bytes;
                entry->size = &length;
            }
        }
    });
    return collection != nil;
}
