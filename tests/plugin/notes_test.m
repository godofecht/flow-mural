/* What reaches the notes of the VST3 and the Audio Unit: bends on their channels, several points in a
 * block, note expression, MPE and MIDI 2.0. notes_test Name.vst3 Name.component
 * A plugin without note expression is asked for the bends alone. */
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AudioUnit.h>
#import <Cocoa/Cocoa.h>
#include "formats.h"

enum { SECOND = 48000 };
static float l[SECOND], r[SECOND], sl[SECOND], sr[SECOND];

static double pitch(const float* a, int from, int to) {
    double first = -1, last = -1; int turns = -1;
    for (int i = from; i + 1 < to; i++)
        if (a[i] < 0 && a[i + 1] >= 0) {
            double at = i + a[i] / (a[i] - a[i + 1]);
            if (first < 0) first = at;
            last = at; turns++;
        }
    return turns > 0 ? turns * 48000.0 / (last - first) : 0;
}
static bool near(double hz, double semitones, const char* what) {
    double off = 1200 * log2(hz / 440) - 100 * semitones;
    bool ok = fabs(off) < 3;
    if (!ok) printf("%s: %.2f Hz is %.1f cents off\n", what, hz, off);
    return ok;
}

/* ---- the lists a VST3 host passes ---- */
static Steinberg_tresult SMTG_STDMETHODCALLTYPE no_query(void* t, const Steinberg_TUID i, void** o) { (void)t; (void)i; *o = NULL; return Steinberg_kNoInterface; }
static Steinberg_uint32 SMTG_STDMETHODCALLTYPE ref(void* t) { (void)t; return 1; }

