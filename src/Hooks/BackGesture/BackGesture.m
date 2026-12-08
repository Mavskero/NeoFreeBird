//
//  BackGesture.m
//  NeoFreeBird
//
//  Android-style back gesture, everywhere in the app.
//
//  Put a finger on the left or right edge of the screen and drag inward. An
//  arrow follows the finger; once it has been dragged far enough the arrow
//  lights up with a light tap. Let go then to go back, or drag back toward the
//  edge to cancel. Within the edge strip the gesture wins over everything else
//  that starts there (UIKit's swipe back, the side drawer swipe, the timeline
//  pager, media carousels).
//
//  "Back" does the first of these that applies, like Android's back stack:
//    1. hide the keyboard
//    2. close the side drawer
//    3. something shown on top (an alert, menu, sheet, media viewer, the
//       composer): cancel it, go back inside it, or close it the way its own
//       Close/Cancel button would (so "discard this post?" still asks)
//    4. a tweet open in the split column (wide screens): from the right edge,
//       back one page inside the column, then close it; from the left edge, or
//       rightward from the column's own left edge (the divider), close it
//    5. go back to the previous page. On a tweet's comments the edge matters:
//       from the right, one comment page at a time (the last one closes the
//       comments); from the left, all the comment pages at once, back to the
//       page the tweet was opened from
//    6. on another tab: go to the first tab (Home)
//    7. on Home: scroll the timeline to the top and refresh it
//    8. right after that, if turned on: swipe once more to leave the app
//
//  X's own swipes that open the side drawer (from the edge or from the middle
//  of the screen) are turned off while this is on; the profile picture still
//  opens it. A light tap marks the point where letting go goes back, and a
//  firmer one the refresh (both can be turned off).
//

#import <UIKit/UIGestureRecognizerSubclass.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/BHTBundle.h"
#import "Core/BHTSettings.h"
#import "Hooks/BackGesture/BackGestureWidth.h"
#import "Hooks/SplitTweetView/SplitTweetView.h"

static NSString* const NFBBackGestureKey = @"android_back_gesture";
static NSString* const NFBBackGestureSidesKey = @"android_back_gesture_sides";
static NSString* const NFBBackGestureExitKey = @"android_back_gesture_exit";
static NSString* const NFBBackGestureHapticsKey = @"android_back_gesture_haptics";

static const CGFloat NFBBackFling = 900.0;   // or a quick flick...
static const CGFloat NFBBackFlingMin = 24.0; // ...of at least this much
// as long as the "swipe again to leave" notice stays on screen
static const NSTimeInterval NFBBackExitWindow = 3.0;
static const void* NFBBackAttachedKey = &NFBBackAttachedKey;

typedef NS_ENUM(NSInteger, NFBBackAction) {
    NFBBackActionNone = 0,
    NFBBackActionKeyboard,
    NFBBackActionCloseDrawer,
    NFBBackActionCancelAlert,
    NFBBackActionPopPresented,
    NFBBackActionBarButton,
    NFBBackActionDismissPresented,
    NFBBackActionAttemptDismiss,
    NFBBackActionPop,
    NFBBackActionPopToPage,
    NFBBackActionSplitBack,
    NFBBackActionCloseSplit,
    NFBBackActionRefreshHome,
    NFBBackActionBackButton,
    NFBBackActionFirstTab,
    NFBBackActionExitApp,
};

static BOOL NFBBackEnabled(void) {
    return [BHTSettings boolForKey:NFBBackGestureKey];
}

// 0 both edges, 1 left only, 2 right only
static NSInteger NFBBackSides(void) {
    return [BHTSettings integerForKey:NFBBackGestureSidesKey];
}

// Each edge of each screen has its own width (BackGestureWidth.m).
static CGFloat NFBBackZone(UIWindow* window, BOOL left) {
    NSInteger width = NFBBackGestureWidth(NFBWindowOnInnerScreen(window), left);
    // In landscape the notch side has a wide inset; start the strip where the
    // content starts so the edge stays easy to reach.
    CGFloat inset = left ? window.safeAreaInsets.left : window.safeAreaInsets.right;
    return MAX((CGFloat)width, inset > 0.0 ? inset + 8.0 : 0.0);
}

#pragma mark - Looking around the screen

