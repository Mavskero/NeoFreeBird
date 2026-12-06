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

@interface BHTTweetOpenTrace : NSObject
- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime;
- (void)observeFirstFrameOfView:(UIView*)view;
- (void)cancel;
@end
