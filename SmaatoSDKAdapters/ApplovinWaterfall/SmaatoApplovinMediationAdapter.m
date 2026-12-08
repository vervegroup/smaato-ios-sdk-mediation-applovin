//
//  SmaatoApplovinMediationAdapter.m
//  SmaatoSDKApplovinWaterfallAdapter
//
//  Created by Ashwinee on 28/03/25.
//

#import "SmaatoApplovinMediationAdapter.h"
#import <SmaatoSDKCore/SmaatoSDKCore.h>
#import <SmaatoSDKBanner/SmaatoSDKBanner.h>
#import <SmaatoSDKInterstitial/SmaatoSDKInterstitial.h>
#import <SmaatoSDKRewardedAds/SmaatoSDKRewardedAds.h>
#import <SmaatoSDKNative/SmaatoSDKNative.h>

// SMANativeAd only reports a load once both images are downloaded, and says nothing if one fails
#define DEFAULT_NATIVE_AD_LOAD_TIMEOUT_SECONDS 15.0

static NSString *const kSmaatoApplovinMediationAdapterVersion = @"23.3.0.0";
static MAAdapterInitializationStatus ALSmaatoInitializationStatus = NSIntegerMin;
/**
 * Router for interstitial/rewarded ad events.
 * Ads are removed on ad displayed/expired, as Smaato will allow a new ad load for the same adSpaceId.
 */

@interface SmaatoMediationAdapterRouter : ALMediationAdapterRouter <SMAInterstitialDelegate, SMARewardedInterstitialDelegate>
- (nullable SMAInterstitial *)interstitialAdForPlacementIdentifier:(NSString *)placementIdentifier;
- (nullable SMARewardedInterstitial *)rewardedAdForPlacementIdentifier:(NSString *)placementIdentifier;
@end

/**
 * Smaato banners are instance-based.
 */
@interface SmaatoApplovinMediationBannerAdDelegate : NSObject <SMABannerViewDelegate>
@property (nonatomic, weak) SmaatoApplovinMediationAdapter *smaatoWaterfallAdapter;
@property (nonatomic, strong) id<MAAdViewAdapterDelegate> delegate;
- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter andNotify:(id<MAAdViewAdapterDelegate>)delegate;
@end

/**
 * Smaato native ads are instance-based.
 */
@interface SmaatoApplovinMediationNativeAdDelegate : NSObject <SMANativeAdDelegate>
@property (nonatomic, weak) SmaatoApplovinMediationAdapter *smaatoWaterfallAdapter;
@property (nonatomic, strong) id<MANativeAdAdapterDelegate> delegate;
@property (nonatomic, copy) NSDictionary<NSString *, id> *serverParameters;
- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter
                                    parameters:(id<MAAdapterResponseParameters>)parameters
                                     andNotify:(id<MANativeAdAdapterDelegate>)delegate;
- (void)startLoadTimeout;
- (void)failLoadWithError:(MAAdapterError *)adapterError;
- (BOOL)isLoadFinished;
+ (MAAdapterError *)toMaxNativeError:(NSError *)error;
@end

@interface SmaatoApplovinMediationNativeAd : MANativeAd
@property (nonatomic, weak) SmaatoApplovinMediationAdapter *smaatoWaterfallAdapter;
- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter
                                  builderBlock:(NS_NOESCAPE MANativeAdBuilderBlock)builderBlock;
- (instancetype)initWithFormat:(MAAdFormat *)format builderBlock:(NS_NOESCAPE MANativeAdBuilderBlock)builderBlock NS_UNAVAILABLE;
@end

@interface SmaatoApplovinMediationAdapter()

// BannerAdView Properties
@property (nonatomic, strong) SMABannerView *bannerAdView;
@property (nonatomic, strong) SmaatoApplovinMediationBannerAdDelegate *bannerAdViewAdapterDelegate;
// Interstitial
@property (nonatomic, strong) SMAInterstitial *interstitialAd;
// Rewarded
@property (nonatomic, strong) SMARewardedInterstitial *rewardedAd;
// Native
@property (nonatomic, strong) SMANativeAd *nativeAd;
@property (nonatomic, strong) SMANativeAdRenderer *nativeAdRenderer;
@property (nonatomic, strong) SmaatoApplovinMediationNativeAdDelegate *nativeAdapterDelegate;
// Used by the mediation adapter router
@property (nonatomic, copy, nullable) NSString *placementIdentifier;
// Set in destroy, so a pending SDK setup doesn't load or notify MAX afterwards
@property (nonatomic, assign, getter=isDestroyed) BOOL destroyed;
// Interstitial/Rewarded ad delegate router
@property (nonatomic, strong, readonly) SmaatoMediationAdapterRouter *router;



@end
@implementation SmaatoApplovinMediationAdapter

#pragma mark - Publisher ID