static id NFBSend(id object, NSString* name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL NFBBool(id object, NSString* name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL NFBViewVisible(UIView* view) {
    if (view.window == nil) return NO;
    for (UIView* walk = view; walk != nil; walk = walk.superview) {
        if (walk.hidden || walk.alpha < 0.01) return NO;
    }
    return !CGRectIsEmpty(view.bounds);
}

static UIViewController* NFBFindController(UIViewController* root, Class cls, NSUInteger depth) {
    if (root == nil || cls == Nil || depth > 30) return nil;
    if ([root isKindOfClass:cls]) return root;
    for (UIViewController* child in root.childViewControllers) {
        UIViewController* found = NFBFindController(child, cls, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

// A tweet's comments page (the page a tweet opens to, and every reply opened from it).
static BOOL NFBHaptics(void) {
    return [BHTSettings boolForKey:NFBBackGestureHapticsKey];
}

#pragma mark - The tweet split column (SplitTweetView)

// Cached tabs can retain several hosts. Only the state whose detail is on
// screen owns back, even when an earlier host has no open conversation.
static BHTSplitTweetState* NFBVisibleSplit(UIViewController* controller, UIWindow* window) {
    if (!controller || controller.viewIfLoaded.window != window || controller.view.hidden) return nil;
    BHTSplitTweetState* state = BHTTweetState(controller);
    if (state.active && !state.collapsed) {
        UIView* detail = state.detail.viewIfLoaded;
        if (detail.window == window && NFBViewVisible(detail) &&
            CGRectIntersectsRect(window.bounds, [detail convertRect:detail.bounds toView:window])) return state;
    }
    for (UIViewController* child in controller.childViewControllers.reverseObjectEnumerator) {
        BHTSplitTweetState* visible = NFBVisibleSplit(child, window);
        if (visible) return visible;
    }
    return nil;
}

static BHTSplitTweetState* NFBOpenSplit(UIWindow* window) {
    return NFBVisibleSplit(window.rootViewController, window);
}

// Where the split column starts, in window coordinates (NAN without one).
static CGFloat NFBSplitDividerX(UIWindow* window) {
    BHTSplitTweetState* state = NFBOpenSplit(window);
    if (!state) return NAN;
    UIView* detail = state.detail.view;
    if (state.glassHost.columnAnimator) {
        CALayer* presented = detail.layer.presentationLayer;
        CALayer* host = window.layer.presentationLayer;
        if (presented && host) return CGRectGetMinX([presented convertRect:presented.bounds toLayer:host]);
    }
    return CGRectGetMinX([detail convertRect:detail.bounds toView:window]);
}

#pragma mark - The timeline

// X's pull-to-refresh control of the timeline on screen: the one whose list
// covers the most of the window (Home's For you / Following pager keeps the
// other list off screen).
static UIControl* NFBTimelineRefreshControl(UIWindow* window, UIScrollView* __strong* list) {
    Class controlClass = NSClassFromString(@"TFNPullToRefreshControl");
    if (controlClass == Nil) return nil;
    __block UIControl* best = nil;
    __block UIScrollView* bestList = nil;
    __block CGFloat bestArea = 0.0;
    __block void (^walk)(UIView*, NSUInteger);
    __weak __block void (^weakWalk)(UIView*, NSUInteger);
    weakWalk = walk = ^(UIView* view, NSUInteger depth) {
        if (depth > 40 || view.hidden || view.alpha < 0.01) return;
        if ([view isKindOfClass:controlClass] && [view.superview isKindOfClass:UIScrollView.class]) {
            UIScrollView* scroll = (UIScrollView*)view.superview;
            CGRect frame = CGRectIntersection([scroll convertRect:scroll.bounds toView:window], window.bounds);
            CGFloat area = CGRectIsNull(frame) ? 0.0 : CGRectGetWidth(frame) * CGRectGetHeight(frame);
            if (NFBViewVisible(scroll) && area > bestArea) {
                best = (UIControl*)view;
                bestList = scroll;
                bestArea = area;
            }
            return;
        }
        for (UIView* subview in view.subviews)
            weakWalk(subview, depth + 1);
    };
    walk(window, 0);
    if (list != NULL) *list = bestList;
    return best;
}

// The same as pulling the list down past the top: X loads the newest posts.
static void NFBRefreshTimeline(UIControl* control, UIScrollView* list) {
    CGPoint top = CGPointMake(list.contentOffset.x, -list.adjustedContentInset.top);
    [list setContentOffset:top animated:NO];
    BOOL loading = NO;
    SEL loadingSelector = NSSelectorFromString(@"loading");
    if ([control respondsToSelector:loadingSelector]) {
        loading = ((BOOL (*)(id, SEL))objc_msgSend)(control, loadingSelector);
    }
    if (loading) return;
    SEL begin = NSSelectorFromString(@"_beginRefreshingFromScrollView:");
    if ([control respondsToSelector:begin]) {
        ((void (*)(id, SEL, id))objc_msgSend)(control, begin, list);
    } else {
        [control sendActionsForControlEvents:UIControlEventValueChanged];
    }
}

static BOOL NFBIsConversationPage(UIViewController* page) {
    static NSArray<Class>* classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<Class>* found = [NSMutableArray array];
        for (NSString* name in @[@"T1ConversationContainerViewController",
                                 @"T1TwitterSwift.ConversationContainerViewController"]) {
            Class cls = NSClassFromString(name);
            if (cls != Nil) [found addObject:cls];
        }
        classes = found;
    });
    // the page itself, or a wrapper right around it
    NSArray<UIViewController*>* level = page != nil ? @[page] : @[];
    for (NSUInteger depth = 0; depth < 3 && level.count != 0; depth++) {
        NSMutableArray<UIViewController*>* next = [NSMutableArray array];
        for (UIViewController* controller in level) {
            for (Class cls in classes) {
                if ([controller isKindOfClass:cls]) return YES;
            }
            [next addObjectsFromArray:controller.childViewControllers];
        }
        level = next;
    }
    return NO;
}

// Where the run of comment pages on top of the stack starts, or NSNotFound when
// the top page isn't a comments page.
static NSUInteger NFBConversationRunStart(UINavigationController* navigation) {
    NSArray<UIViewController*>* pages = navigation.viewControllers;
    NSUInteger start = pages.count;
    while (start > 0 && NFBIsConversationPage(pages[start - 1]))
        start--;
    return start == pages.count ? NSNotFound : start;
}

static UIControl* NFBFindControl(UIView* root, BOOL (^match)(UIControl* control), NSUInteger depth) {
    if (root == nil || depth > 40 || root.hidden) return nil;
    if ([root isKindOfClass:UIControl.class] && match((UIControl*)root)) return (UIControl*)root;
    for (UIView* subview in root.subviews) {
        UIControl* found = NFBFindControl(subview, match, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static NSSet<NSString*>* NFBBackLabels(void) {
    static NSSet<NSString*>* labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = [NSSet setWithArray:@[@"back", @"navigate up", @"返回", @"後退", @"上一頁",
                                       @"戻る", @"뒤로", @"zurück", @"retour", @"atrás", @"volver",
                                       @"indietro", @"voltar", @"назад", @"geri", @"wstecz",
                                       @"kembali", @"tillbaka", @"natrag", @"رجوع"]];
    });
    return labels;
}

// The app lock covers the window with its own view; going back underneath it
// would change screens the user can't see (and hasn't unlocked).
static BOOL NFBPadlockShowing(UIWindow* window) {
    for (UIView* view in window.subviews) {
        if ([view.nextResponder isKindOfClass:AuthViewController.class] && NFBViewVisible(view)) return YES;
    }
    return NO;
}

static UIViewController* NFBTopPresented(UIViewController* root) {
    UIViewController* top = root;
    while (top.presentedViewController != nil && !top.presentedViewController.isBeingDismissed) {
        top = top.presentedViewController;
    }
    return top;
}

// The deepest on-screen navigation controller that has something to go back to.
static void NFBFindNavigation(UIViewController* controller, UINavigationController* __strong* best,
                              NSUInteger depth) {
    if (controller == nil || depth > 30 || !controller.isViewLoaded) return;
    UIView* view = controller.view;
    if (view.window == nil || view.hidden) return;
    if ([controller isKindOfClass:UINavigationController.class]) {
        UINavigationController* navigation = (UINavigationController*)controller;
        if (navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil) {
            *best = navigation;
        }
    }
    for (UIViewController* child in controller.childViewControllers) {
        NFBFindNavigation(child, best, depth + 1);
    }
}

// The page's own leading bar button (Close, Cancel, ✕) when it is a plain
// target/action item or wraps a button.
static UIBarButtonItem* NFBLeadingBarItem(UIViewController* controller) {
    UIViewController* page = controller;
    if ([page isKindOfClass:UINavigationController.class]) {
        page = ((UINavigationController*)page).topViewController;
    }
    UIBarButtonItem* item = page.navigationItem.leftBarButtonItems.firstObject;
    if (item == nil || !item.enabled) return nil;
    if ([item.customView isKindOfClass:UIControl.class]) {
        return ((UIControl*)item.customView).enabled ? item : nil;
    }
    return (item.target != nil && item.action != NULL) ? item : nil;
}

static void NFBTriggerBarItem(UIBarButtonItem* item) {
    if ([item.customView isKindOfClass:UIControl.class]) {
        [(UIControl*)item.customView sendActionsForControlEvents:UIControlEventTouchUpInside];
        return;
    }
    [UIApplication.sharedApplication sendAction:item.action to:item.target from:item forEvent:nil];
}

static UIControl* NFBBackButton(UIView* root, UIWindow* window) {
    return NFBFindControl(root, ^BOOL(UIControl* control) {
        if (!NFBViewVisible(control) || !control.enabled) return NO;
        CGRect frame = [control convertRect:control.bounds toView:window];
        if (CGRectGetMinY(frame) > 160.0 || CGRectGetMinX(frame) > CGRectGetWidth(window.bounds) * 0.3) return NO;
        NSString* label = control.accessibilityLabel.lowercaseString;
        NSString* identifier = control.accessibilityIdentifier.lowercaseString ?: @"";
        return (label.length != 0 && [NFBBackLabels() containsObject:label]) ||
               [identifier isEqualToString:@"back"] || [identifier hasSuffix:@"backbutton"] ||
               [identifier hasSuffix:@"back_button"]; }, 0);
}

static UIAlertAction* NFBCancelAction(UIAlertController* alert) {
    for (UIAlertAction* action in alert.actions) {
        if (action.style == UIAlertActionStyleCancel && action.enabled) return action;
    }
    return nil;
}

static UIViewController* NFBAppNavigation(UIWindow* window) {
    return NFBFindController(window.rootViewController,
                             NSClassFromString(@"T1TabbedAppNavigationViewController"), 0);
}

static long long NFBSelectedTabIndex(UIViewController* appNavigation) {
    SEL selector = NSSelectorFromString(@"selectedIndex");
    if (![appNavigation respondsToSelector:selector]) return NSNotFound;
    return ((long long (*)(id, SEL))objc_msgSend)(appNavigation, selector);
}

static BOOL NFBSelectFirstTab(UIViewController* appNavigation) {
    UIViewController* tabBar = NFBFindController(appNavigation, NSClassFromString(@"T1TabBarViewController"), 0);
    NSArray* tabViews = NFBSend(tabBar, @"tabViews");
    SEL select = NSSelectorFromString(@"tabBarViewController:selectTabAtIndex:withView:");
    if (tabBar != nil && tabViews.count != 0 && [appNavigation respondsToSelector:select]) {
        // the same path a tap on the tab takes
        ((void (*)(id, SEL, id, long long, id))objc_msgSend)(appNavigation, select, tabBar, 0, tabViews.firstObject);
        return YES;
    }
    SEL home = NSSelectorFromString(@"handleHomePanelKeyCommand");
    if ([appNavigation respondsToSelector:home]) {
        ((void (*)(id, SEL))objc_msgSend)(appNavigation, home);
        return YES;
    }
    return NO;
}

#pragma mark - Toast

static __weak UILabel* NFBCurrentToast;

// Takes the "swipe again to leave" notice away at once (the offer no longer holds).
static void NFBHideToast(void) {
    UILabel* label = NFBCurrentToast;
    if (label == nil) return;
    NFBCurrentToast = nil;
    [UIView animateWithDuration:0.15
        animations:^{ label.alpha = 0.0; }
        completion:^(__unused BOOL finished) { [label removeFromSuperview]; }];
}

static void NFBShowToast(UIWindow* window, NSString* text) {
    if (window == nil || text.length == 0) return;
    UILabel* current = NFBCurrentToast;
    [current removeFromSuperview];

    UILabel* label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    label.textColor = UIColor.whiteColor;
    label.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.9];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.layer.cornerRadius = 18.0;
    label.layer.masksToBounds = YES;
    label.userInteractionEnabled = NO;
    label.layer.zPosition = 10000.0;
    CGFloat maxWidth = CGRectGetWidth(window.bounds) - 64.0;
    CGSize size = [label sizeThatFits:CGSizeMake(maxWidth - 32.0, CGFLOAT_MAX)];
    CGFloat width = MIN(maxWidth, size.width + 32.0);
    CGFloat height = MAX(36.0, size.height + 16.0);
    CGFloat bottom = CGRectGetHeight(window.bounds) - window.safeAreaInsets.bottom - 96.0;
    label.frame = CGRectMake((CGRectGetWidth(window.bounds) - width) / 2.0, bottom - height, width, height);
    label.alpha = 0.0;
    [window addSubview:label];
    NFBCurrentToast = label;

    [UIView animateWithDuration:0.2 animations:^{ label.alpha = 1.0; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NFBBackExitWindow * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       [UIView animateWithDuration:0.25
                           animations:^{ label.alpha = 0.0; }
                           completion:^(__unused BOOL finished) {
                               [label removeFromSuperview];
                               if (NFBCurrentToast == label) NFBCurrentToast = nil;
                           }];
                   });
}

#pragma mark - The arrow

@interface NFBBackArrowView : UIView
// where a swipe going right starts from (0, or the split column's divider)
@property (nonatomic, assign) CGFloat originX;
@property (nonatomic, strong) UIImageView* chevron;
@property (nonatomic, assign) BOOL armed;
@end

@implementation NFBBackArrowView

- (instancetype)init {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 40.0, 64.0)];
    if (self) {
        self.userInteractionEnabled = NO;
        self.layer.cornerRadius = 20.0;
        self.layer.zPosition = 10000.0;
        self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.82];
        self.layer.shadowColor = UIColor.blackColor.CGColor;
        self.layer.shadowOpacity = 0.25;
        self.layer.shadowRadius = 6.0;
        self.layer.shadowOffset = CGSizeZero;
        _chevron = [[UIImageView alloc] initWithFrame:CGRectInset(self.bounds, 9.0, 20.0)];
        _chevron.contentMode = UIViewContentModeScaleAspectFit;
        _chevron.tintColor = UIColor.whiteColor;
        [self addSubview:_chevron];
        self.alpha = 0.0;
    }
    return self;
}

