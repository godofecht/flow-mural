/* The GPU canvas: shapes drawn with Metal, in the order they were made.
 *
 * A batch is two passes. The first adds the edges of every shape into an atlas of signed
 * coverage. The second paints the shapes onto the picture, with the blend worked out in the
 * shader from the pixel that is there. That needs an Apple GPU; on any other the canvas stays on
 * the CPU, and so does every caller, since mural_gpu_open returns null.
 *
 * The picture lives on one side at a time. `side` says which copy is current, and
 * mural_gpu_sync brings the pixels to the CPU for an effect or a read. */
#include <stdint.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

extern const char mural_shaders[]; /* native/mural_shaders.c */

enum { SLOTS = 3, MASKS = 8, PARAMS = 31 };
enum { SIDE_BOTH, SIDE_CPU, SIDE_GPU };
/* A shape whose edges touch more pixels than this is covered on the CPU and painted here. */
static const double EDGE_COST = 6e6;
static const size_t FIRST_BUFFER = 1u << 20;

typedef struct { float p[4], at[4]; } Edge;
typedef struct {
    int32_t box[4], how[4], kind[4], data[4], tex[4];
    float color[4], m[4], t[4], g0[4], g1[4], rect[4];
} Shape;
typedef struct { float canvas[2], atlas[2]; } Sizes;
typedef struct { id<MTLBuffer> buffer; id<MTLCommandBuffer> sent; } Slot;

typedef struct {
    int32_t w, h, aw, ah, side;
    uint8_t* px;
    id<MTLTexture> picture, atlas;
    id<MTLTexture> spare[3]; /* for effects: one of the full size, two smaller */
    id<MTLCommandBuffer> commands;
    Slot slot[SLOTS];
    int32_t now;
    size_t used;
    Shape* shapes;
    Edge* edges;
    int32_t ns, ne, cap_s, cap_e;
    int32_t shelf_x, shelf_y, shelf_h, batch;
    int32_t mask_at[MASKS];
    bool clear;
    double clear_color[4];
} Gpu;

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> edge_pipe, shape_pipe, show_pipe;
static int32_t ready;
static Gpu* shown;
static int32_t shown_frames, drawn_shapes;

static id<MTLRenderPipelineState> make_pipe(id<MTLLibrary> lib, NSString* v, NSString* f, MTLPixelFormat format, bool add) {
    MTLRenderPipelineDescriptor* d = [[MTLRenderPipelineDescriptor new] autorelease];
    d.vertexFunction = [[lib newFunctionWithName:v] autorelease];
    d.fragmentFunction = [[lib newFunctionWithName:f] autorelease];
    d.colorAttachments[0].pixelFormat = format;
    if (add) {
        d.colorAttachments[0].blendingEnabled = YES;
        d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
        d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOne;
    }
    NSError* error = nil;
    id<MTLRenderPipelineState> p = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!p) NSLog(@"mural: %@", error.localizedDescription);
    return p;
}

static bool set_up(void) {
    if (ready) return ready > 0;
    ready = -1;
    device = MTLCreateSystemDefaultDevice();
    if (!device || ![device supportsFamily:MTLGPUFamilyApple7]) return false;
    queue = [device newCommandQueue];
    NSError* error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:[NSString stringWithUTF8String:mural_shaders] options:nil error:&error];
    if (!lib) {
        NSLog(@"mural: %@", error.localizedDescription);
        return false;
    }
    edge_pipe = make_pipe(lib, @"edge_vs", @"edge_fs", MTLPixelFormatR32Float, true);
    shape_pipe = make_pipe(lib, @"shape_vs", @"shape_fs", MTLPixelFormatRGBA8Unorm, false);
    show_pipe = make_pipe(lib, @"show_vs", @"show_fs", MTLPixelFormatBGRA8Unorm, false);
    [lib release];
    if (queue && edge_pipe && shape_pipe && show_pipe) ready = 1;
    return ready > 0;
}

