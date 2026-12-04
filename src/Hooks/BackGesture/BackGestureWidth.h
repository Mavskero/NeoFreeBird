//
//  BackGestureWidth.h
//  NeoFreeBird
//
//  The back gesture's strip width, per edge (left, right) and per screen: the
//  iPhone Duo's outer screen (any iPhone) and its inner screen (an iPad too).
//

#import <UIKit/UIKit.h>

extern NSString* const NFBBackGestureLegacyWidthKey;
extern const NSInteger NFBBackGestureWidthMinimum;
extern const NSInteger NFBBackGestureWidthMaximum;

NSString* NFBBackGestureWidthKey(BOOL inner, BOOL left);
// Three edges start at the width the single "edge width" setting had (24 pt
// unless it was changed); the inner screen's left edge starts 40% wider to
// clear a case's rim.
NSInteger NFBBackGestureDefaultWidth(BOOL inner, BOOL left);
NSInteger NFBBackGestureWidth(BOOL inner, BOOL left);
// Resets the widths and the trigger distance.
void NFBBackGestureResetWidths(void);

// How far the finger travels inward before letting go goes back: 48 pt by
// default, 0.75 of the old fixed 64 pt.
extern NSString* const NFBBackGestureTriggerKey;
extern const NSInteger NFBBackGestureTriggerDefault;
extern const NSInteger NFBBackGestureTriggerMinimum;
extern const NSInteger NFBBackGestureTriggerMaximum;
CGFloat NFBBackGestureTriggerDistance(void);
// The inner screen (and an iPad) is at least 600 pt on its short side.
BOOL NFBWindowOnInnerScreen(UIWindow* window);
BOOL NFBOnInnerScreenNow(void);

// While a width slider moves: a see-through band as wide as the strip along
// that edge of the window.
void NFBEdgeWidthPreviewShow(BOOL left, CGFloat width, NSString* text);
void NFBEdgeWidthPreviewHide(NSTimeInterval delay);