static struct Steinberg_Vst_Event events[32];
static int event_count;
static Steinberg_int32 SMTG_STDMETHODCALLTYPE ev_count(void* t) { (void)t; return event_count; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE ev_get(void* t, Steinberg_int32 i, struct Steinberg_Vst_Event* e) { (void)t; *e = events[i]; return Steinberg_kResultOk; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE ev_add(void* t, struct Steinberg_Vst_Event* e) { (void)t; (void)e; return Steinberg_kResultFalse; }
static struct Steinberg_Vst_IEventListVtbl ev_calls = { no_query, ref, ref, ev_count, ev_get, ev_add };
static Steinberg_Vst_IEventList ev_list = { &ev_calls };

typedef struct { Steinberg_Vst_IParamValueQueueVtbl* lpVtbl; Steinberg_Vst_ParamID id; int n, at[4]; double v[4]; } Queue;
static Queue queues[32];
static int queue_count;
static Steinberg_Vst_ParamID SMTG_STDMETHODCALLTYPE q_id(void* t) { return ((Queue*)t)->id; }
static Steinberg_int32 SMTG_STDMETHODCALLTYPE q_count(void* t) { return ((Queue*)t)->n; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE q_get(void* t, Steinberg_int32 i, Steinberg_int32* at, Steinberg_Vst_ParamValue* v) { *at = ((Queue*)t)->at[i]; *v = ((Queue*)t)->v[i]; return Steinberg_kResultOk; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE q_add(void* t, Steinberg_int32 at, Steinberg_Vst_ParamValue v, Steinberg_int32* i) { (void)t; (void)at; (void)v; (void)i; return Steinberg_kResultFalse; }
static struct Steinberg_Vst_IParamValueQueueVtbl q_calls = { no_query, ref, ref, q_id, q_count, q_get, q_add };
static Steinberg_int32 SMTG_STDMETHODCALLTYPE ch_count(void* t) { (void)t; return queue_count; }
static struct Steinberg_Vst_IParamValueQueue* SMTG_STDMETHODCALLTYPE ch_get(void* t, Steinberg_int32 i) { (void)t; return (void*)&queues[i]; }
static struct Steinberg_Vst_IParamValueQueue* SMTG_STDMETHODCALLTYPE ch_add(void* t, const Steinberg_Vst_ParamID* id, Steinberg_int32* i) { (void)t; (void)id; (void)i; return NULL; }
static struct Steinberg_Vst_IParameterChangesVtbl ch_calls = { no_query, ref, ref, ch_count, ch_get, ch_add };
static Steinberg_Vst_IParameterChanges ch_list = { &ch_calls };

static void change(uint32_t id, int at, double v) {
    Queue* q = &queues[queue_count++];
    *q = (Queue){ &q_calls, id, 1, { at }, { v } };
}
static void note_on(int at, int id, int channel, int key, float cents) {
    struct Steinberg_Vst_Event e = { .sampleOffset = at, .type = Steinberg_Vst_Event_EventTypes_kNoteOnEvent };
    e.Steinberg_Vst_Event_noteOn.channel = (int16_t)channel;
    e.Steinberg_Vst_Event_noteOn.pitch = (int16_t)key;
    e.Steinberg_Vst_Event_noteOn.noteId = id;
    e.Steinberg_Vst_Event_noteOn.velocity = 0.8f;
    e.Steinberg_Vst_Event_noteOn.tuning = cents;
    events[event_count++] = e;
}
static void express(int at, int id, uint32_t type, double v) {
    struct Steinberg_Vst_Event e = { .sampleOffset = at, .type = Steinberg_Vst_Event_EventTypes_kNoteExpressionValueEvent };
    e.Steinberg_Vst_Event_noteExpressionValue.typeId = type;
    e.Steinberg_Vst_Event_noteExpressionValue.noteId = id;
    e.Steinberg_Vst_Event_noteExpressionValue.value = v;
    events[event_count++] = e;
}

/* ---- VST3: a new plugin for each case ---- */
typedef struct { Steinberg_Vst_IComponent* c; Steinberg_Vst_IAudioProcessor* a; Steinberg_Vst_IEditController* e; Steinberg_Vst_IMidiMapping* m; } Plug;
static Plug plug_open(CFBundleRef lib) {
    Plug p = { vst3_component(lib) };
    CHECK(p.c->lpVtbl->queryInterface(p.c, Steinberg_Vst_IAudioProcessor_iid, (void**)&p.a) == Steinberg_kResultOk);
    CHECK(p.c->lpVtbl->queryInterface(p.c, Steinberg_Vst_IEditController_iid, (void**)&p.e) == Steinberg_kResultOk);
    CHECK(p.e->lpVtbl->queryInterface(p.e, Steinberg_Vst_IMidiMapping_iid, (void**)&p.m) == Steinberg_kResultOk);
    struct Steinberg_Vst_ProcessSetup setup = { 0, Steinberg_Vst_SymbolicSampleSizes_kSample32, SECOND, 48000 };
    CHECK(p.a->lpVtbl->setupProcessing(p.a, &setup) == Steinberg_kResultOk);
    CHECK(p.c->lpVtbl->setActive(p.c, 1) == Steinberg_kResultOk);
    return p;
}
static void plug_shut(Plug* p) {
    p->c->lpVtbl->setActive(p->c, 0);
    p->m->lpVtbl->release(p->m);
    p->e->lpVtbl->release(p->e);
    p->a->lpVtbl->release(p->a);
    p->c->lpVtbl->terminate(p->c);
    p->c->lpVtbl->release(p->c);
}
/* One second as one block. */
static void plug_play(Plug* p) {
    float *out[2] = { l, r }, *side[2] = { sl, sr };
    struct Steinberg_Vst_AudioBusBuffers o = { .numChannels = 2 }, i = { .numChannels = 2 };
    o.Steinberg_Vst_AudioBusBuffers_channelBuffers32 = out;
    i.Steinberg_Vst_AudioBusBuffers_channelBuffers32 = side;
    struct Steinberg_Vst_ProcessData d = { .symbolicSampleSize = Steinberg_Vst_SymbolicSampleSizes_kSample32, .numSamples = SECOND, .numInputs = 1, .numOutputs = 1, .inputs = &i, .outputs = &o, .inputEvents = &ev_list, .inputParameterChanges = &ch_list };
    CHECK(p->a->lpVtbl->process(p->a, &d) == Steinberg_kResultOk);
    event_count = queue_count = 0;
}
static uint32_t controller(Plug* p, int channel, int number) {
    Steinberg_Vst_ParamID id = 0;
    CHECK(p->m->lpVtbl->getMidiControllerAssignment(p->m, 0, (int16_t)channel, (int16_t)number, &id) == Steinberg_kResultOk);
    return id;
}
enum { BEND = Steinberg_Vst_ControllerNumbers_kPitchBend, TOUCH = Steinberg_Vst_ControllerNumbers_kAfterTouch };

static bool plain; /* the plugin's own shape is set to a sine first */
static void smooth(void) { if (plain) { change(1, 0, 0); change(2, 0, 0); } }

static void vst3_channels(CFBundleRef lib) {
    Plug p = plug_open(lib);
    static uint32_t ids[16 * 130];
    int same = 0, low = 0, params = p.e->lpVtbl->getParameterCount(p.e);
    for (int i = 0; i < 16 * 130; i++) {
        ids[i] = controller(&p, i / 130, i % 130);
        for (int n = 0; n < i; n++) same += ids[n] == ids[i];
    }
    for (int i = 0; i < params; i++) {
        struct Steinberg_Vst_ParameterInfo info;
        p.e->lpVtbl->getParameterInfo(p.e, i, &info);
        for (int n = 0; n < 16 * 130; n++) low += ids[n] == info.id;
    }
    printf("VST3: %d controllers share an id, %d have that of a parameter\n", same, low);
    CHECK(same == 0 && low == 0);

    /* A bend on the third channel reaches its note, and leaves the first channel's alone. */
    smooth(); change(controller(&p, 2, BEND), 0, 1); note_on(0, 1, 2, 69, 0);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), 2, "VST3 bend on channel 3"));
    plug_shut(&p);

    /* Two points in one block. */
    p = plug_open(lib);
    smooth(); note_on(0, 1, 0, 69, 0);
    plug_play(&p);
    change(controller(&p, 0, BEND), 0, 1);
    queues[0].n = 2; queues[0].at[1] = SECOND / 2; queues[0].v[1] = 8192 / 16383.0;
    plug_play(&p);
    CHECK(near(pitch(l, SECOND / 4, SECOND / 2), 2, "VST3 first point"));
    CHECK(near(pitch(l, SECOND * 3 / 4, SECOND), 0, "VST3 second point"));
    plug_shut(&p);

    /* A host that tells the controller alone. */
    p = plug_open(lib);
    smooth(); note_on(0, 1, 0, 69, 0);
    CHECK(p.e->lpVtbl->setParamNormalized(p.e, controller(&p, 0, BEND), 0) == Steinberg_kResultOk);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), -2, "VST3 bend by the controller"));
    plug_shut(&p);
}