- (void)pointLeft:(BOOL)left {
    UIImageSymbolConfiguration* config =
        [UIImageSymbolConfiguration configurationWithPointSize:18.0
                                                        weight:UIImageSymbolWeightBold];
    self.chevron.image = [UIImage systemImageNamed:left ? @"chevron.left" : @"chevron.right"
                                 withConfiguration:config];
}

// progress 0...1 toward going back; y is the finger's height
- (void)updateWithProgress:(CGFloat)progress fromLeft:(BOOL)left y:(CGFloat)y inView:(UIView*)host {
    progress = MAX(0.0, MIN(1.0, progress));
    const CGFloat width = CGRectGetWidth(host.bounds);
    const CGFloat half = CGRectGetHeight(self.bounds) / 2.0;
    const CGFloat travel = -14.0 + 40.0 * progress; // starts tucked under the edge
    const CGFloat x = left ? self.originX + travel + 20.0 : width - travel - 20.0;
    y = MAX(half + 8.0, MIN(CGRectGetHeight(host.bounds) - half - 8.0, y));
    self.center = CGPointMake(x, y);
    const CGFloat scale = 0.75 + 0.25 * progress;
    self.transform = CGAffineTransformMakeScale(scale, scale);
    self.alpha = 0.35 + 0.65 * progress;
    self.chevron.alpha = self.armed ? 1.0 : 0.55;
}

