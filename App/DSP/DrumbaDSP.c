#include "DrumbaDSP.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdatomic.h>
#include <mach/mach_time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#ifndef M_PI_2
#define M_PI_2 1.57079632679489661923
#endif

#define DRUMBA_CMD_QUEUE_SIZE    256
#define DRUMBA_CMD_QUEUE_MASK    (DRUMBA_CMD_QUEUE_SIZE - 1)
#define DRUMBA_RING_SIZE         2048
#define DRUMBA_RING_MASK         (DRUMBA_RING_SIZE - 1)
#define DRUMBA_VOICES_PER_LAYER  2
#define DRUMBA_GATE_RELEASE_SEC  0.003
#define DRUMBA_MIN_LOOP_SAMPLES  64.0
#define DRUMBA_MAX_DECAY_MS      600000.0f

typedef struct {
    float b0, b1, b2;
    float a1, a2;
    bool active;
} BiquadCoeffs;

typedef struct {
    float z1, z2;
} BiquadState;

typedef struct {
    BiquadCoeffs low;
    BiquadCoeffs peak;
    BiquadCoeffs high;
    bool anyActive;
} ThreeBandCoeffs;

typedef struct {
    BiquadState lowL, lowR;
    BiquadState peakL, peakR;
    BiquadState highL, highR;
} ThreeBandState;

typedef enum {
    CMD_TRIGGER = 1,
    CMD_STOP_LAYER = 2,
    CMD_STOP_CHANNEL = 3,
    CMD_STOP_ALL = 4,
    CMD_RELEASE_CHANNEL = 5
} CommandType;

typedef struct {
    uint8_t type;
    int8_t channel;
    int8_t slot;
    int8_t layer;
    uint32_t layerMask;
    float velocityGain;
    int32_t sampleOffset;
    bool applyChoke;
    bool monoRetrigger;
} DSPCommand;

typedef struct {
    bool active;
    int32_t slot;
    int32_t layer;
    int32_t delaySamples;
    double readPos;
    double startFrame;
    double endFrame;
    double loopStartFrame;
    double loopEndFrame;
    double rate;
    float velocityGain;
    double envElapsed;
    double attackSamples;
    double holdSamples;
    double decaySamples;
    bool isFullDecay;
    bool oneShotEnabled;
    bool loopEnabled;
    bool reverseEnabled;
    bool releaseTriggered;
    int32_t releaseDelaySamples;
    double releaseElapsed;
    double releaseSamples;
    ThreeBandState eqState;
} Voice;

typedef struct {
    bool active;
    int32_t delaySamples;
    double elapsed;
    double attackSamples;
    double holdSamples;
    double decaySamples;
    bool isFullDecay;
} ChannelEnvelope;

struct DrumbaDSP {
    double sampleRate;
    double invSampleRate;
    int32_t maxFrames;
    mach_timebase_info_data_t timebase;

    _Atomic uint64_t renderEpoch;
    _Atomic int32_t meterChannel;
    int32_t lastMeterChannel;
    _Atomic float meterL;
    _Atomic float meterR;
    _Atomic float masterMeterL;
    _Atomic float masterMeterR;
    _Atomic float channelMeters[DRUMBA_MAX_CHANNELS];
    _Atomic float dspLoad;

    // Lock-free SPSC command ring
    DSPCommand cmdQueue[DRUMBA_CMD_QUEUE_SIZE];
    _Atomic uint32_t cmdWrite;
    _Atomic uint32_t cmdRead;

    // Lock-free mono ring buffer for FFT Pre-EQ spectrum
    float meterRing[DRUMBA_RING_SIZE];
    _Atomic uint32_t ringWrite;

    // Channel & Layer state
    DrumbaChannelParams chParams[DRUMBA_MAX_CHANNELS];
    ThreeBandCoeffs chAllEqCoeffs[DRUMBA_MAX_CHANNELS];
    ThreeBandState chAllEqState[DRUMBA_MAX_CHANNELS];
    ChannelEnvelope chAllEnv[DRUMBA_MAX_CHANNELS];

