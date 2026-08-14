#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const ITMDiscordSDKErrorDomain;
FOUNDATION_EXPORT NSString * const ITMDiscordRetryableErrorKey;
FOUNDATION_EXPORT NSString * const ITMDiscordRetryAfterErrorKey;

typedef NS_ENUM(NSInteger, ITMDiscordConnectionState) {
    ITMDiscordConnectionStateDisconnected = 0,
    ITMDiscordConnectionStateConnecting,
    ITMDiscordConnectionStateConnected,
    ITMDiscordConnectionStateReady,
    ITMDiscordConnectionStateReconnecting,
    ITMDiscordConnectionStateDisconnecting,
    ITMDiscordConnectionStateWaiting
};

typedef void (^ITMDiscordTokenCompletion)(
    NSString * _Nullable accessToken,
    NSString * _Nullable refreshToken,
    NSTimeInterval expiresIn,
    NSError * _Nullable error
);

typedef void (^ITMDiscordOperationCompletion)(NSError * _Nullable error);

@interface ITMDiscordPresencePayload : NSObject

@property (nonatomic, copy, readonly) NSString *details;
@property (nonatomic, copy, readonly) NSString *state;
@property (nonatomic, copy, readonly) NSString *artworkText;
@property (nonatomic, copy, readonly, nullable) NSString *artworkURL;
@property (nonatomic, copy, readonly, nullable) NSString *trackURL;
@property (nonatomic, readonly) NSTimeInterval elapsed;
@property (nonatomic, readonly) NSTimeInterval duration;
@property (nonatomic, readonly, getter=isPlaying) BOOL playing;

- (instancetype)initWithDetails:(NSString *)details
                          state:(NSString *)state
                    artworkText:(NSString *)artworkText
                     artworkURL:(nullable NSString *)artworkURL
                       trackURL:(nullable NSString *)trackURL
                        elapsed:(NSTimeInterval)elapsed
                       duration:(NSTimeInterval)duration
                        playing:(BOOL)playing NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

@interface ITMDiscordSDKBridge : NSObject

@property(class, nonatomic, readonly, getter=isAvailable) BOOL available;
@property (nonatomic, copy, nullable) void (^connectionStateHandler)(
    ITMDiscordConnectionState state,
    NSError * _Nullable error
);
@property (nonatomic, copy, nullable) dispatch_block_t tokenExpirationHandler;
@property (nonatomic, readonly, getter=isReady) BOOL ready;

- (instancetype)initWithApplicationID:(uint64_t)applicationID NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

- (void)authorizeWithCompletion:(ITMDiscordTokenCompletion)completion
    NS_SWIFT_NAME(authorize(completion:));
- (void)connectWithAccessToken:(NSString *)accessToken
                    completion:(ITMDiscordOperationCompletion)completion
    NS_SWIFT_NAME(connect(accessToken:completion:));
- (void)refreshWithToken:(NSString *)refreshToken
              completion:(ITMDiscordTokenCompletion)completion
    NS_SWIFT_NAME(refresh(token:completion:));
- (void)revokeToken:(NSString *)token
          completion:(ITMDiscordOperationCompletion)completion
    NS_SWIFT_NAME(revoke(token:completion:));

- (void)updatePresence:(ITMDiscordPresencePayload *)presence
            completion:(ITMDiscordOperationCompletion)completion
    NS_SWIFT_NAME(update(presence:completion:));
- (void)clearPresence NS_SWIFT_NAME(clearPresence());
- (void)openConnectedGamesSettingsWithCompletion:(ITMDiscordOperationCompletion)completion
    NS_SWIFT_NAME(openConnectedGamesSettings(completion:));
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
