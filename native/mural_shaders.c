/* The shaders of the GPU canvas, as one string for mural_gpu.m.
 *
 * Everything a batch needs lies in one buffer: records of edges and shapes, coverage that was
 * worked out on the CPU, clip masks, gradient tables and pictures. Offsets are in 4 byte words.
 * This is a source file of its own, so that an edit here is compiled: Flow keeps the object of a
 * native source until that source changes, and does not look at what it includes. */
#if defined(__APPLE__)
const char mural_shaders[] = R"METAL(
#include <metal_stdlib>
using namespace metal;

struct Edge { float4 p; float4 at; };             /* x0 y0 x1 y1 in the box; atlas x y, right side, box h */
struct Shape {
    int4 box;                                     /* x0 y0 x1 y1 on the canvas */
    int4 how;                                     /* atlas x, atlas y, rule, cover: 0 rect 1 atlas 2 words */
    int4 kind;                                    /* paint, blend, spread, coverage offset */
    int4 data;                                    /* mask, table, picture, picture stride */
    int4 tex;                                     /* the part of the picture that is read */
    float4 color;                                 /* premultiplied */
    float4 m;                                     /* canvas to paint space */
    float4 t;                                     /* the rest of it, opacity, paint alpha */
    float4 g0;                                    /* gradient x0 y0 x1 y1 */
    float4 g1;                                    /* gradient r0 r1 */
    float4 rect;                                  /* a plain rectangle */
};
struct EdgeOut { float4 pos [[position]]; float4 p [[flat]]; float2 at [[flat]]; };
struct ShapeOut { float4 pos [[position]]; uint id [[flat]]; };
struct Size { float2 canvas; float2 atlas; };

static float4 place(float2 p, float2 size) {
    return float4(p.x / size.x * 2.0 - 1.0, 1.0 - p.y / size.y * 2.0, 0.0, 1.0);
}

vertex EdgeOut edge_vs(uint v [[vertex_id]], uint i [[instance_id]],
                       device const Edge* edges [[buffer(0)]], constant Size& size [[buffer(1)]]) {
    Edge e = edges[i];
    float2 wh = e.at.zw;
    float lo = clamp(floor(min(e.p.x, e.p.z)), 0.0, wh.x);
    float top = clamp(floor(min(e.p.y, e.p.w)), 0.0, wh.y);
    float end = clamp(ceil(max(e.p.y, e.p.w)), 0.0, wh.y);
    float2 q = float2((v & 1) ? wh.x : lo, (v & 2) ? end : top);
    EdgeOut o;
    o.pos = place(e.at.xy + q, size.atlas);
    o.p = e.p;
    o.at = e.at.xy;
    return o;
}

/* The signed share of this pixel that lies right of the edge. The edges of a shape add up to its
 * winding, times how much of the pixel it covers. */
fragment float edge_fs(EdgeOut in [[stage_in]]) {
    float2 px = floor(in.pos.xy) - in.at;
    float dir = 1.0;
    float2 a = in.p.xy, b = in.p.zw;
    if (a.y > b.y) { float2 s = a; a = b; b = s; dir = -1.0; }
    float y0 = max(px.y, a.y), y1 = min(px.y + 1.0, b.y);
    if (y1 <= y0) return 0.0;
    float slope = (b.x - a.x) / (b.y - a.y);
    float xa = a.x + (y0 - a.y) * slope, xb = a.x + (y1 - a.y) * slope;
    float hi = px.x + 1.0 - min(xa, xb), lo = px.x + 1.0 - max(xa, xb);
    float share;
    if (lo >= 1.0) share = 1.0;
    else if (hi <= 0.0) share = 0.0;
    else if (hi - lo < 1e-3) share = clamp(0.5 * (hi + lo), 0.0, 1.0);
    else {
        float u = clamp(hi, 0.0, 1.0), w = clamp(lo, 0.0, 1.0);
        share = (max(hi - 1.0, 0.0) + 0.5 * (u * u - w * w)) / (hi - lo);
    }
    return dir * (y1 - y0) * share;
}