static id<MTLTexture> texture(MTLPixelFormat format, int32_t w, int32_t h, MTLStorageMode mode) {
    MTLTextureDescriptor* d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    if (format == MTLPixelFormatRGBA8Unorm) d.usage |= MTLTextureUsageShaderWrite; /* effects */
    d.storageMode = mode;
    return [device newTextureWithDescriptor:d];
}

static void forget_batch(Gpu* g) {
    g->ns = g->ne = 0;
    g->shelf_x = g->shelf_y = g->shelf_h = 0;
    g->batch++;
}

/* Gives the spare pictures back. A frame in flight keeps its own hold on them. */
void mural_gpu_trim(void* handle) {
    Gpu* g = handle;
    for (int i = 0; i < 3; i++) {
        [g->spare[i] release];
        g->spare[i] = nil;
    }
}

void mural_gpu_close(void* handle) {
    Gpu* g = handle;
    if (!g) return;
    if (shown == g) shown = NULL;
    [g->commands release];
    for (int i = 0; i < SLOTS; i++) {
        [g->slot[i].sent waitUntilCompleted];
        [g->slot[i].sent release];
        [g->slot[i].buffer release];
    }
    mural_gpu_trim(g);
    [g->picture release];
    [g->atlas release];
    free(g->shapes);
    free(g->edges);
    free(g);
}

/* A canvas of w by h pixels, transparent. Null where there is no Apple GPU. */
void* mural_gpu_open(int32_t w, int32_t h) {
    @autoreleasepool {
        if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || !set_up()) return NULL;
        Gpu* g = calloc(1, sizeof(Gpu));
        if (!g) return NULL;
        g->w = w;
        g->h = h;
        g->aw = w > 1024 ? w : 1024;
        g->ah = h > 1024 ? h : 1024;
        g->picture = texture(MTLPixelFormatRGBA8Unorm, w, h, MTLStorageModeShared);
        g->atlas = texture(MTLPixelFormatR32Float, g->aw, g->ah, MTLStorageModePrivate);
        g->side = SIDE_GPU;
        g->clear = true;
        for (int i = 0; i < MASKS; i++) g->mask_at[i] = -1;
        if (!g->picture || !g->atlas) {
            mural_gpu_close(g);
            return NULL;
        }
        return g;
    }
}

static size_t batch_bytes(Gpu* g) {
    return (size_t)(g->ns + 1) * sizeof(Shape) + (size_t)g->ne * sizeof(Edge) + 512;
}

static size_t put(Gpu* g, const void* from, size_t bytes, size_t align) {
    size_t at = (g->used + align - 1) & ~(align - 1);
    if (from) memcpy((uint8_t*)g->slot[g->now].buffer.contents + at, from, bytes);
    g->used = at + bytes;
    return at;
}

/* Encodes what waits: the edges into the atlas, then the shapes onto the picture. */
static void encode(Gpu* g) {
    if (!g->ns && !g->clear) return;
    if (!g->commands) g->commands = [[queue commandBuffer] retain];
    Sizes size = {{(float)g->w, (float)g->h}, {(float)g->aw, (float)g->ah}};
    id<MTLBuffer> buffer = g->slot[g->now].buffer;
    if (g->ne) {
        size_t at = put(g, g->edges, (size_t)g->ne * sizeof(Edge), 256);
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = g->atlas;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [g->commands renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:edge_pipe];
        [enc setVertexBuffer:buffer offset:at atIndex:0];
        [enc setVertexBytes:&size length:sizeof(size) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:(NSUInteger)g->ne];
        [enc endEncoding];
    }
    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = g->picture;
    pass.colorAttachments[0].loadAction = g->clear ? MTLLoadActionClear : MTLLoadActionLoad;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(g->clear_color[0], g->clear_color[1], g->clear_color[2], g->clear_color[3]);
    id<MTLRenderCommandEncoder> enc = [g->commands renderCommandEncoderWithDescriptor:pass];
    if (g->ns) {
        size_t at = put(g, g->shapes, (size_t)g->ns * sizeof(Shape), 256);
        [enc setRenderPipelineState:shape_pipe];
        [enc setVertexBuffer:buffer offset:at atIndex:0];
        [enc setVertexBytes:&size length:sizeof(size) atIndex:1];
        [enc setFragmentBuffer:buffer offset:at atIndex:0];
        [enc setFragmentBytes:&size length:sizeof(size) atIndex:1];
        [enc setFragmentBuffer:buffer offset:0 atIndex:2];
        [enc setFragmentTexture:g->atlas atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:(NSUInteger)g->ns];
    }
    [enc endEncoding];
    g->clear = false;
    forget_batch(g);
}

