#import "SplitTweetView.h"

static const NSTimeInterval BHTColumnDuration = 0.24;

@protocol BHTSplitAppNavigation <NSObject>
- (id)appNavigation;
- (UIViewController*)currentPanelNavigationController;
@end

@interface T1TabbedAppNavigationViewController (BHTSplitTweet)
@property (nonatomic, readonly) UINavigationController* currentTabNavigationController;
@end

@implementation BHTSplitTweetHostController

- (instancetype)initWithContent:(UIViewController*)content detail:(UINavigationController*)detail {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _content = content;
        _detail = detail;
    }
    return self;
}

- (BOOL)hasRoomForDetail {
    // Should only be true for macOS, iPads, and unfolded iPhone Duo.
    return self.isViewLoaded && self.view.window && CGRectGetWidth(self.view.bounds) >= 800.0;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self addChildViewController:self.content];
    self.content.view.frame = self.view.bounds;
    self.content.view.clipsToBounds = YES;
    [self.view addSubview:self.content.view];
    [self.content didMoveToParentViewController:self];
    self.divider = [UIView new];
    self.divider.backgroundColor = UIColor.separatorColor;
    self.divider.hidden = YES;
    [self.view addSubview:self.divider];
    self.view.clipsToBounds = YES;
}

- (void)setDetailVisible:(BOOL)visible {
    [self setDetailVisible:visible animated:NO completion:nil];
}

