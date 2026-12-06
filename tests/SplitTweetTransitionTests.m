#import <QuartzCore/QuartzCore.h>
#import "Hooks/SplitTweetView/SplitTweetView.h"

// The test app uses the production host, layout flush, and anchor against:
// 1) a plain self-sizing UIKit feed, and
// 2) an X-fidelity horizontal UICollectionView pager (LegacyPagingViewController)
//    hosting TFNDataViewController-like feeds that defer width reloads onto a 0s timer
//    while inner status views re-wrap immediately and hold standalone CALayer sublayers.
@implementation BHTSettings
+ (BOOL)boolForKey:(NSString*)key {
    return YES;
}
@end

@implementation BHTSplitTweetState
- (void)scheduleUpdate {
}
@end

#pragma mark - X-fidelity mock cell & TFNDataViewController

@interface MockStatusCell : UITableViewCell
@property (nonatomic, strong) UILabel* bodyLabel;
@property (nonatomic, strong) CALayer* mediaCardLayer;
@property (nonatomic) CGFloat appliedMetricsWidth;
@property (nonatomic) CGFloat requiredHeightForAppliedWidth;
@end

@implementation MockStatusCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString*)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;
        _bodyLabel = [UILabel new];
        _bodyLabel.numberOfLines = 0;
        _bodyLabel.font = [UIFont systemFontOfSize:20];
        [self.contentView addSubview:_bodyLabel];
        _mediaCardLayer = [CALayer layer];
        _mediaCardLayer.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.18].CGColor;
        _mediaCardLayer.cornerRadius = 8.0;
        [self.contentView.layer addSublayer:_mediaCardLayer];
    }
    return self;
}

+ (CGFloat)heightForText:(NSString*)text width:(CGFloat)width {
    CGFloat contentWidth = MAX(100.0, width - 44.0);
    CGRect box = [text boundingRectWithSize:CGSizeMake(contentWidth, CGFLOAT_MAX)
                                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                 attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:20]}
                                    context:nil];
    return ceil(box.size.height) + 28.0 + 44.0;
}

- (void)applyMetricsWidth:(CGFloat)width {
    self.appliedMetricsWidth = width;
    CGFloat contentWidth = MAX(100.0, width - 44.0);
    CGSize fit = [self.bodyLabel sizeThatFits:CGSizeMake(contentWidth, CGFLOAT_MAX)];
    self.requiredHeightForAppliedWidth = ceil(fit.height) + 28.0 + 44.0;
    self.bodyLabel.frame = CGRectMake(22.0, 14.0, contentWidth, ceil(fit.height));
    // Non-view CALayer sublayer: changes to frame/bounds animate implicitly for 0.25s
    // unless CATransaction.disableActions is YES.
    self.mediaCardLayer.frame = CGRectMake(22.0, CGRectGetMaxY(self.bodyLabel.frame) + 8.0, contentWidth, 30.0);
}

@end

@interface MockTFNDataViewController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView* tableView;
@property (nonatomic) NSInteger pageIndex;
@property (nonatomic) NSInteger rowCount;
@property (nonatomic) CGFloat cachedLayoutWidth;
@property (nonatomic) BOOL needsReload;
@property (nonatomic, strong) NSTimer* asyncUpdatesTimer;
@property (nonatomic, strong) NSIndexPath* savedTopIndexPath;
@property (nonatomic) CGFloat savedTopDelta;
@property (nonatomic) NSInteger asyncTimerFireCount;
@property (nonatomic, strong) NSMutableDictionary<NSNumber*, NSNumber*>* cachedHeights;
@end

@implementation MockTFNDataViewController

- (instancetype)initWithPageIndex:(NSInteger)pageIndex {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _pageIndex = pageIndex;
        _rowCount = 70;
        _cachedHeights = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStylePlain];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.estimatedRowHeight = 140.0;
    self.tableView.contentInset = UIEdgeInsetsMake(11, 0, 19, 0);
    [self.view addSubview:self.tableView];
}