// Smaato SDK 23+ takes the publisher ID set as "publisher_v2" in the line's Custom Parameters on the MAX dashboard.
// MAX sends the Custom Parameters of a custom SDK network nested under "custom_parameters".
+ (NSString *)publisherIdFromParameters:(id<MAAdapterParameters>)parameters
{
    NSString *publisherId = nil;
    if ( [parameters.customParameters isKindOfClass: [NSDictionary class]] )
    {
        publisherId = [self stringValue: parameters.customParameters[@"publisher_v2"]];
    }
    id nested = parameters.serverParameters[@"custom_parameters"];
    if ( !publisherId && [nested isKindOfClass: [NSDictionary class]] )
    {
        publisherId = [self stringValue: ((NSDictionary *) nested)[@"publisher_v2"]];
    }
    return publisherId ?: @"";
}

+ (nullable NSString *)stringValue:(id)value
{
    if ( [value isKindOfClass: [NSNumber class]] )
    {
        value = [value stringValue];
    }
    if ( ![value isKindOfClass: [NSString class]] )
    {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

@dynamic router;

- (void)initializeWithParameters:(id<MAAdapterInitializationParameters>)parameters completionHandler:(void (^)(MAAdapterInitializationStatus, NSString *_Nullable))completionHandler {
    [self log: @"initializeWithParameters called"];
    static dispatch_once_t onceToken;
       dispatch_once(&onceToken, ^{
           
           NSString *pubID = [SmaatoApplovinMediationAdapter publisherIdFromParameters: parameters];
           [self log: @"Initializing Smaato SDK with publisher id: %@...", pubID];
                      
           // NOTE: This does not work atm
           [self updateLocationCollectionEnabled: parameters];
           
           SMAConfiguration *config = [[SMAConfiguration alloc] initWithPublisherId: pubID];
           config.logLevel = [parameters isTesting] ? kSMALogLevelVerbose : kSMALogLevelError;
           config.httpsOnly = [parameters.serverParameters al_numberForKey: @"https_only"].boolValue;
           
           [SmaatoSDK initSDKWithConfig: config];
       });
       
       completionHandler(MAAdapterInitializationStatusDoesNotApply, nil);
}

- (NSString *)SDKVersion
{
    return [SmaatoSDK sdkVersion];
}

- (NSString *)adapterVersion
{
    return kSmaatoApplovinMediationAdapterVersion;
}


#pragma mark - Helper Methods

- (void)updateLocationCollectionEnabled:(id<MAAdapterParameters>)parameters
{
    if ( ALSdk.versionCode >= 11000000 )
    {
        NSDictionary<NSString *, id> *localExtraParameters = parameters.localExtraParameters;
        NSNumber *isLocationCollectionEnabled = [localExtraParameters al_numberForKey: @"is_location_collection_enabled"];
        if ( isLocationCollectionEnabled )
        {
            [self log: @"Setting location collection enabled: %@", isLocationCollectionEnabled];
            // NOTE: According to docs - this is disabled by default
            SmaatoSDK.gpsEnabled = isLocationCollectionEnabled.boolValue;
        }
    }
}

- (SMABannerAdSize)adSizeForAdFormat:(MAAdFormat *)adFormat
{
    if ( adFormat == MAAdFormat.banner )
    {
        return kSMABannerAdSizeXXLarge_320x50;
    }
    else if ( adFormat == MAAdFormat.mrec )
    {
        return kSMABannerAdSizeMediumRectangle_300x250;
    }
    else if ( adFormat == MAAdFormat.leader )
    {
        return kSMABannerAdSizeLeaderboard_728x90;
    }
    else
    {
        [NSException raise: NSInvalidArgumentException format: @"Unsupported ad format: %@", adFormat];
        return kSMABannerAdSizeAny;
    }
}

+ (MAAdapterError *)toMaxError:(NSError *)smaatoError
{
    NSInteger smaatoErrorCode = smaatoError.code;
    MAAdapterError *adapterError = MAAdapterError.unspecified;
    switch ( smaatoErrorCode )
    {
        case 1:
        case 204:
            adapterError = MAAdapterError.noFill;
            break;
        case 100:
            adapterError = MAAdapterError.noConnection;
            break;
        case 203:
            adapterError = MAAdapterError.invalidConfiguration;
            break;
        default:
            adapterError = MAAdapterError.unspecified;
    }
    return [MAAdapterError errorWithCode:adapterError.code errorString:adapterError.message mediatedNetworkErrorCode:smaatoErrorCode mediatedNetworkErrorMessage:smaatoError.localizedDescription];
}
#pragma mark - Dynamic Properties

- (SmaatoMediationAdapterRouter *)router
{
    return [SmaatoMediationAdapterRouter sharedInstance];
}

- (void)destroy
{
    self.destroyed = YES;
    self.bannerAdView.delegate = nil;
    self.bannerAdView = nil;
    self.bannerAdViewAdapterDelegate.delegate = nil;
    self.bannerAdViewAdapterDelegate = nil;
    self.interstitialAd = nil;
    self.rewardedAd = nil;
    self.nativeAd.delegate = nil;
    self.nativeAd = nil;
    // The container view retains the renderer, so stop its tracking before releasing it
    [self.nativeAdRenderer unregisterViews];
    self.nativeAdRenderer = nil;
    self.nativeAdapterDelegate.delegate = nil;
    self.nativeAdapterDelegate = nil;
    [self.router removeAdapter: self forPlacementIdentifier: self.placementIdentifier];
}

#pragma mark - Smaato SDK Setup

// Sets up the Smaato SDK with this publisher ID unless it already runs with it, then calls back on the main queue.
// The callback is skipped if MAX destroyed the adapter in the meantime, so a destroyed adapter neither loads nor notifies MAX.
- (void)startSmaatoSDKWithPublisherId:(NSString *)pubID parameters:(id<MAAdapterResponseParameters>)parameters completion:(void (^)(BOOL success))completion
{
    __weak typeof(self) weakSelf = self;
    void (^finish)(BOOL) = ^(BOOL success) {
        dispatchOnMainQueue(^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if ( !strongSelf || strongSelf.isDestroyed )
            {
                return;
            }
            if ( !success )
            {
                [strongSelf log: @"Smaato SDK initialization failed"];
            }
            completion(success);
        });
    };

    if ( [SmaatoSDK isInitialized] && [SmaatoSDK.publisherId isEqualToString: pubID] )
    {
        finish(YES);
        return;
    }

    [self log: @"Smaato SDK not initialized with this publisher ID, initializing"];
    SMAConfiguration *config = [[SMAConfiguration alloc] initWithPublisherId: pubID];
    config.logLevel = [parameters isTesting] ? kSMALogLevelVerbose : kSMALogLevelError;
    config.httpsOnly = [parameters.serverParameters al_numberForKey: @"https_only"].boolValue;
    [SmaatoSDK initSDKWithConfig: config completion: finish];
}

#pragma mark - MAAdViewAdapter Methods

- (void)loadAdViewAdForParameters:(id<MAAdapterResponseParameters>)parameters adFormat:(MAAdFormat *)adFormat andNotify:(id<MAAdViewAdapterDelegate>)delegate
{
    [self log: @"Loading %@ ad view ad...", adFormat.label];
    
    NSString *placementIdentifier = [parameters thirdPartyAdPlacementIdentifier];
    NSString *pubID = [SmaatoApplovinMediationAdapter publisherIdFromParameters: parameters];
    
    if ( !placementIdentifier || ![placementIdentifier al_isValidString] )
    {
        [self log: @"%@ ad load failed: ad request nil with valid bid response", adFormat.label];
        [delegate didFailToLoadAdViewAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }
    if ( !pubID || ![pubID al_isValidString] )
    {
        [self log: @"%@ ad load failed: publisher_v2 missing in the custom parameters", adFormat.label];
        [delegate didFailToLoadAdViewAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }
    
    [self updateLocationCollectionEnabled: parameters];
    
    self.bannerAdView = [[SMABannerView alloc] init];
    self.bannerAdView.autoreloadInterval = kSMABannerAutoreloadIntervalDisabled;
    self.bannerAdViewAdapterDelegate = [[SmaatoApplovinMediationBannerAdDelegate alloc] initWithSmaatoWaterfallAdapter: self andNotify: delegate];
    self.bannerAdView.delegate = self.bannerAdViewAdapterDelegate;
    
    SMABannerView *bannerAdView = self.bannerAdView;
    SMABannerAdSize adSize = [self adSizeForAdFormat: adFormat];
    [self startSmaatoSDKWithPublisherId: pubID parameters: parameters completion:^(BOOL success) {
        if ( success )
        {
            [bannerAdView loadWithAdSpaceId: placementIdentifier adSize: adSize];
        }
        else
        {
            [delegate didFailToLoadAdViewAdWithError: MAAdapterError.notInitialized];
        }
    }];
}
#pragma mark - MAInterstitialAdapter Methods

- (void)loadInterstitialAdForParameters:(id<MAAdapterResponseParameters>)parameters andNotify:(id<MAInterstitialAdapterDelegate>)delegate
{
    self.placementIdentifier = parameters.thirdPartyAdPlacementIdentifier;
    [self updateLocationCollectionEnabled: parameters];
    [self.router addInterstitialAdapter: self
                               delegate: delegate
                 forPlacementIdentifier: self.placementIdentifier];
    
    if ( [[self.router interstitialAdForPlacementIdentifier: self.placementIdentifier] availableForPresentation] )
    {
        [self log: @"Interstitial ad already loaded for placement: %@...", self.placementIdentifier];
        [delegate didLoadInterstitialAd];
        
        return;
    }
    
    if ( !self.placementIdentifier || ![self.placementIdentifier al_isValidString])
    {
        [self log: @"Interstitial ad load failed: ad request nil"];
        [delegate didFailToLoadInterstitialAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }

    NSString *pubID = [SmaatoApplovinMediationAdapter publisherIdFromParameters: parameters];
    if ( ![pubID al_isValidString] )
    {
        [self log: @"Interstitial ad load failed: publisher_v2 missing in the custom parameters"];
        [delegate didFailToLoadInterstitialAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }

    NSString *placementIdentifier = self.placementIdentifier;
    SmaatoMediationAdapterRouter *router = self.router;
    [self startSmaatoSDKWithPublisherId: pubID parameters: parameters completion:^(BOOL success) {
        if ( success )
        {
            [SmaatoSDK loadInterstitialForAdSpaceId: placementIdentifier delegate: router];
        }
        else
        {
            [delegate didFailToLoadInterstitialAdWithError: MAAdapterError.notInitialized];
        }
    }];
}

- (void)showInterstitialAdForParameters:(id<MAAdapterResponseParameters>)parameters andNotify:(id<MAInterstitialAdapterDelegate>)delegate
{
    NSString *placementIdentifier = parameters.thirdPartyAdPlacementIdentifier;
    [self log: @"Showing interstitial ad for placement: %@...", placementIdentifier];
    [self.router addShowingAdapter: self];
    
    self.interstitialAd = [self.router interstitialAdForPlacementIdentifier: placementIdentifier];
    
    if ( [self.interstitialAd availableForPresentation] )
    {
        UIViewController *presentingViewController;
        if ( ALSdk.versionCode >= 11020199 )
        {
            presentingViewController = parameters.presentingViewController ?: [ALUtils topViewControllerFromKeyWindow];
        }
        else
        {
            presentingViewController = [ALUtils topViewControllerFromKeyWindow];
        }
        
        [self.interstitialAd showFromViewController: presentingViewController];
    }
    else
    {
        [self log: @"Interstitial ad not ready"];
        [self.router didFailToDisplayAdForPlacementIdentifier: placementIdentifier error: [MAAdapterError errorWithCode: -4205
                                                                                                            errorString: @"Ad Display Failed"
                                                                                                 mediatedNetworkErrorCode:0 mediatedNetworkErrorMessage:@"Interstitial ad not ready"]];
    }
}
#pragma mark - MARewardedAdapter Methods

- (void)loadRewardedAdForParameters:(id<MAAdapterResponseParameters>)parameters andNotify:(id<MARewardedAdapterDelegate>)delegate
{
    self.placementIdentifier = parameters.thirdPartyAdPlacementIdentifier;
    
    [self updateLocationCollectionEnabled: parameters];
    [self.router addRewardedAdapter: self
                           delegate: delegate
             forPlacementIdentifier: self.placementIdentifier];
    
    if ( [[self.router rewardedAdForPlacementIdentifier: self.placementIdentifier] availableForPresentation] )
    {
        [self log: @"Rewarded ad already loaded for placement: %@...", self.placementIdentifier];
        [delegate didLoadRewardedAd];
        
        return;
    }
    if (!self.placementIdentifier || ![self.placementIdentifier al_isValidString])
    {
        [self log: @"Rewarded ad load failed: ad request nil"];
        [delegate didFailToLoadRewardedAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }

    NSString *pubID = [SmaatoApplovinMediationAdapter publisherIdFromParameters: parameters];
    if ( ![pubID al_isValidString] )
    {
        [self log: @"Rewarded ad load failed: publisher_v2 missing in the custom parameters"];
        [delegate didFailToLoadRewardedAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }

    NSString *placementIdentifier = self.placementIdentifier;
    SmaatoMediationAdapterRouter *router = self.router;
    [self startSmaatoSDKWithPublisherId: pubID parameters: parameters completion:^(BOOL success) {
        if ( success )
        {
            [SmaatoSDK loadRewardedInterstitialForAdSpaceId: placementIdentifier delegate: router];
        }
        else
        {
            [delegate didFailToLoadRewardedAdWithError: MAAdapterError.notInitialized];
        }
    }];
}
- (void)showRewardedAdForParameters:(id<MAAdapterResponseParameters>)parameters andNotify:(id<MARewardedAdapterDelegate>)delegate
{
    NSString *placementIdentifier = parameters.thirdPartyAdPlacementIdentifier;
    [self log: @"Showing rewarded ad for placement: %@...", placementIdentifier];
    [self.router addShowingAdapter: self];
    
    self.rewardedAd = [self.router rewardedAdForPlacementIdentifier: placementIdentifier];
    
    if ( [self.rewardedAd availableForPresentation] )
    {
        // Configure reward from server.
        [self configureRewardForParameters: parameters];
        
        UIViewController *presentingViewController;
        if ( ALSdk.versionCode >= 11020199 )
        {
            presentingViewController = parameters.presentingViewController ?: [ALUtils topViewControllerFromKeyWindow];
        }
        else
        {
            presentingViewController = [ALUtils topViewControllerFromKeyWindow];
        }
        
        [self.rewardedAd showFromViewController: presentingViewController];
    }
    else
    {
        [self log: @"Rewarded ad not ready"];
        [self.router didFailToDisplayAdForPlacementIdentifier: placementIdentifier error: [MAAdapterError errorWithCode: -4205
                                                                                                            errorString: @"Ad Display Failed"
                                                                                               mediatedNetworkErrorCode: 0
                                                                                            mediatedNetworkErrorMessage: @"Rewarded ad not ready"]];
    }
}
#pragma mark - MANativeAdAdapter Methods

- (void)loadNativeAdForParameters:(id<MAAdapterResponseParameters>)parameters andNotify:(id<MANativeAdAdapterDelegate>)delegate
{
    NSString *placementIdentifier = parameters.thirdPartyAdPlacementIdentifier;
    NSString *pubID = [SmaatoApplovinMediationAdapter publisherIdFromParameters: parameters];
    [self log: @"Loading native ad: %@...", placementIdentifier];

    if ( !placementIdentifier || ![placementIdentifier al_isValidString] )
    {
        [self log: @"Native ad load failed: ad request nil"];
        [delegate didFailToLoadNativeAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }
    if ( !pubID || ![pubID al_isValidString] )
    {
        [self log: @"Native ad load failed: publisher_v2 missing in the custom parameters"];
        [delegate didFailToLoadNativeAdWithError: MAAdapterError.invalidConfiguration];
        return;
    }

    [self updateLocationCollectionEnabled: parameters];

    SMANativeAdRequest *nativeAdRequest = [[SMANativeAdRequest alloc] initWithAdSpaceId: placementIdentifier];
    nativeAdRequest.returnUrlsForImageAssets = NO;

    self.nativeAd = [[SMANativeAd alloc] init];
    self.nativeAdapterDelegate = [[SmaatoApplovinMediationNativeAdDelegate alloc] initWithSmaatoWaterfallAdapter: self
                                                                                                      parameters: parameters
                                                                                                       andNotify: delegate];
    self.nativeAd.delegate = self.nativeAdapterDelegate;
    [self.nativeAdapterDelegate startLoadTimeout];

    if ( [SmaatoSDK isInitialized] && [SmaatoSDK.publisherId isEqualToString: pubID] )
    {
        [self log: @"Smaato SDK already initialized, requesting native ad"];
        [self.nativeAd loadWithAdRequest: nativeAdRequest];
    }
    else
    {
        [self log: @"Smaato SDK not initialized, initializing then requesting native ad"];
        SMAConfiguration *config = [[SMAConfiguration alloc] initWithPublisherId: pubID];
        config.logLevel = [parameters isTesting] ? kSMALogLevelVerbose : kSMALogLevelError;
        config.httpsOnly = [parameters.serverParameters al_numberForKey: @"https_only"].boolValue;
        SMANativeAd *nativeAd = self.nativeAd;
        SmaatoApplovinMediationNativeAdDelegate *nativeAdapterDelegate = self.nativeAdapterDelegate;
        __weak typeof(self) weakSelf = self;
        [SmaatoSDK initSDKWithConfig: config completion:^(BOOL success) {
            // Runs on the main queue like the timeout and destroy, so the checks below can't race them
            dispatchOnMainQueue(^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                // Skip the request if the adapter was destroyed or the load already timed out
                if ( !strongSelf || strongSelf.nativeAd != nativeAd || [nativeAdapterDelegate isLoadFinished] )
                {
                    return;
                }

                if ( success )
                {
                    [nativeAd loadWithAdRequest: nativeAdRequest];
                }
                else
                {
                    [strongSelf log: @"Smaato SDK initialization failed"];
                    [nativeAdapterDelegate failLoadWithError: MAAdapterError.notInitialized];
                }
            });
        }];
    }
}
@end

#pragma mark - Smaato BannerAdView Delegate

@implementation SmaatoApplovinMediationBannerAdDelegate

- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter andNotify:(id<MAAdViewAdapterDelegate>)delegate
{
    self = [super init];
    if ( self )
    {
        self.smaatoWaterfallAdapter = smaatoWaterfallAdapter;
        self.delegate = delegate;
    }
    return self;
}

- (UIViewController *)presentingViewControllerForBannerView:(SMABannerView *)bannerView
{
    return [ALUtils topViewControllerFromKeyWindow];
}

- (void)bannerViewDidLoad:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView loaded"];
    
    // Passing extra info such as creative id supported in 6.15.0+
    if ( ALSdk.versionCode >= 6150000 && [bannerView.sci al_isValidString] )
    {
        [self.delegate performSelector: @selector(didLoadAdForAdView:withExtraInfo:)
                            withObject: bannerView
                            withObject: @{@"creative_id" : bannerView.sci}];
    }
    else
    {
        [self.delegate didLoadAdForAdView: bannerView];
    }
}

- (void)bannerView:(SMABannerView *)bannerView didFailWithError:(NSError *)error
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView failed to load with error: %@", error];
    
    MAAdapterError *adapterError = [SmaatoApplovinMediationAdapter toMaxError: error];
    [self.delegate didFailToLoadAdViewAdWithError: adapterError];
}

- (void)bannerViewDidTTLExpire:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView ad expired"];
}

- (void)bannerViewDidImpress:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView displayed"];
    [self.delegate didDisplayAdViewAd];
}

- (void)bannerViewDidClick:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView clicked"];
    [self.delegate didClickAdViewAd];
}

- (void)bannerViewDidPresentModalContent:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView expanded"];
    [self.delegate didExpandAdViewAd];
}

- (void)bannerViewDidDismissModalContent:(SMABannerView *)bannerView
{
    [self.smaatoWaterfallAdapter log: @"BannerAdView collapsed"];
    [self.delegate didCollapseAdViewAd];
}
@end

#pragma mark - Smaato Native Ad Delegate

@interface SmaatoApplovinMediationNativeAdDelegate ()
// Only one load result reaches MAX, the timeout or the Smaato callback that comes first
@property (nonatomic, assign, getter=isLoadFinished) BOOL loadFinished;
@property (nonatomic, assign, getter=hasReportedImpression) BOOL reportedImpression;
@end

@implementation SmaatoApplovinMediationNativeAdDelegate

- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter
                                    parameters:(id<MAAdapterResponseParameters>)parameters
                                     andNotify:(id<MANativeAdAdapterDelegate>)delegate
{
    self = [super init];
    if ( self )
    {
        self.smaatoWaterfallAdapter = smaatoWaterfallAdapter;
        self.serverParameters = parameters.serverParameters;
        self.delegate = delegate;
    }
    return self;
}

- (void)startLoadTimeout
{
    __weak typeof(self) weakSelf = self;
    dispatchOnMainQueueAfter(DEFAULT_NATIVE_AD_LOAD_TIMEOUT_SECONDS, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if ( !strongSelf || [strongSelf isLoadFinished] )
        {
            return;
        }

        [strongSelf.smaatoWaterfallAdapter log: @"Native ad timed out after %.0f seconds, an image may have failed to download", DEFAULT_NATIVE_AD_LOAD_TIMEOUT_SECONDS];
        [strongSelf failLoadWithError: [MAAdapterError errorWithCode: MAAdapterError.timeout.code
                                                         errorString: MAAdapterError.timeout.message
                                            mediatedNetworkErrorCode: 0
                                         mediatedNetworkErrorMessage: @"Native ad did not load in time"]];
    });
}

