/* Native parts of mural that Flow's window does not have: MIDI input and the
 * text a key types on the keyboard layout in use. On macOS they come from
 * CoreMIDI and from the layout data of the input source. Elsewhere MIDI finds
 * no sources and a key gives no text, so callers fall back to their own table.
 *
 * Linked through the [native] table of flow.toml. */
#include <stdint.h>
#include <string.h>

#define MURAL_MIDI_SLOTS 1024 /* a power of two */

#if defined(__APPLE__)
#include <Carbon/Carbon.h>
#include <CoreMIDI/CoreMIDI.h>
#include <stdatomic.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static MIDIClientRef midi_client = 0;
static MIDIPortRef midi_port = 0;
static MIDIEndpointRef midi_test_source = 0;
static int32_t midi_connected = 0;
/* One writer (the CoreMIDI thread) and one reader (the sketch). */
static uint32_t midi_ring[MURAL_MIDI_SLOTS];
static _Atomic uint32_t midi_head = 0;
static _Atomic uint32_t midi_tail = 0;

static void midi_push(uint8_t status, uint8_t d1, uint8_t d2) {
    uint32_t head = atomic_load_explicit(&midi_head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&midi_tail, memory_order_acquire);
    if (head - tail >= MURAL_MIDI_SLOTS) return; /* full: the message is dropped */
    midi_ring[head & (MURAL_MIDI_SLOTS - 1)] = (uint32_t)status | ((uint32_t)d1 << 8) | ((uint32_t)d2 << 16);
    atomic_store_explicit(&midi_head, head + 1, memory_order_release);
}

/* Channel messages only: notes, controllers, program, pressure and bend. */
static void midi_read_proc(const MIDIPacketList* list, void* ref, void* src) {
    (void)ref;
    (void)src;
    const MIDIPacket* p = &list->packet[0];
    for (UInt32 i = 0; i < list->numPackets; i++) {
        UInt16 at = 0;
        while (at < p->length) {
            uint8_t status = p->data[at];
            if (status < 0x80) { at++; continue; }
            if (status >= 0xF0) {
                if (status == 0xF0) {
                    while (at < p->length && p->data[at] != 0xF7) at++;
                }
                at++;
                continue;
            }
            int need = ((status & 0xE0) == 0xC0) ? 1 : 2;
            if (at + need >= p->length) break; /* cut short */
            uint8_t d1 = p->data[at + 1];
            uint8_t d2 = need == 2 ? p->data[at + 2] : 0;
            midi_push(status, d1, d2);
            at += (UInt16)(1 + need);
        }
        p = MIDIPacketNext(p);
    }
}

static void midi_connect_all(void) {
    ItemCount n = MIDIGetNumberOfSources();
    midi_connected = 0;
    for (ItemCount i = 0; i < n; i++) {
        MIDIEndpointRef src = MIDIGetSource(i);
        if (src && MIDIPortConnectSource(midi_port, src, NULL) == noErr) midi_connected++;
    }
}

/* Listens to every MIDI source. The number of sources, or -1 when CoreMIDI
 * gives no client. Calling it again picks up sources plugged in since. */
int32_t mural_midi_open(void) {
    if (!midi_client) {
        if (MIDIClientCreate(CFSTR("mural"), NULL, NULL, &midi_client) != noErr) {
            midi_client = 0;
            return -1;
        }
        if (MIDIInputPortCreate(midi_client, CFSTR("mural in"), midi_read_proc, NULL, &midi_port) != noErr) {
            MIDIClientDispose(midi_client);
            midi_client = 0;
            midi_port = 0;
            return -1;
        }
    }
    midi_connect_all();
    return midi_connected;
}

/* The next message as status, data 1, data 2. 1 when there was one. */
int32_t mural_midi_read(uint8_t* out) {
    uint32_t tail = atomic_load_explicit(&midi_tail, memory_order_relaxed);
    uint32_t head = atomic_load_explicit(&midi_head, memory_order_acquire);
    if (tail == head) return 0;
    uint32_t m = midi_ring[tail & (MURAL_MIDI_SLOTS - 1)];
    out[0] = (uint8_t)(m & 0xFF);
    out[1] = (uint8_t)((m >> 8) & 0xFF);
    out[2] = (uint8_t)((m >> 16) & 0xFF);
    atomic_store_explicit(&midi_tail, tail + 1, memory_order_release);
    return 1;
}