- (void)finishColumnAnimation {
    UIViewPropertyAnimator* animator = self.columnAnimator;
    if (animator.state == UIViewAnimatingStateActive) {
        [animator stopAnimation:NO];
        [animator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
    }
    [BHTTweetColumnCover dismissInContainer:self.viewIfLoaded];
}

- (void)setDetailVisible:(BOOL)visible animated:(BOOL)animated completion:(void (^)(void))completion {
    [self finishColumnAnimation];
    if (_detailVisible == visible) {
        if (visible && self.columnAnchor) {
            self.lastOpenedAnchor = self.columnAnchor;
        } else if (!visible) {
            self.lastOpenedAnchor = nil;
        }
        self.columnAnchor = nil;
        if (completion) completion();
        return;
    }
    [self loadViewIfNeeded];
    [self.view layoutIfNeeded];
    if (visible) {
        self.columnAnchor = self.columnAnchor ?: [BHTTweetScrollAnchor anchorInView:self.content.view];
        self.lastOpenedAnchor = self.columnAnchor;
    } else {
        self.columnAnchor = self.columnAnchor ?: [self.lastOpenedAnchor refreshedAnchor] ?
                                                                                         : [BHTTweetScrollAnchor anchorInView:self.content.view];
        self.lastOpenedAnchor = nil;
    }
    BOOL onScreenTransition = animated && self.appeared && self.view.window;
    BOOL animate = onScreenTransition && !UIAccessibilityIsReduceMotionEnabled() && UIView.areAnimationsEnabled;
    BHTTweetColumnCover* cover = nil;
    if (onScreenTransition) {
        cover = [BHTTweetColumnCover captureContent:self.content.view inContainer:self.view anchor:self.columnAnchor];
        if (cover) [self.view insertSubview:cover aboveSubview:self.content.view];
    }
    BOOL forwardAppearance = self.appeared;
    if (visible) {
        [self addChildViewController:self.detail];
        if (forwardAppearance) {
            [self.detail beginAppearanceTransition:YES animated:animate];
        }
        [self.view addSubview:self.detail.view];
        [self.detail didMoveToParentViewController:self];
    } else {
        [self.detail willMoveToParentViewController:nil];
        if (forwardAppearance) {
            [self.detail beginAppearanceTransition:NO animated:animate];
        }
    }
    self.divider.hidden = NO;
    // Resize self-sizing rows, deferred pager layouts, and TFNDataViewController
    // reloads atomically with Core Animation actions disabled, so the left column
    // never draws stale row heights or implicit layer trails while detail slides in.
    self.flushingLayout = YES;
    BHTPerformWithoutAnimation(^{
        self->_detailVisible = visible;
        if (visible) {
            self.content.view.clipsToBounds = YES;
            self.detail.view.clipsToBounds = YES;
            [self.view bringSubviewToFront:self.divider];
        }
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        BHTLayoutTweetColumnChrome(self);
        BHTFlushSplitColumnView(self.content.view);
        if (visible) BHTFlushSplitColumnView(self.detail.viewIfLoaded);
        [self.columnAnchor restore];
    });
    self.flushingLayout = NO;
    CGFloat travel = CGRectGetWidth(self.view.bounds) - CGRectGetMinX(self.divider.frame);
    CGAffineTransform offscreen = CGAffineTransformMakeTranslation(travel, 0);
    if (visible && animate) {
        BHTPerformWithoutAnimation(^{
            self.detail.view.transform = offscreen;
            self.divider.transform = offscreen;
        });
    }
    [cover prepareDestination:self.content.view anchor:self.columnAnchor];
    __weak BHTSplitTweetHostController* weakSelf = self;
    void (^slide)(void) = ^{
        BHTSplitTweetHostController* host = weakSelf;
        [cover animateToDestinationOverDuration:animate ? BHTColumnDuration : 0];
        host.detail.view.transform = visible ? CGAffineTransformIdentity : offscreen;
        host.divider.transform = visible ? CGAffineTransformIdentity : offscreen;
    };
    void (^finish)(UIViewAnimatingPosition) = ^(UIViewAnimatingPosition position) {
        BHTSplitTweetHostController* host = weakSelf;
        if (!host) return;
        host.columnAnimator = nil;
        BHTPerformWithoutAnimation(^{
            if (!visible) {
                [host.detail.view removeFromSuperview];
                [host.detail removeFromParentViewController];
                host.detail.view.transform = CGAffineTransformIdentity;
                host.divider.transform = CGAffineTransformIdentity;
            }
            [host.columnAnchor restore];
            [cover revealWhenSettled:host.columnAnchor];
        });
        host.columnAnchor = nil;
        host.divider.hidden = !visible;
        if (forwardAppearance) [host.detail endAppearanceTransition];
        if (completion) completion();
        [BHTTweetState(host) scheduleUpdate];
    };
    if (animate) {
        UIViewPropertyAnimator* animator = [[UIViewPropertyAnimator alloc]
            initWithDuration:BHTColumnDuration curve:UIViewAnimationCurveEaseOut animations:nil];
        self.columnAnimator = animator;
        [animator addAnimations:slide];
        [animator addCompletion:finish];
        [animator startAnimation];
    } else {
        slide();
        finish(UIViewAnimatingPositionEnd);
    }
}

- (CGSize)sizeForChildContentContainer:(id<UIContentContainer>)container
               withParentContainerSize:(CGSize)parentSize {
    if (self.detailVisible && (container == self.content || container == self.detail)) {
        CGFloat dividerWidth = 1.0 / MAX(self.view.window.screen.scale, 1.0);
        CGFloat availableWidth = MAX(0.0, parentSize.width - dividerWidth);
        CGFloat leftWidth = floor(availableWidth * BHTSplitTweetPrimaryWidthFraction);
        CGFloat width = container == self.content ? leftWidth : availableWidth - leftWidth;
        return CGSizeMake(width, parentSize.height);
    }
    return parentSize;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat dividerWidth = 1.0 / MAX(self.view.window.screen.scale, 1.0);
    CGSize contentSize = [self sizeForChildContentContainer:self.content
                                    withParentContainerSize:bounds.size];
    CGFloat leftWidth = contentSize.width;
    BOOL contentResized = !CGSizeEqualToSize(self.content.view.bounds.size, contentSize);
    BHTPerformWithoutAnimation(^{
        self.content.view.clipsToBounds = YES;
        self.content.view.frame = CGRectMake(0, 0, leftWidth, bounds.size.height);
        if (contentResized) {
            [self.content.view setNeedsLayout];
            [BHTTweetColumnAppView(self) setNeedsLayout];
        }
        if (self.detailVisible) {
            CGFloat detailWidth = bounds.size.width - leftWidth - dividerWidth;
            self.divider.bounds = CGRectMake(0, 0, dividerWidth, bounds.size.height);
            self.divider.center = CGPointMake(leftWidth + dividerWidth / 2.0, bounds.size.height / 2.0);
            self.detail.view.clipsToBounds = YES;
            self.detail.view.bounds = CGRectMake(0, 0, detailWidth, bounds.size.height);
            self.detail.view.center = CGPointMake(leftWidth + dividerWidth + detailWidth / 2.0, bounds.size.height / 2.0);
        }
    });
    if (contentResized && self.appeared && !self.flushingLayout) {
        self.flushingLayout = YES;
        BHTPerformWithoutAnimation(^{
            BHTLayoutTweetColumnChrome(self);
            BHTFlushSplitColumnView(self.content.view);
            if (self.detailVisible) BHTFlushSplitColumnView(self.detail.viewIfLoaded);
            [self.columnAnchor restore];
        });
        self.flushingLayout = NO;
    } else if (self.columnAnchor && !self.flushingLayout) {
        BHTPerformWithoutAnimation(^{
            [self.columnAnchor restore];
        });
    }
    [BHTTweetState(self) scheduleUpdate];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    self.appeared = YES;
    [BHTTweetState(self) scheduleUpdate];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    self.appeared = NO;
    [self finishColumnAnimation];
}

- (void)viewWillDisappear:(BOOL)animated {
    [BHTTweetState(self).openTrace cancel];
    [self finishColumnAnimation];
    [super viewWillDisappear:animated];
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [self finishColumnAnimation];
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
}

- (UIViewController*)childViewControllerForStatusBarStyle {
    return self.content;
}

- (UIViewController*)childViewControllerForStatusBarHidden {
    return self.content;
}

@end

BOOL NFBBackGestureReplacesSplitClose(void); // BackGesture.m

@implementation BHTSplitTweetState

- (UINavigationController*)currentPrimary {
    id delegate = self.split.delegate;
    id primary = nil;
    if ([delegate respondsToSelector:@selector(currentTabNavigationController)]) {
        primary = [delegate currentTabNavigationController];
    } else if ([delegate respondsToSelector:@selector(appNavigation)]) {
        id<BHTSplitAppNavigation> router = [(id<BHTSplitAppNavigation>)delegate appNavigation];
        if ([router respondsToSelector:@selector(currentPanelNavigationController)]) {
            primary = [router currentPanelNavigationController];
        }
    }
    return [primary isKindOfClass:UINavigationController.class] ? primary : nil;
}

- (BOOL)hasRoomForDetail {
    if (self.glassHost) {
        return [self.glassHost hasRoomForDetail];
    }
    T1AppSplitViewController* split = self.split;
    if (!split.isViewLoaded || !split.view.window) {
        return NO;
    }
    // Let X's code take over
    NSInteger mode = [split private_splitModeForSize:split.view.bounds.size
                              displayExtendedContent:YES
                                      displaySideBar:split.displaySideBar];
    return mode == 4 || mode == 5 || mode == 6;
}

- (void)setDetailVisible:(BOOL)visible {
    [self setDetailVisible:visible animated:NO];
}

- (void)finishNativeOpening {
    UIViewPropertyAnimator* animator = self.nativeOpenAnimator;
    if (animator.state == UIViewAnimatingStateActive) {
        [animator stopAnimation:NO];
        [animator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
    }
    if (!self.glassHost) [BHTTweetColumnCover dismissInContainer:self.split.viewIfLoaded];
}

- (void)setDetailVisible:(BOOL)visible animated:(BOOL)animated {
    if (self.glassHost) {
        [self.glassHost setDetailVisible:visible animated:animated completion:nil];
    } else {
        [self finishNativeOpening];
        UIView* content = [self currentPrimary].viewIfLoaded;
        BHTTweetScrollAnchor* anchor = visible ? self.nativeScrollAnchor : [self.nativeScrollAnchor refreshedAnchor];
        if (![anchor.scrollView isDescendantOfView:content]) anchor = [BHTTweetScrollAnchor anchorInView:content];
        self.nativeScrollAnchor = visible ? anchor : nil;
        BHTTweetColumnCover* cover = nil;
        UIView* container = self.split.viewIfLoaded;
        UIView* departing = nil;
        BOOL animate = animated && !UIAccessibilityIsReduceMotionEnabled() && UIView.areAnimationsEnabled;
        if (animated) {
            cover = [BHTTweetColumnCover captureContent:content inContainer:container anchor:anchor];
            if (cover && !visible && animate) {
                CGRect left = [content convertRect:content.bounds toView:container];
                CGRect right = CGRectMake(CGRectGetMaxX(left), CGRectGetMinY(left),
                                          CGRectGetMaxX(container.bounds) - CGRectGetMaxX(left), CGRectGetHeight(left));
                if (!CGRectIsEmpty(right)) {
                    departing = [container resizableSnapshotViewFromRect:right afterScreenUpdates:NO withCapInsets:UIEdgeInsetsZero];
                    departing.frame = right;
                    departing.userInteractionEnabled = NO;
                    departing.accessibilityElementsHidden = YES;
                }
            }
        }
        BHTPerformWithoutAnimation(^{
            [self.split setDisplayExtendedContent:visible animated:NO];
            [self.split.viewIfLoaded layoutIfNeeded];
            BHTFlushSplitColumnView(self.split.viewIfLoaded);
            [anchor restore];
        });
        self.nativeColumnTransitioning = NO;
        if (cover && fabs(CGRectGetWidth(cover.bounds) - CGRectGetWidth(content.bounds)) > 1) {
            [container addSubview:cover];
            if (departing) [container addSubview:departing];
            [cover prepareDestination:content anchor:anchor];
            if (!animate) {
                BHTPerformWithoutAnimation(^{ [cover animateToDestinationOverDuration:0]; });
                [cover revealWhenSettled:anchor];
                return;
            }
            UIViewPropertyAnimator* animator = [[UIViewPropertyAnimator alloc]
                initWithDuration:BHTColumnDuration curve:UIViewAnimationCurveEaseOut animations:^{
                    [cover animateToDestinationOverDuration:BHTColumnDuration];
                    departing.transform = CGAffineTransformMakeTranslation(CGRectGetWidth(departing.bounds), 0);
                }];
            self.nativeOpenAnimator = animator;
            __weak BHTSplitTweetState* weakSelf = self;
            [animator addCompletion:^(UIViewAnimatingPosition position) {
                BHTPerformWithoutAnimation(^{
                    [anchor restore];
                    [cover revealWhenSettled:anchor];
                });
                [departing removeFromSuperview];
                if (!visible) [weakSelf discardHiddenDetail];
                weakSelf.nativeOpenAnimator = nil;
                [weakSelf scheduleUpdate];
            }];
            [animator startAnimation];
        }
    }
}

- (void)restoreCloseItem {
    if (self.closeItem &&
        [self.conversation.navigationItem.leftBarButtonItems containsObject:self.closeItem]) {
        self.conversation.navigationItem.leftBarButtonItems = self.originalLeftItems;
    }
    self.originalLeftItems = nil;
    self.closeItem = nil;
}

- (void)installCloseItem {
    // Mavskero fork: the back gesture closes the column (BackGesture.m), so no ✕.
    if (NFBBackGestureReplacesSplitClose()) return;
    // Do this after installing the stack, so the conversation's viewDidLoad
    // can finish setting up its own navigation item first.
    self.originalLeftItems = self.conversation.navigationItem.leftBarButtonItems;
    self.closeItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                   target:self
                                                                   action:@selector(closeDetail:)];
    NSMutableArray* items = [NSMutableArray arrayWithObject:self.closeItem];
    [items addObjectsFromArray:self.originalLeftItems ?: @[]];
    self.conversation.navigationItem.leftBarButtonItems = items;
}

- (void)clearDetail {
    [self clearDetailAnimated:NO];
}

- (void)discardHiddenDetail {
    if (!self.active && self.detail && self.emptyController) {
        [self.detail setViewControllers:@[self.emptyController] animated:NO];
    }
}

- (void)clearDetailAnimated:(BOOL)animated {
    [self.openTrace cancel];
    self.openTrace = nil;
    self.pendingSelection = nil;
    [self.glassHost finishColumnAnimation];
    [self restoreCloseItem];
    self.active = NO;
    self.collapsed = NO;
    self.conversation = nil;
    self.primaryScreen = nil;
    self.primary = nil;
    if (self.glassHost) {
        __weak BHTSplitTweetState* weakSelf = self;
        [self.glassHost setDetailVisible:NO
                                animated:animated
                              completion:^{
                                  [weakSelf discardHiddenDetail];
                              }];
    } else {
        [self setDetailVisible:NO animated:animated];
        if (!self.nativeOpenAnimator) [self discardHiddenDetail];
    }
}

- (void)closeDetail:(id)sender {
    [self.detail.view endEditing:YES];
    [self clearDetailAnimated:YES];
}

- (BOOL)showConversation:(UIViewController*)controller
             fromPrimary:(UINavigationController*)primary {
    CFTimeInterval routeTime = CACurrentMediaTime();
    if (self.updating || self.collapsed || !self.detail ||
        primary != [self currentPrimary] || ![self hasRoomForDetail] ||
        primary.presentedViewController || self.detail.presentedViewController ||
        primary.transitionCoordinator || self.detail.transitionCoordinator ||
        controller.parentViewController || !primary.topViewController ||
        BHTIsConversationController(primary.topViewController)) {
        return NO;
    }

    [self.glassHost finishColumnAnimation];
    [self finishNativeOpening];
    BHTTweetScrollAnchor* anchor = self.pendingSelection;
    self.pendingSelection = nil;
    BOOL fromTap = anchor && routeTime - anchor.capturedAt < 1.0 &&
                   [anchor.scrollView isDescendantOfView:primary.viewIfLoaded];
    if (!fromTap) anchor = [BHTTweetScrollAnchor anchorInView:primary.viewIfLoaded];
    [self.openTrace cancel];
    self.openTrace = [[BHTTweetOpenTrace alloc] initWithTapTime:fromTap ? anchor.capturedAt : 0 routeTime:routeTime];
    self.glassHost.columnAnchor = anchor;
    self.nativeScrollAnchor = self.glassHost ? nil : anchor;
    self.updating = YES;
    [self restoreCloseItem];
    self.primary = primary;
    self.primaryScreen = primary.topViewController;
    self.conversation = controller;
    BOOL opening = !self.active;
    self.active = YES;
    // X has already built this controller, including the account, tweet model,
    // reply sorting and navigation metadata. Only its destination changes.
    // Pre-size detail.view before installing the conversation so it lays out
    // once at the final detail column width.
    BHTPerformWithoutAnimation(^{
        if (self.glassHost && !self.glassHost.detailVisible && self.glassHost.isViewLoaded) {
            CGSize parentSize = self.glassHost.view.bounds.size;
            if (parentSize.width > 0 && parentSize.height > 0) {
                CGFloat dividerWidth = 1.0 / MAX(self.glassHost.view.window.screen.scale, 1.0);
                CGFloat availableWidth = MAX(0.0, parentSize.width - dividerWidth);
                CGFloat leftWidth = floor(availableWidth * BHTSplitTweetPrimaryWidthFraction);
                CGFloat detailWidth = availableWidth - leftWidth;
                self.detail.view.transform = CGAffineTransformIdentity;
                self.detail.view.bounds = CGRectMake(0, 0, detailWidth, parentSize.height);
            }
        }
        [self.detail setViewControllers:@[controller] animated:NO];
    });
    [self setDetailVisible:YES animated:opening];
    [self installCloseItem];
    self.updating = NO;
    [self.openTrace observeFirstFrameOfView:self.detail.view];
    return YES;
}

- (void)updateLayout {
    if (!BHTSplitTweetViewEnabled()) {
        if (self.active) {
            [self clearDetail];
        }
        return;
    }
    if (self.updating || !self.active || !self.split.viewIfLoaded.window ||
        self.glassHost.columnAnimator || self.nativeOpenAnimator || self.nativeColumnTransitioning) {
        return;
    }
    UINavigationController* primary = self.primary;
    UINavigationController* selected = [self currentPrimary];
    UIViewController* conversation = self.conversation;
    if (!primary || !conversation || !selected) {
        [self clearDetail];
        return;
    }

    if (primary.presentedViewController || selected.presentedViewController ||
        self.detail.presentedViewController || self.split.presentedViewController) {
        return;
    }
    id<UIViewControllerTransitionCoordinator> transition =
        selected.transitionCoordinator ?: primary.transitionCoordinator ?
                                                                        : self.detail.transitionCoordinator;
    if (transition) {
        if (!self.waitingForTransition) {
            self.waitingForTransition = YES;
            __weak BHTSplitTweetState* weakSelf = self;
            BOOL registered = [transition animateAlongsideTransition:nil
                                                          completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                                                              weakSelf.waitingForTransition = NO;
                                                              [weakSelf scheduleUpdate];
                                                          }];
            if (!registered) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                                   weakSelf.waitingForTransition = NO;
                                   [weakSelf scheduleUpdate];
                               });
            }
        }
        return;
    }

    BOOL hasRoom = [self hasRoomForDetail];
    if (selected != primary) {
        if (self.collapsed || !hasRoom || BHTTweetStateForController(selected) != self ||
            !selected.topViewController || BHTIsConversationController(selected.topViewController) ||
            selected.viewIfLoaded.window != self.split.viewIfLoaded.window ||
            primary.topViewController != self.primaryScreen ||
            self.detail.viewControllers.firstObject != conversation ||
            conversation.parentViewController != self.detail) {
            [self clearDetail];
            return;
        }
        self.primary = primary = selected;
        self.primaryScreen = selected.topViewController;
    }

    if (!self.collapsed && ![self hasValidDetailHierarchy]) {
        [self clearDetail];
        return;
    }
    NSArray<UIViewController*>* primaryStack = primary.viewControllers;
    if (self.collapsed) {
        NSUInteger index = [primaryStack indexOfObjectIdenticalTo:conversation];
        if (index == NSNotFound || index == 0 || primaryStack[index - 1] != self.primaryScreen) {
            // Back was pressed, or X replaced the tab's stack while compact.
            [self clearDetail];
            return;
        }
        if (hasRoom) {
            self.updating = YES;
            NSArray* detailStack = [primaryStack subarrayWithRange:NSMakeRange(index, primaryStack.count - index)];
            // A controller must leave one navigation stack before joining the other.
            [primary setViewControllers:[primaryStack subarrayWithRange:NSMakeRange(0, index)] animated:NO];
            [self.detail setViewControllers:detailStack animated:NO];
            self.collapsed = NO;
            [self setDetailVisible:YES];
            [self installCloseItem];
            self.updating = NO;
        }
    } else if (primary.topViewController != self.primaryScreen) {
        // A new navigation within the current tab still invalidates its anchor.
        [self clearDetailAnimated:YES];
    } else if (!hasRoom) {
        self.updating = YES;
        NSArray* detailStack = self.detail.viewControllers;
        [self restoreCloseItem];
        [self.detail setViewControllers:@[self.emptyController] animated:NO];
        self.collapsed = YES;
        [primary setViewControllers:[primaryStack arrayByAddingObjectsFromArray:detailStack] animated:NO];
        [self setDetailVisible:NO];
        self.updating = NO;
    }
}