    DrumbaLayerParams layerParams[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    DrumbaSampleRef layerSamples[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    ThreeBandCoeffs layerEqCoeffs[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];

    Voice voices[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_LAYERS][DRUMBA_VOICES_PER_LAYER];
    uint8_t voiceCursor[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_LAYERS];
};

// MARK: - Math, Bounds & RBJ Biquad Helpers

static inline float clampf_val(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline float db_to_lin(float db) {
    return powf(10.0f, db * 0.05f);
}

static inline void stereo_balance_gains(float pan, float *outL, float *outR) {
    float p = clampf_val(pan, -1.0f, 1.0f);
    if (p <= 0.0f) {
        *outL = 1.0f;
        *outR = cosf((-p) * (float)M_PI_2);
    } else {
        *outL = cosf(p * (float)M_PI_2);
        *outR = 1.0f;
    }
}

static inline void compute_clamped_region_bounds(
    const DrumbaLayerParams *lp,
    bool reverseEnabled,
    int32_t frameCount,
    double *outStartF,
    double *outEndF,
    double *outLoopInF,
    double *outLoopOutF
) {
    double fc = (double)(frameCount > 2 ? frameCount : 2);
    double trimS = (double)clampf_val(lp->trimStart, 0.0f, 0.98f);
    double trimE = (double)clampf_val(lp->trimEnd, 0.02f, 1.0f);
    double loopS = (double)clampf_val(lp->loopStart, 0.0f, 1.0f);
    double loopE = (double)clampf_val(lp->loopEnd, 0.0f, 1.0f);

    double startF;
    double endF;
    double loopInF;
    double loopOutF;

    if (reverseEnabled) {
        // Screen left-to-right [0..1] maps to reversed buffer [fc..0] so START/END/LOOP stay locked to the reversed waveform
        startF = (1.0 - trimE) * fc;
        endF = (1.0 - trimS) * fc;
        loopInF = (1.0 - loopE) * fc;
        loopOutF = (1.0 - loopS) * fc;
    } else {
        startF = trimS * fc;
        endF = trimE * fc;
        loopInF = loopS * fc;
        loopOutF = loopE * fc;
    }

    if (startF < 0.0) startF = 0.0;
    if (endF > fc) endF = fc;
    if (endF <= startF + 2.0) {
        endF = fmin(fc, startF + 2.0);
        if (endF <= startF + 2.0) {
            startF = 0.0;
            endF = fc;
        }
    }

    if (loopInF < startF) loopInF = startF;
    if (loopOutF > endF) loopOutF = endF;

    double span = endF - startF;
    double minLoop = fmin(DRUMBA_MIN_LOOP_SAMPLES, fmax(2.0, span));
    if (loopOutF - loopInF < minLoop) {
        loopOutF = loopInF + minLoop;
        if (loopOutF > endF) {
            loopOutF = endF;
            loopInF = fmax(startF, loopOutF - minLoop);
        }
    }

    *outStartF = startF;
    *outEndF = endF;
    *outLoopInF = loopInF;
    *outLoopOutF = loopOutF;
}

static inline float process_biquad(const BiquadCoeffs *c, BiquadState *s, float x) {
    if (!c->active) return x;
    float y = c->b0 * x + s->z1;
    s->z1 = c->b1 * x - c->a1 * y + s->z2;
    s->z2 = c->b2 * x - c->a2 * y;
    return y;
}

static void reset_three_band_state(ThreeBandState *st) {
    memset(st, 0, sizeof(ThreeBandState));
}

static void compute_low_band(BiquadCoeffs *out, double sr, float freq, float gainDb, float qVal, bool hardCut) {
    double f = (double)clampf_val(freq, 20.0f, (float)(sr * 0.45));
    double w0 = 2.0 * M_PI * f / sr;
    double cosw = cos(w0);
    double sinw = sin(w0);

    if (hardCut) {
        // 12 dB/oct Butterworth HPF (fixed Q = 0.7071)
        double alpha = sinw / (2.0 * 0.7071067811865476);
        double a0 = 1.0 + alpha;
        out->b0 = (float)(((1.0 + cosw) * 0.5) / a0);
        out->b1 = (float)((-(1.0 + cosw)) / a0);
        out->b2 = (float)(((1.0 + cosw) * 0.5) / a0);
        out->a1 = (float)((-2.0 * cosw) / a0);
        out->a2 = (float)((1.0 - alpha) / a0);
        out->active = true;
        return;
    }

    if (fabsf(gainDb) < 0.05f) {
        out->active = false;
        return;
    }

    // RBJ Low Shelf with Q (0.35..2.0; 0.7071 = flat Butterworth shoulder)
    double A = pow(10.0, (double)gainDb / 40.0);
    double q = (double)clampf_val(qVal, 0.35f, 2.0f);
    double alpha = sinw / (2.0 * q);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;

    double b0 = A * ((A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha);
    double b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw);
    double b2 = A * ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha);
    double a0 = (A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha;
    double a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw);
    double a2 = (A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha;

    out->b0 = (float)(b0 / a0);
    out->b1 = (float)(b1 / a0);
    out->b2 = (float)(b2 / a0);
    out->a1 = (float)(a1 / a0);
    out->a2 = (float)(a2 / a0);
    out->active = true;
}

static void compute_peak_band(BiquadCoeffs *out, double sr, float freq, float gainDb, float qVal) {
    if (fabsf(gainDb) < 0.05f) {
        out->active = false;
        return;
    }
    double f = (double)clampf_val(freq, 20.0f, (float)(sr * 0.45));
    double q = (double)clampf_val(qVal, 0.3f, 4.0f);
    double A = pow(10.0, (double)gainDb / 40.0);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw = cos(w0);
    double sinw = sin(w0);
    double alpha = sinw / (2.0 * q);

    double b0 = 1.0 + alpha * A;
    double b1 = -2.0 * cosw;
    double b2 = 1.0 - alpha * A;
    double a0 = 1.0 + alpha / A;
    double a1 = -2.0 * cosw;
    double a2 = 1.0 - alpha / A;

    out->b0 = (float)(b0 / a0);
    out->b1 = (float)(b1 / a0);
    out->b2 = (float)(b2 / a0);
    out->a1 = (float)(a1 / a0);
    out->a2 = (float)(a2 / a0);
    out->active = true;
}

static void compute_high_band(BiquadCoeffs *out, double sr, float freq, float gainDb, float qVal, bool hardCut) {
    double f = (double)clampf_val(freq, 40.0f, (float)(sr * 0.45));
    double w0 = 2.0 * M_PI * f / sr;
    double cosw = cos(w0);
    double sinw = sin(w0);

    if (hardCut) {
        // 12 dB/oct Butterworth LPF (fixed Q = 0.7071)
        double alpha = sinw / (2.0 * 0.7071067811865476);
        double a0 = 1.0 + alpha;
        out->b0 = (float)(((1.0 - cosw) * 0.5) / a0);
        out->b1 = (float)((1.0 - cosw) / a0);
        out->b2 = (float)(((1.0 - cosw) * 0.5) / a0);
        out->a1 = (float)((-2.0 * cosw) / a0);
        out->a2 = (float)((1.0 - alpha) / a0);
        out->active = true;
        return;
    }

    if (fabsf(gainDb) < 0.05f) {
        out->active = false;
        return;
    }

    // RBJ High Shelf with Q (0.35..2.0; 0.7071 = flat Butterworth shoulder)
    double A = pow(10.0, (double)gainDb / 40.0);
    double q = (double)clampf_val(qVal, 0.35f, 2.0f);
    double alpha = sinw / (2.0 * q);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;

    double b0 = A * ((A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha);
    double b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw);
    double b2 = A * ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha);
    double a0 = (A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha;
    double a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw);
    double a2 = (A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha;

    out->b0 = (float)(b0 / a0);
    out->b1 = (float)(b1 / a0);
    out->b2 = (float)(b2 / a0);
    out->a1 = (float)(a1 / a0);
    out->a2 = (float)(a2 / a0);
    out->active = true;
}

static void update_three_band_coeffs(
    ThreeBandCoeffs *dst,
    double sr,
    bool eqEnabled,
    float lowFreq, float lowGain, float lowQ, bool lowCut,
    float peakFreq, float peakGain, float peakQ,
    float highFreq, float highGain, float highQ, bool highCut
) {
    if (!eqEnabled || sr <= 1000.0) {
        dst->low.active = false;
        dst->peak.active = false;
        dst->high.active = false;
        dst->anyActive = false;
        return;
    }
    compute_low_band(&dst->low, sr, lowFreq, lowGain, lowQ, lowCut);
    compute_peak_band(&dst->peak, sr, peakFreq, peakGain, peakQ);
    compute_high_band(&dst->high, sr, highFreq, highGain, highQ, highCut);
    dst->anyActive = dst->low.active || dst->peak.active || dst->high.active;
}

// MARK: - Lifecycle

DrumbaDSP *drumba_dsp_create(void) {
    DrumbaDSP *dsp = (DrumbaDSP *)calloc(1, sizeof(DrumbaDSP));
    if (!dsp) return NULL;
    dsp->sampleRate = 44100.0;
    dsp->invSampleRate = 1.0 / 44100.0;
    dsp->maxFrames = 1024;
    mach_timebase_info(&dsp->timebase);

    for (int ch = 0; ch < DRUMBA_MAX_CHANNELS; ++ch) {
        dsp->chParams[ch].gain = 1.0f;
        dsp->chParams[ch].allIsFullDecay = true;
        dsp->chParams[ch].allLowShelfFreq = 80.0f;
        dsp->chParams[ch].allLowShelfQ = 0.71f;
        dsp->chParams[ch].allPeakFreq = 1200.0f;
        dsp->chParams[ch].allPeakQ = 1.2f;
        dsp->chParams[ch].allHighShelfFreq = 8500.0f;
        dsp->chParams[ch].allHighShelfQ = 0.71f;

        for (int s = 0; s < DRUMBA_MAX_SLOTS; ++s) {
            for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
                DrumbaLayerParams *lp = &dsp->layerParams[ch][s][l];
                lp->trimEnd = 1.0f;
                lp->loopStart = 0.0f;
                lp->loopEnd = 1.0f;
                lp->oneShotEnabled = true;
                lp->isFullDecay = true;
                lp->lowShelfFreq = 80.0f;
                lp->lowShelfQ = 0.71f;
                lp->peakFreq = 1200.0f;
                lp->peakQ = 1.2f;
                lp->highShelfFreq = 8500.0f;
                lp->highShelfQ = 0.71f;
            }
        }
    }
    return dsp;
}

void drumba_dsp_destroy(DrumbaDSP *dsp) {
    if (dsp) free(dsp);
}

void drumba_dsp_prepare(DrumbaDSP *dsp, double sampleRate, int32_t maxFrames) {
    if (!dsp) return;
    dsp->sampleRate = (sampleRate >= 8000.0 && sampleRate <= 384000.0) ? sampleRate : 44100.0;
    dsp->invSampleRate = 1.0 / dsp->sampleRate;
    dsp->maxFrames = maxFrames > 0 ? maxFrames : 1024;

    for (int ch = 0; ch < DRUMBA_MAX_CHANNELS; ++ch) {
        const DrumbaChannelParams *cp = &dsp->chParams[ch];
        update_three_band_coeffs(
            &dsp->chAllEqCoeffs[ch], dsp->sampleRate, cp->allEqEnabled,
            cp->allLowShelfFreq, cp->allLowShelfGain, cp->allLowShelfQ, cp->allLowShelfHardCut,
            cp->allPeakFreq, cp->allPeakGain, cp->allPeakQ,
            cp->allHighShelfFreq, cp->allHighShelfGain, cp->allHighShelfQ, cp->allHighShelfHardCut
        );
        reset_three_band_state(&dsp->chAllEqState[ch]);

        for (int s = 0; s < DRUMBA_MAX_SLOTS; ++s) {
            for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
                const DrumbaLayerParams *lp = &dsp->layerParams[ch][s][l];
                update_three_band_coeffs(
                    &dsp->layerEqCoeffs[ch][s][l], dsp->sampleRate, lp->eqEnabled,
                    lp->lowShelfFreq, lp->lowShelfGain, lp->lowShelfQ, lp->lowShelfHardCut,
                    lp->peakFreq, lp->peakGain, lp->peakQ,
                    lp->highShelfFreq, lp->highShelfGain, lp->highShelfQ, lp->highShelfHardCut
                );
            }
        }
    }
}

double drumba_dsp_sample_rate(const DrumbaDSP *dsp) {
    return dsp ? dsp->sampleRate : 44100.0;
}

uint64_t drumba_dsp_render_epoch(const DrumbaDSP *dsp) {
    return dsp ? atomic_load_explicit(&dsp->renderEpoch, memory_order_acquire) : 0;
}

// MARK: - Parameter & Sample Setters

void drumba_dsp_set_channel_params(DrumbaDSP *dsp, int32_t channel, DrumbaChannelParams params) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    dsp->chParams[channel] = params;
    update_three_band_coeffs(
        &dsp->chAllEqCoeffs[channel], dsp->sampleRate, params.allEqEnabled,
        params.allLowShelfFreq, params.allLowShelfGain, params.allLowShelfQ, params.allLowShelfHardCut,
        params.allPeakFreq, params.allPeakGain, params.allPeakQ,
        params.allHighShelfFreq, params.allHighShelfGain, params.allHighShelfQ, params.allHighShelfHardCut
    );
}