static bool vst3_expression(CFBundleRef lib) {
    Plug p = plug_open(lib);
    Steinberg_Vst_INoteExpressionController* x = NULL;
    Steinberg_Vst_INoteExpressionPhysicalUIMapping* f = NULL;
    p.e->lpVtbl->queryInterface(p.e, Steinberg_Vst_INoteExpressionController_iid, (void**)&x);
    p.e->lpVtbl->queryInterface(p.e, Steinberg_Vst_INoteExpressionPhysicalUIMapping_iid, (void**)&f);
    if (!x) { CHECK(!f); plug_shut(&p); return false; }
    CHECK(x->lpVtbl->getNoteExpressionCount(x, 0, 0) == 7 && x->lpVtbl->getNoteExpressionCount(x, 1, 0) == 0);
    uint32_t press = 0;
    for (int i = 0; i < 7; i++) {
        struct Steinberg_Vst_NoteExpressionTypeInfo info;
        CHECK(x->lpVtbl->getNoteExpressionInfo(x, 0, 0, i, &info) == Steinberg_kResultOk && info.title[0]);
        if (i == 6) press = info.typeId;
        Steinberg_Vst_String128 words; double back = -1;
        CHECK(x->lpVtbl->getNoteExpressionStringByValue(x, 0, 0, info.typeId, 0.75, words) == Steinberg_kResultOk);
        CHECK(x->lpVtbl->getNoteExpressionValueByString(x, 0, 0, info.typeId, words, &back) == Steinberg_kResultOk && fabs(back - 0.75) < 0.001);
    }
    struct Steinberg_Vst_PhysicalUIMap ways[3] = { { Steinberg_Vst_PhysicalUITypeIDs_kPUIXMovement, 9 }, { Steinberg_Vst_PhysicalUITypeIDs_kPUIYMovement, 9 }, { Steinberg_Vst_PhysicalUITypeIDs_kPUIPressure, 9 } };
    struct Steinberg_Vst_PhysicalUIMapList list = { 3, ways };
    CHECK(f && f->lpVtbl->getPhysicalUIMapping(f, 0, 0, &list) == Steinberg_kResultOk);
    CHECK(ways[0].noteExpressionTypeID == Steinberg_Vst_NoteExpressionTypeIDs_kTuningTypeID && ways[1].noteExpressionTypeID == Steinberg_Vst_NoteExpressionTypeIDs_kBrightnessTypeID && ways[2].noteExpressionTypeID == press);

    /* One of two notes is bent, then the other is the one that is heard. */
    note_on(0, 5, 0, 69, 0); note_on(0, 6, 0, 57, 0);
    express(10, 5, Steinberg_Vst_NoteExpressionTypeIDs_kTuningTypeID, 0.5 + 1.5 / 240);
    express(10, 6, Steinberg_Vst_NoteExpressionTypeIDs_kVolumeTypeID, 0);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), 1.5, "VST3 tuning of a note"));
    express(0, 5, Steinberg_Vst_NoteExpressionTypeIDs_kVolumeTypeID, 0);
    express(0, 6, Steinberg_Vst_NoteExpressionTypeIDs_kVolumeTypeID, 0.25);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), -12, "VST3 the other note"));
    plug_shut(&p);

    p = plug_open(lib);
    note_on(0, 1, 0, 69, 50);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), 0.5, "VST3 a note that starts 50 cents up"));
    plug_shut(&p);

    /* MPE through the controllers: the zone's message, then a bend set in the sample of its note. */
    p = plug_open(lib);
    change(controller(&p, 0, 101), 0, 0); change(controller(&p, 0, 100), 0, 6 / 127.0); change(controller(&p, 0, 6), 0, 15 / 127.0);
    plug_play(&p);
    change(controller(&p, 1, BEND), 0, 10240 / 16383.0); note_on(0, 1, 1, 57, 0);
    plug_play(&p); plug_play(&p);
    CHECK(near(pitch(l, 0, SECOND), 0, "VST3 MPE, 12 of 48 semitones"));
    plug_shut(&p);
    return true;
}

