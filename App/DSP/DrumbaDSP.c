#include "DrumbaDSP.h"

#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdatomic.h>
#include <mach/mach_time.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#ifndef M_SQRT2
#define M_SQRT2 1.41421356237309504880
#endif

#define DRUMBA_CMD_QUEUE_SIZE 256
#define DRUMBA_CMD_QUEUE_MASK (DRUMBA_CMD_QUEUE_SIZE - 1)
#define DRUMBA_METER_RING_MASK (DRUMBA_METER_RING_SIZE - 1)
#define DRUMBA_VOICES_PER_LAYER 2
#define DRUMBA_MAX_SUBBLOCK_CMDS 64

// MARK: - Helpers

static inline float clampf_val(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline double clampd_val(double v, double lo, double hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline int32_t clampi_val(int32_t v, int32_t lo, int32_t hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

static inline uint32_t float_to_u32(float f) {
    uint32_t u = 0;
    memcpy(&u, &f, sizeof(uint32_t));
    return u;
}

static inline float u32_to_float(uint32_t u) {
    float f = 0.0f;
    memcpy(&f, &u, sizeof(float));
    return f;
}

static inline float flush_denormal(float x) {
    return (fabsf(x) < 1e-18f) ? 0.0f : x;
}

static inline float smooth_meter_level(float *state, float peak, double sumSq, int32_t frameCount, float meterDecay) {
    if (peak <= 0.0f && sumSq <= 0.0 && *state <= 0.0f) {
        return 0.0f;
    }

    float normMeter = 0.0f;
    if (peak > 1e-6f || sumSq > 1e-12) {
        float rms = sqrtf((float)(sumSq / (double)frameCount));
        float levelMetric = fmaxf(rms * 1.4f, peak * 0.78f);
        float db = 20.0f * log10f(fmaxf(levelMetric, 1e-5f));
        normMeter = clampf_val((db + 54.0f) / 54.0f, 0.0f, 1.0f);
    }

    if (normMeter > *state) {
        *state = normMeter;
    } else {
        *state = normMeter + (*state - normMeter) * meterDecay;
    }
    if (*state < 0.001f) {
        *state = 0.0f;
    }
    return *state;
}

// 4-point, 3rd-order Hermite interpolation
static inline float hermite_sample(const float *buf, int32_t lo, int32_t hi, double pos) {
    int32_t i1 = (int32_t)floor(pos);
    float frac = (float)(pos - (double)i1);

    int32_t i0 = clampi_val(i1 - 1, lo, hi);
    int32_t ic1 = clampi_val(i1, lo, hi);
    int32_t i2 = clampi_val(i1 + 1, lo, hi);
    int32_t i3 = clampi_val(i1 + 2, lo, hi);

    float y0 = buf[i0];
    float y1 = buf[ic1];
    float y2 = buf[i2];
    float y3 = buf[i3];

    float c0 = y1;
    float c1 = 0.5f * (y2 - y0);
    float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);

    return ((c3 * frac + c2) * frac + c1) * frac + c0;
}

// MARK: - Biquad Filter (Direct Form II Transposed)

typedef struct {
    bool active;
    float b0, b1, b2;
    float a1, a2;
} BiquadCoeffs;

typedef struct {
    float z1L, z2L;
    float z1R, z2R;
} BiquadState;

typedef struct {
    BiquadCoeffs bands[3];
    float gainTrimLinear;
    bool eqActive;
} LayerEQSet;

static void biquad_set_bypass(BiquadCoeffs *c) {
    c->active = false;
    c->b0 = 1.0f;
    c->b1 = 0.0f;
    c->b2 = 0.0f;
    c->a1 = 0.0f;
    c->a2 = 0.0f;
}

static void biquad_set_highpass(BiquadCoeffs *c, double freq, double sr) {
    double f = clampd_val(freq, 20.0, sr * 0.45);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw0 = cos(w0);
    double sinw0 = sin(w0);
    double alpha = sinw0 / M_SQRT2;

    double b0 = (1.0 + cosw0) * 0.5;
    double b1 = -(1.0 + cosw0);
    double b2 = (1.0 + cosw0) * 0.5;
    double a0 = 1.0 + alpha;
    double a1 = -2.0 * cosw0;
    double a2 = 1.0 - alpha;
    double invA0 = 1.0 / a0;

    c->active = true;
    c->b0 = (float)(b0 * invA0);
    c->b1 = (float)(b1 * invA0);
    c->b2 = (float)(b2 * invA0);
    c->a1 = (float)(a1 * invA0);
    c->a2 = (float)(a2 * invA0);
}

static void biquad_set_lowpass(BiquadCoeffs *c, double freq, double sr) {
    double f = clampd_val(freq, 20.0, sr * 0.45);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw0 = cos(w0);
    double sinw0 = sin(w0);
    double alpha = sinw0 / M_SQRT2;

    double b0 = (1.0 - cosw0) * 0.5;
    double b1 = 1.0 - cosw0;
    double b2 = (1.0 - cosw0) * 0.5;
    double a0 = 1.0 + alpha;
    double a1 = -2.0 * cosw0;
    double a2 = 1.0 - alpha;
    double invA0 = 1.0 / a0;

    c->active = true;
    c->b0 = (float)(b0 * invA0);
    c->b1 = (float)(b1 * invA0);
    c->b2 = (float)(b2 * invA0);
    c->a1 = (float)(a1 * invA0);
    c->a2 = (float)(a2 * invA0);
}

static void biquad_set_lowshelf(BiquadCoeffs *c, double freq, double gainDb, double sr) {
    if (fabs(gainDb) < 0.1) {
        biquad_set_bypass(c);
        return;
    }
    double f = clampd_val(freq, 20.0, sr * 0.45);
    double A = pow(10.0, gainDb / 40.0);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw0 = cos(w0);
    double sinw0 = sin(w0);
    double twoSqrtAAlpha = sinw0 * sqrt(2.0 * A);

    double b0 = A * ((A + 1.0) - (A - 1.0) * cosw0 + twoSqrtAAlpha);
    double b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw0);
    double b2 = A * ((A + 1.0) - (A - 1.0) * cosw0 - twoSqrtAAlpha);
    double a0 = (A + 1.0) + (A - 1.0) * cosw0 + twoSqrtAAlpha;
    double a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw0);
    double a2 = (A + 1.0) + (A - 1.0) * cosw0 - twoSqrtAAlpha;
    double invA0 = 1.0 / a0;

    c->active = true;
    c->b0 = (float)(b0 * invA0);
    c->b1 = (float)(b1 * invA0);
    c->b2 = (float)(b2 * invA0);
    c->a1 = (float)(a1 * invA0);
    c->a2 = (float)(a2 * invA0);
}