void drumba_dsp_set_layer_params(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaLayerParams params) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slot < 0 || slot >= DRUMBA_MAX_SLOTS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;
    dsp->layerParams[channel][slot][layer] = params;
    update_three_band_coeffs(
        &dsp->layerEqCoeffs[channel][slot][layer], dsp->sampleRate, params.eqEnabled,
        params.lowShelfFreq, params.lowShelfGain, params.lowShelfQ, params.lowShelfHardCut,
        params.peakFreq, params.peakGain, params.peakQ,
        params.highShelfFreq, params.highShelfGain, params.highShelfQ, params.highShelfHardCut
    );
}

void drumba_dsp_set_layer_sample(DrumbaDSP *dsp, int32_t channel, int32_t slot, int32_t layer, DrumbaSampleRef sample) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slot < 0 || slot >= DRUMBA_MAX_SLOTS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;
    dsp->layerSamples[channel][slot][layer] = sample;
}

// MARK: - Lock-Free Command Queue

static void push_command(DrumbaDSP *dsp, DSPCommand cmd) {
    uint32_t w = atomic_load_explicit(&dsp->cmdWrite, memory_order_relaxed);
    uint32_t next = (w + 1) & DRUMBA_CMD_QUEUE_MASK;
    if (next == atomic_load_explicit(&dsp->cmdRead, memory_order_acquire)) {
        return; // Queue full; drop safely without blocking
    }
    dsp->cmdQueue[w] = cmd;
    atomic_store_explicit(&dsp->cmdWrite, next, memory_order_release);
}

