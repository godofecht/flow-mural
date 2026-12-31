/* host.h: a small CLAP host for the plugin tests. It loads a plugin, plays it and works its editor. The
 * window lies off the screen and the program never becomes active. */
#import <Cocoa/Cocoa.h>
#include <clap/clap.h>
#include <dlfcn.h>
#include <math.h>

static int failed;
#define CHECK(what, ...) do { if (!(what)) { failed++; printf("FAILED line %d: %s  ", __LINE__, #what); printf(__VA_ARGS__); puts(""); } } while (0)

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

typedef union { clap_event_header_t h; clap_event_note_t note; clap_event_param_value_t value; clap_event_midi_t midi; clap_event_midi2_t midi2; clap_event_note_expression_t say; } Event;
static Event in_list[128];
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
static void midi2(uint32_t a, uint32_t b) {
    clap_event_midi2_t e = { { sizeof e, 0, CLAP_CORE_EVENT_SPACE_ID, CLAP_EVENT_MIDI2, 0 }, 0, { a, b } };
    in_list[in_count++].midi2 = e;
}
/* A note with a number, and what is said about it: -1 is any note. */
static void note_id(int type, int id, int channel, int key, double vel) {
    clap_event_note_t e = { { sizeof e, 0, CLAP_CORE_EVENT_SPACE_ID, (uint16_t)type, 0 }, id, 0, (int16_t)channel, (int16_t)key, vel };
    in_list[in_count++].note = e;
}
static void say(int what, int id, int key, double v) {
    clap_event_note_expression_t e = { { sizeof e, 0, CLAP_CORE_EVENT_SPACE_ID, CLAP_EVENT_NOTE_EXPRESSION, 0 }, what, id, -1, -1, (int16_t)key, v };
    in_list[in_count++].say = e;
}
static double get(Host* h, int id) {
    const clap_plugin_params_t* params = h->p->get_extension(h->p, CLAP_EXT_PARAMS);
    double v = -1;
    params->get_value(h->p, (clap_id)id, &v);
    return v;
}

static float left[600000], right[600000], side[600000];
static double worst_ms, sum_ms; static int blocks_run;

/* Plays n samples into left and right. The events waiting go in with the first block. With a pitch
 * the side input holds a saw. */
static void play(Host* h, int n, double side_hz) {
    if (n > 600000) { puts("play: too long"); exit(2); }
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

/* Loads the plugin at argv[1], a folder that ends in .clap. */
static bool load_plugin(const char* path) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    NSString* name = [[@(path) lastPathComponent] stringByDeletingPathExtension];
    void* lib = dlopen([[NSString stringWithFormat:@"%s/Contents/MacOS/%@", path, name] UTF8String], RTLD_NOW | RTLD_LOCAL);
    if (!lib) { puts(dlerror()); return false; }
    const clap_plugin_entry_t* entry = dlsym(lib, "clap_entry");
    entry->init(path);
    factory = entry->get_factory(CLAP_PLUGIN_FACTORY_ID);
    frames_of = dlsym(lib, "mural_test_frames");
    pointer = dlsym(lib, "mural_test_pointer");
    picture = dlsym(lib, "mural_test_picture");
    return true;
}
