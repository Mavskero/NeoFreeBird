#import "SplitTweetTransition.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <os/log.h>
#import <os/signpost.h>

void BHTPerformWithoutAnimation(void (^actions)(void)) {
    if (!actions) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:actions];
    [CATransaction commit];
}

// X's timeline hierarchy defers two steps after its container width changes:
// 1. LegacyPagingViewController invalidates its horizontal UICollectionViewLayout
//    in viewDidLayoutSubviews without calling layoutIfNeeded, leaving the active
//    page cell at the previous width until a later layout pass.
// 2. TFNDataViewController responds to layoutMetricsDidChange:to: with an async
//    0s timer (setNeedsReloadData:YES), while inner T1StandardStatusView instances
//    immediately re-wrap to the new width inside stale row heights.
// Walking the visible subtree top-down flushes both synchronously before the
// frame commits, so the left column never paints stale heights or reloads mid-slide.
static void BHTFlushSplitSubtree(UIView* view, NSMutableSet<UIViewController*>* flushed, NSUInteger depth) {
    if (!view || depth > 48 || view.hidden || view.alpha < 0.01) return;
    [view layoutIfNeeded];
    id responder = view.nextResponder;
    if ([responder isKindOfClass:UIViewController.class]) {
        UIViewController* controller = (UIViewController*)responder;
        if (controller.viewIfLoaded == view && ![flushed containsObject:controller]) {
            [flushed addObject:controller];
            SEL reload = NSSelectorFromString(@"reloadDataIfNeeded");
            Class dataViewControllerClass = NSClassFromString(@"TFNDataViewController");
            if ((!dataViewControllerClass || [controller isKindOfClass:dataViewControllerClass]) &&
                [controller respondsToSelector:reload]) {
                ((void (*)(id, SEL))objc_msgSend)(controller, reload);
                [view layoutIfNeeded];
            }
        }
    }
    BOOL clipScroll = [view isKindOfClass:UIScrollView.class] && view.clipsToBounds;
    CGRect visibleBounds = view.bounds;
    NSArray<UIView*>* subviews = [view.subviews copy];
    for (UIView* child in subviews) {
        if (clipScroll && !CGRectIsEmpty(child.frame) && !CGRectIntersectsRect(child.frame, visibleBounds)) {
            continue;
        }
        BHTFlushSplitSubtree(child, flushed, depth + 1);
    }
}

void BHTFlushSplitColumnView(UIView* rootView) {
    if (!rootView) return;
    NSMutableSet<UIViewController*>* flushed = [NSMutableSet set];
    BHTPerformWithoutAnimation(^{
        BHTFlushSplitSubtree(rootView, flushed, 0);
    });
}

@interface BHTTweetScrollAnchor ()
@property (nonatomic, weak, readwrite) UIScrollView* scrollView;
@property (nonatomic, weak) UIWindow* window;
@property (nonatomic, copy) NSIndexPath* indexPath;
@property (nonatomic) CGFloat screenY;
@property (nonatomic) CGFloat listWidth;
@property (nonatomic, readwrite) CFTimeInterval capturedAt;
@property (nonatomic) NSInteger sectionCount;
@property (nonatomic) NSInteger itemCount;
@property (nonatomic) BOOL restoring;
@end

@implementation BHTTweetScrollAnchor

+ (BOOL)isVerticalList:(UIScrollView*)scrollView {
    if ([scrollView isKindOfClass:UITableView.class]) return YES;
    if (![scrollView isKindOfClass:UICollectionView.class]) return NO;
    UICollectionView* collection = (UICollectionView*)scrollView;
    if (collection.pagingEnabled) return NO;
    if ([collection.collectionViewLayout isKindOfClass:UICollectionViewFlowLayout.class]) {
        UICollectionViewFlowLayout* flow = (UICollectionViewFlowLayout*)collection.collectionViewLayout;
        if (flow.scrollDirection == UICollectionViewScrollDirectionHorizontal) return NO;
    }
    CGSize bounds = collection.bounds.size;
    CGSize content = collection.contentSize;
    if (content.width > bounds.width + 1.0 && content.height <= bounds.height + 1.0) return NO;
    return YES;
}