void drumba_dsp_trigger_layers(
    DrumbaDSP *dsp,
    int32_t channel,
    int32_t slot,
    uint32_t layerMask,
    float velocityGain,
    int32_t sampleOffset,
    bool applyChoke,
    bool monoRetrigger
) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slot < 0 || slot >= DRUMBA_MAX_SLOTS || layerMask == 0) return;

    DSPCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_TRIGGER;
    cmd.channel = (int8_t)channel;
    cmd.slot = (int8_t)slot;
    cmd.layerMask = layerMask;
    cmd.velocityGain = velocityGain;
    cmd.sampleOffset = sampleOffset > 0 ? sampleOffset : 0;
    cmd.applyChoke = applyChoke;
    cmd.monoRetrigger = monoRetrigger;
    push_command(dsp, cmd);
}

void drumba_dsp_release_channel(DrumbaDSP *dsp, int32_t channel, int32_t sampleOffset) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    DSPCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_RELEASE_CHANNEL;
    cmd.channel = (int8_t)channel;
    cmd.sampleOffset = sampleOffset > 0 ? sampleOffset : 0;
    push_command(dsp, cmd);
}

void drumba_dsp_stop_layer(DrumbaDSP *dsp, int32_t channel, int32_t layer) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;
    DSPCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_LAYER;
    cmd.channel = (int8_t)channel;
    cmd.layer = (int8_t)layer;
    push_command(dsp, cmd);
}

void drumba_dsp_stop_channel(DrumbaDSP *dsp, int32_t channel) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    DSPCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_CHANNEL;
    cmd.channel = (int8_t)channel;
    push_command(dsp, cmd);
}

void drumba_dsp_stop_all(DrumbaDSP *dsp) {
    if (!dsp) return;
    DSPCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_ALL;
    push_command(dsp, cmd);
}

// MARK: - Internal Voice Control (Audio Thread Only)

static void stop_channel_voices(DrumbaDSP *dsp, int32_t ch) {
    for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
        for (int v = 0; v < DRUMBA_VOICES_PER_LAYER; ++v) {
            dsp->voices[ch][l][v].active = false;
        }
    }
    dsp->chAllEnv[ch].active = false;
}

static void release_channel_gated_voices(DrumbaDSP *dsp, int32_t ch, int32_t sampleOffset) {
    double fadeSamples = fmax(1.0, DRUMBA_GATE_RELEASE_SEC * dsp->sampleRate);
    int32_t safeOffset = sampleOffset > 0 ? sampleOffset : 0;

    for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
        for (int vi = 0; vi < DRUMBA_VOICES_PER_LAYER; ++vi) {
            Voice *v = &dsp->voices[ch][l][vi];
            if (!v->active) continue;
            // Only Gate / Gated-Loop voices respond to pad lift or MIDI Note-Off
            if (v->oneShotEnabled && !v->loopEnabled) continue;
            if (!v->releaseTriggered) {
                v->releaseTriggered = true;
                v->releaseDelaySamples = safeOffset;
                v->releaseElapsed = 0.0;
                v->releaseSamples = fadeSamples;
            }
        }
    }
}

