#import "DiscordSDKBridge.h"

#ifndef ITM_DISCORD_SDK_AVAILABLE
#define ITM_DISCORD_SDK_AVAILABLE 0
#endif

#if ITM_DISCORD_SDK_AVAILABLE
#if !__has_include(<discord_partner_sdk/discordpp.h>)
#error "Discord SDK build enabled, but discordpp.h is unavailable. Regenerate after installing a complete SDK."
#endif
#define DISCORDPP_IMPLEMENTATION
#include <discord_partner_sdk/discordpp.h>
#endif

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <string>
#include <utility>

NSString * const ITMDiscordSDKErrorDomain = @"com.eli.innertubemusic.discord-sdk";
NSString * const ITMDiscordRetryableErrorKey = @"DiscordRetryable";
NSString * const ITMDiscordRetryAfterErrorKey = @"DiscordRetryAfter";

#if ITM_DISCORD_SDK_AVAILABLE
namespace {

NSString *NSStringFromDiscordString(const std::string& value)
{
    NSString *string = [[NSString alloc] initWithBytes:value.data()
                                               length:value.size()
                                             encoding:NSUTF8StringEncoding];
    return string ?: @"";
}

std::string DiscordStringFromNSString(NSString *value)
{
    const char *utf8 = value.UTF8String;
    return utf8 ? std::string(utf8) : std::string();
}

NSError *DiscordResultError(
    const discordpp::ClientResult& result,
    NSString *fallbackDescription
)
{
    NSString *description = NSStringFromDiscordString(result.ToString());
    if (description.length == 0) {
        description = NSStringFromDiscordString(result.Error());
    }
    if (description.length == 0) {
        description = fallbackDescription;
    }

    NSMutableDictionary *userInfo = [@{
        NSLocalizedDescriptionKey: description,
        ITMDiscordRetryableErrorKey: @(result.Retryable()),
        ITMDiscordRetryAfterErrorKey: @(result.RetryAfter())
    } mutableCopy];
    if (result.ErrorCode() != 0) {
        userInfo[@"DiscordErrorCode"] = @(result.ErrorCode());
    }

    return [NSError errorWithDomain:ITMDiscordSDKErrorDomain
                               code:static_cast<NSInteger>(result.Type())
                           userInfo:userInfo];
}

NSError *DiscordBridgeError(NSInteger code, NSString *description)
{
    return [NSError errorWithDomain:ITMDiscordSDKErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

ITMDiscordConnectionState ConnectionState(discordpp::Client::Status status)
{
    switch (status) {
    case discordpp::Client::Status::Disconnected:
        return ITMDiscordConnectionStateDisconnected;
    case discordpp::Client::Status::Connecting:
        return ITMDiscordConnectionStateConnecting;
    case discordpp::Client::Status::Connected:
        return ITMDiscordConnectionStateConnected;
    case discordpp::Client::Status::Ready:
        return ITMDiscordConnectionStateReady;
    case discordpp::Client::Status::Reconnecting:
        return ITMDiscordConnectionStateReconnecting;
    case discordpp::Client::Status::Disconnecting:
        return ITMDiscordConnectionStateDisconnecting;
    case discordpp::Client::Status::HttpWait:
        return ITMDiscordConnectionStateWaiting;
    }
    return ITMDiscordConnectionStateDisconnected;
}

NSError *ConnectionError(
    discordpp::Client::Error error,
    int32_t detail
)
{
    if (error == discordpp::Client::Error::None) {
        return nil;
    }
    NSString *description = NSStringFromDiscordString(
        discordpp::Client::ErrorToString(error)
    );
    if (description.length == 0) {
        description = @"Discord disconnected unexpectedly.";
    }
    return [NSError errorWithDomain:ITMDiscordSDKErrorDomain
                               code:1000 + static_cast<NSInteger>(error)
                           userInfo:@{
                               NSLocalizedDescriptionKey: description,
                               @"DiscordConnectionDetail": @(detail)
                           }];
}

void DispatchToMain(dispatch_block_t block)
{
    if (NSThread.isMainThread) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

} // namespace
#endif

@implementation ITMDiscordPresencePayload

- (instancetype)initWithDetails:(NSString *)details
                          state:(NSString *)state
                    artworkText:(NSString *)artworkText
                     artworkURL:(NSString * _Nullable)artworkURL
                       trackURL:(NSString * _Nullable)trackURL
                        elapsed:(NSTimeInterval)elapsed
                       duration:(NSTimeInterval)duration
                        playing:(BOOL)playing
{
    self = [super init];
    if (self) {
        _details = [details copy];
        _state = [state copy];
        _artworkText = [artworkText copy];
        _artworkURL = [artworkURL copy];
        _trackURL = [trackURL copy];
        _elapsed = elapsed;
        _duration = duration;
        _playing = playing;
    }
    return self;
}

@end

#if ITM_DISCORD_SDK_AVAILABLE

@implementation ITMDiscordSDKBridge {
    uint64_t _applicationID;
    std::shared_ptr<discordpp::Client> _client;
    NSTimer *_callbackTimer;
    BOOL _authorizationInProgress;
    uint64_t _authorizationGeneration;
    uint64_t _connectionGeneration;
    BOOL _stopPumpWhenDisconnected;
    uint64_t _disconnectRequestGeneration;
}

+ (BOOL)isAvailable
{
    return YES;
}

- (instancetype)initWithApplicationID:(uint64_t)applicationID
{
    self = [super init];
    if (self) {
        _applicationID = applicationID;
        _client = std::make_shared<discordpp::Client>();
        _client->SetApplicationId(applicationID);

        __weak ITMDiscordSDKBridge *weakSelf = self;
        _client->SetStatusChangedCallback(
            [weakSelf](
                discordpp::Client::Status status,
                discordpp::Client::Error error,
                int32_t errorDetail
            ) {
                DispatchToMain(^{
                    ITMDiscordSDKBridge *strongSelf = weakSelf;
                    if (!strongSelf) {
                        return;
                    }
                    if (status == discordpp::Client::Status::Disconnected &&
                        strongSelf->_stopPumpWhenDisconnected) {
                        strongSelf->_stopPumpWhenDisconnected = NO;
                        [strongSelf stopCallbackPump];
                    }
                    void (^handler)(ITMDiscordConnectionState, NSError *) =
                        strongSelf.connectionStateHandler;
                    if (handler) {
                        handler(
                            ConnectionState(status),
                            ConnectionError(error, errorDetail)
                        );
                    }
                });
            }
        );
        _client->SetTokenExpirationCallback([weakSelf]() {
            DispatchToMain(^{
                ITMDiscordSDKBridge *strongSelf = weakSelf;
                if (strongSelf.tokenExpirationHandler) {
                    strongSelf.tokenExpirationHandler();
                }
            });
        });
    }
    return self;
}

- (BOOL)isReady
{
    return _client && _client->GetStatus() == discordpp::Client::Status::Ready;
}

- (void)ensureCallbackPump
{
    _stopPumpWhenDisconnected = NO;
    _disconnectRequestGeneration += 1;
    if (_callbackTimer) {
        return;
    }
    __weak ITMDiscordSDKBridge *weakSelf = self;
    _callbackTimer = [NSTimer timerWithTimeInterval:0.1
                                            repeats:YES
                                              block:^(NSTimer *timer) {
        ITMDiscordSDKBridge *strongSelf = weakSelf;
        if (!strongSelf) {
            [timer invalidate];
            return;
        }
        discordpp::RunCallbacks();
    }];
    [[NSRunLoop mainRunLoop] addTimer:_callbackTimer forMode:NSRunLoopCommonModes];
}

- (void)stopCallbackPump
{
    [_callbackTimer invalidate];
    _callbackTimer = nil;
}

- (void)disconnectAndStopCallbackPump
{
    if (!_client) {
        [self stopCallbackPump];
        return;
    }

    _stopPumpWhenDisconnected = YES;
    const uint64_t generation = ++_disconnectRequestGeneration;
    if (_client->GetStatus() == discordpp::Client::Status::Disconnected) {
        _stopPumpWhenDisconnected = NO;
        [self stopCallbackPump];
        return;
    }
    _client->Disconnect();
    if (_client->GetStatus() == discordpp::Client::Status::Disconnected) {
        _stopPumpWhenDisconnected = NO;
        [self stopCallbackPump];
        return;
    }

    // Keep pumping callbacks long enough for Discord to complete its graceful
    // disconnect. The timeout prevents a broken connection from retaining the
    // timer indefinitely.
    __weak ITMDiscordSDKBridge *weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
        dispatch_get_main_queue(),
        ^{
            ITMDiscordSDKBridge *strongSelf = weakSelf;
            if (!strongSelf ||
                !strongSelf->_stopPumpWhenDisconnected ||
                strongSelf->_disconnectRequestGeneration != generation) {
                return;
            }
            strongSelf->_stopPumpWhenDisconnected = NO;
            [strongSelf stopCallbackPump];
        }
    );
}

- (void)cancelAuthorization
{
    _authorizationGeneration += 1;
    if (_authorizationInProgress && _client) {
        _client->AbortAuthorize();
    }
    _authorizationInProgress = NO;
}

- (void)authorizeWithCompletion:(ITMDiscordTokenCompletion)completion
{
    NSParameterAssert(completion);
    [self ensureCallbackPump];
    if (_authorizationInProgress) {
        completion(
            nil,
            nil,
            0,
            DiscordBridgeError(1101, @"Discord authorization is already in progress.")
        );
        return;
    }

    _authorizationInProgress = YES;
    const uint64_t authorizationGeneration = ++_authorizationGeneration;
    auto verifier = _client->CreateAuthorizationCodeVerifier();
    discordpp::AuthorizationArgs arguments;
    arguments.SetClientId(_applicationID);
    arguments.SetScopes(discordpp::Client::GetDefaultPresenceScopes());
    arguments.SetCodeChallenge(verifier.Challenge());

    __weak ITMDiscordSDKBridge *weakSelf = self;
    ITMDiscordTokenCompletion completionCopy = [completion copy];
    _client->Authorize(
        std::move(arguments),
        [weakSelf, verifier, completionCopy, authorizationGeneration](
            discordpp::ClientResult result,
            std::string code,
            std::string redirectURI
        ) mutable {
            ITMDiscordSDKBridge *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (strongSelf->_authorizationGeneration !=
                authorizationGeneration) {
                return;
            }
            if (!result.Successful()) {
                strongSelf->_authorizationInProgress = NO;
                completionCopy(
                    nil,
                    nil,
                    0,
                    DiscordResultError(result, @"Discord authorization failed.")
                );
                return;
            }

            strongSelf->_client->GetToken(
                strongSelf->_applicationID,
                code,
                verifier.Verifier(),
                redirectURI,
                [weakSelf, completionCopy, authorizationGeneration](
                    discordpp::ClientResult tokenResult,
                    std::string accessToken,
                    std::string refreshToken,
                    discordpp::AuthorizationTokenType tokenType,
                    int32_t expiresIn,
                    std::string
                ) {
                    ITMDiscordSDKBridge *innerSelf = weakSelf;
                    if (!innerSelf) {
                        return;
                    }
                    if (innerSelf->_authorizationGeneration !=
                        authorizationGeneration) {
                        return;
                    }
                    innerSelf->_authorizationInProgress = NO;
                    if (!tokenResult.Successful()) {
                        completionCopy(
                            nil,
                            nil,
                            0,
                            DiscordResultError(
                                tokenResult,
                                @"Discord could not finish linking this account."
                            )
                        );
                        return;
                    }
                    if (tokenType !=
                            discordpp::AuthorizationTokenType::Bearer ||
                        accessToken.empty() ||
                        refreshToken.empty() ||
                        expiresIn <= 0) {
                        completionCopy(
                            nil,
                            nil,
                            0,
                            DiscordBridgeError(
                                1104,
                                @"Discord returned an incomplete or unsupported account session."
                            )
                        );
                        return;
                    }
                    completionCopy(
                        NSStringFromDiscordString(accessToken),
                        NSStringFromDiscordString(refreshToken),
                        MAX(expiresIn, 0),
                        nil
                    );
                }
            );
        }
    );
}

- (void)connectWithAccessToken:(NSString *)accessToken
                    completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    [self ensureCallbackPump];
    const uint64_t connectionGeneration = ++_connectionGeneration;
    std::string token = DiscordStringFromNSString(accessToken);
    __weak ITMDiscordSDKBridge *weakSelf = self;
    ITMDiscordOperationCompletion completionCopy = [completion copy];
    _client->UpdateToken(
        discordpp::AuthorizationTokenType::Bearer,
        token,
        [weakSelf, completionCopy, connectionGeneration](
            discordpp::ClientResult result
        ) {
            ITMDiscordSDKBridge *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (strongSelf->_connectionGeneration != connectionGeneration) {
                completionCopy(
                    DiscordBridgeError(
                        1105,
                        @"Discord connection was cancelled."
                    )
                );
                return;
            }
            if (!result.Successful()) {
                completionCopy(
                    DiscordResultError(result, @"Discord rejected the saved account token.")
                );
                return;
            }
            if (strongSelf->_client->GetStatus() ==
                discordpp::Client::Status::Disconnected) {
                strongSelf->_client->Connect();
            }
            completionCopy(nil);
        }
    );
}

- (void)refreshWithToken:(NSString *)refreshToken
              completion:(ITMDiscordTokenCompletion)completion
{
    NSParameterAssert(completion);
    [self ensureCallbackPump];
    std::string token = DiscordStringFromNSString(refreshToken);
    ITMDiscordTokenCompletion completionCopy = [completion copy];
    _client->RefreshToken(
        _applicationID,
        token,
        [completionCopy](
            discordpp::ClientResult result,
            std::string accessToken,
            std::string newRefreshToken,
            discordpp::AuthorizationTokenType tokenType,
            int32_t expiresIn,
            std::string
        ) {
            if (!result.Successful()) {
                completionCopy(
                    nil,
                    nil,
                    0,
                    DiscordResultError(result, @"Discord could not refresh the linked account.")
                );
                return;
            }
            if (tokenType != discordpp::AuthorizationTokenType::Bearer ||
                accessToken.empty() ||
                newRefreshToken.empty() ||
                expiresIn <= 0) {
                completionCopy(
                    nil,
                    nil,
                    0,
                    DiscordBridgeError(
                        1106,
                        @"Discord returned an incomplete or unsupported refreshed session."
                    )
                );
                return;
            }
            completionCopy(
                NSStringFromDiscordString(accessToken),
                NSStringFromDiscordString(newRefreshToken),
                MAX(expiresIn, 0),
                nil
            );
        }
    );
}

- (void)revokeToken:(NSString *)token
          completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    [self ensureCallbackPump];
    _connectionGeneration += 1;
    [self cancelAuthorization];
    std::string tokenValue = DiscordStringFromNSString(token);
    __weak ITMDiscordSDKBridge *weakSelf = self;
    ITMDiscordOperationCompletion completionCopy = [completion copy];
    _client->RevokeToken(
        _applicationID,
        tokenValue,
        [weakSelf, completionCopy](discordpp::ClientResult result) {
            ITMDiscordSDKBridge *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (strongSelf->_client->GetStatus() ==
                discordpp::Client::Status::Ready) {
                strongSelf->_client->ClearRichPresence();
            }
            [strongSelf disconnectAndStopCallbackPump];
            completionCopy(
                result.Successful()
                    ? nil
                    : DiscordResultError(result, @"Discord could not revoke the account token.")
            );
        }
    );
}

