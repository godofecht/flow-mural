/* The plugin of examples/kdial in the host of host.h. Built and run by tests/plugin.sh. */
#import "host.h"

enum { K, PLUCK, HELD, RELEASE, INPUT, OUTPUT, MONO, LEAN, LISTEN, WIDTH, TUNE, DRIFT, SWAY, RATE, ATTACK, TWIN, GLIDE, COUNT };
enum { PRESETS = 14 };

/* The pitch of a note at an exponent, from the exact period of the well. */
static double want(double hz, double k, double pluck) {
    double quarter = sqrt(M_PI) * tgamma(1 + 1 / k) / tgamma(0.5 + 1 / k);
    return hz * M_PI / 2 / quarter * pow(pluck * pluck, 0.5 - 1 / k);
}
static double cents(double a, double b) { return fabs(1200 * log2(a / b)); }

static void sound(double rate, int block) {
    Host h = open_at(rate, block);
    int second = (int)rate;
    set(INPUT, -30);
    play(&h, second / 4, 0);
    CHECK(peak(0, second / 4) == 0, "silent before a note");
    int late = block < 101 ? 0 : 100;
    note(69, 1, (uint32_t)late);
    play(&h, second, 0);
    if (late) CHECK(peak(0, late) == 0, "a note began before its sample at %g / %d", rate, block);
    CHECK(peak(late, late + 8) > 0, "a note is late at %g / %d", rate, block);
    double hz = pitch(rate, second / 2, second - 2);
    CHECK(cents(hz, 440) < 0.5, "%.3f Hz at %g / %d", hz, rate, block);
    midi(0xE0, 127, 127);
    play(&h, second, 0);
    hz = pitch(rate, second / 2, second - 2);
    CHECK(cents(hz, 493.88) < 2, "bent to %.3f Hz", hz);
    midi(0xE0, 0, 64);
    midi(0xB0, 64, 127); note(69, 0, 0);
    play(&h, second, 0);
    CHECK(peak(second / 2, second) > 0.01, "the pedal does not hold");
    midi(0xB0, 64, 0);
    play(&h, second * 5, 0);
    CHECK(peak(second * 9 / 2, second * 5) == 0, "it goes on after the release: %g", peak(second * 9 / 2, second * 5));
    shut(&h);
}

static void exponents(double rate) {
    double ks[] = { 1, 1.5, 2, 3, 4, 8 };
    for (int i = 0; i < 6; i++) {
        Host h = open_at(rate, 256);
        set(K, ks[i]); set(INPUT, -30); set(TUNE, 0); set(WIDTH, 0);
        play(&h, (int)rate / 5, 0);
        note(45, 1, 0);
        play(&h, (int)rate, 0);
        double hz = pitch(rate, (int)rate / 4, (int)rate - 2), w = want(110, ks[i], 0.5);
        printf("k %.1f: A at 110 Hz sounds at %.2f Hz, %.2f from the formula\n", ks[i], hz, w);
        CHECK(cents(hz, w) < 2, "k %g: %.3f for %.3f Hz", ks[i], hz, w);
        note(45, 0, 0); set(RELEASE, 1);
        play(&h, (int)rate, 0);
        set(TUNE, 1); set(LEAN, 0.5); set(LISTEN, 0.5); set(WIDTH, 1);
        note(45, 1, 0);
        play(&h, (int)rate, 0);
        hz = pitch(rate, (int)rate / 4, (int)rate - 2);
        CHECK(cents(hz, 110) < 2, "in tune at k %g: %.3f Hz", ks[i], hz);
        CHECK(memcmp(left, right, 4 * (size_t)rate), "both ears hear the same");
        shut(&h);
    }
}

