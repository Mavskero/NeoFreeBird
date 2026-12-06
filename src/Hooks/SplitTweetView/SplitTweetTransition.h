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

// An opaque copy of the last displayed wide column. Keep text and avatars
// at their original scale while the viewport narrows around them.
@interface BHTTweetColumnCover : UIView
+ (instancetype)captureContent:(UIView*)content inContainer:(UIView*)container anchor:(BHTTweetScrollAnchor*)anchor;
+ (void)dismissInContainer:(UIView*)container;
- (void)revealWhenSettled:(BHTTweetScrollAnchor*)anchor;
- (void)moveToContent:(UIView*)content anchor:(BHTTweetScrollAnchor*)anchor;
@end

@interface BHTTweetOpenTrace : NSObject
- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime;
- (void)observeFirstFrameOfView:(UIView*)view;
- (void)cancel;
@end
