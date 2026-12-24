#import "CoveSearchSession.h"

@interface CoveSearchTask : NSObject
@property (nonatomic, copy) NSString *query;
@property (nonatomic) NSUInteger generation;
@property (nonatomic, copy) CoveSearchPageProgress pageProgress;
@property (nonatomic, copy) CoveSearchCompletion completion;
@end

@implementation CoveSearchTask
@end

@implementation CoveSearchSession {
    NSURL *_documentURL;
    CoveReflowLayout _reflowLayout;
    NSCondition *_condition;
    CoveSearchTask *_pendingTask;
    NSUInteger _generation;
    BOOL _stopped;
}

- (instancetype)initWithDocumentURL:(NSURL *)url
{
    return [self initWithDocumentURL:url reflowLayout:CoveDefaultReflowLayout];
}

- (instancetype)initWithDocumentURL:(NSURL *)url
                       reflowLayout:(CoveReflowLayout)layout
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _documentURL = [url copy];
    _reflowLayout = layout;
    _condition = [[NSCondition alloc] init];
    _generation = 0;
    _stopped = NO;

    NSThread *thread = [[NSThread alloc] initWithTarget:self
                                               selector:@selector(workerLoop)
                                                 object:nil];
    thread.name = @"CoveSearchWorker";
    thread.qualityOfService = NSQualityOfServiceUserInitiated;
    [thread start];
    return self;
}

- (NSUInteger)searchForString:(NSString *)query
                 pageProgress:(CoveSearchPageProgress)pageProgress
                   completion:(CoveSearchCompletion)completion
{
    CoveSearchTask *task = [[CoveSearchTask alloc] init];
    task.query = query;
    task.pageProgress = pageProgress;
    task.completion = completion;

    [_condition lock];
    _generation += 1;
    task.generation = _generation;
    _pendingTask = task;
    NSUInteger generation = _generation;
    [_condition signal];
    [_condition unlock];
    return generation;
}

- (void)cancel
{
    [_condition lock];
    _generation += 1;
    _pendingTask = nil;
    [_condition signal];
    [_condition unlock];
}

- (void)invalidate
{
    [_condition lock];
    _stopped = YES;
    _generation += 1;
    _pendingTask = nil;
    [_condition broadcast];
    [_condition unlock];
}

- (BOOL)shouldDeliverGeneration:(NSUInteger)generation
{
    [_condition lock];
    BOOL shouldDeliver = !_stopped && generation == _generation;
    [_condition unlock];
    return shouldDeliver;
}

- (BOOL)continueTask:(CoveSearchTask *)task
{
    return [self shouldDeliverGeneration:task.generation];
}

- (void)workerLoop
{
    @autoreleasepool {
        NSError *documentError = nil;
        CoveDocument *document = [[CoveDocument alloc] initWithContentsOfURL:_documentURL
                                                                reflowLayout:_reflowLayout
                                                                       error:&documentError];
        NSInteger pageCount = document.pageCount;

        while (YES) {
            @autoreleasepool {
                [_condition lock];
                while (_pendingTask == nil && !_stopped) {
                    [_condition wait];
                }
                if (_stopped) {
                    [_condition unlock];
                    break;
                }
                CoveSearchTask *task = _pendingTask;
                [_condition unlock];

                NSInteger scannedPages = 0;
                NSInteger matchCount = 0;
                NSError *searchError = documentError;
                NSDate *start = [NSDate date];

                if (document != nil) {
                    for (NSInteger page = 0; page < pageCount; page++) {
                        if (![self continueTask:task]) {
                            break;
                        }

                        NSError *pageError = nil;
                        NSArray<CoveSearchMatch *> *matches = [document searchPageAtIndex:page
                                                                                    query:task.query
                                                                                    error:&pageError];
                        if (matches == nil) {
                            searchError = pageError;
                            break;
                        }
                        scannedPages = page + 1;
                        matchCount += (NSInteger)matches.count;

                        dispatch_async(dispatch_get_main_queue(), ^{
                            if ([self shouldDeliverGeneration:task.generation]) {
                                task.pageProgress(task.generation, page, matches);
                            }
                        });
                    }
                }

                if ([self continueTask:task]) {
                    NSTimeInterval elapsed = -start.timeIntervalSinceNow;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if ([self shouldDeliverGeneration:task.generation]) {
                            task.completion(task.generation, scannedPages, matchCount, searchError);
                            NSLog(@"Cove search generation %lu scanned %ld pages in %.1f ms (%ld matches).",
                                  (unsigned long)task.generation,
                                  (long)scannedPages,
                                  elapsed * 1000,
                                  (long)matchCount);
                        }
                    });
                }

                [_condition lock];
                if (_pendingTask == task) {
                    _pendingTask = nil;
                }
                [_condition unlock];
            }
        }

        [document close];
    }
}

- (void)dealloc
{
    [self invalidate];
}

@end