static void process_commands(DrumbaDSP *dsp) {
    uint32_t r = atomic_load_explicit(&dsp->cmdRead, memory_order_relaxed);
    uint32_t w = atomic_load_explicit(&dsp->cmdWrite, memory_order_acquire);

    while (r != w) {
        DSPCommand cmd = dsp->cmdQueue[r];
        r = (r + 1) & DRUMBA_CMD_QUEUE_MASK;

        if (cmd.type == CMD_STOP_ALL) {
            for (int ch = 0; ch < DRUMBA_MAX_CHANNELS; ++ch) {
                stop_channel_voices(dsp, ch);
            }
        } else if (cmd.type == CMD_STOP_CHANNEL) {
            stop_channel_voices(dsp, cmd.channel);
        } else if (cmd.type == CMD_RELEASE_CHANNEL) {
            release_channel_gated_voices(dsp, cmd.channel, cmd.sampleOffset);
        } else if (cmd.type == CMD_STOP_LAYER) {
            for (int v = 0; v < DRUMBA_VOICES_PER_LAYER; ++v) {
                dsp->voices[cmd.channel][cmd.layer][v].active = false;
            }
        } else if (cmd.type == CMD_TRIGGER) {
            int32_t ch = cmd.channel;
            int32_t slot = cmd.slot;

            // Choke group handling
            int32_t choke = dsp->chParams[ch].chokeGroup;
            if (cmd.applyChoke && choke > 0) {
                for (int other = 0; other < DRUMBA_MAX_CHANNELS; ++other) {
                    if (other != ch && dsp->chParams[other].chokeGroup == choke) {
                        stop_channel_voices(dsp, other);
                    }
                }
            }

            if (cmd.monoRetrigger) {
                stop_channel_voices(dsp, ch);
            }

            // Trigger non-destructive ALL AHD envelope for this channel
            const DrumbaChannelParams *cp = &dsp->chParams[ch];
            ChannelEnvelope *ce = &dsp->chAllEnv[ch];
            ce->active = true;
            ce->delaySamples = cmd.sampleOffset;
            ce->elapsed = 0.0;
            ce->attackSamples = (double)clampf_val(cp->allAttackMs, 0.0f, 5000.0f) * 0.001 * dsp->sampleRate;
            ce->holdSamples = (double)clampf_val(cp->allHoldMs, 0.0f, 30000.0f) * 0.001 * dsp->sampleRate;
            ce->decaySamples = (double)clampf_val(cp->allDecayMs, 5.0f, DRUMBA_MAX_DECAY_MS) * 0.001 * dsp->sampleRate;
            ce->isFullDecay = cp->allIsFullDecay;

            for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
                if ((cmd.layerMask & (1u << (uint32_t)l)) == 0) continue;
                const DrumbaLayerParams *lp = &dsp->layerParams[ch][slot][l];
                const DrumbaSampleRef *sr = &dsp->layerSamples[ch][slot][l];
                if (!lp->isEnabled || !sr->left || sr->frameCount <= 0) continue;

                uint8_t idx = dsp->voiceCursor[ch][l];
                dsp->voiceCursor[ch][l] = (uint8_t)((idx + 1) % DRUMBA_VOICES_PER_LAYER);
                Voice *v = &dsp->voices[ch][l][idx];

                double startF = 0.0, endF = 0.0, loopInF = 0.0, loopOutF = 0.0;
                compute_clamped_region_bounds(lp, lp->reverseEnabled, sr->frameCount, &startF, &endF, &loopInF, &loopOutF);

                double pitchRatio = lp->pitchEnabled ? pow(2.0, (double)lp->pitchSemitones / 12.0) : 1.0;
                double rate = (sr->sampleRate / dsp->sampleRate) * pitchRatio;
                if (rate < 0.05) rate = 0.05;

                int32_t offsetSamples = (int32_t)llround((double)clampf_val(lp->offsetMs, 0.0f, 500.0f) * 0.001 * dsp->sampleRate);

                v->active = true;
                v->slot = slot;
                v->layer = l;
                v->delaySamples = cmd.sampleOffset + offsetSamples;
                v->startFrame = startF;
                v->endFrame = endF;
                v->loopStartFrame = loopInF;
                v->loopEndFrame = loopOutF;
                v->readPos = lp->reverseEnabled ? fmax(startF, endF - 1.0) : startF;
                v->rate = rate;
                v->velocityGain = cmd.velocityGain;
                v->envElapsed = 0.0;
                v->attackSamples = (double)clampf_val(lp->attackMs, 0.0f, 500.0f) * 0.001 * dsp->sampleRate;
                v->holdSamples = (double)clampf_val(lp->holdMs, 0.0f, 60000.0f) * 0.001 * dsp->sampleRate;
                v->decaySamples = (double)clampf_val(lp->decayMs, 5.0f, DRUMBA_MAX_DECAY_MS) * 0.001 * dsp->sampleRate;
                v->isFullDecay = lp->isFullDecay;
                v->loopEnabled = lp->loopEnabled;
                v->oneShotEnabled = lp->loopEnabled ? false : lp->oneShotEnabled;
                v->reverseEnabled = lp->reverseEnabled;
                v->releaseTriggered = false;
                v->releaseDelaySamples = 0;
                v->releaseElapsed = 0.0;
                v->releaseSamples = fmax(1.0, DRUMBA_GATE_RELEASE_SEC * dsp->sampleRate);
                reset_three_band_state(&v->eqState);
            }
        }
    }

    atomic_store_explicit(&dsp->cmdRead, r, memory_order_release);
}

// MARK: - Real-Time Stereo Render

