/* mural.h: run a Mural sketch inside another program.
 *
 * Build the library with `mural embed sketch.flow sketch.dylib`, load it, and call these
 * functions. All of them must be called from one thread. Sizes are in points, and the picture
 * has `scale` pixels for each point.
 *
 *     void* m = mural_create(640, 400, 2.0);
 *     mural_pointer(m, x, y, down);
 *     const uint8_t* rgba = mural_frame(m, seconds);
 *     // mural_pixel_width(m) by mural_pixel_height(m), 4 bytes each: red, green, blue, alpha,
 *     // premultiplied, top row first. The bytes stay valid until the next frame or resize.
 */
#ifndef MURAL_H
#define MURAL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void* mural_create(int32_t width, int32_t height, double scale);
void mural_destroy(void* m);
void mural_resize(void* m, int32_t width, int32_t height, double scale);
/* Gives back spare buffers while the sketch is not drawn. The picture stays. */
void mural_trim(void* m);

/* Draws the frame at `seconds` and returns the picture. */
const uint8_t* mural_frame(void* m, double seconds);
const uint8_t* mural_pixels(void* m);
int32_t mural_pixel_width(void* m);
int32_t mural_pixel_height(void* m);

void mural_pointer(void* m, double x, double y, int32_t down);
void mural_wheel(void* m, double amount);
void mural_key(void* m, int32_t code, int32_t down);

/* The named controls of the sketch. They exist after the first frame. */
int32_t mural_param_count(void* m);
const char* mural_param_name(void* m, int32_t index);
double mural_param_min(void* m, int32_t index);
double mural_param_max(void* m, int32_t index);
double mural_param_get(void* m, int32_t index);
int32_t mural_param_set(void* m, const char* name, double value);

/* Sound: `bins` levels from 0 to 1, low pitch first, and `samples` values from -1 to 1. */
void mural_sound(void* m, const float* spectrum, int32_t bins, const float* wave, int32_t samples, double loudness);

/* Raw audio: n samples from -1 to 1, one channel, at `rate` samples a second. The library works
   out the waveform, the spectrum and the loudness. Call it from the thread that draws. */
void mural_samples(void* m, const float* samples, int32_t n, double rate);

#ifdef __cplusplus
}
#endif

#endif
