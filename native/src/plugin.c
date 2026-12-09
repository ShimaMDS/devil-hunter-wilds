/* DevilHunterWildsAudio: REFramework plugin entry points. Only uses on_lua_state_created / on_lua_state_destroyed and
 * the log functions (slots that are stable across REFramework builds).
 *
 * Version gate: reframework_plugin_required_version asks for API 1.0.0, and the host check accepts any host whose
 * major is 1 and whose minor is >= the requested one (the nightly 898a2848 rejected a plugin that asked for exactly
 * 1.15). reframework_plugin_initialize re-checks that the host's own major is 1 and refuses to load otherwise. */
#include "API.h"
#include "dhw_audio.h"

#include <stdio.h>

#define WIN32_LEAN_AND_MEAN
#include <windows.h>

static const REFrameworkPluginFunctions* g_fn = NULL;

static void host_log(int level, const char* msg) {
    if (!g_fn) {
        return;
    }
    if (level == DHW_LOG_ERROR && g_fn->log_error) {
        g_fn->log_error("[DevilHunterWildsAudio] %s", msg);
    } else if (level == DHW_LOG_WARN && g_fn->log_warn) {
        g_fn->log_warn("[DevilHunterWildsAudio] %s", msg);
    } else if (g_fn->log_info) {
        g_fn->log_info("[DevilHunterWildsAudio] %s", msg);
    }
}

static void on_state_created(lua_State* L) { dhw_audio_register(L); }

/* REFramework recreates its Lua state on "Reset scripts": whatever was playing stops, loaded sounds stay. */
static void on_state_destroyed(lua_State* L) {
    (void)L;
    dhw_audio_stop_all_now();
    dhw_capture_stop_now(); /* the scripts restart it (idempotent) when their setting is on */
}

extern "C" {

__declspec(dllexport) void reframework_plugin_required_version(REFrameworkPluginVersion* version) {
    version->major = 1;
    version->minor = 0;
    version->patch = 0;
    version->game_name = NULL; /* any game */
}

__declspec(dllexport) bool reframework_plugin_initialize(const REFrameworkPluginInitializeParam* param) {
    if (!param || !param->functions || !param->version) {
        return false;
    }
    g_fn = param->functions;
    dhw_audio_set_logger(host_log);
    if (param->version->major != 1) {
        host_log(DHW_LOG_ERROR, "unsupported REFramework plugin API (need major 1)");
        return false;
    }
    if (!g_fn->on_lua_state_created || !g_fn->on_lua_state_destroyed) {
        host_log(DHW_LOG_ERROR, "host lacks the Lua state callbacks");
        return false;
    }
    g_fn->on_lua_state_created(on_state_created);
    g_fn->on_lua_state_destroyed(on_state_destroyed);
    /* open the default device now (a one-time cost at launch); a failure is retried by the first load() */
    dhw_audio_init(0);
    return true;
}

} /* extern "C" */

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved) {
    (void)inst;
    (void)reason;
    (void)reserved;
    return TRUE; /* nothing at attach/detach: no work under the loader lock */
}