+ (instancetype)anchorForCell:(UIView*)cell inList:(UIScrollView*)list {
    NSIndexPath* indexPath = nil;
    NSInteger sections = 0, items = 0;
    if ([list isKindOfClass:UITableView.class] && [cell isKindOfClass:UITableViewCell.class]) {
        UITableView* table = (UITableView*)list;
        indexPath = [table indexPathForCell:(UITableViewCell*)cell];
        sections = table.numberOfSections;
        if (indexPath) items = [table numberOfRowsInSection:indexPath.section];
    } else if ([list isKindOfClass:UICollectionView.class] && [cell isKindOfClass:UICollectionViewCell.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        indexPath = [collection indexPathForCell:(UICollectionViewCell*)cell];
        sections = collection.numberOfSections;
        if (indexPath) items = [collection numberOfItemsInSection:indexPath.section];
    }
    if (!indexPath || !list.window || list.dragging || list.decelerating) return nil;
    BHTTweetScrollAnchor* anchor = [self new];
    anchor.scrollView = list;
    anchor.window = list.window;
    anchor.indexPath = indexPath;
    anchor.listWidth = CGRectGetWidth(list.bounds);
    anchor.screenY = CGRectGetMinY([cell convertRect:cell.bounds toView:list.window]);
    anchor.capturedAt = CACurrentMediaTime();
    anchor.sectionCount = sections;
    anchor.itemCount = items;
    return anchor;
}

+ (instancetype)anchorForTouchedView:(UIView*)view {
    UIView* cell = nil;
    BHTTweetScrollAnchor* anchor = nil;
    for (UIView* current = view; current; current = current.superview) {
        if ([current isKindOfClass:UITableViewCell.class] || [current isKindOfClass:UICollectionViewCell.class]) {
            cell = current;
        } else if ([current isKindOfClass:UITableView.class] || [current isKindOfClass:UICollectionView.class]) {
            UIScrollView* list = (UIScrollView*)current;
            if ([self isVerticalList:list]) {
                BHTTweetScrollAnchor* candidate = [self anchorForCell:cell inList:list];
                if (candidate) anchor = candidate;
            }
            cell = nil;
        }
    }
    return anchor;
}

+ (instancetype)anchorInView:(UIView*)view {
    if (!view.window || view.hidden || view.alpha < 0.01) return nil;
    if ([view isKindOfClass:UIScrollView.class] && [self isVerticalList:(UIScrollView*)view]) {
        NSArray<UIView*>* cells = nil;
        UIView* selected = nil;
        if ([view isKindOfClass:UITableView.class]) {
            UITableView* table = (UITableView*)view;
            cells = table.visibleCells;
            NSIndexPath* selection = table.indexPathForSelectedRow;
            if (selection) selected = [table cellForRowAtIndexPath:selection];
        } else if ([view isKindOfClass:UICollectionView.class]) {
            UICollectionView* collection = (UICollectionView*)view;
            cells = collection.visibleCells;
            NSIndexPath* selection = collection.indexPathsForSelectedItems.firstObject;
            if (selection) selected = [collection cellForItemAtIndexPath:selection];
        }
        if (cells.count) {
            UIView* first = selected;
            for (UIView* cell in cells) {
                if (!first || CGRectGetMinY(cell.frame) < CGRectGetMinY(first.frame)) first = cell;
            }
            return [self anchorForCell:selected ?: first inList:(UIScrollView*)view];
        }
    }
    BOOL clipScroll = [view isKindOfClass:UIScrollView.class] && view.clipsToBounds;
    CGRect visibleBounds = view.bounds;
    BHTTweetScrollAnchor* best = nil;
    CGFloat bestArea = 0;
    for (UIView* child in view.subviews) {
        if (clipScroll && !CGRectIsEmpty(child.frame) && !CGRectIntersectsRect(child.frame, visibleBounds)) {
            continue;
        }
        BHTTweetScrollAnchor* candidate = [self anchorInView:child];
        if (!candidate) continue;
        CGRect visible = [candidate.scrollView convertRect:candidate.scrollView.bounds toView:view.window];
        visible = CGRectIntersection(visible, view.window.bounds);
        CGFloat area = CGRectIsNull(visible) ? 0 : CGRectGetWidth(visible) * CGRectGetHeight(visible);
        if (area > bestArea) {
            best = candidate;
            bestArea = area;
        }
    }
    return best;
}

- (UIView*)currentCell {
    UIScrollView* list = self.scrollView;
    NSIndexPath* index = self.indexPath;
    if (!list || !index || !list.window) return nil;
    UIView* cell = nil;
    if ([list isKindOfClass:UITableView.class]) {
        UITableView* table = (UITableView*)list;
        if (table.numberOfSections != self.sectionCount || index.section >= table.numberOfSections ||
            [table numberOfRowsInSection:index.section] != self.itemCount) return nil;
        cell = [table cellForRowAtIndexPath:index];
    } else if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        if (collection.numberOfSections != self.sectionCount || index.section >= collection.numberOfSections ||
            [collection numberOfItemsInSection:index.section] != self.itemCount) return nil;
        cell = [collection cellForItemAtIndexPath:index];
    }
    return cell;
}

- (instancetype)refreshedAnchor {
    UIScrollView* list = self.scrollView;
    UIView* cell = [self currentCell];
    if (!cell) return nil;
    CGRect visible = CGRectIntersection([cell convertRect:cell.bounds toView:list.window], list.window.bounds);
    if (CGRectIsNull(visible) || CGRectGetHeight(visible) < 1.0) return nil;
    return [BHTTweetScrollAnchor anchorForCell:cell inList:list];
}

