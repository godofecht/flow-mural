/* The plugin of examples/outline in the host of host.h. Built and run by tests/plugin.sh. */
#import "host.h"

enum { POINTS, SPIKE, WOBBLE, TWIST, ATTACK, DECAY, SUSTAIN, RELEASE, VOLUME, VOICE, COUNT };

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
        if (!load_plugin(argv[1])) return 1;
        double rates[] = { 44100, 48000, 96000 };
        int sizes[] = { 1, 64, 333, 1024 };
        for (int r = 0; r < 3; r++) for (int s = 0; s < 4; s++) if (sizes[s] > 1 || r == 0) sound(rates[r], sizes[s]);
        states();
        voice(44100); voice(48000); voice(96000); voice(192000);
        speed();
        editor(argc > 2 && argv[2][0] ? argv[2] : NULL);
        printf(failed ? "%d checks FAILED\n" : "outline_test: all checks passed\n", failed);
    }
    return failed != 0;
}
