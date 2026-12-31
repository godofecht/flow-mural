/* Joins a plugin written in Flow (plug.h) to cplug, which speaks CLAP, VST3 and Audio Unit. */
#include "plug.h"

#include <cplug.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { QUEUE = 512 };

typedef struct {
    void* plug;
    /* Edits made in the editor, for the host. The sound thread passes them on. */
    CplugEvent edits[QUEUE];
    _Atomic uint32_t head, tail;
} Instance;

void* plug_of(void* instance) { return ((Instance*)instance)->plug; }

void plug_edit(void* instance, int32_t i, double value, int32_t phase) {
    Instance* in = instance;
    if (phase == 1) plug_set(in->plug, i, value); /* heard at once */
    uint32_t head = atomic_load(&in->head);
    if (head - atomic_load(&in->tail) >= QUEUE) return; /* no sound is running to take them */
    CplugEvent* e = &in->edits[head % QUEUE];
    e->parameter.type = phase == 0 ? CPLUG_EVENT_PARAM_CHANGE_BEGIN : phase == 1 ? CPLUG_EVENT_PARAM_CHANGE_UPDATE : CPLUG_EVENT_PARAM_CHANGE_END;
    e->parameter.idx = (uint32_t)i;
    e->parameter.value = value;
    atomic_store(&in->head, head + 1);
}

void cplug_libraryLoad(void) {}
void cplug_libraryUnload(void) {}

void* cplug_createPlugin(void) {
    Instance* in = calloc(1, sizeof(Instance));
    if (in) in->plug = plug_new();
    return in;
}

void cplug_destroyPlugin(void* p) {
    if (!p) return;
    plug_gone(p);
    plug_free(plug_of(p));
    free(p);
}

uint32_t cplug_getInputBusChannelCount(void* p, uint32_t bus) { (void)p; return bus < CPLUG_NUM_INPUT_BUSSES ? 2 : 0; }
uint32_t cplug_getOutputBusChannelCount(void* p, uint32_t bus) { (void)p; return bus == 0 ? 2 : 0; }
const char* cplug_getInputBusName(void* p, uint32_t i) { (void)p; (void)i; return "Side input"; }
const char* cplug_getOutputBusName(void* p, uint32_t i) { (void)p; (void)i; return "Output"; }
uint32_t cplug_getLatencyInSamples(void* p) { (void)p; return 0; }
uint32_t cplug_getTailInSamples(void* p) { return (uint32_t)plug_tail(plug_of(p)); }
void cplug_setSampleRateAndBlockSize(void* p, double rate, uint32_t most) { (void)most; plug_rate(plug_of(p), rate); }

/* There is no latency, so there is none to announce. */
void cplug_ext_set_latency_notifier(void* p, void (*tell)(void*), void* to) { (void)p; (void)tell; (void)to; }

/* ---- parameters ---- */

const char* cplug_getParameterModule(void* p, uint32_t i) { (void)p; (void)i; return ""; }

static int known(uint32_t i) { return i < CPLUG_NUM_PARAMS; }

static double within(uint32_t i, double v) {
    double r[4];
    plug_param_range((int32_t)i, r);
    if (!(v >= r[0])) return r[0];
    if (v > r[1]) return r[1];
    return r[3] == 1.0 ? (v >= 0.5 ? 1.0 : 0.0) : r[3] == 2.0 ? floor(v + 0.5) : v;
}

uint32_t cplug_getParameterFlags(void* p, uint32_t i) {
    (void)p;
    if (!known(i)) return 0;
    double r[4];
    plug_param_range((int32_t)i, r);
    return CPLUG_FLAG_PARAMETER_IS_AUTOMATABLE | (r[3] == 1.0 ? CPLUG_FLAG_PARAMETER_IS_BOOL : r[3] == 2.0 ? CPLUG_FLAG_PARAMETER_IS_INTEGER : 0);
}

void cplug_getParameterRange(void* p, uint32_t i, double* least, double* most) {
    (void)p;
    double r[4] = { 0, 1, 0, 0 };
    if (known(i)) plug_param_range((int32_t)i, r);
    *least = r[0];
    *most = r[1];
}

const char* cplug_getParameterName(void* p, uint32_t i) { (void)p; return known(i) ? plug_param_name((int32_t)i) : ""; }
double cplug_getParameterValue(void* p, uint32_t i) { return known(i) ? plug_get(plug_of(p), (int32_t)i) : 0.0; }

double cplug_getDefaultParameterValue(void* p, uint32_t i) {
    (void)p;
    double r[4] = { 0, 1, 0, 0 };
    if (known(i)) plug_param_range((int32_t)i, r);
    return r[2];
}

void cplug_setParameterValue(void* p, uint32_t i, double v) {
    if (known(i)) plug_set(plug_of(p), (int32_t)i, within(i, v));
}

double cplug_denormaliseParameterValue(void* p, uint32_t i, double v) {
    double a, b;
    cplug_getParameterRange(p, i, &a, &b);
    return known(i) ? within(i, a + v * (b - a)) : v;
}

double cplug_normaliseParameterValue(void* p, uint32_t i, double v) {
    double a, b;
    cplug_getParameterRange(p, i, &a, &b);
    v = (v - a) / (b - a);
    return v < 0.0 ? 0.0 : v > 1.0 ? 1.0 : v;
}

