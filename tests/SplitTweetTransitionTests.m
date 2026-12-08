#import <CoreText/CoreText.h>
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
+ (NSInteger)integerForKey:(NSString*)key { return 0; }
@end

@implementation AuthViewController
@end

void RunSplitBackGestureTests(UIWindow* window, void (^record)(NSString*, BOOL), void (^done)(void));

// Exercise the legacy path with X's synchronous split setter represented by a
// container that immediately applies the two primary widths.
@interface TestNativeSplit : UIViewController
@property (nonatomic, strong) UINavigationController* currentTabNavigationController;
@end

@implementation TestNativeSplit
- (id)delegate { return self; }
- (void)setDisplayExtendedContent:(BOOL)visible animated:(BOOL)animated {
    CGRect frame = self.view.bounds;
    if (visible) frame.size.width = floor(frame.size.width * 0.55);
    self.currentTabNavigationController.view.frame = frame;
}
@end

@interface BHTSplitTweetState (Tests)
- (UINavigationController*)currentPrimary;
- (void)setDetailVisible:(BOOL)visible animated:(BOOL)animated;
@end

#pragma mark - X-fidelity mock cell & TFNDataViewController

@implementation TFNAvatarImageView
@end

@implementation TFNAttributedTextModel
@end

@interface TFNAttributedTextView ()
@property (nonatomic, strong) id textModel;
@end

@implementation TFNAttributedTextView
@end

@interface MockStatusCell : UITableViewCell
@property (nonatomic, strong) TFNAvatarImageView* avatar;
@property (nonatomic, strong) UILabel* bodyLabel;
@property (nonatomic, strong) TFNAttributedTextView* coreTextBody;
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
        _avatar = [TFNAvatarImageView new];
        [self.contentView addSubview:_avatar];
        _bodyLabel = [UILabel new];
        _bodyLabel.numberOfLines = 0;
        _bodyLabel.font = [UIFont systemFontOfSize:20];
        if ([reuseIdentifier isEqualToString:@"core-text-status"]) {
            _coreTextBody = [TFNAttributedTextView new];
            [self.contentView addSubview:_coreTextBody];
            [_coreTextBody addSubview:_bodyLabel];
        } else {
            [self.contentView addSubview:_bodyLabel];
        }
        _mediaCardLayer = [CALayer layer];
        _mediaCardLayer.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.18].CGColor;
        _mediaCardLayer.cornerRadius = 8.0;
        [self.contentView.layer addSublayer:_mediaCardLayer];
    }
    return self;
}

+ (CGFloat)heightForText:(NSString*)text width:(CGFloat)width {
    CGFloat contentWidth = MAX(100.0, MIN(width, 620) - 90.0);
    CGRect box = [text boundingRectWithSize:CGSizeMake(contentWidth, CGFLOAT_MAX)
                                    options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                 attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:20]}
                                    context:nil];
    return ceil(box.size.height) + 28.0 + 44.0;
}