/* Sends what was encoded and moves on to the next buffer, once the GPU is done with it. */
static void submit(Gpu* g) {
    encode(g);
    if (!g->commands) return;
    Slot* s = &g->slot[g->now];
    [g->commands commit];
    [s->sent release];
    s->sent = g->commands;
    g->commands = nil;
    g->now = (g->now + 1) % SLOTS;
    [g->slot[g->now].sent waitUntilCompleted];
    g->used = 0;
    for (int i = 0; i < MASKS; i++) g->mask_at[i] = -1;
}

/* Makes sure the buffer in use has room for `bytes` more, and for the records of the batch. */
static bool room(Gpu* g, size_t bytes) {
    size_t need = g->used + bytes + batch_bytes(g);
    id<MTLBuffer> have = g->slot[g->now].buffer;
    if (have && need <= have.length) return true;
    size_t grown = have ? have.length * 2 : FIRST_BUFFER;
    if (g->used || g->ns) {
        submit(g);
        need = bytes + batch_bytes(g);
        have = g->slot[g->now].buffer;
        if (have && have.length >= need && have.length >= grown) return true;
    }
    while (grown < need) grown *= 2;
    [g->slot[g->now].buffer release];
    g->slot[g->now].buffer = [device newBufferWithLength:grown options:MTLResourceStorageModeShared];
    return g->slot[g->now].buffer != nil;
}

static bool grow(void** list, int32_t* cap, int32_t need, size_t each) {
    if (need <= *cap) return true;
    int32_t n = *cap ? *cap : 256;
    while (n < need) n *= 2;
    void* p = realloc(*list, (size_t)n * each);
    if (!p) return false;
    *list = p;
    *cap = n;
    return true;
}

/* A place for w by h pixels in the atlas. A full atlas ends the batch. */
static void atlas_place(Gpu* g, int32_t w, int32_t h, int32_t* at) {
    if (g->shelf_x + w > g->aw || h > g->shelf_h) {
        g->shelf_y += g->shelf_h;
        g->shelf_x = 0;
        g->shelf_h = h;
    }
    if (g->shelf_y + h > g->ah) {
        encode(g);
        g->shelf_h = h;
    }
    at[0] = g->shelf_x;
    at[1] = g->shelf_y;
    g->shelf_x += w;
}

/* The record of a shape from the numbers canvas_gpu writes (src/gpu.flow), with its table, its
 * picture and its clip copied next to it. `extra` is room the caller needs in the same buffer. */