static void biquad_set_highshelf(BiquadCoeffs *c, double freq, double gainDb, double sr) {
    if (fabs(gainDb) < 0.1) {
        biquad_set_bypass(c);
        return;
    }
    double f = clampd_val(freq, 20.0, sr * 0.45);
    double A = pow(10.0, gainDb / 40.0);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw0 = cos(w0);
    double sinw0 = sin(w0);
    double twoSqrtAAlpha = sinw0 * sqrt(2.0 * A);

    double b0 = A * ((A + 1.0) + (A - 1.0) * cosw0 + twoSqrtAAlpha);
    double b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw0);
    double b2 = A * ((A + 1.0) + (A - 1.0) * cosw0 - twoSqrtAAlpha);
    double a0 = (A + 1.0) - (A - 1.0) * cosw0 + twoSqrtAAlpha;
    double a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw0);
    double a2 = (A + 1.0) - (A - 1.0) * cosw0 - twoSqrtAAlpha;
    double invA0 = 1.0 / a0;

    c->active = true;
    c->b0 = (float)(b0 * invA0);
    c->b1 = (float)(b1 * invA0);
    c->b2 = (float)(b2 * invA0);
    c->a1 = (float)(a1 * invA0);
    c->a2 = (float)(a2 * invA0);
}

static void biquad_set_peak(BiquadCoeffs *c, double freq, double gainDb, double q, double sr) {
    if (fabs(gainDb) < 0.1) {
        biquad_set_bypass(c);
        return;
    }
    double f = clampd_val(freq, 20.0, sr * 0.45);
    double safeQ = clampd_val(q, 0.2, 12.0);
    double A = pow(10.0, gainDb / 40.0);
    double w0 = 2.0 * M_PI * f / sr;
    double cosw0 = cos(w0);
    double sinw0 = sin(w0);
    double alpha = sinw0 / (2.0 * safeQ);

    double b0 = 1.0 + alpha * A;
    double b1 = -2.0 * cosw0;
    double b2 = 1.0 - alpha * A;
    double a0 = 1.0 + alpha / A;
    double a1 = -2.0 * cosw0;
    double a2 = 1.0 - alpha / A;
    double invA0 = 1.0 / a0;

    c->active = true;
    c->b0 = (float)(b0 * invA0);
    c->b1 = (float)(b1 * invA0);
    c->b2 = (float)(b2 * invA0);
    c->a1 = (float)(a1 * invA0);
    c->a2 = (float)(a2 * invA0);
}

static void compute_layer_eq(LayerEQSet *eq, const DrumbaLayerParams *p, double sr) {
    float db = clampf_val(p->gainTrimDb, -24.0f, 12.0f);
    eq->gainTrimLinear = powf(10.0f, db / 20.0f);

    if (!p->eqEnabled) {
        biquad_set_bypass(&eq->bands[0]);
        biquad_set_bypass(&eq->bands[1]);
        biquad_set_bypass(&eq->bands[2]);
        eq->eqActive = false;
        return;
    }

    if (p->lowShelfHardCut || p->lowShelfGain <= -23.5f) {
        biquad_set_highpass(&eq->bands[0], (double)p->lowShelfFreq, sr);
    } else {
        biquad_set_lowshelf(&eq->bands[0], (double)p->lowShelfFreq, (double)p->lowShelfGain, sr);
    }

    biquad_set_peak(&eq->bands[1], (double)p->peakFreq, (double)p->peakGain, (double)p->peakQ, sr);

    if (p->highShelfHardCut || p->highShelfGain <= -23.5f) {
        biquad_set_lowpass(&eq->bands[2], (double)p->highShelfFreq, sr);
    } else {
        biquad_set_highshelf(&eq->bands[2], (double)p->highShelfFreq, (double)p->highShelfGain, sr);
    }

    eq->eqActive = eq->bands[0].active || eq->bands[1].active || eq->bands[2].active;
}

static inline void biquad_process_stereo(
    const BiquadCoeffs *c,
    BiquadState *s,
    float *l,
    float *r
) {
    if (!c->active) return;

    float xL = *l;
    float yL = c->b0 * xL + s->z1L;
    s->z1L = flush_denormal(c->b1 * xL - c->a1 * yL + s->z2L);
    s->z2L = flush_denormal(c->b2 * xL - c->a2 * yL);
    *l = yL;

    float xR = *r;
    float yR = c->b0 * xR + s->z1R;
    s->z1R = flush_denormal(c->b1 * xR - c->a1 * yR + s->z2R);
    s->z2R = flush_denormal(c->b2 * xR - c->a2 * yR);
    *r = yR;
}

// MARK: - Lock-Free Seqlock Wrappers (Main Thread Writer -> Audio Thread Try-Reader)

typedef struct {
    _Atomic uint32_t seq;
    DrumbaChannelParams data;
} AtomicChannelParams;

typedef struct {
    _Atomic uint32_t seq;
    DrumbaLayerParams data;
} AtomicLayerParams;

typedef struct {
    _Atomic uint32_t seq;
    DrumbaSampleRef data;
} AtomicSampleRef;

// MARK: - SPSC Command Queue

typedef enum {
    CMD_TRIGGER_LAYERS = 1,
    CMD_STOP_CHANNEL = 2,
    CMD_STOP_LAYER = 3,
    CMD_STOP_SLOT_LAYER = 4,
    CMD_STOP_ALL = 5
} DrumbaCmdType;

typedef struct {
    DrumbaCmdType type;
    int32_t channel;
    int32_t slot;
    int32_t layer;
    uint32_t layerMask;
    float velocityGain;
    int32_t sampleOffset;
    bool applyChoke;
    bool monoRetrigger;
} DrumbaCmd;

// MARK: - Voice & Engine Struct

typedef struct {
    bool active;
    bool fadingOut;
    int32_t slot;
    int32_t layer;

    int64_t delaySamplesRemaining; // Sample-accurate delayed trigger countdown

    DrumbaSampleRef sample;
    double readPos;
    double traversedSrcFrames;
    int32_t startFrame;
    int32_t endFrame;
    bool reverse;
    bool loop;
    float velocityGain;

    int32_t fadePos;
    int32_t fadeTotal;

    BiquadState eqState[3];
} DrumbaVoice;

struct DrumbaDSP {
    double sampleRate;
    int32_t maxFrames;
    uint32_t sampleRateGen;
    mach_timebase_info_data_t timebase;

