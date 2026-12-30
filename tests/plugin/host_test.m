/* Loads the CLAP of examples/outline as a host does, plays it and works its editor. The window lies
 * off the screen and the program never becomes active. Built and run by tests/plugin.sh. */
#import <Cocoa/Cocoa.h>
#include <clap/clap.h>
#include <dlfcn.h>
#include <math.h>

static int failed;
#define CHECK(what, ...) do { if (!(what)) { failed++; printf("FAILED line %d: %s  ", __LINE__, #what); printf(__VA_ARGS__); puts(""); } } while (0)

enum { POINTS, SPIKE, WOBBLE, TWIST, ATTACK, DECAY, SUSTAIN, RELEASE, VOLUME, VOICE, COUNT };
static const clap_plugin_factory_t* factory;
static int (*frames_of)(NSView*);
static void (*pointer)(NSView*, double, double, int);
static const uint8_t* (*picture)(NSView*, int*, int*);

/* ---- the host ---- */
static void no_flags(const clap_host_t* h, uint32_t f) { (void)h; (void)f; }
static void no_clear(const clap_host_t* h, clap_id i, uint32_t f) { (void)h; (void)i; (void)f; }
static void nothing(const clap_host_t* h) { (void)h; }
static bool yes(const clap_host_t* h) { (void)h; return true; }
static bool yes_size(const clap_host_t* h, uint32_t a, uint32_t b) { (void)h; (void)a; (void)b; return true; }
static void closed(const clap_host_t* h, bool d) { (void)h; (void)d; }
static const clap_host_params_t h_params = { no_flags, no_clear, nothing };
static const clap_host_state_t h_state = { nothing };
static const clap_host_latency_t h_latency = { nothing };
static const clap_host_gui_t h_gui = { nothing, yes_size, yes, yes, closed };
static const void* extension(const clap_host_t* h, const char* id) {
    (void)h;
    if (!strcmp(id, CLAP_EXT_PARAMS)) return &h_params;
    if (!strcmp(id, CLAP_EXT_STATE)) return &h_state;
    if (!strcmp(id, CLAP_EXT_LATENCY)) return &h_latency;
    if (!strcmp(id, CLAP_EXT_GUI)) return &h_gui;
    return NULL;
}
static const clap_host_t host = { CLAP_VERSION_INIT, NULL, "host_test", "", "", "1", extension, nothing, nothing, nothing };

typedef union { clap_event_header_t h; clap_event_note_t note; clap_event_param_value_t value; clap_event_midi_t midi; } Event;
static Event in_list[64];
static uint32_t in_count;
static int begun, changed, ended;
static uint32_t in_size(const clap_input_events_t* l) { (void)l; return in_count; }
static const clap_event_header_t* in_get(const clap_input_events_t* l, uint32_t i) { (void)l; return &in_list[i].h; }
static bool out_push(const clap_output_events_t* l, const clap_event_header_t* h) {
    (void)l;
    begun += h->type == CLAP_EVENT_PARAM_GESTURE_BEGIN;
    changed += h->type == CLAP_EVENT_PARAM_VALUE;
    ended += h->type == CLAP_EVENT_PARAM_GESTURE_END;
    return true;
}
static const clap_input_events_t in_events = { NULL, in_size, in_get };
static const clap_output_events_t out_events = { NULL, out_push };

typedef struct { const clap_plugin_t* p; double rate; int block; double side_phase; } Host;

static Host open_at(double rate, int block) {
    Host h = { factory->create_plugin(factory, &host, factory->get_plugin_descriptor(factory, 0)->id), rate, block, 0 };
    CHECK(h.p && h.p->init(h.p) && h.p->activate(h.p, rate, 1, 4096) && h.p->start_processing(h.p), "open");
    return h;
}
static void shut(Host* h) { h->p->stop_processing(h->p); h->p->deactivate(h->p); h->p->destroy(h->p); }

static void note(int key, double vel, uint32_t frame) {
    clap_event_note_t e = { { sizeof e, frame, CLAP_CORE_EVENT_SPACE_ID, vel > 0 ? CLAP_EVENT_NOTE_ON : CLAP_EVENT_NOTE_OFF, 0 }, -1, 0, 0, (int16_t)key, vel };
    in_list[in_count++].note = e;
}
static void set(int id, double v) {
    clap_event_param_value_t e = { { sizeof e, 0, CLAP_CORE_EVENT_SPACE_ID, CLAP_EVENT_PARAM_VALUE, 0 }, (clap_id)id, NULL, -1, -1, -1, -1, v };
    in_list[in_count++].value = e;
}
static void midi(int a, int b, int c) {
    clap_event_midi_t e = { { sizeof e, 0, CLAP_CORE_EVENT_SPACE_ID, CLAP_EVENT_MIDI, 0 }, 0, { (uint8_t)a, (uint8_t)b, (uint8_t)c } };
    in_list[in_count++].midi = e;
}
static double get(Host* h, int id) {
    const clap_plugin_params_t* params = h->p->get_extension(h->p, CLAP_EXT_PARAMS);
    double v = -1;
    params->get_value(h->p, (clap_id)id, &v);
    return v;
}