static Shape* begin_shape(Gpu* g, const double* p, const uint8_t* tex, int32_t stride, const double* table,
                          const uint8_t* mask, size_t extra) {
    int32_t tw = (int32_t)(p[27] - p[25]), th = (int32_t)(p[28] - p[26]);
    int32_t kind = (int32_t)p[5], level = (int32_t)p[30];
    bool picture = kind == 4 && tex && tw > 0 && th > 0;
    if (kind == 4 && !picture) return NULL;
    size_t bytes = extra + 1024;
    if (picture) bytes += (size_t)tw * (size_t)th * 4;
    if (kind >= 1 && kind <= 3) bytes += 4096;
    if (mask) bytes += (size_t)g->w * (size_t)g->h;
    if (!room(g, bytes) || !grow((void**)&g->shapes, &g->cap_s, g->ns + 1, sizeof(Shape))) return NULL;
    if (g->side == SIDE_CPU) {
        /* mural_gpu_sync waited for the GPU, and nothing was sent since. */
        [g->picture replaceRegion:MTLRegionMake2D(0, 0, g->w, g->h) mipmapLevel:0 withBytes:g->px bytesPerRow:(NSUInteger)g->w * 4];
    }
    g->side = SIDE_GPU;
    Shape* s = &g->shapes[g->ns];
    memset(s, 0, sizeof(*s));
    for (int i = 0; i < 4; i++) {
        s->box[i] = (int32_t)p[i];
        s->color[i] = (float)p[6 + i];
        s->m[i] = (float)p[10 + i];
        s->g0[i] = (float)p[18 + i];
        s->tex[i] = (int32_t)p[25 + i];
    }
    s->how[2] = (int32_t)p[4];
    s->kind[0] = kind;
    s->kind[1] = (int32_t)p[29];
    s->kind[2] = (int32_t)p[24];
    s->t[0] = (float)p[14];
    s->t[1] = (float)p[15];
    s->t[2] = (float)p[16];
    s->t[3] = (float)p[17];
    s->g1[0] = (float)p[22];
    s->g1[1] = (float)p[23];
    s->data[0] = -1;
    if (kind >= 1 && kind <= 3) {
        size_t at = put(g, NULL, 4096, 16);
        float* to = (float*)((uint8_t*)g->slot[g->now].buffer.contents + at);
        for (int i = 0; i < 1024; i++) to[i] = (float)table[i];
        s->data[1] = (int32_t)(at / 4);
    }
    if (picture) {
        size_t at = put(g, NULL, (size_t)tw * (size_t)th * 4, 16);
        uint8_t* to = (uint8_t*)g->slot[g->now].buffer.contents + at;
        const uint8_t* from = tex + ((size_t)s->tex[1] * (size_t)stride + (size_t)s->tex[0]) * 4;
        for (int32_t y = 0; y < th; y++) memcpy(to + (size_t)y * tw * 4, from + (size_t)y * stride * 4, (size_t)tw * 4);
        s->data[2] = (int32_t)(at / 4);
        s->data[3] = tw;
    }
    if (mask) {
        if (g->mask_at[level] < 0) g->mask_at[level] = (int32_t)(put(g, mask, (size_t)g->w * (size_t)g->h, 16) / 4);
        s->data[0] = g->mask_at[level];
    }
    return s;
}

/* Draws the shape with these edges, five numbers each: both ends, and the right side of the
 * closed outline the edge is part of. Past that side the outline adds up to nothing. 0 when it is cheaper to cover it on the
 * CPU: the caller then uses mural_gpu_cover. */