- (NSString*)textForRow:(NSInteger)row {
    NSMutableString* text = [NSMutableString stringWithFormat:@"Page %ld · Post %ld — author\n", (long)self.pageIndex, (long)row];
    for (NSInteger line = 0; line < 2 + row % 5; line++)
        [text appendString:@"Variable-height text wraps when the detail column opens. 比特币一夜从52000跌到42000。 "];
    return text;
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) return;
    if (self.cachedLayoutWidth <= 0) {
        self.cachedLayoutWidth = width;
        return;
    }
    if (fabs(width - self.cachedLayoutWidth) > 0.5) {
        // Mirror T1StandardStatusView -layoutMetricsDidChange:to: (immediate inner reflow)
        // combined with TFNDataViewController -layoutMetricsDidChange:to: (deferred 0s timer reload).
        for (MockStatusCell* cell in self.tableView.visibleCells) {
            [cell applyMetricsWidth:width];
        }
        [self setNeedsReloadData:YES];
    }
}

- (void)setNeedsReloadData:(BOOL)includeCellLayouts {
    if (self.needsReload) return;
    self.needsReload = YES;
    NSIndexPath* top = self.tableView.indexPathsForVisibleRows.firstObject;
    if (top) {
        self.savedTopIndexPath = top;
        CGRect rect = [self.tableView rectForRowAtIndexPath:top];
        self.savedTopDelta = rect.origin.y - self.tableView.contentOffset.y;
    }
    if (!self.asyncUpdatesTimer) {
        self.asyncUpdatesTimer = [NSTimer scheduledTimerWithTimeInterval:0.0
                                                                  target:self
                                                                selector:@selector(tfn_dynamic_performAsyncUpdates)
                                                                userInfo:nil
                                                                 repeats:NO];
    }
}

- (void)tfn_dynamic_performAsyncUpdates {
    [self.asyncUpdatesTimer invalidate];
    self.asyncUpdatesTimer = nil;
    self.asyncTimerFireCount++;
    [self reloadDataIfNeeded];
}

- (void)reloadDataIfNeeded {
    if (!self.needsReload || !self.isViewLoaded) return;
    [self.asyncUpdatesTimer invalidate];
    self.asyncUpdatesTimer = nil;
    self.needsReload = NO;
    self.cachedLayoutWidth = CGRectGetWidth(self.view.bounds);
    [self.cachedHeights removeAllObjects];
    NSIndexPath* saved = self.savedTopIndexPath;
    CGFloat delta = self.savedTopDelta;
    self.savedTopIndexPath = nil;
    [self.tableView reloadData];
    // Mirror TFNDataViewController -restoreScrollPosition: restoring top cell (NOT tapped cell).
    if (saved && saved.row < self.rowCount) {
        CGRect rect = [self.tableView rectForRowAtIndexPath:saved];
        CGPoint offset = self.tableView.contentOffset;
        offset.y = MAX(-self.tableView.adjustedContentInset.top, rect.origin.y - delta);
        [self.tableView setContentOffset:offset animated:NO];
    }
}

- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return self.rowCount;
}

