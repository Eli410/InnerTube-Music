#include "EqualizerDSP.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <limits>
#include <new>
#include <thread>

using namespace innertube::equalizer;

namespace {
std::atomic<std::size_t> allocationCount{0};
constexpr double pi = 3.14159265358979323846;

void require(bool condition, const char *message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

double measuredGain(std::size_t band, double gain, double sampleRate, double frequency) {
    Processor processor;
    require(processor.prepare(sampleRate, 1), "valid mono format prepares");
    Parameters parameters;
    parameters.enabled = true;
    parameters.bands[band] = gain;
    processor.setParameters(parameters);
    double outputEnergy = 0;
    double inputEnergy = 0;
    for (std::size_t frame = 0; frame < static_cast<std::size_t>(sampleRate * 2); ++frame) {
        const double input = 0.001 * std::sin(2 * pi * frequency * frame / sampleRate);
        double sample = input;
        processor.processFrame(&sample);
        if (frame >= sampleRate) {
            outputEnergy += sample * sample;
            inputEnergy += input * input;
        }
    }
    return 10 * std::log10(outputEnergy / inputEnergy);
}

void testFrequencyResponse() {
    for (double sampleRate : {44100.0, 48000.0, 96000.0, 192000.0, 384000.0}) {
        for (std::size_t band = 0; band < bandCount; ++band) {
            for (double gain : {-12.0, 6.0, 12.0}) {
                const double frequency = band == 0 ? 20 : band == 1 ? 1000 : 20000;
                const double measured = measuredGain(band, gain, sampleRate, frequency);
                require(std::abs(measured - gain) < 0.03,
                    "shelf extremes and middle center reach the requested gain");
                if (band != 1) {
                    require(std::abs(measuredGain(band, gain, sampleRate, frequencies[band]) - gain / 2) < 0.01,
                        "shelf corner reaches half the requested decibel gain");
                }
            }
        }
    }
    require(std::abs(measuredGain(2, 12, 8000, 3000)) < 0.001,
        "treble above the usable Nyquist range is bypassed rather than folded down");
    for (double frequency : {500.0, 2000.0}) {
        const double middle = measuredGain(1, 6, 48000, frequency);
        require(middle > 2.5 && middle < 4, "middle control changes a broad range around vocals");
    }
    require(std::abs(measuredGain(0, 12, 48000, 1000)) < 0.1,
        "bass shelf leaves the middle range nearly unchanged");
    require(std::abs(measuredGain(2, 12, 48000, 1000)) < 0.1,
        "treble shelf leaves the middle range nearly unchanged");
    require(std::abs(measuredGain(1, 12, 48000, 40)) < 0.1 &&
        std::abs(measuredGain(1, 12, 48000, 16000)) < 0.1,
        "middle control leaves deep bass and high treble nearly unchanged");
}

void testFlatAndDisabled() {
    Processor processor;
    require(processor.prepare(48000, 2), "stereo prepares");
    double frame[] = {0.12, -0.23};
    processor.processFrame(frame);
    require(frame[0] == 0.12 && frame[1] == -0.23, "initial disabled bypass is exact");
    Parameters parameters;
    parameters.enabled = true;
    processor.setParameters(parameters);
    for (int i = 0; i < 2000; ++i) {
        frame[0] = 0.12;
        frame[1] = -0.23;
        processor.processFrame(frame);
        require(frame[0] == 0.12 && frame[1] == -0.23, "flat enabled response is unity below limiter ceiling");
    }
    parameters.bands.fill(12);
    parameters.preamp = 12;
    processor.setParameters(parameters);
    for (int i = 0; i < 2000; ++i) processor.processFrame(frame);
    parameters.enabled = false;
    processor.setParameters(parameters);
    frame[0] = 2;
    frame[1] = -3;
    processor.processFrame(frame);
    require(frame[0] == 2 && frame[1] == -3, "disabled bypass skips limiter and old filter state");
}

void testStereoAndLimiter() {
    Processor processor;
    require(processor.prepare(48000, 2), "stereo prepares");
    Parameters parameters;
    parameters.enabled = true;
    parameters.bands[1] = 12;
    processor.setParameters(parameters);
    for (int i = 0; i < 96000; ++i) {
        double frame[] = {0.01 * std::sin(2 * pi * 1000 * i / 48000), 0};
        processor.processFrame(frame);
        require(frame[1] == 0, "filter state never leaks across channels");
    }
    parameters.bands.fill(12);
    parameters.preamp = 12;
    processor.setParameters(parameters);
    for (int i = 0; i < 96000; ++i) {
        const double input = std::sin(2 * pi * 1000 * i / 48000);
        double frame[] = {input, input * 0.25};
        processor.processFrame(frame);
        require(std::isfinite(frame[0]) && std::isfinite(frame[1]), "extreme boosts remain finite");
        require(std::abs(frame[0]) <= 0.9800000001, "limiter prevents boosted sample peaks clipping");
        // Allow the state from the preceding left-only signal to settle first.
        if (i > 48000) {
            require(std::abs(frame[1] - frame[0] * 0.25) < 1e-10,
                "linked limiter preserves channel balance");
        }
    }
    processor.reset();
    double silence[] = {0, 0};
    processor.processFrame(silence);
    require(silence[0] == 0 && silence[1] == 0, "discontinuity reset clears filter history");
}

void testGainSmoothingAndRelease() {
    Processor processor;
    require(processor.prepare(48000, 1), "mono prepares");
    Parameters parameters;
    parameters.enabled = true;
    parameters.preamp = 12;
    processor.setParameters(parameters);
    double previous = 0.1;
    for (int i = 0; i < 960; ++i) {
        double frame = 0.1;
        processor.processFrame(&frame);
        require(frame >= previous && frame - previous < 0.0004, "gain changes gradually over 20ms");
        previous = frame;
    }
    require(std::abs(previous - 0.1 * std::pow(10, 12.0 / 20)) < 1e-12,
        "gain reaches target after smoothing window");
    parameters.preamp = 0;
    processor.setParameters(parameters);
    for (int i = 0; i < 960; ++i) {
        double frame = 0;
        processor.processFrame(&frame);
    }
    double peak = 2;
    processor.processFrame(&peak);
    require(std::abs(peak - 0.98) < 1e-12, "limiter attack protects the first loud frame");
    double quiet = 0;
    for (int i = 0; i < 4800; ++i) {
        quiet = 0.1;
        processor.processFrame(&quiet);
    }
    const double expected = 0.1 * (1 - (1 - 0.49) * std::exp(-1.0));
    require(std::abs(quiet - expected) < 1e-12, "limiter release has a 100ms time constant");
}

void testFormatsAndInvalidInputs() {
    Processor processor;
    require(!processor.prepare(0, 2), "zero sample rate rejected");
    require(!processor.prepare(48000, 0), "zero channel count rejected");
    require(!processor.prepare(48000, maximumChannels + 1), "excessive channel count rejected");
    require(!processor.prepare(std::numeric_limits<double>::quiet_NaN(), 1), "nonfinite sample rate rejected");
    require(processor.prepare(8000, 1), "reduced-rate route prepares");
    Parameters parameters;
    parameters.enabled = true;
    parameters.bands.fill(std::numeric_limits<double>::infinity());
    parameters.preamp = std::numeric_limits<double>::quiet_NaN();
    processor.setParameters(parameters);
    double frame = 0.25;
    processor.processFrame(&frame);
    require(frame == 0.25, "nonfinite controls sanitize to flat");
    frame = std::numeric_limits<double>::infinity();
    processor.processFrame(&frame);
    require(frame == 0, "nonfinite enabled input does not poison state");
    require(processor.prepare(96000, 2), "sample-rate and channel changes reprepare");
    double changed[] = {0.1, 0.2};
    processor.processFrame(changed);
    require(changed[0] == 0.1 && changed[1] == 0.2, "reprepare starts in clean bypass state");
}

void testLiveToneEditsAndSampleRates() {
    Processor live;
    // Reuse the same processor to exercise actual route/sample-rate changes.
    for (double sampleRate : {8000.0, 16000.0, 22050.0, 44100.0, 48000.0, 96000.0, 384000.0}) {
        require(live.prepare(sampleRate, 2), "live tone edit format prepares");
        Parameters parameters;
        parameters.enabled = true;
        parameters.bands = {-12, 3, 12};
        live.setParameters(parameters);
        Processor reference;
        require(reference.prepare(sampleRate, 2), "reference tone edit format prepares");
        parameters.bands = {12, 3, -12};
        reference.setParameters(parameters);
        const auto editFrame = static_cast<std::size_t>(sampleRate / 2);
        double maximumDifference = 0;
        for (std::size_t frame = 0; frame < static_cast<std::size_t>(sampleRate * 2); ++frame) {
            if (frame == editFrame) live.setParameters(parameters);
            const double input = 0.01 * (std::sin(2 * pi * 40 * frame / sampleRate) +
                std::sin(2 * pi * 1000 * frame / sampleRate) +
                std::sin(2 * pi * sampleRate * 0.4 * frame / sampleRate));
            double actual[] = {input, -input * 0.25};
            double expected[] = {input, -input * 0.25};
            live.processFrame(actual);
            reference.processFrame(expected);
            require(std::isfinite(actual[0]) && std::abs(actual[0]) <= 0.98,
                "live shelf edits remain finite and bounded at every supported route rate");
            if (frame >= sampleRate) {
                maximumDifference = std::max(maximumDifference, std::abs(actual[0] - expected[0]));
                require(std::abs(actual[1] + actual[0] * 0.25) < 1e-10,
                    "live tone edits preserve channel balance");
            }
        }
        require(maximumDifference < 1e-10,
            "changing bass and treble with unchanged middle gain reaches the new response");
    }
}

void testAtomicSnapshots() {
    SharedParameters shared;
    std::atomic<bool> finished{false};
    std::thread writer([&] {
        Parameters parameters;
        parameters.enabled = true;
        for (int update = 0; update < 50000; ++update) {
            const double gain = update % 2 ? -6 : 6;
            parameters.bands.fill(gain);
            parameters.preamp = gain;
            shared.store(parameters);
        }
        finished.store(true);
    });
    std::size_t snapshots = 0;
    while (!finished.load()) {
        Parameters parameters;
        std::uint64_t revision;
        if (!shared.load(parameters, revision)) continue;
        require((revision & 1) == 0, "snapshot revision is committed");
        for (double gain : parameters.bands) {
            require(gain == parameters.preamp, "concurrent writer cannot tear a snapshot");
        }
        ++snapshots;
    }
    writer.join();
    Parameters finalParameters;
    std::uint64_t finalRevision;
    require(shared.load(finalParameters, finalRevision), "final snapshot is readable");
    require(finalParameters.preamp == -6 && finalRevision == 100000, "all updates are published");
    require(snapshots > 0, "reader progresses during edits");
}

void testNoRenderAllocations() {
    SharedParameters shared;
    Processor processor;
    require(processor.prepare(48000, 2), "allocation test prepares");
    Parameters parameters;
    parameters.enabled = true;
    parameters.bands.fill(12);
    shared.store(parameters);
    const auto before = allocationCount.load();
    for (int i = 0; i < 10000; ++i) {
        std::uint64_t revision;
        if (i % 1000 == 0 && shared.load(parameters, revision)) processor.setParameters(parameters);
        double frame[] = {0.1, -0.1};
        processor.processFrame(frame);
    }
    require(allocationCount.load() == before, "parameter snapshots, updates and rendering allocate no memory");
}
} // namespace

void *operator new(std::size_t size) {
    allocationCount.fetch_add(1);
    if (void *result = std::malloc(size ? size : 1)) return result;
    throw std::bad_alloc();
}
void operator delete(void *value) noexcept { std::free(value); }
void operator delete(void *value, std::size_t) noexcept { std::free(value); }
void *operator new[](std::size_t size) { return ::operator new(size); }
void operator delete[](void *value) noexcept { std::free(value); }
void operator delete[](void *value, std::size_t) noexcept { std::free(value); }

int main() {
    testFrequencyResponse();
    testFlatAndDisabled();
    testStereoAndLimiter();
    testGainSmoothingAndRelease();
    testFormatsAndInvalidInputs();
    testLiveToneEditsAndSampleRates();
    testAtomicSnapshots();
    testNoRenderAllocations();
    std::cout << "Equalizer DSP tests passed: bass/middle/treble response and isolation, bypass, channel isolation, "
                 "limiter, smoothing, live tone edits, format changes, atomic snapshots, zero render allocations.\n";
}