@end

#pragma mark - The gesture

// Always wins against the gestures it overlaps with.
@interface NFBBackPanGestureRecognizer : UIPanGestureRecognizer
// started on the split column's left edge (the divider), going right
@property (nonatomic, assign) BOOL fromDivider;
@property (nonatomic, assign) CGFloat dividerX;
@property (nonatomic, assign) BOOL fromLeft;
@end

@implementation NFBBackPanGestureRecognizer
- (BOOL)canPreventGestureRecognizer:(__unused UIGestureRecognizer*)prevented {
    return YES;
}
- (BOOL)canBePreventedByGestureRecognizer:(__unused UIGestureRecognizer*)preventing {
    return NO;
}
@end

#pragma mark - A swipe never becomes a tap

// A touch that moved like a swipe never ends as a tap: a back swipe that
// started outside the edge strip, or any other drag that nothing scrolled,
// must not open the post, profile or button the finger started on.
//
// Once one finger has moved past 14pt the touch is withdrawn from the views
// (buttons, cells, links), and a scroll view's held-back "down" is
// dropped: a sideways swipe in a vertical feed never scrolls, so on lift the
// held "down" and "up" would otherwise reach the cell together, as a tap.
// Gesture recognizers keep their touches, so scrolling, the timeline pager,
// media viewers, pinches and long presses work as before. Sliders, switches and
// other tracking controls, text, web views and video scrubbers keep their
// drags. Off together with the back swipe.
static const CGFloat NFBSwipeTapSlop = 14.0;
static const void* NFBSwipeTapGuardKey = &NFBSwipeTapGuardKey;

#pragma mark - Touch counter

// Counts touch sequences in the app's windows without taking part in them, so "swipe again
// to leave" can tell whether anything (a tap, a scroll, opening a page) happened between
// the refresh and the next swipe: only the very next touch may be the leaving swipe.
static NSUInteger NFBTouchCount = 0;
static void (^NFBTouchCountChanged)(void);

@interface NFBTouchCounter : UIGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation NFBTouchCounter

- (instancetype)init {
    if ((self = [super initWithTarget:nil action:nil])) {
        self.delegate = self;
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    BOOL fresh = YES;
    for (UITouch* touch in (event.allTouches ?: touches)) {
        if (touch.phase != UITouchPhaseBegan) fresh = NO;
    }
    if (fresh) {
        NFBTouchCount += 1;
        if (NFBTouchCountChanged) NFBTouchCountChanged();
    }
    self.state = UIGestureRecognizerStateFailed;
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer*)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(__unused UIGestureRecognizer*)other {
    return YES;
}

- (BOOL)canPreventGestureRecognizer:(__unused UIGestureRecognizer*)prevented {
    return NO;
}

- (BOOL)canBePreventedByGestureRecognizer:(__unused UIGestureRecognizer*)preventing {
    return NO;
}

@end

@interface NFBSwipeTapGuard : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic) CGPoint start;
@property (nonatomic) BOOL tracking;
@end

@implementation NFBSwipeTapGuard