    // Shared atomic parameter & sample stores
    AtomicChannelParams sharedChParams[DRUMBA_MAX_CHANNELS];
    AtomicLayerParams sharedLayerParams[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    AtomicSampleRef sharedSamples[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];

    // Audio-thread local caches (never touched by main thread after init)
    uint32_t cachedChSeq[DRUMBA_MAX_CHANNELS];
    DrumbaChannelParams chParams[DRUMBA_MAX_CHANNELS];
    float smoothedGain[DRUMBA_MAX_CHANNELS];
    float smoothedPan[DRUMBA_MAX_CHANNELS];

    uint32_t cachedLayerSeq[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    uint32_t cachedLayerSRGen[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    DrumbaLayerParams layerParams[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    LayerEQSet layerEQ[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];

    uint32_t cachedSampleSeq[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];
    DrumbaSampleRef samples[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_SLOTS][DRUMBA_MAX_LAYERS];

    // Dual-slot voices per (channel, layer) for zero-click retrigger/choke fades
    DrumbaVoice voices[DRUMBA_MAX_CHANNELS][DRUMBA_MAX_LAYERS][DRUMBA_VOICES_PER_LAYER];

    // Lock-free SPSC command queue
    DrumbaCmd cmdQueue[DRUMBA_CMD_QUEUE_SIZE];
    _Atomic uint32_t cmdHead;
    _Atomic uint32_t cmdTail;

    // Master safety peak limiter state
    float limiterGain;
    float limiterReleaseCoeff;
    float paramSmoothCoeff;

    // Lock-free metering & telemetry (selected stereo strip + all 16 channel mini VU meters)
    _Atomic int32_t meterChannel;
    _Atomic bool meterResetPending;
    _Atomic uint32_t meterLevelBitsL;
    _Atomic uint32_t meterLevelBitsR;
    float meterSmoothedL;
    float meterSmoothedR;

    _Atomic uint32_t channelMeterBits[DRUMBA_MAX_CHANNELS];
    float channelMeterSmoothed[DRUMBA_MAX_CHANNELS];

    float meterRing[DRUMBA_METER_RING_SIZE];
    _Atomic uint32_t meterRingWritePos;

    _Atomic uint32_t dspLoadBits;
    float dspLoadSmoothed;
    _Atomic uint64_t renderEpoch;
};

// MARK: - Default Values

static DrumbaLayerParams default_layer_params(void) {
    DrumbaLayerParams p;
    memset(&p, 0, sizeof(p));
    p.isEnabled = false;
    p.eqEnabled = false;
    p.pitchEnabled = false;
    p.loopEnabled = false;
    p.reverseEnabled = false;
    p.oneShotEnabled = true;
    p.trimStart = 0.0f;
    p.trimEnd = 1.0f;
    p.gainTrimDb = 0.0f;
    p.pitchSemitones = 0.0f;
    p.offsetMs = 0.0f;
    p.lowShelfFreq = 80.0f;
    p.lowShelfGain = 0.0f;
    p.lowShelfHardCut = false;
    p.peakFreq = 1200.0f;
    p.peakGain = 0.0f;
    p.peakQ = 1.2f;
    p.highShelfFreq = 8500.0f;
    p.highShelfGain = 0.0f;
    p.highShelfHardCut = false;
    p.attackMs = 0.0f;
    p.holdMs = 0.0f;
    p.decayMs = 60000.0f;
    p.isFullDecay = true;
    return p;
}

static DrumbaChannelParams default_channel_params(int32_t ch) {
    DrumbaChannelParams p;
    p.gain = 1.0f;
    p.pan = 0.0f;
    p.chokeGroup = 0;
    p.outputBus = ch;
    p.monoRetrigger = true;
    return p;
}

// MARK: - Lifecycle

DrumbaDSP *drumba_dsp_create(void) {
    DrumbaDSP *dsp = (DrumbaDSP *)calloc(1, sizeof(DrumbaDSP));
    if (!dsp) return NULL;

    mach_timebase_info(&dsp->timebase);
    dsp->sampleRate = 44100.0;
    dsp->maxFrames = 1024;
    dsp->sampleRateGen = 1;
    dsp->limiterGain = 1.0f;
    dsp->limiterReleaseCoeff = expf(-1.0f / (0.040f * 44100.0f));
    dsp->paramSmoothCoeff = 1.0f - expf(-1.0f / (0.005f * 44100.0f));

    for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
        DrumbaChannelParams cp = default_channel_params(ch);
        dsp->sharedChParams[ch].data = cp;
        dsp->chParams[ch] = cp;
        dsp->smoothedGain[ch] = cp.gain;
        dsp->smoothedPan[ch] = cp.pan;
        atomic_init(&dsp->sharedChParams[ch].seq, 0);
        atomic_init(&dsp->channelMeterBits[ch], 0);
        dsp->channelMeterSmoothed[ch] = 0.0f;

        for (int32_t s = 0; s < DRUMBA_MAX_SLOTS; s++) {
            for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
                DrumbaLayerParams lp = default_layer_params();
                dsp->sharedLayerParams[ch][s][l].data = lp;
                dsp->layerParams[ch][s][l] = lp;
                compute_layer_eq(&dsp->layerEQ[ch][s][l], &lp, dsp->sampleRate);
                dsp->cachedLayerSRGen[ch][s][l] = dsp->sampleRateGen;
                atomic_init(&dsp->sharedLayerParams[ch][s][l].seq, 0);
                atomic_init(&dsp->sharedSamples[ch][s][l].seq, 0);
            }
        }
    }

    atomic_init(&dsp->cmdHead, 0);
    atomic_init(&dsp->cmdTail, 0);
    atomic_init(&dsp->meterChannel, 0);
    atomic_init(&dsp->meterResetPending, false);
    atomic_init(&dsp->meterLevelBitsL, 0);
    atomic_init(&dsp->meterLevelBitsR, 0);
    atomic_init(&dsp->meterRingWritePos, 0);
    atomic_init(&dsp->dspLoadBits, 0);
    atomic_init(&dsp->renderEpoch, 0);

    return dsp;
}

void drumba_dsp_destroy(DrumbaDSP *dsp) {
    if (!dsp) return;
    free(dsp);
}

void drumba_dsp_prepare(DrumbaDSP *dsp, double sampleRate, int32_t maxFrames) {
    if (!dsp) return;
    double safeSR = (sampleRate >= 8000.0 && sampleRate <= 384000.0) ? sampleRate : 44100.0;
    dsp->sampleRate = safeSR;
    dsp->maxFrames = (maxFrames > 0) ? maxFrames : 1024;
    dsp->sampleRateGen += 1;
    dsp->limiterReleaseCoeff = expf(-1.0f / (float)(0.040 * safeSR));
    dsp->paramSmoothCoeff = 1.0f - expf(-1.0f / (float)(0.005 * safeSR));

    for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
        for (int32_t s = 0; s < DRUMBA_MAX_SLOTS; s++) {
            for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
                compute_layer_eq(&dsp->layerEQ[ch][s][l], &dsp->layerParams[ch][s][l], safeSR);
                dsp->cachedLayerSRGen[ch][s][l] = dsp->sampleRateGen;
            }
        }
    }
}

