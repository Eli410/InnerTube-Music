#import "EqualizerAudioProcessor.h"

#import <AudioToolbox/AudioToolbox.h>
#import <MediaToolbox/MediaToolbox.h>

#include "EqualizerDSP.hpp"
#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <type_traits>

namespace {
using namespace innertube::equalizer;

struct ControllerState {
    SharedParameters parameters;
    std::atomic<int> prepared{0};
    std::atomic<int> unsupported{0};
};
static_assert(std::atomic<int>::is_always_lock_free);

enum class SampleKind { unsupported, float32, float64, int16, int32 };

struct TapState {
    explicit TapState(std::shared_ptr<ControllerState> owner) : controller(std::move(owner)) {}
    ~TapState() { clearStatus(); }

    void clearStatus() noexcept {
        if (isPrepared) controller->prepared.fetch_sub(1, std::memory_order_relaxed);
        if (isUnsupported) controller->unsupported.fetch_sub(1, std::memory_order_relaxed);
        isPrepared = isUnsupported = false;
    }
    void markUnsupported() noexcept {
        if (!isUnsupported) {
            isUnsupported = true;
            controller->unsupported.fetch_add(1, std::memory_order_relaxed);
        }
    }

    std::shared_ptr<ControllerState> controller;
    Processor processor;
    SampleKind kind = SampleKind::unsupported;
    std::size_t sampleBytes = 0;
    std::uint64_t parameterRevision = std::numeric_limits<std::uint64_t>::max();
    bool isPrepared = false;
    bool isUnsupported = false;
};

struct TapCreation {
    TapState *state;
    bool initialized = false;
};

TapState &stateFor(MTAudioProcessingTapRef tap) noexcept {
    return *static_cast<TapState *>(MTAudioProcessingTapGetStorage(tap));
}

void initializeTap(MTAudioProcessingTapRef, void *clientInfo, void **storage) {
    auto &creation = *static_cast<TapCreation *>(clientInfo);
    creation.initialized = true;
    *storage = creation.state;
}

void finalizeTap(MTAudioProcessingTapRef tap) {
    delete &stateFor(tap);
}

void prepareTap(MTAudioProcessingTapRef tap, CMItemCount, const AudioStreamBasicDescription *format) {
    auto &state = stateFor(tap);
    state.clearStatus();
    state.kind = SampleKind::unsupported;
    state.parameterRevision = std::numeric_limits<std::uint64_t>::max();
    state.sampleBytes = format->mBitsPerChannel / 8;
    const auto flags = format->mFormatFlags;
    const bool nativeEndian = (flags & kAudioFormatFlagIsBigEndian) == kAudioFormatFlagsNativeEndian;
    const bool packed = (flags & kAudioFormatFlagIsPacked) != 0;
    const bool validFrames = format->mFramesPerPacket == 1 &&
        format->mBytesPerPacket == format->mBytesPerFrame;
    const auto samplesPerFrame = (flags & kAudioFormatFlagIsNonInterleaved) ? 1 : format->mChannelsPerFrame;
    const bool validBytes = state.sampleBytes > 0 &&
        format->mBytesPerFrame == state.sampleBytes * samplesPerFrame;
    if (format->mFormatID == kAudioFormatLinearPCM && nativeEndian && packed && validFrames && validBytes &&
        state.processor.prepare(format->mSampleRate, format->mChannelsPerFrame)) {
        if (flags & kAudioFormatFlagIsFloat) {
            if (format->mBitsPerChannel == 32) state.kind = SampleKind::float32;
            if (format->mBitsPerChannel == 64) state.kind = SampleKind::float64;
        } else if ((flags & kAudioFormatFlagIsSignedInteger) && !(flags & kAudioFormatFlagIsAlignedHigh)) {
            if (format->mBitsPerChannel == 16) state.kind = SampleKind::int16;
            if (format->mBitsPerChannel == 32) state.kind = SampleKind::int32;
        }
    }
    state.isPrepared = true;
    state.controller->prepared.fetch_add(1, std::memory_order_relaxed);
    if (state.kind == SampleKind::unsupported) state.markUnsupported();
}

void unprepareTap(MTAudioProcessingTapRef tap) {
    auto &state = stateFor(tap);
    state.clearStatus();
    state.kind = SampleKind::unsupported;
    state.processor.reset();
}

template <typename Sample>
double readSample(const std::uint8_t *location) noexcept {
    Sample sample;
    std::memcpy(&sample, location, sizeof(sample));
    if constexpr (std::is_integral_v<Sample>) {
        return static_cast<double>(sample) / -static_cast<double>(std::numeric_limits<Sample>::min());
    } else {
        return static_cast<double>(sample);
    }
}

template <typename Sample>
void writeSample(std::uint8_t *location, double value) noexcept {
    Sample sample;
    if constexpr (std::is_integral_v<Sample>) {
        const double scale = -static_cast<double>(std::numeric_limits<Sample>::min());
        sample = static_cast<Sample>(std::clamp(value * scale,
            static_cast<double>(std::numeric_limits<Sample>::min()),
            static_cast<double>(std::numeric_limits<Sample>::max())));
    } else {
        sample = static_cast<Sample>(value);
    }
    std::memcpy(location, &sample, sizeof(sample));
}

template <typename Sample>
void processSamples(TapState &state, AudioBufferList *buffers, std::size_t frames) noexcept {
    std::array<std::uint8_t *, maximumChannels> channelStarts{};
    std::array<std::size_t, maximumChannels> strides{};
    std::size_t channel = 0;
    for (UInt32 bufferIndex = 0; bufferIndex < buffers->mNumberBuffers; ++bufferIndex) {
        auto &buffer = buffers->mBuffers[bufferIndex];
        const auto stride = sizeof(Sample) * buffer.mNumberChannels;
        for (UInt32 index = 0; index < buffer.mNumberChannels; ++index) {
            channelStarts[channel] = static_cast<std::uint8_t *>(buffer.mData) + index * sizeof(Sample);
            strides[channel++] = stride;
        }
    }
    std::array<double, maximumChannels> frame{};
    for (std::size_t index = 0; index < frames; ++index) {
        for (std::size_t c = 0; c < channel; ++c) {
            frame[c] = readSample<Sample>(channelStarts[c] + index * strides[c]);
        }
        state.processor.processFrame(frame.data());
        for (std::size_t c = 0; c < channel; ++c) {
            writeSample<Sample>(channelStarts[c] + index * strides[c], frame[c]);
        }
    }
}

void processTap(MTAudioProcessingTapRef tap, CMItemCount requestedFrames,
                MTAudioProcessingTapFlags, AudioBufferList *buffers,
                CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    *framesOut = 0;
    *flagsOut = 0;
    const auto status = MTAudioProcessingTapGetSourceAudio(tap, requestedFrames, buffers,
        flagsOut, nullptr, framesOut);
    if (status != noErr) {
        *framesOut = 0;
        return;
    }
    auto &state = stateFor(tap);
    if (state.kind == SampleKind::unsupported || *framesOut <= 0) return;
    if (*flagsOut & kMTAudioProcessingTapFlag_StartOfStream) state.processor.reset();
    Parameters parameters;
    std::uint64_t revision;
    if (state.controller->parameters.load(parameters, revision) && revision != state.parameterRevision) {
        state.processor.setParameters(parameters);
        state.parameterRevision = revision;
    }
    // A disabled equalizer returns the exact source buffer, including every bit
    // of integer PCM. It does not run the limiter or convert the samples.
    if (state.processor.isBypassed()) return;
    std::size_t channels = 0;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
        const auto &buffer = buffers->mBuffers[i];
        channels += buffer.mNumberChannels;
        if (!buffer.mData || buffer.mNumberChannels == 0 || channels > maximumChannels ||
            static_cast<std::uint64_t>(*framesOut) * state.sampleBytes * buffer.mNumberChannels > buffer.mDataByteSize) {
            state.markUnsupported();
            return;
        }
    }
    if (channels != state.processor.channelCount()) {
        state.markUnsupported();
        return;
    }
    switch (state.kind) {
        case SampleKind::float32: processSamples<float>(state, buffers, *framesOut); break;
        case SampleKind::float64: processSamples<double>(state, buffers, *framesOut); break;
        case SampleKind::int16: processSamples<std::int16_t>(state, buffers, *framesOut); break;
        case SampleKind::int32: processSamples<std::int32_t>(state, buffers, *framesOut); break;
        case SampleKind::unsupported: break;
    }
}
} // namespace

