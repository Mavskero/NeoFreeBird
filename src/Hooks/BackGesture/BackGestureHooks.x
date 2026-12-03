#import <UIKit/UIKit.h>

BOOL NFBBackGestureBlocksDashGesture(id splitController, UIGestureRecognizer* gesture);

// See BackGesture.m: with the back gesture on, the edges mean back, so X's own
// swipes that open the side drawer stay off (the profile picture still opens it).
%hook T1AppSplitViewController

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)gesture {
    if (NFBBackGestureBlocksDashGesture(self, gesture)) return NO;
    return %orig;
}

%end
