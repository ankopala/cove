#import "CoveDocument.h"
#include <cassert>
#include <cstdio>
#include <chrono>

// Run as a standalone process so peak RSS can be compared between builds.
int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 2);
        NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
        CoveDocument *doc = [[CoveDocument alloc] initWithContentsOfURL:url error:nil];
        assert(doc.pageCount >= 10);
        auto render = ^CGImageRef(NSInteger page, CGFloat scale, NSInteger rotation) {
            CGImageRef image = [doc renderPageAtIndex:page scale:scale rotation:rotation error:nil];
            assert(image);
            return image;
        };
        CGImageRef original = render(0, 1, 0);
        for (int rotation = 0; rotation < 360; rotation += 90) {
            CGImageRef scaled = render(0, 2, rotation);
            bool swap = rotation % 180 != 0;
            assert(CGImageGetWidth(scaled) == 2 * (swap ? CGImageGetHeight(original) : CGImageGetWidth(original)));
            assert(CGImageGetHeight(scaled) == 2 * (swap ? CGImageGetWidth(original) : CGImageGetHeight(original)));
            CGImageRelease(scaled);
        }
        using Clock = std::chrono::steady_clock;
        auto start = Clock::now();
        for (int i = 0; i < 120; ++i) {
            @autoreleasepool {
                CGImageRef image = render(i % 3, 1 + (i % 5) * 0.25, (i % 4) * 90);
                CGImageRelease(image);
            }
        }
        printf("120 re-renders: %.2f ms\n", std::chrono::duration<double, std::milli>(Clock::now()-start).count());
        for (NSInteger page = 0; page < doc.pageCount; ++page) {
            @autoreleasepool { CGImageRelease(render(page, 0.25, 0)); }
        }
        CGImageRef again = render(0, 1, 0);
        CFDataRef before = CGDataProviderCopyData(CGImageGetDataProvider(original));
        CFDataRef after = CGDataProviderCopyData(CGImageGetDataProvider(again));
        assert(CFEqual(before, after));
        CFRelease(before);
        CFRelease(after);
        CGImageRelease(original);
        CGImageRelease(again);
        [doc close];
        [doc close];
        assert(![doc renderPageAtIndex:0 scale:1 rotation:0 error:nil]);
    }
}