- (instancetype)init {
    self = [super initWithTarget:nil action:NULL];
    if (self) {
        self.delegate = self;
        self.cancelsTouchesInView = YES;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (self.tracking || touches.count != 1 || event.allTouches.count > 1 || !NFBBackEnabled()) {
        if (self.state == UIGestureRecognizerStatePossible) self.state = UIGestureRecognizerStateFailed;
        return;
    }
    self.tracking = YES;
    self.start = [touches.anyObject locationInView:self.view];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    if (self.state != UIGestureRecognizerStatePossible || !self.tracking) return;
    if (event.allTouches.count > 1) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    UITouch* touch = touches.anyObject;
    CGPoint point = [touch locationInView:self.view];
    if (hypot(point.x - self.start.x, point.y - self.start.y) <= NFBSwipeTapSlop) return;
    if ([NFBSwipeTapGuard keepsDrag:touch]) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    // UIScrollView's private recognizer that holds touches back from its content.
    for (UIGestureRecognizer* recognizer in touch.gestureRecognizers) {
        if (recognizer.delaysTouchesBegan && [recognizer.view isKindOfClass:UIScrollView.class] && ![recognizer isKindOfClass:UIPanGestureRecognizer.class]) {
            recognizer.enabled = NO;
            recognizer.enabled = YES;
        }
    }
    self.state = UIGestureRecognizerStateBegan;
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    BOOL active = self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged;
    self.state = active ? UIGestureRecognizerStateEnded : UIGestureRecognizerStateFailed;
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    BOOL active = self.state == UIGestureRecognizerStateBegan || self.state == UIGestureRecognizerStateChanged;
    self.state = active ? UIGestureRecognizerStateCancelled : UIGestureRecognizerStateFailed;
}

- (void)reset {
    [super reset];
    self.tracking = NO;
}

// Never in anyone's way: it only takes the touch away from views.
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other {
    return YES;
}

- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer*)prevented {
    return NO;
}

// Views whose own drag is the point of touching them.
+ (BOOL)keepsDrag:(UITouch*)touch {
    for (UIView* view = touch.view; view != nil; view = view.superview) {
        if ([view conformsToProtocol:@protocol(UITextInput)]) return YES;
        // Sliders, switches, scrubbers: controls that track the finger.
        if ([view isKindOfClass:UIControl.class] && ![view isKindOfClass:UIButton.class]) return YES;
        NSString* name = NSStringFromClass(view.class);
        if ([name hasPrefix:@"WK"] || [name containsString:@"PlayerBar"] || [name containsString:@"Scrub"] || [name containsString:@"Seek"] || [name containsString:@"Slider"]) {
            return YES;
        }
    }
    return NO;
}

+ (void)installOnWindow:(UIWindow*)window {
    if (objc_getAssociatedObject(window, NFBSwipeTapGuardKey) != nil) return;
    NFBSwipeTapGuard* guard = [NFBSwipeTapGuard new];
    [window addGestureRecognizer:guard];
    objc_setAssociatedObject(window, NFBSwipeTapGuardKey, guard, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end

@interface NFBBackCoordinator : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NFBBackArrowView* arrow;
@property (nonatomic, strong) UIImpactFeedbackGenerator* haptic;
@property (nonatomic, strong) UIImpactFeedbackGenerator* refreshHaptic;
@property (nonatomic, strong) NSDate* exitArmedAt;
// The touch that armed "swipe again to leave" (see NFBTouchCounter).
@property (nonatomic, assign) NSUInteger exitArmedTouch;
@property (nonatomic, assign) BOOL keyboardShown;
+ (instancetype)shared;
@end

@implementation NFBBackCoordinator

+ (instancetype)shared {
    static NFBBackCoordinator* shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [NFBBackCoordinator new];
        __weak NFBBackCoordinator* weakShared = shared;
        NFBTouchCountChanged = ^{
            NFBBackCoordinator* coordinator = weakShared;
            // A second touch since arming: the offer is over, and its notice goes.
            if (coordinator.exitArmedAt != nil && NFBTouchCount > coordinator.exitArmedTouch + 1) {
                [coordinator disarmExit];
            }
        };
    });
    return shared;
}

// "Swipe again to leave" holds only within the time window and only if this swipe is the
// very next touch after the one that armed it.
- (BOOL)exitArmedNow {
    return self.exitArmedAt != nil && -self.exitArmedAt.timeIntervalSinceNow < NFBBackExitWindow &&
           NFBTouchCount == self.exitArmedTouch + 1;
}

- (void)armExit:(UIWindow*)window {
    self.exitArmedAt = [NSDate date];
    self.exitArmedTouch = NFBTouchCount;
    NFBShowToast(window, [[BHTBundle sharedBundle] localizedStringForKey:@"ANDROID_BACK_GESTURE_EXIT_TOAST"]);
}

- (void)disarmExit {
    if (self.exitArmedAt == nil) return;
    self.exitArmedAt = nil;
    NFBHideToast();
}

#pragma mark Back stack

// What closes a page shown on top, given the page.
- (NFBBackAction)actionForPresented:(UIViewController*)top fromLeft:(BOOL)fromLeft target:(id __strong*)target {
    if ([top isKindOfClass:UIAlertController.class]) {
        if (NFBCancelAction((UIAlertController*)top) == nil) return NFBBackActionNone; // has to be answered
        *target = top;
        return NFBBackActionCancelAlert;
    }

    UINavigationController* navigation = nil;
    NFBFindNavigation(top, &navigation, 0);
    BOOL closeComments = NO; // left edge with nothing but comment pages in this sheet
    if (navigation != nil && !navigation.topViewController.navigationItem.hidesBackButton) {
        NSUInteger start = fromLeft ? NFBConversationRunStart(navigation) : NSNotFound;
        if (start == NSNotFound || start + 1 == navigation.viewControllers.count) {
            *target = navigation;
            return NFBBackActionPopPresented;
        }
        if (start > 0) {
            *target = navigation.viewControllers[start - 1];
            return NFBBackActionPopToPage;
        }
        closeComments = YES;
    }

    // Its own Close/Cancel: the composer asks to save or discard a draft there.
    UIViewController* page = closeComments ? navigation.viewControllers.firstObject
                                           : (navigation.topViewController ?: top);
    UIBarButtonItem* item = NFBLeadingBarItem(page);
    if (item == nil && page != top) item = NFBLeadingBarItem(top);
    if (item != nil) {
        *target = item;
        return NFBBackActionBarButton;
    }

    // Respect a page that doesn't want to be swiped away, like a sheet does.
    UIPresentationController* presentation = top.presentationController;
    id<UIAdaptivePresentationControllerDelegate> delegate = presentation.delegate;
    BOOL refuses = top.isModalInPresentation;
    if (!refuses && [delegate respondsToSelector:@selector(presentationControllerShouldDismiss:)]) {
        refuses = ![delegate presentationControllerShouldDismiss:presentation];
    }
    if (refuses) {
        if (![delegate respondsToSelector:@selector(presentationControllerDidAttemptToDismiss:)]) {
            return NFBBackActionNone;
        }
        *target = top;
        return NFBBackActionAttemptDismiss;
    }
    *target = top;
    return NFBBackActionDismissPresented;
}

