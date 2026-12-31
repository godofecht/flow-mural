/* The plugin of examples/kdial in the host of host.h. Built and run by tests/plugin.sh. */
#import "host.h"
#include <sys/wait.h>
#include <unistd.h>

enum { K, PLUCK, HELD, RELEASE, INPUT, OUTPUT, MONO, LEAN, LISTEN, WIDTH, TUNE, DRIFT, SWAY, RATE, ATTACK, TWIN, GLIDE, MPE, BEND, NOTE_BEND, VOICES, CUT = 26, ECHO_LEVEL = 34, SPACE = 38, COUNT = 53 };
enum { PRESETS = 26 };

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

static double heard(Host* h) { play(h, 24000, 0); play(h, 48000, 0); return pitch(48000, 0, 47998); }

/* Notes in each of the ways a host can send them. A at 440 Hz is note 69. */
static void expression(void) {
    Host h = open_at(48000, 256);
    note_id(CLAP_EVENT_NOTE_ON, 5, 0, 69, 0.8); note_id(CLAP_EVENT_NOTE_ON, 6, 0, 45, 0.8);
    say(CLAP_NOTE_EXPRESSION_TUNING, 5, -1, 1.5); say(CLAP_NOTE_EXPRESSION_VOLUME, 6, -1, 0);
    double hz = heard(&h);
    CHECK(cents(hz, 440 * pow(2, 0.125)) < 1, "tuning gives %.2f Hz", hz);
    note_id(CLAP_EVENT_NOTE_CHOKE, 5, -1, -1, 0);
    play(&h, 4800, 0); play(&h, 4800, 0);
    CHECK(peak(0, 4800) < 0.0001, "a choked note goes on: %g", peak(0, 4800));
    note_id(CLAP_EVENT_NOTE_ON, 7, 0, 60, 0.8); play(&h, 4800, 0);
    note_id(CLAP_EVENT_NOTE_OFF, -1, -1, -1, 0); /* every note */
    play(&h, 48000 * 5, 0);
    CHECK(peak(48000 * 4, 48000 * 5) == 0, "a note off for all leaves some");
    shut(&h);

    h = open_at(48000, 256); /* MPE: a zone, a bend of 12 in 48, and then the note */
    midi(0xB0, 101, 0); midi(0xB0, 100, 6); midi(0xB0, 6, 15);
    midi(0xE1, 0, 80); midi(0x91, 57, 100);
    hz = heard(&h);
    CHECK(cents(hz, 440) < 5, "MPE gives %.2f Hz", hz);
    midi(0xE0, 127, 127); /* the master moves every finger by two semitones */
    hz = heard(&h);
    CHECK(cents(hz, 493.88) < 5, "the MPE master gives %.2f Hz", hz);
    shut(&h);

    h = open_at(48000, 256); /* the same range from the dial, when MPE is on */
    set(MPE, 1); set(NOTE_BEND, 24);
    midi(0xE3, 0, 96); midi(0x93, 57, 100);
    hz = heard(&h);
    CHECK(cents(hz, 440) < 5, "a finger's range of 24 gives %.2f Hz", hz);
    shut(&h);

    h = open_at(48000, 256); /* MIDI 2.0: a pitch of 69.5 with the note, then a bend of the note */
    midi2(0x40903C03, 0xC0000000u | 69 << 9 | 256);
    hz = heard(&h);
    CHECK(cents(hz, 440 * pow(2, 0.5 / 12)) < 1, "MIDI 2.0 pitch gives %.2f Hz", hz);
    midi2(0x40200007, 2u << 25); midi2(0x40603C00, 0xFFFFFFFF);
    hz = heard(&h);
    CHECK(cents(hz, 440 * pow(2, 2.5 / 12)) < 1, "MIDI 2.0 bend gives %.2f Hz", hz);
    shut(&h);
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
    /* And from 0.2.0: seventeen dials, and no routes. */
    double then[18] = { 2, 6, 0.95, 0.62, 0.45, -8, -2, 0, 0.1, 0.2, 0.3, 1, 1, 0, 0.5, 0.1, 0.2, 0.3 };
    memcpy(old.bytes + 8, then, sizeof then);
    old.size = 8 + sizeof then;
    CHECK(load(&k, &old) && get(&k, K) == 6 && get(&k, GLIDE) == 0.3 && get(&k, 42) == 0 && get(&k, 45) == 0, "a 0.2.0 project: k %g, routes %g and %g", get(&k, K), get(&k, 42), get(&k, 45));
    CHECK(get(&k, VOICES) == 8 && get(&k, SPACE) == 0 && get(&k, ECHO_LEVEL) == 0 && get(&k, CUT) == 1, "a 0.2.0 project has new effects");
    shut(&h); shut(&k);
}