vertex ShapeOut shape_vs(uint v [[vertex_id]], uint i [[instance_id]],
                         device const Shape* shapes [[buffer(0)]], constant Size& size [[buffer(1)]]) {
    int4 b = shapes[i].box;
    ShapeOut o;
    o.pos = place(float2((v & 1) ? b.z : b.x, (v & 2) ? b.w : b.y), size.canvas);
    o.id = i;
    return o;
}

static float channel(int mode, float cb, float cs) {
    switch (mode) {
    case 2: return cb * cs;
    case 3: return cb + cs - cb * cs;
    case 4: return cb <= 0.5 ? 2.0 * cb * cs : 1.0 - 2.0 * (1.0 - cb) * (1.0 - cs);
    case 5: return min(cb, cs);
    case 6: return max(cb, cs);
    case 7: return cb <= 0.0 ? 0.0 : cs >= 1.0 ? 1.0 : min(cb / (1.0 - cs), 1.0);
    case 8: return cb >= 1.0 ? 1.0 : cs <= 0.0 ? 0.0 : max(1.0 - (1.0 - cb) / cs, 0.0);
    case 9: return cs <= 0.5 ? 2.0 * cb * cs : 1.0 - 2.0 * (1.0 - cb) * (1.0 - cs);
    case 10: {
        if (cs <= 0.5) return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
        float d = cb <= 0.25 ? ((16.0 * cb - 12.0) * cb + 4.0) * cb : sqrt(cb);
        return cb + (2.0 * cs - 1.0) * (d - cb);
    }
    case 11: return abs(cb - cs);
    case 12: return cb + cs - 2.0 * cb * cs;
    }
    return cs;
}

static float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
static float sat(float3 c) { return max3(c.r, c.g, c.b) - min3(c.r, c.g, c.b); }
static float3 set_lum(float3 c, float l) {
    c += l - lum(c);
    float ll = lum(c), lo = min3(c.r, c.g, c.b), hi = max3(c.r, c.g, c.b);
    if (lo < 0.0) c = ll + (c - ll) * ll / (ll - lo);
    if (hi > 1.0) c = ll + (c - ll) * (1.0 - ll) / (hi - ll);
    return c;
}
static float3 set_sat(float3 c, float s) {
    float lo = min3(c.r, c.g, c.b), hi = max3(c.r, c.g, c.b);
    return hi - lo <= 0.0 ? float3(0.0) : (c - lo) * s / (hi - lo);
}
static float3 mixed(int mode, float3 b, float3 u) {
    if (mode == 22) return set_lum(set_sat(u, sat(b)), lum(b));
    if (mode == 23) return set_lum(set_sat(b, sat(u)), lum(b));
    if (mode == 24) return set_lum(u, lum(b));
    if (mode == 25) return set_lum(b, lum(u));
    return float3(channel(mode, b.r, u.r), channel(mode, b.g, u.g), channel(mode, b.b, u.b));
}

static float4 texel(device const uchar4* tex, int stride, int4 part, int x, int y) {
    x = clamp(x, part.x, part.z - 1) - part.x;
    y = clamp(y, part.y, part.w - 1) - part.y;
    return float4(tex[y * stride + x]) / 255.0;
}

static float4 paint(device const Shape& s, float2 p, device const float* words) {
    if (s.kind.x == 0) return s.color;
    float2 u = float2(s.m.x * p.x + s.m.z * p.y + s.t.x, s.m.y * p.x + s.m.w * p.y + s.t.y);
    if (s.kind.x == 4) {
        device const uchar4* tex = (device const uchar4*)(words + s.data.z);
        u -= 0.5;
        float2 f = floor(u), k = u - f;
        int2 i = int2(f);
        float4 top = mix(texel(tex, s.data.w, s.tex, i.x, i.y), texel(tex, s.data.w, s.tex, i.x + 1, i.y), k.x);
        float4 low = mix(texel(tex, s.data.w, s.tex, i.x, i.y + 1), texel(tex, s.data.w, s.tex, i.x + 1, i.y + 1), k.x);
        return mix(top, low, k.y) * s.t.w;
    }
    float t;
    float2 d = s.g0.zw - s.g0.xy, e = u - s.g0.xy;
    if (s.kind.x == 1) t = dot(e, d) / max(dot(d, d), 1e-12);
    else if (s.kind.x == 2) {
        float span = s.g1.y - s.g1.x;
        t = (length(e) - s.g1.x) / (abs(span) < 1e-6 ? 1e-6 : span);
    } else {
        t = (atan2(e.y, e.x) - s.g1.x) / 6.283185307179586;
        t -= floor(t);
    }
    if (s.kind.z == 1) t -= floor(t);
    else if (s.kind.z == 2) { t -= 2.0 * floor(t * 0.5); if (t > 1.0) t = 2.0 - t; }
    int k = int(clamp(t, 0.0, 1.0) * 255.0 + 0.5);
    return ((device const packed_float4*)(words + s.data.y))[k] * s.t.w;
}

