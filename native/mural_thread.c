/* A thread that calls a Flow function over and over, for work that must not wait for the next
 * frame, such as filling the sound device. src/play.flow uses it. */
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

/* A Flow function kept for later. Flow hands a function to C in one of two ways: compiled through
 * C it is a pair, the function and what it captured, and the function takes the captured part
 * first. Compiled through MLIR it is a plain function. */
typedef struct {
    void* fn;
    void* captured;
    int32_t pair;
} Held;

/* Keeps a function of one pointer. Flow calls this as mural_hold(f, mark, mark) with a mark that
 * is not null. A pair takes two places, so what lands second is then the captured part, which is
 * null for a named function, and the mark otherwise. A lambda that captured something cannot be
 * told apart, so src/play.flow asks for a named function. */
void* mural_hold(void* fn, void* second, void* third) {
    (void)third;
    Held* h = calloc(1, sizeof(Held));
    if (!h) return NULL;
    h->fn = fn;
    h->pair = second == NULL;
    return h;
}

void mural_call(void* held, void* arg) {
    Held* h = held;
    if (h->pair) ((void (*)(void*, void*))h->fn)(h->captured, arg);
    else ((void (*)(void*))h->fn)(arg);
}

/* As Block in src/play.flow. */
typedef struct {
    void* state;
    float* out;
    int32_t frames;
} Block;

typedef struct {
    pthread_t thread;
    _Atomic int32_t stop;
    void* step;
    Block* block;
} Loop;

static void* loop_main(void* p) {
    Loop* l = p;
#if defined(__APPLE__)
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
    while (!atomic_load_explicit(&l->stop, memory_order_acquire)) {
        mural_call(l->step, l->block);
        if (!l->block->frames) usleep(700); /* nothing to do now */
    }
    return NULL;
}

/* Calls a held function with the block until mural_thread_stop. It sets frames to 0 when it had
 * nothing to do, and the thread then rests for a moment. Null when no thread could be made. */
void* mural_thread_start(void* step, void* block) {
    Loop* l = calloc(1, sizeof(Loop));
    if (!l) return NULL;
    l->step = step;
    l->block = block;
    if (!step || pthread_create(&l->thread, NULL, loop_main, l)) {
        free(l);
        return NULL;
    }
    return l;
}

/* Waits for the step under way, then ends the thread. */
void mural_thread_stop(void* loop) {
    Loop* l = loop;
    if (!l) return;
    atomic_store_explicit(&l->stop, 1, memory_order_release);
    pthread_join(l->thread, NULL);
    free(l);
}