- (CGFloat)tableView:(UITableView*)tableView heightForRowAtIndexPath:(NSIndexPath*)indexPath {
    NSNumber* cached = self.cachedHeights[@(indexPath.row)];
    if (cached) return cached.doubleValue;
    CGFloat width = self.cachedLayoutWidth > 0 ? self.cachedLayoutWidth : CGRectGetWidth(tableView.bounds);
    CGFloat height = [MockStatusCell heightForText:[self textForRow:indexPath.row] width:width];
    self.cachedHeights[@(indexPath.row)] = @(height);
    return height;
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    MockStatusCell* cell = [tableView dequeueReusableCellWithIdentifier:@"status"];
    if (!cell) cell = [[MockStatusCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"status"];
    cell.bodyLabel.text = [self textForRow:indexPath.row];
    CGFloat width = self.cachedLayoutWidth > 0 ? self.cachedLayoutWidth : CGRectGetWidth(tableView.bounds);
    [cell applyMetricsWidth:width];
    return cell;
}

@end

#pragma mark - X-fidelity mock horizontal UICollectionView pager (LegacyPagingViewController)

@interface MockLegacyPagingViewController : UIViewController <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout>
@property (nonatomic, strong) UICollectionView* collectionView;
@property (nonatomic, strong) NSArray<MockTFNDataViewController*>* pages;
@property (nonatomic) NSInteger selectedIndex;
@property (nonatomic) CGSize lastLayoutSize;
@end

@implementation MockLegacyPagingViewController

- (instancetype)initWithPages:(NSArray<MockTFNDataViewController*>*)pages selectedIndex:(NSInteger)selectedIndex {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _pages = pages;
        _selectedIndex = selectedIndex;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Home (For You / Following)";
    UICollectionViewFlowLayout* layout = [UICollectionViewFlowLayout new];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.minimumLineSpacing = 0;
    layout.minimumInteritemSpacing = 0;
    self.collectionView = [[UICollectionView alloc] initWithFrame:self.view.bounds collectionViewLayout:layout];
    self.collectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.collectionView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.collectionView.pagingEnabled = YES;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.backgroundColor = UIColor.systemBackgroundColor;
    [self.collectionView registerClass:UICollectionViewCell.class forCellWithReuseIdentifier:@"page"];
    [self.view addSubview:self.collectionView];
    for (MockTFNDataViewController* page in self.pages) {
        [self addChildViewController:page];
        [page didMoveToParentViewController:self];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.collectionView.bounds.size;
    if (!CGSizeEqualToSize(size, self.lastLayoutSize) && size.width > 0) {
        self.lastLayoutSize = size;
        // Exact mirror of _TtC10TFNUISwift26LegacyPagingViewController -viewDidLayoutSubviews:
        // invalidates layout and updates contentOffset WITHOUT calling [collectionView layoutIfNeeded].
        [self.collectionView.collectionViewLayout invalidateLayout];
        [self.collectionView setContentOffset:CGPointMake(size.width * self.selectedIndex, 0) animated:NO];
    }
}

- (NSInteger)collectionView:(UICollectionView*)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.pages.count;
}

- (CGSize)collectionView:(UICollectionView*)collectionView
                    layout:(UICollectionViewLayout*)collectionViewLayout
    sizeForItemAtIndexPath:(NSIndexPath*)indexPath {
    return collectionView.bounds.size;
}

- (UICollectionViewCell*)collectionView:(UICollectionView*)collectionView cellForItemAtIndexPath:(NSIndexPath*)indexPath {
    UICollectionViewCell* cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"page" forIndexPath:indexPath];
    MockTFNDataViewController* page = self.pages[indexPath.item];
    if (page.view.superview != cell.contentView) {
        [page.view removeFromSuperview];
        page.view.frame = cell.contentView.bounds;
        page.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [cell.contentView addSubview:page.view];
    }
    return cell;
}

@end

#pragma mark - Test Runner App

@interface SplitTestApp : UIResponder <UIApplicationDelegate, UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow* window;
@property (nonatomic, strong) BHTSplitTweetHostController* host;
@property (nonatomic, strong) MockLegacyPagingViewController* pager;
@property (nonatomic, strong) MockTFNDataViewController* activeFeed;
@property (nonatomic, strong) CADisplayLink* link;
@property (nonatomic, strong) NSMutableArray* results;
@property (nonatomic, strong) NSIndexPath* clicked;
@property (nonatomic) NSInteger phase;
@property (nonatomic) NSInteger frames;
@property (nonatomic) CGFloat originalY;
@property (nonatomic) CGFloat maxOpenDrift;
@property (nonatomic) CGFloat maxCloseDrift;
@property (nonatomic) NSInteger staleLayoutFrames;
@property (nonatomic) NSInteger implicitLayerAnimCount;
@property (nonatomic) CGFloat maxDetailOvershoot;
@property (nonatomic) BOOL midScreenshotTaken;
@property (nonatomic) CFTimeInterval startedAt;
@property (nonatomic) double firstFrameMs;
@property (nonatomic) double warmFirstFrameMs;
@end

@implementation SplitTestApp

- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options {
    MockTFNDataViewController* forYou = [[MockTFNDataViewController alloc] initWithPageIndex:0];
    MockTFNDataViewController* following = [[MockTFNDataViewController alloc] initWithPageIndex:1];
    // Start on Page 1 ("Following") to exercise horizontal pager offset & page-0 overlap too!
    self.pager = [[MockLegacyPagingViewController alloc] initWithPages:@[forYou, following] selectedIndex:1];
    self.activeFeed = following;
    UINavigationController* primary = [[UINavigationController alloc] initWithRootViewController:self.pager];
    // Wrap in a plain container VC (like X's T1TabbedContainerViewController, whose view has clipsToBounds = NO).
    UIViewController* tabbedContainer = [UIViewController new];
    [tabbedContainer addChildViewController:primary];
    primary.view.frame = tabbedContainer.view.bounds;
    primary.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [tabbedContainer.view addSubview:primary.view];
    [primary didMoveToParentViewController:tabbedContainer];
    UIViewController* detail = [UIViewController new];
    detail.title = @"Detail column";
    detail.view.backgroundColor = UIColor.secondarySystemBackgroundColor;
    UINavigationController* navigation = [[UINavigationController alloc] initWithRootViewController:detail];
    self.host = [[BHTSplitTweetHostController alloc] initWithContent:tabbedContainer detail:navigation];
    BHTSplitTweetState* state = [BHTSplitTweetState new];
    state.glassHost = self.host;
    objc_setAssociatedObject(self.host, &BHTSplitTweetStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSCAssert(BHTTweetState(self.host) == state, @"State key must be shared across compilation units");
    self.results = [NSMutableArray array];
    self.clicked = [NSIndexPath indexPathForRow:20 inSection:0];
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.backgroundColor = UIColor.systemBackgroundColor;
    self.window.rootViewController = self.host;
    [self.window makeKeyAndVisible];
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (CGFloat)rowY {
    return CGRectGetMinY([self.activeFeed.tableView convertRect:[self.activeFeed.tableView rectForRowAtIndexPath:self.clicked] toView:self.window]);
}

- (void)inspectActiveFeedForStaleState {
    CGFloat expectedWidth = CGRectGetWidth(self.host.content.view.bounds);
    BOOL stale = self.activeFeed.needsReload ||
                 fabs(CGRectGetWidth(self.activeFeed.tableView.bounds) - expectedWidth) > 1.0 ||
                 fabs(self.activeFeed.cachedLayoutWidth - expectedWidth) > 1.0;
    for (MockStatusCell* cell in self.activeFeed.tableView.visibleCells) {
        if (cell.requiredHeightForAppliedWidth > CGRectGetHeight(cell.bounds) + 1.0) {
            stale = YES;
        }
        if (cell.mediaCardLayer.animationKeys.count > 0) {
            self.implicitLayerAnimCount += (NSInteger)cell.mediaCardLayer.animationKeys.count;
        }
    }
    if (stale) self.staleLayoutFrames++;
}

- (void)record:(NSString*)name passed:(BOOL)passed extra:(NSDictionary*)extra {
    NSMutableDictionary* entry = [NSMutableDictionary dictionaryWithDictionary:@{@"test": name, @"passed": @(passed)}];
    if (extra) [entry addEntriesFromDictionary:extra];
    [self.results addObject:entry];
}

- (void)record:(NSString*)name drift:(CGFloat)drift {
    [self record:name passed:(isfinite(drift) && drift < 1.0) extra:@{@"max_anchor_drift_points": @(drift)}];
}

- (void)screenshot:(NSString*)name {
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.window.bounds];
    UIImage* image = [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        [self.window drawViewHierarchyInRect:self.window.bounds afterScreenUpdates:NO];
    }];
    NSString* documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [UIImagePNGRepresentation(image) writeToFile:[documents stringByAppendingPathComponent:name] atomically:YES];
}

