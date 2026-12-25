#import "BHIManager.h"

typedef BOOL (^InfinitokReceiptAction)(void);

// Prepare a native report for an explicit tap. Each identifier belongs to one chat or story.
void InfinitokRememberReceipt(InfinitokGhostFeature feature, NSString *identifier, NSString *peer,
                             NSString *messageID, NSString *pullIndex, NSUInteger priority, InfinitokReceiptAction action);
BOOL InfinitokAllowsManualReceipt(InfinitokGhostFeature feature, NSString *identifier, NSString *peer,
                                 NSString *messageID, NSString *pullIndex);
void InfinitokShowManualReceiptButton(UIViewController *controller, InfinitokGhostFeature feature,
                                     NSString * (^visibleIdentifier)(UIViewController *));
