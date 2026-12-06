#import <UIKit/UIKit.h>

@interface BHTTweetScrollAnchor : NSObject
@property (nonatomic, weak, readonly) UIScrollView* scrollView;
@property (nonatomic, readonly) CFTimeInterval capturedAt;
+ (instancetype)anchorForTouchedView:(UIView*)view;
+ (instancetype)anchorInView:(UIView*)view;
- (void)restore;
@end

@interface BHTTweetOpenTrace : NSObject
- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime;
- (void)observeFirstFrameOfView:(UIView*)view;
- (void)cancel;
@end
