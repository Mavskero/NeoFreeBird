#import "SplitTweetTransition.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <os/log.h>
#import <os/signpost.h>

void BHTPerformWithoutAnimation(void (^actions)(void)) {
    if (!actions) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:actions];
    [CATransaction commit];
}

// X's timeline hierarchy defers two steps after its container width changes:
// 1. LegacyPagingViewController invalidates its horizontal UICollectionViewLayout
//    in viewDidLayoutSubviews without calling layoutIfNeeded, leaving the active
//    page cell at the previous width until a later layout pass.
// 2. TFNDataViewController responds to layoutMetricsDidChange:to: with an async
//    0s timer (setNeedsReloadData:YES), while inner T1StandardStatusView instances
//    immediately re-wrap to the new width inside stale row heights.
// Walking the visible subtree top-down flushes both synchronously before the
// frame commits, so the left column never paints stale heights or reloads mid-slide.
static void BHTFlushSplitSubtree(UIView* view, NSMutableSet<UIViewController*>* flushed, NSUInteger depth) {
    if (!view || depth > 48 || view.hidden || view.alpha < 0.01) return;
    [view layoutIfNeeded];
    id responder = view.nextResponder;
    if ([responder isKindOfClass:UIViewController.class]) {
        UIViewController* controller = (UIViewController*)responder;
        if (controller.viewIfLoaded == view && ![flushed containsObject:controller]) {
            [flushed addObject:controller];
            SEL reload = NSSelectorFromString(@"reloadDataIfNeeded");
            Class dataViewControllerClass = NSClassFromString(@"TFNDataViewController");
            if ((!dataViewControllerClass || [controller isKindOfClass:dataViewControllerClass]) &&
                [controller respondsToSelector:reload]) {
                ((void (*)(id, SEL))objc_msgSend)(controller, reload);
                [view layoutIfNeeded];
            }
        }
    }
    BOOL clipScroll = [view isKindOfClass:UIScrollView.class] && view.clipsToBounds;
    CGRect visibleBounds = view.bounds;
    NSArray<UIView*>* subviews = [view.subviews copy];
    for (UIView* child in subviews) {
        if (clipScroll && !CGRectIsEmpty(child.frame) && !CGRectIntersectsRect(child.frame, visibleBounds)) {
            continue;
        }
        BHTFlushSplitSubtree(child, flushed, depth + 1);
    }
}

void BHTFlushSplitColumnView(UIView* rootView) {
    if (!rootView) return;
    NSMutableSet<UIViewController*>* flushed = [NSMutableSet set];
    BHTPerformWithoutAnimation(^{
        BHTFlushSplitSubtree(rootView, flushed, 0);
    });
}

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

+ (BOOL)isVerticalList:(UIScrollView*)scrollView {
    if ([scrollView isKindOfClass:UITableView.class]) return YES;
    if (![scrollView isKindOfClass:UICollectionView.class]) return NO;
    UICollectionView* collection = (UICollectionView*)scrollView;
    if (collection.pagingEnabled) return NO;
    if ([collection.collectionViewLayout isKindOfClass:UICollectionViewFlowLayout.class]) {
        UICollectionViewFlowLayout* flow = (UICollectionViewFlowLayout*)collection.collectionViewLayout;
        if (flow.scrollDirection == UICollectionViewScrollDirectionHorizontal) return NO;
    }
    CGSize bounds = collection.bounds.size;
    CGSize content = collection.contentSize;
    if (content.width > bounds.width + 1.0 && content.height <= bounds.height + 1.0) return NO;
    return YES;
}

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
            UIScrollView* list = (UIScrollView*)current;
            if ([self isVerticalList:list]) {
                BHTTweetScrollAnchor* candidate = [self anchorForCell:cell inList:list];
                if (candidate) anchor = candidate;
            }
            cell = nil;
        }
    }
    return anchor;
}

