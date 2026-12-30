/* The effects of the GPU canvas, as one string for mural_gpu_fx.m. They follow the code in
 * src/fx.flow, src/fx_blur.flow and src/fx_color.flow in whole numbers from 0 to 255, so a picture
 * comes out the same on both sides. This is a source file of its own for the same reason as
 * mural_shaders.c. */
#if defined(__APPLE__)
const char mural_fx_shaders[] = R"METAL(
#include <metal_stdlib>
using namespace metal;
typedef texture2d<float, access::read_write> Both;
typedef texture2d<float, access::read> From;
typedef texture2d<float, access::write> To;
#define AT uint2 at [[thread_position_in_grid]]
#define P constant float* p [[buffer(0)]]

static int4 bytes(float4 v) { return int4(v * 255.0 + 0.5); }
static float4 unit(int4 v) { return float4(clamp(v, 0, 255)) / 255.0; }

kernel void fx_copy(From src [[texture(0)]], To dst [[texture(1)]], AT) { dst.write(src.read(at), at); }

kernel void fx_shrink(From src [[texture(0)]], To dst [[texture(1)]], P, AT) {
    int f = int(p[0]);
    int4 sum = 0;
    for (int j = 0; j < f; j++) for (int i = 0; i < f; i++) sum += bytes(src.read(at * f + uint2(i, j)));
    dst.write(unit((sum * (65536 / (f * f)) + 32768) >> 16), at);
}

kernel void fx_bright(From src [[texture(0)]], To dst [[texture(1)]], P, AT) {
    int4 sum = 0;
    for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) sum += bytes(src.read(at * 4 + uint2(i, j)));
    sum /= 16;
    int top = max3(sum.r, sum.g, sum.b), limit = int(p[0]);
    int4 v = int4(0, 0, 0, 255);
    if (top > limit) v.rgb = (sum.rgb * (((top - limit) * 256) / top)) >> 8;
    dst.write(unit(v), at);
}

kernel void fx_box(From src [[texture(0)]], To dst [[texture(1)]], P, AT) {
    int r = int(p[0]);
    int2 step = int2(p[1], p[2]), last = int2(src.get_width(), src.get_height()) - 1;
    int4 sum = 0;
    for (int k = -r; k <= r; k++) sum += bytes(src.read(uint2(clamp(int2(at) + step * k, int2(0), last))));
    dst.write(unit((sum * (65536 / (2 * r + 1)) + 32768) >> 16), at);
}

kernel void fx_grow(Both pic [[texture(0)]], From src [[texture(1)]], P, AT) {
    int gain = int(p[1]);
    float2 q = (float2(at) + 0.5) / p[0] - 0.5;
    int2 a = int2(floor(q)), t = int2((q - floor(q)) * 256.0), s = 256 - t;
    int2 last = int2(src.get_width(), src.get_height()) - 1;
    int2 lo = clamp(a, int2(0), last), hi = clamp(a + 1, int2(0), last);
    int4 v = ((bytes(src.read(uint2(lo))) * s.x + bytes(src.read(uint2(hi.x, lo.y))) * t.x) * s.y
            + (bytes(src.read(uint2(lo.x, hi.y))) * s.x + bytes(src.read(uint2(hi))) * t.x) * t.y + 32768) >> 16;
    if (gain != 0) {
        int4 d = bytes(pic.read(at));
        v = int4(d.rgb + ((v.rgb * gain) >> 8), d.a);
    }
    pic.write(unit(v), at);
}

kernel void fx_feedback(To pic [[texture(0)]], From src [[texture(1)]], P, AT) {
    int2 size = int2(src.get_width(), src.get_height());
    float2 mid = float2(size) * 0.5, d = float2(at) + 0.5 - mid;
    float2 q = mid + float2(d.x * p[0] - d.y * p[1], d.x * p[1] + d.y * p[0]) - 0.5;
    int2 a = int2(floor(q));
    int4 v = 0;
    if (a.x >= 0 && a.y >= 0 && a.x < size.x - 1 && a.y < size.y - 1) {
        int2 t = int2((q - floor(q)) * 256.0), s = 256 - t;
        uint2 o = uint2(a);
        v = (bytes(src.read(o)) * s.x + bytes(src.read(o + uint2(1, 0))) * t.x) * s.y
          + (bytes(src.read(o + uint2(0, 1))) * s.x + bytes(src.read(o + uint2(1, 1))) * t.x) * t.y;
        v = ((v >> 16) * int(p[2])) >> 8;
    }
    pic.write(unit(v), at);
}

