#ifndef DRUMBA_DSP_H
#define DRUMBA_DSP_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DRUMBA_MAX_CHANNELS 16
#define DRUMBA_MAX_SLOTS    4
#define DRUMBA_MAX_LAYERS   4

typedef struct DrumbaDSP DrumbaDSP;

typedef struct {
    const float *left;
    const float *right; // NULL for mono buffers
    int32_t frameCount;
    double sampleRate;
} DrumbaSampleRef;

typedef struct {
    bool isEnabled;
    bool eqEnabled;
    bool pitchEnabled;
    bool loopEnabled;
    bool reverseEnabled;
    bool invertPolarity;
    bool oneShotEnabled;

    float trimStart;
    float trimEnd;
    float loopStart;      // Normalized 0..1, clamped inside [trimStart, loopEnd)
    float loopEnd;        // Normalized 0..1, clamped inside (loopStart, trimEnd]
    float gainTrimDb;
    float pan;            // Per-layer pan: -1.0 (L) .. 0.0 (C) .. +1.0 (R)
    float pitchSemitones;
    float offsetMs;       // Unipolar delayed trigger: 0..500 ms

    float lowShelfFreq;
    float lowShelfGain;
    float lowShelfQ;      // Shelf Q: 0.35..2.0 (0.71 flat Butterworth)
    bool lowShelfHardCut;

    float peakFreq;
    float peakGain;
    float peakQ;          // Peak Q: 0.3..4.0

    float highShelfFreq;
    float highShelfGain;
    float highShelfQ;     // Shelf Q: 0.35..2.0 (0.71 flat Butterworth)
    bool highShelfHardCut;

    float attackMs;
    float holdMs;
    float decayMs;
    bool isFullDecay;
} DrumbaLayerParams;

typedef struct {
    float gain;           // Post-FX / Mixer fader gain (with Channel Mute/Solo applied)
    float allGainDb;      // Pre-FX ALL Gain trim (-24..+12 dB)
    float pan;            // ALL Pan (-1.0..+1.0)
    int32_t chokeGroup;   // 0 = none, 1..4 = group
    int32_t outputBus;    // 0..15 (AUv3 multi-out ready)
    bool monoRetrigger;
    bool allInvertPolarity;

    // Non-destructive ALL AHD envelope (gates summed L1-L4 bus)
    float allAttackMs;
    float allHoldMs;
    float allDecayMs;
    bool allIsFullDecay;

    // Independent ALL 3-Band Pre-EQ (5th EQ per channel, summed bus)
    bool allEqEnabled;
    float allLowShelfFreq;
    float allLowShelfGain;
    float allLowShelfQ;
    bool allLowShelfHardCut;
    float allPeakFreq;
    float allPeakGain;
    float allPeakQ;
    float allHighShelfFreq;
    float allHighShelfGain;
    float allHighShelfQ;
    bool allHighShelfHardCut;
} DrumbaChannelParams;

DrumbaDSP *drumba_dsp_create(void);
void drumba_dsp_destroy(DrumbaDSP *dsp);

void drumba_dsp_prepare(DrumbaDSP *dsp, double sampleRate, int32_t maxFrames);
double drumba_dsp_sample_rate(const DrumbaDSP *dsp);
uint64_t drumba_dsp_render_epoch(const DrumbaDSP *dsp);

void drumba_dsp_set_channel_params(DrumbaDSP *dsp, int32_t channel, DrumbaChannelParams params);
void drumba_dsp_set_layer_params(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaLayerParams params);
void drumba_dsp_set_layer_sample(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaSampleRef sample);

void drumba_dsp_trigger_layers(
    DrumbaDSP *dsp,
    int32_t channel,
    int32_t slot,
    uint32_t layerMask,
    float velocityGain,
    int32_t sampleOffset,
    bool applyChoke,
    bool monoRetrigger
);

void drumba_dsp_release_channel(DrumbaDSP *dsp, int32_t channel, int32_t sampleOffset);
void drumba_dsp_stop_layer(DrumbaDSP *dsp, int32_t channel, int32_t layer);
void drumba_dsp_stop_channel(DrumbaDSP *dsp, int32_t channel);
void drumba_dsp_stop_all(DrumbaDSP *dsp);

void drumba_dsp_render_stereo(DrumbaDSP *dsp, float *outL, float *outR, int32_t frameCount);

void drumba_dsp_set_meter_channel(DrumbaDSP *dsp, int32_t channel);
void drumba_dsp_read_meter_stereo(const DrumbaDSP *dsp, float *outL, float *outR);
void drumba_dsp_read_master_meter_stereo(const DrumbaDSP *dsp, float *outL, float *outR);
void drumba_dsp_read_channel_meters(const DrumbaDSP *dsp, float *outLevels, int32_t count);
int32_t drumba_dsp_read_meter_ring(const DrumbaDSP *dsp, float *dst, int32_t count);
float drumba_dsp_read_dsp_load(const DrumbaDSP *dsp);

#ifdef __cplusplus
}
#endif

#endif // DRUMBA_DSP_H