- (CGRect)itemRect {
    UIScrollView* list = self.scrollView;
    UIView* cell = [self currentCell];
    if (cell) return [cell convertRect:cell.bounds toView:list];
    NSIndexPath* index = self.indexPath;
    if ([list isKindOfClass:UITableView.class]) {
        UITableView* table = (UITableView*)list;
        if (table.numberOfSections != self.sectionCount || index.section >= table.numberOfSections ||
            [table numberOfRowsInSection:index.section] != self.itemCount) return CGRectNull;
        return [table rectForRowAtIndexPath:index];
    }
    if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        if (collection.numberOfSections != self.sectionCount || index.section >= collection.numberOfSections ||
            [collection numberOfItemsInSection:index.section] != self.itemCount) return CGRectNull;
        UICollectionViewLayoutAttributes* attributes = [collection layoutAttributesForItemAtIndexPath:index];
        return attributes ? attributes.frame : CGRectNull;
    }
    return CGRectNull;
}

// Width invalidation can update the cell body before UIKit discards its
// cached row height. Ask for current metrics before capturing either the
// following row or the footer, then restore the tap against the new geometry.
- (void)resolveResizedRows {
    UIScrollView* list = self.scrollView;
    if (!list.window || fabs(list.bounds.size.width - self.listWidth) < 0.5) return;
    BHTPerformWithoutAnimation(^{
        if ([list isKindOfClass:UITableView.class]) {
            UITableView* table = (UITableView*)list;
            if (table.hasUncommittedUpdates) return;
            [table beginUpdates];
            [table endUpdates];
        } else if ([list isKindOfClass:UICollectionView.class]) {
            UICollectionView* collection = (UICollectionView*)list;
            if (collection.hasUncommittedUpdates) return;
            [collection.collectionViewLayout invalidateLayout];
        }
        [list layoutIfNeeded];
        [self restore];
    });
}

- (void)restore {
    UIScrollView* list = self.scrollView;
    if (self.restoring || !self.window || list.window != self.window || list.tracking || list.dragging || list.decelerating) return;
    self.restoring = YES;
    BHTPerformWithoutAnimation(^{
        // Self-sizing lists can resolve another height estimate when the offset changes.
        for (NSUInteger pass = 0; pass < 4; pass++) {
            [list layoutIfNeeded];
            CGRect rect = [self itemRect];
            if (CGRectIsNull(rect)) break;
            CGFloat delta = CGRectGetMinY([list convertRect:rect toView:self.window]) - self.screenY;
            if (!isfinite(delta) || fabs(delta) < 0.5) break;
            CGPoint offset = list.contentOffset;
            CGFloat minimum = -list.adjustedContentInset.top;
            CGFloat maximum = MAX(minimum, list.contentSize.height - CGRectGetHeight(list.bounds) + list.adjustedContentInset.bottom);
            CGFloat target = MIN(maximum, MAX(minimum, offset.y + delta));
            if (fabs(target - offset.y) < 0.5) break;
            offset.y = target;
            [list setContentOffset:offset animated:NO];
        }
        [list layoutIfNeeded];
    });
    self.restoring = NO;
}

@end

// Some feeds center the entire cell, others center only the status view inside it.
static UIView* BHTFirstVisibleLandmark(UIView* view, Class kind) {
    if (!kind || view.hidden || view.alpha < 0.01) return nil;
    if ([view isKindOfClass:kind] && !CGRectIsEmpty(view.bounds)) return view;
    for (UIView* child in view.subviews) {
        UIView* landmark = BHTFirstVisibleLandmark(child, kind);
        if (landmark) return landmark;
    }
    return nil;
}

// Only wait for short-lived changes that can move or duplicate a visible row.
// A looping video or loading indicator must not hold the handoff open.
static BOOL BHTMovesRowContent(CAAnimation* animation) {
    if (animation.repeatCount > 1 || animation.repeatDuration > 1) return NO;
    if ([animation isKindOfClass:CAAnimationGroup.class]) {
        for (CAAnimation* child in ((CAAnimationGroup*)animation).animations) {
            if (BHTMovesRowContent(child)) return YES;
        }
    }
    if ([animation isKindOfClass:CATransition.class]) return YES;
    if (![animation isKindOfClass:CAPropertyAnimation.class]) return NO;
    NSString* path = ((CAPropertyAnimation*)animation).keyPath;
    return [path hasPrefix:@"position"] || [path hasPrefix:@"bounds"] ||
           [path hasPrefix:@"transform"] || [path isEqualToString:@"opacity"];
}

// A table can still host the outgoing cell (or a UIKit snapshot of it) after
// it has installed the current cell for that index path. Neither belongs in
// the narrow endpoint. Stay inside the timeline, leaving nested lists alone.
static BOOL BHTOutgoingRow(UIView* view, UIScrollView* list) {
    if ([list isKindOfClass:UITableView.class] && [view isKindOfClass:UITableViewCell.class]) {
        UITableView* table = (UITableView*)list;
        NSIndexPath* path = [table indexPathForCell:(UITableViewCell*)view];
        return !path || [table cellForRowAtIndexPath:path] != view;
    }
    if ([list isKindOfClass:UICollectionView.class] && [view isKindOfClass:UICollectionViewCell.class]) {
        UICollectionView* collection = (UICollectionView*)list;
        NSIndexPath* path = [collection indexPathForCell:(UICollectionViewCell*)view];
        return !path || [collection cellForItemAtIndexPath:path] != view;
    }
    return NO;
}