void drumba_dsp_reset(DrumbaDSP *dsp) {
    if (!dsp) return;
    memset(dsp->voices, 0, sizeof(dsp->voices));
    dsp->limiterGain = 1.0f;
    dsp->meterSmoothedL = 0.0f;
    dsp->meterSmoothedR = 0.0f;
    atomic_store_explicit(&dsp->meterLevelBitsL, 0, memory_order_relaxed);
    atomic_store_explicit(&dsp->meterLevelBitsR, 0, memory_order_relaxed);
    for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
        dsp->channelMeterSmoothed[ch] = 0.0f;
        atomic_store_explicit(&dsp->channelMeterBits[ch], 0, memory_order_relaxed);
    }
    atomic_store_explicit(&dsp->meterResetPending, true, memory_order_release);
}

double drumba_dsp_sample_rate(const DrumbaDSP *dsp) {
    if (!dsp) return 44100.0;
    return dsp->sampleRate;
}

// MARK: - Command Enqueue (Lock-Free SPSC)

static void enqueue_cmd(DrumbaDSP *dsp, DrumbaCmd cmd) {
    uint32_t head = atomic_load_explicit(&dsp->cmdHead, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&dsp->cmdTail, memory_order_acquire);
    if ((head - tail) >= DRUMBA_CMD_QUEUE_SIZE) {
        return; // Queue full; drop safely without blocking
    }
    dsp->cmdQueue[head & DRUMBA_CMD_QUEUE_MASK] = cmd;
    atomic_store_explicit(&dsp->cmdHead, head + 1, memory_order_release);
}

// MARK: - Parameter & Sample Updates (Main / Control Thread)

void drumba_dsp_set_channel_params(DrumbaDSP *dsp, int32_t channel, DrumbaChannelParams params) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    AtomicChannelParams *slot = &dsp->sharedChParams[channel];
    uint32_t s = atomic_load_explicit(&slot->seq, memory_order_relaxed);
    atomic_store_explicit(&slot->seq, s + 1, memory_order_release);
    slot->data = params;
    atomic_store_explicit(&slot->seq, s + 2, memory_order_release);
}

void drumba_dsp_set_layer_params(DrumbaDSP *dsp, int32_t channel, int32_t slotIdx, int32_t layer, DrumbaLayerParams params) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slotIdx < 0 || slotIdx >= DRUMBA_MAX_SLOTS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;
    AtomicLayerParams *target = &dsp->sharedLayerParams[channel][slotIdx][layer];
    uint32_t s = atomic_load_explicit(&target->seq, memory_order_relaxed);
    atomic_store_explicit(&target->seq, s + 1, memory_order_release);
    target->data = params;
    atomic_store_explicit(&target->seq, s + 2, memory_order_release);
}

void drumba_dsp_set_layer_sample(DrumbaDSP *dsp, int32_t channel, int32_t slotIdx, int32_t layer, DrumbaSampleRef sample) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slotIdx < 0 || slotIdx >= DRUMBA_MAX_SLOTS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;

    AtomicSampleRef *target = &dsp->sharedSamples[channel][slotIdx][layer];
    uint32_t s = atomic_load_explicit(&target->seq, memory_order_relaxed);
    atomic_store_explicit(&target->seq, s + 1, memory_order_release);
    target->data = sample;
    atomic_store_explicit(&target->seq, s + 2, memory_order_release);

    // Stop any playing/delayed voice referencing the previous sample pointer on this (ch, slot, layer)
    DrumbaCmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_SLOT_LAYER;
    cmd.channel = channel;
    cmd.slot = slotIdx;
    cmd.layer = layer;
    enqueue_cmd(dsp, cmd);
}

void drumba_dsp_trigger_layers(
    DrumbaDSP *dsp,
    int32_t channel,
    int32_t slotIdx,
    uint32_t layerMask,
    float velocityGain,
    int32_t sampleOffset,
    bool applyChoke,
    bool monoRetrigger
) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        slotIdx < 0 || slotIdx >= DRUMBA_MAX_SLOTS || layerMask == 0) return;

    DrumbaCmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_TRIGGER_LAYERS;
    cmd.channel = channel;
    cmd.slot = slotIdx;
    cmd.layerMask = layerMask;
    cmd.velocityGain = clampf_val(velocityGain, 0.0f, 4.0f);
    cmd.sampleOffset = sampleOffset > 0 ? sampleOffset : 0;
    cmd.applyChoke = applyChoke;
    cmd.monoRetrigger = monoRetrigger;
    enqueue_cmd(dsp, cmd);
}

void drumba_dsp_stop_channel(DrumbaDSP *dsp, int32_t channel) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    DrumbaCmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_CHANNEL;
    cmd.channel = channel;
    enqueue_cmd(dsp, cmd);
}

void drumba_dsp_stop_layer(DrumbaDSP *dsp, int32_t channel, int32_t layer) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS ||
        layer < 0 || layer >= DRUMBA_MAX_LAYERS) return;
    DrumbaCmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_LAYER;
    cmd.channel = channel;
    cmd.layer = layer;
    enqueue_cmd(dsp, cmd);
}

void drumba_dsp_stop_all(DrumbaDSP *dsp) {
    if (!dsp) return;
    DrumbaCmd cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = CMD_STOP_ALL;
    enqueue_cmd(dsp, cmd);
}

// MARK: - Audio-Thread Cache Sync (Wait-Free Seqlock Try-Read)

static void sync_channel_params_rt(DrumbaDSP *dsp, int32_t ch) {
    AtomicChannelParams *src = &dsp->sharedChParams[ch];
    uint32_t s1 = atomic_load_explicit(&src->seq, memory_order_acquire);
    if ((s1 & 1u) != 0u || s1 == dsp->cachedChSeq[ch]) return;

    DrumbaChannelParams tmp = src->data;
    atomic_thread_fence(memory_order_acquire);
    uint32_t s2 = atomic_load_explicit(&src->seq, memory_order_relaxed);
    if (s1 == s2) {
        dsp->chParams[ch] = tmp;
        dsp->cachedChSeq[ch] = s1;
    }
}

static void sync_layer_params_rt(DrumbaDSP *dsp, int32_t ch, int32_t slotIdx, int32_t l) {
    AtomicLayerParams *src = &dsp->sharedLayerParams[ch][slotIdx][l];
    uint32_t s1 = atomic_load_explicit(&src->seq, memory_order_acquire);
    bool updated = false;

    if ((s1 & 1u) == 0u && s1 != dsp->cachedLayerSeq[ch][slotIdx][l]) {
        DrumbaLayerParams tmp = src->data;
        atomic_thread_fence(memory_order_acquire);
        uint32_t s2 = atomic_load_explicit(&src->seq, memory_order_relaxed);
        if (s1 == s2) {
            dsp->layerParams[ch][slotIdx][l] = tmp;
            dsp->cachedLayerSeq[ch][slotIdx][l] = s1;
            updated = true;
        }
    }

    if (updated || dsp->cachedLayerSRGen[ch][slotIdx][l] != dsp->sampleRateGen) {
        compute_layer_eq(&dsp->layerEQ[ch][slotIdx][l], &dsp->layerParams[ch][slotIdx][l], dsp->sampleRate);
        dsp->cachedLayerSRGen[ch][slotIdx][l] = dsp->sampleRateGen;
    }
}

