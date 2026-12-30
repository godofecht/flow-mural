/* Plays a note on the VST3 and the Audio Unit, and opens their editors as hosts do, off the screen, in one program:
 * views_test Name.vst3 Name.component width height, where the
 * size is that of the editor in points. The Audio Unit does not have to be installed. */
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <Cocoa/Cocoa.h>
#include "vst3_c_api.h"

static int failed;
static int view_w, view_h;
#define CHECK(what) do { if (!(what)) { failed++; printf("FAILED line %d: %s\n", __LINE__, #what); } } while (0)

static NSWindow* window(double w, double h) {
    NSWindow* win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, w, h) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    [win orderBack:nil];
    return win;
}
static void spin(double s) {
    NSDate* until = [NSDate dateWithTimeIntervalSinceNow:s];
    while (until.timeIntervalSinceNow > 0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:until];
}
/* Waits until the editor in the view has drawn some frames, and counts its colors. */
static void look(CFBundleRef lib, NSView* parent, const char* what) {
    int (*frames)(NSView*) = CFBundleGetFunctionPointerForName(lib, CFSTR("mural_test_frames"));
    const uint8_t* (*picture)(NSView*, int*, int*) = CFBundleGetFunctionPointerForName(lib, CFSTR("mural_test_picture"));
    CHECK(parent.subviews.count == 1);
    if (parent.subviews.count != 1) return;
    for (int i = 0; i < 100 && frames(parent) < 20; i++) spin(0.1);
    int w = 0, h = 0, n = 0;
    static uint8_t seen[4096];
    memset(seen, 0, sizeof seen);
    const uint8_t* p = picture(parent, &w, &h);
    for (int i = 0; i < w * h; i++) {
        int c = (p[i * 4] >> 4) << 8 | (p[i * 4 + 1] >> 4) << 4 | p[i * 4 + 2] >> 4;
        n += !seen[c]; seen[c] = 1;
    }
    printf("%s editor: %d frames, %d x %d, %d colors\n", what, frames(parent), w, h, n);
    CHECK(frames(parent) >= 20 && n > 20);
}
static CFBundleRef open_bundle(const char* path) {
    CFBundleRef b = CFBundleCreate(NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:@(path)]);
    CHECK(b && CFBundleLoadExecutable(b));
    return b;
}

/* The first sample that is not silent. */
static int first_sound(const float* a, int n) { int i = 0; while (i < n && a[i] == 0) i++; return i; }

