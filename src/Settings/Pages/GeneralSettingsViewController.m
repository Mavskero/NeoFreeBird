//
//  GeneralSettingsViewController.m
//  NeoFreeBird
//

#import "Settings/Pages/GeneralSettingsViewController.h"
#import "Core/BHTBundle.h"
#import "Core/BHTSettings.h"
#import "Settings/ModernSettingsCells.h"
#import "Hooks/BackGesture/BackGestureWidth.h"
#import <objc/runtime.h>

static NSString* const kBackGestureSidesKey = @"android_back_gesture_sides";
static NSString* const kInnerRotationKey = @"inner_screen_rotation";
static const void* kSliderEntryKey = &kSliderEntryKey;

@implementation GeneralSettingsViewController

- (NSString*)pageKey {
    return @"general";
}

- (NSString*)localized:(NSString*)key {
    return [[BHTBundle sharedBundle] localizedStringForKey:key];
}

// 0 both edges, 1 left only, 2 right only
- (NSString*)labelForSides:(NSInteger)sides {
    switch (sides) {
        case 1:
            return [self localized:@"ANDROID_BACK_GESTURE_SIDES_LEFT"];
        case 2:
            return [self localized:@"ANDROID_BACK_GESTURE_SIDES_RIGHT"];
        default:
            return [self localized:@"ANDROID_BACK_GESTURE_SIDES_BOTH"];
    }
}

// 0 any direction, 1 portrait only, 2 landscape only
- (NSString*)labelForInnerRotation:(NSInteger)choice {
    switch (choice) {
        case 0:
            return [self localized:@"INNER_SCREEN_ROTATION_FREE"];
        case 1:
            return [self localized:@"INNER_SCREEN_ROTATION_PORTRAIT"];
        default:
            return [self localized:@"INNER_SCREEN_ROTATION_LANDSCAPE"];
    }
}

- (NSString*)labelForWidth:(NSInteger)width {
    return [NSString stringWithFormat:[self localized:@"ANDROID_BACK_GESTURE_WIDTH_FORMAT"], (long)width];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self.tableView registerClass:[ModernSettingsSliderCell class] forCellReuseIdentifier:@"SliderCell"];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    NFBEdgeWidthPreviewHide(0);
}

#pragma mark - Back gesture widths