static void sync_sample_rt(DrumbaDSP *dsp, int32_t ch, int32_t slotIdx, int32_t l) {
    AtomicSampleRef *src = &dsp->sharedSamples[ch][slotIdx][l];
    uint32_t s1 = atomic_load_explicit(&src->seq, memory_order_acquire);
    if ((s1 & 1u) != 0u || s1 == dsp->cachedSampleSeq[ch][slotIdx][l]) return;

    DrumbaSampleRef tmp = src->data;
    atomic_thread_fence(memory_order_acquire);
    uint32_t s2 = atomic_load_explicit(&src->seq, memory_order_relaxed);
    if (s1 == s2) {
        dsp->samples[ch][slotIdx][l] = tmp;
        dsp->cachedSampleSeq[ch][slotIdx][l] = s1;
    }
}

// MARK: - Voice Control (Audio Thread Only)

static void begin_voice_fadeout(DrumbaDSP *dsp, DrumbaVoice *v) {
    if (!v->active || v->fadingOut) return;
    // Cancel pending unstarted delayed voices instantly
    if (v->delaySamplesRemaining > 0) {
        v->active = false;
        v->fadingOut = false;
        v->delaySamplesRemaining = 0;
        return;
    }
    int32_t fadeLen = (int32_t)(dsp->sampleRate * 0.002); // 2 ms anti-click fade
    if (fadeLen < 8) fadeLen = 8;
    v->fadingOut = true;
    v->fadePos = 0;
    v->fadeTotal = fadeLen;
}

static void stop_channel_voices_rt(DrumbaDSP *dsp, int32_t ch, bool hardImmediate) {
    for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
        for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
            DrumbaVoice *v = &dsp->voices[ch][l][vi];
            if (!v->active) continue;
            if (hardImmediate) {
                v->active = false;
                v->fadingOut = false;
                v->delaySamplesRemaining = 0;
            } else {
                begin_voice_fadeout(dsp, v);
            }
        }
    }
}

static void start_layer_voice_rt(
    DrumbaDSP *dsp,
    int32_t ch,
    int32_t slotIdx,
    int32_t l,
    float velocityGain
) {
    sync_layer_params_rt(dsp, ch, slotIdx, l);
    sync_sample_rt(dsp, ch, slotIdx, l);

    const DrumbaLayerParams *lp = &dsp->layerParams[ch][slotIdx][l];
    const DrumbaSampleRef *smp = &dsp->samples[ch][slotIdx][l];

    if (!lp->isEnabled || !smp->left || smp->frameCount < 2) {
        return;
    }

    int32_t totalFrames = smp->frameCount;
    int32_t startFrame = clampi_val((int32_t)((double)lp->trimStart * (double)totalFrames), 0, totalFrames - 2);
    int32_t endFrame = clampi_val((int32_t)((double)lp->trimEnd * (double)totalFrames), startFrame + 2, totalFrames);

    // Move any currently active primary voice into fade-out, pick an inactive or oldest fading slot
    DrumbaVoice *slot0 = &dsp->voices[ch][l][0];
    DrumbaVoice *slot1 = &dsp->voices[ch][l][1];

    DrumbaVoice *target = NULL;
    if (!slot0->active) {
        target = slot0;
    } else if (!slot1->active) {
        begin_voice_fadeout(dsp, slot0);
        target = slot1;
    } else if (slot0->fadingOut && !slot1->fadingOut) {
        begin_voice_fadeout(dsp, slot1);
        target = slot0;
    } else {
        begin_voice_fadeout(dsp, slot0);
        target = slot1;
    }

    double clampedOffsetMs = clampd_val((double)lp->offsetMs, 0.0, 500.0);
    int64_t delaySamples = (int64_t)llround((clampedOffsetMs / 1000.0) * dsp->sampleRate);

    memset(target, 0, sizeof(DrumbaVoice));
    target->active = true;
    target->fadingOut = false;
    target->slot = slotIdx;
    target->layer = l;
    target->delaySamplesRemaining = delaySamples;
    target->sample = *smp;
    target->startFrame = startFrame;
    target->endFrame = endFrame;
    target->reverse = lp->reverseEnabled;
    target->loop = lp->loopEnabled;
    target->readPos = lp->reverseEnabled ? (double)(endFrame - 1) : (double)startFrame;
    target->traversedSrcFrames = 0.0;
    target->velocityGain = velocityGain;
}

static void execute_cmd_rt(DrumbaDSP *dsp, const DrumbaCmd *cmd) {
    switch (cmd->type) {
        case CMD_TRIGGER_LAYERS: {
            int32_t ch = cmd->channel;
            int32_t slotIdx = cmd->slot;
            sync_channel_params_rt(dsp, ch);

            if (cmd->applyChoke) {
                int32_t grp = dsp->chParams[ch].chokeGroup;
                if (grp > 0) {
                    for (int32_t other = 0; other < DRUMBA_MAX_CHANNELS; other++) {
                        if (other == ch) continue;
                        sync_channel_params_rt(dsp, other);
                        if (dsp->chParams[other].chokeGroup == grp) {
                            stop_channel_voices_rt(dsp, other, false);
                        }
                    }
                }
            }

            if (cmd->monoRetrigger) {
                stop_channel_voices_rt(dsp, ch, false);
            }

            for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
                if ((cmd->layerMask & (1u << l)) != 0u) {
                    start_layer_voice_rt(dsp, ch, slotIdx, l, cmd->velocityGain);
                }
            }
            break;
        }

        case CMD_STOP_CHANNEL:
            stop_channel_voices_rt(dsp, cmd->channel, false);
            break;

        case CMD_STOP_LAYER:
            for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
                begin_voice_fadeout(dsp, &dsp->voices[cmd->channel][cmd->layer][vi]);
            }
            break;

        case CMD_STOP_SLOT_LAYER:
            // Hard-stop immediately so replaced/cleared sample buffers can be retired safely
            for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
                DrumbaVoice *v = &dsp->voices[cmd->channel][cmd->layer][vi];
                if (v->active && v->slot == cmd->slot) {
                    v->active = false;
                    v->fadingOut = false;
                    v->delaySamplesRemaining = 0;
                }
            }
            break;

        case CMD_STOP_ALL:
            for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
                stop_channel_voices_rt(dsp, ch, false);
            }
            break;
    }
}

// MARK: - Sub-Block Audio Render

