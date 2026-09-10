#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <mutex>

namespace innertube::equalizer {

constexpr std::size_t bandCount = 3;
constexpr std::size_t maximumChannels = 32;
// Bass shelf, broad middle peak, and treble shelf, in UI/storage order.
constexpr std::array<double, bandCount> frequencies = {
    200, 1000, 4000
};

struct Parameters {
    bool enabled = false;
    std::array<double, bandCount> bands{};
    double preamp = 0;
};

/// The UI writer may block; the audio reader makes one bounded, lock-free attempt.
/// Every shared field is atomic, including fields read during an overlapping write.
class SharedParameters {
public:
    SharedParameters() noexcept;
    void store(const Parameters &parameters) noexcept;
    bool load(Parameters &parameters, std::uint64_t &revision) const noexcept;

private:
    mutable std::mutex writerMutex_;
    std::atomic<std::uint64_t> revision_{0};
    std::atomic<bool> enabled_{false};
    std::array<std::atomic<double>, bandCount> bands_;
    std::atomic<double> preamp_{0};
};

/// Fixed storage; no allocation, locks, Objective-C, or platform audio dependency.
/// Prepare and render must be serialized by the owning audio tap.
class Processor {
public:
    bool prepare(double sampleRate, std::size_t channels) noexcept;
    void setParameters(const Parameters &parameters) noexcept;
    void reset() noexcept;
    bool isBypassed() const noexcept { return !prepared_ || !enabled_; }
    std::size_t channelCount() const noexcept { return channels_; }

    /// One frame contains every channel so the peak limiter preserves stereo balance.
    void processFrame(double *samples) noexcept;

private:
    struct Coefficients {
        double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
    };
    struct Delay {
        double z1 = 0, z2 = 0;
    };
    static Coefficients coefficients(std::size_t band, double gain, double sampleRate) noexcept;
    void advanceSmoothing() noexcept;

    bool prepared_ = false;
    bool enabled_ = false;
    double sampleRate_ = 0;
    std::size_t channels_ = 0;
    std::size_t smoothingFrames_ = 1;
    std::size_t smoothingRemaining_ = 0;
    std::array<Coefficients, bandCount> current_{};
    std::array<Coefficients, bandCount> target_{};
    std::array<Coefficients, bandCount> step_{};
    std::array<std::array<Delay, bandCount>, maximumChannels> delays_{};
    double currentGain_ = 1;
    double targetGain_ = 1;
    double gainStep_ = 0;
    double limiterGain_ = 1;
    double limiterRelease_ = 0;
};

} // namespace innertube::equalizer
