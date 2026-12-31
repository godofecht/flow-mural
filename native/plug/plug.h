/* plug.h: what an instrument written in Flow provides, to be a plugin. `mural plugin file.flow` compiles the file, which
 * defines these functions with @flow_api, and joins it to CLAP, VST3 and Audio Unit through cplug.
 *
 * plug_get, plug_set and the state functions can come from any thread, also while sound is being
 * made. Keep a parameter as one f64 and no lock is needed. */
#ifndef MURAL_PLUG_H
#define MURAL_PLUG_H

#include <stdint.h>

/* 0 id, 1 name, 2 maker, 3 version, 4 and 5 the four letter codes of the plugin and the maker,
 * 6 a line about it, 7 words for what it can do: "side" if it listens to a side input and "expression"
 * if each note can bend, press and slide on its own. */
const char* plug_info(int32_t what);
int32_t plug_param_count(void);
const char* plug_param_name(int32_t i);
/* The least, the most, the start value, and 1 for a switch or 2 for whole numbers. */
void plug_param_range(int32_t i, double* out);
void plug_param_text(int32_t i, double value, uint8_t* out, int32_t size);
double plug_param_parse(int32_t i, const char* text);

void* plug_new(void);
void plug_free(void* p);
double plug_get(void* p, int32_t i);
void plug_set(void* p, int32_t i, double value);

/* While no sound is being made: the sample rate, and a fresh start. */
void plug_rate(void* p, double rate);
int32_t plug_tail(void* p);

/* On the sound thread. No memory may be asked for here. */
/* Notes as CLAP and VST3 send them. `id` is the host's number for the note. An id, a channel or a note
 * of -1 stands for any. `offset` is in semitones. */
void plug_on(void* p, int32_t id, int32_t channel, int32_t note, double velocity, double offset);
void plug_off(void* p, int32_t id, int32_t channel, int32_t note, double velocity);
/* About notes that sound: 0 volume as a gain, 1 place from -1 to 1, 2 tuning in semitones, 3 vibrato,
 * 4 expression, 5 slide from -1 to 1, 6 pressure, and 7 to end at once. */
void plug_feel(void* p, int32_t id, int32_t channel, int32_t note, int32_t what, double value);
/* MIDI 1.0 and 2.0 as the two words of a Universal MIDI Packet, for mural.notes. */
void plug_midi(void* p, int64_t first, int64_t second);
/* The tempo, or 0 when the host has none, and the place in quarter notes while the song plays. */
void plug_time(void* p, double bpm, double beats, int32_t playing);
void plug_render(void* p, float* left, float* right, float* side_left, float* side_right, int32_t frames);

/* A state is a list of numbers. Loading may be given a shorter one, which an older version saved, and
 * returns 0 for one it does not know. */
int32_t plug_state_size(void);
void plug_state_save(void* p, double* out);
int32_t plug_state_load(void* p, const double* in, int32_t n);

/* On the main thread. plug_draw gets a copy of the parameters and changes it as the user does. */
int32_t plug_size(int32_t which); /* 0 width, 1 height, in points */
void plug_draw(void* p, void* sketch, double* values);
void plug_hide(void* p);

/* Between plug.c and view.m. */
void plug_gone(void* instance); /* closes the editors of a plugin that is about to go */
void plug_edit(void* instance, int32_t i, double value, int32_t phase); /* 0 begin, 1 change, 2 end */
void* plug_of(void* instance);

#endif