/* One note, 100 samples into the block. */
static struct Steinberg_Vst_Event the_note = { .sampleOffset = 100, .type = Steinberg_Vst_Event_EventTypes_kNoteOnEvent };
static Steinberg_tresult SMTG_STDMETHODCALLTYPE list_query(void* t, const Steinberg_TUID i, void** o) { (void)t; (void)i; *o = NULL; return Steinberg_kNoInterface; }
static Steinberg_uint32 SMTG_STDMETHODCALLTYPE list_ref(void* t) { (void)t; return 1; }
static Steinberg_int32 SMTG_STDMETHODCALLTYPE list_count(void* t) { (void)t; return 1; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE list_get(void* t, Steinberg_int32 i, struct Steinberg_Vst_Event* e) { (void)t; (void)i; *e = the_note; return Steinberg_kResultOk; }
static Steinberg_tresult SMTG_STDMETHODCALLTYPE list_add(void* t, struct Steinberg_Vst_Event* e) { (void)t; (void)e; return Steinberg_kResultFalse; }
static struct Steinberg_Vst_IEventListVtbl list_calls = { list_query, list_ref, list_ref, list_count, list_get, list_add };
static Steinberg_Vst_IEventList one_note = { &list_calls };

static void vst3_note(Steinberg_Vst_IComponent* c) {
    Steinberg_Vst_IAudioProcessor* a = NULL;
    CHECK(c->lpVtbl->queryInterface(c, Steinberg_Vst_IAudioProcessor_iid, (void**)&a) == Steinberg_kResultOk);
    struct Steinberg_Vst_ProcessSetup setup = { 0, Steinberg_Vst_SymbolicSampleSizes_kSample32, 512, 48000 };
    CHECK(a->lpVtbl->setupProcessing(a, &setup) == Steinberg_kResultOk);
    CHECK(c->lpVtbl->setActive(c, 1) == Steinberg_kResultOk);
    the_note.Steinberg_Vst_Event_noteOn.pitch = 69;
    the_note.Steinberg_Vst_Event_noteOn.velocity = 0.8f;
    static float l[512], r[512], sl[512], sr[512];
    float *out[2] = { l, r }, *side[2] = { sl, sr };
    struct Steinberg_Vst_AudioBusBuffers o = { .numChannels = 2 }, i = { .numChannels = 2 };
    o.Steinberg_Vst_AudioBusBuffers_channelBuffers32 = out;
    i.Steinberg_Vst_AudioBusBuffers_channelBuffers32 = side;
    struct Steinberg_Vst_ProcessData d = { .symbolicSampleSize = Steinberg_Vst_SymbolicSampleSizes_kSample32, .numSamples = 512, .numInputs = 1, .numOutputs = 1, .inputs = &i, .outputs = &o, .inputEvents = &one_note };
    CHECK(a->lpVtbl->process(a, &d) == Steinberg_kResultOk);
    int at = first_sound(l, 512);
    printf("VST3 note for sample 100 sounds at %d\n", at);
    CHECK(at >= 100 && at <= 102);
    d.inputEvents = NULL; /* a host may leave both lists out */
    CHECK(a->lpVtbl->process(a, &d) == Steinberg_kResultOk);
    CHECK(l[511] != 0);
    c->lpVtbl->setActive(c, 0);
    a->lpVtbl->release(a);
}

static void vst3(const char* path) {
    CFBundleRef lib = open_bundle(path);
    bool (*entry)(CFBundleRef) = CFBundleGetFunctionPointerForName(lib, CFSTR("bundleEntry"));
    Steinberg_IPluginFactory* (*get)(void) = CFBundleGetFunctionPointerForName(lib, CFSTR("GetPluginFactory"));
    CHECK(entry(lib));
    Steinberg_IPluginFactory* f = get();
    struct Steinberg_PClassInfo info;
    CHECK(f->lpVtbl->getClassInfo(f, 0, &info) == Steinberg_kResultOk);
    Steinberg_Vst_IComponent* c = NULL;
    CHECK(f->lpVtbl->createInstance(f, info.cid, Steinberg_Vst_IComponent_iid, (void**)&c) == Steinberg_kResultOk);
    CHECK(c->lpVtbl->initialize(c, NULL) == Steinberg_kResultOk);
    Steinberg_Vst_IEditController* e = NULL;
    CHECK(c->lpVtbl->queryInterface(c, Steinberg_Vst_IEditController_iid, (void**)&e) == Steinberg_kResultOk);
    CHECK(e->lpVtbl->getParameterCount(e) > 1);
    vst3_note(c);
    for (int round = 0; round < 2; round++) {
        Steinberg_IPlugView* v = e->lpVtbl->createView(e, "editor");
        CHECK(v != NULL);
        struct Steinberg_ViewRect r = { 0 };
        CHECK(v->lpVtbl->getSize(v, &r) == Steinberg_kResultOk && r.right == view_w && r.bottom == view_h);
        NSWindow* win = window(r.right, r.bottom);
        CHECK(v->lpVtbl->attached(v, (__bridge void*)win.contentView, "NSView") == Steinberg_kResultOk);
        look(lib, win.contentView, "VST3");
        CHECK(v->lpVtbl->removed(v) == Steinberg_kResultOk);
        v->lpVtbl->release(v);
        CHECK(win.contentView.subviews.count == 0);
        [win close];
    }
    e->lpVtbl->release(e);
    c->lpVtbl->terminate(c);
    c->lpVtbl->release(c);
}

static void audio_unit(const char* path) {
    CFBundleRef lib = open_bundle(path);
    AudioComponentFactoryFunction make = CFBundleGetFunctionPointerForName(lib, CFSTR("GetPluginFactory"));
    AudioComponentDescription what = { 'aumu', 'Test', 'Murl', 0, 0 };
    AudioComponent comp = AudioComponentRegister(&what, CFSTR("Mural: Outline test"), 1, make);
    AudioUnit unit = NULL;
    CHECK(comp && AudioComponentInstanceNew(comp, &unit) == noErr);
    CHECK(AudioUnitInitialize(unit) == noErr);
    Float64 tail = 0; UInt32 size = sizeof tail;
    CHECK(AudioUnitGetProperty(unit, kAudioUnitProperty_TailTime, kAudioUnitScope_Global, 0, &tail, &size) == noErr);
    CHECK(tail > 0.1 && tail < 20); /* seconds */

    /* Logic loads no instrument without an input. */
    AudioStreamBasicDescription in = { 0 };
    size = sizeof in;
    CHECK(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &in, &size) == noErr && in.mChannelsPerFrame == 2);

    CHECK(MusicDeviceMIDIEvent(unit, 0x90, 69, 100, 100) == noErr);
    static float l[512], r[512];
    double top = 0;
    for (int k = 0; k < 40; k++) {
        struct { AudioBufferList list; AudioBuffer more; } b = { { 2, { { 1, sizeof l, l } } }, { 1, sizeof r, r } };
        AudioTimeStamp t = { .mSampleTime = k * 512, .mFlags = kAudioTimeStampSampleTimeValid };
        AudioUnitRenderActionFlags flags = 0;
        CHECK(AudioUnitRender(unit, &flags, &t, 0, 512, &b.list) == noErr);
        const float* made = b.list.mBuffers[0].mData;
        if (!k) {
            int at = first_sound(made, 512);
            printf("Audio Unit note for sample 100 sounds at %d\n", at);
            CHECK(at >= 100 && at <= 102);
        }
        for (int i = 0; i < 512; i++) top = fmax(top, fabs(made[i]));
    }
    CHECK(top > 0.02);

    AudioUnitCocoaViewInfo ui = { 0 };
    size = sizeof ui;
    CHECK(AudioUnitGetProperty(unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global, 0, &ui, &size) == noErr);
    CHECK(ui.mCocoaAUViewBundleLocation && ui.mCocoaAUViewClass[0]);
    Class factory = [[NSBundle bundleWithURL:(__bridge NSURL*)ui.mCocoaAUViewBundleLocation] classNamed:(__bridge NSString*)ui.mCocoaAUViewClass[0]];
    CHECK(factory != Nil);
    NSView* view = [(id<AUCocoaUIBase>)[factory new] uiViewForAudioUnit:unit withSize:NSMakeSize(0, 0)];
    CHECK(view.frame.size.width == view_w);
    NSWindow* win = window(view_w, view_h);
    [win.contentView addSubview:view];
    look(lib, win.contentView, "Audio Unit");
    /* The unit goes first and its view after it. */
    AudioComponentInstanceDispose(unit);
    spin(0.2);
    [view removeFromSuperview];
    [win close];
}

int main(int argc, char** argv) {
    if (argc < 5) return 2;
    view_w = atoi(argv[3]);
    view_h = atoi(argv[4]);
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        vst3(argv[1]);
        audio_unit(argv[2]);
        printf(failed ? "%d checks FAILED\n" : "views_test: all checks passed\n", failed);
    }
    return failed != 0;
}