static float left[400000], right[400000], side[400000];
static double worst_ms, sum_ms; static int blocks_run;

/* Plays n samples into left and right. The events waiting go in with the first block. With a pitch
 * the side input holds a saw. */
static void play(Host* h, int n, double side_hz) {
    for (int i = 0; i < n; i++) {
        h->side_phase = fmod(h->side_phase + side_hz / h->rate, 1.0);
        side[i] = side_hz > 0 ? (float)(h->side_phase - 0.5) * 0.6f : 0;
    }
    for (int at = 0; at < n; at += h->block) {
        int len = n - at < h->block ? n - at : h->block;
        float *out[2] = { left + at, right + at }, *in[2] = { side + at, side + at };
        clap_audio_buffer_t o = { out, NULL, 2, 0, 0 }, s = { in, NULL, 2, 0, 0 };
        clap_process_t run = { -1, (uint32_t)len, NULL, &s, &o, 1, 1, &in_events, &out_events };
        uint64_t t = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);
        h->p->process(h->p, &run);
        double ms = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t) / 1e6;
        sum_ms += ms; blocks_run++;
        if (ms > worst_ms) worst_ms = ms;
        in_count = 0;
    }
}
static double peak(int from, int to) {
    double top = 0;
    for (int i = from; i < to; i++) top = fmax(top, fmax(fabs(left[i]), fabs(right[i])));
    return top;
}
/* The pitch from the first and last rise through zero. */
static double pitch(double rate, int from, int to) {
    double first = -1, last = -1; int turns = -1;
    for (int i = from; i < to; i++)
        if (left[i] < 0 && left[i + 1] >= 0) {
            double at = i + left[i] / (left[i] - left[i + 1]);
            if (first < 0) first = at;
            last = at; turns++;
        }
    return turns > 0 ? turns * rate / (last - first) : 0;
}

/* ---- state ---- */
typedef struct { uint8_t bytes[16384]; size_t size, at; } Store;
static int64_t store_write(const clap_ostream_t* s, const void* b, uint64_t n) { Store* t = s->ctx; memcpy(t->bytes + t->size, b, n); t->size += n; return (int64_t)n; }
static int64_t store_read(const clap_istream_t* s, void* b, uint64_t n) {
    Store* t = s->ctx;
    if (n > t->size - t->at) n = t->size - t->at;
    memcpy(b, t->bytes + t->at, n); t->at += n;
    return (int64_t)n;
}
static void save(Host* h, Store* t) {
    t->size = t->at = 0;
    clap_ostream_t s = { t, store_write };
    const clap_plugin_state_t* st = h->p->get_extension(h->p, CLAP_EXT_STATE);
    CHECK(st->save(h->p, &s), "save");
}
static bool load(Host* h, Store* t) {
    t->at = 0;
    clap_istream_t s = { t, store_read };
    const clap_plugin_state_t* st = h->p->get_extension(h->p, CLAP_EXT_STATE);
    return st->load(h->p, &s);
}

static void circle(void) { set(SPIKE, 0); set(WOBBLE, 0); }

static void sound(double rate, int block) {
    Host h = open_at(rate, block);
    int second = (int)rate;
    circle();
    play(&h, second / 4, 0);
    CHECK(peak(0, second / 4) == 0, "silent before a note");
    int late = block < 101 ? 0 : 100;
    note(69, 0.8, (uint32_t)late);
    play(&h, second, 0);
    if (late) CHECK(peak(0, late) == 0, "a note began before its sample at %g / %d", rate, block);
    CHECK(peak(late, late + 200) > 0, "a note is late at %g / %d", rate, block);
    double hz = pitch(rate, second / 2, second - 2);
    CHECK(fabs(hz - 440) < 0.6, "%.3f Hz at %g / %d", hz, rate, block);
    double loud = peak(second / 2, second);
    CHECK(loud > 0.03 && loud < 0.9, "peak %.3f", loud);
    midi(0xE0, 127, 127);
    play(&h, second, 0);
    hz = pitch(rate, second / 2, second - 2);
    CHECK(fabs(hz - 493.88) < 0.8, "bent to %.3f Hz", hz);
    midi(0xE0, 0, 64);
    /* The pedal holds the note, and lets it go. */
    midi(0xB0, 64, 127); note(69, 0, 0);
    play(&h, second, 0);
    CHECK(peak(second / 2, second) > 0.03, "the pedal does not hold");
    midi(0xB0, 64, 0);
    play(&h, second * 3, 0);
    CHECK(peak(second * 5 / 2, second * 3) < 0.0001, "it goes on after the release: %g", peak(second * 5 / 2, second * 3));
    shut(&h);
}