- (void)failLoadWithError:(MAAdapterError *)adapterError
{
    dispatchOnMainQueue(^{
        if ( [self isLoadFinished] )
        {
            return;
        }

        self.loadFinished = YES;
        [self.delegate didFailToLoadNativeAdWithError: adapterError];
    });
}

- (void)nativeAd:(SMANativeAd *)nativeAd didLoadWithAdRenderer:(SMANativeAdRenderer *)renderer
{
    dispatchOnMainQueue(^{
        if ( [self isLoadFinished] )
        {
            [self.smaatoWaterfallAdapter log: @"Native ad loaded after the load already finished, ignoring it"];
            return;
        }

        SMANativeAdAssets *assets = renderer.nativeAssets;
        NSString *templateName = [self.serverParameters al_stringForKey: @"template" defaultValue: @""];
        BOOL isTemplateAd = [templateName al_isValidString];
        if ( isTemplateAd && ![assets.title al_isValidString] )
        {
            [self.smaatoWaterfallAdapter log: @"Native ad (%@) does not have required assets.", nativeAd];
            [self failLoadWithError: MAAdapterError.missingRequiredNativeAdAssets];
            return;
        }

        [self.smaatoWaterfallAdapter log: @"Native ad loaded"];
        self.loadFinished = YES;

        // Saved to register the native ad view later
        self.smaatoWaterfallAdapter.nativeAdRenderer = renderer;

        MANativeAd *maxNativeAd = [[SmaatoApplovinMediationNativeAd alloc] initWithSmaatoWaterfallAdapter: self.smaatoWaterfallAdapter builderBlock:^(MANativeAdBuilder *builder) {
            builder.title = assets.title;
            builder.advertiser = assets.sponsored;
            builder.body = assets.mainText;
            builder.callToAction = assets.cta;

            if ( assets.icon.image )
            {
                builder.icon = [[MANativeAdImage alloc] initWithImage: assets.icon.image];
            }

            UIImage *mainImage = assets.images.firstObject.image;
            if ( mainImage )
            {
                UIImageView *mediaImageView = [[UIImageView alloc] initWithImage: mainImage];
                mediaImageView.contentMode = UIViewContentModeScaleAspectFit;
                builder.mediaView = mediaImageView;
                builder.mainImage = [[MANativeAdImage alloc] initWithImage: mainImage];
            }

            if ( assets.rating > 0 )
            {
                builder.starRating = @(assets.rating);
            }
        }];

        [self.delegate didLoadAdForNativeAd: maxNativeAd withExtraInfo: nil];
    });
}