- (void)updatePresence:(ITMDiscordPresencePayload *)presence
            completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    if (!self.ready) {
        completion(DiscordBridgeError(1102, @"Discord is not ready for presence updates."));
        return;
    }

    discordpp::Activity activity;
    // Discord explicitly recommends Listening for song-focused activities.
    activity.SetType(discordpp::ActivityTypes::Listening);
    activity.SetStatusDisplayType(discordpp::StatusDisplayTypes::Details);
    activity.SetDetails(DiscordStringFromNSString(presence.details));
    activity.SetState(DiscordStringFromNSString(presence.state));

    if (presence.trackURL.length > 0 && presence.trackURL.length <= 256) {
        activity.SetDetailsUrl(DiscordStringFromNSString(presence.trackURL));
    }

    if (presence.artworkURL.length > 0 && presence.artworkURL.length <= 300) {
        discordpp::ActivityAssets assets;
        assets.SetLargeImage(DiscordStringFromNSString(presence.artworkURL));
        if (presence.artworkText.length >= 2 && presence.artworkText.length <= 128) {
            assets.SetLargeText(DiscordStringFromNSString(presence.artworkText));
        }
        if (presence.trackURL.length > 0 && presence.trackURL.length <= 256) {
            assets.SetLargeUrl(DiscordStringFromNSString(presence.trackURL));
        }
        activity.SetAssets(std::move(assets));
    }

    if (presence.isPlaying &&
        std::isfinite(presence.elapsed) &&
        std::isfinite(presence.duration) &&
        presence.duration > 0) {
        const double nowMilliseconds =
            [NSDate date].timeIntervalSince1970 * 1000.0;
        const double elapsedMilliseconds =
            std::max(presence.elapsed, 0.0) * 1000.0;
        const double remainingMilliseconds =
            std::max(presence.duration - presence.elapsed, 0.0) * 1000.0;
        discordpp::ActivityTimestamps timestamps;
        timestamps.SetStart(static_cast<uint64_t>(
            std::max(nowMilliseconds - elapsedMilliseconds, 0.0)
        ));
        if (remainingMilliseconds > 0) {
            timestamps.SetEnd(static_cast<uint64_t>(
                std::max(nowMilliseconds + remainingMilliseconds, 0.0)
            ));
        }
        activity.SetTimestamps(std::move(timestamps));
    }

    ITMDiscordOperationCompletion completionCopy = [completion copy];
    _client->UpdateRichPresence(
        std::move(activity),
        [completionCopy](discordpp::ClientResult result) {
            completionCopy(
                result.Successful()
                    ? nil
                    : DiscordResultError(result, @"Discord rejected the presence update.")
            );
        }
    );
}