static void states(void) {
    static Store a, b;
    Host h = open_at(48000, 256), k = open_at(48000, 256);
    set(POINTS, 7.5); set(TWIST, -0.4); set(VOLUME, 0.3);
    play(&h, 1000, 0);
    save(&h, &a);
    CHECK(load(&k, &a), "a good state is refused");
    CHECK(get(&k, POINTS) == 7.5 && get(&k, TWIST) == -0.4 && get(&k, VOLUME) == 0.3, "%g", get(&k, POINTS));
    a.bytes[0] ^= 1; CHECK(!load(&k, &a), "another plugin's state is taken"); a.bytes[0] ^= 1;
    a.size -= 8; CHECK(!load(&k, &a), "a short state is taken"); a.size += 8;
    memset(a.bytes + 16, 0xff, 8); CHECK(!load(&k, &a), "a state with no number in it is taken");
    CHECK(get(&k, POINTS) == 7.5, "a refused state changed something");
    save(&k, &b);
    shut(&h); shut(&k);
}

/* The side input shapes the sound only while Voice is on. */
static void voice(double rate) {
    static Store a, b;
    Host h = open_at(rate, 512);
    circle();
    play(&h, 1000, 0);
    save(&h, &a);
    play(&h, (int)rate, 150);
    save(&h, &b);
    CHECK(!memcmp(a.bytes, b.bytes, a.size), "it listens with Voice off");
    set(VOICE, 1);
    play(&h, (int)rate, 150);
    save(&h, &b);
    double *was = (double*)(void*)(a.bytes + 8), *is = (double*)(void*)(b.bytes + 8);
    CHECK(was[11] == 0 && is[11] > 0.4, "how much of the voice: %g at %g", is[11], rate);
    /* A saw rises in a line and falls at once, so most steps have one sign. */
    int up = 0, downs = 0;
    for (int i = 0; i < 255; i++) { double d = is[12 + 256 + i + 1] - is[12 + 256 + i]; up += d > 0; downs += d < 0; }
    CHECK(up > 230 || downs > 230, "not the form of a saw: %d up, %d down at %g", up, downs, rate);
    shut(&h);
}

static void speed(void) {
    Host h = open_at(48000, 64);
    set(VOICE, 1);
    for (int i = 0; i < 10; i++) note(40 + i * 5, 0.8, 0);
    play(&h, 48000, 150);
    worst_ms = sum_ms = 0; blocks_run = 0;
    play(&h, 48000 * 5, 150);
    printf("ten voices and the side input, blocks of 64 at 48 kHz: %.3f ms of processor time a block, %.3f at worst, of 1.333\n", sum_ms / blocks_run, worst_ms);
    CHECK(sum_ms / blocks_run < 0.35, "too slow");
    shut(&h);
}

/* ---- the editor ---- */
static void spin(double s) {
    NSDate* until = [NSDate dateWithTimeIntervalSinceNow:s];
    while (until.timeIntervalSinceNow > 0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:until];
}
static int colors(NSView* view, const char* to) {
    int w, h, n = 0; static uint8_t seen[4096]; memset(seen, 0, sizeof seen);
    const uint8_t* p = picture(view, &w, &h);
    for (int i = 0; i < w * h; i++) {
        int c = (p[i * 4] >> 4) << 8 | (p[i * 4 + 1] >> 4) << 4 | p[i * 4 + 2] >> 4;
        n += !seen[c]; seen[c] = 1;
    }
    if (to) {
        FILE* f = fopen(to, "wb");
        fprintf(f, "P6\n%d %d\n255\n", w, h);
        for (int i = 0; i < w * h; i++) fwrite(p + i * 4, 1, 3, f);
        fclose(f);
    }
    return n;
}
static NSWindow* show(Host* h) {
    const clap_plugin_gui_t* gui = h->p->get_extension(h->p, CLAP_EXT_GUI);
    uint32_t w, ht;
    CHECK(gui->create(h->p, CLAP_WINDOW_API_COCOA, false) && gui->get_size(h->p, &w, &ht), "create");
    NSWindow* win = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, w, ht) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed = NO;
    [win orderBack:nil];
    clap_window_t parent = { CLAP_WINDOW_API_COCOA, { .cocoa = (__bridge void*)win.contentView } };
    CHECK(gui->set_parent(h->p, &parent) && gui->show(h->p), "set_parent");
    return win;
}
static void drag(NSView* v, double x, double y, double dx, double dy) {
    pointer(v, x, y, 0); spin(0.06);
    for (int i = 0; i <= 6; i++) { pointer(v, x + dx * i / 6, y + dy * i / 6, 1); spin(0.04); }
    pointer(v, x + dx, y + dy, 0); spin(0.08);
}

