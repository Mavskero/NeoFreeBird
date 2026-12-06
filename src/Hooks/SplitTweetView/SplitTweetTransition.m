#import "SplitTweetTransition.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <os/log.h>
#import <os/signpost.h>

@interface BHTTweetScrollAnchor ()
@property (nonatomic, weak, readwrite) UIScrollView* scrollView;
@property (nonatomic, weak) UIWindow* window;
@property (nonatomic, copy) NSIndexPath* indexPath;
@property (nonatomic) CGFloat screenY;
@property (nonatomic, readwrite) CFTimeInterval capturedAt;
@property (nonatomic) NSInteger sectionCount;
@property (nonatomic) NSInteger itemCount;
@property (nonatomic) BOOL restoring;
@end

@implementation BHTTweetScrollAnchor

+ (instancetype)anchorForCell:(UIView*)cell inList:(UIScrollView*)list {
    NSIndexPath* indexPath = nil;
    NSInteger sections = 0, items = 0;
    if ([list isKindOfClass:UITableView.class] && [cell isKindOfClass:UITableViewCell.class]) {
        UITableView* table = (UITableView*)list;
        indexPath = [table indexPathForCell:(UITableViewCell*)cell];
        sections = table.numberOfSections;
        if (indexPath) items = [table numberOfRowsInSection:indexPath.section];
    } else if ([list isKindOfClass:UICollectionView.class] && [cell isKindOfClass:UICollectionViewCell.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        indexPath = [collection indexPathForCell:(UICollectionViewCell*)cell];
        sections = collection.numberOfSections;
        if (indexPath) items = [collection numberOfItemsInSection:indexPath.section];
    }
    if (!indexPath || !list.window || list.dragging || list.decelerating) return nil;
    BHTTweetScrollAnchor* anchor = [self new];
    anchor.scrollView = list;
    anchor.window = list.window;
    anchor.indexPath = indexPath;
    anchor.screenY = CGRectGetMinY([cell convertRect:cell.bounds toView:list.window]);
    anchor.capturedAt = CACurrentMediaTime();
    anchor.sectionCount = sections;
    anchor.itemCount = items;
    return anchor;
}

+ (instancetype)anchorForTouchedView:(UIView*)view {
    UIView* cell = nil;
    BHTTweetScrollAnchor* anchor = nil;
    for (UIView* current = view; current; current = current.superview) {
        if ([current isKindOfClass:UITableViewCell.class] || [current isKindOfClass:UICollectionViewCell.class]) {
            cell = current;
        } else if ([current isKindOfClass:UITableView.class] || [current isKindOfClass:UICollectionView.class]) {
            BHTTweetScrollAnchor* candidate = [self anchorForCell:cell inList:(UIScrollView*)current];
            if (candidate) anchor = candidate;
        }
    }
    return anchor;
}

+ (instancetype)anchorInView:(UIView*)view {
    if (!view.window || view.hidden || view.alpha < 0.01) return nil;
    NSArray<UIView*>* cells = nil;
    UIView* selected = nil;
    if ([view isKindOfClass:UITableView.class]) {
        UITableView* table = (UITableView*)view;
        cells = table.visibleCells;
        NSIndexPath* selection = table.indexPathForSelectedRow;
        if (selection) selected = [table cellForRowAtIndexPath:selection];
    } else if ([view isKindOfClass:UICollectionView.class]) {
        UICollectionView* collection = (UICollectionView*)view;
        cells = collection.visibleCells;
        NSIndexPath* selection = collection.indexPathsForSelectedItems.firstObject;
        if (selection) selected = [collection cellForItemAtIndexPath:selection];
    }
    if (cells.count) {
        UIView* first = selected;
        for (UIView* cell in cells) {
            if (!first || CGRectGetMinY(cell.frame) < CGRectGetMinY(first.frame)) first = cell;
        }
        return [self anchorForCell:selected ?: first inList:(UIScrollView*)view];
    }
    BHTTweetScrollAnchor* best = nil;
    CGFloat bestArea = 0;
    for (UIView* child in view.subviews) {
        BHTTweetScrollAnchor* candidate = [self anchorInView:child];
        if (!candidate) continue;
        CGRect visible = [candidate.scrollView convertRect:candidate.scrollView.bounds toView:view.window];
        visible = CGRectIntersection(visible, view.window.bounds);
        CGFloat area = CGRectIsNull(visible) ? 0 : CGRectGetWidth(visible) * CGRectGetHeight(visible);
        if (candidate && area > bestArea) {
            best = candidate;
            bestArea = area;
        }
    }
    return best;
}

- (CGRect)itemRect {
    UIScrollView* list = self.scrollView;
    NSIndexPath* index = self.indexPath;
    if ([list isKindOfClass:UITableView.class]) {
        UITableView* table = (UITableView*)list;
        if (table.numberOfSections != self.sectionCount || index.section >= table.numberOfSections ||
            [table numberOfRowsInSection:index.section] != self.itemCount) return CGRectNull;
        return [table rectForRowAtIndexPath:index];
    }
    if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        if (collection.numberOfSections != self.sectionCount || index.section >= collection.numberOfSections ||
            [collection numberOfItemsInSection:index.section] != self.itemCount) return CGRectNull;
        UICollectionViewLayoutAttributes* attributes = [collection layoutAttributesForItemAtIndexPath:index];
        return attributes ? attributes.frame : CGRectNull;
    }
    return CGRectNull;
}