// Works out what back would do now. target receives what to act on.
//
// The edge matters on a tweet's comments: from the right, back goes one comment
// page at a time and closes the comments after the first one; from the left it
// closes all the comment pages at once, back to where the tweet was opened.
- (NFBBackAction)actionForWindow:(UIWindow*)window
                        fromLeft:(BOOL)fromLeft
                     fromDivider:(BOOL)fromDivider
                          target:(id __strong*)target {
    *target = nil;
    if (window == nil || !NFBBackEnabled() || NFBPadlockShowing(window)) return NFBBackActionNone;

    // 1. keyboard
    if (self.keyboardShown) {
        // Keyboard notifications span windows and can outlive the reply field.
        UIResponder* responder = NFBSend(window, @"firstResponder");
        if ([responder conformsToProtocol:@protocol(UIKeyInput)] || responder.inputView != nil) {
            *target = responder;
            return NFBBackActionKeyboard;
        }
    }

    UIViewController* root = window.rootViewController;
    UIViewController* appNavigation = NFBAppNavigation(window);

    // 2. side drawer
    if (NFBBool(appNavigation, @"isDashOpen") &&
        [appNavigation respondsToSelector:NSSelectorFromString(@"dismissDashAnimated:completion:")]) {
        *target = appNavigation;
        return NFBBackActionCloseDrawer;
    }

    // 3. something shown on top
    UIViewController* top = NFBTopPresented(root);
    if (top != nil && top != root && top.isViewLoaded && NFBViewVisible(top.view)) {
        NSString* name = NSStringFromClass(top.class);
        BOOL system = [name containsString:@"Keyboard"] || [name containsString:@"PictureInPicture"] ||
                      [name hasPrefix:@"_UI"];
        if (!system) return [self actionForPresented:top fromLeft:fromLeft target:target];
    }

    // 4. a tweet in the split column
    BHTSplitTweetState* split = NFBOpenSplit(window);
    if (split) {
        *target = split;
        return fromLeft || fromDivider ? NFBBackActionCloseSplit : NFBBackActionSplitBack;
    }

    // 5. previous page
    UINavigationController* navigation = nil;
    NFBFindNavigation(root, &navigation, 0);
    if (navigation != nil) {
        UIViewController* page = navigation.topViewController;
        if (!page.navigationItem.hidesBackButton) {
            NSUInteger start = fromLeft ? NFBConversationRunStart(navigation) : NSNotFound;
            if (start != NSNotFound && start + 1 < navigation.viewControllers.count) {
                *target = navigation.viewControllers[start > 0 ? start - 1 : 0];
                return NFBBackActionPopToPage;
            }
            *target = navigation;
            return NFBBackActionPop;
        }
        UIBarButtonItem* item = NFBLeadingBarItem(page);
        if (item != nil) {
            *target = item;
            return NFBBackActionBarButton;
        }
    }
    UIControl* back = NFBBackButton(window, window);
    if (back != nil) {
        *target = back;
        return NFBBackActionBackButton;
    }

    // 6. another tab
    long long selected = NFBSelectedTabIndex(appNavigation);
    if (selected != NSNotFound && selected > 0) {
        *target = appNavigation;
        return NFBBackActionFirstTab;
    }

    // 8. just refreshed: leave the app
    BOOL exitOn = [BHTSettings boolForKey:NFBBackGestureExitKey] && window.isKeyWindow;
    if (exitOn && [self exitArmedNow]) {
        *target = window;
        return NFBBackActionExitApp;
    }
    // 7. Home: to the top of the timeline, and refresh it
    UIControl* refresh = NFBTimelineRefreshControl(window, NULL);
    if (refresh != nil) {
        *target = refresh;
        return NFBBackActionRefreshHome;
    }
    if (exitOn) { // no timeline on screen: the plain swipe-twice exit
        *target = window;
        return NFBBackActionExitApp;
    }
    return NFBBackActionNone;
}

// A right-edge swipe during a reply push/pop belongs to this conversation.
// Let UIKit finish changing the stack before deciding which page is left.
- (void)goBackInSplit:(BHTSplitTweetState*)split window:(UIWindow*)window {
    UINavigationController* detail = split.detail;
    if (detail.transitionCoordinator) {
        UIViewController* page = detail.topViewController;
        UIViewController* conversation = split.conversation;
        [detail.transitionCoordinator animateAlongsideTransition:nil completion:^(__unused id<UIViewControllerTransitionCoordinatorContext> context) {
            dispatch_async(dispatch_get_main_queue(), ^{
                id current = nil;
                if (split.conversation != conversation || detail.topViewController != page || detail.transitionCoordinator) return;
                NFBBackAction action = [self actionForWindow:window fromLeft:NO fromDivider:NO target:&current];
                if (action == NFBBackActionSplitBack && current == split) [self goBackInSplit:split window:window];
            });
        }];
        return;
    }
    if (detail.viewControllers.count > 1) {
        [detail popViewControllerAnimated:YES];
    } else {
        [split closeDetail:nil];
    }
}

