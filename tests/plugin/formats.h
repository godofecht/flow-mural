/* What the tests of the VST3 and the Audio Unit share: opening a bundle and making the plugin in it. */
#include "vst3_c_api.h"

static int failed;
#define CHECK(what) do { if (!(what)) { failed++; printf("FAILED line %d: %s\n", __LINE__, #what); } } while (0)

static CFBundleRef open_bundle(const char* path) {
    CFBundleRef b = CFBundleCreate(NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:@(path)]);
    CHECK(b && CFBundleLoadExecutable(b));
    return b;
}

static Steinberg_Vst_IComponent* vst3_component(CFBundleRef lib) {
    bool (*entry)(CFBundleRef) = CFBundleGetFunctionPointerForName(lib, CFSTR("bundleEntry"));
    Steinberg_IPluginFactory* (*get)(void) = CFBundleGetFunctionPointerForName(lib, CFSTR("GetPluginFactory"));
    CHECK(entry(lib));
    Steinberg_IPluginFactory* f = get();
    struct Steinberg_PClassInfo info;
    CHECK(f->lpVtbl->getClassInfo(f, 0, &info) == Steinberg_kResultOk);
    Steinberg_Vst_IComponent* c = NULL;
    CHECK(f->lpVtbl->createInstance(f, info.cid, Steinberg_Vst_IComponent_iid, (void**)&c) == Steinberg_kResultOk);
    CHECK(c->lpVtbl->initialize(c, NULL) == Steinberg_kResultOk);
    return c;
}

/* A new unit each time. The component is registered once, for this program alone. */
static AudioUnit au_component(CFBundleRef lib) {
    static AudioComponent comp;
    if (!comp) {
        AudioComponentFactoryFunction make = CFBundleGetFunctionPointerForName(lib, CFSTR("GetPluginFactory"));
        AudioComponentDescription what = { 'aumu', 'Test', 'Murl', 0, 0 };
        comp = AudioComponentRegister(&what, CFSTR("Mural: test"), 1, make);
    }
    AudioUnit unit = NULL;
    if (!comp || AudioComponentInstanceNew(comp, &unit) != noErr) { puts("FAILED: no Audio Unit"); exit(1); }
    return unit;
}