- (BOOL)hasValidDetailHierarchy {
    if (self.detail.viewControllers.firstObject != self.conversation ||
        self.conversation.parentViewController != self.detail) return NO;
    BHTSplitTweetHostController* host = self.glassHost;
    if (!host) {
        return self.split.extendedContentViewController == self.detail &&
               BHTTweetStateForController(self.detail.parentViewController) == self &&
               self.detail.viewIfLoaded.window == self.split.viewIfLoaded.window;
    }
    if (!host.detailVisible || host.content.parentViewController != host ||
        self.detail.parentViewController != host ||
        host.content.viewIfLoaded.superview != host.view ||
        self.detail.viewIfLoaded.superview != host.view ||
        self.detail.viewIfLoaded.window != host.view.window) return NO;
    CGRect left = host.content.view.frame;
    CGRect right = self.detail.view.frame;
    CGFloat width = CGRectGetWidth(host.view.bounds);
    CGFloat height = CGRectGetHeight(host.view.bounds);
    CGFloat divider = 1.0 / MAX(host.view.window.screen.scale, 1.0);
    CGFloat expectedLeft = floor(MAX(0.0, width - divider) * BHTSplitTweetPrimaryWidthFraction);
    // Comparisons also reject NaN/infinite geometry. Check only after animation
    // and tab transitions settle, when frames represent the final layout.
    return width > 0 && height > 0 &&
           fabs(left.origin.x) < 1 && fabs(left.origin.y) < 1 &&
           fabs(left.size.width - expectedLeft) < 1 && fabs(left.size.height - height) < 1 &&
           fabs(right.origin.x - expectedLeft - divider) < 1 && fabs(right.origin.y) < 1 &&
           fabs(right.size.width - (width - expectedLeft - divider)) < 1 &&
           fabs(right.size.height - height) < 1;
}