// SMANativeAd forwards the NGSDK loader errors unchanged, so map the NGSDK codes here
+ (MAAdapterError *)toMaxNativeError:(NSError *)error
{
    MAAdapterError *adapterError = MAAdapterError.unspecified;
    switch ( error.code )
    {
        case 1:  // NGSDKErrorCodeNoFill
        case 6:  // NGSDKErrorCodeNullAd
        case 11: // NGSDKErrorCodeAuctionNoAd
            adapterError = MAAdapterError.noFill;
            break;
        case 3:  // NGSDKErrorCodeServer
            adapterError = MAAdapterError.serverError;
            break;
        case 4:  // NGSDKErrorCodeInvalidAsset
        case 5:  // NGSDKErrorCodeUnsupportedAsset
            adapterError = MAAdapterError.missingRequiredNativeAdAssets;
            break;
        case 8:  // NGSDKErrorCodeInvalidZoneId
            adapterError = MAAdapterError.invalidConfiguration;
            break;
        case 10: // NGSDKErrorCodeNotInitialised
            adapterError = MAAdapterError.notInitialized;
            break;
        case 20: // NGSDKErrorCodeInternal
            adapterError = MAAdapterError.internalError;
            break;
        case 28: // NGSDKErrorVASTParserNoInternetConnection
            adapterError = MAAdapterError.noConnection;
            break;
        default:
            adapterError = MAAdapterError.unspecified;
    }
    return [MAAdapterError errorWithCode: adapterError.code
                             errorString: adapterError.message
                mediatedNetworkErrorCode: error.code
             mediatedNetworkErrorMessage: error.localizedDescription];
}

