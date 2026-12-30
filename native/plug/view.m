/* The editor of a plugin: a view that draws the sketch with Metal and gives it the pointer. The
 * sketch is always laid out at its own size, and a larger or smaller view scales it.
 *
 * Every plugin and every format needs its own class names, since one program can hold them all.
 * MURAL_VIEW and CPLUG_AUV2_VIEW_CLASS come from tools/plugin.sh. */
#import <AudioToolbox/AudioToolbox.h>
#import <AudioUnit/AUCocoaUIView.h>
#import <Cocoa/Cocoa.h>
#import <QuartzCore/CAMetalLayer.h>

#include <cplug.h>

#include "plug.h"

void* mural_create(int32_t w, int32_t h, double scale);
void mural_destroy(void* m);
void mural_resize(void* m, int32_t w, int32_t h, double scale);
void* mural_begin(void* m, double seconds);
void* mural_on_gpu(void* m);
int32_t mural_pixel_width(void* m);
int32_t mural_pixel_height(void* m);
void mural_pointer(void* m, double x, double y, int32_t down);
void mural_wheel(void* m, double amount);
void* mural_gpu_present(void* canvas);
typedef int32_t (*Present)(void* layer, const uint8_t* rgb, const uint8_t* overlay, int32_t w, int32_t h,
                           uint64_t version, int32_t has_overlay, int32_t x0, int32_t y0, int32_t x1, int32_t y1);

@interface MURAL_VIEW : NSView {
@public
    void* instance;
    void* sketch;
    void* canvas;
    double scale;
    CFTimeInterval start;
    NSTimer* timer;
    NSPoint at;
    BOOL down, seen_down, let_go;
    double last[CPLUG_NUM_PARAMS];
    BOOL held[CPLUG_NUM_PARAMS];
    int frames;
}
- (instancetype)initWithInstance:(void*)it;
- (void)drawNow;
- (void)close;
@end

static NSHashTable<MURAL_VIEW*>* editors; /* weak, main thread */

@implementation MURAL_VIEW

- (instancetype)initWithInstance:(void*)it {
    self = [super initWithFrame:NSMakeRect(0, 0, plug_size(0) * 0.8, plug_size(1) * 0.8)];
    if (!self) return nil;
    instance = it;
    CAMetalLayer* layer = [CAMetalLayer layer];
    layer.backgroundColor = CGColorGetConstantColor(kCGColorBlack);
    self.layer = layer;
    self.wantsLayer = YES;
    start = CACurrentMediaTime();
    if (!editors) editors = [NSHashTable weakObjectsHashTable];
    [editors addObject:self];
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { (void)event; return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

/* A timer runs only while the view is in a window. It holds the view weakly, so a closed
 * editor goes away. */
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [timer invalidate];
    timer = nil;
    if (!self.window) {
        [self letGo];
        return;
    }
    __weak MURAL_VIEW* me = self;
    timer = [NSTimer timerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer* t) {
        MURAL_VIEW* view = me;
        if (view) [view drawNow];
        else [t invalidate];
    }];
    timer.tolerance = 0.002;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
}

- (void)drawNow {
    if (!instance || !self.window.isVisible || self.hiddenOrHasHiddenAncestor) return;
    NSSize size = self.bounds.size;
    if (size.width < 8 || size.height < 8) return;
    double want = self.window.backingScaleFactor * fmin(size.width / plug_size(0), size.height / plug_size(1));
    @autoreleasepool {
        if (!sketch) sketch = mural_create(plug_size(0), plug_size(1), want);
        else if (fabs(want - scale) > 0.0001) mural_resize(sketch, plug_size(0), plug_size(1), want);
        if (fabs(want - scale) > 0.0001 || !canvas) canvas = mural_on_gpu(sketch);
        scale = want;
        if (!canvas) return; /* no Apple GPU */
        CAMetalLayer* layer = (CAMetalLayer*)self.layer;
        layer.contentsScale = self.window.backingScaleFactor;

        double toSketch = self.window.backingScaleFactor / want;
        mural_pointer(sketch, at.x * toSketch, at.y * toSketch, down);
        double now[CPLUG_NUM_PARAMS];
        for (int i = 0; i < CPLUG_NUM_PARAMS; i++) now[i] = last[i] = plug_get(plug_of(instance), i);
        plug_draw(plug_of(instance), mural_begin(sketch, CACurrentMediaTime() - start), now);
        for (int i = 0; i < CPLUG_NUM_PARAMS; i++) {
            if (now[i] == last[i]) continue;
            if (!held[i]) plug_edit(instance, i, last[i], 0);
            held[i] = YES;
            plug_edit(instance, i, now[i], 1);
        }
        if (!down) [self endEdits];
        /* A click shorter than a frame is still seen: the button goes up a frame later. */
        seen_down = down;
        if (let_go) down = let_go = NO;

        ((Present)mural_gpu_present(canvas))((__bridge void*)layer, NULL, NULL, mural_pixel_width(sketch), mural_pixel_height(sketch), 0, 0, 0, 0, 0, 0);
        frames++;
    }
}

- (void)endEdits {
    for (int i = 0; i < CPLUG_NUM_PARAMS; i++) {
        if (held[i]) plug_edit(instance, i, plug_get(plug_of(instance), i), 2);
        held[i] = NO;
    }
}

- (void)letGo {
    if (!instance) return;
    down = let_go = NO;
    [self endEdits];
    plug_hide(plug_of(instance));
}

- (void)close {
    [timer invalidate];
    timer = nil;
    [self letGo];
    if (sketch) mural_destroy(sketch);
    sketch = canvas = NULL;
    instance = NULL;
}

