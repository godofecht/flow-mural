/* Loads an embedded sketch the way a plugin host would and checks what comes back.
 * Usage: host_test library [out.ppm [sound_library]]. With out.ppm the last frames are saved,
 * the sound one as out.ppm.sound.ppm. Exit code 0 means every check passed. */
#include <dlfcn.h>
#include <stdint.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

typedef void* (*create_fn)(int32_t, int32_t, double);
typedef void (*destroy_fn)(void*);
typedef const uint8_t* (*frame_fn)(void*, double);
typedef int32_t (*int_fn)(void*);
typedef void (*pointer_fn)(void*, double, double, int32_t);
typedef const char* (*name_fn)(void*, int32_t);
typedef double (*value_fn)(void*, int32_t);
typedef int32_t (*set_fn)(void*, const char*, double);
typedef void (*resize_fn)(void*, int32_t, int32_t, double);

static int failures = 0;

static void check(int ok, const char* what)
{
    if (!ok) {
        failures++;
        fprintf(stderr, "FAILED: %s\n", what);
    }
}

static long differing(const uint8_t* a, const uint8_t* b, long bytes)
{
    long n = 0;
    for (long i = 0; i < bytes; i++)
        n += a[i] != b[i];
    return n;
}

int main(int argc, char** argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: host_test library [out.ppm]\n");
        return 2;
    }
    void* lib = dlopen(argv[1], RTLD_NOW);
    if (!lib) {
        fprintf(stderr, "cannot load %s: %s\n", argv[1], dlerror());
        return 2;
    }
    create_fn create = (create_fn)dlsym(lib, "mural_create");
    destroy_fn destroy = (destroy_fn)dlsym(lib, "mural_destroy");
    frame_fn frame = (frame_fn)dlsym(lib, "mural_frame");
    int_fn width = (int_fn)dlsym(lib, "mural_pixel_width");
    int_fn height = (int_fn)dlsym(lib, "mural_pixel_height");
    int_fn count = (int_fn)dlsym(lib, "mural_param_count");
    pointer_fn pointer = (pointer_fn)dlsym(lib, "mural_pointer");
    name_fn name = (name_fn)dlsym(lib, "mural_param_name");
    value_fn get = (value_fn)dlsym(lib, "mural_param_get");
    set_fn set = (set_fn)dlsym(lib, "mural_param_set");
    resize_fn resize = (resize_fn)dlsym(lib, "mural_resize");
    check(create && destroy && frame && width && height && count && pointer && name && get && set && resize, "every function is exported");
    if (failures)
        return 1;

    void* m = create(640, 400, 2.0);
    const uint8_t* px = frame(m, 0.0);
    int w = width(m), h = height(m);
    check(w == 1280 && h == 800, "scale 2 gives twice the pixels");
    long bytes = (long)w * h * 4;

    long lit = 0;
    for (long i = 0; i < bytes; i += 4)
        lit += px[i] || px[i + 1] || px[i + 2];
    check(lit > w * h / 100, "the first frame has a picture");

    static uint8_t first[1280 * 800 * 4];
    memcpy(first, px, bytes);
    for (int i = 1; i <= 30; i++)
        px = frame(m, i / 60.0);
    check(differing(first, px, bytes) > 1000, "the picture moves with time");

    /* The same times give the same bytes in a second sketch. */
    void* twin = create(640, 400, 2.0);
    const uint8_t* tp = frame(twin, 0.0);
    for (int i = 1; i <= 30; i++)
        tp = frame(twin, i / 60.0);
    check(differing(tp, px, bytes) == 0, "two runs give the same bytes");
    /* A trim keeps the picture, and the next frame draws as it would have. */
    destroy_fn trim = (destroy_fn)dlsym(lib, "mural_trim");
    check(trim != NULL, "trim is exported");
    if (trim) {
        trim(twin);
        check(differing(tp, px, bytes) == 0, "a trim keeps the picture");
        const uint8_t* after = frame(twin, 31 / 60.0);
        const uint8_t* plain = frame(m, 31 / 60.0);
        check(differing(after, plain, bytes) == 0, "the frame after a trim is the same");
        px = plain;
    }
    destroy(twin);

    int n = count(m);
    check(n >= 1, "the sketch lists its controls");
    if (n >= 1) {
        const char* first_name = name(m, 0);
        check(first_name && first_name[0], "a control has a name");
        double before = get(m, 0);
        double wanted = before * 0.5 + 0.01;
        check(set(m, first_name, wanted) == 1, "a control can be set by name");
        double kept = get(m, 0);
        check(kept > wanted - 1e-9 && kept < wanted + 1e-9, "the value that was set is the value that is kept");
        check(set(m, "no such control", 1.0) == 0, "an unknown name is refused");
    }

    resize(m, 320, 200, 1.0);
    px = frame(m, 1.0);
    check(width(m) == 320 && height(m) == 200, "resize changes the picture size");

    if (argc > 2 && argv[2][0]) {
        FILE* f = fopen(argv[2], "wb");
        if (f) {
            fprintf(f, "P6\n%d %d\n255\n", width(m), height(m));
            for (long i = 0; i < (long)width(m) * height(m); i++)
                fwrite(px + i * 4, 1, 3, f);
            fclose(f);
        }
    }
    destroy(m);

    /* A second library that draws the sound it is sent. */
    if (argc > 3) {
        typedef void (*samples_fn)(void*, const float*, int32_t, double);
        void* sound_lib = dlopen(argv[3], RTLD_NOW);
        check(sound_lib != NULL, "the sound sketch loads");
        if (sound_lib) {
            create_fn create2 = (create_fn)dlsym(sound_lib, "mural_create");
            frame_fn frame2 = (frame_fn)dlsym(sound_lib, "mural_frame");
            destroy_fn destroy2 = (destroy_fn)dlsym(sound_lib, "mural_destroy");
            samples_fn samples = (samples_fn)dlsym(sound_lib, "mural_samples");
            check(create2 && frame2 && destroy2 && samples, "the sound functions are exported");
            if (create2 && frame2 && destroy2 && samples) {
                static float tone[4096];
                void* a = create2(640, 400, 1.0);
                const uint8_t* quiet = frame2(a, 0.0);
                /* The spectrum is 512 points wide from x = 20. A bar is lit where its top rows differ from the ground. */
                long lit_quiet = 0;
                for (int x = 20; x < 532; x++)
                    lit_quiet += quiet[(60 * 640 + x) * 4] > 60;
                check(lit_quiet == 0, "silence draws no tall bars");
                for (int i = 0; i < 4096; i++)
                    tone[i] = (float)sin(6.283185307179586 * 1000.0 * i / 48000.0);
                samples(a, tone, 4096, 48000.0);
                const uint8_t* loud = frame2(a, 0.1);
                int first = -1, last = -1;
                for (int x = 20; x < 532; x++)
                    if (loud[(60 * 640 + x) * 4] > 60 || loud[(60 * 640 + x) * 4 + 1] > 60) {
                        if (first < 0)
                            first = x;
                        last = x;
                    }
                if (argc > 2 && argv[2][0]) {
                    char path[1024];
                    snprintf(path, sizeof path, "%s.sound.ppm", argv[2]);
                    FILE* f = fopen(path, "wb");
                    if (f) {
                        fprintf(f, "P6\n640 400\n255\n");
                        for (long i = 0; i < 640L * 400; i++)
                            fwrite(loud + i * 4, 1, 3, f);
                        fclose(f);
                    }
                }
                /* 1 kHz sits at 0.558 of the pitch scale: x = 20 + 0.558 * 512 = 306. */
                check(first >= 0, "a tone draws a tall bar");
                check(first > 270 && last < 340, "the tall bar is at the pitch of the tone");
                destroy2(a);
            }
        }
    }
    if (failures == 0)
        printf("host_test: all checks passed\n");
    return failures ? 1 : 0;
}
