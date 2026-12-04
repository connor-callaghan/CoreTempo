#pragma once

#include <CoreAudio/CoreAudioTypes.h>
#include <stdint.h>

typedef struct TempoAudioFeatures TempoAudioFeatures;

typedef struct {
    float bass;
    float mid;
    float treble;
} TempoAudioFrame;

TempoAudioFeatures *tempo_features_create(double sample_rate);
void tempo_features_destroy(TempoAudioFeatures *features);
double tempo_features_frame_rate(const TempoAudioFeatures *features);

// Push is called only by Core Audio. Read is called only by the analysis queue.
void tempo_features_push(TempoAudioFeatures *features, const AudioBufferList *input);
uint32_t tempo_features_read(TempoAudioFeatures *features, TempoAudioFrame *frames, uint32_t capacity);
