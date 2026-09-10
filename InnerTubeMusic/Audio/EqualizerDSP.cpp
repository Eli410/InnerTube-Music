#include "EqualizerDSP.hpp"

#include <algorithm>
#include <cmath>

namespace innertube::equalizer {
namespace {
constexpr double pi = 3.14159265358979323846;
constexpr double middleQ = 0.7;
constexpr double peakCeiling = 0.98;

double sanitizedGain(double value) noexcept {
    return std::isfinite(value) ? std::clamp(value, -12.0, 12.0) : 0;
}

static_assert(std::atomic<double>::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);
static_assert(std::atomic<std::uint64_t>::is_always_lock_free);
} // namespace

SharedParameters::SharedParameters() noexcept {
    for (auto &gain : bands_) gain.store(0);
}

void SharedParameters::store(const Parameters &parameters) noexcept {
    std::lock_guard<std::mutex> writerLock(writerMutex_);
    // Sequentially consistent accesses make a successful reader snapshot coherent.
    // An interrupted writer never makes the audio thread wait or retry.
    revision_.fetch_add(1);
    enabled_.store(parameters.enabled);
    for (std::size_t band = 0; band < bandCount; ++band) {
        bands_[band].store(sanitizedGain(parameters.bands[band]));
    }
    preamp_.store(sanitizedGain(parameters.preamp));
    revision_.fetch_add(1);
}

bool SharedParameters::load(Parameters &parameters, std::uint64_t &revision) const noexcept {
    const auto before = revision_.load();
    if (before & 1) return false;
    Parameters candidate;
    candidate.enabled = enabled_.load();
    for (std::size_t band = 0; band < bandCount; ++band) {
        candidate.bands[band] = bands_[band].load();
    }
    candidate.preamp = preamp_.load();
    if (revision_.load() != before) return false;
    parameters = candidate;
    revision = before;
    return true;
}

bool Processor::prepare(double sampleRate, std::size_t channels) noexcept {
    prepared_ = std::isfinite(sampleRate) && sampleRate >= 8000 && sampleRate <= 384000 &&
        channels > 0 && channels <= maximumChannels;
    sampleRate_ = prepared_ ? sampleRate : 0;
    channels_ = prepared_ ? channels : 0;
    enabled_ = false;
    current_ = {};
    target_ = {};
    step_ = {};
    currentGain_ = targetGain_ = 1;
    gainStep_ = 0;
    smoothingFrames_ = prepared_ ? std::max<std::size_t>(1, std::llround(sampleRate * 0.020)) : 1;
    smoothingRemaining_ = 0;
    limiterRelease_ = prepared_ ? std::exp(-1 / (sampleRate * 0.100)) : 0;
    reset();
    return prepared_;
}

Processor::Coefficients Processor::coefficients(
    std::size_t band, double gain, double sampleRate
) noexcept {
    const double frequency = frequencies[band];
    // Frequencies beyond the usable Nyquist range are bypassed, never folded down
    // onto a lower band on routes that use a reduced sample rate.
    if (frequency >= sampleRate * 0.49 || gain == 0) return {};
    const double amplitude = std::pow(10.0, gain / 40.0);
    const double omega = 2 * pi * frequency / sampleRate;
    const double cosine = std::cos(omega);
    // RBJ Audio EQ Cookbook: shelves with slope S = 1 and a broad middle peak.
    // https://www.w3.org/TR/audio-eq-cookbook/
    if (band != 1) {
        const double beta = std::sin(omega) * std::sqrt(2 * amplitude);
        const double sum = amplitude + 1;
        const double difference = amplitude - 1;
        if (band == 0) {
            const double a0 = sum + difference * cosine + beta;
            return {
                amplitude * (sum - difference * cosine + beta) / a0,
                2 * amplitude * (difference - sum * cosine) / a0,
                amplitude * (sum - difference * cosine - beta) / a0,
                -2 * (difference + sum * cosine) / a0,
                (sum + difference * cosine - beta) / a0
            };
        }
        const double a0 = sum - difference * cosine + beta;
        return {
            amplitude * (sum + difference * cosine + beta) / a0,
            -2 * amplitude * (difference + sum * cosine) / a0,
            amplitude * (sum + difference * cosine - beta) / a0,
            2 * (difference - sum * cosine) / a0,
            (sum - difference * cosine - beta) / a0
        };
    }
    const double alpha = std::sin(omega) / (2 * middleQ);
    const double a0 = 1 + alpha / amplitude;
    return {
        (1 + alpha * amplitude) / a0,
        -2 * cosine / a0,
        (1 - alpha * amplitude) / a0,
        -2 * cosine / a0,
        (1 - alpha / amplitude) / a0
    };
}

void Processor::setParameters(const Parameters &parameters) noexcept {
    if (!prepared_) return;
    if (!parameters.enabled) {
        enabled_ = false;
        current_ = {};
        target_ = {};
        currentGain_ = targetGain_ = 1;
        smoothingRemaining_ = 0;
        reset();
        return;
    }
    enabled_ = true;
    for (std::size_t band = 0; band < bandCount; ++band) {
        target_[band] = coefficients(band, sanitizedGain(parameters.bands[band]), sampleRate_);
        const auto &from = current_[band];
        const auto &to = target_[band];
        const double count = static_cast<double>(smoothingFrames_);
        step_[band] = {
            (to.b0 - from.b0) / count, (to.b1 - from.b1) / count,
            (to.b2 - from.b2) / count, (to.a1 - from.a1) / count,
            (to.a2 - from.a2) / count
        };
    }
    targetGain_ = std::pow(10.0, sanitizedGain(parameters.preamp) / 20.0);
    gainStep_ = (targetGain_ - currentGain_) / static_cast<double>(smoothingFrames_);
    smoothingRemaining_ = smoothingFrames_;
}

void Processor::reset() noexcept {
    delays_ = {};
    limiterGain_ = 1;
}

void Processor::advanceSmoothing() noexcept {
    if (!smoothingRemaining_) return;
    if (--smoothingRemaining_ == 0) {
        current_ = target_;
        currentGain_ = targetGain_;
        return;
    }
    for (std::size_t band = 0; band < bandCount; ++band) {
        auto &value = current_[band];
        const auto &step = step_[band];
        value.b0 += step.b0;
        value.b1 += step.b1;
        value.b2 += step.b2;
        value.a1 += step.a1;
        value.a2 += step.a2;
    }
    currentGain_ += gainStep_;
}

void Processor::processFrame(double *samples) noexcept {
    if (isBypassed()) return;
    advanceSmoothing();
    double peak = 0;
    for (std::size_t channel = 0; channel < channels_; ++channel) {
        double sample = std::isfinite(samples[channel]) ? samples[channel] : 0;
        for (std::size_t band = 0; band < bandCount; ++band) {
            const auto &c = current_[band];
            auto &delay = delays_[channel][band];
            const double output = c.b0 * sample + delay.z1;
            delay.z1 = c.b1 * sample - c.a1 * output + delay.z2;
            delay.z2 = c.b2 * sample - c.a2 * output;
            // Avoid expensive denormals after long silence on all architectures.
            if (std::abs(delay.z1) < 1e-25) delay.z1 = 0;
            if (std::abs(delay.z2) < 1e-25) delay.z2 = 0;
            sample = output;
        }
        sample *= currentGain_;
        if (!std::isfinite(sample)) {
            sample = 0;
            delays_[channel] = {};
        }
        samples[channel] = sample;
        peak = std::max(peak, std::abs(sample));
    }
    const double requiredGain = peak > peakCeiling ? peakCeiling / peak : 1;
    const double releasedGain = 1 - (1 - limiterGain_) * limiterRelease_;
    limiterGain_ = std::min(requiredGain, releasedGain);
    for (std::size_t channel = 0; channel < channels_; ++channel) {
        samples[channel] *= limiterGain_;
    }
}

} // namespace innertube::equalizer