static void BHTFindOutgoingLayers(UIView* view, UIScrollView* list, NSMutableArray<CALayer*>* outgoing) {
    if (!view || view.hidden || view.alpha < 0.01) return;
    if (view != list && [view isKindOfClass:UIScrollView.class]) return;
    static Class replicant, snapshot;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        replicant = NSClassFromString(@"_UIReplicantView");
        snapshot = NSClassFromString(@"_UISnapshotView");
    });
    BOOL obsolete = BHTOutgoingRow(view, list) || [view isKindOfClass:replicant] || [view isKindOfClass:snapshot];
    if (obsolete || view.clipsToBounds) {
        if (!CGRectIntersectsRect([view convertRect:view.bounds toView:list], list.bounds)) return;
        if (obsolete) {
            if (!view.layer.hidden) [outgoing addObject:view.layer];
            return;
        }
    }
    for (UIView* child in view.subviews) BHTFindOutgoingLayers(child, list, outgoing);
}

static BOOL BHTFeedIsAnimating(CALayer* layer) {
    if (layer.hidden) return NO;
    for (NSString* key in layer.animationKeys) {
        if (BHTMovesRowContent([layer animationForKey:key])) return YES;
    }
    if (layer.opacity < 0.01) return NO;
    // Text and action bars can move on standalone layers without animating
    // their owning views.
    for (CALayer* child in layer.sublayers) {
        if (layer.masksToBounds && !CGRectIntersectsRect(child.frame, layer.bounds)) continue;
        if (BHTFeedIsAnimating(child)) return YES;
    }
    return NO;
}

// When row layers are still moving, rasterize their shared viewport at its
// model positions. Snapshot the surrounding UIKit chrome normally so glass
// bars keep their blur. The surface exists only for the synchronous readback.
static CALayer* BHTModelViewport(UIScrollView* list, UIColor* background, UIGraphicsImageRendererFormat* format) {
    if (!list || CGRectIsEmpty(list.bounds) || !BHTFeedIsAnimating(list.layer)) return nil;
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:list.bounds.size format:format];
    UIImage* image = [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        [background setFill];
        UIRectFill((CGRect){CGPointZero, list.bounds.size});
        CGContextTranslateCTM(context.CGContext, -list.bounds.origin.x, -list.bounds.origin.y);
        [list.layer renderInContext:context.CGContext];
    }];
    CALayer* surface = [CALayer layer];
    surface.frame = list.bounds;
    surface.contentsScale = image.scale;
    surface.contents = (__bridge id)image.CGImage;
    return surface;
}

// Wide pixels come from the screen the user actually tapped. Narrow pixels
// come from the laid-out hierarchy with outgoing rows excluded. UIKit's
// compositor also preserves material-backed bars and media surfaces.
static UIImage* BHTColumnImage(UIView* content, UIColor* background, BOOL updated, UIScrollView* list) {
    UIGraphicsImageRendererFormat* format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = content.window.screen.scale;
    format.opaque = YES;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer* renderer = [[UIGraphicsImageRenderer alloc] initWithSize:content.bounds.size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext* context) {
        CGRect rect = (CGRect){CGPointZero, content.bounds.size};
        [background setFill];
        UIRectFill(rect);
        if (!updated) {
            if (![content drawViewHierarchyInRect:rect afterScreenUpdates:NO]) [content.layer renderInContext:context.CGContext];
            return;
        }
        NSMutableArray<CALayer*>* outgoing = [NSMutableArray array];
        BHTFindOutgoingLayers(list, list, outgoing);
        __block CALayer* modelViewport = nil;
        @try {
            BHTPerformWithoutAnimation(^{
                for (CALayer* layer in outgoing) layer.hidden = YES;
                modelViewport = BHTModelViewport(list, background, format);
                if (modelViewport) [list.layer addSublayer:modelViewport];
            });
            BOOL pendingLayout = !UIView.areAnimationsEnabled || CATransaction.disableActions;
            if (pendingLayout || ![content drawViewHierarchyInRect:rect afterScreenUpdates:YES]) {
                [background setFill];
                UIRectFill(rect);
                [content.layer renderInContext:context.CGContext];
            }
        } @finally {
            BHTPerformWithoutAnimation(^{
                [modelViewport removeFromSuperlayer];
                for (CALayer* layer in outgoing) layer.hidden = NO;
            });
        }
    }];
}

// X and UIKit expose the attributed content through different accessors.
@protocol BHTColumnText <NSObject>
- (id<BHTColumnText>)textModel;
- (NSAttributedString*)attributedString;
@end

// X uses raw CTParagraphStyle objects under the same key as NSParagraphStyle.
// Only pass known font and paragraph attributes into the Core Text measurement.
static NSAttributedString* BHTTextLayoutMetrics(NSAttributedString* text, UIFont* fallbackFont) {
    NSMutableAttributedString* metrics = [[NSMutableAttributedString alloc] initWithString:text.string];
    [text enumerateAttributesInRange:NSMakeRange(0, text.length) options:0 usingBlock:^(NSDictionary* attrs, NSRange range, BOOL* stop) {
        UIFont* font = attrs[NSFontAttributeName];
        if (![font isKindOfClass:UIFont.class]) font = fallbackFont;
        if (font) [metrics addAttribute:NSFontAttributeName value:font range:range];
        id style = attrs[NSParagraphStyleAttributeName];
        if ([style isKindOfClass:NSParagraphStyle.class] ||
            (style && CFGetTypeID((__bridge CFTypeRef)style) == CTParagraphStyleGetTypeID())) {
            [metrics addAttribute:NSParagraphStyleAttributeName value:style range:range];
        }
    }];
    return metrics;
}