- (void)frame:(CADisplayLink*)link {
    if (!self.host.appeared) return;
    self.frames++;
    if (self.phase == 0) {
        [self.pager.collectionView layoutIfNeeded];
        [self.activeFeed.tableView layoutIfNeeded];
        [self.activeFeed.tableView scrollToRowAtIndexPath:self.clicked atScrollPosition:UITableViewScrollPositionTop animated:NO];
        [self.activeFeed.tableView layoutIfNeeded];
        CGPoint offset = self.activeFeed.tableView.contentOffset;
        offset.y += [self rowY] - 280.0;
        self.activeFeed.tableView.contentOffset = offset;
        [self.activeFeed.tableView selectRowAtIndexPath:self.clicked animated:NO scrollPosition:UITableViewScrollPositionNone];
        self.phase = 1;
        self.frames = 0;
    } else if (self.phase == 1 && self.frames >= 4) {
        self.originalY = [self rowY];
        UITableViewCell* cell = [self.activeFeed.tableView cellForRowAtIndexPath:self.clicked];
        NSCAssert(cell != nil, @"Clicked row must be visible on page 1");
        BHTTweetScrollAnchor* touchedAnchor = [BHTTweetScrollAnchor anchorForTouchedView:cell.contentView];
        BHTTweetScrollAnchor* fallbackAnchor = [BHTTweetScrollAnchor anchorInView:self.host.content.view];
        BOOL anchorsVerticalFeed = (touchedAnchor.scrollView == self.activeFeed.tableView &&
                                    fallbackAnchor.scrollView == self.activeFeed.tableView);
        [self record:@"anchors_vertical_feed_inside_horizontal_pager"
              passed:anchorsVerticalFeed
               extra:@{
                   @"touched_scroll_class": NSStringFromClass(touchedAnchor.scrollView.class ?: NSObject.class),
                   @"fallback_scroll_class": NSStringFromClass(fallbackAnchor.scrollView.class ?: NSObject.class)
               }];
        self.host.columnAnchor = touchedAnchor;
        [self screenshot:@"before.png"];
        self.activeFeed.asyncTimerFireCount = 0;
        self.staleLayoutFrames = 0;
        self.implicitLayerAnimCount = 0;
        self.maxDetailOvershoot = 0;
        self.startedAt = CACurrentMediaTime();
        BHTTweetOpenTrace* trace = [[BHTTweetOpenTrace alloc] initWithTapTime:self.startedAt routeTime:self.startedAt];
        [self.host setDetailVisible:YES animated:YES completion:nil];
        [trace observeFirstFrameOfView:self.host.detail.view];
        objc_setAssociatedObject(self.host.detail, @selector(frame:), trace, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Inspect immediately after setDetailVisible: returns (Frame 0, before CA commit!)
        [self inspectActiveFeedForStaleState];
        BOOL clipped = self.host.content.view.clipsToBounds && self.host.detail.view.clipsToBounds;
        [self record:@"columns_clip_to_bounds"
              passed:clipped
               extra:@{
                   @"content_clips": @(self.host.content.view.clipsToBounds),
                   @"detail_clips": @(self.host.detail.view.clipsToBounds)
               }];
        self.maxOpenDrift = fabs([self rowY] - self.originalY);
        self.phase = 2;
        self.frames = 0;
    } else if (self.phase == 2) {
        [self inspectActiveFeedForStaleState];
        self.maxOpenDrift = MAX(self.maxOpenDrift, fabs([self rowY] - self.originalY));
        CALayer* layer = self.host.detail.view.layer.presentationLayer;
        CGFloat restingDetailX = CGRectGetMaxX(self.host.content.view.frame) + CGRectGetWidth(self.host.divider.bounds);
        if (layer) {
            if (self.firstFrameMs == 0 && CGRectIntersectsRect(layer.frame, self.host.view.bounds)) {
                self.firstFrameMs = (link.targetTimestamp - self.startedAt) * 1000.0;
            }
            CGFloat overshoot = restingDetailX - CGRectGetMinX(layer.frame);
            if (overshoot > self.maxDetailOvershoot) self.maxDetailOvershoot = overshoot;
        }
        if (!self.midScreenshotTaken && self.frames == 2) {
            self.midScreenshotTaken = YES;
            [self screenshot:@"mid_open.png"];
        }
        if (!self.host.columnAnimator) {
            [self record:@"animated_open_clicked_row" drift:self.maxOpenDrift];
            [self record:@"zero_stale_left_frames_on_open"
                  passed:(self.staleLayoutFrames == 0 && self.activeFeed.asyncTimerFireCount == 0)
                   extra:@{
                       @"stale_frames": @(self.staleLayoutFrames),
                       @"async_timer_fires": @(self.activeFeed.asyncTimerFireCount)
                   }];
            [self record:@"zero_implicit_calayer_animations"
                  passed:(self.implicitLayerAnimCount == 0)
                   extra:@{@"implicit_layer_animations": @(self.implicitLayerAnimCount)}];
            [self record:@"zero_detail_spring_overshoot"
                  passed:(self.maxDetailOvershoot < 0.5)
                   extra:@{@"max_overshoot_points": @(self.maxDetailOvershoot)}];
            [self screenshot:@"open.png"];
            self.staleLayoutFrames = 0;
            self.activeFeed.asyncTimerFireCount = 0;
            [self.host setDetailVisible:NO animated:YES completion:nil];
            self.phase = 3;
        }
    } else if (self.phase == 3) {
        [self inspectActiveFeedForStaleState];
        self.maxCloseDrift = MAX(self.maxCloseDrift, fabs([self rowY] - self.originalY));
        if (!self.host.columnAnimator) {
            [self record:@"animated_close_clicked_row" drift:self.maxCloseDrift];
            [self record:@"zero_stale_left_frames_on_close"
                  passed:(self.staleLayoutFrames == 0 && self.activeFeed.asyncTimerFireCount == 0)
                   extra:@{
                       @"stale_frames": @(self.staleLayoutFrames),
                       @"async_timer_fires": @(self.activeFeed.asyncTimerFireCount)
                   }];
            CGFloat drift = 0;
            for (NSUInteger repeat = 0; repeat < 8; repeat++) {
                self.host.columnAnchor = [BHTTweetScrollAnchor anchorForTouchedView:[self.activeFeed.tableView cellForRowAtIndexPath:self.clicked]];
                [self.host setDetailVisible:YES animated:NO completion:nil];
                drift = MAX(drift, fabs([self rowY] - self.originalY));
                [self.host setDetailVisible:NO animated:NO completion:nil];
                drift = MAX(drift, fabs([self rowY] - self.originalY));
            }
            [self record:@"repeated_without_animation" drift:drift];
            self.startedAt = CACurrentMediaTime();
            [self.host setDetailVisible:YES animated:YES completion:nil];
            self.phase = 4;
        }
    } else if (self.phase == 4) {
        CALayer* layer = self.host.detail.view.layer.presentationLayer;
        if (!layer || !CGRectIntersectsRect(layer.frame, self.host.view.bounds)) return;
        self.warmFirstFrameMs = (link.targetTimestamp - self.startedAt) * 1000.0;
        [self.host setDetailVisible:NO animated:YES completion:nil];
        [self.host setDetailVisible:YES animated:YES completion:nil];
        [self.host finishColumnAnimation];
        [self.host setDetailVisible:NO animated:NO completion:nil];
        [self record:@"interrupted_open_close_open" drift:fabs([self rowY] - self.originalY)];
        BHTTweetScrollAnchor* stale = [BHTTweetScrollAnchor anchorForTouchedView:[self.activeFeed.tableView cellForRowAtIndexPath:self.clicked]];
        self.activeFeed.rowCount = 0;
        [self.activeFeed.tableView reloadData];
        [self.activeFeed.tableView layoutIfNeeded];
        [stale restore];
        [self record:@"removed_row_is_ignored" passed:YES extra:nil];
        [self.link invalidate];
        self.link = nil;
        BOOL passed = YES;
        for (NSDictionary* result in self.results)
            passed = passed && [result[@"passed"] boolValue];
        NSDictionary* report = @{
            @"passed": @(passed),
            @"results": self.results,
            @"first_frame_estimate_ms": @(self.firstFrameMs),
            @"warm_first_frame_estimate_ms": @(self.warmFirstFrameMs),
            @"initial_clicked_y": @(self.originalY),
            @"screen_width": @(self.window.bounds.size.width)
        };
        NSData* data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
        NSString* documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        [data writeToFile:[documents stringByAppendingPathComponent:@"results.json"] atomically:YES];
        NSLog(@"SPLIT_TEST_RESULTS %@", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
        exit(passed ? 0 : 1);
    }
}

@end

int main(int argc, char** argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(SplitTestApp.class));
    }
}