void drumba_dsp_render_stereo(DrumbaDSP *dsp, float *outL, float *outR, int32_t frameCount) {
    if (!dsp || !outL || !outR || frameCount <= 0) return;

    uint64_t tStart = mach_absolute_time();

    process_commands(dsp);

    memset(outL, 0, (size_t)frameCount * sizeof(float));
    memset(outR, 0, (size_t)frameCount * sizeof(float));

    int32_t meterCh = atomic_load_explicit(&dsp->meterChannel, memory_order_relaxed);
    float selPeakL = 0.0f;
    float selPeakR = 0.0f;

    uint32_t ringW = atomic_load_explicit(&dsp->ringWrite, memory_order_relaxed);
    if (meterCh != dsp->lastMeterChannel) {
        memset(dsp->meterRing, 0, sizeof(dsp->meterRing));
        ringW = 0;
        dsp->lastMeterChannel = meterCh;
    }

    for (int ch = 0; ch < DRUMBA_MAX_CHANNELS; ++ch) {
        // Fast-path idle channel skip + live loop/trim bound refresh for held voices
        bool anyVoice = false;
        for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
            for (int vi = 0; vi < DRUMBA_VOICES_PER_LAYER; ++vi) {
                Voice *v = &dsp->voices[ch][l][vi];
                if (!v->active) continue;
                anyVoice = true;
                const DrumbaLayerParams *lp = &dsp->layerParams[ch][v->slot][l];
                const DrumbaSampleRef *sr = &dsp->layerSamples[ch][v->slot][l];
                if (sr->left && sr->frameCount > 0) {
                    compute_clamped_region_bounds(
                        lp, v->reverseEnabled, sr->frameCount,
                        &v->startFrame, &v->endFrame,
                        &v->loopStartFrame, &v->loopEndFrame
                    );
                    v->loopEnabled = lp->loopEnabled;
                    v->oneShotEnabled = lp->loopEnabled ? false : lp->oneShotEnabled;
                }
            }
        }

        if (!anyVoice) {
            float prev = atomic_load_explicit(&dsp->channelMeters[ch], memory_order_relaxed);
            if (prev > 0.0005f) {
                atomic_store_explicit(&dsp->channelMeters[ch], prev * 0.85f, memory_order_relaxed);
            } else if (prev != 0.0f) {
                atomic_store_explicit(&dsp->channelMeters[ch], 0.0f, memory_order_relaxed);
            }
            // Feed silence into the Pre-EQ FFT ring so live spectrum drops cleanly once the hit ends
            if (ch == meterCh) {
                for (int f = 0; f < frameCount; ++f) {
                    dsp->meterRing[ringW] = 0.0f;
                    ringW = (ringW + 1) & DRUMBA_RING_MASK;
                }
            }
            continue;
        }

        const DrumbaChannelParams *cp = &dsp->chParams[ch];
        const ThreeBandCoeffs *allEq = &dsp->chAllEqCoeffs[ch];
        ThreeBandState *allEqSt = &dsp->chAllEqState[ch];
        ChannelEnvelope *ce = &dsp->chAllEnv[ch];

        float allPolarity = cp->allInvertPolarity ? -1.0f : 1.0f;
        float allTrimGain = db_to_lin(clampf_val(cp->allGainDb, -24.0f, 12.0f)) * allPolarity;
        float allPanL, allPanR;
        stereo_balance_gains(cp->pan, &allPanL, &allPanR);
        float chMixGain = cp->gain;

        float chPeak = 0.0f;

        for (int f = 0; f < frameCount; ++f) {
            float sumL = 0.0f;
            float sumR = 0.0f;

            for (int l = 0; l < DRUMBA_MAX_LAYERS; ++l) {
                for (int vi = 0; vi < DRUMBA_VOICES_PER_LAYER; ++vi) {
                    Voice *v = &dsp->voices[ch][l][vi];
                    if (!v->active) continue;

                    // Handle sample-accurate Gate/Loop release scheduling
                    float relGain = 1.0f;
                    if (v->releaseTriggered) {
                        if (v->releaseDelaySamples > 0) {
                            v->releaseDelaySamples -= 1;
                        } else if (v->delaySamples > 0) {
                            // Released before offset layer even started sounding
                            v->active = false;
                            continue;
                        } else {
                            double relFrac = v->releaseElapsed / v->releaseSamples;
                            if (relFrac >= 1.0) {
                                v->active = false;
                                continue;
                            }
                            relGain = (float)(1.0 - relFrac);
                            v->releaseElapsed += 1.0;
                        }
                    }

                    if (v->delaySamples > 0) {
                        v->delaySamples -= 1;
                        continue;
                    }

                    const DrumbaLayerParams *lp = &dsp->layerParams[ch][v->slot][l];
                    const DrumbaSampleRef *sr = &dsp->layerSamples[ch][v->slot][l];
                    if (!lp->isEnabled || !sr->left || sr->frameCount <= 0) {
                        v->active = false;
                        continue;
                    }

                    int32_t i0 = (int32_t)v->readPos;
                    if (i0 < 0 || i0 >= sr->frameCount) {
                        if (v->loopEnabled) {
                            i0 = i0 < 0 ? 0 : (sr->frameCount - 1);
                        } else {
                            v->active = false;
                            continue;
                        }
                    }
                    int32_t i1 = (i0 + 1 < sr->frameCount) ? (i0 + 1) : i0;
                    float frac = clampf_val((float)(v->readPos - (double)i0), 0.0f, 1.0f);

                    float sL = sr->left[i0] + frac * (sr->left[i1] - sr->left[i0]);
                    float sR = sr->right ? (sr->right[i0] + frac * (sr->right[i1] - sr->right[i0])) : sL;

                    // Per-layer AHD envelope (Attack applies always; timed Decay applies when not looping)
                    float env = 1.0f;
                    double t = v->envElapsed;
                    if (v->attackSamples > 1.0 && t < v->attackSamples) {
                        env = (float)(t / v->attackSamples);
                    } else if (!v->loopEnabled && !v->isFullDecay) {
                        double afterHold = t - (v->attackSamples + v->holdSamples);
                        if (afterHold > 0.0) {
                            if (afterHold >= v->decaySamples) {
                                v->active = false;
                                continue;
                            }
                            double p = afterHold / v->decaySamples;
                            env = (float)pow(1.0 - p, 2.2);
                        }
                    }
                    v->envElapsed += 1.0;
                    env *= relGain;

                    // Per-layer polarity, gain & pan
                    float lPolarity = lp->invertPolarity ? -1.0f : 1.0f;
                    float lGain = db_to_lin(lp->gainTrimDb) * v->velocityGain * env * lPolarity;
                    float lPanL, lPanR;
                    stereo_balance_gains(lp->pan, &lPanL, &lPanR);
                    sL *= lGain * lPanL;
                    sR *= lGain * lPanR;

                    // Per-layer 3-band Pre-EQ
                    const ThreeBandCoeffs *leq = &dsp->layerEqCoeffs[ch][v->slot][l];
                    if (leq->anyActive) {
                        sL = process_biquad(&leq->low, &v->eqState.lowL, sL);
                        sR = process_biquad(&leq->low, &v->eqState.lowR, sR);
                        sL = process_biquad(&leq->peak, &v->eqState.peakL, sL);
                        sR = process_biquad(&leq->peak, &v->eqState.peakR, sR);
                        sL = process_biquad(&leq->high, &v->eqState.highL, sL);
                        sR = process_biquad(&leq->high, &v->eqState.highR, sR);
                    }

                    sumL += sL;
                    sumR += sR;

                    // Advance read head (with phase-accurate forward & reverse loop wrapping)
                    if (v->reverseEnabled) {
                        v->readPos -= v->rate;
                        if (v->loopEnabled) {
                            if (v->readPos < v->loopStartFrame) {
                                double loopLen = fmax(2.0, v->loopEndFrame - v->loopStartFrame);
                                double under = v->loopStartFrame - v->readPos;
                                v->readPos = v->loopEndFrame - fmod(under, loopLen);
                                double maxValid = fmin(v->loopEndFrame - 1e-4, (double)sr->frameCount - 1e-4);
                                if (v->readPos > maxValid) v->readPos = maxValid;
                                if (v->readPos < v->loopStartFrame) v->readPos = v->loopStartFrame;
                            }
                        } else if (v->readPos < v->startFrame) {
                            v->active = false;
                        }
                    } else {
                        v->readPos += v->rate;
                        if (v->loopEnabled) {
                            if (v->readPos >= v->loopEndFrame) {
                                double loopLen = fmax(2.0, v->loopEndFrame - v->loopStartFrame);
                                double over = v->readPos - v->loopEndFrame;
                                v->readPos = v->loopStartFrame + fmod(over, loopLen);
                                double maxValid = (double)sr->frameCount - 1e-4;
                                if (v->readPos > maxValid) v->readPos = maxValid;
                            }
                        } else if (v->readPos >= v->endFrame) {
                            v->active = false;
                        }
                    }
                }
            }

            // Non-destructive ALL AHD envelope (gates summed channel bus)
            float allEnvGain = 1.0f;
            if (ce->active) {
                if (ce->delaySamples > 0) {
                    ce->delaySamples -= 1;
                    allEnvGain = 0.0f;
                } else {
                    double t = ce->elapsed;
                    if (ce->attackSamples > 1.0 && t < ce->attackSamples) {
                        allEnvGain = (float)(t / ce->attackSamples);
                    } else if (!ce->isFullDecay) {
                        double afterHold = t - (ce->attackSamples + ce->holdSamples);
                        if (afterHold > 0.0) {
                            if (afterHold >= ce->decaySamples) {
                                allEnvGain = 0.0f;
                                stop_channel_voices(dsp, ch);
                            } else {
                                double p = afterHold / ce->decaySamples;
                                allEnvGain = (float)pow(1.0 - p, 2.2);
                            }
                        }
                    }
                    ce->elapsed += 1.0;
                }
            }

            // Channel ALL Polarity + ALL Gain + ALL Pan
            sumL *= allEnvGain * allTrimGain * allPanL;
            sumR *= allEnvGain * allTrimGain * allPanR;

            // Independent ALL 3-Band Pre-EQ (5th EQ per channel)
            if (allEq->anyActive) {
                sumL = process_biquad(&allEq->low, &allEqSt->lowL, sumL);
                sumR = process_biquad(&allEq->low, &allEqSt->lowR, sumR);
                sumL = process_biquad(&allEq->peak, &allEqSt->peakL, sumL);
                sumR = process_biquad(&allEq->peak, &allEqSt->peakR, sumR);
                sumL = process_biquad(&allEq->high, &allEqSt->highL, sumL);
                sumR = process_biquad(&allEq->high, &allEqSt->highR, sumR);
            }

            // Channel Mixer Fader / Mute / Solo
            sumL *= chMixGain;
            sumR *= chMixGain;

            outL[f] += sumL;
            outR[f] += sumR;

            float absL = fabsf(sumL);
            float absR = fabsf(sumR);
            float p = absL > absR ? absL : absR;
            if (p > chPeak) chPeak = p;

            if (ch == meterCh) {
                if (absL > selPeakL) selPeakL = absL;
                if (absR > selPeakR) selPeakR = absR;
                dsp->meterRing[ringW] = 0.5f * (sumL + sumR);
                ringW = (ringW + 1) & DRUMBA_RING_MASK;
            }
        }

        float prevCh = atomic_load_explicit(&dsp->channelMeters[ch], memory_order_relaxed);
        float nextCh = chPeak > prevCh ? chPeak : prevCh * 0.85f;
        atomic_store_explicit(&dsp->channelMeters[ch], clampf_val(nextCh, 0.0f, 1.0f), memory_order_relaxed);
    }

    // Master safety soft-clipper (continuous knee at +/-0.95) & Global Master L/R stereo metering
    float mPeakL = 0.0f;
    float mPeakR = 0.0f;
    for (int f = 0; f < frameCount; ++f) {
        float l = outL[f];
        float r = outR[f];
        if (l > 0.95f) l = 0.95f + 0.05f * tanhf((l - 0.95f) / 0.05f);
        else if (l < -0.95f) l = -0.95f + 0.05f * tanhf((l + 0.95f) / 0.05f);
        if (r > 0.95f) r = 0.95f + 0.05f * tanhf((r - 0.95f) / 0.05f);
        else if (r < -0.95f) r = -0.95f + 0.05f * tanhf((r + 0.95f) / 0.05f);
        outL[f] = l;
        outR[f] = r;

        float al = fabsf(l);
        float ar = fabsf(r);
        if (al > mPeakL) mPeakL = al;
        if (ar > mPeakR) mPeakR = ar;
    }

    atomic_store_explicit(&dsp->ringWrite, ringW, memory_order_release);

    float prevL = atomic_load_explicit(&dsp->meterL, memory_order_relaxed);
    float prevR = atomic_load_explicit(&dsp->meterR, memory_order_relaxed);
    atomic_store_explicit(&dsp->meterL, clampf_val(selPeakL > prevL ? selPeakL : prevL * 0.85f, 0.0f, 1.0f), memory_order_relaxed);
    atomic_store_explicit(&dsp->meterR, clampf_val(selPeakR > prevR ? selPeakR : prevR * 0.85f, 0.0f, 1.0f), memory_order_relaxed);

    float prevML = atomic_load_explicit(&dsp->masterMeterL, memory_order_relaxed);
    float prevMR = atomic_load_explicit(&dsp->masterMeterR, memory_order_relaxed);
    atomic_store_explicit(&dsp->masterMeterL, clampf_val(mPeakL > prevML ? mPeakL : prevML * 0.88f, 0.0f, 1.0f), memory_order_relaxed);
    atomic_store_explicit(&dsp->masterMeterR, clampf_val(mPeakR > prevMR ? mPeakR : prevMR * 0.88f, 0.0f, 1.0f), memory_order_relaxed);

    // DSP load measurement
    uint64_t tEnd = mach_absolute_time();
    double elapsedSec = (double)(tEnd - tStart) * (double)dsp->timebase.numer / (double)dsp->timebase.denom * 1e-9;
    double budgetSec = (double)frameCount * dsp->invSampleRate;
    float load = budgetSec > 0.0 ? (float)(elapsedSec / budgetSec) : 0.0f;
    float prevLoad = atomic_load_explicit(&dsp->dspLoad, memory_order_relaxed);
    atomic_store_explicit(&dsp->dspLoad, prevLoad * 0.85f + load * 0.15f, memory_order_relaxed);

    atomic_fetch_add_explicit(&dsp->renderEpoch, 1, memory_order_release);
}