- (void)nativeAd:(SMANativeAd *)nativeAd didFailWithError:(NSError *)error
{
    MAAdapterError *adapterError = [SmaatoApplovinMediationNativeAdDelegate toMaxNativeError: error];
    [self.smaatoWaterfallAdapter log: @"Native ad failed to load with error: %@", adapterError];
    [self failLoadWithError: adapterError];
}

- (void)nativeAdDidImpress:(SMANativeAd *)nativeAd
{
    dispatchOnMainQueue(^{
        // MAX counts one impression per ad
        if ( [self hasReportedImpression] )
        {
            return;
        }

        self.reportedImpression = YES;
        [self.smaatoWaterfallAdapter log: @"Native ad shown"];
        [self.delegate didDisplayNativeAdWithExtraInfo: nil];
    });
}

- (void)nativeAdDidClick:(SMANativeAd *)nativeAd
{
    [self.smaatoWaterfallAdapter log: @"Native ad clicked"];
    [self.delegate didClickNativeAd];
}

- (void)nativeAdDidTTLExpire:(SMANativeAd *)nativeAd
{
    [self.smaatoWaterfallAdapter log: @"Native ad expired"];
}

- (UIViewController *)presentingViewControllerForNativeAd:(SMANativeAd *)nativeAd
{
    return [ALUtils topViewControllerFromKeyWindow];
}