// Match the trailing line by its text end. A word moving to a new line can
// have a very different horizontal displacement from the avatar in the same row.
static CGPoint BHTTrailingLine(UIView* body, UIView* content) {
    UILabel* label = [body isKindOfClass:UILabel.class] ? (UILabel*)body : nil;
    NSAttributedString* text = label.attributedText;
    UIView* textView = label;
    if (!label) {
        textView = BHTFirstVisibleLandmark(body, NSClassFromString(@"TFNAttributedTextView"));
        id<BHTColumnText> source = (id)textView;
        id<BHTColumnText> model = [source respondsToSelector:@selector(textModel)] ? source.textModel : nil;
        if ([model respondsToSelector:@selector(attributedString)]) text = model.attributedString;
    }
    if (!text && label.text) text = [[NSAttributedString alloc] initWithString:label.text];
    if (![text isKindOfClass:NSAttributedString.class] || !text.length) return CGPointMake(NAN, NAN);
    CGRect bounds = label ? [label textRectForBounds:label.bounds limitedToNumberOfLines:label.numberOfLines] : textView.bounds;
    if (CGRectIsEmpty(bounds) || !isfinite(bounds.size.width) || !isfinite(bounds.size.height)) return CGPointMake(NAN, NAN);

    // Inline attachments need the app's renderer. The row and body edges
    // still animate when there is no reliable last-line landmark.
    if ([text.string rangeOfString:@"\uFFFC"].location != NSNotFound) return CGPointMake(NAN, NAN);
    NSAttributedString* metrics = BHTTextLayoutMetrics(text, label.font);
    CGFloat height = CGRectGetHeight(bounds) + 1;
    CGPathRef box = CGPathCreateWithRect(CGRectMake(0, 0, bounds.size.width, height), NULL);
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)metrics);
    CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), box, NULL);
    CGPathRelease(box);
    CFRelease(setter);
    if (!frame) return CGPointMake(NAN, NAN);
    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex count = CFArrayGetCount(lines);
    CGPoint end = CGPointMake(NAN, NAN);
    if (count > 1 && (!label.numberOfLines || count <= label.numberOfLines) &&
        CTFrameGetVisibleStringRange(frame).length == (CFIndex)text.length) {
        CGPoint origin;
        CTFrameGetLineOrigins(frame, CFRangeMake(count - 1, 1), &origin);
        CTLineRef last = CFArrayGetValueAtIndex(lines, count - 1);
        CGFloat ascent, descent;
        CGFloat width = CTLineGetTypographicBounds(last, &ascent, &descent, NULL);
        CGFloat baseline = height - origin.y;
        if (width > 0 && fabs(baseline + descent - bounds.size.height) <= (ascent + descent) / 2) {
            end = CGPointMake(CGRectGetMinX(bounds) + origin.x + width, CGRectGetMinY(bounds) + baseline - ascent);
        }
    }
    CFRelease(frame);
    if (!isfinite(end.y)) return end;
    return [textView convertPoint:end toView:content];
}

static NSDictionary<NSIndexPath*, NSValue*>* BHTReflowStops(UIScrollView* list, UIView* content) {
    NSMutableDictionary* tops = [NSMutableDictionary dictionary];
    NSArray* cells = nil;
    if ([list isKindOfClass:UITableView.class]) cells = ((UITableView*)list).visibleCells;
    if ([list isKindOfClass:UICollectionView.class]) cells = ((UICollectionView*)list).visibleCells;
    for (UIView* cell in cells) {
        NSIndexPath* path = [list isKindOfClass:UITableView.class]
            ? [(UITableView*)list indexPathForCell:(UITableViewCell*)cell]
            : [(UICollectionView*)list indexPathForCell:(UICollectionViewCell*)cell];
        if (!path || BHTOutgoingRow(cell, list)) continue;
        CGRect row = [cell convertRect:cell.bounds toView:content];
        CGFloat origin = CGRectGetMinY(content.bounds);
        tops[[path indexPathByAddingIndex:0]] = [NSValue valueWithCGPoint:CGPointMake(NAN, CGRectGetMinY(row) - origin)];
        // The text block may grow even when the tapped row's top stays fixed.
        // Its trailing lines, media and footer should travel to the new baseline.
        UIView* body = BHTFirstVisibleLandmark(cell, NSClassFromString(@"T1StatusBodyTextView"));
        body = body ?: BHTFirstVisibleLandmark(cell, NSClassFromString(@"TFNAttributedTextView"));
        body = body ?: BHTFirstVisibleLandmark(cell, UILabel.class);
        if (body) {
            CGRect textRect = [body convertRect:body.bounds toView:content];
            CGFloat bottom = CGRectGetMaxY(textRect);
            CGPoint tail = (bottom <= CGRectGetMaxY(content.bounds)) ? BHTTrailingLine(body, content) : CGPointMake(NAN, NAN);
            UIView* avatar = BHTFirstVisibleLandmark(cell, NSClassFromString(@"TFNAvatarImageView"));
            CGFloat headerBottom = avatar ? CGRectGetMaxY([avatar convertRect:avatar.bounds toView:content]) : CGRectGetMinY(row);
            if (tail.y >= headerBottom && tail.y > CGRectGetMinY(textRect) && tail.y < bottom) {
                CGFloat lineHeight = bottom - tail.y;
                CGFloat textTop = CGRectGetMinY(textRect);
                CGFloat firstFreeLine = textTop + MAX(0, ceil((headerBottom - textTop) / lineHeight)) * lineHeight;
                if (firstFreeLine > CGRectGetMinY(row) && firstFreeLine < tail.y) {
                    tops[[path indexPathByAddingIndex:1]] = [NSValue valueWithCGPoint:CGPointMake(NAN, firstFreeLine - origin)];
                }
                tail.y -= origin;
                tops[[path indexPathByAddingIndex:2]] = [NSValue valueWithCGPoint:tail];
            }
            if (bottom > CGRectGetMinY(row) && bottom < CGRectGetMaxY(row)) {
                tops[[path indexPathByAddingIndex:3]] = [NSValue valueWithCGPoint:CGPointMake(NAN, bottom - origin)];
            }
        }
    }
    return tops;
}

