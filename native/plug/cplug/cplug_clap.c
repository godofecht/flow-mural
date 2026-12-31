// Patched for W1 as well: the transport's bar start is passed on, and the input port is a sidechain
// (not the main port, never in place).
// Patched for W1: notes with tuning expressions, MIDI 2.0 and SysEx, in and out, on note ports in both
// directions.
// Patched for Crab-Q from CPLUG's cplug_clap.c (visussy/dependencies/CPLUG). A latency change asks the
// host to restart the plugin. And three changes, each
// found by clap-validator: parameter events sent through params.flush are applied; events outside
// the core namespace are ignored; and a state the plugin cannot read is refused, through an optional
// cplug_loadStateChecked the plugin may define. A load that succeeds asks the host to rescan the
// parameter values, as CLAP requires when they change under it.

/* Released into the public domain by Tré Dudman - 2024
 * For licensing and more info see https://github.com/Tremus/CPLUG */

#include <clap/clap.h>
#include <cplug.h>
#include <stdio.h>
#include <string.h>

typedef struct CLAPPlugin
{
    clap_plugin_t clapPlugin;
    void*         userPlugin;
#if CPLUG_WANT_GUI
    void* userGUI;
#endif
    const clap_host_t*         host;
    const clap_host_latency_t* host_latency;
    const clap_host_state_t*   host_state;
    const clap_host_params_t*  host_params;
    // W1: SysEx sent this block, which must outlive the push
    uint8_t  sysexStore[32][24];
    uint32_t sysexNext;
} CLAPPlugin;

// Crab-Q: a latency change asks the host to restart the plugin, which is how CLAP takes a new latency
extern void cplug_ext_set_latency_notifier(void* userPlugin, void (*notify)(void*), void* context) __attribute__((weak));
// Crab-Q: the editor asks for a new size; the host answers with set_size when it agrees
extern void cplug_ext_set_resize_requester(void* userGUI, void (*request)(void*, uint32_t, uint32_t), void* context) __attribute__((weak));
static void CLAP_requestResize(void* context, uint32_t width, uint32_t height)
{
    CLAPPlugin*             clap = (CLAPPlugin*)context;
    const clap_host_gui_t*  gui  = (const clap_host_gui_t*)clap->host->get_extension(clap->host, CLAP_EXT_GUI);
    if (gui != NULL && gui->request_resize != NULL)
        gui->request_resize(clap->host, width, height);
}

static void CLAP_notifyLatency(void* context)
{
    CLAPPlugin* clap = (CLAPPlugin*)context;
    if (clap->host != NULL && clap->host->request_restart != NULL)
        clap->host->request_restart(clap->host);
}

#if CPLUG_NUM_INPUT_BUSSES + CPLUG_NUM_OUTPUT_BUSSES > 0
/////////////////////////////
// clap_plugin_audio_ports //
/////////////////////////////

static uint32_t CLAPExtAudioPorts_count(const clap_plugin_t* plugin, bool is_input)
{
    cplug_log("CLAPExtAudioPorts_count => %u", (unsigned)is_input);
    return is_input ? CPLUG_NUM_INPUT_BUSSES : CPLUG_NUM_OUTPUT_BUSSES;
}

static bool
CLAPExtAudioPorts_get(const clap_plugin_t* plugin, uint32_t index, bool is_input, clap_audio_port_info_t* info)
{
    cplug_log("CLAPExtAudioPorts_get => %u %p", (unsigned)is_input, info);
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;

    if (is_input && index < CPLUG_NUM_INPUT_BUSSES)
    {
        info->id = index;
        snprintf(info->name, sizeof(info->name), "%s", cplug_getInputBusName(clap->userPlugin, index));
        info->channel_count = cplug_getInputBusChannelCount(clap->userPlugin, index);
        // Maybe we will support 64bit one day (probably not)
        // W1: the input is a sidechain: not the main port, and never processed in place
        info->flags = CLAP_AUDIO_PORT_REQUIRES_COMMON_SAMPLE_SIZE;

        if (info->channel_count == 1)
            info->port_type = CLAP_PORT_MONO;
        else if (info->channel_count == 2)
            info->port_type = CLAP_PORT_STEREO;
        else
            info->port_type = NULL;

        info->in_place_pair = CLAP_INVALID_ID;
        return true;
    }

    if (! is_input && index < CPLUG_NUM_OUTPUT_BUSSES)
    {
        info->id = CPLUG_NUM_INPUT_BUSSES + index;
        snprintf(info->name, sizeof(info->name), "%s", cplug_getOutputBusName(clap->userPlugin, index));
        info->channel_count = cplug_getOutputBusChannelCount(clap->userPlugin, index);
        // Maybe we will support 64bit one day (probably not)
        info->flags = CLAP_AUDIO_PORT_REQUIRES_COMMON_SAMPLE_SIZE;
        if (index == 0)
            info->flags |= CLAP_AUDIO_PORT_IS_MAIN;

        if (info->channel_count == 1)
            info->port_type = CLAP_PORT_MONO;
        else if (info->channel_count == 2)
            info->port_type = CLAP_PORT_STEREO;
        else
            info->port_type = NULL;

        info->in_place_pair = CLAP_INVALID_ID; // W1: the input is a sidechain
        return true;
    }

    return false;
}

static const clap_plugin_audio_ports_t s_clap_audio_ports = {
    .count = CLAPExtAudioPorts_count,
    .get   = CLAPExtAudioPorts_get,
};
#endif // CPLUG_NUM_INPUT_BUSSES + CPLUG_NUM_OUTPUT_BUSSES