double cplug_parameterStringToValue(void* p, uint32_t i, const char* text) {
    (void)p;
    return known(i) && text ? within(i, plug_param_parse((int32_t)i, text)) : 0.0;
}

void cplug_parameterValueToString(void* p, uint32_t i, char* out, size_t size, double v) {
    (void)p;
    if (size) out[0] = 0;
    if (known(i)) plug_param_text((int32_t)i, v, (uint8_t*)out, (int32_t)size);
}

/* ---- state: eight bytes that name the plugin, then the numbers ---- */

static size_t state_bytes(void) { return 8 + sizeof(double) * (size_t)plug_state_size(); }

static void state_mark(char* out) {
    memcpy(out, plug_info(4), 4);
    memcpy(out + 4, plug_info(5), 4);
}

void cplug_saveState(void* p, const void* ctx, cplug_writeProc write) {
    size_t size = state_bytes(), at = 0;
    char* all = calloc(1, size);
    if (!all) return;
    state_mark(all);
    plug_state_save(plug_of(p), (double*)(void*)(all + 8));
    while (at < size) {
        int64_t n = write(ctx, all + at, size - at);
        if (n <= 0) break;
        at += (size_t)n;
    }
    free(all);
}

bool cplug_loadStateChecked(void* p, const void* ctx, cplug_readProc read) {
    size_t size = state_bytes(), at = 0;
    char mark[8];
    char* all = calloc(1, size + 1); /* one more, so a longer state shows */
    if (!all) return false;
    while (at < size + 1) {
        int64_t n = read(ctx, all + at, size + 1 - at);
        if (n <= 0) break;
        at += (size_t)n;
    }
    state_mark(mark);
    bool good = at > 8 && at <= size && at % sizeof(double) == 0 && memcmp(all, mark, 8) == 0 &&
                plug_state_load(plug_of(p), (const double*)(const void*)(all + 8), (int32_t)((at - 8) / sizeof(double)));
    free(all);
    return good;
}

void cplug_loadState(void* p, const void* ctx, cplug_readProc read) { cplug_loadStateChecked(p, ctx, read); }

/* ---- sound ---- */

void cplug_process(void* p, CplugProcessContext* ctx) {
    Instance* in = p;
    void* plug = in->plug;
    while (atomic_load(&in->tail) != atomic_load(&in->head)) {
        ctx->enqueueEvent(ctx, &in->edits[atomic_load(&in->tail) % QUEUE], 0);
        atomic_fetch_add(&in->tail, 1);
    }
    bool plays = (ctx->flags & CPLUG_FLAG_TRANSPORT_IS_PLAYING) && (ctx->flags & CPLUG_FLAG_TRANSPORT_HAS_PLAYHEAD_BEATS);
    plug_time(plug, ctx->flags & CPLUG_FLAG_TRANSPORT_HAS_BPM ? ctx->bpm : 0.0, ctx->playheadBeats, plays);
    float** out = ctx->getAudioOutput(ctx, 0);
    float** side = CPLUG_NUM_INPUT_BUSSES ? ctx->getAudioInput(ctx, 0) : NULL;
    float* side_l = side ? side[0] : NULL;
    float* side_r = side_l ? side[1] : NULL;
    CplugEvent e;
    uint32_t at = 0;
    while (ctx->dequeueEvent(ctx, &e, at)) {
        switch (e.type) {
        case CPLUG_EVENT_PROCESS_AUDIO: {
            uint32_t end = e.processAudio.endFrame < ctx->numFrames ? e.processAudio.endFrame : ctx->numFrames;
            if (out && out[0] && out[1] && end > at)
                plug_render(plug, out[0] + at, out[1] + at, side_l ? side_l + at : NULL, side_r ? side_r + at : NULL, (int32_t)(end - at));
            if (end > at) at = end;
            break;
        }
        case CPLUG_EVENT_PARAM_CHANGE_UPDATE: cplug_setParameterValue(p, e.parameter.idx, e.parameter.value); break;
        case CPLUG_EVENT_NOTE_ON:
            /* A velocity of 0 is still a note in CLAP and VST3. */
            plug_on(plug, e.note.noteId, e.note.channel & 15, e.note.key & 127, e.note.velocity > 0 ? e.note.velocity : 1.0 / 127.0, e.note.tuningCents / 100.0);
            break;
        case CPLUG_EVENT_NOTE_OFF: plug_off(plug, e.note.noteId, e.note.channel, e.note.key, e.note.velocity); break;
        case CPLUG_EVENT_NOTE_EXPRESSION: {
            int what = e.expression.what;
            double v = e.expression.value;
            if (!isfinite(v)) break;
            if (what == 1 || what == 5) v = 2.0 * v - 1.0; /* these have a middle */
            plug_feel(plug, e.expression.noteId, e.expression.channel, e.expression.key, what, v);
            break;
        }
        case CPLUG_EVENT_MIDI:
            plug_midi(plug, 0x20000000 | (int64_t)e.midi.status << 16 | (e.midi.data1 & 127) << 8 | (e.midi.data2 & 127), 0);
            break;
        case CPLUG_EVENT_UMP: plug_midi(plug, e.ump.words[0], e.ump.words[1]); break;
        default: break;
        }
    }
}