static void render_subblock(
    DrumbaDSP *dsp,
    float **busLeft,
    float **busRight,
    int32_t busCount,
    int32_t startOffset,
    int32_t count,
    int32_t meterCh,
    float *chPeak,
    double *chSumSq,
    float *meterPeakLOut,
    float *meterPeakROut,
    double *meterSumSqLOut,
    double *meterSumSqROut
) {
    if (count <= 0) return;

    const double engineSR = dsp->sampleRate;
    const float smooth = dsp->paramSmoothCoeff;
    uint32_t ringWrite = atomic_load_explicit(&dsp->meterRingWritePos, memory_order_relaxed);

    for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
        sync_channel_params_rt(dsp, ch);

        bool anyActive = false;
        for (int32_t l = 0; l < DRUMBA_MAX_LAYERS && !anyActive; l++) {
            for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
                if (dsp->voices[ch][l][vi].active) {
                    anyActive = true;
                    break;
                }
            }
        }

        if (!anyActive) {
            dsp->smoothedGain[ch] = dsp->chParams[ch].gain;
            dsp->smoothedPan[ch] = dsp->chParams[ch].pan;

            if (ch == meterCh) {
                for (int32_t n = 0; n < count; n++) {
                    dsp->meterRing[(ringWrite + (uint32_t)n) & DRUMBA_METER_RING_MASK] = 0.0f;
                }
            }
            continue;
        }

        // Sync params for active voice slots on this channel
        for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
            for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
                DrumbaVoice *v = &dsp->voices[ch][l][vi];
                if (v->active) {
                    sync_layer_params_rt(dsp, ch, v->slot, l);
                }
            }
        }

        const DrumbaChannelParams *cp = &dsp->chParams[ch];
        int32_t busIdx = 0;
        if (busCount > 1 && cp->outputBus >= 0 && cp->outputBus < busCount &&
            busLeft[cp->outputBus] != NULL && busRight[cp->outputBus] != NULL) {
            busIdx = cp->outputBus;
        }

        float *outL = busLeft[busIdx] + startOffset;
        float *outR = busRight[busIdx] + startOffset;

        const float targetGain = cp->gain;
        const float targetPan = clampf_val(cp->pan, -1.0f, 1.0f);
        float curGain = dsp->smoothedGain[ch];
        float curPan = dsp->smoothedPan[ch];

        for (int32_t n = 0; n < count; n++) {
            curGain += (targetGain - curGain) * smooth;
            curPan += (targetPan - curPan) * smooth;

            float chL = 0.0f;
            float chR = 0.0f;

            for (int32_t l = 0; l < DRUMBA_MAX_LAYERS; l++) {
                for (int32_t vi = 0; vi < DRUMBA_VOICES_PER_LAYER; vi++) {
                    DrumbaVoice *v = &dsp->voices[ch][l][vi];
                    if (!v->active) continue;

                    const DrumbaLayerParams *lp = &dsp->layerParams[ch][v->slot][l];
                    const LayerEQSet *eq = &dsp->layerEQ[ch][v->slot][l];

                    // Respect live layer power bypass
                    if (!lp->isEnabled && !v->fadingOut) {
                        begin_voice_fadeout(dsp, v);
                        if (!v->active) continue;
                    }

                    // Sample-accurate delayed trigger countdown (Offset 0..500 ms)
                    if (v->delaySamplesRemaining > 0) {
                        v->delaySamplesRemaining -= 1;
                        continue;
                    }

                    // Live trim bounds (keeps active loops responsive when dragging START/END)
                    int32_t totalFrames = v->sample.frameCount;
                    int32_t lo = clampi_val((int32_t)((double)lp->trimStart * (double)totalFrames), 0, totalFrames - 2);
                    int32_t hi = clampi_val((int32_t)((double)lp->trimEnd * (double)totalFrames), lo + 2, totalFrames);
                    int32_t hiIdx = hi - 1;
                    double trimmedLen = (double)(hi - lo);

                    // Pitch / sample-rate varispeed ratio
                    double pitchRatio = (lp->pitchEnabled && fabsf(lp->pitchSemitones) >= 0.01f)
                        ? pow(2.0, (double)lp->pitchSemitones / 12.0)
                        : 1.0;
                    double srcSR = (v->sample.sampleRate > 1.0) ? v->sample.sampleRate : 44100.0;
                    double step = (srcSR / engineSR) * pitchRatio;

                    // Interpolate stereo sample
                    const float *sL = v->sample.left;
                    const float *sR = v->sample.right ? v->sample.right : sL;
                    float sampleL = hermite_sample(sL, lo, hiIdx, v->readPos);
                    float sampleR = (sR == sL) ? sampleL : hermite_sample(sR, lo, hiIdx, v->readPos);

                    // Live One-Shot AHD Envelope (Attack -> Hold -> Decay in source frames)
                    float env = 1.0f;
                    double minAttackSrc = (lo > 0 || v->reverse) ? (srcSR * 0.0004) : 0.0;
                    double attackSrc = ((double)lp->attackMs / 1000.0) * srcSR;
                    if (attackSrc < minAttackSrc) attackSrc = minAttackSrc;
                    if (attackSrc > trimmedLen) attackSrc = trimmedLen;

                    if (attackSrc > 1.0 && v->traversedSrcFrames < attackSrc) {
                        env *= (float)(v->traversedSrcFrames / attackSrc);
                    }

                    double maxHoldSrc = trimmedLen - attackSrc;
                    if (maxHoldSrc < 0.0) maxHoldSrc = 0.0;
                    double holdSrc = ((double)lp->holdMs / 1000.0) * srcSR;
                    if (holdSrc < 0.0) holdSrc = 0.0;
                    if (holdSrc > maxHoldSrc) holdSrc = maxHoldSrc;

                    bool finishedByDecay = false;
                    if (!v->loop && !lp->isFullDecay) {
                        double decayStart = attackSrc + holdSrc;
                        double availDecay = trimmedLen - decayStart;
                        if (availDecay < 0.0) availDecay = 0.0;

                        if (availDecay >= 16.0) {
                            double reqDecay = ((double)lp->decayMs / 1000.0) * srcSR;
                            double decayFrames = reqDecay;
                            if (decayFrames < 16.0) decayFrames = 16.0;
                            if (decayFrames > availDecay) decayFrames = availDecay;

                            if (v->traversedSrcFrames >= decayStart) {
                                double p = (v->traversedSrcFrames - decayStart) / decayFrames;
                                if (p >= 1.0) {
                                    env = 0.0f;
                                    finishedByDecay = true;
                                } else {
                                    env *= powf((float)(1.0 - p), 2.2f);
                                }
                            }
                        }
                    }

                    // 0.5 ms safety edge de-click at the end of non-looping hits
                    if (!v->loop) {
                        double remaining = trimmedLen - v->traversedSrcFrames;
                        double tailFade = srcSR * 0.0005;
                        if (tailFade < 16.0) tailFade = 16.0;
                        if (tailFade > trimmedLen * 0.5) tailFade = trimmedLen * 0.5;
                        if (remaining < tailFade && tailFade > 1.0) {
                            float tf = clampf_val((float)(remaining / tailFade), 0.0f, 1.0f);
                            env *= tf;
                        }
                    }

                    // Anti-click fade-out on retrigger / choke / stop
                    if (v->fadingOut) {
                        float fade = 1.0f - ((float)v->fadePos / (float)(v->fadeTotal > 0 ? v->fadeTotal : 1));
                        env *= clampf_val(fade, 0.0f, 1.0f);
                        v->fadePos += 1;
                        if (v->fadePos >= v->fadeTotal) {
                            v->active = false;
                            v->fadingOut = false;
                        }
                    }

                    float gain = env * v->velocityGain * eq->gainTrimLinear;
                    sampleL *= gain;
                    sampleR *= gain;

                    if (eq->eqActive) {
                        biquad_process_stereo(&eq->bands[0], &v->eqState[0], &sampleL, &sampleR);
                        biquad_process_stereo(&eq->bands[1], &v->eqState[1], &sampleL, &sampleR);
                        biquad_process_stereo(&eq->bands[2], &v->eqState[2], &sampleL, &sampleR);
                    }

                    chL += sampleL;
                    chR += sampleR;

                    // Advance playhead
                    if (finishedByDecay) {
                        v->active = false;
                    } else if (v->active) {
                        v->traversedSrcFrames += step;
                        if (v->reverse) {
                            v->readPos -= step;
                            if (v->readPos < (double)lo) {
                                if (v->loop && lp->loopEnabled) {
                                    double overshoot = (double)lo - v->readPos;
                                    v->readPos = (double)hi - fmod(overshoot, trimmedLen) - 1.0;
                                    if (v->readPos < (double)lo) v->readPos = (double)hiIdx;
                                } else {
                                    v->active = false;
                                }
                            }
                        } else {
                            v->readPos += step;
                            if (v->readPos >= (double)hi) {
                                if (v->loop && lp->loopEnabled) {
                                    double overshoot = v->readPos - (double)hi;
                                    v->readPos = (double)lo + fmod(overshoot, trimmedLen);
                                } else {
                                    v->active = false;
                                }
                            }
                        }
                    }
                }
            }

            // Constant-power pan (0.0 = unity 1.0 on both L & R)
            float angle = (curPan + 1.0f) * (float)(M_PI * 0.25);
            float panL = cosf(angle) * (float)M_SQRT2;
            float panR = sinf(angle) * (float)M_SQRT2;

            float postL = chL * curGain * panL;
            float postR = chR * curGain * panR;

            outL[n] += postL;
            outR[n] += postR;

            // Per-channel mini VU accumulation
            float absL = fabsf(postL);
            float absR = fabsf(postR);
            float maxLR = fmaxf(absL, absR);
            if (maxLR > chPeak[ch]) chPeak[ch] = maxLR;
            float mono = 0.5f * (postL + postR);
            chSumSq[ch] += (double)mono * (double)mono;

            // Selected channel stereo L/R strip meter + Pre-EQ FFT ring buffer
            if (ch == meterCh) {
                dsp->meterRing[(ringWrite + (uint32_t)n) & DRUMBA_METER_RING_MASK] = mono;
                if (absL > *meterPeakLOut) *meterPeakLOut = absL;
                if (absR > *meterPeakROut) *meterPeakROut = absR;
                *meterSumSqLOut += (double)postL * (double)postL;
                *meterSumSqROut += (double)postR * (double)postR;
            }
        }

        dsp->smoothedGain[ch] = curGain;
        dsp->smoothedPan[ch] = curPan;
    }

    atomic_store_explicit(&dsp->meterRingWritePos, ringWrite + (uint32_t)count, memory_order_release);
}