- (void)clearPresence
{
    if (_client &&
        _client->GetStatus() == discordpp::Client::Status::Ready) {
        _client->ClearRichPresence();
    }
}

- (void)openConnectedGamesSettingsWithCompletion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    if (!self.ready) {
        completion(DiscordBridgeError(1103, @"Discord is not connected."));
        return;
    }
    ITMDiscordOperationCompletion completionCopy = [completion copy];
    _client->OpenConnectedGamesSettingsInDiscord(
        [completionCopy](discordpp::ClientResult result) {
            completionCopy(
                result.Successful()
                    ? nil
                    : DiscordResultError(
                        result,
                        @"Discord could not open its social experience settings."
                    )
            );
        }
    );
}

- (void)shutdown
{
    if (!_client) {
        return;
    }
    _connectionGeneration += 1;
    [self cancelAuthorization];
    if (_client->GetStatus() == discordpp::Client::Status::Ready) {
        _client->ClearRichPresence();
    }
    [self disconnectAndStopCallbackPump];
}

- (void)dealloc
{
    [self stopCallbackPump];
    if (_client) {
        _connectionGeneration += 1;
        [self cancelAuthorization];
        _client.reset();
    }
}

@end

#else

namespace {

NSError *DiscordSDKUnavailableError()
{
    return [NSError errorWithDomain:ITMDiscordSDKErrorDomain
                               code:1199
                           userInfo:@{
        NSLocalizedDescriptionKey:
            @"Discord support is not included in this build. Install the Discord Social SDK and regenerate the Xcode project."
    }];
}

} // namespace

