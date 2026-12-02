//
//  GeneralSettingsViewController.m
//  NeoFreeBird
//

#import "Settings/Pages/GeneralSettingsViewController.h"
#import "Core/BHTBundle.h"
#import "Core/BHTSettings.h"
#import "Settings/ModernSettingsCells.h"

static NSString* const kBackGestureSidesKey = @"android_back_gesture_sides";
static NSString* const kBackGestureWidthKey = @"android_back_gesture_width";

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

- (NSString*)labelForWidth:(NSInteger)width {
    return [NSString stringWithFormat:[self localized:@"ANDROID_BACK_GESTURE_WIDTH_FORMAT"], (long)width];
}

- (UITableViewCell*)tableView:(UITableView*)tableView cellForRowAtIndexPath:(NSIndexPath*)indexPath {
    NSDictionary* entry = self.visibleToggles[indexPath.row];
    NSString* key = entry[@"key"];
    NSString* subtitle = nil;
    if ([key isEqualToString:kBackGestureSidesKey]) {
        subtitle = [self labelForSides:[BHTSettings integerForKey:kBackGestureSidesKey]];
    } else if ([key isEqualToString:kBackGestureWidthKey]) {
        subtitle = [self labelForWidth:[BHTSettings integerForKey:kBackGestureWidthKey]];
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

- (void)showBackGestureWidthPicker:(NSDictionary*)sender {
    [self showChoicesWithTitleKey:@"ANDROID_BACK_GESTURE_WIDTH_TITLE"
                           values:@[@16, @24, @32, @48]
                            label:^NSString*(NSInteger value) { return [self labelForWidth:value]; }
                           forKey:kBackGestureWidthKey
                           sender:sender];
}

@end