#if CPLUG_WANT_MIDI_INPUT || CPLUG_WANT_MIDI_OUTPUT
////////////////////////////
// clap_plugin_note_ports //
////////////////////////////

static uint32_t CLAPExtNotePorts_count(const clap_plugin_t* plugin, bool is_input)
{
    cplug_log("CLAPExtNotePorts_count => %u", (unsigned)is_input);
    return is_input ? (CPLUG_WANT_MIDI_INPUT ? 1 : 0) : (CPLUG_WANT_MIDI_OUTPUT ? 1 : 0);
}

static bool
CLAPExtNotePorts_get(const clap_plugin_t* plugin, uint32_t index, bool is_input, clap_note_port_info_t* info)
{
    cplug_log("CLAPExtNotePorts_get => %u %p", (unsigned)is_input, info);
    CPLUG_LOG_ASSERT_RETURN(index == 0, false);

    info->id = 0;
    snprintf(info->name, sizeof(info->name), "%s", is_input ? "Notes In" : "Notes Out");
    // W1: CLAP notes carry a tuning expression, MIDI 2.0 carries pitch per note, and plain MIDI and
    // MPE are there for hosts that route nothing else
    info->supported_dialects =
        CLAP_NOTE_DIALECT_CLAP | CLAP_NOTE_DIALECT_MIDI | CLAP_NOTE_DIALECT_MIDI2;
#if CPLUG_WANT_NOTE_EXPRESSION
    info->supported_dialects |= CLAP_NOTE_DIALECT_MIDI_MPE;
#endif
    info->preferred_dialect = CLAP_NOTE_DIALECT_CLAP;
    return true;
}

static const clap_plugin_note_ports_t s_clap_note_ports = {
    .count = CLAPExtNotePorts_count,
    .get   = CLAPExtNotePorts_get,
};
#endif // CPLUG_WANT_MIDI_INPUT

//////////////////
// clap_latency //
//////////////////

uint32_t CLAPExtLatency_get(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtLatency_get");
    return cplug_getLatencyInSamples(((CLAPPlugin*)plugin->plugin_data)->userPlugin);
}

static const clap_plugin_latency_t s_clap_latency = {
    .get = CLAPExtLatency_get,
};

///////////////
// clap_tail //
///////////////

uint32_t CLAPExtTail_get(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtTail_get");
    return cplug_getTailInSamples(((CLAPPlugin*)plugin->plugin_data)->userPlugin);
}

static const clap_plugin_tail_t s_clap_tail = {
    .get = CLAPExtTail_get,
};

////////////////
// clap_state //
////////////////

bool CLAPExtState_save(const clap_plugin_t* plugin, const clap_ostream_t* stream)
{
    cplug_log("CLAPExtState_save => %p", stream);
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    cplug_saveState(clap->userPlugin, stream, (cplug_writeProc)stream->write);
    return true;
}

// Defined by a plugin that can tell a readable state from one it cannot
extern bool cplug_loadStateChecked(void* userPlugin, const void* stateCtx, cplug_readProc readProc) __attribute__((weak));

bool CLAPExtState_load(const clap_plugin_t* plugin, const clap_istream_t* stream)
{
    cplug_log("CLAPExtState_load %p", stream);
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    bool loaded = true;
    if (cplug_loadStateChecked != NULL)
        loaded = cplug_loadStateChecked(clap->userPlugin, stream, (cplug_readProc)stream->read);
    else
        cplug_loadState(clap->userPlugin, stream, (cplug_readProc)stream->read);
    // The values have changed under the host; CLAP asks the plugin to say so
    if (loaded && clap->host_params != NULL && clap->host_params->rescan != NULL)
        clap->host_params->rescan(clap->host, CLAP_PARAM_RESCAN_VALUES);
    return loaded;
}

static const clap_plugin_state_t s_clap_state = {
    .save = CLAPExtState_save,
    .load = CLAPExtState_load,
};

#if CPLUG_NUM_PARAMS
/////////////////
// clap_params //
/////////////////

uint32_t CLAPExtParams_count(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtParams_count");
    return CPLUG_NUM_PARAMS;
}

bool CLAPExtParams_get_info(const clap_plugin_t* plugin, uint32_t param_index, clap_param_info_t* param_info)
{
    cplug_log("CLAPExtParams_get_info => %u %p", param_index, param_info);
    CPLUG_LOG_ASSERT_RETURN(param_index < CPLUG_NUM_PARAMS, false);

    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;

    param_info->id = param_index;
    snprintf(param_info->name, sizeof(param_info->name), "%s", cplug_getParameterName(clap->userPlugin, param_index));
    param_info->module[0]     = 0;
    if (cplug_getParameterModule)
        snprintf(param_info->module, sizeof(param_info->module), "%s", cplug_getParameterModule(clap->userPlugin, param_index));
    param_info->default_value = cplug_getDefaultParameterValue(clap->userPlugin, param_index);
    cplug_getParameterRange(clap->userPlugin, param_index, &param_info->min_value, &param_info->max_value);

    uint32_t flags    = cplug_getParameterFlags(clap->userPlugin, param_index);
    param_info->flags = 0;
    if (flags & CPLUG_FLAG_PARAMETER_IS_READ_ONLY)
        param_info->flags |= CLAP_PARAM_IS_READONLY;
    if (flags & (CPLUG_FLAG_PARAMETER_IS_BOOL | CPLUG_FLAG_PARAMETER_IS_INTEGER))
        param_info->flags |= CLAP_PARAM_IS_STEPPED;
    if (flags & CPLUG_FLAG_PARAMETER_IS_HIDDEN)
        param_info->flags |= CLAP_PARAM_IS_HIDDEN;
    if (flags & CPLUG_FLAG_PARAMETER_IS_AUTOMATABLE)
        param_info->flags |= CLAP_PARAM_IS_AUTOMATABLE;
    if (flags & CPLUG_FLAG_PARAMETER_IS_BYPASS)
        param_info->flags |= CLAP_PARAM_IS_BYPASS;
    // This is a really great feature and I'd love to support it, however, at the time of writing this CLAP still isn't
    // supported by many hosts and so it's not worth it yet
    // TODO: Support this
    param_info->cookie = NULL;
    return true;
}