/* Every dial thrown about while chords play: the sound stays finite and within 1. */
static void rough(void) {
    Host h = open_at(48000, 64);
    srand(3);
    for (int i = 0; i < 1500; i++) {
        double r[COUNT];
        clap_param_info_t about;
        const clap_plugin_params_t* params = h.p->get_extension(h.p, CLAP_EXT_PARAMS);
        for (int n = 0; n < COUNT; n++) r[n] = rand() / (double)RAND_MAX;
        for (int n = 0; n < COUNT; n++) {
            CHECK(params->get_info(h.p, n, &about), "dial %d", n);
            if (n != MONO) set(n, about.min_value + (about.max_value - about.min_value) * r[n]);
        }
        midi(0xE0 | i % 16, (int)(127 * r[1]), (int)(127 * r[2]));
        midi(0xD0 | i % 16, (int)(127 * r[3]), 0);
        midi(0xB0 | i % 16, 74, (int)(127 * r[4]));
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

/* Sixteen voices with every new part of the sound at work. */
static void most(void) {
    Host h = open_at(48000, 64);
    set(K, 7.3); set(TWIN, 0.5); set(VOICES, 16); set(24, 0.5); set(CUT, 0.7); set(ECHO_LEVEL, 0.5); set(SPACE, 0.5); set(32, 0.3);
    for (int n = 0; n < 16; n++) note(48 + n * 3, 0.9, 0);
    play(&h, 4800, 0);
    worst_ms = sum_ms = 0; blocks_run = 0;
    play(&h, 48000 * 3, 0);
    printf("sixteen notes with twins, heat, filter, echo and space: %.3f ms a block, %.3f at worst, of 1.333\n", sum_ms / blocks_run, worst_ms);
    CHECK(sum_ms / blocks_run < 0.7, "too slow");
    shut(&h);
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

    /* The other pages: a finger of MPE, and a picture of each if one is asked for. */
    set(MPE, 1);
    midi(0xB1, 74, 110); midi(0xD1, 90, 0); midi(0xE1, 0, 66); midi(0x91, 57, 100); midi(0xD2, 40, 0); midi(0x92, 64, 90);
    play(&h, 4800, 0);
    for (int page = 1; page < 4; page++) {
        char name[1024];
        drag(v, 616 + 111 * page + 50, 245, 0, 0);
        spin(0.4);
        snprintf(name, sizeof name, "%s.%d", shot ? shot : "", page);
        n = colors(v, shot ? name : NULL);
        CHECK(n > 60, "page %d has %d colors", page, n);
    }
    /* On the last page the second dial of the second row is Legato, a switch: it goes over whole. */
    drag(v, 816, 396, 0, -60);
    play(&h, 512, 0);
    CHECK(get(&h, 21) == 1, "Legato is %g", get(&h, 21));
    set(21, 0); set(MPE, 0);
    midi(0x81, 57, 0); midi(0x82, 64, 0);
    drag(v, 666, 245, 0, 0);
    play(&h, 48000 * 5, 0);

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

    /* B holds a sound of its own, and A is as it was. Random changes many dials. */
    set(K, 5); play(&h, 512, 0); spin(0.1);
    drag(v, 774, 33, 0, 0); play(&h, 512, 0);
    CHECK(get(&h, K) == 2, "B has k %g", get(&h, K));
    drag(v, 655, 33, 0, 0); play(&h, 512, 0);
    double other = get(&h, PLUCK);
    drag(v, 728, 33, 0, 0); play(&h, 512, 0);
    CHECK(get(&h, K) == 5, "A has k %g", get(&h, K));
    drag(v, 774, 33, 0, 0); play(&h, 512, 0);
    CHECK(get(&h, PLUCK) == other && other != 0.8, "B lost its random sound: %g, %g", get(&h, PLUCK), other);
    drag(v, 728, 33, 0, 0);
    for (int i = 0; i < COUNT; i++) {
        clap_param_info_t about;
        const clap_plugin_params_t* params = h.p->get_extension(h.p, CLAP_EXT_PARAMS);
        params->get_info(h.p, i, &about);
        set(i, about.default_value);
    }
    play(&h, 512, 0); spin(0.1);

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
        /* The parts have nothing to do with each other, so each is a process of its own. They part before
         * the plugin is loaded. The editor stays in this one. */
        enum { PARTS = 4 };
        pid_t others[PARTS];
        int part = PARTS;
        fflush(stdout);
        for (int i = 0; i < PARTS; i++) if (!(others[i] = fork())) { part = i; break; }
        if (!load_plugin(argv[1])) return 1;
        int sizes[] = { 1, 64, 333, 1024 };
        if (part == 0) for (int s = 0; s < 4; s++) sound(44100, sizes[s]);
        if (part == 1) for (int s = 1; s < 4; s++) { sound(48000, sizes[s]); sound(96000, sizes[s]); }
        if (part == 2) { exponents(44100); exponents(96000); }
        if (part == 3) { expression(); states(); rough(); speed(); most(); }
        if (part < PARTS) { fflush(stdout); _exit(failed != 0); }
        editor(argc > 2 && argv[2][0] ? argv[2] : NULL);
        for (int i = 0; i < PARTS; i++) {
            int end = 1;
            CHECK(waitpid(others[i], &end, 0) == others[i] && end == 0, "part %d", i);
        }
        printf(failed ? "%d checks FAILED\n" : "kdial_test: all checks passed\n", failed);
    }
    return failed != 0;
}