@implementation ITMDiscordSDKBridge

+ (BOOL)isAvailable
{
    return NO;
}

- (instancetype)initWithApplicationID:(uint64_t)applicationID
{
    return [super init];
}

- (BOOL)isReady
{
    return NO;
}

- (void)authorizeWithCompletion:(ITMDiscordTokenCompletion)completion
{
    NSParameterAssert(completion);
    completion(nil, nil, 0, DiscordSDKUnavailableError());
}

- (void)connectWithAccessToken:(NSString *)accessToken
                    completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    completion(DiscordSDKUnavailableError());
}

- (void)refreshWithToken:(NSString *)refreshToken
              completion:(ITMDiscordTokenCompletion)completion
{
    NSParameterAssert(completion);
    completion(nil, nil, 0, DiscordSDKUnavailableError());
}

- (void)revokeToken:(NSString *)token
          completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    completion(DiscordSDKUnavailableError());
}

- (void)updatePresence:(ITMDiscordPresencePayload *)presence
            completion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    completion(DiscordSDKUnavailableError());
}

- (void)clearPresence
{
}

- (void)openConnectedGamesSettingsWithCompletion:(ITMDiscordOperationCompletion)completion
{
    NSParameterAssert(completion);
    completion(DiscordSDKUnavailableError());
}

- (void)shutdown
{
}

@end

#endif