static UIView* BHTImageBand(UIImage* image, CGRect frame) {
    UIView* pixels = [[UIView alloc] initWithFrame:(CGRect){CGPointZero, frame.size}];
    pixels.layer.contents = (__bridge id)image.CGImage;
    pixels.layer.contentsScale = image.scale;
    pixels.layer.contentsRect = CGRectMake(0, frame.origin.y / image.size.height, 1, frame.size.height / image.size.height);
    return pixels;
}

static void BHTExtendBandMargin(UIView* view, UIImage* image, CGRect rect) {
    view.layer.contents = (__bridge id)image.CGImage;
    view.layer.contentsRect = CGRectMake(0, rect.origin.y / image.size.height,
                                         1.0 / CGImageGetWidth(image.CGImage), rect.size.height / image.size.height);
}

@interface BHTTweetReflowBand : UIView
- (instancetype)initWithWide:(UIImage*)wide rect:(CGRect)start narrow:(UIImage*)narrow rect:(CGRect)end shift:(CGFloat)shift fitText:(BOOL)fitText;
- (void)moveToDestinationOverDuration:(NSTimeInterval)duration;
@end

@implementation BHTTweetReflowBand {
    CGRect _destination;
    CGFloat _shift;
    BOOL _fitText;
    UIView* _wideSurface;
    UIView* _widePixels;
    UIView* _narrowPixels;
}

- (instancetype)initWithWide:(UIImage*)wide rect:(CGRect)start narrow:(UIImage*)narrow rect:(CGRect)end shift:(CGFloat)shift fitText:(BOOL)fitText {
    self = [super initWithFrame:start];
    if (self) {
        _destination = end;
        _shift = shift;
        _fitText = fitText;
        self.clipsToBounds = YES;
        BHTExtendBandMargin(self, narrow, end);
        _narrowPixels = BHTImageBand(narrow, end);
        if (fitText) _narrowPixels.frame = CGRectMake(0, 0, end.size.width, start.size.height);
        _narrowPixels.transform = CGAffineTransformMakeTranslation(-shift, 0);
        [self addSubview:_narrowPixels];

        _wideSurface = [[UIView alloc] initWithFrame:self.bounds];
        _wideSurface.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        BHTExtendBandMargin(_wideSurface, wide, start);
        _widePixels = BHTImageBand(wide, start);
        [_wideSurface addSubview:_widePixels];
        [self addSubview:_wideSurface];
    }
    return self;
}

- (void)moveToDestinationOverDuration:(NSTimeInterval)duration {
    self.frame = _destination;
    _widePixels.transform = CGAffineTransformMakeTranslation(_shift, 0);
    _narrowPixels.transform = CGAffineTransformIdentity;
    if (_fitText) {
        // Keep the complete interior paragraph between the header and the
        // moving last line; cropping at its animated bottom would bisect glyphs.
        _widePixels.bounds = CGRectMake(0, 0, _widePixels.bounds.size.width, _destination.size.height);
        _widePixels.center = CGPointMake(_widePixels.bounds.size.width / 2, _destination.size.height / 2);
        _narrowPixels.frame = (CGRect){CGPointZero, _destination.size};
    }
    BHTPerformWithoutAnimation(^{ self->_wideSurface.alpha = 0; });
    if (duration > 0) {
        // Change line breaks once, early in the same render-server animation.
        // Both layouts keep moving through the switch. Only one can be visible.
        CAKeyframeAnimation* wrap = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        wrap.calculationMode = kCAAnimationDiscrete;
        wrap.values = @[@1, @0, @0];
        wrap.keyTimes = @[@0, @0.14, @1];
        wrap.duration = duration;
        [_wideSurface.layer addAnimation:wrap forKey:@"BHTWrap"];
    }
}
@end