fragment float4 shape_fs(ShapeOut in [[stage_in]], float4 d [[color(0)]],
                         device const Shape* shapes [[buffer(0)]], device const float* words [[buffer(2)]],
                         constant Size& size [[buffer(1)]], texture2d<float> atlas [[texture(0)]]) {
    device const Shape& s = shapes[in.id];
    int2 px = int2(in.pos.xy), at = px - s.box.xy;
    float geo;
    if (s.how.w == 0) {
        float2 p = float2(px);
        float2 o = clamp(min(p + 1.0, s.rect.zw) - max(p, s.rect.xy), 0.0, 1.0);
        geo = o.x * o.y;
    } else if (s.how.w == 1) {
        geo = abs(atlas.read(uint2(at + s.how.xy)).r);
        float whole = round(geo);
        if (abs(geo - whole) < 2e-5) geo = whole;
        if (s.how.z == 1) { geo -= 2.0 * floor(geo * 0.5); if (geo > 1.0) geo = 2.0 - geo; }
        geo = min(geo, 1.0);
    } else {
        geo = words[s.kind.w + at.y * (s.box.z - s.box.x) + at.x];
    }
    if (s.data.x >= 0) {
        geo *= float(((device const uchar*)(words + s.data.x))[px.y * int(size.canvas.x) + px.x]) / 255.0;
    }
    float c = geo * s.t.z;
    if (c < 0.002) return d;
    int mode = s.kind.y;
    float4 full = paint(s, float2(px) + 0.5, words);
    float4 v = full * c;
    if (mode == 0 && v.a >= 0.999) return float4(saturate(v.rgb), 1.0);
    float4 r;
    if (mode == 0) r = v + d * (1.0 - v.a);
    else if (mode == 1) r = v + d;
    else if (mode == 13) r = d * (1.0 - v.a);
    else if (mode == 14) r = d + v * (1.0 - d.a);
    else if (mode == 15) r = float4(v.rgb * d.a + d.rgb * (1.0 - v.a), d.a);
    else if (mode == 16) r = v * (1.0 - d.a) + d * (1.0 - v.a);
    else if (mode >= 17 && mode <= 21) {
        float4 f = full * s.t.z;
        float ks = 1.0, kd = 0.0, pa = f.a;
        if (mode == 17) { ks = d.a; pa = f.a * d.a; }
        else if (mode == 18) { ks = 1.0 - d.a; pa = f.a * ks; }
        else if (mode == 19) { ks = 0.0; kd = f.a; pa = d.a * f.a; }
        else if (mode == 20) { ks = 1.0 - d.a; kd = f.a; }
        r = d * (1.0 - geo) + float4(f.rgb * ks + d.rgb * kd, pa) * geo;
    } else {
        float both = v.a * d.a;
        float3 u = v.a > 0.0 ? v.rgb / v.a : float3(0.0);
        float3 b = d.a > 0.0 ? d.rgb / d.a : float3(0.0);
        r.rgb = v.rgb * (1.0 - d.a) + d.rgb * (1.0 - v.a) + both * mixed(mode, b, u);
        r.a = v.a + d.a - both;
    }
    r.a = min(r.a, 1.0);
    return float4(clamp(r.rgb, 0.0, r.a), max(r.a, 0.0));
}

vertex float4 show_vs(uint v [[vertex_id]]) {
    return float4(float2((v << 1) & 2, v & 2) * 2.0 - 1.0, 0.0, 1.0);
}
fragment float4 show_fs(float4 pos [[position]], texture2d<float> t [[texture(0)]]) {
    return float4(t.read(uint2(pos.xy)).rgb, 1.0);
}
)METAL";
#else
const char mural_shaders[] = "";
#endif