static void states(void) {
    static Store a;
    Host h = open_at(48000, 256), k = open_at(48000, 256);
    set(K, 3.5); set(RELEASE, 0.6); set(MONO, 1);
    play(&h, 1000, 0);
    save(&h, &a);
    CHECK(load(&k, &a) && get(&k, K) == 3.5 && get(&k, RELEASE) == 0.6 && get(&k, MONO) == 1, "%g", get(&k, K));
    a.bytes[0] ^= 1; CHECK(!load(&k, &a), "another plugin's state is taken"); a.bytes[0] ^= 1;
    a.size -= 8; CHECK(!load(&k, &a), "a short state is taken"); a.size += 8;
    memset(a.bytes + 16, 0xff, 8); CHECK(!load(&k, &a), "a state with no number in it is taken");
    CHECK(get(&k, K) == 3.5, "a refused state changed something");
    /* A project from version 0.1.0: seven dials, and a sound with no tune and no width. */
    static Store old;
    double was[8] = { 1, 4, 0.75, 0.1, 0.5, -12, -3, 0 };
    memcpy(old.bytes, a.bytes, 8);
    memcpy(old.bytes + 8, was, sizeof was);
    old.size = 8 + sizeof was;
    CHECK(load(&k, &old) && get(&k, K) == 4 && get(&k, OUTPUT) == -3 && get(&k, TUNE) == 0 && get(&k, WIDTH) == 0 && get(&k, DRIFT) == 1, "an old project: k %g, tune %g", get(&k, K), get(&k, TUNE));
    shut(&h); shut(&k);
}

/* Every dial thrown about while chords play: the sound stays finite and within 1. */
static void rough(void) {
    Host h = open_at(48000, 64);
    srand(3);
    for (int i = 0; i < 1500; i++) {
        double r[COUNT];
        for (int n = 0; n < COUNT; n++) r[n] = rand() / (double)RAND_MAX;
        set(K, 1 + 7 * r[0]); set(PLUCK, r[1]); set(HELD, r[2]); set(RELEASE, r[3]); set(INPUT, -36 + 48 * r[4]);
        set(LEAN, -0.8 + 1.6 * r[LEAN]);
        for (int n = LISTEN; n < COUNT; n++) set(n, r[n]);
        if (i % 5 == 0) midi(0xB0, 1, (int)(127 * r[0]));
        if (i % 9 == 0) set(MONO, r[6] > 0.5);
        if (i % 2) note(12 + (int)(110 * r[5]), 0.1 + 0.9 * r[6], (uint32_t)(63 * r[0]));
        else note(12 + (int)(110 * r[6]), 0, 0);
        play(&h, 64, 0);
        for (int n = 0; n < 64; n++) if (!(fabs(left[n]) <= 1)) { CHECK(0, "sample %g", left[n]); shut(&h); return; }
    }
    shut(&h);
}

static void speed(void) {
    double ks[] = { 1, 2, 7.3 };
    for (int i = 0; i < 3; i++) {
        Host h = open_at(48000, 64);
        set(K, ks[i]); set(TWIN, 0.5);
        for (int n = 0; n < 8; n++) note(72 + n * 4, 0.9, 0);
        play(&h, 4800, 0);
        worst_ms = sum_ms = 0; blocks_run = 0;
        play(&h, 48000 * 3, 0);
        printf("eight high notes with twins at k %.1f, blocks of 64 at 48 kHz: %.3f ms of processor time a block, %.3f at worst, of 1.333\n", ks[i], sum_ms / blocks_run, worst_ms);
        CHECK(sum_ms / blocks_run < 0.35, "too slow");
        shut(&h);
    }
}