@implementation BHTTweetColumnCover {
    UIImage* _wide;
    NSDictionary<NSIndexPath*, NSValue*>* _wideStops;
    CGRect _destination;
    Class _landmarkClass;
    CGFloat _initialX;
    BHTTweetScrollAnchor* _revealAnchor;
    CADisplayLink* _settleLink;
    CFTimeInterval _deadline;
    NSUInteger _stableFrames;
}

+ (instancetype)captureContent:(UIView*)content inContainer:(UIView*)container anchor:(BHTTweetScrollAnchor*)anchor {
    if (!content.window || content.window != container.window || CGRectIsEmpty(content.bounds)) return nil;
    BHTTweetColumnCover* cover = [[self alloc] initWithFrame:[content convertRect:content.bounds toView:container]];
    cover.clipsToBounds = YES;
    cover.userInteractionEnabled = NO;
    cover.accessibilityElementsHidden = YES;
    UIColor* background = anchor.scrollView.backgroundColor ?: content.backgroundColor;
    cover.backgroundColor = background && CGColorGetAlpha(background.CGColor) == 1 ? background : UIColor.systemBackgroundColor;
    cover->_wide = BHTColumnImage(content, cover.backgroundColor, NO, anchor.scrollView);
    UIImageView* initial = [[UIImageView alloc] initWithImage:cover->_wide];
    [cover addSubview:initial];
    cover->_wideStops = BHTReflowStops(anchor.scrollView, content);
    UIView* cell = [anchor currentCell];
    UIView* landmark = nil;
    for (NSString* name in @[@"TFNAvatarImageView", @"T1StandardStatusView", @"UILabel"]) {
        Class kind = NSClassFromString(name);
        if (kind && (landmark = BHTFirstVisibleLandmark(cell, kind))) {
            cover->_landmarkClass = kind;
            break;
        }
    }
    landmark = landmark ?: cell;
    cover->_initialX = landmark ? CGRectGetMinX([landmark convertRect:landmark.bounds toView:content]) : NAN;
    return cover;
}

- (void)prepareDestination:(UIView*)content anchor:(BHTTweetScrollAnchor*)anchor {
    _destination = [content convertRect:content.bounds toView:self.superview];
    if (CGRectIsEmpty(_destination)) {
        [self removeFromSuperview];
        return;
    }
    [anchor resolveResizedRows];
    UIImage* narrow = BHTColumnImage(content, self.backgroundColor, YES, anchor.scrollView);
    NSDictionary* narrowStops = BHTReflowStops(anchor.scrollView, content);
    UIView* cell = [anchor currentCell];
    UIView* landmark = _landmarkClass ? BHTFirstVisibleLandmark(cell, _landmarkClass) : cell;
    CGFloat shift = landmark && isfinite(_initialX)
        ? CGRectGetMinX([landmark convertRect:landmark.bounds toView:content]) - _initialX : 0;
    [self.subviews.firstObject removeFromSuperview];
    CGFloat wideTop = 0, narrowTop = 0, bandShift = shift;
    NSArray* paths = [_wideStops.allKeys sortedArrayUsingSelector:@selector(compare:)];
    // Joining only boundaries visible in both layouts also covers partial rows,
    // entering/leaving rows and non-list chrome without leaving holes.
    NSIndexPath* textEnd = nil;
    for (NSUInteger i = 0; i <= paths.count; ++i) {
        CGFloat wideEnd = _wide.size.height, narrowEnd = narrow.size.height;
        CGFloat nextShift = shift;
        NSIndexPath* path = i < paths.count ? paths[i] : nil;
        if (path) {
            if (!narrowStops[path]) continue;
            CGPoint from = _wideStops[path].CGPointValue;
            CGPoint to = [narrowStops[path] CGPointValue];
            if (isfinite(from.x) && isfinite(to.x)) nextShift = to.x - from.x;
            wideEnd = round(from.y * _wide.scale) / _wide.scale;
            narrowEnd = round(to.y * narrow.scale) / narrow.scale;
            if (wideEnd <= wideTop || narrowEnd <= narrowTop ||
                wideEnd >= _wide.size.height || narrowEnd >= narrow.size.height) continue;
        }
        CGRect start = CGRectMake(0, wideTop, _wide.size.width, wideEnd - wideTop);
        CGRect end = CGRectMake(0, narrowTop, narrow.size.width, narrowEnd - narrowTop);
        BHTTweetReflowBand* band = [[BHTTweetReflowBand alloc] initWithWide:_wide rect:start narrow:narrow rect:end shift:bandShift fitText:[textEnd isEqual:path]];
        [self addSubview:band];
        textEnd = nil;
        if (path && [path indexAtPosition:path.length - 1] == 1) {
            textEnd = [[path indexPathByRemovingLastIndex] indexPathByAddingIndex:2];
        }
        bandShift = nextShift;
        wideTop = wideEnd;
        narrowTop = narrowEnd;
    }
    _wide = nil;
    _wideStops = nil;
    _revealAnchor = anchor;
    _settleLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(checkLayout:)];
    [_settleLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)animateToDestinationOverDuration:(NSTimeInterval)duration {
    if (!self.superview) return;
    self.frame = _destination;
    for (BHTTweetReflowBand* band in self.subviews) [band moveToDestinationOverDuration:duration];
}