kernel void fx_chromatic(Both pic [[texture(0)]], From src [[texture(1)]], P, AT) {
    int2 d = int2(p[0], p[1]), last = int2(src.get_width(), src.get_height()) - 1;
    float4 v = pic.read(at);
    v.r = src.read(uint2(clamp(int2(at) + d, int2(0), last))).r;
    v.b = src.read(uint2(clamp(int2(at) - d, int2(0), last))).b;
    pic.write(v, at);
}

/* One thread for each square. */
kernel void fx_pixelate(Both pic [[texture(0)]], P, AT) {
    uint n = uint(p[0]);
    uint2 a = at * n, b = min(a + n, uint2(pic.get_width(), pic.get_height()));
    int4 sum = 0;
    for (uint y = a.y; y < b.y; y++) for (uint x = a.x; x < b.x; x++) sum += bytes(pic.read(uint2(x, y)));
    float4 v = unit(sum / int((b.x - a.x) * (b.y - a.y)));
    for (uint y = a.y; y < b.y; y++) for (uint x = a.x; x < b.x; x++) pic.write(v, uint2(x, y));
}

kernel void fx_grade(Both pic [[texture(0)]], P, constant uchar* lut [[buffer(1)]], AT) {
    int4 d = bytes(pic.read(at));
    int3 c = int3(lut[d.r], lut[256 + d.g], lut[512 + d.b]);
    int lum = (c.r * 54 + c.g * 183 + c.b * 19) >> 8;
    pic.write(unit(int4(lum + (((c - lum) * int(p[0])) >> 8), d.a)), at);
}

kernel void fx_vignette(Both pic [[texture(0)]], P, AT) {
    float2 mid = float2(pic.get_width(), pic.get_height()) * 0.5;
    float t = (length(float2(at) + 0.5 - mid) / length(mid) - p[1]) / p[2];
    if (t <= 0.0) return;
    t = min(t, 1.0);
    t = t * t * (3.0 - 2.0 * t);
    int4 d = bytes(pic.read(at));
    d.rgb = (d.rgb * int((1.0 - p[0] * t) * 256.0)) >> 8;
    pic.write(unit(d), at);
}

static int noise(uint x, uint y, int seed) {
    uint h = x * 374761393u + y * 668265263u + uint(seed) * 362437u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h = h ^ (h >> 16);
    return int(h & 255u) - 128;
}

kernel void fx_grain(Both pic [[texture(0)]], P, AT) {
    int amp = int(p[0]), seed = int(p[1]);
    int3 n = noise(at.x, at.y, seed);
    if (p[2] != 0.0) n.gb = int2(noise(at.x + 977, at.y, seed), noise(at.x + 1954, at.y, seed));
    int4 d = bytes(pic.read(at));
    d.rgb += (n * amp) >> 8;
    pic.write(unit(d), at);
}

kernel void fx_posterize(Both pic [[texture(0)]], P, AT) {
    int l = int(p[0]);
    int4 d = bytes(pic.read(at));
    d.rgb = (((d.rgb * l) / 256) * 255) / (l - 1);
    pic.write(unit(d), at);
}

kernel void fx_invert(Both pic [[texture(0)]], AT) {
    int4 d = bytes(pic.read(at));
    pic.write(unit(int4(255 - d.rgb, d.a)), at);
}

/* p: lines, curve, fringe, corners, flicker as a factor, noise, seed, line period */
kernel void fx_crt(Both pic [[texture(0)]], From src [[texture(1)]], P, AT) {
    int2 size = int2(src.get_width(), src.get_height());
    float2 mid = float2(size) * 0.5, n = (float2(at) + 0.5 - mid) / mid;
    float r2 = dot(n, n), bend = 1.0 + p[1] * 0.12 * r2;
    float line = 1.0 - p[0] * 0.5 * (1.0 + sin(fract(float(at.y) / p[7]) * 6.283185307179586));
    float dim = max(line * p[4] * (1.0 - p[3] * 0.5 * r2 * r2), 0.0);
    float4 v = pic.read(at);
    float dust = p[5] * 0.25 * float(noise(at.x, at.y, int(p[6])));
    for (int ch = 0; ch < 3; ch++) {
        float split = bend * (1.0 + p[2] * 0.006 * float(ch - 1) * (1.0 + r2));
        int2 s = int2(floor(mid + n * split * mid));
        float c = 0.0;
        if (s.x >= 0 && s.y >= 0 && s.x < size.x && s.y < size.y) c = float(bytes(src.read(uint2(s)))[ch]);
        v[ch] = floor(clamp(c * dim + dust, 0.0, 255.0) + 0.5) / 255.0;
    }
    pic.write(v, at);
}
)METAL";
#else
const char mural_fx_shaders[] = "";
#endif
