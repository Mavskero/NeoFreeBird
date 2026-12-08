#import "Hooks/SplitTweetView/SplitTweetView.h"

// Supply touch coordinates at the recognizer delegate boundary. Everything
// from edge selection to the UIKit navigation transition is production code.
@interface NFBBackPanGestureRecognizer : UIPanGestureRecognizer
@end
@interface NFBBackCoordinator : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)panned:(NFBBackPanGestureRecognizer*)pan;
@end

@interface TestEdgeSwipe : NFBBackPanGestureRecognizer
@property (nonatomic) CGPoint start;
@property (nonatomic) CGFloat distance;
@end
@implementation TestEdgeSwipe
- (CGPoint)locationInView:(UIView*)view { return self.start; }
- (CGPoint)translationInView:(UIView*)view { return CGPointMake(self.distance, 0); }
- (CGPoint)velocityInView:(UIView*)view { return CGPointZero; }
- (UIGestureRecognizerState)state { return UIGestureRecognizerStateEnded; }
@end

static BOOL Swipe(UIWindow* window, CGFloat x, CGFloat distance) {
    TestEdgeSwipe* swipe = [TestEdgeSwipe new];
    swipe.start = CGPointMake(x, CGRectGetMidY(window.bounds));
    swipe.distance = distance;
    [window addGestureRecognizer:swipe];
    NFBBackCoordinator* back = NFBBackCoordinator.shared;
    BOOL accepted = [back gestureRecognizer:swipe shouldReceiveTouch:(UITouch*)(id)swipe] &&
                    [back gestureRecognizerShouldBegin:swipe];
    if (accepted) [back panned:swipe];
    [window removeGestureRecognizer:swipe];
    return accepted;
}

void RunSplitBackGestureTests(UIWindow* window, void (^record)(NSString*, BOOL), void (^done)(void)) {
    UIViewController* root = [UIViewController new];
    window.rootViewController = root;
    UIViewController* post = [UIViewController new];
    UINavigationController* detail = [[UINavigationController alloc] initWithRootViewController:post];
    BHTSplitTweetHostController* host = [[BHTSplitTweetHostController alloc] initWithContent:[UIViewController new] detail:detail];
    BHTSplitTweetState* state = [BHTSplitTweetState new];
    state.detail = detail;
    state.glassHost = host;
    state.emptyController = [UIViewController new];
    objc_setAssociatedObject(host, &BHTSplitTweetStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    void (^open)(void) = ^{
        state.active = YES;
        state.conversation = post;
        [detail setViewControllers:@[post] animated:NO];
        [host setDetailVisible:YES];
    };
    CGFloat right = CGRectGetMaxX(window.bounds) - 5;
    BOOL (^back)(void) = ^{ return Swipe(window, right, -100); };

    // An inactive host precedes the current one in the containment tree.
    BHTSplitTweetHostController* cached = [[BHTSplitTweetHostController alloc] initWithContent:[UIViewController new]
                                                                                       detail:[UINavigationController new]];
    [root addChildViewController:cached];
    [cached didMoveToParentViewController:root];
    [root addChildViewController:host];
    host.view.frame = root.view.bounds;
    [root.view addSubview:host.view];
    [host didMoveToParentViewController:root];
    open();
    record(@"right_edge_finds_visible_split_after_inactive_host", back() && !state.active);
    [host finishColumnAnimation];
    [cached willMoveToParentViewController:nil];
    [cached removeFromParentViewController];
    open();

    // A real editor takes one back. A did-show from elsewhere after the field
    // goes away must not eat any subsequent gesture in this window.
    UITextField* editor = [[UITextField alloc] initWithFrame:CGRectMake(10, 10, 150, 44)];
    [post.view addSubview:editor];
    BOOL focused = [editor becomeFirstResponder];
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    [center postNotificationName:UIKeyboardDidShowNotification object:nil];
    record(@"right_edge_dismisses_active_reply_editor_first", focused && back() && !editor.isFirstResponder && state.active);
    [editor removeFromSuperview];
    [center postNotificationName:UIKeyboardDidShowNotification object:nil];
    record(@"stale_keyboard_notification_does_not_consume_split_back", back() && !state.active);
    [center postNotificationName:UIKeyboardWillHideNotification object:nil];
    [host finishColumnAnimation];
    open();

    UIViewController* reply = [UIViewController new];
    reply.navigationItem.hidesBackButton = YES;
    [detail pushViewController:reply animated:NO];
    BOOL accepted = back();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        record(@"right_edge_pops_reply_with_hidden_back_item", accepted && state.active && detail.topViewController == post);
        open();
        [detail pushViewController:reply animated:YES];
        record(@"right_edge_during_reply_push_keeps_pane_open", detail.transitionCoordinator && back() && state.active);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2), dispatch_get_main_queue(), ^{
            record(@"deferred_back_returns_to_original_post", state.active && detail.topViewController == post);
            open();
            [detail pushViewController:reply animated:YES];
            back();
            [host finishColumnAnimation];
            [state closeDetail:nil];
            [host finishColumnAnimation];
            UIViewController* replacement = [UIViewController new];
            state.conversation = replacement;
            state.active = YES;
            [detail setViewControllers:@[replacement] animated:NO];
            [host setDetailVisible:YES];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                record(@"deferred_back_spares_replacement_post", state.active && detail.topViewController == replacement);
                [detail pushViewController:reply animated:NO];
                CGFloat divider = CGRectGetMinX([detail.view convertRect:detail.view.bounds toView:window]);
                record(@"divider_swipe_closes_nested_detail", Swipe(window, divider + 4, 100) && !state.active);
                [host finishColumnAnimation];
                state.active = YES;
                state.conversation = post;
                [detail setViewControllers:@[post] animated:NO];
                [host setDetailVisible:YES animated:YES completion:nil];
                [host.columnAnimator pauseAnimation];
                host.columnAnimator.fractionComplete = 0.35;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 8), dispatch_get_main_queue(), ^{
                    CALayer* layer = detail.view.layer.presentationLayer;
                    CGFloat visibleX = CGRectGetMinX([layer convertRect:layer.bounds toLayer:window.layer.presentationLayer]);
                    record(@"moving_divider_accepts_swipe_at_displayed_position",
                           visibleX > divider + 60 && Swipe(window, visibleX + 2, 100) && !state.active);
                    [host finishColumnAnimation];
                    done();
                });
            });
        });
    });
}