// MARK: - Top-Level Real-Time Render Entry Points

void drumba_dsp_render_multibus(
    DrumbaDSP *dsp,
    float **busLeft,
    float **busRight,
    int32_t busCount,
    int32_t frameCount
) {
    if (!dsp || !busLeft || !busRight || busCount <= 0 || frameCount <= 0) return;

    uint64_t tStart = mach_absolute_time();

    // Clear all provided output buses
    for (int32_t b = 0; b < busCount; b++) {
        if (busLeft[b]) memset(busLeft[b], 0, (size_t)frameCount * sizeof(float));
        if (busRight[b]) memset(busRight[b], 0, (size_t)frameCount * sizeof(float));
    }

    // Handle meter channel switch reset safely on audio thread
    if (atomic_exchange_explicit(&dsp->meterResetPending, false, memory_order_acquire)) {
        memset(dsp->meterRing, 0, sizeof(dsp->meterRing));
        dsp->meterSmoothedL = 0.0f;
        dsp->meterSmoothedR = 0.0f;
        atomic_store_explicit(&dsp->meterLevelBitsL, 0, memory_order_relaxed);
        atomic_store_explicit(&dsp->meterLevelBitsR, 0, memory_order_relaxed);
    }

    // Drain pending commands into stack buffer
    DrumbaCmd pending[DRUMBA_MAX_SUBBLOCK_CMDS];
    int32_t pendingCount = 0;
    uint32_t tail = atomic_load_explicit(&dsp->cmdTail, memory_order_relaxed);
    uint32_t head = atomic_load_explicit(&dsp->cmdHead, memory_order_acquire);

    while (tail != head && pendingCount < DRUMBA_MAX_SUBBLOCK_CMDS) {
        DrumbaCmd c = dsp->cmdQueue[tail & DRUMBA_CMD_QUEUE_MASK];
        if (c.sampleOffset < 0) c.sampleOffset = 0;
        if (c.sampleOffset >= frameCount) c.sampleOffset = frameCount - 1;
        pending[pendingCount++] = c;
        tail += 1;
    }
    atomic_store_explicit(&dsp->cmdTail, tail, memory_order_release);

    int32_t meterCh = atomic_load_explicit(&dsp->meterChannel, memory_order_relaxed);
    float chPeak[DRUMBA_MAX_CHANNELS];
    double chSumSq[DRUMBA_MAX_CHANNELS];
    memset(chPeak, 0, sizeof(chPeak));
    memset(chSumSq, 0, sizeof(chSumSq));

    float blockPeakL = 0.0f;
    float blockPeakR = 0.0f;
    double blockSumSqL = 0.0;
    double blockSumSqR = 0.0;

    // Sample-accurate sub-block rendering around command timestamps
    int32_t cursor = 0;
    while (cursor < frameCount) {
        int32_t nextEventOffset = frameCount;
        for (int32_t i = 0; i < pendingCount; i++) {
            if (pending[i].type == 0) continue;
            if (pending[i].sampleOffset <= cursor) {
                execute_cmd_rt(dsp, &pending[i]);
                pending[i].type = 0;
            } else if (pending[i].sampleOffset < nextEventOffset) {
                nextEventOffset = pending[i].sampleOffset;
            }
        }

        int32_t slice = nextEventOffset - cursor;
        render_subblock(
            dsp,
            busLeft,
            busRight,
            busCount,
            cursor,
            slice,
            meterCh,
            chPeak,
            chSumSq,
            &blockPeakL,
            &blockPeakR,
            &blockSumSqL,
            &blockSumSqR
        );
        cursor += slice;
    }

    // Apply safety peak limiter to Main Bus (bus 0)
    if (busLeft[0] && busRight[0]) {
        float *mL = busLeft[0];
        float *mR = busRight[0];
        float g = dsp->limiterGain;
        const float rel = dsp->limiterReleaseCoeff;
        const float thresh = 0.98f;

        for (int32_t n = 0; n < frameCount; n++) {
            float l = mL[n];
            float r = mR[n];
            float peak = fmaxf(fabsf(l), fabsf(r));
            float targetG = (peak > thresh) ? (thresh / peak) : 1.0f;

            if (targetG < g) {
                g = targetG; // Instant peak catch
            } else {
                g = targetG + (g - targetG) * rel;
            }

            float outL = l * g;
            float outR = r * g;

            // Soft clip ceiling guard
            if (outL > 1.0f || outL < -1.0f) outL = tanhf(outL);
            if (outR > 1.0f || outR < -1.0f) outR = tanhf(outR);

            mL[n] = outL;
            mR[n] = outR;
        }
        dsp->limiterGain = g;
    }

    // Update stereo L/R strip meter and all 16 channel mini VU meters
    double blockSec = (double)frameCount / dsp->sampleRate;
    float meterDecay = expf((float)(-blockSec / 0.14)); // ~140 ms smooth LED release

    float levelL = smooth_meter_level(&dsp->meterSmoothedL, blockPeakL, blockSumSqL, frameCount, meterDecay);
    float levelR = smooth_meter_level(&dsp->meterSmoothedR, blockPeakR, blockSumSqR, frameCount, meterDecay);
    atomic_store_explicit(&dsp->meterLevelBitsL, float_to_u32(levelL), memory_order_relaxed);
    atomic_store_explicit(&dsp->meterLevelBitsR, float_to_u32(levelR), memory_order_relaxed);

    for (int32_t ch = 0; ch < DRUMBA_MAX_CHANNELS; ch++) {
        float chLevel = smooth_meter_level(&dsp->channelMeterSmoothed[ch], chPeak[ch], chSumSq[ch], frameCount, meterDecay);
        atomic_store_explicit(&dsp->channelMeterBits[ch], float_to_u32(chLevel), memory_order_relaxed);
    }

    // Update real-time DSP load % (render wall time / audio buffer time budget)
    uint64_t tEnd = mach_absolute_time();
    if (dsp->timebase.denom > 0 && blockSec > 0.0) {
        double elapsedNs = (double)(tEnd - tStart) * ((double)dsp->timebase.numer / (double)dsp->timebase.denom);
        float instantLoad = (float)((elapsedNs * 1e-9) / blockSec);
        if (instantLoad > dsp->dspLoadSmoothed) {
            dsp->dspLoadSmoothed = dsp->dspLoadSmoothed * 0.65f + instantLoad * 0.35f;
        } else {
            dsp->dspLoadSmoothed = dsp->dspLoadSmoothed * 0.94f + instantLoad * 0.06f;
        }
        atomic_store_explicit(&dsp->dspLoadBits, float_to_u32(dsp->dspLoadSmoothed), memory_order_relaxed);
    }

    atomic_fetch_add_explicit(&dsp->renderEpoch, 1, memory_order_release);
}