bool CLAPExtParams_get_value(const clap_plugin_t* plugin, clap_id param_id, double* out_value)
{
    cplug_log("CLAPExtParams_get_value => %u %p", param_id, out_value);
    CPLUG_LOG_ASSERT_RETURN(param_id < CPLUG_NUM_PARAMS, false);
    *out_value = cplug_getParameterValue(((CLAPPlugin*)plugin->plugin_data)->userPlugin, param_id);
    return true;
}

bool CLAPExtParams_value_to_text(
    const clap_plugin_t* plugin,
    clap_id              param_id,
    double               value,
    char*                out_buffer,
    uint32_t             out_buffer_capacity)
{
    // cplug_log("CLAPExtParams_value_to_text => %u %f %p %u", param_id, value, out_buffer, out_buffer_capacity);
    CPLUG_LOG_ASSERT_RETURN(param_id < CPLUG_NUM_PARAMS, false);

    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    cplug_parameterValueToString(clap->userPlugin, param_id, out_buffer, out_buffer_capacity, value);
    return true;
}

bool CLAPExtParams_text_to_value(
    const clap_plugin_t* plugin,
    clap_id              param_id,
    const char*          param_value_text,
    double*              out_value)
{
    cplug_log("CLAPExtParams_text_to_value => %u %p %p", param_id, param_value_text, out_value);
    CPLUG_LOG_ASSERT_RETURN(param_id < CPLUG_NUM_PARAMS, false);
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    *out_value       = cplug_parameterStringToValue(clap->userPlugin, param_id, param_value_text);
    return true;
}

void CLAPExtParams_flush(const clap_plugin_t* plugin, const clap_input_events_t* in, const clap_output_events_t* out)
{
    // Parameter changes sent while the plugin is not processing
    CLAPPlugin*    clap  = (CLAPPlugin*)plugin->plugin_data;
    const uint32_t count = in->size(in);
    for (uint32_t i = 0; i < count; i++)
    {
        const clap_event_header_t* hdr = in->get(in, i);
        if (hdr->space_id != CLAP_CORE_EVENT_SPACE_ID || hdr->type != CLAP_EVENT_PARAM_VALUE)
            continue;
        const clap_event_param_value_t* ev = (const clap_event_param_value_t*)hdr;
        cplug_setParameterValue(clap->userPlugin, ev->param_id, ev->value);
    }
}

static const clap_plugin_params_t s_clap_params = {
    .count         = CLAPExtParams_count,
    .get_info      = CLAPExtParams_get_info,
    .get_value     = CLAPExtParams_get_value,
    .value_to_text = CLAPExtParams_value_to_text,
    .text_to_value = CLAPExtParams_text_to_value,
    .flush         = CLAPExtParams_flush,
};
#endif // CPLUG_NUM_PARAMS

#if CPLUG_WANT_GUI
//////////////
// clap_gui //
//////////////

#if defined(_WIN32)
#define CPLUG_CLAP_GUI_API CLAP_WINDOW_API_WIN32
#elif defined(__APPLE__)
#define CPLUG_CLAP_GUI_API CLAP_WINDOW_API_COCOA
#else
#define CPLUG_CLAP_GUI_API CLAP_WINDOW_API_X11
#endif

bool CLAPExtGUI_is_api_supported(const clap_plugin_t* plugin, const char* api, bool is_floating)
{
    cplug_log("CLAPExtGUI_is_api_supported => %s %u", api, (unsigned)is_floating);
    return ! strcmp(api, CPLUG_CLAP_GUI_API) && ! is_floating;
}

bool CLAPExtGUI_get_preferred_api(const clap_plugin_t* plugin, const char** api, bool* is_floating)
{
    cplug_log("CLAPExtGUI_get_preferred_api => %p %p", api, is_floating);
    *api         = CPLUG_CLAP_GUI_API;
    *is_floating = false;
    return true;
}

bool CLAPExtGUI_create(const clap_plugin_t* plugin, const char* api, bool is_floating)
{
    cplug_log("CLAPExtGUI_create => %s %u", api, (unsigned)is_floating);
    CPLUG_LOG_ASSERT_RETURN(CLAPExtGUI_is_api_supported(plugin, api, is_floating), false);

    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    clap->userGUI    = cplug_createGUI(clap->userPlugin);
    CPLUG_LOG_ASSERT_RETURN(clap->userGUI != NULL, false);
    if (cplug_ext_set_resize_requester != NULL)
        cplug_ext_set_resize_requester(clap->userGUI, CLAP_requestResize, clap);

    return true;
}