@end

#pragma mark - Smaato Native Ad

@implementation SmaatoApplovinMediationNativeAd

- (instancetype)initWithSmaatoWaterfallAdapter:(SmaatoApplovinMediationAdapter *)smaatoWaterfallAdapter
                                  builderBlock:(NS_NOESCAPE MANativeAdBuilderBlock)builderBlock
{
    self = [super initWithFormat: MAAdFormat.native builderBlock: builderBlock];
    if ( self )
    {
        self.smaatoWaterfallAdapter = smaatoWaterfallAdapter;
    }
    return self;
}

- (BOOL)prepareForInteractionClickableViews:(NSArray<UIView *> *)clickableViews withContainer:(UIView *)container
{
    SMANativeAdRenderer *nativeAdRenderer = self.smaatoWaterfallAdapter.nativeAdRenderer;
    if ( !nativeAdRenderer )
    {
        [self.smaatoWaterfallAdapter log: @"Failed to register native ad views: native ad renderer is nil."];
        return NO;
    }

    [self.smaatoWaterfallAdapter log: @"Preparing views for interaction: %@ with container: %@", clickableViews, container];

    // The renderer keeps the whole container clickable when the list is empty
    [nativeAdRenderer registerViewForImpression: container];
    [nativeAdRenderer registerViewsForClickAction: clickableViews];

    return YES;
}

