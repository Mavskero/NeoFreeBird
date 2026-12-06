#import <UIKit/UIKit.h>

void BHTPerformWithoutAnimation(void (^actions)(void));
void BHTFlushSplitColumnView(UIView* rootView);

@interface BHTTweetScrollAnchor : NSObject
@property (nonatomic, weak, readonly) UIScrollView* scrollView;
@property (nonatomic, readonly) CFTimeInterval capturedAt;
+ (instancetype)anchorForTouchedView:(UIView*)view;
+ (instancetype)anchorInView:(UIView*)view;
- (instancetype)refreshedAnchor;
- (void)restore;
@end

// Match visible rows across the two layouts and animate them with the divider.
@interface BHTTweetColumnCover : UIView
+ (instancetype)captureContent:(UIView*)content inContainer:(UIView*)container anchor:(BHTTweetScrollAnchor*)anchor;
+ (void)dismissInContainer:(UIView*)container;
- (void)revealWhenSettled:(BHTTweetScrollAnchor*)anchor;
- (void)prepareDestination:(UIView*)content anchor:(BHTTweetScrollAnchor*)anchor;
- (void)animateToDestinationOverDuration:(NSTimeInterval)duration;
@end

@interface BHTTweetOpenTrace : NSObject
- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime;
- (void)observeFirstFrameOfView:(UIView*)view;
- (void)cancel;
@end