void CLAPExtGUI_destroy(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtGUI_destroy");
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    cplug_setParent(clap->userGUI, NULL);
    cplug_destroyGUI(clap->userGUI);
    clap->userGUI = NULL;
}

static bool CLAPExtGUI_set_scale(const clap_plugin_t* plugin, double scale)
{
    cplug_log("CLAPExtGUI_set_scale => %f", scale);
    cplug_setScaleFactor(((CLAPPlugin*)plugin->plugin_data)->userGUI, (float)scale);
    return true;
}

static bool CLAPExtGUI_get_size(const clap_plugin_t* plugin, uint32_t* width, uint32_t* height)
{
    cplug_log("CLAPExtGUI_get_size => %p %p", width, height);
    cplug_getSize(((CLAPPlugin*)plugin->plugin_data)->userGUI, width, height);
    return true;
}

static bool CLAPExtGUI_can_resize(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtGUI_can_resize");
    return CPLUG_GUI_RESIZABLE;
}

static bool CLAPExtGUI_get_resize_hints(const clap_plugin_t* plugin, clap_gui_resize_hints_t* hints)
{
    cplug_log("CLAPExtGUI_resize_hints => %p", hints);
    return cplug_getResizeHints(
        ((CLAPPlugin*)plugin->plugin_data)->userGUI,
        &hints->can_resize_horizontally,
        &hints->can_resize_vertically,
        &hints->preserve_aspect_ratio,
        &hints->aspect_ratio_width,
        &hints->aspect_ratio_height);
}

static bool CLAPExtGUI_adjust_size(const clap_plugin_t* plugin, uint32_t* width, uint32_t* height)
{
    cplug_log("CLAPExtGUI_adjust_size => %u %u", *width, *height);
    cplug_checkSize(((CLAPPlugin*)plugin->plugin_data)->userGUI, width, height);
    return true;
}

static bool CLAPExtGUI_set_size(const clap_plugin_t* plugin, uint32_t width, uint32_t height)
{
    cplug_log("CLAPExtGUI_set_size => %u %u", width, height);
    return cplug_setSize(((CLAPPlugin*)plugin->plugin_data)->userGUI, width, height);
}

static bool CLAPExtGUI_set_parent(const clap_plugin_t* plugin, const clap_window_t* window)
{
    cplug_log("CLAPExtGUI_set_parent => %p", window);
    cplug_setParent(((CLAPPlugin*)plugin->plugin_data)->userGUI, window->ptr);
    return true;
}

static bool CLAPExtGUI_set_transient(const clap_plugin_t* plugin, const clap_window_t* window)
{
    cplug_log("CLAPExtGUI_set_transient => %p", window);
    return false;
}

static void CLAPExtGUI_suggest_title(const clap_plugin_t* plugin, const char* title)
{
    cplug_log("CLAPExtGUI_suggest_title => %s", title);
}

static bool CLAPExtGUI_show(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtGUI_show");
    cplug_setVisible(((CLAPPlugin*)plugin->plugin_data)->userGUI, true);
    return true;
}

static bool CLAPExtGUI_hide(const clap_plugin_t* plugin)
{
    cplug_log("CLAPExtGUI_hide");
    cplug_setVisible(((CLAPPlugin*)plugin->plugin_data)->userGUI, false);
    return true;
}

static const clap_plugin_gui_t s_clap_gui = {
    .is_api_supported  = CLAPExtGUI_is_api_supported,
    .get_preferred_api = CLAPExtGUI_get_preferred_api,
    .create            = CLAPExtGUI_create,
    .destroy           = CLAPExtGUI_destroy,
    .set_scale         = CLAPExtGUI_set_scale,
    .get_size          = CLAPExtGUI_get_size,
    .can_resize        = CLAPExtGUI_can_resize,
    .get_resize_hints  = CLAPExtGUI_get_resize_hints,
    .adjust_size       = CLAPExtGUI_adjust_size,
    .set_size          = CLAPExtGUI_set_size,
    .set_parent        = CLAPExtGUI_set_parent,
    .set_transient     = CLAPExtGUI_set_transient,
    .suggest_title     = CLAPExtGUI_suggest_title,
    .show              = CLAPExtGUI_show,
    .hide              = CLAPExtGUI_hide,
};
#endif // CPLUG_WANT_GUI

/////////////////
// clap_plugin //
/////////////////

static bool CLAPPlugin_init(const struct clap_plugin* plugin)
{
    cplug_log("CLAPPlugin_init");
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;

    clap->userPlugin = cplug_createPlugin();
    if (clap->userPlugin != NULL && cplug_ext_set_latency_notifier != NULL)
        cplug_ext_set_latency_notifier(clap->userPlugin, CLAP_notifyLatency, clap);

    // Fetch host's extensions here
    // Make sure to check that the interface functions are not null pointers
    clap->host_latency = (const clap_host_latency_t*)clap->host->get_extension(clap->host, CLAP_EXT_LATENCY);
    clap->host_state   = (const clap_host_state_t*)clap->host->get_extension(clap->host, CLAP_EXT_STATE);
    clap->host_params  = (const clap_host_params_t*)clap->host->get_extension(clap->host, CLAP_EXT_PARAMS);

    assert(clap->host_latency != NULL);
    assert(clap->host_state != NULL);
    assert(clap->host_params != NULL);
    return true;
}

static void CLAPPlugin_destroy(const struct clap_plugin* plugin)
{
    cplug_log("CLAPPlugin_destroy");
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;
    cplug_destroyPlugin(clap->userPlugin);
    free(clap);
}