void mural_midi_close(void) {
    if (midi_test_source) MIDIEndpointDispose(midi_test_source);
    if (midi_port) MIDIPortDispose(midi_port);
    if (midi_client) MIDIClientDispose(midi_client);
    midi_test_source = 0;
    midi_port = 0;
    midi_client = 0;
    midi_connected = 0;
}

/* For tests: sends one message from a source of our own, through CoreMIDI
 * and back in through the port. 1 when it was sent. */
int32_t mural_midi_test_send(int32_t status, int32_t d1, int32_t d2) {
    if (!midi_client && mural_midi_open() < 0) return 0;
    if (!midi_test_source) {
        if (MIDISourceCreate(midi_client, CFSTR("mural test"), &midi_test_source) != noErr) {
            midi_test_source = 0;
            return 0;
        }
        if (MIDIPortConnectSource(midi_port, midi_test_source, NULL) != noErr) return 0;
    }
    MIDIPacketList list;
    MIDIPacket* p = MIDIPacketListInit(&list);
    Byte bytes[3] = { (Byte)status, (Byte)d1, (Byte)d2 };
    p = MIDIPacketListAdd(&list, sizeof(list), p, 0, ((status & 0xE0) == 0xC0) ? 2 : 3, bytes);
    if (!p) return 0;
    return MIDIReceived(midi_test_source, &list) == noErr;
}

/* The text key `code` types on the keyboard layout in use, as UTF-8 without
 * a closing zero. The number of bytes, 0 when the key types nothing and -1
 * when the layout cannot be read. Dead keys give nothing. */
int32_t mural_key_text(int32_t code, int32_t shift, int32_t option, uint8_t* out, int32_t cap) {
    if (code < 0 || code > 127 || cap < 4) return 0;
    TISInputSourceRef source = TISCopyCurrentKeyboardLayoutInputSource();
    if (!source) return -1;
    CFDataRef data = (CFDataRef)TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
    int32_t n = data ? 0 : -1;
    if (data) {
        const UCKeyboardLayout* layout = (const UCKeyboardLayout*)CFDataGetBytePtr(data);
        UInt32 dead = 0;
        UniChar chars[4];
        UniCharCount count = 0;
        UInt32 mods = (shift ? (shiftKey >> 8) : 0) | (option ? (optionKey >> 8) : 0);
        OSStatus st = UCKeyTranslate(layout, (UInt16)code, kUCKeyActionDown, mods, LMGetKbdType(),
                                     kUCKeyTranslateNoDeadKeysMask, &dead, 4, &count, chars);
        if (st == noErr && count == 1 && chars[0] >= 0x20 && chars[0] != 0x7F &&
            !(chars[0] >= 0xD800 && chars[0] <= 0xDFFF) && !(chars[0] >= 0xF700 && chars[0] <= 0xF8FF)) {
            UniChar ch = chars[0];
            if (ch < 0x80) {
                out[n++] = (uint8_t)ch;
            } else if (ch < 0x800) {
                out[n++] = (uint8_t)(0xC0 | (ch >> 6));
                out[n++] = (uint8_t)(0x80 | (ch & 0x3F));
            } else {
                out[n++] = (uint8_t)(0xE0 | (ch >> 12));
                out[n++] = (uint8_t)(0x80 | ((ch >> 6) & 0x3F));
                out[n++] = (uint8_t)(0x80 | (ch & 0x3F));
            }
        }
    }
    CFRelease(source);
    return n;
}

#else

int32_t mural_midi_open(void) { return 0; }

int32_t mural_midi_read(uint8_t* out) {
    (void)out;
    return 0;
}

void mural_midi_close(void) {}

int32_t mural_midi_test_send(int32_t status, int32_t d1, int32_t d2) {
    (void)status;
    (void)d1;
    (void)d2;
    return 0;
}

int32_t mural_key_text(int32_t code, int32_t shift, int32_t option, uint8_t* out, int32_t cap) {
    (void)code;
    (void)shift;
    (void)option;
    (void)out;
    (void)cap;
    return -1;
}

#endif