- (void)applyMetricsWidth:(CGFloat)width {
    self.appliedMetricsWidth = width;
    CGFloat contentWidth = MAX(100.0, MIN(width, 620) - 90.0);
    CGSize fit = [self.bodyLabel sizeThatFits:CGSizeMake(contentWidth, CGFLOAT_MAX)];
    self.requiredHeightForAppliedWidth = ceil(fit.height) + 28.0 + 44.0;
    CGFloat avatarX = MAX(0, (width - 620) / 2.0) + 12;
    self.avatar.frame = CGRectMake(avatarX, 10, 36, 36);
    CGRect bodyFrame = CGRectMake(avatarX + 48, 14, contentWidth, ceil(fit.height));
    if (self.coreTextBody) {
        self.coreTextBody.frame = bodyFrame;
        self.bodyLabel.frame = self.coreTextBody.bounds;
    } else {
        self.bodyLabel.frame = bodyFrame;
    }
    // Non-view CALayer sublayer: changes to frame/bounds animate implicitly for 0.25s
    // unless CATransaction.disableActions is YES.
    self.mediaCardLayer.frame = CGRectMake(22.0, CGRectGetMaxY(bodyFrame) + 8.0, contentWidth, 30.0);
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
@property (nonatomic, weak) UITableViewCell* outgoingRow;
@property (nonatomic, weak) CALayer* outgoingFooter;
@property (nonatomic) BOOL injectOutgoingRow;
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
    // The table's first pass can use a cached wide row height while the
    // body has already wrapped. The next height query has the narrow metrics.
    if (self.injectOutgoingRow) {
        self.cachedHeights[@20] = @([MockStatusCell heightForText:[self textForRow:20] width:850]);
    }
    [self.tableView reloadData];
    // Mirror TFNDataViewController -restoreScrollPosition: restoring top cell (NOT tapped cell).
    if (saved && saved.row < self.rowCount) {
        CGRect rect = [self.tableView rectForRowAtIndexPath:saved];
        CGPoint offset = self.tableView.contentOffset;
        offset.y = MAX(-self.tableView.adjustedContentInset.top, rect.origin.y - delta);
        [self.tableView setContentOffset:offset animated:NO];
    }
    if (self.injectOutgoingRow) {
        self.injectOutgoingRow = NO;
        NSIndexPath* tapped = [NSIndexPath indexPathForRow:20 inSection:0];
        [self.tableView layoutIfNeeded];
        [self.cachedHeights removeObjectForKey:@20];
        MockStatusCell* row = [self.tableView cellForRowAtIndexPath:tapped];
        // An outgoing row can outlive its index path. Place the old author,
        // body and footer over the following post before the endpoint is read.
        MockStatusCell* outgoing = [[MockStatusCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        outgoing.bodyLabel.text = row.bodyLabel.text;
        outgoing.avatar.backgroundColor = UIColor.magentaColor;
        outgoing.backgroundColor = UIColor.systemBackgroundColor;
        outgoing.frame = CGRectOffset([self.tableView rectForRowAtIndexPath:tapped], 0,
                                      CGRectGetHeight([self.tableView rectForRowAtIndexPath:tapped]));
        [outgoing applyMetricsWidth:self.cachedLayoutWidth];
        [self.tableView addSubview:outgoing];
        self.outgoingRow = outgoing;
        // A footer can also be fading out in the compositor after its model
        // layer is transparent. It has no corresponding UIView.
        CALayer* footer = [CALayer layer];
        footer.frame = CGRectMake(16, CGRectGetMinY(outgoing.frame) + 7, 170, 12);
        footer.backgroundColor = UIColor.orangeColor.CGColor;
        footer.opacity = 0;
        [self.tableView.layer addSublayer:footer];
        CABasicAnimation* fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @1;
        fade.toValue = @0;
        fade.duration = 0.96;
        [footer addAnimation:fade forKey:@"departingFooter"];
        self.outgoingFooter = footer;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [footer removeFromSuperlayer];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [UIView performWithoutAnimation:^{
                [self.tableView beginUpdates];
                [self.tableView endUpdates];
                [self.tableView layoutIfNeeded];
            }];
            [outgoing removeFromSuperview];
        });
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
    NSString* identifier = indexPath.row == 20 ? @"core-text-status" : @"status";
    MockStatusCell* cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) cell = [[MockStatusCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    cell.bodyLabel.text = [self textForRow:indexPath.row];
    if (indexPath.row == 20) {
        NSMutableAttributedString* marked = [[NSMutableAttributedString alloc] initWithString:cell.bodyLabel.text];
        // Track actual glyphs that wrap onto a lower line at the narrow width.
        NSRange suffix = [cell.bodyLabel.text rangeOfString:@"42000" options:NSBackwardsSearch];
        [marked addAttribute:NSForegroundColorAttributeName value:UIColor.greenColor range:suffix];
        cell.bodyLabel.attributedText = marked;
        // X renders this model with Core Text. Its paragraph style shares the
        // UIKit attribute key but does not implement NSParagraphStyle methods.
        NSRange all = NSMakeRange(0, marked.length);
        [marked addAttribute:(__bridge NSString*)kCTParagraphStyleAttributeName
                       value:CFBridgingRelease(CTParagraphStyleCreate(NULL, 0)) range:all];
        [marked addAttribute:NSFontAttributeName value:cell.bodyLabel.font range:all];
        TFNAttributedTextModel* model = [TFNAttributedTextModel new];
        model.attributedString = marked;
        cell.coreTextBody.textModel = model;
    }
    cell.avatar.backgroundColor = indexPath.row == 20 ? UIColor.magentaColor : UIColor.darkGrayColor;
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
@property (nonatomic, strong) TestNativeSplit* nativeSplit;
@property (nonatomic, strong) MockTFNDataViewController* activeFeed;
@property (nonatomic, strong) CADisplayLink* link;
@property (nonatomic, strong) NSMutableArray* results;
@property (nonatomic, strong) NSIndexPath* clicked;
@property (nonatomic) NSInteger phase;
@property (nonatomic) NSInteger frames;
@property (nonatomic) CGFloat originalY;
@property (nonatomic) CGFloat originalAvatarX;
@property (nonatomic) NSInteger markerY;
@property (nonatomic) BOOL sawAvatarInTransit;
@property (nonatomic) NSInteger wideWordY;
@property (nonatomic) NSInteger midWordY;
@property (nonatomic) NSInteger stoppedWordY;
@property (nonatomic) NSInteger wideWordX;
@property (nonatomic) NSInteger midWordX;
@property (nonatomic, strong) NSData* stoppedPixels;
@property (nonatomic) BOOL sampledStopped;
@property (nonatomic, strong) NSMutableDictionary<NSString*, UIImage*>* images;
@property (nonatomic) BOOL injectedLateLayout;
@property (nonatomic) NSInteger exposedDuplicateFrames;
@property (nonatomic, weak) UIView* duplicateHeader;
@property (nonatomic) CGFloat maxOpenDrift;
@property (nonatomic) CGFloat maxCloseDrift;
@property (nonatomic) NSInteger staleLayoutFrames;
@property (nonatomic) NSInteger implicitLayerAnimCount;
@property (nonatomic) CGFloat maxDetailOvershoot;
@property (nonatomic) BOOL midScreenshotTaken;
@property (nonatomic) BOOL sampledClose;
@property (nonatomic) NSInteger narrowAvatarX;
@property (nonatomic) NSInteger narrowWordX;
@property (nonatomic) double openingSetupMs;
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
    self.images = [NSMutableDictionary dictionary];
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

- (BHTTweetColumnCover*)cover {
    for (UIView* view in self.host.view.subviews)
        if ([view isKindOfClass:BHTTweetColumnCover.class]) return (BHTTweetColumnCover*)view;
    return nil;
}

- (CGFloat)avatarX {
    UIView* avatar = ((MockStatusCell*)[self.activeFeed.tableView cellForRowAtIndexPath:self.clicked]).avatar;
    return CGRectGetMinX([avatar convertRect:avatar.bounds toView:self.window]);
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

// Scan the rendered pixels, including UIKit's snapshot surfaces. Checking only
// the live cell's frame misses both a duplicated header and a blank snapshot.
- (void)checkVisibleAvatar:(CGImageRef)image stage:(NSString*)stage {
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    NSMutableData* pixels = [NSMutableData dataWithLength:4 * width * height];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, 4 * width, space,
                                                kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
    const uint8_t* bytes = pixels.bytes;
    NSInteger first = -1, last = -1, left = (NSInteger)width, wordY = -1, wordX = (NSInteger)width;
    for (size_t y = 0; y < height; ++y) {
        size_t colored = 0;
        for (size_t x = 0; x < width / 2; ++x) {
            const uint8_t* p = bytes + 4 * (y * width + x);
            if (p[0] > 220 && p[1] < 45 && p[2] > 220) {
                ++colored;
                left = MIN(left, (NSInteger)x);
            }
            if (p[0] < 65 && p[1] > 190 && p[2] < 65) {
                if (wordY < 0) wordY = (NSInteger)y;
                wordX = MIN(wordX, (NSInteger)x);
            }
        }
        if (colored >= 16) {
            if (first < 0) first = (NSInteger)y;
            last = (NSInteger)y;
        }
    }
    if ([stage isEqualToString:@"before.png"]) {
        self.markerY = first;
        self.wideWordY = wordY;
        self.wideWordX = wordX;
    } else if ([stage isEqualToString:@"mid_open.png"]) {
        self.midWordY = wordY;
        self.midWordX = wordX;
        self.sawAvatarInTransit = left < self.originalAvatarX - 1 && left > [self avatarX] + 1;
    } else if ([stage isEqualToString:@"stopped.png"]) {
        self.stoppedWordY = wordY;
        self.stoppedPixels = pixels;
    } else if ([stage isEqualToString:@"mid_close.png"]) {
        [self record:@"left_column_expands_while_detail_is_leaving"
              passed:left > self.narrowAvatarX && left < self.originalAvatarX &&
                     wordY > self.wideWordY && wordY < self.stoppedWordY &&
                     wordX > MIN(self.narrowWordX, self.wideWordX) && wordX < MAX(self.narrowWordX, self.wideWordX)
               extra:@{@"avatar_x": @(left), @"word_x": @(wordX), @"word_y": @(wordY)}];
    } else if ([stage isEqualToString:@"closed.png"]) {
        [self record:@"timeline_returns_to_original_layout"
              passed:self.sampledClose && fabs(left - self.originalAvatarX) <= 1 &&
                     labs(wordX - self.wideWordX) <= 1 && labs(wordY - self.wideWordY) <= 1 extra:nil];
    } else if ([stage isEqualToString:@"open.png"]) {
        self.narrowAvatarX = left;
        self.narrowWordX = wordX;
        [self record:@"wrapped_text_moves_during_detail_slide"
              passed:self.wideWordY >= 0 && self.midWordY > self.wideWordY + 1 && self.midWordY < wordY - 1
               extra:@{@"wide": @(self.wideWordY), @"in_motion": @(self.midWordY), @"narrow": @(wordY)}];
        [self record:@"wrapped_word_travels_between_horizontal_endpoints"
              passed:self.midWordX > MIN(self.wideWordX, wordX) && self.midWordX < MAX(self.wideWordX, wordX)
               extra:@{@"wide": @(self.wideWordX), @"in_motion": @(self.midWordX), @"narrow": @(wordX)}];
        const uint8_t* stopped = self.stoppedPixels.bytes;
        size_t feedWidth = MIN(width, (size_t)CGRectGetWidth(self.host.content.view.bounds));
        size_t changed = 0;
        if (stopped && self.stoppedPixels.length == pixels.length) {
            for (size_t y = 0; y < height; y++) {
                for (size_t x = 0; x < feedWidth; x++) {
                    size_t i = 4 * (y * width + x);
                    if (abs(bytes[i] - stopped[i]) > 12 || abs(bytes[i+1] - stopped[i+1]) > 12 ||
                        abs(bytes[i+2] - stopped[i+2]) > 12) changed++;
                }
            }
        } else changed = feedWidth * height;
        [self record:@"no_second_reflow_at_handoff" passed:changed <= feedWidth * height / 1000
               extra:@{@"changed_pixels": @(changed)}];
        [self record:@"text_at_final_position_before_live_handoff"
              passed:self.sampledStopped && wordY >= 0 && labs(self.stoppedWordY - wordY) <= 1
               extra:@{@"stopped": @(self.stoppedWordY), @"live": @(wordY)}];
    }
    [self record:[@"visible_avatar_" stringByAppendingString:stage]
          passed:first >= 0 && labs(first - self.markerY) <= 1 && labs(last - first + 1 - 36) <= 1
           extra:@{@"top": @(first), @"bottom": @(last)}];
}

- (void)screenshot:(NSString*)name {
    UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.window.bounds format:format];
    UIImage* image = [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        [self.window drawViewHierarchyInRect:self.window.bounds afterScreenUpdates:NO];
    }];
    [self checkVisibleAvatar:image.CGImage stage:name];
    self.images[name] = image;
}

- (void)prepareNativeSplit {
    TestNativeSplit* split = [TestNativeSplit new];
    split.currentTabNavigationController = [[UINavigationController alloc] initWithRootViewController:[UIViewController new]];
    [self.host addChildViewController:split];
    split.view.frame = self.host.view.bounds;
    [self.host.view addSubview:split.view];
    [split didMoveToParentViewController:self.host];
    [split addChildViewController:split.currentTabNavigationController];
    [split.view addSubview:split.currentTabNavigationController.view];
    [split.currentTabNavigationController didMoveToParentViewController:split];
    [split setDisplayExtendedContent:NO animated:NO];
    self.nativeSplit = split;
}

- (void)checkNativeOpening {
    TestNativeSplit* split = self.nativeSplit;
    BHTSplitTweetState* state = [BHTSplitTweetState new];
    state.split = (T1AppSplitViewController*)split;
    CGFloat wideWidth = CGRectGetWidth(split.currentTabNavigationController.view.bounds);
    [state setDetailVisible:YES animated:YES];
    CGFloat narrowWidth = CGRectGetWidth(split.currentTabNavigationController.view.bounds);
    BOOL hasCover = [split.view.subviews.lastObject isKindOfClass:BHTTweetColumnCover.class];
    [state setDetailVisible:NO animated:NO];
    [self record:@"native_split_open_and_interrupt"
          passed:hasCover && !state.nativeOpenAnimator && split.view.subviews.count == 1 &&
                 CGRectGetWidth(split.currentTabNavigationController.view.bounds) == CGRectGetWidth(split.view.bounds)
           extra:@{@"cover": @(hasCover), @"before": @(wideWidth), @"open": @(narrowWidth),
                   @"closed": @(CGRectGetWidth(split.currentTabNavigationController.view.bounds)),
                   @"remaining_subviews": @(split.view.subviews.count),
                   @"primary_found": @([state currentPrimary] != nil),
                   @"in_window": @(split.currentTabNavigationController.view.window != nil),
                   @"animations_enabled": @(UIView.areAnimationsEnabled)}];
    [state setDetailVisible:YES animated:NO];
    [state setDetailVisible:NO animated:YES];
    BOOL nativeClosing = state.nativeOpenAnimator != nil && split.view.subviews.count > 1;
    [state finishNativeOpening];
    [self record:@"native_close_animates_and_cleans_up_on_interruption"
          passed:nativeClosing && !state.nativeOpenAnimator && split.view.subviews.count == 1 extra:nil];
    [split willMoveToParentViewController:nil];
    [split.view removeFromSuperview];
    [split removeFromParentViewController];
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
        self.originalAvatarX = [self avatarX];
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
        self.activeFeed.injectOutgoingRow = YES;
        [self.host setDetailVisible:YES animated:YES completion:nil];
        self.openingSetupMs = (CACurrentMediaTime() - self.startedAt) * 1000;
        [self record:@"outgoing_row_present_when_narrow_capture_was_taken"
              passed:self.activeFeed.outgoingRow.window != nil extra:nil];
        [self record:@"core_text_post_opens_in_detail_column"
              passed:((MockStatusCell*)cell).coreTextBody.textModel != nil && self.host.detailVisible && self.cover != nil
               extra:nil];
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
        BHTTweetColumnCover* cover = [self cover];
        if (!cover) {
            self.maxOpenDrift = MAX(self.maxOpenDrift, fabs([self rowY] - self.originalY));
        }
        // A late app update can draw an extra header and move the entire post
        // after the synchronous reload. Make this visible in baseline recordings.
        if (self.frames == 2 && self.host.columnAnimator) {
            MockStatusCell* row = [self.activeFeed.tableView cellForRowAtIndexPath:self.clicked];
            UIView* duplicate = [row.avatar snapshotViewAfterScreenUpdates:NO];
            duplicate.backgroundColor = UIColor.magentaColor;
            duplicate.frame = CGRectOffset(row.avatar.frame, 0, 53);
            [row.contentView addSubview:duplicate];
            self.duplicateHeader = duplicate;
            [UIView animateWithDuration:0.32 animations:^{
                duplicate.transform = CGAffineTransformMakeTranslation(2, 0);
            } completion:^(BOOL finished) {
                [duplicate removeFromSuperview];
            }];
            CGPoint offset = self.activeFeed.tableView.contentOffset;
            offset.y += 32;
            [self.activeFeed.tableView setContentOffset:offset animated:NO];
            self.injectedLateLayout = YES;
        }
        if (!cover && (self.duplicateHeader.superview || self.activeFeed.outgoingRow.superview ||
                       [self.activeFeed.outgoingFooter.presentationLayer opacity] > 0.03)) self.exposedDuplicateFrames++;
        CALayer* layer = self.host.detail.view.layer.presentationLayer;
        CGFloat restingDetailX = CGRectGetMaxX(self.host.content.view.frame) + CGRectGetWidth(self.host.divider.bounds);
        if (layer) {
            if (self.firstFrameMs == 0 && CGRectGetMinX(layer.frame) < CGRectGetMaxX(self.host.view.bounds) - 1) {
                self.firstFrameMs = (link.targetTimestamp - self.startedAt) * 1000.0;
            }
            CGFloat overshoot = restingDetailX - CGRectGetMinX(layer.frame);
            if (overshoot > self.maxDetailOvershoot) self.maxDetailOvershoot = overshoot;
        }
        // Hold the production animator at a known intermediate position for the
        // pixel readback. Screen capture itself can take several display frames.
        BOOL sampleMidpoint = [NSProcessInfo.processInfo.arguments containsObject:@"-sample-midpoint"];
        if (sampleMidpoint && self.frames == 1) {
            [self.host.columnAnimator pauseAnimation];
            self.host.columnAnimator.fractionComplete = 0.55;
        }
        CGFloat remaining = layer ? CGRectGetMinX(layer.frame) - restingDetailX : 0;
        CGFloat travel = CGRectGetWidth(self.host.view.bounds) - restingDetailX;
        BOOL sample = sampleMidpoint ? self.frames == 4 : remaining < travel * 0.72 && remaining > travel * 0.15;
        if (!self.midScreenshotTaken && sample) {
            self.midScreenshotTaken = YES;
            [self screenshot:@"mid_open.png"];
            if (sampleMidpoint) [self.host.columnAnimator continueAnimationWithTimingParameters:nil durationFactor:1];
        }
        if (!self.sampledStopped && cover && !self.host.columnAnimator) {
            self.sampledStopped = YES;
            [self screenshot:@"stopped.png"];
        }
        if (!self.host.columnAnimator && !self.cover) {
            [self record:@"avatar_passes_between_wide_and_narrow_positions"
                  passed:self.sawAvatarInTransit && self.originalAvatarX - [self avatarX] > 10
                   extra:@{@"from": @(self.originalAvatarX), @"to": @([self avatarX])}];
            [self record:@"late_row_update_settled_before_reveal"
                  passed:self.injectedLateLayout && self.exposedDuplicateFrames == 0 && !self.duplicateHeader.superview && fabs([self rowY] - self.originalY) < 1
                   extra:@{@"exposed_duplicate_frames": @(self.exposedDuplicateFrames)}];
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
            self.frames = 0;
        }
    } else if (self.phase == 3) {
        [self inspectActiveFeedForStaleState];
        self.maxCloseDrift = MAX(self.maxCloseDrift, fabs([self rowY] - self.originalY));
        UIViewPropertyAnimator* animator = self.host.columnAnimator;
        BOOL sampleMidpoint = [NSProcessInfo.processInfo.arguments containsObject:@"-sample-midpoint"];
        if (animator && sampleMidpoint && self.frames == 1) {
            [animator pauseAnimation];
            animator.fractionComplete = 0.55;
        }
        CGFloat dividerX = CGRectGetMinX(self.host.divider.layer.presentationLayer.frame);
        CGFloat travel = CGRectGetWidth(self.host.detail.view.bounds);
        CGFloat remaining = CGRectGetWidth(self.host.view.bounds) - dividerX;
        BOOL sample = sampleMidpoint ? self.frames == 4 : remaining < travel * 0.80 && remaining > travel * 0.15;
        if (animator && !self.sampledClose && sample) {
            [self screenshot:@"mid_close.png"];
            self.sampledClose = YES;
            if (sampleMidpoint) [animator continueAnimationWithTimingParameters:nil durationFactor:1];
        }
        if (!animator && !self.cover) {
            [self screenshot:@"closed.png"];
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
        if (!layer || CGRectGetMinX(layer.frame) >= CGRectGetMaxX(self.host.view.bounds) - 1) return;
        self.warmFirstFrameMs = (link.targetTimestamp - self.startedAt) * 1000.0;
        [self.host setDetailVisible:NO animated:YES completion:nil];
        [self.host setDetailVisible:YES animated:YES completion:nil];
        [self.host finishColumnAnimation];
        [self.host setDetailVisible:NO animated:NO completion:nil];
        [self record:@"interruption_removes_cover" passed:!self.cover extra:nil];
        [self record:@"interrupted_open_close_open" drift:fabs([self rowY] - self.originalY)];
        self.host.columnAnchor = [BHTTweetScrollAnchor anchorForTouchedView:[self.activeFeed.tableView cellForRowAtIndexPath:self.clicked]];
        [self.host setDetailVisible:YES animated:NO completion:nil];
        CGPoint offset = self.activeFeed.tableView.contentOffset;
        offset.y += 57;
        self.activeFeed.tableView.contentOffset = offset;
        [self.activeFeed.tableView layoutIfNeeded];
        CGFloat scrolledY = [self rowY];
        [self.host setDetailVisible:NO animated:YES completion:nil];
        [self.host finishColumnAnimation];
        [self record:@"closing_keeps_updated_scroll_position" drift:fabs([self rowY] - scrolledY)];
        [UIView performWithoutAnimation:^{
            [self.host setDetailVisible:YES animated:YES completion:nil];
            BOOL immediateOpen = self.host.detailVisible && !self.host.columnAnimator;
            [self.host setDetailVisible:NO animated:YES completion:nil];
            [self record:@"disabled_animations_apply_both_endpoints"
                  passed:immediateOpen && !self.host.detailVisible && !self.host.columnAnimator &&
                         CGRectGetWidth(self.host.content.view.bounds) == CGRectGetWidth(self.host.view.bounds) extra:nil];
        }];
        [self.host finishColumnAnimation];
        BHTTweetScrollAnchor* stale = [BHTTweetScrollAnchor anchorForTouchedView:[self.activeFeed.tableView cellForRowAtIndexPath:self.clicked]];
        self.activeFeed.rowCount = 0;
        [self.activeFeed.tableView reloadData];
        [self.activeFeed.tableView layoutIfNeeded];
        [stale restore];
        [self record:@"removed_row_is_ignored" passed:YES extra:nil];
        [self prepareNativeSplit];
        self.phase = 5;
        self.frames = 0;
    } else if (self.phase == 5 && self.frames >= 3) {
        [self checkNativeOpening];
        [self.link invalidate];
        self.link = nil;
        RunSplitBackGestureTests(self.window, ^(NSString* name, BOOL passed) {
            [self record:name passed:passed extra:nil];
        }, ^{ [self finishTests]; });
    }
}

- (void)finishTests {
    BOOL passed = YES;
    for (NSDictionary* result in self.results)
        passed = passed && [result[@"passed"] boolValue];
    NSDictionary* report = @{
        @"passed": @(passed),
        @"results": self.results,
        @"opening_setup_ms": @(self.openingSetupMs),
        @"first_frame_estimate_ms": @(self.firstFrameMs),
        @"warm_first_frame_estimate_ms": @(self.warmFirstFrameMs),
        @"initial_clicked_y": @(self.originalY),
        @"screen_width": @(self.window.bounds.size.width)
    };
    NSData* data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    NSString* documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    for (NSString* name in self.images) {
        [UIImagePNGRepresentation(self.images[name]) writeToFile:[documents stringByAppendingPathComponent:name] atomically:YES];
    }
    [data writeToFile:[documents stringByAppendingPathComponent:@"results.json"] atomically:YES];
    NSLog(@"SPLIT_TEST_RESULTS %@", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
    exit(passed ? 0 : 1);
}

@end

int main(int argc, char** argv) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass(SplitTestApp.class));
    }
}