+ (void)dismissInContainer:(UIView*)container {
    for (UIView* view in container.subviews) {
        if ([view isKindOfClass:self]) [view removeFromSuperview];
    }
}

- (void)revealWhenSettled:(BHTTweetScrollAnchor*)anchor {
    if (!anchor.scrollView.window || !self.window) {
        [self removeFromSuperview];
        return;
    }
    // Bound the wait for a continuously changing feed. A normal layout
    // hands off immediately after two clean display frames.
    _deadline = CACurrentMediaTime() + 1.0;
    if (!_settleLink) [self removeFromSuperview];
}

- (void)checkLayout:(CADisplayLink*)link {
    UIScrollView* list = _revealAnchor.scrollView;
    if (!list && !_deadline) return;
    if (!list || list.window != self.window || list.tracking || list.dragging || list.decelerating) {
        [self removeFromSuperview];
        return;
    }
    CGFloat oldOffset = list.contentOffset.y;
    [_revealAnchor restore];
    if (!_deadline) return; // Keep the live feed anchored during the slide as well.
    NSMutableArray<CALayer*>* outgoing = [NSMutableArray array];
    BHTFindOutgoingLayers(list, list, outgoing);
    BOOL moving = outgoing.count || fabs(list.contentOffset.y - oldOffset) >= 0.5 || BHTFeedIsAnimating(list.layer);
    _stableFrames = moving ? 0 : _stableFrames + 1;
    if (_stableFrames >= 2 || CACurrentMediaTime() >= _deadline) [self removeFromSuperview];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [_settleLink invalidate];
        _settleLink = nil;
        _revealAnchor = nil;
    }
}
@end

static os_log_t BHTTweetTimingLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("com.neofreebird.split", "timing"); });
    return log;
}

@interface BHTTweetOpenTrace ()
@property (nonatomic) CFTimeInterval tapTime;
@property (nonatomic) CFTimeInterval routeTime;
@property (nonatomic) CFTimeInterval layoutTime;
@property (nonatomic, weak) UIView* detailView;
@property (nonatomic, strong) CADisplayLink* displayLink;
@property (nonatomic) os_signpost_id_t signpost;
@end

@implementation BHTTweetOpenTrace

- (instancetype)initWithTapTime:(CFTimeInterval)tapTime routeTime:(CFTimeInterval)routeTime {
    self = [super init];
    if (self) {
        _tapTime = tapTime;
        _routeTime = routeTime;
        _signpost = os_signpost_id_generate(BHTTweetTimingLog());
        os_signpost_interval_begin(BHTTweetTimingLog(), _signpost, "OpenTweetColumn");
    }
    return self;
}

- (void)observeFirstFrameOfView:(UIView*)view {
    self.layoutTime = CACurrentMediaTime();
    self.detailView = view;
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayFrame:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)displayFrame:(CADisplayLink*)link {
    UIView* view = self.detailView;
    if (!view.window || CACurrentMediaTime() - self.routeTime > 2.0) {
        [self cancel];
        return;
    }
    CALayer* presentation = view.layer.presentationLayer;
    CGRect frame = presentation ? presentation.frame : view.frame;
    if (view.hidden || view.alpha < 0.01 || !CGRectIntersectsRect(frame, view.superview.bounds)) return;
    // The next display deadline estimates presentation; it is not a GPU fence.
    CFTimeInterval firstFrame = MAX(link.targetTimestamp, self.layoutTime);
    double beforeRoute = self.tapTime > 0 ? (self.routeTime - self.tapTime) * 1000.0 : -1.0;
    double total = self.tapTime > 0 ? (firstFrame - self.tapTime) * 1000.0 : -1.0;
    os_log_info(BHTTweetTimingLog(), "tap_to_route_ms=%{public}.2f route_to_layout_ms=%{public}.2f layout_to_frame_estimate_ms=%{public}.2f tap_to_frame_estimate_ms=%{public}.2f", beforeRoute, (self.layoutTime - self.routeTime) * 1000.0, (firstFrame - self.layoutTime) * 1000.0, total);
    os_signpost_interval_end(BHTTweetTimingLog(), self.signpost, "OpenTweetColumn", "frame_estimate_ms=%{public}.2f", (firstFrame - self.routeTime) * 1000.0);
    self.signpost = OS_SIGNPOST_ID_INVALID;
    [self.displayLink invalidate];
    self.displayLink = nil;
}

- (void)cancel {
    [self.displayLink invalidate];
    self.displayLink = nil;
    if (self.signpost != OS_SIGNPOST_ID_INVALID) {
        os_signpost_interval_end(BHTTweetTimingLog(), self.signpost, "OpenTweetColumn", "cancelled");
        self.signpost = OS_SIGNPOST_ID_INVALID;
    }
}

- (void)dealloc {
    [self cancel];
}

@end
