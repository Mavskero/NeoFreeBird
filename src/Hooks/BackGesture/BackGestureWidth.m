//
//  BackGestureWidth.m
//  NeoFreeBird
//

#import "Hooks/BackGesture/BackGestureWidth.h"
#import "Core/BHTSettings.h"

NSString* const NFBBackGestureLegacyWidthKey = @"android_back_gesture_width";
const NSInteger NFBBackGestureWidthMinimum = 8;
const NSInteger NFBBackGestureWidthMaximum = 72;
static const NSInteger NFBBackGestureDefaultBase = 24;
static const double NFBBackGestureInnerLeftFactor = 1.4;

static NSInteger NFBClampWidth(NSInteger value) {
    if (value <= 0) return NFBBackGestureDefaultBase;
    return MIN(NFBBackGestureWidthMaximum, MAX(NFBBackGestureWidthMinimum, value));
}

NSString* NFBBackGestureWidthKey(BOOL inner, BOOL left) {
    return [NSString stringWithFormat:@"android_back_gesture_width_%@_%@", inner ? @"inner" : @"outer",
                                      left ? @"left" : @"right"];
}

NSInteger NFBBackGestureDefaultWidth(BOOL inner, BOOL left) {
    NSInteger base = NFBClampWidth([BHTSettings integerForKey:NFBBackGestureLegacyWidthKey]);
    if (inner && left) return NFBClampWidth((NSInteger)lround(base * NFBBackGestureInnerLeftFactor));
    return base;
}

NSInteger NFBBackGestureWidth(BOOL inner, BOOL left) {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:NFBBackGestureWidthKey(inner, left)];
    if ([stored respondsToSelector:@selector(integerValue)] && [stored integerValue] > 0) {
        return NFBClampWidth([stored integerValue]);
    }
    return NFBBackGestureDefaultWidth(inner, left);
}

void NFBBackGestureResetWidths(void) {
    for (int inner = 0; inner < 2; inner++) {
        for (int left = 0; left < 2; left++) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:NFBBackGestureWidthKey(inner, left)];
        }
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:NFBBackGestureTriggerKey];
}

NSString* const NFBBackGestureTriggerKey = @"android_back_gesture_trigger";
const NSInteger NFBBackGestureTriggerDefault = 48;
const NSInteger NFBBackGestureTriggerMinimum = 20;
const NSInteger NFBBackGestureTriggerMaximum = 160;

CGFloat NFBBackGestureTriggerDistance(void) {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:NFBBackGestureTriggerKey];
    if (![stored respondsToSelector:@selector(integerValue)] || [stored integerValue] <= 0) {
        return NFBBackGestureTriggerDefault;
    }
    return MIN(NFBBackGestureTriggerMaximum, MAX(NFBBackGestureTriggerMinimum, [stored integerValue]));
}

BOOL NFBWindowOnInnerScreen(UIWindow* window) {
    if (window == nil) return NO;
    CGSize size = window.windowScene != nil ? window.windowScene.screen.bounds.size : window.bounds.size;
    return MIN(size.width, size.height) >= 600.0;
}

#pragma mark - Live preview

@interface NFBEdgeWidthBand : UIView
@property (nonatomic) BOOL left;
@property (nonatomic) CGFloat stripWidth;
@property (nonatomic, strong) UIView* fill;
@property (nonatomic, strong) UIView* line;
@property (nonatomic, strong) UIView* pill;
@property (nonatomic, strong) UILabel* label;
@end

@implementation NFBEdgeWidthBand

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self == nil) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _fill = [UIView new];
    _line = [UIView new];
    _pill = [UIView new];
    _pill.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.72];
    _pill.layer.cornerRadius = 10.0;
    _label = [UILabel new];
    _label.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    _label.textColor = UIColor.whiteColor;
    [self addSubview:_fill];
    [self addSubview:_line];
    [self addSubview:_pill];
    [_pill addSubview:_label];
    [self tintColorDidChange];
    return self;
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    self.fill.backgroundColor = [self.tintColor colorWithAlphaComponent:0.3];
    self.line.backgroundColor = [self.tintColor colorWithAlphaComponent:0.95];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    const CGFloat width = CGRectGetWidth(self.bounds);
    const CGFloat height = CGRectGetHeight(self.bounds);
    const CGFloat strip = MIN(MAX(0.0, self.stripWidth), width);
    self.fill.frame = CGRectMake(self.left ? 0.0 : width - strip, 0.0, strip, height);
    self.line.frame = CGRectMake(self.left ? strip - 1.0 : width - strip - 1.0, 0.0, 2.0, height);
    CGSize text = [self.label sizeThatFits:CGSizeMake(width, 40.0)];
    CGSize pill = CGSizeMake(text.width + 20.0, text.height + 10.0);
    CGFloat x = self.left ? strip + 10.0 : width - strip - 10.0 - pill.width;
    self.pill.frame = CGRectMake(x, (height - pill.height) / 2.0, pill.width, pill.height);
    self.label.frame = CGRectInset(self.pill.bounds, 10.0, 5.0);
}

@end

static __weak NFBEdgeWidthBand* NFBEdgeWidthCurrentBand;
static NSUInteger NFBEdgeWidthHideToken;

static UIWindow* NFBEdgeWidthKeyWindow(void) {
    UIWindow* fallback = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow* window in ((UIWindowScene*)scene).windows) {
            if (window.isKeyWindow) return window;
            if (fallback == nil && !window.hidden) fallback = window;
        }
    }
    return fallback;
}

BOOL NFBOnInnerScreenNow(void) {
    return NFBWindowOnInnerScreen(NFBEdgeWidthKeyWindow());
}

void NFBEdgeWidthPreviewShow(BOOL left, CGFloat width, NSString* text) {
    NFBEdgeWidthHideToken++;
    UIWindow* window = NFBEdgeWidthKeyWindow();
    if (window == nil) return;
    NFBEdgeWidthBand* band = NFBEdgeWidthCurrentBand;
    if (band == nil || band.superview != window) {
        [band removeFromSuperview];
        band = [[NFBEdgeWidthBand alloc] initWithFrame:window.bounds];
        band.alpha = 0.0;
        [window addSubview:band];
        NFBEdgeWidthCurrentBand = band;
        [UIView animateWithDuration:0.15 animations:^{ band.alpha = 1.0; }];
    }
    [window bringSubviewToFront:band];
    band.left = left;
    band.stripWidth = width;
    band.label.text = text;
    [band setNeedsLayout];
    [band layoutIfNeeded];
}

void NFBEdgeWidthPreviewHide(NSTimeInterval delay) {
    const NSUInteger token = ++NFBEdgeWidthHideToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.0, delay) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       if (token != NFBEdgeWidthHideToken) return;
                       NFBEdgeWidthBand* band = NFBEdgeWidthCurrentBand;
                       if (band == nil) return;
                       NFBEdgeWidthCurrentBand = nil;
                       [UIView animateWithDuration:0.25
                           animations:^{ band.alpha = 0.0; }
                           completion:^(__unused BOOL finished) { [band removeFromSuperview]; }];
                   });
}