- (void)performAction:(NFBBackAction)action target:(id)target window:(UIWindow*)window {
    if (action != NFBBackActionExitApp) [self disarmExit];
    switch (action) {
        case NFBBackActionKeyboard:
            if ([target isKindOfClass:UIResponder.class] && [target resignFirstResponder]) break;
            [window endEditing:YES];
            break;
        case NFBBackActionCloseDrawer:
            ((void (*)(id, SEL, BOOL, id))objc_msgSend)(target, NSSelectorFromString(@"dismissDashAnimated:completion:"),
                                                        YES, nil);
            break;
        case NFBBackActionCancelAlert: {
            UIAlertController* alert = target;
            UIAlertAction* cancel = NFBCancelAction(alert);
            void (^handler)(UIAlertAction*) = nil;
            @try {
                handler = [cancel valueForKey:@"handler"];
            } @catch (__unused NSException* exception) {
            }
            [alert dismissViewControllerAnimated:YES
                                      completion:^{
                                          if (handler != nil) handler(cancel);
                                      }];
            break;
        }
        case NFBBackActionPopPresented:
        case NFBBackActionPop:
            [(UINavigationController*)target popViewControllerAnimated:YES];
            break;
        case NFBBackActionSplitBack:
            [self goBackInSplit:target window:window];
            break;
        case NFBBackActionCloseSplit:
            [(BHTSplitTweetState*)target closeDetail:nil];
            break;
        case NFBBackActionRefreshHome: {
            UIControl* control = target;
            if ([control.superview isKindOfClass:UIScrollView.class]) {
                NFBRefreshTimeline(control, (UIScrollView*)control.superview);
            }
            if (NFBHaptics()) {
                if (self.refreshHaptic == nil) {
                    self.refreshHaptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
                }
                [self.refreshHaptic impactOccurred];
            }
            if ([BHTSettings boolForKey:NFBBackGestureExitKey] && window.isKeyWindow) {
                [self armExit:window];
            }
            break;
        }
        case NFBBackActionPopToPage: {
            UIViewController* page = target;
            [page.navigationController popToViewController:page animated:YES];
            break;
        }
        case NFBBackActionBarButton:
            NFBTriggerBarItem(target);
            break;
        case NFBBackActionDismissPresented: {
            UIViewController* presented = target;
            UIPresentationController* presentation = presented.presentationController;
            id<UIAdaptivePresentationControllerDelegate> delegate = presentation.delegate;
            // tell it the way a swipe-down on a sheet would
            if ([delegate respondsToSelector:@selector(presentationControllerWillDismiss:)]) {
                [delegate presentationControllerWillDismiss:presentation];
            }
            [presented dismissViewControllerAnimated:YES
                                          completion:^{
                                              if ([delegate respondsToSelector:@selector(presentationControllerDidDismiss:)]) {
                                                  [delegate presentationControllerDidDismiss:presentation];
                                              }
                                          }];
            break;
        }
        case NFBBackActionAttemptDismiss: {
            UIPresentationController* presentation = ((UIViewController*)target).presentationController;
            [presentation.delegate presentationControllerDidAttemptToDismiss:presentation];
            break;
        }
        case NFBBackActionBackButton:
            [(UIControl*)target sendActionsForControlEvents:UIControlEventTouchUpInside];
            break;
        case NFBBackActionFirstTab:
            NFBSelectFirstTab(target);
            break;
        case NFBBackActionExitApp:
            if ([self exitArmedNow]) {
                self.exitArmedAt = nil;
                // same as pressing the home button: the app goes to the background
                SEL suspend = NSSelectorFromString(@"suspend");
                if ([UIApplication.sharedApplication respondsToSelector:suspend]) {
                    ((void (*)(id, SEL))objc_msgSend)(UIApplication.sharedApplication, suspend);
                }
            } else {
                [self armExit:window];
            }
            break;
        case NFBBackActionNone:
            break;
    }
}

#pragma mark Gesture recognizer delegate

- (BOOL)isOurs:(UIGestureRecognizer*)recognizer {
    return [recognizer isKindOfClass:NFBBackPanGestureRecognizer.class];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer shouldReceiveTouch:(UITouch*)touch {
    UIWindow* window = (UIWindow*)recognizer.view;
    if (![window isKindOfClass:UIWindow.class] || !NFBBackEnabled()) return NO;
    if (recognizer.numberOfTouches > 0) return NO;
    CGPoint point = [touch locationInView:window];
    const CGFloat width = CGRectGetWidth(window.bounds);
    const NSInteger sides = NFBBackSides();
    BOOL left = sides != 2 && point.x <= NFBBackZone(window, YES);
    BOOL right = sides != 1 && point.x >= width - NFBBackZone(window, NO);
    // the split column's own left edge: swiping right from there closes it
    BOOL divider = NO;
    CGFloat dividerX = 0.0;
    if (!left && !right && sides != 2) {
        dividerX = NFBSplitDividerX(window);
        CGFloat zone = NFBBackZone(window, YES);
        divider = !isnan(dividerX) && point.x >= dividerX - zone * 0.5 && point.x <= dividerX + zone * 1.5;
    }
    if (!left && !right && !divider) return NO;
    id target = nil;
    if ([self actionForWindow:window fromLeft:left fromDivider:divider target:&target] == NFBBackActionNone) return NO;
    NFBBackPanGestureRecognizer* pan = (NFBBackPanGestureRecognizer*)recognizer;
    pan.fromLeft = left || divider; // the direction: inward from the left is rightward
    pan.fromDivider = divider;
    pan.dividerX = divider ? dividerX : 0.0;
    return YES;
}

// Only a sideways drag toward the middle of the screen; anything else (like a
// vertical scroll that happens to start at the edge) fails at once.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)recognizer {
    if (![self isOurs:recognizer]) return NO;
    NFBBackPanGestureRecognizer* pan = (NFBBackPanGestureRecognizer*)recognizer;
    CGPoint translation = [pan translationInView:pan.view];
    CGPoint velocity = [pan velocityInView:pan.view];
    CGFloat inward = pan.fromLeft ? translation.x : -translation.x;
    CGFloat inwardVelocity = pan.fromLeft ? velocity.x : -velocity.x;
    if (inward <= 0.0 && inwardVelocity <= 0.0) return NO;
    return fabs(translation.x) >= fabs(translation.y) * 0.8 || fabs(velocity.x) >= fabs(velocity.y);
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer*)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(__unused UIGestureRecognizer*)other {
    return NO;
}

// Everything else that saw this touch waits until the back swipe has failed.
- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer*)recognizer
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer*)other {
    return ![self isOurs:other];
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer*)recognizer
    shouldRequireFailureOfGestureRecognizer:(__unused UIGestureRecognizer*)other {
    return NO;
}

#pragma mark Following the finger

