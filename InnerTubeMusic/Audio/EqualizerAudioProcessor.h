#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Own one controller per player. Every mix it creates receives live parameters.
/// Create mixes and publish parameters on the main thread; status is safe to poll.
@interface EqualizerAudioProcessor : NSObject

- (void)updateEnabled:(BOOL)enabled
           bandGains:(NSArray<NSNumber *> *)bandGains
              preamp:(double)preamp
    NS_SWIFT_NAME(update(enabled:bandGains:preamp:));

/// Assign the result to the item only after loading its progressive audio track.
/// HLS is unsupported on the app's deployment targets and must be excluded by callers.
/// Returns nil if MediaToolbox cannot create a tap. The mix retains its own DSP state.
- (nullable AVAudioMix *)audioMixForTrack:(AVAssetTrack *)track
    NS_SWIFT_NAME(makeAudioMix(for:));

/// Counts only prepared, live taps; both may be false while an item is buffering.
@property (nonatomic, readonly) BOOL hasPreparedAudio;
@property (nonatomic, readonly) BOOL hasUnsupportedAudioFormat;

@end

NS_ASSUME_NONNULL_END