static bool CLAPPlugin_activate(
    const clap_plugin_t* plugin,
    double               sample_rate,
    uint32_t             min_frames_count,
    uint32_t             max_frames_count)
{
    cplug_log("CLAPPlugin_activate => %f %u %u", sample_rate, min_frames_count, max_frames_count);
    cplug_setSampleRateAndBlockSize(((CLAPPlugin*)plugin->plugin_data)->userPlugin, sample_rate, max_frames_count);
    return true;
}

static void CLAPPlugin_deactivate(const struct clap_plugin* plugin) { cplug_log("CLAPPlugin_deactivate"); }

static bool CLAPPlugin_start_processing(const struct clap_plugin* plugin)
{
    cplug_log("CLAPPlugin_start_processing");
    return true;
}

static void CLAPPlugin_stop_processing(const struct clap_plugin* plugin) { cplug_log("CLAPPlugin_stop_processing"); }

static void CLAPPlugin_reset(const struct clap_plugin* plugin) { cplug_log("CLAPPlugin_reset"); }

typedef struct ClapProcessContextTranslator
{
    CplugProcessContext cplugContext;

    const clap_process_t* process;
    uint32_t              eventIdx;
    uint32_t              numEvents;
    struct CLAPPlugin*    plugin; // W1: for the SysEx store
} ClapProcessContextTranslator;

bool ClapProcessContext_enqueueEvent(struct CplugProcessContext* ctx, const CplugEvent* paramEvent, uint32_t frameIdx)
{
    ClapProcessContextTranslator* translator = (ClapProcessContextTranslator*)ctx;
    const clap_process_t*         process    = translator->process;

    switch (paramEvent->type)
    {
    case CPLUG_EVENT_PARAM_CHANGE_BEGIN:
    case CPLUG_EVENT_PARAM_CHANGE_END:
    {
        clap_event_param_gesture_t event;
        memset(&event, 0, sizeof(event));
        event.header.size = sizeof(event);
        event.header.type = paramEvent->type == CPLUG_EVENT_PARAM_CHANGE_BEGIN ? CLAP_EVENT_PARAM_GESTURE_BEGIN
                                                                               : CLAP_EVENT_PARAM_GESTURE_END;
        event.param_id    = paramEvent->parameter.idx;
        return process->out_events->try_push(process->out_events, &event.header);
    }
    case CPLUG_EVENT_PARAM_CHANGE_UPDATE:
    {
        clap_event_param_value_t event;
        memset(&event, 0, sizeof(event));
        event.header.size = sizeof(event);
        event.header.type = CLAP_EVENT_PARAM_VALUE;
        event.param_id    = paramEvent->parameter.idx;
        event.value       = paramEvent->parameter.value;
        return process->out_events->try_push(process->out_events, &event.header);
    }
    // W1: notes, MIDI 1.0, MIDI 2.0 and SysEx out
    case CPLUG_EVENT_NOTE_ON:
    case CPLUG_EVENT_NOTE_OFF:
    {
        clap_event_note_t event;
        memset(&event, 0, sizeof(event));
        event.header.size     = sizeof(event);
        event.header.time     = paramEvent->note.frame;
        event.header.space_id = CLAP_CORE_EVENT_SPACE_ID;
        event.header.type     = paramEvent->type == CPLUG_EVENT_NOTE_ON ? CLAP_EVENT_NOTE_ON : CLAP_EVENT_NOTE_OFF;
        event.note_id         = paramEvent->note.noteId;
        event.port_index      = 0;
        event.channel         = paramEvent->note.channel;
        event.key             = paramEvent->note.key;
        event.velocity        = paramEvent->note.velocity;
        if (! process->out_events->try_push(process->out_events, &event.header))
            return false;
        if (paramEvent->type == CPLUG_EVENT_NOTE_ON && paramEvent->note.tuningCents != 0.0)
        {
            clap_event_note_expression_t ex;
            memset(&ex, 0, sizeof(ex));
            ex.header.size     = sizeof(ex);
            ex.header.time     = paramEvent->note.frame;
            ex.header.space_id = CLAP_CORE_EVENT_SPACE_ID;
            ex.header.type     = CLAP_EVENT_NOTE_EXPRESSION;
            ex.expression_id   = CLAP_NOTE_EXPRESSION_TUNING;
            ex.note_id         = paramEvent->note.noteId;
            ex.port_index      = 0;
            ex.channel         = paramEvent->note.channel;
            ex.key             = paramEvent->note.key;
            ex.value           = paramEvent->note.tuningCents / 100.0; // CLAP's tuning is in semitones
            process->out_events->try_push(process->out_events, &ex.header);
        }
        return true;
    }
    case CPLUG_EVENT_MIDI:
    {
        clap_event_midi_t event;
        memset(&event, 0, sizeof(event));
        event.header.size     = sizeof(event);
        event.header.time     = paramEvent->midi.frame;
        event.header.space_id = CLAP_CORE_EVENT_SPACE_ID;
        event.header.type     = CLAP_EVENT_MIDI;
        event.port_index      = 0;
        event.data[0]         = paramEvent->midi.bytes[0];
        event.data[1]         = paramEvent->midi.bytes[1];
        event.data[2]         = paramEvent->midi.bytes[2];
        return process->out_events->try_push(process->out_events, &event.header);
    }
    case CPLUG_EVENT_UMP:
    {
        clap_event_midi2_t event;
        memset(&event, 0, sizeof(event));
        event.header.size     = sizeof(event);
        event.header.time     = paramEvent->ump.frame;
        event.header.space_id = CLAP_CORE_EVENT_SPACE_ID;
        event.header.type     = CLAP_EVENT_MIDI2;
        event.port_index      = 0;
        memcpy(event.data, paramEvent->ump.words, sizeof(event.data));
        return process->out_events->try_push(process->out_events, &event.header);
    }
    case CPLUG_EVENT_SYSEX:
    {
        CLAPPlugin* clap = translator->plugin;
        if (clap == NULL || paramEvent->sysex.size > sizeof(clap->sysexStore[0]))
            return false;
        uint8_t* store = clap->sysexStore[clap->sysexNext++ & 31];
        memcpy(store, paramEvent->sysex.bytes, paramEvent->sysex.size);
        clap_event_midi_sysex_t event;
        memset(&event, 0, sizeof(event));
        event.header.size     = sizeof(event);
        event.header.time     = paramEvent->sysex.frame;
        event.header.space_id = CLAP_CORE_EVENT_SPACE_ID;
        event.header.type     = CLAP_EVENT_MIDI_SYSEX;
        event.port_index      = 0;
        event.buffer          = store;
        event.size            = paramEvent->sysex.size;
        return process->out_events->try_push(process->out_events, &event.header);
    }
    default:
        break;
    }
    return false;
}

