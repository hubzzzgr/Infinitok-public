#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, InfinitokGhostFeature) {
    InfinitokGhostStoryViews,
    InfinitokGhostProfileViews,
    InfinitokGhostReadReceipts,
    InfinitokGhostTyping,
    InfinitokGhostOnlineStatus,
    InfinitokGhostFriendsFeed,
    InfinitokGhostRepostViews,
    InfinitokGhostFeatureCount
};

@interface BHIManager: NSObject
+ (BOOL)hideAds;
+ (BOOL)downloadButton;
+ (BOOL)shareSheet;
+ (BOOL)removeWatermark;
+ (BOOL)hideElementButton;
+ (BOOL)autoPlay;
+ (BOOL)stopPlay;
+ (BOOL)progressBar;
+ (BOOL)showUsername;
+ (BOOL)disablePullToRefresh;
+ (BOOL)disableUnsensitive;
+ (BOOL)disableWarnings;
+ (BOOL)disableLive;
+ (BOOL)skipRecommendations;
+ (BOOL)likeConfirmation;
+ (BOOL)likeCommentConfirmation;
+ (BOOL)dislikeCommentConfirmation;
+ (BOOL)followConfirmation;
+ (BOOL)profileSave;
+ (BOOL)profileCopy;
+ (BOOL)profileVideoCount;
+ (BOOL)videoLikeCount;
+ (BOOL)videoUploadDate;
+ (BOOL)alwaysOpenSafari;
+ (BOOL)regionChangingEnabled;
+ (NSDictionary *)selectedRegion;
+ (NSNumber *)selectedLiveAction;
+ (BOOL)liveActionEnabled;
+ (BOOL)speedEnabled;
+ (NSDictionary *)selectedSpeed;
+ (BOOL)fakeChangesEnabled;
+ (BOOL)fakeVerified;
+ (BOOL)uploadHD;
+ (BOOL)extendedBio;
+ (BOOL)extendedComment;
+ (BOOL)appLock;
+ (BOOL)hideTakoButton;
+ (BOOL)saveCommentMedia;
+ (BOOL)exactFollowerCount;
+ (BOOL)copyCommentWithoutUsername;
+ (BOOL)postStats;
+ (BOOL)translateComments;
+ (BOOL)hideAIVideos;
+ (BOOL)storyDownload;
+ (BOOL)storyViewCount;
+ (BOOL)antiDeleteMessages;
+ (BOOL)dmDeleteConfirmation;
+ (BOOL)disablePhoneBindingPopup;
+ (BOOL)saveToVault;
+ (BOOL)saveDMMedia;
+ (BOOL)lockChats;
+ (BOOL)lockFavorites;
+ (BOOL)disableFeedRefresh;
+ (BOOL)exactViewCount;
+ (BOOL)confirmRepost;
+ (BOOL)confirmFavorite;
+ (BOOL)confirmSendComment;
+ (BOOL)hideCaption;
+ (BOOL)hideCommentsButton;
+ (BOOL)hideLikesButton;
+ (BOOL)hideMusic;
+ (BOOL)hideShareButton;
+ (BOOL)hideSearchButton;
+ (BOOL)fastLogout;
+ (BOOL)autoClearHistory;
+ (BOOL)hideAccountSuggestions;
+ (BOOL)persistentProgressSlider;
+ (BOOL)exactTimestamp;
+ (BOOL)oledMode;
+ (BOOL)fasterFeedScrolling;
+ (BOOL)showOnlyFavorites;
+ (BOOL)forceNewProfileUI;
+ (BOOL)enableVoiceMessages;
+ (BOOL)removeAccountLimit;
+ (BOOL)profileBackgroundEnabled;
+ (BOOL)ghostFeatureEnabled:(InfinitokGhostFeature)feature;
+ (void)setGhostFeature:(InfinitokGhostFeature)feature enabled:(BOOL)enabled;
+ (NSArray<NSString *> *)ghostExcludedUserIDs;
+ (BOOL)isGhostUserExcluded:(NSString *)userID;
+ (BOOL)addGhostExcludedUserID:(NSString *)userID;
+ (void)removeGhostExcludedUserID:(NSString *)userID;
+ (BOOL)enableLiquidGlassTabBar;
+ (NSNumber *)liquidGlassTabBarLaunchOption;
+ (void)setLiquidGlassTabBarLaunchOption:(NSNumber *)option;
+ (NSNumber *)offlineVideoDownloadTarget;
+ (void)setOfflineVideoDownloadTarget:(NSNumber *)target;
+ (BOOL)hideFeedTabs;
+ (BOOL)hideTabSlotSecond;
+ (BOOL)hideTabSlotLast;
+ (BOOL)fullLengthComments;
+ (BOOL)customFontEnabled;
+ (NSString *)customFontName;
+ (BOOL)showRegionBadge;
+ (BOOL)hideLiveButton;
+ (BOOL)hideDownloadButtonNative;
+ (BOOL)hideVideoButton;
+ (BOOL)hideFindSimilar;
+ (BOOL)enableCommentRepost;
+ (BOOL)customAccentColor;
+ (BOOL)buttonsOnRight;
+ (BOOL)hideElementsGlobally;
+ (void)showSaveVC:(id)item;
+ (void)cleanCache;
+ (BOOL)isEmpty:(NSURL *)url;
+ (NSString *)getDownloadingPersent:(float)per;
+ (void)saveMedia:(id)item fileExtension:(id)fileExtension;
@end