+ (instancetype)anchorInView:(UIView*)view {
    if (!view.window || view.hidden || view.alpha < 0.01) return nil;
    if ([view isKindOfClass:UIScrollView.class] && [self isVerticalList:(UIScrollView*)view]) {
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
    }
    BOOL clipScroll = [view isKindOfClass:UIScrollView.class] && view.clipsToBounds;
    CGRect visibleBounds = view.bounds;
    BHTTweetScrollAnchor* best = nil;
    CGFloat bestArea = 0;
    for (UIView* child in view.subviews) {
        if (clipScroll && !CGRectIsEmpty(child.frame) && !CGRectIntersectsRect(child.frame, visibleBounds)) {
            continue;
        }
        BHTTweetScrollAnchor* candidate = [self anchorInView:child];
        if (!candidate) continue;
        CGRect visible = [candidate.scrollView convertRect:candidate.scrollView.bounds toView:view.window];
        visible = CGRectIntersection(visible, view.window.bounds);
        CGFloat area = CGRectIsNull(visible) ? 0 : CGRectGetWidth(visible) * CGRectGetHeight(visible);
        if (area > bestArea) {
            best = candidate;
            bestArea = area;
        }
    }
    return best;
}

- (UIView*)currentCell {
    UIScrollView* list = self.scrollView;
    NSIndexPath* index = self.indexPath;
    if (!list || !index || !list.window) return nil;
    UIView* cell = nil;
    if ([list isKindOfClass:UITableView.class]) {
        UITableView* table = (UITableView*)list;
        if (table.numberOfSections != self.sectionCount || index.section >= table.numberOfSections ||
            [table numberOfRowsInSection:index.section] != self.itemCount) return nil;
        cell = [table cellForRowAtIndexPath:index];
    } else if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        if (collection.numberOfSections != self.sectionCount || index.section >= collection.numberOfSections ||
            [collection numberOfItemsInSection:index.section] != self.itemCount) return nil;
        cell = [collection cellForItemAtIndexPath:index];
    }
    return cell;
}

- (instancetype)refreshedAnchor {
    UIScrollView* list = self.scrollView;
    UIView* cell = [self currentCell];
    if (!cell) return nil;
    CGRect visible = CGRectIntersection([cell convertRect:cell.bounds toView:list.window], list.window.bounds);
    if (CGRectIsNull(visible) || CGRectGetHeight(visible) < 1.0) return nil;
    return [BHTTweetScrollAnchor anchorForCell:cell inList:list];
}

- (CGRect)itemRect {
    UIScrollView* list = self.scrollView;
    UIView* cell = [self currentCell];
    if (cell) return [cell convertRect:cell.bounds toView:list];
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
    BHTPerformWithoutAnimation(^{
        // Self-sizing lists can resolve another height estimate when the offset changes.
        for (NSUInteger pass = 0; pass < 4; pass++) {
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
        [list layoutIfNeeded];
    });
    self.restoring = NO;
}

@end

// Some feeds center the entire cell, others center only the status view inside it.
static UIView* BHTFirstVisibleLandmark(UIView* view, Class kind) {
    if (view.hidden || view.alpha < 0.01) return nil;
    if ([view isKindOfClass:kind] && !CGRectIsEmpty(view.bounds)) return view;
    for (UIView* child in view.subviews) {
        UIView* landmark = BHTFirstVisibleLandmark(child, kind);
        if (landmark) return landmark;
    }
    return nil;
}

// Only wait for short-lived changes that can move or duplicate a visible row.
// A looping video or loading indicator must not hold the handoff open.
static BOOL BHTMovesRowContent(CAAnimation* animation) {
    if (animation.repeatCount > 1 || animation.repeatDuration > 1) return NO;
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation* child in ((CAAnimationGroup*)animation).animations) {
            if (BHTMovesRowContent(child)) return YES;
        }
    }
    if ([animation isKindOfClass:CATransition.class]) return YES;
    if (![animation isKindOfClass:CAPropertyAnimation.class]) return NO;
    NSString* path = ((CAPropertyAnimation*)animation).keyPath;
    return [path hasPrefix:@"position"] || [path hasPrefix:@"bounds"] ||
           [path hasPrefix:@"transform"] || [path isEqualToString:@"opacity"];
}