- (void)dealloc { [self close]; }

- (void)updateTrackingAreas {
    for (NSTrackingArea* a in [self.trackingAreas copy]) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [super updateTrackingAreas];
}

- (void)move:(NSEvent*)event { at = [self convertPoint:event.locationInWindow fromView:nil]; }
- (void)mouseMoved:(NSEvent*)event { [self move:event]; }
- (void)mouseDragged:(NSEvent*)event { [self move:event]; }
- (void)mouseExited:(NSEvent*)event { (void)event; if (!down) at = NSMakePoint(-1000, -1000); }
- (void)mouseDown:(NSEvent*)event { [self move:event]; down = YES; seen_down = let_go = NO; }
- (void)mouseUp:(NSEvent*)event { [self move:event]; if (seen_down) down = NO; else let_go = YES; }
- (void)scrollWheel:(NSEvent*)event { if (sketch) mural_wheel(sketch, event.scrollingDeltaY); }

@end

/* ---- what cplug calls ---- */

void plug_gone(void* it) {
    if (!editors) return;
    for (MURAL_VIEW* view in editors.allObjects)
        if (view->instance == it) [view close];
}

void* cplug_createGUI(void* p) { return (void*)CFBridgingRetain([[MURAL_VIEW alloc] initWithInstance:p]); }

void cplug_destroyGUI(void* gui) {
    if (!gui) return;
    MURAL_VIEW* view = CFBridgingRelease(gui);
    [view removeFromSuperview];
    [view close];
}

void cplug_setParent(void* gui, void* parent) {
    MURAL_VIEW* view = (__bridge MURAL_VIEW*)gui;
    if (!view) return;
    if (parent) [(__bridge NSView*)parent addSubview:view];
    else [view removeFromSuperview];
}

void cplug_setVisible(void* gui, bool visible) { ((__bridge MURAL_VIEW*)gui).hidden = !visible; }
void cplug_setScaleFactor(void* gui, float scale) { (void)gui; (void)scale; }

void cplug_getSize(void* gui, uint32_t* w, uint32_t* h) {
    NSSize size = gui ? ((__bridge MURAL_VIEW*)gui).frame.size : NSMakeSize(plug_size(0) * 0.8, plug_size(1) * 0.8);
    *w = (uint32_t)lround(size.width);
    *h = (uint32_t)lround(size.height);
}

/* From half its size to twice, always in its own shape. */
void cplug_checkSize(void* gui, uint32_t* w, uint32_t* h) {
    (void)gui;
    double k = fmin((double)*w / plug_size(0), (double)*h / plug_size(1));
    k = fmin(2.0, fmax(0.5, k));
    *w = (uint32_t)lround(plug_size(0) * k);
    *h = (uint32_t)lround(plug_size(1) * k);
}

bool cplug_setSize(void* gui, uint32_t w, uint32_t h) {
    [(__bridge MURAL_VIEW*)gui setFrameSize:NSMakeSize(w, h)];
    return true;
}

/* The size changes only when the host asks for it. */
void cplug_ext_set_resize_requester(void* gui, void (*ask)(void*, uint32_t, uint32_t), void* to) { (void)gui; (void)ask; (void)to; }

bool cplug_getResizeHints(void* gui, bool* x, bool* y, bool* keep, uint32_t* w, uint32_t* h) {
    (void)gui;
    *x = *y = *keep = true;
    *w = (uint32_t)plug_size(0);
    *h = (uint32_t)plug_size(1);
    return true;
}

#ifdef CPLUG_AUV2_VIEW_CLASS
/* An Audio Unit host finds this class by its name and asks it for the view. */
@interface CPLUG_AUV2_VIEW_CLASS : NSObject <AUCocoaUIBase>
@end
@implementation CPLUG_AUV2_VIEW_CLASS
- (unsigned)interfaceVersion { return 0; }
- (NSString*)description { return @(plug_info(1)); }
- (NSView*)uiViewForAudioUnit:(AudioUnit)unit withSize:(NSSize)size {
    (void)size;
    void* p = NULL;
    UInt32 bytes = sizeof p;
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_UserPlugin, kAudioUnitScope_Global, 0, &p, &bytes) != noErr || !p) return nil;
    return [[MURAL_VIEW alloc] initWithInstance:p];
}
@end
#endif

#ifdef MURAL_PLUG_TEST
/* For tests/plugin: the frames an editor has drawn, its pointer, and its picture. */
const uint8_t* mural_pixels(void* m);
void mural_gpu_sync(void* canvas, uint8_t* px, int32_t write);
__attribute__((visibility("default"))) int mural_test_frames(NSView* parent) {
    return ((MURAL_VIEW*)parent.subviews.firstObject)->frames;
}
__attribute__((visibility("default"))) void mural_test_pointer(NSView* parent, double x, double y, int down) {
    MURAL_VIEW* view = (MURAL_VIEW*)parent.subviews.firstObject;
    double k = view.bounds.size.width / plug_size(0);
    view->at = NSMakePoint(x * k, y * k);
    if (down && !view->down) { view->down = YES; view->seen_down = view->let_go = NO; }
    else if (!down && view->down) { if (view->seen_down) view->down = NO; else view->let_go = YES; }
}
__attribute__((visibility("default"))) const uint8_t* mural_test_picture(NSView* parent, int* w, int* h) {
    MURAL_VIEW* view = (MURAL_VIEW*)parent.subviews.firstObject;
    mural_gpu_sync(view->canvas, (uint8_t*)mural_pixels(view->sketch), 0);
    *w = mural_pixel_width(view->sketch);
    *h = mural_pixel_height(view->sketch);
    return mural_pixels(view->sketch);
}
#endif