int32_t mural_gpu_shape(void* handle, const float* e, int32_t n, const double* p, const uint8_t* tex, int32_t stride,
                        const double* table, const uint8_t* mask) {
    Gpu* g = handle;
    float bx = (float)p[0], by = (float)p[1];
    int32_t w = (int32_t)(p[2] - p[0]), h = (int32_t)(p[3] - p[1]);
    /* Two upright edges of the same height are a rectangle, and need no coverage of their own. */
    bool rect = n == 2 && e[0] == e[2] && e[5] == e[7] && e[1] == e[8] && e[3] == e[6];
    if (!rect) {
        double cost = 0;
        for (int32_t i = 0; i < n; i++) {
            const float* q = e + i * 5;
            float x = q[0] < q[2] ? q[0] : q[2];
            float until = q[4] < bx + w ? q[4] : bx + w;
            if (x < bx) x = bx;
            if (x < until) cost += (fabsf(q[3] - q[1]) + 1.0) * (until - x);
        }
        if (cost > EDGE_COST) return 0;
    }
    @autoreleasepool {
        int32_t at[2] = {0, 0};
        if (!rect) atlas_place(g, w, h, at);
        int32_t batch = g->batch;
        Shape* s = begin_shape(g, p, tex, stride, table, mask, rect ? 0 : (size_t)n * sizeof(Edge));
        if (!s) return 1;
        if (!rect && g->batch != batch) atlas_place(g, w, h, at); /* the batch was sent to make room */
        if (rect) {
            s->rect[0] = e[0] < e[5] ? e[0] : e[5];
            s->rect[1] = e[1] < e[3] ? e[1] : e[3];
            s->rect[2] = e[0] < e[5] ? e[5] : e[0];
            s->rect[3] = e[1] < e[3] ? e[3] : e[1];
        } else {
            if (!grow((void**)&g->edges, &g->cap_e, g->ne + n, sizeof(Edge))) return 1;
            s->how[0] = at[0];
            s->how[1] = at[1];
            s->how[3] = 1;
            for (int32_t i = 0; i < n; i++) {
                const float* q = e + i * 5;
                float until = ceilf(q[4]) - bx;
                if (until > w) until = w;
                if (until <= 0) continue;
                g->edges[g->ne++] = (Edge){{q[0] - bx, q[1] - by, q[2] - bx, q[3] - by}, {at[0], at[1], until, h}};
            }
        }
        g->ns++;
        drawn_shapes++;
    }
    return 1;
}

/* Draws a shape whose coverage the caller writes: one number from 0 to 1 for each pixel of the
 * box, row by row, before any other call. Null when there is nothing to write. */
float* mural_gpu_cover(void* handle, const double* p, const uint8_t* tex, int32_t stride, const double* table, const uint8_t* mask) {
    Gpu* g = handle;
    size_t bytes = (size_t)(p[2] - p[0]) * (size_t)(p[3] - p[1]) * 4;
    @autoreleasepool {
        Shape* s = begin_shape(g, p, tex, stride, table, mask, bytes);
        if (!s) return NULL;
        size_t at = put(g, NULL, bytes, 16);
        s->how[3] = 2;
        s->kind[3] = (int32_t)(at / 4);
        g->ns++;
        drawn_shapes++;
        return (float*)((uint8_t*)g->slot[g->now].buffer.contents + at);
    }
}

/* For the effects in mural_gpu_fx.m. */
id<MTLDevice> mural_gpu_device(void) { return device; }
id<MTLTexture> mural_gpu_picture(void* handle) { return ((Gpu*)handle)->picture; }

/* A spare picture, kept until it is asked for in another size. */
id<MTLTexture> mural_gpu_spare(void* handle, int32_t which, int32_t w, int32_t h) {
    Gpu* g = handle;
    id<MTLTexture> t = g->spare[which];
    if (!t || (int32_t)t.width != w || (int32_t)t.height != h) {
        [t release];
        t = g->spare[which] = texture(MTLPixelFormatRGBA8Unorm, w, h, MTLStorageModePrivate);
    }
    return t;
}

/* Encodes what was drawn so far and gives the commands an effect goes on in. */
id<MTLCommandBuffer> mural_gpu_effect_begin(void* handle) {
    Gpu* g = handle;
    if (g->side == SIDE_CPU) {
        [g->picture replaceRegion:MTLRegionMake2D(0, 0, g->w, g->h) mipmapLevel:0 withBytes:g->px bytesPerRow:(NSUInteger)g->w * 4];
    }
    g->side = SIDE_GPU;
    room(g, 0);
    encode(g);
    if (!g->commands) g->commands = [[queue commandBuffer] retain];
    return g->commands;
}

/* Fills the picture with one premultiplied colour. What waited to be drawn is under it. */
void mural_gpu_clear(void* handle, double r, double green, double b, double a) {
    Gpu* g = handle;
    forget_batch(g);
    g->clear = true;
    g->clear_color[0] = r;
    g->clear_color[1] = green;
    g->clear_color[2] = b;
    g->clear_color[3] = a;
    g->side = SIDE_GPU;
}