static void editor(const char* shot) {
    Host h = open_at(48000, 256);
    const clap_plugin_gui_t* gui = h.p->get_extension(h.p, CLAP_EXT_GUI);
    NSWindow* win = show(&h);
    NSView* v = win.contentView;
    set(K, 3); set(LEAN, 0.25);
    note(48, 1, 0); note(55, 0.75, 0); note(64, 0.5, 0); note(71, 0.25, 0);
    play(&h, 24000, 0);
    for (int i = 0; i < 100 && frames_of(v) < 30; i++) spin(0.1);
    CHECK(frames_of(v) >= 30, "%d frames", frames_of(v));
    int n = colors(v, shot);
    CHECK(n > 60, "%d colors", n);
    note(48, 0, 0); note(55, 0, 0); note(64, 0, 0); note(71, 0, 0);
    set(K, 2); set(LEAN, 0);
    play(&h, 48000 * 5, 0);
    spin(0.1);

    begun = changed = ended = 0;
    drag(v, 720, 300, 0, -30);
    play(&h, 512, 0);
    CHECK(get(&h, K) > 2.5, "k went to %g", get(&h, K));
    CHECK(begun == 1 && changed > 0 && ended == 1, "%d begun, %d changed, %d ended", begun, changed, ended);
    /* Twice in a row is the start value. */
    pointer(v, 720, 300, 1); spin(0.06); pointer(v, 720, 300, 0); spin(0.06);
    pointer(v, 720, 300, 1); spin(0.06); pointer(v, 720, 300, 0); spin(0.06);
    play(&h, 512, 0);
    CHECK(get(&h, K) == 2, "a double click gives %g", get(&h, K));
    drag(v, 1009, 33, 0, 0);
    play(&h, 512, 0);
    CHECK(get(&h, MONO) == 1, "Mono");
    drag(v, 900, 33, 0, 0);
    play(&h, 512, 0);

    /* A particle pulled out by hand sounds, harder further out, and ends when it is let go. */
    begun = 0;
    pointer(v, 310 + 60, 354, 0); spin(0.06);
    pointer(v, 310 + 60, 354, 1); spin(0.1);
    play(&h, 9600, 0);
    double near = peak(4800, 9600);
    pointer(v, 310 + 180, 354, 1); spin(0.1);
    play(&h, 9600, 0);
    double far = peak(4800, 9600);
    CHECK(near > 0.02 && far > near * 1.8, "a hand: %g near, %g far", near, far);
    pointer(v, 310 + 180, 354, 0); spin(0.1);
    play(&h, 48000 * 5, 0);
    CHECK(peak(48000 * 4, 48000 * 5) == 0 && !begun, "it goes on after the hand let go");

    /* Every preset: a chord, its level, and the way back to the first. */
    double loud = 0, soft = 1;
    for (int i = 0; i < PRESETS; i++) {
        if (i) drag(v, 582, 33, 0, 0);
        note(48, 0.8, 0); note(55, 0.8, 0); note(64, 0.8, 0);
        play(&h, 48000 * 2, 0);
        double most = 0;
        for (int at = 0; at < 96000; at += 4800) {
            double sum = 0;
            for (int q = at; q < at + 4800; q++) sum += left[q] * left[q] + right[q] * right[q];
            most = fmax(most, sqrt(sum / 9600));
        }
        printf("preset %2d: k %.1f, peak %.2f, loudest tenth of a second %.3f\n", i, get(&h, K), peak(0, 96000), most);
        loud = fmax(loud, most); soft = fmin(soft, most);
        note(48, 0, 0); note(55, 0, 0); note(64, 0, 0);
        play(&h, 48000 * 5, 0);
    }
    CHECK(loud < soft * 2.2, "presets go from %.3f to %.3f", soft, loud);
    drag(v, 582, 33, 0, 0);
    play(&h, 512, 0);
    CHECK(get(&h, K) == 2 && get(&h, TUNE) == 1 && get(&h, WIDTH) == 0.35, "the first preset again");

    pointer(v, 540, 820, 0); spin(0.06);
    pointer(v, 540, 820, 1); spin(0.1);
    play(&h, 4800, 0);
    CHECK(peak(0, 4800) > 0.01, "a drawn key is silent");
    gui->hide(h.p); gui->destroy(h.p); /* closed with the key down */
    play(&h, 48000 * 5, 0);
    CHECK(peak(48000 * 4, 48000 * 5) == 0, "a key goes on after the editor closed");
    [win close];
    win = show(&h);
    shut(&h); /* a host that lets the plugin go with its editor open */
    spin(0.2);
    [win close];
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (!load_plugin(argv[1])) return 1;
        double rates[] = { 44100, 48000, 96000 };
        int sizes[] = { 1, 64, 333, 1024 };
        for (int r = 0; r < 3; r++) for (int s = 0; s < 4; s++) if (sizes[s] > 1 || r == 0) sound(rates[r], sizes[s]);
        exponents(44100); exponents(96000);
        states();
        rough();
        speed();
        editor(argc > 2 && argv[2][0] ? argv[2] : NULL);
        printf(failed ? "%d checks FAILED\n" : "kdial_test: all checks passed\n", failed);
    }
    return failed != 0;
}