/* ---- Audio Unit ---- */
static double au_time;
static double au_pitch(AudioUnit unit) {
    for (int k = 0; k < 160; k++) {
        static float a[512], b[512];
        struct { AudioBufferList list; AudioBuffer more; } to = { { 2, { { 1, sizeof a, a } } }, { 1, sizeof b, b } };
        AudioTimeStamp t = { .mSampleTime = au_time, .mFlags = kAudioTimeStampSampleTimeValid };
        AudioUnitRenderActionFlags flags = 0;
        OSStatus made = AudioUnitRender(unit, &flags, &t, 0, 512, &to.list);
        CHECK(made == noErr);
        if (made != noErr) return 0;
        if (k >= 80) memcpy(l + (k - 80) * 512, to.list.mBuffers[0].mData, sizeof a);
        au_time += 512;
    }
    return pitch(l, 0, 80 * 512);
}
static void au_send2(AudioUnit unit, int n, const uint32_t (*words)[2]) {
    MIDIEventList list;
    MIDIEventPacket* at = MIDIEventListInit(&list, kMIDIProtocol_2_0);
    for (int i = 0; i < n; i++) at = MIDIEventListAdd(&list, sizeof list, at, 0, 2, words[i]);
    CHECK(MusicDeviceMIDIEventList(unit, 0, &list) == noErr);
}
static void audio_unit(CFBundleRef lib, bool expression) {
    AudioUnit unit = au_component(lib);
    CHECK(AudioUnitInitialize(unit) == noErr);
    UInt32 mpe = 0, size = sizeof mpe;
    OSStatus said = AudioUnitGetProperty(unit, kAudioUnitProperty_SupportsMPE, kAudioUnitScope_Global, 0, &mpe, &size);
    CHECK(expression ? said == noErr && mpe == 1 : said != noErr);
    if (plain) { AudioUnitSetParameter(unit, 1, kAudioUnitScope_Global, 0, 0, 0); AudioUnitSetParameter(unit, 2, kAudioUnitScope_Global, 0, 0, 0); }
    MusicDeviceMIDIEvent(unit, 0xE2, 127, 127, 0); MusicDeviceMIDIEvent(unit, 0x92, 69, 100, 0);
    CHECK(near(au_pitch(unit), 2, "Audio Unit bend on channel 3"));
    if (expression) {
        AudioUnitReset(unit, kAudioUnitScope_Global, 0);
        MusicDeviceMIDIEvent(unit, 0xB0, 101, 0, 0); MusicDeviceMIDIEvent(unit, 0xB0, 100, 6, 0); MusicDeviceMIDIEvent(unit, 0xB0, 6, 15, 0);
        MusicDeviceMIDIEvent(unit, 0xE1, 0, 80, 0); MusicDeviceMIDIEvent(unit, 0x91, 57, 100, 0);
        CHECK(near(au_pitch(unit), 0, "Audio Unit MPE"));
        AudioComponentInstanceDispose(unit);
        unit = au_component(lib);
        CHECK(AudioUnitInitialize(unit) == noErr);
        /* A note that names its pitch, 69.5, and then a bend of that note alone, up its two semitones. */
        au_send2(unit, 1, (const uint32_t[][2]){ { 0x40903C03, 0xC0000000 | (69 << 9 | 256) } });
        CHECK(near(au_pitch(unit), 0.5, "Audio Unit MIDI 2.0 pitch"));
        au_send2(unit, 2, (const uint32_t[][2]){ { 0x40200007, 2u << 25 }, { 0x40603C00, 0xFFFFFFFF } });
        CHECK(near(au_pitch(unit), 2.5, "Audio Unit MIDI 2.0 bend of a note"));
    }
    AudioComponentInstanceDispose(unit);
}

int main(int argc, char** argv) {
    if (argc < 3) return 2;
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        CFBundleRef lib = open_bundle(argv[1]);
        bool expression = vst3_expression(lib);
        plain = !expression;
        vst3_channels(lib);
        audio_unit(open_bundle(argv[2]), expression);
        printf(failed ? "%d checks FAILED\n" : expression ? "notes_test: all checks passed\n" : "notes_test: all checks passed, without note expression\n", failed);
    }
    return failed != 0;
}