- (void)restore {
    UIScrollView* list = self.scrollView;
    if (self.restoring || !self.window || list.window != self.window || list.tracking || list.dragging || list.decelerating) return;
    self.restoring = YES;
    [UIView performWithoutAnimation:^{
        // Self-sizing lists can resolve another height estimate when the offset changes.
        for (NSUInteger pass = 0; pass < 3; pass++) {
            [list layoutIfNeeded];
            CGRect rect = [self itemRect];
            if (CGRectIsNull(rect)) break;
            CGFloat delta = CGRectGetMinY([list convertRect:rect toView:self.window]) - self.screenY;
            if (!isfinite(delta) || fabs(delta) < 0.5) break;
            CGPoint offset = list.contentOffset;
            CGFloat minimum = -list.adjustedContentInset.top;
            CGFloat maximum = MAX(minimum, list.contentSize.height - CGRectGetHeight(list.bounds) + list.adjustedContentInset.bottom);
            CGFloat target = MIN(maximum, MAX(minimum, offset.y + delta));
            if (fabs(target - offset.y) < 0.5) break;
            offset.y = target;
            [list setContentOffset:offset animated:NO];
        }
    }];
    self.restoring = NO;
}

@end

static os_log_t BHTTweetTimingLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("com.neofreebird.split", "timing"); });
    return log;
}

@interface BHTTweetOpenTrace ()
@property (nonatomic) CFTimeInterval tapTime;
@property (nonatomic) CFTimeInterval routeTime;
@property (nonatomic) CFTimeInterval layoutTime;
@property (nonatomic, weak) UIView* detailView;
@property (nonatomic, strong) CADisplayLink* displayLink;
@property (nonatomic) os_signpost_id_t signpost;
@end

@implementation BHTTweetOpenTrace

- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime {
    self = [super init];
    if (self) {
        _tapTime = tapTime;
        _routeTime = routeTime;
        _signpost = os_signpost_id_generate(BHTTweetTimingLog());
        os_signpost_interval_begin(BHTTweetTimingLog(), _signpost, "OpenTweetColumn");
    }
    return self;
}

- (void)observeFirstFrameOfView:(UIView*)view {
    self.layoutTime = CACurrentMediaTime();
    self.detailView = view;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayFrame:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)displayFrame:(CADisplayLink*)link {
    UIView* view = self.detailView;
    if (!view.window || CACurrentMediaTime() - self.routeTime > 2.0) {
        [self cancel];
        return;
    }
    CALayer* presentation = view.layer.presentationLayer;
    CGRect frame = presentation ? presentation.frame : view.frame;
    if (view.hidden || view.alpha < 0.01 || !CGRectIntersectsRect(frame, view.superview.bounds)) return;
    // The next display deadline estimates presentation; it is not a GPU fence.
    CFTimeInterval firstFrame = MAX(link.targetTimestamp, self.layoutTime);
    double beforeRoute = self.tapTime > 0 ? (self.routeTime - self.tapTime) * 1000.0 : -1.0;
    double total = self.tapTime > 0 ? (firstFrame - self.tapTime) * 1000.0 : -1.0;
    os_log_info(BHTTweetTimingLog(), "tap_to_route_ms=%{public}.2f route_to_layout_ms=%{public}.2f layout_to_frame_estimate_ms=%{public}.2f tap_to_frame_estimate_ms=%{public}.2f", beforeRoute, (self.layoutTime - self.routeTime) * 1000.0, (firstFrame - self.layoutTime) * 1000.0, total);
    os_signpost_interval_end(BHTTweetTimingLog(), self.signpost, "OpenTweetColumn", "frame_estimate_ms=%{public}.2f", (firstFrame - self.routeTime) * 1000.0);
    self.signpost = OS_SIGNPOST_ID_INVALID;
    [self.displayLink invalidate];
    self.displayLink = nil;
}

- (void)cancel {
    [self.displayLink invalidate];
    self.displayLink = nil;
    if (self.signpost != OS_SIGNPOST_ID_INVALID) {
        os_signpost_interval_end(BHTTweetTimingLog(), self.signpost, "OpenTweetColumn", "cancelled");
        self.signpost = OS_SIGNPOST_ID_INVALID;
    }
}

- (void)dealloc {
    [self cancel];
}

@end