static BOOL BHTFeedIsAnimating(UIView* view) {
    if (view.hidden) return NO;
    for (NSString* key in view.layer.animationKeys) {
        if (BHTMovesRowContent([view.layer animationForKey:key])) return YES;
    }
    // Outgoing cells and snapshots can be siblings of the selected cell.
    for (UIView* child in view.subviews) {
        if (view.clipsToBounds && !CGRectIntersectsRect(child.frame, view.bounds)) continue;
        if (BHTFeedIsAnimating(child)) return YES;
    }
    return NO;
}

@implementation BHTTweetColumnCover {
    UIView* _snapshot;
    Class _landmarkClass;
    CGFloat _initialX;
    BHTTweetScrollAnchor* _revealAnchor;
    CADisplayLink* _settleLink;
    CFTimeInterval _deadline;
    NSUInteger _stableFrames;
}

+ (instancetype)captureContent:(UIView*)content inContainer:(UIView*)container anchor:(BHTTweetScrollAnchor*)anchor {
    if (!content.window || content.window != container.window || CGRectIsEmpty(content.bounds)) return nil;
    UIView* snapshot = [content snapshotViewAfterScreenUpdates:NO];
    if (!snapshot) return nil;
    BHTTweetColumnCover* cover = [[self alloc] initWithFrame:[content convertRect:content.bounds toView:container]];
    cover.clipsToBounds = YES;
    cover.userInteractionEnabled = NO;
    cover.accessibilityElementsHidden = YES;
    UIColor* background = anchor.scrollView.backgroundColor ?: content.backgroundColor;
    cover.backgroundColor = background && CGColorGetAlpha(background.CGColor) == 1 ? background : UIColor.systemBackgroundColor;
    cover->_snapshot = snapshot;
    snapshot.frame = cover.bounds;
    snapshot.autoresizingMask = UIViewAutoresizingNone;
    [cover addSubview:snapshot];
    UIView* cell = [anchor currentCell];
    UIView* landmark = nil;
    for (NSString* name in @[@"TFNAvatarImageView", @"T1StandardStatusView", @"UILabel"]) {
        Class kind = NSClassFromString(name);
        if (kind && (landmark = BHTFirstVisibleLandmark(cell, kind))) {
            cover->_landmarkClass = kind;
            break;
        }
    }
    landmark = landmark ?: cell;
    cover->_initialX = landmark ? CGRectGetMinX([landmark convertRect:landmark.bounds toView:content]) : NAN;
    return cover;
}

- (void)moveToContent:(UIView*)content anchor:(BHTTweetScrollAnchor*)anchor {
    UIView* cell = [anchor currentCell];
    UIView* landmark = _landmarkClass ? BHTFirstVisibleLandmark(cell, _landmarkClass) : cell;
    CGFloat dx = 0;
    if (landmark && isfinite(_initialX)) {
        dx = CGRectGetMinX([landmark convertRect:landmark.bounds toView:content]) - _initialX;
    }
    self.frame = [content convertRect:content.bounds toView:self.superview];
    _snapshot.transform = CGAffineTransformMakeTranslation(dx, 0);
}

+ (void)dismissInContainer:(UIView*)container {
    for (UIView* view in container.subviews) {
        if ([view isKindOfClass:self]) [view removeFromSuperview];
    }
}

- (void)revealWhenSettled:(BHTTweetScrollAnchor*)anchor {
    if (!anchor.scrollView.window || !self.window) {
        [self removeFromSuperview];
        return;
    }
    _revealAnchor = anchor;
    _deadline = CACurrentMediaTime() + 0.35;
    _settleLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(checkLayout:)];
    [_settleLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)checkLayout:(CADisplayLink*)link {
    UIScrollView* list = _revealAnchor.scrollView;
    if (!list || list.window != self.window || list.tracking || list.dragging || list.decelerating) {
        [self removeFromSuperview];
        return;
    }
    CGFloat oldOffset = list.contentOffset.y;
    [_revealAnchor restore];
    BOOL moving = fabs(list.contentOffset.y - oldOffset) >= 0.5 || BHTFeedIsAnimating(list);
    _stableFrames = moving ? 0 : _stableFrames + 1;
    if (_stableFrames >= 2 || CACurrentMediaTime() >= _deadline) [self removeFromSuperview];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [_settleLink invalidate];
        _settleLink = nil;
        _revealAnchor = nil;
    }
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