/* The clip at this level has new bytes. */
void mural_gpu_mask(void* handle, int32_t level) {
    if (level >= 0 && level < MASKS) ((Gpu*)handle)->mask_at[level] = -1;
}

/* Brings the picture to px. With `write` the caller is about to change it there. */
void mural_gpu_sync(void* handle, uint8_t* px, int32_t write) {
    Gpu* g = handle;
    @autoreleasepool {
        if (g->side == SIDE_GPU) {
            submit(g);
            for (int i = 0; i < SLOTS; i++) [g->slot[i].sent waitUntilCompleted];
            [g->picture getBytes:px bytesPerRow:(NSUInteger)g->w * 4 fromRegion:MTLRegionMake2D(0, 0, g->w, g->h) mipmapLevel:0];
            g->side = SIDE_BOTH;
        }
    }
    g->px = px;
    if (write) g->side = SIDE_CPU;
}

/* Flow's window calls this in place of its own present (gfx_set_present_hook). */
static int32_t present(void* layer_ptr, const uint8_t* rgb, const uint8_t* overlay, int32_t w, int32_t h,
                       uint64_t version, int32_t has_overlay, int32_t x0, int32_t y0, int32_t x1, int32_t y1) {
    (void)rgb; (void)overlay; (void)version; (void)has_overlay; (void)x0; (void)y0; (void)x1; (void)y1;
    Gpu* g = shown;
    if (!g || !layer_ptr || g->w != w || g->h != h) return 0;
    @autoreleasepool {
        if (g->side == SIDE_CPU) {
            [g->picture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:g->px bytesPerRow:(NSUInteger)w * 4];
            g->side = SIDE_BOTH;
        }
        submit(g);
        CAMetalLayer* layer = (CAMetalLayer*)layer_ptr;
        if (layer.device != device) {
            layer.device = device;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly = YES;
            layer.opaque = YES;
            layer.contentsGravity = kCAGravityTopLeft;
        }
        CGSize size = CGSizeMake(w, h);
        if (!CGSizeEqualToSize(layer.drawableSize, size)) layer.drawableSize = size;
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return 1; /* the last frame stays up */
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [commands renderCommandEncoderWithDescriptor:pass];
        [enc setRenderPipelineState:show_pipe];
        [enc setFragmentTexture:g->picture atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        [commands presentDrawable:drawable];
        [commands commit];
        shown_frames++;
    }
    return 1;
}

/* Makes this the canvas the window shows, and gives the present function for the hook. */
void* mural_gpu_present(void* handle) {
    shown = handle;
    return (void*)present;
}

int32_t mural_gpu_shown(void) { return shown_frames; }
int32_t mural_gpu_drawn(void) { return drawn_shapes; }

#else

void* mural_gpu_open(int32_t w, int32_t h) { (void)w; (void)h; return NULL; }
void mural_gpu_close(void* g) { (void)g; }
void mural_gpu_trim(void* g) { (void)g; }
int32_t mural_gpu_shape(void* g, const float* e, int32_t n, const double* p, const uint8_t* tex, int32_t stride,
                        const double* table, const uint8_t* mask) {
    (void)g; (void)e; (void)n; (void)p; (void)tex; (void)stride; (void)table; (void)mask;
    return 0;
}
float* mural_gpu_cover(void* g, const double* p, const uint8_t* tex, int32_t stride, const double* table, const uint8_t* mask) {
    (void)g; (void)p; (void)tex; (void)stride; (void)table; (void)mask;
    return NULL;
}
void mural_gpu_clear(void* g, double r, double green, double b, double a) { (void)g; (void)r; (void)green; (void)b; (void)a; }
void mural_gpu_mask(void* g, int32_t level) { (void)g; (void)level; }
void mural_gpu_sync(void* g, uint8_t* px, int32_t write) { (void)g; (void)px; (void)write; }
void* mural_gpu_present(void* g) { (void)g; return NULL; }
int32_t mural_gpu_shown(void) { return 0; }
int32_t mural_gpu_drawn(void) { return 0; }

#endif