void drumba_dsp_render_stereo(DrumbaDSP *dsp, float *outLeft, float *outRight, int32_t frameCount) {
    float *busL[1] = { outLeft };
    float *busR[1] = { outRight };
    drumba_dsp_render_multibus(dsp, busL, busR, 1, frameCount);
}

// MARK: - Lock-Free Metering & Telemetry Readers

void drumba_dsp_set_meter_channel(DrumbaDSP *dsp, int32_t channel) {
    if (!dsp || channel < 0 || channel >= DRUMBA_MAX_CHANNELS) return;
    int32_t prev = atomic_exchange_explicit(&dsp->meterChannel, channel, memory_order_relaxed);
    if (prev != channel) {
        atomic_store_explicit(&dsp->meterResetPending, true, memory_order_release);
    }
}

void drumba_dsp_read_meter_stereo(const DrumbaDSP *dsp, float *outLeft, float *outRight) {
    if (!dsp) {
        if (outLeft) *outLeft = 0.0f;
        if (outRight) *outRight = 0.0f;
        return;
    }
    uint32_t bitsL = atomic_load_explicit(&((DrumbaDSP *)dsp)->meterLevelBitsL, memory_order_relaxed);
    uint32_t bitsR = atomic_load_explicit(&((DrumbaDSP *)dsp)->meterLevelBitsR, memory_order_relaxed);
    if (outLeft) *outLeft = u32_to_float(bitsL);
    if (outRight) *outRight = u32_to_float(bitsR);
}

float drumba_dsp_read_meter_level(const DrumbaDSP *dsp) {
    float l = 0.0f, r = 0.0f;
    drumba_dsp_read_meter_stereo(dsp, &l, &r);
    return fmaxf(l, r);
}

void drumba_dsp_read_channel_meters(const DrumbaDSP *dsp, float *outLevels, int32_t count) {
    if (!dsp || !outLevels || count <= 0) return;
    int32_t n = (count > DRUMBA_MAX_CHANNELS) ? DRUMBA_MAX_CHANNELS : count;
    for (int32_t ch = 0; ch < n; ch++) {
        uint32_t bits = atomic_load_explicit(&((DrumbaDSP *)dsp)->channelMeterBits[ch], memory_order_relaxed);
        outLevels[ch] = u32_to_float(bits);
    }
}

int32_t drumba_dsp_read_meter_ring(const DrumbaDSP *dsp, float *dest, int32_t count) {
    if (!dsp || !dest || count <= 0) return 0;
    int32_t n = (count > DRUMBA_METER_RING_SIZE) ? DRUMBA_METER_RING_SIZE : count;
    uint32_t writePos = atomic_load_explicit(&((DrumbaDSP *)dsp)->meterRingWritePos, memory_order_acquire);
    uint32_t start = writePos - (uint32_t)n;

    for (int32_t i = 0; i < n; i++) {
        dest[i] = dsp->meterRing[(start + (uint32_t)i) & DRUMBA_METER_RING_MASK];
    }
    return n;
}

float drumba_dsp_read_dsp_load(const DrumbaDSP *dsp) {
    if (!dsp) return 0.0f;
    uint32_t bits = atomic_load_explicit(&((DrumbaDSP *)dsp)->dspLoadBits, memory_order_relaxed);
    return u32_to_float(bits);
}

uint64_t drumba_dsp_render_epoch(const DrumbaDSP *dsp) {
    if (!dsp) return 0;
    return atomic_load_explicit(&((DrumbaDSP *)dsp)->renderEpoch, memory_order_acquire);
}