- (UITableViewCell*)sliderCellForEntry:(NSDictionary*)entry atIndexPath:(NSIndexPath*)indexPath {
    ModernSettingsSliderCell* cell = [self.tableView dequeueReusableCellWithIdentifier:@"SliderCell"
                                                                          forIndexPath:indexPath];
    if ([entry[@"trigger"] boolValue]) {
        NSInteger distance = lround(NFBBackGestureTriggerDistance());
        cell.slider.minimumValue = NFBBackGestureTriggerMinimum;
        cell.slider.maximumValue = NFBBackGestureTriggerMaximum;
        cell.slider.value = distance;
        [cell configureWithTitle:[self localized:entry[@"titleKey"]] value:[self labelForWidth:distance]];
        [cell.slider addTarget:self action:@selector(triggerSliderChanged:) forControlEvents:UIControlEventValueChanged];
        return cell;
    }
    BOOL inner = [entry[@"edgeInner"] boolValue];
    BOOL left = [entry[@"edgeLeft"] boolValue];
    NSInteger width = NFBBackGestureWidth(inner, left);
    cell.slider.minimumValue = NFBBackGestureWidthMinimum;
    cell.slider.maximumValue = NFBBackGestureWidthMaximum;
    cell.slider.value = width;
    [cell configureWithTitle:[self localized:entry[@"titleKey"]] value:[self labelForWidth:width]];
    objc_setAssociatedObject(cell.slider, kSliderEntryKey, entry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [cell.slider addTarget:self action:@selector(widthSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [cell.slider addTarget:self action:@selector(widthSliderChanged:) forControlEvents:UIControlEventTouchDown];
    [cell.slider addTarget:self
                    action:@selector(widthSliderEnded:)
          forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return cell;
}

- (NSString*)previewTextForEntry:(NSDictionary*)entry width:(NSInteger)width {
    NSString* text = [NSString stringWithFormat:@"%@ %@", [self localized:entry[@"titleKey"]], [self labelForWidth:width]];
    BOOL now = NFBOnInnerScreenNow();
    if (now != [entry[@"edgeInner"] boolValue]) {
        NSString* note = [self localized:now ? @"ANDROID_BACK_GESTURE_WIDTH_NOW_INNER" : @"ANDROID_BACK_GESTURE_WIDTH_NOW_OUTER"];
        text = [text stringByAppendingFormat:@" · %@", note];
    }
    return text;
}

- (void)widthSliderChanged:(UISlider*)slider {
    NSDictionary* entry = objc_getAssociatedObject(slider, kSliderEntryKey);
    if (entry == nil) return;
    NSInteger width = lroundf(slider.value);
    BOOL inner = [entry[@"edgeInner"] boolValue];
    BOOL left = [entry[@"edgeLeft"] boolValue];
    [[NSUserDefaults standardUserDefaults] setInteger:width forKey:NFBBackGestureWidthKey(inner, left)];
    ModernSettingsSliderCell* cell = (ModernSettingsSliderCell*)slider.superview.superview;
    if ([cell isKindOfClass:ModernSettingsSliderCell.class]) {
        [cell configureWithTitle:[self localized:entry[@"titleKey"]] value:[self labelForWidth:width]];
    }
    NFBEdgeWidthPreviewShow(left, width, [self previewTextForEntry:entry width:width]);
    // VoiceOver steps: show the band for a moment.
    if (!slider.isTracking) NFBEdgeWidthPreviewHide(1.0);
}

- (void)triggerSliderChanged:(UISlider*)slider {
    NSInteger distance = lroundf(slider.value);
    [[NSUserDefaults standardUserDefaults] setInteger:distance forKey:NFBBackGestureTriggerKey];
    ModernSettingsSliderCell* cell = (ModernSettingsSliderCell*)slider.superview.superview;
    if ([cell isKindOfClass:ModernSettingsSliderCell.class]) {
        [cell configureWithTitle:[self localized:@"ANDROID_BACK_GESTURE_TRIGGER_TITLE"]
                           value:[self labelForWidth:distance]];
    }
}

- (void)widthSliderEnded:(__unused UISlider*)slider {
    NFBEdgeWidthPreviewHide(0.6);
}

- (void)resetBackGestureWidths:(__unused NSDictionary*)sender {
    NFBBackGestureResetWidths();
    [self.tableView reloadData];
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    NSDictionary* entry = self.visibleToggles[indexPath.row];
    if ([entry[@"type"] isEqualToString:@"slider"]) {
        return [self sliderCellForEntry:entry atIndexPath:indexPath];
    }
    NSString* key = entry[@"key"];
    NSString* subtitle = nil;
    if ([key isEqualToString:kBackGestureSidesKey]) {
        subtitle = [self labelForSides:[BHTSettings integerForKey:kBackGestureSidesKey]];
    } else if ([key isEqualToString:kInnerRotationKey]) {
        subtitle = [self labelForInnerRotation:[BHTSettings integerForKey:kInnerRotationKey]];
    }
    if (subtitle == nil) {
        return [super tableView:tableView cellForRowAtIndexPath:indexPath];
    }
    ModernSettingsCompactButtonCell* cell = [tableView dequeueReusableCellWithIdentifier:@"CompactButtonCell"
                                                                            forIndexPath:indexPath];
    [cell configureWithTitle:[self localized:entry[@"titleKey"]] subtitle:subtitle];
    return cell;
}

- (void)showChoicesWithTitleKey:(NSString*)titleKey
                         values:(NSArray<NSNumber*>*)values
                          label:(NSString* (^)(NSInteger value))label
                         forKey:(NSString*)key
                         sender:(NSDictionary*)sender {
    UIAlertController* sheet = [UIAlertController alertControllerWithTitle:[self localized:titleKey]
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    NSInteger current = [BHTSettings integerForKey:key];
    for (NSNumber* value in values) {
        NSString* title = label(value.integerValue);
        if (value.integerValue == current) {
            title = [title stringByAppendingString:@"  ✓"];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction* action) {
                                                    [[NSUserDefaults standardUserDefaults] setInteger:value.integerValue
                                                                                               forKey:key];
                                                    [self.tableView reloadData];
                                                }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:[self localized:@"CANCEL_ACTION_LABEL"]
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    // iPad shows the sheet as a popover from the row that was tapped.
    NSUInteger row = [self.visibleToggles indexOfObject:sender];
    if (row != NSNotFound) {
        UITableViewCell* cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
        sheet.popoverPresentationController.sourceView = cell ?: self.view;
        sheet.popoverPresentationController.sourceRect = cell ? cell.bounds : self.view.bounds;
    } else {
        sheet.popoverPresentationController.sourceView = self.view;
        sheet.popoverPresentationController.sourceRect = self.view.bounds;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showBackGestureSidesPicker:(NSDictionary*)sender {
    [self showChoicesWithTitleKey:@"ANDROID_BACK_GESTURE_SIDES_TITLE"
                           values:@[@0, @1, @2]
                            label:^NSString*(NSInteger value) { return [self labelForSides:value]; }
                           forKey:kBackGestureSidesKey
                           sender:sender];
}

// The lock picks the new choice up from NSUserDefaultsDidChangeNotification.
- (void)showInnerRotationPicker:(NSDictionary*)sender {
    [self showChoicesWithTitleKey:@"INNER_SCREEN_ROTATION_TITLE"
                           values:@[@2, @0, @1]
                            label:^NSString*(NSInteger value) { return [self labelForInnerRotation:value]; }
                           forKey:kInnerRotationKey
                           sender:sender];
}

@end
