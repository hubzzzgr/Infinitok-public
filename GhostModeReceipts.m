#import "GhostModeReceipts.h"
#import "Localization.h"
#import <objc/runtime.h>

@interface InfinitokPendingReceipt : NSObject
@property(nonatomic) InfinitokGhostFeature feature;
@property(nonatomic, copy) NSString *account;
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *peer;
@property(nonatomic, copy) NSString *messageID;
@property(nonatomic, copy) NSString *pullIndex;
@property(nonatomic) NSUInteger priority;
@property(nonatomic) NSTimeInterval expires;
@property(nonatomic, copy) InfinitokReceiptAction send;
@end

@implementation InfinitokPendingReceipt
@end

static NSString * const ActiveReceiptKey = @"Infinitok.activeManualReceipt";
static char ReceiptButtonKey;

@protocol InfinitokReceiptAccountProvider <NSObject>
+ (id)currentUser;
@end

@protocol InfinitokReceiptAccount <NSObject>
- (NSString *)userID;
@end

static NSString *ReceiptAccount(void) {
    Class<InfinitokReceiptAccountProvider> service = NSClassFromString(@"AWEUser");
    if (![service respondsToSelector:@selector(currentUser)]) return nil;
    id<InfinitokReceiptAccount> user = [service currentUser];
    if (![user respondsToSelector:@selector(userID)]) return nil;
    id identifier = [user userID];
    if ([identifier isKindOfClass:[NSString class]]) return identifier;
    if ([identifier isKindOfClass:[NSNumber class]]) return [identifier stringValue];
    return nil;
}

static NSString *ReceiptKey(InfinitokGhostFeature feature, NSString *account, NSString *identifier) {
    if (!account.length || !identifier.length) return nil;
    return [NSString stringWithFormat:@"%ld|%@|%@", (long)feature, account, identifier];
}

static NSCache<NSString *, InfinitokPendingReceipt *> *ReceiptCache(BOOL inFlight) {
    static NSCache *pending, *authorized;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pending = [NSCache new];
        pending.countLimit = 48;
        authorized = [NSCache new];
        authorized.countLimit = 16;
    });
    return inFlight ? authorized : pending;
}

void InfinitokRememberReceipt(InfinitokGhostFeature feature, NSString *identifier, NSString *peer,
                             NSString *messageID, NSString *pullIndex, NSUInteger priority, InfinitokReceiptAction action) {
    NSString *account = ReceiptAccount();
    NSString *key = ReceiptKey(feature, account, identifier);
    if (!key) return;

    NSCache *pending = ReceiptCache(NO);
    @synchronized (pending) {
        InfinitokPendingReceipt *previous = [pending objectForKey:key];
        if (previous.priority > priority) return;
        InfinitokPendingReceipt *receipt = [InfinitokPendingReceipt new];
        receipt.feature = feature;
        receipt.account = account;
        receipt.identifier = identifier;
        receipt.peer = peer;
        receipt.messageID = messageID;
        receipt.pullIndex = pullIndex;
        receipt.priority = priority;
        receipt.send = action;
        [pending setObject:receipt forKey:key];
    }
}

BOOL InfinitokAllowsManualReceipt(InfinitokGhostFeature feature, NSString *identifier, NSString *peer,
                                 NSString *messageID, NSString *pullIndex) {
    InfinitokPendingReceipt *receipt = NSThread.currentThread.threadDictionary[ActiveReceiptKey];
    BOOL synchronous = receipt && receipt.feature == feature;
    if (!synchronous && !identifier.length) return NO;

    // A chat continuation on another queue must identify the specific read position.
    if (!synchronous && feature == InfinitokGhostReadReceipts && !messageID.length && !pullIndex.length) return NO;
    NSString *account = ReceiptAccount();
    if (!synchronous) {
        NSString *key = ReceiptKey(feature, account, identifier);
        receipt = key ? [ReceiptCache(YES) objectForKey:key] : nil;
        if (!receipt || receipt.expires < NSProcessInfo.processInfo.systemUptime) return NO;
    }

    if (![receipt.account isEqualToString:account]) return NO;
    if (identifier.length && ![receipt.identifier isEqualToString:identifier]) return NO;
    if (peer.length && receipt.peer.length && ![receipt.peer isEqualToString:peer]) return NO;
    if (messageID.length && receipt.messageID.length && ![receipt.messageID isEqualToString:messageID]) return NO;
    if (pullIndex.length && receipt.pullIndex.length && ![receipt.pullIndex isEqualToString:pullIndex]) return NO;
    return synchronous || feature == InfinitokGhostStoryViews ||
        (messageID.length && [receipt.messageID isEqualToString:messageID]) ||
        (pullIndex.length && [receipt.pullIndex isEqualToString:pullIndex]);
}

