#import <QuartzCore/QuartzCore.h>
#import "Hooks/SplitTweetView/SplitTweetView.h"

// The test app uses the production host and anchor with a self-sizing UIKit feed.
@implementation BHTSettings
+ (BOOL)boolForKey:(NSString*)key {
    return YES;
}
@end

@implementation BHTSplitTweetState
- (void)scheduleUpdate {
}
@end

@interface SplitTestFeed : UITableViewController
@property (nonatomic) NSInteger rowCount;
@end

@implementation SplitTestFeed
- (instancetype)init {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) _rowCount = 70;
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Self-sizing feed";
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 120;
    self.tableView.contentInset = UIEdgeInsetsMake(11, 0, 19, 0);
}
- (NSInteger)tableView:(UITableView*)tableView numberOfRowsInSection:(NSInteger)section {
    return self.rowCount;
}
- (UITableViewCell*)tableView:(UITableView*)table cellForRowAtIndexPath:(NSIndexPath*)index {
    UITableViewCell* cell = [table dequeueReusableCellWithIdentifier:@"post"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"post"];
        UILabel* label = [UILabel new];
        label.tag = 701;
        label.numberOfLines = 0;
        label.font = [UIFont systemFontOfSize:20];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor
                                                constant:22],
            [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor
                                                 constant:-22],
            [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor
                                            constant:14],
            [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor
                                               constant:-14]
        ]];
    }
    NSMutableString* text = [NSMutableString stringWithFormat:@"Post %ld — author\n", (long)index.row];
    for (NSInteger line = 0; line < 2 + index.row % 5; line++)
        [text appendString:@"Variable-height text wraps when the detail column opens. 比特币一夜从52000跌到42000。 "];
    ((UILabel*)[cell.contentView viewWithTag:701]).text = text;
    return cell;
}
@end

@interface SplitTestApp : UIResponder <UIApplicationDelegate, UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow* window;
@property (nonatomic, strong) BHTSplitTweetHostController* host;
@property (nonatomic, strong) SplitTestFeed* feed;
@property (nonatomic, strong) CADisplayLink* link;
@property (nonatomic, strong) NSMutableArray* results;
@property (nonatomic, strong) NSIndexPath* clicked;
@property (nonatomic) NSInteger phase;
@property (nonatomic) NSInteger frames;
@property (nonatomic) CGFloat originalY;
@property (nonatomic) CGFloat maxOpenDrift;
@property (nonatomic) CGFloat maxCloseDrift;
@property (nonatomic) CFTimeInterval startedAt;
@property (nonatomic) double firstFrameMs;
@property (nonatomic) double warmFirstFrameMs;
@end

@implementation SplitTestApp

- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options {
    self.feed = [SplitTestFeed new];
    UINavigationController* primary = [[UINavigationController alloc] initWithRootViewController:self.feed];
    UIViewController* detail = [UIViewController new];
    detail.title = @"Detail column";
    detail.view.backgroundColor = UIColor.secondarySystemBackgroundColor;
    UINavigationController* navigation = [[UINavigationController alloc] initWithRootViewController:detail];
    self.host = [[BHTSplitTweetHostController alloc] initWithContent:primary detail:navigation];
    BHTSplitTweetState* state = [BHTSplitTweetState new];
    state.glassHost = self.host;
    objc_setAssociatedObject(self.host, &BHTSplitTweetStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSCAssert(BHTTweetState(self.host) == state, @"State key must be shared across compilation units");
    self.results = [NSMutableArray array];
    self.clicked = [NSIndexPath indexPathForRow:20 inSection:0];
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController = self.host;
    [self.window makeKeyAndVisible];
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (CGFloat)rowY {
    return CGRectGetMinY([self.feed.tableView convertRect:[self.feed.tableView rectForRowAtIndexPath:self.clicked] toView:self.window]);
}

- (void)record:(NSString*)name drift:(CGFloat)drift {
    [self.results addObject:@{@"test": name, @"passed": @(isfinite(drift) && drift < 1.0), @"max_anchor_drift_points": @(drift)}];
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
        [self.feed.tableView scrollToRowAtIndexPath:self.clicked atScrollPosition:UITableViewScrollPositionTop animated:NO];
        [self.feed.tableView layoutIfNeeded];
        CGPoint offset = self.feed.tableView.contentOffset;
        offset.y += [self rowY] - 280;
        self.feed.tableView.contentOffset = offset;
        [self.feed.tableView selectRowAtIndexPath:self.clicked animated:NO scrollPosition:UITableViewScrollPositionNone];
        self.phase = 1;
        self.frames = 0;
    } else if (self.phase == 1 && self.frames >= 4) {
        self.originalY = [self rowY];
        UITableViewCell* cell = [self.feed.tableView cellForRowAtIndexPath:self.clicked];
        NSCAssert(cell != nil, @"Clicked row must be visible");
        self.host.columnAnchor = [BHTTweetScrollAnchor anchorForTouchedView:cell.contentView];
        [self screenshot:@"before.png"];
        self.startedAt = CACurrentMediaTime();
        BHTTweetOpenTrace* trace = [[BHTTweetOpenTrace alloc] initWithTapTime:self.startedAt routeTime:self.startedAt];
        [self.host setDetailVisible:YES animated:YES completion:nil];
        [trace observeFirstFrameOfView:self.host.detail.view];
        objc_setAssociatedObject(self.host.detail, @selector(frame:), trace, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        self.maxOpenDrift = fabs([self rowY] - self.originalY);
        self.phase = 2;
    } else if (self.phase == 2) {
        self.maxOpenDrift = MAX(self.maxOpenDrift, fabs([self rowY] - self.originalY));
        CALayer* layer = self.host.detail.view.layer.presentationLayer;
        if (self.firstFrameMs == 0 && layer && CGRectIntersectsRect(layer.frame, self.host.view.bounds)) self.firstFrameMs = (link.targetTimestamp - self.startedAt) * 1000.0;
        if (!self.host.columnAnimator) {
            [self record:@"animated_open_clicked_row" drift:self.maxOpenDrift];
            [self screenshot:@"open.png"];
            [self.host setDetailVisible:NO animated:YES completion:nil];
            self.phase = 3;
        }
    } else if (self.phase == 3) {
        self.maxCloseDrift = MAX(self.maxCloseDrift, fabs([self rowY] - self.originalY));
        if (!self.host.columnAnimator) {
            [self record:@"animated_close_clicked_row" drift:self.maxCloseDrift];
            CGFloat drift = 0;
            for (NSUInteger repeat = 0; repeat < 8; repeat++) {
                self.host.columnAnchor = [BHTTweetScrollAnchor anchorForTouchedView:[self.feed.tableView cellForRowAtIndexPath:self.clicked]];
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
        BHTTweetScrollAnchor* stale = [BHTTweetScrollAnchor anchorForTouchedView:[self.feed.tableView cellForRowAtIndexPath:self.clicked]];
        self.feed.rowCount = 0;
        [self.feed.tableView reloadData];
        [self.feed.tableView layoutIfNeeded];
        [stale restore];
        [self.results addObject:@{@"test": @"removed_row_is_ignored", @"passed": @YES}];
        [self.link invalidate];
        self.link = nil;
        BOOL passed = YES;
        for (NSDictionary* result in self.results)
            passed = passed && [result[@"passed"] boolValue];
        NSDictionary* report = @{@"passed": @(passed), @"results": self.results, @"first_frame_estimate_ms": @(self.firstFrameMs), @"warm_first_frame_estimate_ms": @(self.warmFirstFrameMs), @"initial_clicked_y": @(self.originalY), @"screen_width": @(self.window.bounds.size.width)};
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