bool ClapProcessContext_dequeueEvent(struct CplugProcessContext* ctx, CplugEvent* event, uint32_t frameIdx)
{
    ClapProcessContextTranslator* translator = (ClapProcessContextTranslator*)ctx;
    const clap_process_t*         process    = translator->process;

    if (frameIdx >= translator->cplugContext.numFrames)
        return false;

    if (translator->eventIdx == translator->numEvents)
    {
        // we reached the end of the event list
        event->processAudio.type     = CPLUG_EVENT_PROCESS_AUDIO;
        event->processAudio.endFrame = translator->cplugContext.numFrames;
        return true;
    }

    const clap_event_header_t* hdr = process->in_events->get(process->in_events, translator->eventIdx);
    if (hdr->time > frameIdx) // Mural: an event out of order is late, and comes now
    {
        event->processAudio.type     = CPLUG_EVENT_PROCESS_AUDIO;
        event->processAudio.endFrame = hdr->time;
        return true;
    }

    // An event from another namespace, or of a kind not handled below, becomes an empty stretch of
    // audio, which the plugin skips; left as it was, the event would carry whatever it held before
    event->processAudio.type     = CPLUG_EVENT_PROCESS_AUDIO;
    event->processAudio.endFrame = frameIdx;
    if (hdr->space_id != CLAP_CORE_EVENT_SPACE_ID)
    {
        translator->eventIdx++;
        return true;
    }

    switch (hdr->type)
    {
    // W1: CLAP notes and their tuning, and MIDI 2.0
    // Mural: an id, a channel or a key of -1 is passed on, and stands for any
    case CLAP_EVENT_NOTE_ON:
    case CLAP_EVENT_NOTE_OFF:
    {
        const clap_event_note_t* ev = (const clap_event_note_t*)hdr;
        if (hdr->type == CLAP_EVENT_NOTE_ON && (ev->key < 0 || ev->channel < 0))
            break;
        event->note.type        = hdr->type == CLAP_EVENT_NOTE_ON ? CPLUG_EVENT_NOTE_ON : CPLUG_EVENT_NOTE_OFF;
        event->note.frame       = hdr->time;
        event->note.noteId      = ev->note_id;
        event->note.port        = ev->port_index;
        event->note.channel     = ev->channel;
        event->note.key         = ev->key;
        event->note.velocity    = (float)ev->velocity;
        event->note.tuningCents = 0.0;
        break;
    }
    case CLAP_EVENT_NOTE_CHOKE:
    {
        const clap_event_note_t* ev = (const clap_event_note_t*)hdr;
        event->expression.type      = CPLUG_EVENT_NOTE_EXPRESSION;
        event->expression.frame     = hdr->time;
        event->expression.noteId    = ev->note_id;
        event->expression.channel   = ev->channel;
        event->expression.key       = ev->key;
        event->expression.what      = 7;
        event->expression.value     = 0.0;
        break;
    }
    case CLAP_EVENT_NOTE_EXPRESSION:
    {
        const clap_event_note_expression_t* ev = (const clap_event_note_expression_t*)hdr;
        if (ev->expression_id < 0 || ev->expression_id > CLAP_NOTE_EXPRESSION_PRESSURE)
            break;
        event->expression.type    = CPLUG_EVENT_NOTE_EXPRESSION;
        event->expression.frame   = hdr->time;
        event->expression.noteId  = ev->note_id;
        event->expression.channel = ev->channel;
        event->expression.key     = ev->key;
        event->expression.what    = ev->expression_id;
        event->expression.value   = ev->value;
        break;
    }
    case CLAP_EVENT_MIDI2:
    {
        const clap_event_midi2_t* ev = (const clap_event_midi2_t*)hdr;
        event->ump.type  = CPLUG_EVENT_UMP;
        event->ump.frame = hdr->time;
        memcpy(event->ump.words, ev->data, sizeof(event->ump.words));
        break;
    }
    case CLAP_EVENT_NOTE_END:
    case CLAP_EVENT_MIDI_SYSEX:
        break;
    case CLAP_EVENT_PARAM_VALUE:
    {
        const clap_event_param_value_t* ev = (const clap_event_param_value_t*)hdr;

        event->parameter.type  = CPLUG_EVENT_PARAM_CHANGE_UPDATE;
        event->parameter.idx   = ev->param_id;
        event->parameter.value = ev->value;
        break;
    }
    case CLAP_EVENT_MIDI:
    {
        const clap_event_midi_t* ev = (const clap_event_midi_t*)hdr;

        event->midi.type     = CPLUG_EVENT_MIDI;
        event->midi.bytes[0] = ev->data[0];
        event->midi.bytes[1] = ev->data[1];
        event->midi.bytes[2] = ev->data[2];
        event->midi.bytes[3] = 0;
        event->midi.frame    = ev->header.time;
        break;
    }
    default:
        cplug_log("ClapProcessContext_dequeueEvent: Unhandled event type: %hu", hdr->type);
        break;
    }

    translator->eventIdx++;

    return true;
}