static NSString *ReceiptSendStatus(InfinitokGhostFeature feature, NSString *identifier) {
    NSString *key = ReceiptKey(feature, ReceiptAccount(), identifier);
    if (!key) return IKLocalize(@"ghost.receipt_unavailable");

    NSCache *pending = ReceiptCache(NO);
    InfinitokPendingReceipt *receipt;
    @synchronized (pending) {
        receipt = [pending objectForKey:key];
        [pending removeObjectForKey:key];
    }
    if (!receipt) return IKLocalize(@"ghost.receipt_unavailable");

    receipt.expires = NSProcessInfo.processInfo.systemUptime + 15;
    NSCache *authorized = ReceiptCache(YES);
    [authorized setObject:receipt forKey:key];

    NSMutableDictionary *scope = NSThread.currentThread.threadDictionary;
    id previous = scope[ActiveReceiptKey];
    scope[ActiveReceiptKey] = receipt;
    BOOL requested = NO;
    @try {
        requested = receipt.send();
    } @catch (__unused NSException *exception) {
        requested = NO;
    } @finally {
        scope[ActiveReceiptKey] = previous;
        receipt.send = nil;
        if (!requested) [authorized removeObjectForKey:key];
    }
    return IKLocalize(requested ? @"ghost.receipt_requested" : @"ghost.receipt_unavailable");
}

void InfinitokShowManualReceiptButton(UIViewController *controller, InfinitokGhostFeature feature,
                                     NSString * (^visibleIdentifier)(UIViewController *)) {
    UIView *host = controller.viewIfLoaded;
    if (!host) return;
    UIButton *button = objc_getAssociatedObject(controller, &ReceiptButtonKey);
    if (![BHIManager ghostFeatureEnabled:feature]) {
        [button removeFromSuperview];
        objc_setAssociatedObject(controller, &ReceiptButtonKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (button && button.superview == host) {
        if (host.subviews.lastObject != button) [host bringSubviewToFront:button];
        return;
    }

    BOOL story = feature == InfinitokGhostStoryViews;
    NSString *title = IKLocalize(story ? @"ghost.send_story_seen" : @"ghost.send_read_receipt");
    button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.backgroundColor = UIColor.secondarySystemBackgroundColor;
    button.layer.cornerRadius = 16;
    button.contentEdgeInsets = UIEdgeInsetsMake(4, 11, 4, 11);
    button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    [button setTitle:title forState:UIControlStateNormal];

    __weak UIViewController *weakController = controller;
    __weak UIButton *weakButton = button;
    [button addAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        UIViewController *visible = weakController;
        if (!visible.viewIfLoaded.window || ![BHIManager ghostFeatureEnabled:feature]) return;
        UIButton *activeButton = weakButton;
        NSString *result = ReceiptSendStatus(feature, visibleIdentifier(visible));
        [activeButton setTitle:result forState:UIControlStateNormal];
        activeButton.enabled = NO;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [activeButton setTitle:title forState:UIControlStateNormal];
            activeButton.enabled = YES;
        });
    }] forControlEvents:UIControlEventTouchUpInside];

    [host addSubview:button];
    UILayoutGuide *guide = host.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [button.topAnchor constraintEqualToAnchor:guide.topAnchor constant:story ? 100 : 54],
        [button.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-12],
        [button.leadingAnchor constraintGreaterThanOrEqualToAnchor:guide.leadingAnchor constant:12],
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];
    objc_setAssociatedObject(controller, &ReceiptButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