- (void)scheduleUpdate {
    if (self.updateScheduled || self.updating || !self.active) {
        return;
    }
    self.updateScheduled = YES;
    __weak BHTSplitTweetState* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        BHTSplitTweetState* state = weakSelf;
        state.updateScheduled = NO;
        [state updateLayout];
    });
}

@end

%group BHTIPadModernTweetColumn

%hook T1AppSplitViewController

- (id)initWithDashContentController:(id)dash
               tabBarViewController:(id)tabBar
     tabBottomSegmentViewController:(id)bottomSegment
              contentViewController:(UIViewController*)content
                            account:(id)account {
    BHTSplitTweetHostController* host = BHTMakeTweetColumnHost(content);
    if (!host) {
        return %orig;
    }
    T1AppSplitViewController* split = %orig(dash, tabBar, bottomSegment, host, account);
    BHTAttachTweetColumn(split, host);
    return split;
}

%end

%end

    %group BHTIPadLegacyTweetColumn

    %hook XTabbedAppNavigationSplitViewControllerFactory

+ (id)splitViewControllerWithDashContentController:(id)dash
                             contentViewController:(UIViewController*)content
                                           account:(id)account {
    BHTSplitTweetHostController* host = BHTMakeTweetColumnHost(content);
    if (!host) {
        return %orig;
    }
    T1AppSplitViewController* split = %orig(dash, host, account);
    BHTAttachTweetColumn(split, host);
    return split;
}