float** ClapProcessContext_getAudioInput(const struct CplugProcessContext* ctx, uint32_t busIdx)
{
    const ClapProcessContextTranslator* translator = (const ClapProcessContextTranslator*)ctx;
    CPLUG_LOG_ASSERT_RETURN(busIdx < translator->process->audio_inputs_count, NULL);
    return translator->process->audio_inputs[busIdx].data32;
}

float** ClapProcessContext_getAudioOutput(const struct CplugProcessContext* ctx, uint32_t busIdx)
{
    const ClapProcessContextTranslator* translator = (const ClapProcessContextTranslator*)ctx;
    CPLUG_LOG_ASSERT_RETURN(busIdx < translator->process->audio_outputs_count, NULL);
    return translator->process->audio_outputs[busIdx].data32;
}

static clap_process_status CLAPPlugin_process(const struct clap_plugin* plugin, const clap_process_t* process)
{
    // cplug_log("CLAPPlugin_process => %p", process);
    CLAPPlugin* clap = (CLAPPlugin*)plugin->plugin_data;

    struct ClapProcessContextTranslator translator = {0};
    translator.cplugContext.numFrames              = process->frames_count;

    if (process->transport)
    {
        if (process->transport->flags & CLAP_TRANSPORT_IS_PLAYING)
            translator.cplugContext.flags |= CPLUG_FLAG_TRANSPORT_IS_PLAYING;
        if (process->transport->flags & CLAP_TRANSPORT_IS_RECORDING)
            translator.cplugContext.flags |= CPLUG_FLAG_TRANSPORT_IS_RECORDING;

        // W1: a playhead at beat 0 is a playhead; the flag says whether there is one
        if (process->transport->flags & CLAP_TRANSPORT_HAS_BEATS_TIMELINE)
        {
            translator.cplugContext.flags |= CPLUG_FLAG_TRANSPORT_HAS_PLAYHEAD_BEATS;
            double posBeats                = (double)process->transport->song_pos_beats / (double)CLAP_BEATTIME_FACTOR;
            translator.cplugContext.playheadBeats = posBeats;
        }
        if (process->transport->flags & CLAP_TRANSPORT_HAS_TEMPO)
        {
            translator.cplugContext.flags |= CPLUG_FLAG_TRANSPORT_HAS_BPM;
            translator.cplugContext.bpm    = process->transport->tempo;
        }
        if (process->transport->flags & CLAP_TRANSPORT_IS_LOOP_ACTIVE)
        {
            translator.cplugContext.flags |= CPLUG_FLAG_TRANSPORT_IS_LOOPING;
            double loopStartBeats = (double)process->transport->loop_start_beats / (double)CLAP_BEATTIME_FACTOR;
            double loopEndBeats   = (double)process->transport->loop_end_beats / (double)CLAP_BEATTIME_FACTOR;
            translator.cplugContext.loopStartBeats = loopStartBeats;
            translator.cplugContext.loopStartBeats = loopEndBeats;
        }
        if (process->transport->flags & CLAP_TRANSPORT_HAS_TIME_SIGNATURE)
        {
            translator.cplugContext.flags              |= CPLUG_FLAG_TRANSPORT_HAS_TIME_SIGNATURE;
            translator.cplugContext.timeSigNumerator    = process->transport->tsig_num;
            translator.cplugContext.timeSigDenominator  = process->transport->tsig_denom;
        }
        // W1: where the bar began, so a song whose meter changes stays on its bars
        if (process->transport->flags & CLAP_TRANSPORT_HAS_BEATS_TIMELINE)
        {
            translator.cplugContext.flags        |= CPLUG_FLAG_TRANSPORT_HAS_BAR_START;
            translator.cplugContext.barStartBeats = (double)process->transport->bar_start / (double)CLAP_BEATTIME_FACTOR;
        }
    }

    translator.cplugContext.enqueueEvent   = &ClapProcessContext_enqueueEvent;
    translator.cplugContext.dequeueEvent   = &ClapProcessContext_dequeueEvent;
    translator.cplugContext.getAudioInput  = &ClapProcessContext_getAudioInput;
    translator.cplugContext.getAudioOutput = &ClapProcessContext_getAudioOutput;

    translator.process   = process;
    translator.plugin    = clap;
    translator.eventIdx  = 0;
    translator.numEvents = process->in_events->size(process->in_events);

    cplug_process(clap->userPlugin, &translator.cplugContext);

    return CLAP_PROCESS_CONTINUE;
}

