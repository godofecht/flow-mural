/* plug.h: what an instrument written in Flow provides, to be a plugin. `mural plugin file.flow` compiles the file, which
 * defines these functions with @flow_api, and joins it to CLAP, VST3 and Audio Unit through cplug.
 *
 * plug_get, plug_set and the state functions can come from any thread, also while sound is being
 * made. Keep a parameter as one f64 and no lock is needed. */
#ifndef MURAL_PLUG_H
#define MURAL_PLUG_H

#include <stdint.h>

/* 0 id, 1 name, 2 maker, 3 version, 4 and 5 the four letter codes of the plugin and the maker,
 * 6 a line about it, 7 "side" if it listens to a side input. */
const char* plug_info(int32_t what);
int32_t plug_param_count(void);
const char* plug_param_name(int32_t i);
/* The least, the most, the start value, and 1 for a switch. */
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
void plug_note(void* p, int32_t note, double velocity); /* velocity 0 lets go */
void plug_bend(void* p, double amount);                 /* -1 to 1 */
void plug_control(void* p, int32_t number, int32_t value);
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
