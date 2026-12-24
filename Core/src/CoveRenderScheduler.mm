#import "CoveRenderScheduler.h"
#import "CoveDocument.h"

@interface CoveRenderTask : NSObject
@property (nonatomic) NSInteger pageIndex;
@property (nonatomic) CGFloat scale;
@property (nonatomic) NSInteger rotation;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL visiblePriority;
@property (nonatomic) NSInteger distance;
@property (nonatomic) NSUInteger sequence;
@property (nonatomic, copy) CoveRenderCompletion completion;
@end

@implementation CoveRenderTask
@end

@implementation CoveRenderScheduler {
    NSURL *_documentURL;
    CoveReflowLayout _reflowLayout;
    NSCondition *_condition;
    NSMutableArray<CoveRenderTask *> *_pendingTasks;
    NSMutableArray<NSThread *> *_workers;
    NSUInteger _generation;
    NSUInteger _nextSequence;
    BOOL _stopped;
}

- (NSUInteger)currentGeneration
{
    [_condition lock];
    NSUInteger generation = _generation;
    [_condition unlock];
    return generation;
}

- (instancetype)initWithDocumentURL:(NSURL *)url
                        workerCount:(NSUInteger)workerCount
{
    return [self initWithDocumentURL:url workerCount:workerCount reflowLayout:CoveDefaultReflowLayout];
}

- (instancetype)initWithDocumentURL:(NSURL *)url
                        workerCount:(NSUInteger)workerCount
                       reflowLayout:(CoveReflowLayout)layout
{
    self = [super init];
    if (self == nil) {
        return nil;
    }

    _documentURL = [url copy];
    _reflowLayout = layout;
    _condition = [[NSCondition alloc] init];
    _pendingTasks = [[NSMutableArray alloc] init];
    _workers = [[NSMutableArray alloc] init];
    _generation = 1;
    _nextSequence = 0;
    _stopped = NO;

    NSUInteger count = MAX(1, MIN(workerCount, 4));
    for (NSUInteger index = 0; index < count; index++) {
        NSThread *thread = [[NSThread alloc] initWithTarget:self
                                                   selector:@selector(workerLoop:)
                                                     object:@(index)];
        thread.name = [NSString stringWithFormat:@"CoveRenderWorker-%lu", (unsigned long)index];
        thread.qualityOfService = NSQualityOfServiceUserInitiated;
        [_workers addObject:thread];
        [thread start];
    }
    return self;
}

- (NSUInteger)beginNewGeneration
{
    [_condition lock];
    _generation += 1;
    [_pendingTasks removeAllObjects];
    NSUInteger generation = _generation;
    [_condition unlock];
    return generation;
}

- (void)requestPageAtIndex:(NSInteger)index
                     scale:(CGFloat)scale
                  rotation:(NSInteger)rotation
                generation:(NSUInteger)generation
           visiblePriority:(BOOL)visiblePriority
                  distance:(NSInteger)distance
                completion:(CoveRenderCompletion)completion
{
    CoveRenderTask *task = [[CoveRenderTask alloc] init];
    task.pageIndex = index;
    task.scale = scale;
    task.rotation = rotation;
    task.generation = generation;
    task.visiblePriority = visiblePriority;
    task.distance = MAX(0, distance);
    task.completion = completion;

    [_condition lock];
    if (!_stopped && generation == _generation) {
        task.sequence = _nextSequence;
        _nextSequence += 1;
        [_pendingTasks addObject:task];
        [_condition signal];
    }
    [_condition unlock];
}

- (void)invalidate
{
    [_condition lock];
    _stopped = YES;
    _generation += 1;
    [_pendingTasks removeAllObjects];
    [_condition broadcast];
    [_condition unlock];
}

- (void)workerLoop:(NSNumber *)workerNumber
{
    @autoreleasepool {
        NSError *documentError = nil;
        CoveDocument *document = [[CoveDocument alloc] initWithContentsOfURL:_documentURL
                                                                reflowLayout:_reflowLayout
                                                                       error:&documentError];

        while (YES) {
            @autoreleasepool {
                [_condition lock];
                while (_pendingTasks.count == 0 && !_stopped) {
                    [_condition wait];
                }
                if (_stopped) {
                    [_condition unlock];
                    break;
                }

                [_pendingTasks sortUsingComparator:^NSComparisonResult(CoveRenderTask *left, CoveRenderTask *right) {
                    if (left.visiblePriority != right.visiblePriority) {
                        return left.visiblePriority ? NSOrderedAscending : NSOrderedDescending;
                    }
                    if (left.distance != right.distance) {
                        return left.distance < right.distance ? NSOrderedAscending : NSOrderedDescending;
                    }
                    if (left.sequence == right.sequence) {
                        return NSOrderedSame;
                    }
                    return left.sequence < right.sequence ? NSOrderedAscending : NSOrderedDescending;
                }];

                CoveRenderTask *task = _pendingTasks.firstObject;
                [_pendingTasks removeObjectAtIndex:0];
                [_condition unlock];

                NSError *renderError = documentError;
                CGImageRef image = NULL;
                if (document != nil) {
                    image = [document renderPageAtIndex:task.pageIndex
                                                  scale:task.scale
                                               rotation:task.rotation
                                                  error:&renderError];
                }

                dispatch_async(dispatch_get_main_queue(), ^{
                    [_condition lock];
                    BOOL shouldDeliver = !_stopped && task.generation == _generation;
                    [_condition unlock];
                    if (shouldDeliver) {
                        task.completion(task.pageIndex, task.generation, image, renderError);
                    }
                    if (image != NULL) {
                        CGImageRelease(image);
                    }
                });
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