static const void* CLAPPlugin_get_extension(const struct clap_plugin* plugin, const char* id)
{
    cplug_log("CLAPPlugin_get_extension => %s", id);
    if (! strcmp(id, CLAP_EXT_LATENCY))
        return &s_clap_latency;
    if (! strcmp(id, CLAP_EXT_TAIL))
        return &s_clap_tail;
#if (CPLUG_NUM_INPUT_BUSSES + CPLUG_NUM_OUTPUT_BUSSES) > 0
    if (! strcmp(id, CLAP_EXT_AUDIO_PORTS))
        return &s_clap_audio_ports;
#endif
#if CPLUG_WANT_MIDI_INPUT || CPLUG_WANT_MIDI_OUTPUT
    if (! strcmp(id, CLAP_EXT_NOTE_PORTS))
        return &s_clap_note_ports;
#endif
    if (! strcmp(id, CLAP_EXT_STATE))
        return &s_clap_state;
#if CPLUG_NUM_PARAMS
    if (! strcmp(id, CLAP_EXT_PARAMS))
        return &s_clap_params;
#endif
#if CPLUG_WANT_GUI
    if (! strcmp(id, CLAP_EXT_GUI))
        return &s_clap_gui;
#endif
    return NULL;
}

static void CLAPPlugin_on_main_thread(const struct clap_plugin* plugin) { cplug_log("CLAPPlugin_on_main_thread"); }

/////////////////////////
// clap_plugin_factory //
/////////////////////////

static const char* s_clap_desc_features[] = {CPLUG_CLAP_FEATURES, NULL};

static const clap_plugin_descriptor_t s_clap_desc = {
    .clap_version = CLAP_VERSION_INIT,
    .id           = CPLUG_CLAP_ID,
    .name         = CPLUG_PLUGIN_NAME,
    .vendor       = CPLUG_COMPANY_NAME,
    .url          = CPLUG_PLUGIN_URI,
    .manual_url   = CPLUG_PLUGIN_URI,
    .support_url  = CPLUG_PLUGIN_URI,
    .version      = CPLUG_PLUGIN_VERSION,
    .description  = CPLUG_CLAP_DESCRIPTION,
    .features     = s_clap_desc_features};

static uint32_t CLAPFactory_get_plugin_count(const struct clap_plugin_factory* factory)
{
    cplug_log("CLAPFactory_get_plugin_count");
    return 1;
}

static const clap_plugin_descriptor_t*
CLAPFactory_get_plugin_descriptor(const struct clap_plugin_factory* factory, uint32_t index)
{
    cplug_log("CLAPFactory_get_plugin_descriptor => %u", index);
    CPLUG_LOG_ASSERT_RETURN(index == 0, NULL);
    return &s_clap_desc;
}

static const clap_plugin_t*
CLAPFactory_create_plugin(const struct clap_plugin_factory* factory, const clap_host_t* host, const char* plugin_id)
{
    cplug_log("CLAPFactory_create_plugin => %p %s", host, plugin_id);
    CPLUG_LOG_ASSERT_RETURN(clap_version_is_compatible(host->clap_version), NULL);
    // clap-validator tests you on this
    CPLUG_LOG_ASSERT_RETURN(strcmp(plugin_id, CPLUG_CLAP_ID) == 0, NULL);

    CLAPPlugin* clap                  = (CLAPPlugin*)calloc(1, sizeof(CLAPPlugin));
    clap->clapPlugin.desc             = &s_clap_desc;
    clap->clapPlugin.plugin_data      = clap;
    clap->clapPlugin.init             = CLAPPlugin_init;
    clap->clapPlugin.destroy          = CLAPPlugin_destroy;
    clap->clapPlugin.activate         = CLAPPlugin_activate;
    clap->clapPlugin.deactivate       = CLAPPlugin_deactivate;
    clap->clapPlugin.start_processing = CLAPPlugin_start_processing;
    clap->clapPlugin.stop_processing  = CLAPPlugin_stop_processing;
    clap->clapPlugin.reset            = CLAPPlugin_reset;
    clap->clapPlugin.process          = CLAPPlugin_process;
    clap->clapPlugin.get_extension    = CLAPPlugin_get_extension;
    clap->clapPlugin.on_main_thread   = CLAPPlugin_on_main_thread;

    clap->host = host;

    return &clap->clapPlugin;
}

static const clap_plugin_factory_t s_plugin_factory = {
    .get_plugin_count      = CLAPFactory_get_plugin_count,
    .get_plugin_descriptor = CLAPFactory_get_plugin_descriptor,
    .create_plugin         = CLAPFactory_create_plugin,
};

////////////////
// clap_entry //
////////////////

static bool CLAPEntry_init(const char* plugin_path)
{
    cplug_log("CLAPEntry_init => %s", plugin_path);
    cplug_libraryLoad();
    return true;
}

static void CLAPEntry_deinit(void)
{
    cplug_log("CLAPEntry_deinit");
    cplug_libraryUnload();
}

static const void* CLAPEntry_get_factory(const char* factory_id)
{
    cplug_log("CLAPEntry_get_factory => %s", factory_id);
    if (! strcmp(factory_id, CLAP_PLUGIN_FACTORY_ID))
        return &s_plugin_factory;
    return NULL;
}

// This symbol will be resolved by the host
const clap_plugin_entry_t clap_entry = {
    .clap_version = CLAP_VERSION_INIT,
    .init         = CLAPEntry_init,
    .deinit       = CLAPEntry_deinit,
    .get_factory  = CLAPEntry_get_factory,
};