@implementation EqualizerAudioProcessor {
    std::shared_ptr<ControllerState> _state;
}

- (instancetype)init {
    self = [super init];
    if (self) _state = std::make_shared<ControllerState>();
    return self;
}

- (void)updateEnabled:(BOOL)enabled bandGains:(NSArray<NSNumber *> *)bandGains preamp:(double)preamp {
    Parameters parameters;
    parameters.enabled = enabled;
    parameters.preamp = preamp;
    for (std::size_t band = 0; band < std::min<std::size_t>(bandCount, bandGains.count); ++band) {
        parameters.bands[band] = bandGains[band].doubleValue;
    }
    _state->parameters.store(parameters);
}

- (nullable AVAudioMix *)audioMixForTrack:(AVAssetTrack *)track {
    if (![track.mediaType isEqualToString:AVMediaTypeAudio]) return nil;
    auto *state = new (std::nothrow) TapState(_state);
    if (!state) return nil;
    TapCreation creation{state};
    MTAudioProcessingTapCallbacks callbacks = {
        kMTAudioProcessingTapCallbacksVersion_0, &creation,
        initializeTap, finalizeTap, prepareTap, unprepareTap, processTap
    };
    MTAudioProcessingTapRef tap = nullptr;
    const auto status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
        kMTAudioProcessingTapCreationFlag_PostEffects, &tap);
    if (status != noErr || !tap) {
        // MediaToolbox balances every init callback with finalize, including
        // cleanup after creation failures; ownership transfers in init.
        if (!creation.initialized) delete state;
        return nil;
    }
    AVMutableAudioMixInputParameters *parameters = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    parameters.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[parameters];
    return mix;
}

- (BOOL)hasPreparedAudio {
    return _state->prepared.load(std::memory_order_relaxed) > 0;
}

- (BOOL)hasUnsupportedAudioFormat {
    return _state->unsupported.load(std::memory_order_relaxed) > 0;
}

@end