- (void)panned:(NFBBackPanGestureRecognizer*)pan {
    UIWindow* window = (UIWindow*)pan.view;
    CGPoint translation = [pan translationInView:window];
    CGFloat inward = pan.fromLeft ? translation.x : -translation.x;
    // Set in the back gesture settings (default 48 pt, 0.75 of the old 64 pt).
    const CGFloat commitDistance = NFBBackGestureTriggerDistance();
    CGFloat y = [pan locationInView:window].y;
    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            if (self.arrow == nil) self.arrow = [NFBBackArrowView new];
            if (self.haptic == nil) {
                self.haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            }
            [self.haptic prepare];
            [self.arrow.layer removeAllAnimations];
            self.arrow.armed = NO;
            [self.arrow pointLeft:pan.fromLeft];
            self.arrow.originX = pan.fromDivider ? pan.dividerX : 0.0;
            [window addSubview:self.arrow];
            [self.arrow updateWithProgress:inward / commitDistance fromLeft:pan.fromLeft y:y inView:window];
            break;
        }
        case UIGestureRecognizerStateChanged: {
            BOOL armed = inward >= commitDistance;
            if (armed != self.arrow.armed) {
                self.arrow.armed = armed;
                if (armed && NFBHaptics()) [self.haptic impactOccurred];
            }
            [self.arrow updateWithProgress:inward / commitDistance fromLeft:pan.fromLeft y:y inView:window];
            break;
        }
        case UIGestureRecognizerStateEnded: {
            CGFloat velocity = [pan velocityInView:window].x * (pan.fromLeft ? 1.0 : -1.0);
            BOOL commit = inward >= commitDistance || (velocity >= NFBBackFling && inward >= MIN(NFBBackFlingMin, commitDistance));
            // drifted back toward the edge after arming: cancelled, like Android
            if (velocity < -300.0 && inward < commitDistance * 1.5) commit = NO;
            [self hideArrowCommitted:commit fromLeft:pan.fromLeft];
            if (commit) {
                // the screen may have changed since the finger went down
                id target = nil;
                BOOL screenLeft = pan.fromLeft && !pan.fromDivider;
                NFBBackAction action = [self actionForWindow:window
                                                    fromLeft:screenLeft
                                                 fromDivider:pan.fromDivider
                                                      target:&target];
                [self performAction:action target:target window:window];
            }
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            [self hideArrowCommitted:NO fromLeft:pan.fromLeft];
            break;
        default:
            break;
    }
}

- (void)hideArrowCommitted:(BOOL)committed fromLeft:(BOOL)left {
    NFBBackArrowView* arrow = self.arrow;
    if (arrow.superview == nil) return;
    [UIView animateWithDuration:committed ? 0.18 : 0.22
        delay:0.0
        options:UIViewAnimationOptionBeginFromCurrentState
        animations:^{
            CGPoint center = arrow.center;
            center.x += (left ? -1.0 : 1.0) * (committed ? 0.0 : 40.0);
            arrow.center = center;
            arrow.transform = committed ? CGAffineTransformMakeScale(1.15, 1.15) : CGAffineTransformMakeScale(0.6, 0.6);
            arrow.alpha = 0.0;
        }
        completion:^(__unused BOOL finished) {
            if (arrow.alpha < 0.01) [arrow removeFromSuperview];
        }];
}

#pragma mark Windows and keyboard

- (void)attachToWindow:(UIWindow*)window {
    if (![window isKindOfClass:UIWindow.class]) return;
    if (objc_getAssociatedObject(window, NFBBackAttachedKey) != nil) return;
    // only app windows: not the keyboard, FLEX, toasts or other overlays
    if (window.windowLevel != UIWindowLevelNormal) return;
    NSString* name = NSStringFromClass(window.class);
    if ([name containsString:@"Keyboard"] || [name containsString:@"TextEffects"] ||
        [name containsString:@"Toast"] || [name containsString:@"FLEX"]) {
        return;
    }
    NFBBackPanGestureRecognizer* pan = [[NFBBackPanGestureRecognizer alloc] initWithTarget:self
                                                                                    action:@selector(panned:)];
    pan.maximumNumberOfTouches = 1;
    pan.delegate = self;
    pan.cancelsTouchesInView = YES;
    pan.delaysTouchesBegan = NO;
    [window addGestureRecognizer:pan];
    objc_setAssociatedObject(window, NFBBackAttachedKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NFBSwipeTapGuard installOnWindow:window];
    [window addGestureRecognizer:[NFBTouchCounter new]];
}

- (void)windowChanged:(NSNotification*)notification {
    [self attachToWindow:notification.object];
}

- (void)keyboardShown:(__unused NSNotification*)notification {
    self.keyboardShown = YES;
}

- (void)keyboardHidden:(__unused NSNotification*)notification {
    self.keyboardShown = NO;
}

@end

__attribute__((constructor)) static void NFBInstallBackGesture(void) {
    NFBBackCoordinator* coordinator = NFBBackCoordinator.shared;
    NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIWindowDidBecomeKeyNotification, UIWindowDidBecomeVisibleNotification]) {
        [center addObserver:coordinator selector:@selector(windowChanged:) name:name object:nil];
    }
    [center addObserver:coordinator selector:@selector(keyboardShown:) name:UIKeyboardDidShowNotification object:nil];
    [center addObserver:coordinator selector:@selector(keyboardHidden:) name:UIKeyboardWillHideNotification object:nil];
}

// X's own swipes that open the side drawer: from the screen edge (two of them)
// and from the middle of the screen. Both edges mean back here, so they stay off
// while the back gesture is on and the drawer is closed (closing it by swiping
// still works). Called from BackGestureHooks.x.
BOOL NFBBackGestureBlocksDashGesture(id splitController, UIGestureRecognizer* gesture) {
    if (gesture == nil || !NFBBackEnabled()) return NO;
    SEL isOpen = NSSelectorFromString(@"isDashOpen");
    if ([splitController respondsToSelector:isOpen] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(splitController, isOpen)) {
        return NO;
    }
    for (NSString* name in @[@"_dashScreenEdgePanGestureRecognizer", @"_dashScreenSecondaryEdgePanGestureRecognizer",
                             @"_dashPanContentGestureRecognizer"]) {
        Ivar ivar = class_getInstanceVariable(object_getClass(splitController), name.UTF8String);
        if (ivar != NULL && object_getIvar(splitController, ivar) == gesture) return YES;
    }
    return NO;
}

// The split column's ✕: the back gesture closes the column instead.
BOOL NFBBackGestureReplacesSplitClose(void) {
    return NFBBackEnabled();
}