// MARK: - Metering & Telemetry Reads

void drumba_dsp_set_meter_channel(DrumbaDSP *dsp, int32_t channel) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    atomic_store_explicit(&dsp->meterChannel, channel, memory_order_relaxed);
}

void drumba_dsp_read_meter_stereo(const DrumbaDSP *dsp, float *outL, float *outR) {
    if (!dsp) return;
    if (outL) *outL = atomic_load_explicit(&dsp->meterL, memory_order_relaxed);
    if (outR) *outR = atomic_load_explicit(&dsp->meterR, memory_order_relaxed);
}

void drumba_dsp_read_master_meter_stereo(const DrumbaDSP *dsp, float *outL, float *outR) {
    if (!dsp) return;
    if (outL) *outL = atomic_load_explicit(&dsp->masterMeterL, memory_order_relaxed);
    if (outR) *outR = atomic_load_explicit(&dsp->masterMeterR, memory_order_relaxed);
}

void drumba_dsp_read_channel_meters(const DrumbaDSP *dsp, float *outLevels, int32_t count) {
    if (!dsp || !outLevels || count <= 0) return;
    int32_t n = count < DRUMBA_MAX_CHANNELS ? count : DRUMBA_MAX_CHANNELS;
    for (int32_t i = 0; i < n; ++i) {
        outLevels[i] = atomic_load_explicit(&dsp->channelMeters[i], memory_order_relaxed);
    }
}

int32_t drumba_dsp_read_meter_ring(const DrumbaDSP *dsp, float *dst, int32_t count) {
    if (!dsp || !dst || count <= 0 || count > DRUMBA_RING_SIZE) return 0;
    uint32_t w = atomic_load_explicit(&dsp->ringWrite, memory_order_acquire);
    uint32_t start = (w - (uint32_t)count) & DRUMBA_RING_MASK;
    for (int32_t i = 0; i < count; ++i) {
        dst[i] = dsp->meterRing[(start + (uint32_t)i) & DRUMBA_RING_MASK];
    }
    return count;
}

float drumba_dsp_read_dsp_load(const DrumbaDSP *dsp) {
    return dsp ? atomic_load_explicit(&dsp->dspLoad, memory_order_relaxed) : 0.0f;
}