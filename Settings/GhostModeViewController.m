#import "GhostModeViewController.h"
#import "BHIManager.h"
#import "Localization.h"

@implementation GhostModeViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = IKLocalize(@"extra.ghost_mode.title");
    self.navigationItem.rightBarButtonItem = self.editButtonItem;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? InfinitokGhostFeatureCount : [BHIManager ghostExcludedUserIDs].count + 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 1 ? IKLocalize(@"ghost.excluded_users") : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 1 ? IKLocalize(@"ghost.exclusions.detail") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (path.section == 0) {
        static NSString * const titles[InfinitokGhostFeatureCount] = {
            [InfinitokGhostStoryViews] = @"extra.watch_stories_anonymously.title",
            [InfinitokGhostProfileViews] = @"extra.visit_profiles_privately.title",
            [InfinitokGhostReadReceipts] = @"extra.read_chats_anonymously.title",
            [InfinitokGhostTyping] = @"extra.hide_typing_indicator.title",
            [InfinitokGhostOnlineStatus] = @"ghost.hide_online_status",
            [InfinitokGhostFriendsFeed] = @"ghost.hide_friends_feed_views",
            [InfinitokGhostRepostViews] = @"ghost.hide_repost_views"
        };
        NSString *title = IKLocalize(titles[path.row]);
        UISwitch *toggle = [UISwitch new];
        toggle.tag = path.row;
        toggle.on = [BHIManager ghostFeatureEnabled:(InfinitokGhostFeature)path.row];
        toggle.accessibilityLabel = title;
        [toggle addTarget:self action:@selector(changeFeature:) forControlEvents:UIControlEventValueChanged];
        cell.textLabel.text = title;
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryView = toggle;
    } else if (path.row == 0) {
        cell.textLabel.text = IKLocalize(@"ghost.add_user");
        cell.textLabel.textColor = self.view.tintColor;
        cell.imageView.image = [UIImage systemImageNamed:@"person.badge.plus"];
    } else {
        cell.textLabel.text = [BHIManager ghostExcludedUserIDs][path.row - 1];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    return cell;
}

- (void)changeFeature:(UISwitch *)toggle {
    [BHIManager setGhostFeature:(InfinitokGhostFeature)toggle.tag enabled:toggle.isOn];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (path.section != 1 || path.row != 0) return;

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:IKLocalize(@"ghost.add_user")
                                                                   message:IKLocalize(@"ghost.add_user.detail")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = IKLocalize(@"ghost.user_id");
        field.keyboardType = UIKeyboardTypeNumberPad;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:IKLocalize(@"common.cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:IKLocalize(@"ghost.add") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        if ([BHIManager addGhostExcludedUserID:weakAlert.textFields.firstObject.text]) {
            [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationAutomatic];
        } else {
            UIAlertController *error = [UIAlertController alertControllerWithTitle:IKLocalize(@"ghost.invalid_user_id")
                                                                           message:IKLocalize(@"ghost.add_user.detail")
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [error addAction:[UIAlertAction actionWithTitle:IKLocalize(@"common.ok") style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:error animated:YES completion:nil];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)path {
    return path.section == 1 && path.row > 0;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)path {
    if (style == UITableViewCellEditingStyleDelete) {
        [BHIManager removeGhostExcludedUserID:[BHIManager ghostExcludedUserIDs][path.row - 1]];
        [tableView deleteRowsAtIndexPaths:@[path] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

@end
