#include "AudioFeatures.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>

enum { max_channels = 2, frame_capacity = 512, frames_per_second = 100 };

struct TempoAudioFeatures {
    double frame_rate;
    uint32_t frame_size;
    uint32_t samples;
    float bass_coefficient;
    float mid_coefficient;
    float energy_coefficient;
    float bass_filter[max_channels];
    float mid_filter[max_channels];
    TempoAudioFrame smoothed_power;
    TempoAudioFrame energy;

    _Atomic uint32_t write_index;
    _Atomic uint32_t read_index;
    TempoAudioFrame frames[frame_capacity];
};

TempoAudioFeatures *tempo_features_create(double sample_rate) {
    if (!isfinite(sample_rate) || sample_rate < 8000 || sample_rate > 768000) {
        return NULL;
    }

    TempoAudioFeatures *features = calloc(1, sizeof(*features));
    if (features != NULL) {
        features->frame_size = (uint32_t)round(sample_rate / frames_per_second);
        features->frame_rate = sample_rate / features->frame_size;
        features->bass_coefficient = (float)(1 - exp(-2 * M_PI * 160 / sample_rate));
        features->mid_coefficient = (float)(1 - exp(-2 * M_PI * 2500 / sample_rate));
        features->energy_coefficient = (float)(1 - exp(-2 * M_PI * 20 / sample_rate));
        atomic_init(&features->write_index, 0);
        atomic_init(&features->read_index, 0);
    }
    return features;
}

void tempo_features_destroy(TempoAudioFeatures *features) {
    free(features);
}

double tempo_features_frame_rate(const TempoAudioFeatures *features) {
    return features->frame_rate;
}

void tempo_features_push(TempoAudioFeatures *features, const AudioBufferList *input) {
    const float *channels[max_channels];
    uint32_t strides[max_channels];
    uint32_t channel_count = 0;
    uint32_t sample_count = UINT32_MAX;

    for (uint32_t index = 0; index < input->mNumberBuffers && channel_count < max_channels; ++index) {
        AudioBuffer buffer = input->mBuffers[index];
        if (buffer.mData == NULL || buffer.mNumberChannels == 0 || buffer.mDataByteSize == 0) {
            continue;
        }
        uint32_t count = buffer.mDataByteSize / sizeof(float) / buffer.mNumberChannels;
        if (count < sample_count) {
            sample_count = count;
        }
        for (uint32_t channel = 0; channel < buffer.mNumberChannels && channel_count < max_channels; ++channel) {
            channels[channel_count] = (const float *)buffer.mData + channel;
            strides[channel_count] = buffer.mNumberChannels;
            ++channel_count;
        }
    }

    if (channel_count == 0) {
        return;
    }

    uint32_t write = atomic_load_explicit(&features->write_index, memory_order_relaxed);
    uint32_t read = atomic_load_explicit(&features->read_index, memory_order_acquire);
    float scale = 1.0f / (features->frame_size * channel_count);

    for (uint32_t sample = 0; sample < sample_count; ++sample) {
        TempoAudioFrame power = {0};
        for (uint32_t channel = 0; channel < channel_count; ++channel) {
            float value = channels[channel][sample * strides[channel]];
            float bass = features->bass_filter[channel];
            float bass_and_mid = features->mid_filter[channel];
            bass += features->bass_coefficient * (value - bass);
            bass_and_mid += features->mid_coefficient * (value - bass_and_mid);
            features->bass_filter[channel] = bass;
            features->mid_filter[channel] = bass_and_mid;

            float mid = bass_and_mid - bass;
            float treble = value - bass_and_mid;
            power.bass += bass * bass;
            power.mid += mid * mid;
            power.treble += treble * treble;
        }

        // Smooth the power before downsampling so sustained pitches don't create false attacks.
        float coefficient = features->energy_coefficient;
        features->smoothed_power.bass += coefficient * (power.bass - features->smoothed_power.bass);
        features->smoothed_power.mid += coefficient * (power.mid - features->smoothed_power.mid);
        features->smoothed_power.treble += coefficient * (power.treble - features->smoothed_power.treble);
        features->energy.bass += features->smoothed_power.bass;
        features->energy.mid += features->smoothed_power.mid;
        features->energy.treble += features->smoothed_power.treble;

        if (++features->samples == features->frame_size) {
            if (write - read < frame_capacity) {
                features->frames[write % frame_capacity] = (TempoAudioFrame){
                    features->energy.bass * scale,
                    features->energy.mid * scale,
                    features->energy.treble * scale,
                };
                ++write;
            }
            if (features->energy.bass + features->energy.mid + features->energy.treble < 1e-16f) {
                for (uint32_t channel = 0; channel < max_channels; ++channel) {
                    features->bass_filter[channel] = 0;
                    features->mid_filter[channel] = 0;
                }
                features->smoothed_power = (TempoAudioFrame){0};
            }
            features->energy = (TempoAudioFrame){0};
            features->samples = 0;
        }
    }
    atomic_store_explicit(&features->write_index, write, memory_order_release);
}

uint32_t tempo_features_read(TempoAudioFeatures *features, TempoAudioFrame *frames, uint32_t capacity) {
    uint32_t write = atomic_load_explicit(&features->write_index, memory_order_acquire);
    uint32_t read = atomic_load_explicit(&features->read_index, memory_order_relaxed);
    uint32_t count = write - read;
    if (count > capacity) {
        count = capacity;
    }

    for (uint32_t index = 0; index < count; ++index) {
        frames[index] = features->frames[(read + index) % frame_capacity];
    }
    atomic_store_explicit(&features->read_index, read + count, memory_order_release);
    return count;
}