static void editor(const char* shot) {
    static Store a, b;
    Host h = open_at(48000, 256), other = open_at(48000, 256);
    const clap_plugin_gui_t* gui = h.p->get_extension(h.p, CLAP_EXT_GUI);
    NSWindow* win = show(&h);
    NSWindow* win2 = show(&other);
    NSView* v = win.contentView;
    note(48, 0.9, 0); note(55, 0.8, 0); note(64, 0.8, 0);
    play(&h, 24000, 0);
    /* The first frames wait for the shaders to compile. */
    for (int i = 0; i < 100 && (frames_of(v) < 30 || frames_of(win2.contentView) < 30); i++) spin(0.1);
    CHECK(frames_of(v) >= 30 && frames_of(win2.contentView) >= 30, "%d and %d frames", frames_of(v), frames_of(win2.contentView));
    int n = colors(v, shot);
    CHECK(n > 60, "%d colors", n);
    note(48, 0, 0); note(55, 0, 0); note(64, 0, 0);
    play(&h, 48000 * 3, 0);

    /* The Points knob, and what the host hears of it. */
    begun = changed = ended = 0;
    double was = get(&h, POINTS);
    drag(v, 50, 552, 0, -30);
    play(&h, 512, 0);
    CHECK(get(&h, POINTS) > was + 0.2, "Points went from %g to %g", was, get(&h, POINTS));
    CHECK(begun == 1 && changed > 0 && ended == 1, "%d begun, %d changed, %d ended", begun, changed, ended);
    CHECK(get(&other, POINTS) == was, "the other plugin moved too");

    /* The outline: the state changes, the parameters do not. */
    save(&h, &a);
    drag(v, 680, 250, 70, 0);
    save(&h, &b);
    CHECK(memcmp(a.bytes, b.bytes, a.size), "a drag did not bend the outline");
    CHECK(!memcmp(a.bytes, b.bytes, 8 * 12), "a drag of the outline changed a parameter");

    /* A key on the drawn keyboard, held and let go. */
    pointer(v, 540, 690, 0); spin(0.06);
    pointer(v, 540, 690, 1); spin(0.1);
    play(&h, 4800, 0);
    CHECK(peak(0, 4800) > 0.01, "a drawn key is silent");
    gui->hide(h.p); gui->destroy(h.p); /* closed with the key down */
    play(&h, 48000 * 3, 0);
    CHECK(peak(48000 * 2, 48000 * 3) < 0.0001, "a key goes on after the editor closed");
    [win close];

    /* Again, in another size. */
    win = show(&h);
    uint32_t w = 5000, ht = 1000;
    CHECK(gui->adjust_size(h.p, &w, &ht) && w == 1556 && ht == 1000, "%u x %u", w, ht);
    CHECK(gui->set_size(h.p, w, ht), "set_size");
    spin(0.4);
    int pw, ph;
    picture(win.contentView, &pw, &ph);
    CHECK(fabs((double)pw / ph - 1120.0 / 720) < 0.01 && pw >= 1550, "%d x %d", pw, ph);
    CHECK(colors(win.contentView, NULL) > 20, "blank after a resize");
    gui->destroy(h.p);
    [win close];
    shut(&h);

    /* A host that lets the plugin go with its editor open. */
    shut(&other);
    spin(0.2);
    [win2 close];
}

int main(int argc, char** argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        void* lib = dlopen([[NSString stringWithFormat:@"%s/Contents/MacOS/Outline", argv[1]] UTF8String], RTLD_NOW | RTLD_LOCAL);
        if (!lib) { puts(dlerror()); return 1; }
        const clap_plugin_entry_t* entry = dlsym(lib, "clap_entry");
        entry->init(argv[1]);
        factory = entry->get_factory(CLAP_PLUGIN_FACTORY_ID);
        frames_of = dlsym(lib, "mural_test_frames");
        pointer = dlsym(lib, "mural_test_pointer");
        picture = dlsym(lib, "mural_test_picture");
        double rates[] = { 44100, 48000, 96000 };
        int sizes[] = { 1, 64, 333, 1024 };
        for (int r = 0; r < 3; r++) for (int s = 0; s < 4; s++) if (sizes[s] > 1 || r == 0) sound(rates[r], sizes[s]);
        states();
        voice(44100); voice(48000); voice(96000); voice(192000);
        speed();
        editor(argc > 2 && argv[2][0] ? argv[2] : NULL);
        entry->deinit();
        printf(failed ? "%d checks FAILED\n" : "host_test: all checks passed\n", failed);
    }
    return failed != 0;
}