@end

#pragma mark - Smaato Interstitial/Rewarded Router

@interface SmaatoMediationAdapterRouter ()
// Interstitial
@property (nonatomic, strong) NSMutableDictionary<NSString *, SMAInterstitial *> *interstitialAds;
@property (nonatomic, strong) NSObject *interstitialAdsLock;

// Rewarded
@property (nonatomic, strong) NSMutableDictionary<NSString *, SMARewardedInterstitial *> *rewardedAds;
@property (nonatomic, strong) NSObject *rewardedAdsLock;

@property (nonatomic, assign, getter=hasGrantedReward) BOOL grantedReward;
@end

@implementation SmaatoMediationAdapterRouter

- (instancetype)init
{
    self = [super init];
    if ( self )
    {
        self.interstitialAdsLock = [[NSObject alloc] init];
        self.interstitialAds = [NSMutableDictionary dictionary];
        
        self.rewardedAdsLock = [[NSObject alloc] init];
        self.rewardedAds = [NSMutableDictionary dictionary];
    }
    return self;
}

- (nullable SMAInterstitial *)interstitialAdForPlacementIdentifier:(NSString *)placementIdentifier
{
    @synchronized ( self.interstitialAdsLock )
    {
        return self.interstitialAds[placementIdentifier];
    }
}

- (nullable SMARewardedInterstitial *)rewardedAdForPlacementIdentifier:(NSString *)placementIdentifier
{
    @synchronized ( self.rewardedAdsLock )
    {
        return self.rewardedAds[placementIdentifier];
    }
}

#pragma mark - Interstitial Delegate Methods

- (void)interstitialDidLoad:(SMAInterstitial *)interstitial
{
    NSString *placementIdentifier = interstitial.adSpaceId;
    
    @synchronized ( self.interstitialAdsLock )
    {
        self.interstitialAds[placementIdentifier] = interstitial;
    }
    
    [self log: @"Interstitial ad loaded for placement: %@...", placementIdentifier];
    [self didLoadAdForCreativeIdentifier: interstitial.sci placementIdentifier: placementIdentifier];
}

- (void)interstitial:(nullable SMAInterstitial *)interstitial didFailWithError:(NSError *)error
{
    NSString *placementIdentifier = interstitial.adSpaceId;
    
    [self log: @"Interstitial ad failed to load for placement: %@...with error: %@", placementIdentifier, error];
    
    MAAdapterError *adapterError = [SmaatoApplovinMediationAdapter toMaxError: error];
    [self didFailToLoadAdForPlacementIdentifier: placementIdentifier error: adapterError];
}

