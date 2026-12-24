/* DevilHunterWildsAudio: audio core + Lua API (the `dhw_audio` table). No REFramework dependency, so the console
 * test (test\test_audio.c) links the same code. Built as C (MSVC /TC). */
#ifndef DHW_AUDIO_H
#define DHW_AUDIO_H

#ifdef __cplusplus
extern "C" {
#endif
#include "lua.h"
#ifdef __cplusplus
}
#endif

#define DHW_AUDIO_VERSION "1.2.3"

/* log levels for the logger callback */
#define DHW_LOG_INFO 0
#define DHW_LOG_WARN 1
#define DHW_LOG_ERROR 2

typedef void (*dhw_log_fn)(int level, const char* msg);

#ifdef __cplusplus
extern "C" {
#endif

/* Optional: where log lines go (REFramework's log in the plugin, stdout in the test). */
void dhw_audio_set_logger(dhw_log_fn fn);

/* Creates the engine (idempotent). null_device != 0 -> no playback device at all (tests): time only advances through
 * dhw_audio_pump. Returns 1 on success. Safe to call again after a failure (retries). */
int dhw_audio_init(int null_device);

/* Test only (before dhw_audio_init): opening a device gives miniaudio's silent Null backend, as on a PC with no output. */
void dhw_audio_test_force_null_backend(int on);

/* Stops everything now (used on_lua_state_destroyed). */
void dhw_audio_stop_all_now(void);

/* Releases sounds and the engine. The plugin does not call this at process exit (loader lock); the test does. */
void dhw_audio_shutdown(void);

/* Registers the global table `dhw_audio` in L. Never raises a Lua error. Returns 1. */
int dhw_audio_register(lua_State* L);

/* Null-device engine only: renders `frames` frames (advances all sounds). Returns the engine time in frames, or 0. */
unsigned long long dhw_audio_pump(unsigned int frames);

/* Test only: statistics of the last dhw_audio_pump (interleaved stereo): rms, peak, index of the first / last frame
 * with |sample| > 1e-5 (-1 = silent). */
void dhw_audio_pump_stats(double* rms, double* peak, long long* first_nz, long long* last_nz);

/* Engine sample rate (0 if no engine). */
unsigned int dhw_audio_sample_rate(void);

/* "DevilHunterWildsAudio 1.2.0 (miniaudio x, Lua y)" */
const char* dhw_audio_version_string(void);

/* ---- loopback capture + spectrum (dhw_capture.c) ---- */

/* Log through the logger set above (used by dhw_capture.c, from the Lua thread only). */
void dhw_audio_log_msg(int level, const char* msg);

/* Adds capture_start / capture_stop / capture_state / spectrum to the table on top of L's stack. */
int dhw_capture_add_api(lua_State* L);

/* Stops the capture thread (idempotent). Used when the Lua state is destroyed and at shutdown. */
void dhw_capture_stop_now(void);

/* Test hooks: feed synthetic interleaved float audio straight into the analyser (no device), reset it, or make the
 * next capture activation fail. */
void dhw_capture_test_feed(const float* interleaved, unsigned frames, unsigned channels, unsigned rate);
void dhw_capture_test_reset(void);
void dhw_capture_test_force_fail(int on);

#ifdef __cplusplus
}
#endif

#endif