%end

%hook T1AppSplitViewController

- (id)initWithDashContentController:(id)dash
               tabBarViewController:(id)tabBar
     tabBottomSegmentViewController:(id)bottomSegment
              contentViewController:(id)content
      extendedContentViewController:(id)extended
                            account:(id)account {
    Class extendedClass = %c(T1ExtendedContentNavigationController);
    // The legacy tab bar identifies the native-column path. The redesign's
    // factory passes nil and already wraps its content in our host.
    if (!BHTSplitTweetViewEnabled() || !tabBar || !extendedClass ||
        ![self respondsToSelector:@selector(private_splitModeForSize:displayExtendedContent:displaySideBar:)] ||
        (extended && ![extended isKindOfClass:extendedClass])) {
        return %orig;
    }

    T1ExtendedContentNavigationController* detail = extended ?: [[extendedClass alloc] init];
    if (!detail) {
        return %orig;
    }
    BHTSplitTweetState* state = [BHTSplitTweetState new];
    state.detail = detail;
    state.emptyController = [UIViewController new];
    // Associate before initialization can trigger the legacy data-source observer.
    objc_setAssociatedObject(detail, &BHTSplitTweetStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    T1AppSplitViewController* split = %orig(dash, tabBar, bottomSegment, content, detail, account);
    if (!split) {
        objc_setAssociatedObject(detail, &BHTSplitTweetStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return nil;
    }
    state.split = split;
    objc_setAssociatedObject(split, &BHTSplitTweetStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [detail setViewControllers:@[state.emptyController] animated:NO];
    [split setDisplayExtendedContent:NO animated:NO];
    return split;
}

- (void)setDisplayExtendedContent:(BOOL)display animated:(BOOL)animated {
    BHTSplitTweetState* state = BHTTweetState(self);
    if (state.glassHost) {
        %orig(NO, animated);
        return;
    }
    %orig(state ? (state.active && !state.collapsed) : display, animated);
}

- (void)private_updateForSplitModeWithSizeTransition:(BOOL)transition
                                      removeSubviews:(BOOL)removeSubviews
                                           prelayout:(BOOL)prelayout {
    BHTSplitTweetState* state = BHTTweetState(self);
    if (state && !state.glassHost && prelayout) state.nativeColumnTransitioning = YES;
    %orig;
    // Both native animation branches call this with removeSubviews:YES and
    // transition:NO at completion.
    if (state && !state.glassHost && removeSubviews && !prelayout) {
        state.nativeColumnTransitioning = NO;
        [state discardHiddenDetail];
        [state scheduleUpdate];
    }
}

%end

%end

    %group BHTIPadTweetColumn

    %hook UIApplication

- (void)sendEvent:(UIEvent*)event {
    if (event.type == UIEventTypeTouches && event.allTouches.count == 1 && BHTSplitTweetViewEnabled()) {
        UITouch* touch = event.allTouches.anyObject;
        if (touch.phase == UITouchPhaseEnded && touch.tapCount == 1) {
            UIResponder* responder = touch.view;
            while (responder && ![responder isKindOfClass:UIViewController.class])
                responder = responder.nextResponder;
            BHTSplitTweetState* state = BHTTweetStateForController((UIViewController*)responder);
            UINavigationController* primary = [state currentPrimary];
            if (primary && [touch.view isDescendantOfView:primary.viewIfLoaded]) {
                state.pendingSelection = [BHTTweetScrollAnchor anchorForTouchedView:touch.view];
            }
        }
    }
    %orig;
}

%end

%hook T1AppSplitViewController

- (void)viewDidLayoutSubviews {
    %orig;
    [BHTTweetState(self) scheduleUpdate];
}

- (void)viewWillDisappear:(BOOL)animated {
    [BHTTweetState(self) finishNativeOpening];
    %orig;
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [BHTTweetState(self) finishNativeOpening];
    %orig;
}

%end

%hook T1TabNavigationController

- (void)pushViewController:(UIViewController*)controller animated:(BOOL)animated {
    if (BHTRouteTweetToDetail(self, controller)) {
        return;
    }
    %orig;
    [BHTTweetStateForController(self) scheduleUpdate];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [BHTTweetStateForController(self) scheduleUpdate];
}

%end

%hook XNAVNavigationController

- (void)pushViewController:(UIViewController*)controller animated:(BOOL)animated {
    if (BHTRouteTweetToDetail(self, controller)) {
        return;
    }
    %orig;
    [BHTTweetStateForController(self) scheduleUpdate];
}

- (void)setViewControllers:(NSArray<UIViewController*>*)controllers animated:(BOOL)animated {
    if (BHTRouteAppendedTweet(self, controllers)) {
        return;
    }
    %orig;
    [BHTTweetStateForController(self) scheduleUpdate];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [BHTTweetStateForController(self) scheduleUpdate];
}

%end

%end

    %group BHTIPadLegacyDetailNavigation

    %hook T1ExtendedContentNavigationController

- (void)_t1_updateContentViewControllerAnimated:(BOOL)animated {
    BHTSplitTweetState* state = BHTTweetState(self);
    if (state) {
        [state scheduleUpdate];
        return;
    }
    %orig;
}

- (id)viewController:(UIViewController*)controller willPresentWithPresentationInfo:(id)info {
    return BHTTweetState(self) ? controller : %orig;
}

- (BOOL)tfn_isResponderChainVetoed {
    return BHTTweetState(self) ? NO : %orig;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [BHTTweetState(self) scheduleUpdate];
}

%end

%end

    %ctor {
    %init(BHTIPadTweetColumn);
    Class splitClass = NSClassFromString(@"T1AppSplitViewController");
    if (class_getInstanceMethod(splitClass, @selector(initWithDashContentController:tabBarViewController:tabBottomSegmentViewController:contentViewController:account:))) {
        %init(BHTIPadModernTweetColumn);
    } else if (class_getInstanceMethod(splitClass, @selector(initWithDashContentController:tabBarViewController:tabBottomSegmentViewController:contentViewController:extendedContentViewController:account:))) {
        %init(BHTIPadLegacyTweetColumn);
        %init(BHTIPadLegacyDetailNavigation);
    }
}
