/* Effects on the whole picture, run on the GPU. The canvas itself is in mural_gpu.m, and the
 * kernels are in mural_fx_shaders.c. src/fx_gpu.flow calls this. */
#include <stdint.h>

#if defined(__APPLE__)
#import <Metal/Metal.h>

extern const char mural_fx_shaders[];
/* From mural_gpu.m. */
id<MTLDevice> mural_gpu_device(void);
id<MTLTexture> mural_gpu_picture(void* g);
id<MTLTexture> mural_gpu_spare(void* g, int32_t which, int32_t w, int32_t h);
id<MTLCommandBuffer> mural_gpu_effect_begin(void* g);

enum { COPY, SHRINK, BRIGHT, BOX, GROW, FEEDBACK, CHROMATIC, PIXELATE, GRADE, VIGNETTE, GRAIN, POSTERIZE, INVERT, CRT, KERNELS };
static NSString* const names[KERNELS] = {
    @"fx_copy", @"fx_shrink", @"fx_bright", @"fx_box", @"fx_grow", @"fx_feedback", @"fx_chromatic",
    @"fx_pixelate", @"fx_grade", @"fx_vignette", @"fx_grain", @"fx_posterize", @"fx_invert", @"fx_crt"};
/* The numbers src/fx_gpu.flow gives the effects. */
enum { FX_BLUR, FX_BLOOM, FX_FEEDBACK, FX_CHROMATIC, FX_PIXELATE, FX_GRADE, FX_VIGNETTE, FX_GRAIN, FX_POSTERIZE, FX_INVERT, FX_CRT };

static id<MTLComputePipelineState> pipes[KERNELS];
static int32_t ready, effects_run;

static bool set_up(void) {
    if (ready) return ready > 0;
    ready = -1;
    NSError* error = nil;
    id<MTLDevice> device = mural_gpu_device();
    id<MTLLibrary> lib = [device newLibraryWithSource:[NSString stringWithUTF8String:mural_fx_shaders] options:nil error:&error];
    for (int i = 0; lib && i < KERNELS; i++) {
        id<MTLFunction> f = [lib newFunctionWithName:names[i]];
        if (f) pipes[i] = [device newComputePipelineStateWithFunction:f error:&error];
        [f release];
        if (!pipes[i]) {
            NSLog(@"mural: %@: %@", names[i], error.localizedDescription);
            [lib release];
            return false;
        }
    }
    if (!lib) {
        NSLog(@"mural: %@", error.localizedDescription);
        return false;
    }
    [lib release];
    ready = 1;
    return true;
}

static void go(id<MTLComputeCommandEncoder> enc, int kernel, id<MTLTexture> a, id<MTLTexture> b, const float* p, NSUInteger w, NSUInteger h) {
    id<MTLComputePipelineState> pipe = pipes[kernel];
    [enc setComputePipelineState:pipe];
    [enc setTexture:a atIndex:0];
    [enc setTexture:b atIndex:1];
    if (p) [enc setBytes:p length:8 * sizeof(float) atIndex:0];
    NSUInteger tw = pipe.threadExecutionWidth;
    [enc dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(tw, pipe.maxTotalThreadsPerThreadgroup / tw, 1)];
}

/* Three box passes each way, as blur_pixels in src/fx_blur.flow. */
static void blur(id<MTLComputeCommandEncoder> enc, id<MTLTexture> a, id<MTLTexture> tmp, double sigma) {
    float r = (float)((int32_t)sigma < 1 ? 1 : (int32_t)sigma);
    const float across[8] = {r, 1, 0}, down[8] = {r, 0, 1};
    for (int i = 0; i < 3; i++) {
        go(enc, BOX, a, tmp, across, a.width, a.height);
        go(enc, BOX, tmp, a, down, a.width, a.height);
    }
}

/* Runs one effect on the picture. 0 when it cannot, and the caller does it on the CPU. */
int32_t mural_gpu_effect(void* g, int32_t effect, const double* q, const uint8_t* lut) {
    @autoreleasepool {
        if (!g || !set_up()) return 0;
        id<MTLTexture> pic = mural_gpu_picture(g);
        int32_t w = (int32_t)pic.width, h = (int32_t)pic.height;
        int32_t f = effect == FX_BLUR ? (int32_t)q[1] : effect == FX_BLOOM ? 4 : 1;
        bool copy = effect == FX_FEEDBACK || effect == FX_CHROMATIC || effect == FX_CRT;
        id<MTLTexture> full = nil, small = nil, tmp = nil;
        if (copy || (effect == FX_BLUR && f == 1)) {
            full = mural_gpu_spare(g, 0, w, h);
            if (!full) return 0;
        }
        if (f > 1) {
            small = mural_gpu_spare(g, 1, w / f, h / f);
            tmp = mural_gpu_spare(g, 2, w / f, h / f);
            if (!small || !tmp) return 0;
        }
        float p[8];
        for (int i = 0; i < 8; i++) p[i] = (float)q[i];
        id<MTLComputeCommandEncoder> enc = [mural_gpu_effect_begin(g) computeCommandEncoder];
        if (copy) go(enc, COPY, pic, full, NULL, w, h);
        switch (effect) {
        case FX_BLUR:
            if (f == 1) {
                blur(enc, pic, full, q[0]);
            } else {
                const float by[8] = {(float)f, 0};
                go(enc, SHRINK, pic, small, by, small.width, small.height);
                blur(enc, small, tmp, q[0] / f);
                go(enc, GROW, pic, small, by, w, h);
            }
            break;
        case FX_BLOOM: {
            const float by[8] = {4, p[2]};
            go(enc, BRIGHT, pic, small, p, small.width, small.height);
            blur(enc, small, tmp, q[1]);
            go(enc, GROW, pic, small, by, w, h);
            break;
        }
        case FX_PIXELATE: {
            int32_t n = (int32_t)q[0];
            go(enc, PIXELATE, pic, nil, p, (w + n - 1) / n, (h + n - 1) / n);
            break;
        }
        case FX_GRADE:
            [enc setBytes:lut length:768 atIndex:1];
            go(enc, GRADE, pic, nil, p, w, h);
            break;
        default:
            /* The rest are one kernel each, in the same order in both lists. */
            go(enc, effect == FX_FEEDBACK || effect == FX_CHROMATIC ? FEEDBACK + (effect - FX_FEEDBACK) : VIGNETTE + (effect - FX_VIGNETTE),
               pic, full, p, w, h);
        }
        [enc endEncoding];
        effects_run++;
        return 1;
    }
}

int32_t mural_gpu_effects(void) { return effects_run; }

#else

int32_t mural_gpu_effect(void* g, int32_t effect, const double* q, const uint8_t* lut) {
    (void)g; (void)effect; (void)q; (void)lut;
    return 0;
}
int32_t mural_gpu_effects(void) { return 0; }

#endif
