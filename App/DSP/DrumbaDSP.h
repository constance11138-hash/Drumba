#ifndef DRUMBA_DSP_H
#define DRUMBA_DSP_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define DRUMBA_MAX_CHANNELS 16
#define DRUMBA_MAX_SLOTS 4
#define DRUMBA_MAX_LAYERS 4
#define DRUMBA_METER_RING_SIZE 4096

typedef struct DrumbaDSP DrumbaDSP;

typedef struct {
    const float *left;
    const float *right;
    int32_t frameCount;
    double sampleRate;
} DrumbaSampleRef;

typedef struct {
    bool isEnabled;
    bool eqEnabled;
    bool pitchEnabled;
    bool loopEnabled;
    bool reverseEnabled;
    bool oneShotEnabled;

    float trimStart;
    float trimEnd;
    float gainTrimDb;
    float pitchSemitones;
    float offsetMs; // Unipolar delayed trigger: 0.0 (far left) .. 500.0 ms (far right)

    float lowShelfFreq;
    float lowShelfGain;
    bool lowShelfHardCut;

    float peakFreq;
    float peakGain;
    float peakQ;

    float highShelfFreq;
    float highShelfGain;
    bool highShelfHardCut;

    float attackMs;
    float holdMs;
    float decayMs;
    bool isFullDecay;
} DrumbaLayerParams;

typedef struct {
    float gain;
    float pan;
    int32_t chokeGroup;
    int32_t outputBus;
    bool monoRetrigger;
} DrumbaChannelParams;

// Lifecycle
DrumbaDSP *drumba_dsp_create(void);
void drumba_dsp_destroy(DrumbaDSP *dsp);
void drumba_dsp_prepare(DrumbaDSP *dsp, double sampleRate, int32_t maxFrames);
void drumba_dsp_reset(DrumbaDSP *dsp);
double drumba_dsp_sample_rate(const DrumbaDSP *dsp);

// Parameter & Sample Updates (called off the audio thread)
void drumba_dsp_set_channel_params(DrumbaDSP *dsp, int32_t channel, DrumbaChannelParams params);
void drumba_dsp_set_layer_params(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaLayerParams params);
void drumba_dsp_set_layer_sample(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaSampleRef sample);

// Real-Time Safe Commands (lock-free SPSC queue)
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
void drumba_dsp_stop_channel(DrumbaDSP *dsp, int32_t channel);
void drumba_dsp_stop_layer(DrumbaDSP *dsp, int32_t channel, int32_t layer);
void drumba_dsp_stop_all(DrumbaDSP *dsp);

// Audio Rendering (real-time thread, zero allocations, zero locks)
void drumba_dsp_render_stereo(DrumbaDSP *dsp, float *outLeft, float *outRight, int32_t frameCount);
void drumba_dsp_render_multibus(
    DrumbaDSP *dsp,
    float **busLeft,
    float **busRight,
    int32_t busCount,
    int32_t frameCount
);

// Lock-Free Metering & Performance Telemetry
void drumba_dsp_set_meter_channel(DrumbaDSP *dsp, int32_t channel);
float drumba_dsp_read_meter_level(const DrumbaDSP *dsp);
void drumba_dsp_read_meter_stereo(const DrumbaDSP *dsp, float *outLeft, float *outRight);
void drumba_dsp_read_channel_meters(const DrumbaDSP *dsp, float *outLevels, int32_t count);
int32_t drumba_dsp_read_meter_ring(const DrumbaDSP *dsp, float *dest, int32_t count);
float drumba_dsp_read_dsp_load(const DrumbaDSP *dsp);
uint64_t drumba_dsp_render_epoch(const DrumbaDSP *dsp);

#ifdef __cplusplus
}
#endif

#endif // DRUMBA_DSP_H