- (void)interstitialDidTTLExpire:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad expired"];
    
    @synchronized ( self.interstitialAdsLock )
    {
        [self.interstitialAds removeObjectForKey: interstitial.adSpaceId];
    }
}

- (void)interstitialWillAppear:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad will appear"];
}

- (void)interstitialDidAppear:(SMAInterstitial *)interstitial
{
    // Allow the next interstitial to load
    @synchronized ( self.interstitialAdsLock )
    {
        [self.interstitialAds removeObjectForKey: interstitial.adSpaceId];
    }
    
    [self log: @"Interstitial ad displayed"];
    [self didDisplayAdForPlacementIdentifier: interstitial.adSpaceId];
}

- (void)interstitialDidClick:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad clicked"];
    [self didClickAdForPlacementIdentifier: interstitial.adSpaceId];
}

- (void)interstitialWillLeaveApplication:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad will leave application"];
}

- (void)interstitialWillDisappear:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad will disappear"];
}

- (void)interstitialDidDisappear:(SMAInterstitial *)interstitial
{
    [self log: @"Interstitial ad hidden"];
    [self didHideAdForPlacementIdentifier: interstitial.adSpaceId];
}

#pragma mark - Rewarded Delegate Methods

- (void)rewardedInterstitialDidLoad:(SMARewardedInterstitial *)rewardedInterstitial
{
    NSString *placementIdentifier = rewardedInterstitial.adSpaceId;
    
    @synchronized ( self.rewardedAdsLock )
    {
        self.rewardedAds[placementIdentifier] = rewardedInterstitial;
    }
    
    [self log: @"Rewarded ad loaded for placement: %@...", placementIdentifier];
    [self didLoadAdForCreativeIdentifier: rewardedInterstitial.sci placementIdentifier: placementIdentifier];
}

- (void)rewardedInterstitialDidFail:(nullable SMARewardedInterstitial *)rewardedInterstitial withError:(NSError *)error
{
    NSString *placementIdentifier = rewardedInterstitial.adSpaceId;
    
    [self log: @"Rewarded ad failed to load for placement: %@...with error: %@", placementIdentifier, error];
    
    MAAdapterError *adapterError = [SmaatoApplovinMediationAdapter toMaxError: error];
    [self didFailToLoadAdForPlacementIdentifier: placementIdentifier error: adapterError];
}

- (void)rewardedInterstitialDidTTLExpire:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad expired"];
    
    @synchronized ( self.rewardedAdsLock )
    {
        [self.rewardedAds removeObjectForKey: rewardedInterstitial.adSpaceId];
    }
}

- (void)rewardedInterstitialWillAppear:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad will appear"];
}

- (void)rewardedInterstitialDidAppear:(SMARewardedInterstitial *)rewardedInterstitial
{
    // Allow the next rewarded ad to load
    @synchronized ( self.rewardedAdsLock )
    {
        [self.rewardedAds removeObjectForKey: rewardedInterstitial.adSpaceId];
    }
    
    [self log: @"Rewarded ad displayed"];
}

- (void)rewardedInterstitialDidStart:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Reward ad video started"];
    [self didDisplayAdForPlacementIdentifier: rewardedInterstitial.adSpaceId];
}

- (void)rewardedInterstitialDidClick:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad clicked"];
    [self didClickAdForPlacementIdentifier: rewardedInterstitial.adSpaceId];
}

- (void)rewardedInterstitialWillLeaveApplication:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad will leave application"];
}

- (void)rewardedInterstitialDidReward:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad video completed"];
    self.grantedReward = YES;
    NSString *placementIdentifier = rewardedInterstitial.adSpaceId;
    
    if ( [self hasGrantedReward] || [self shouldAlwaysRewardUserForPlacementIdentifier: placementIdentifier] )
    {
        MAReward *reward = [self rewardForPlacementIdentifier: placementIdentifier];
        [self log: @"Rewarded user with reward: %@", reward];
        [self didRewardUserForPlacementIdentifier: placementIdentifier withReward: reward];
    }
}

- (void)rewardedInterstitialWillDisappear:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad will disappear"];
}

- (void)rewardedInterstitialDidDisappear:(SMARewardedInterstitial *)rewardedInterstitial
{
    [self log: @"Rewarded ad hidden"];
    NSString *placementIdentifier = rewardedInterstitial.adSpaceId;
    [self didHideAdForPlacementIdentifier: placementIdentifier];
}

#pragma mark - Utility Methods

- (void)didLoadAdForCreativeIdentifier:(nullable NSString *)creativeIdentifier placementIdentifier:(NSString *)placementIdentifier
{
    // Passing extra info such as creative id supported in 6.15.0+
    if ( ALSdk.versionCode >= 6150000 && [creativeIdentifier al_isValidString] )
    {
        [self performSelector: @selector(didLoadAdForPlacementIdentifier:withExtraInfo:)
                   withObject: placementIdentifier
                   withObject: @{@"creative_id" : creativeIdentifier}];
    }
    else
    {
        [self didLoadAdForPlacementIdentifier: placementIdentifier];
    }
}

@end
