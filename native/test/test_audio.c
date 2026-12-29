/* Console test for the dhw_audio Lua API, no REFramework and no sound card: the engine runs on a null device and the
 * test advances time itself with pump(seconds). Usage: test_audio <test_audio.lua> [real.flac]
 * Prints `ok` at the end and returns 0, or prints the failure and returns 1. */
#include "dhw_audio.h"
#include "lauxlib.h"
#include "lua.h"
#include "lualib.h"

#include <math.h>
#include <stdio.h>

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define PSAPI_VERSION 2
#include <psapi.h>

static void log_stdout(int level, const char* msg) {
    printf("  [log %d] %s\n", level, msg);
}

static int l_pump(lua_State* L) {
    double secs = luaL_checknumber(L, 1);
    unsigned int sr = dhw_audio_sample_rate();
    dhw_audio_pump((unsigned int)(secs * sr + 0.5));
    return 0;
}

/* pump_stats() -> rms, peak, first, last nonzero frame index (0-based) of the last pump, or -1; sleep(ms); workingset() */
static int l_pump_stats(lua_State* L) {
    double rms, peak;
    long long a, b;
    dhw_audio_pump_stats(&rms, &peak, &a, &b);
    lua_pushnumber(L, rms);
    lua_pushnumber(L, peak);
    lua_pushinteger(L, (lua_Integer)a);
    lua_pushinteger(L, (lua_Integer)b);
    return 4;
}

static int l_sleep(lua_State* L) {
    Sleep((DWORD)luaL_checkinteger(L, 1));
    return 0;
}

static int l_workingset(lua_State* L) {
    PROCESS_MEMORY_COUNTERS pmc;
    pmc.cb = sizeof pmc;
    GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof pmc);
    lua_pushnumber(L, (lua_Number)pmc.WorkingSetSize);
    return 1;
}

/* synthetic audio -> analyser (no device): stereo float sine of `hz` at 48 kHz for `secs` seconds, amplitude `amp` */
static void feed_sine(double hz, double secs, double amp) {
    static float buf[4800 * 2];
    unsigned total = (unsigned)(secs * 48000), done = 0;
    static unsigned long long n = 0;
    while (done < total) {
        unsigned k = total - done > 4800 ? 4800 : total - done, i;
        for (i = 0; i < k; i++, n++) {
            float s = (float)(amp * sin(6.283185307179586 * hz * (double)n / 48000.0));
            buf[i * 2] = s;
            buf[i * 2 + 1] = s;
        }
        dhw_capture_test_feed(buf, k, 2, 48000);
        done += k;
    }
}

static const char* k_capture_lua =
    "local NB = 16\n"
    "local function band_of(hz) local fmax = 16000; return math.floor(math.log(hz / 40) / math.log(fmax / 40) * NB) + 1 end\n"
    "local function argmax(t) local bi, bv = 1, -1; for i = 1, NB do if t[i] > bv then bi, bv = i, t[i] end end return bi, bv end\n"
    "local out = {}\n"
    "-- argument validation: false + message, never a Lua error\n"
    "for _, bad in ipairs({ 'nil', '5', 'str' }) do\n"
    "  local r = table.pack(pcall(dhw_audio.spectrum, bad == 'nil' and nil or (bad == '5' and 5 or 'x')))\n"
    "  assert(r[1] and r[2] == false and type(r[3]) == 'string', 'spectrum bad arg ' .. bad)\n"
    "end\n"
    "local ok, msg = dhw_audio.spectrum()\n"
    "assert(ok == false and type(msg) == 'string', 'spectrum() without a table')\n"
    "-- before anything: off, all zero, table filled\n"
    "assert(dhw_audio.capture_state() == 'off', 'state off at first: ' .. dhw_audio.capture_state())\n"
    "local lvl = dhw_audio.spectrum(out)\n"
    "assert(lvl == 0 and #out == NB, 'initial level 0, 16 entries')\n"
    "for i = 1, NB do assert(out[i] == 0, 'initial zero') end\n"
    "-- the same table is reused (no new keys)\n"
    "local before = 0; for _ in pairs(out) do before = before + 1 end\n"
    "dhw_audio.spectrum(out)\n"
    "local after = 0; for _ in pairs(out) do after = after + 1 end\n"
    "assert(before == after and after == NB, 'table reused')\n"
    "-- tones land in the right band\n"
    "for _, hz in ipairs({ 100, 1000, 8000 }) do\n"
    "  feed_sine(hz, 1.0, 0.5)\n"
    "  local level = dhw_audio.spectrum(out)\n"
    "  local bi, bv = argmax(out)\n"
    "  local want = band_of(hz)\n"
    "  assert(bi == want, ('%d Hz: strongest band %d, want %d'):format(hz, bi, want))\n"
    "  assert(bv > 0.6, ('%d Hz: peak value %.3f too low'):format(hz, bv))\n"
    "  assert(level > 0.3 and level <= 1, ('%d Hz: level %.3f'):format(hz, level))\n"
    "  for i = 1, NB do assert(out[i] >= 0 and out[i] <= 1, 'range') end\n"
    "  print(('  capture: %d Hz -> band %d (%.2f), level %.2f'):format(hz, bi, bv, level))\n"
    "end\n"
    "-- silence decays to ~0\n"
    "feed_silence(0.4)\n"
    "local mid = dhw_audio.spectrum(out)\n"
    "feed_silence(2.0)\n"
    "local lv = dhw_audio.spectrum(out)\n"
    "for i = 1, NB do assert(out[i] < 0.02, ('band %d after silence: %.4f'):format(i, out[i])) end\n"
    "assert(lv < 0.02, 'level after silence ' .. lv)\n"
    "print(('  capture: silence: level %.3f -> %.4f'):format(mid, lv))\n"
    "-- quiet signals still move the rings (adaptive peak): a -40 dB tone reaches a high value\n"
    "feed_sine(1000, 4.0, 0.01)\n"
    "local _, qv = (function() dhw_audio.spectrum(out); return argmax(out) end)()\n"
    "dhw_audio.spectrum(out); local _, qv2 = argmax(out)\n"
    "assert(qv2 > 0.5, 'quiet tone value ' .. qv2)\n"
    "print(('  capture: quiet -40 dB tone -> %.2f'):format(qv2))\n"
    "-- stop is safe when nothing runs, and clears the values\n"
    "dhw_audio.capture_stop()\n"
    "assert(dhw_audio.capture_state() == 'off')\n"
    "dhw_audio.spectrum(out); for i = 1, NB do assert(out[i] == 0, 'zero after stop') end\n"
    "-- activation failure: false + reason, state failed, spectrum still callable\n"
    "force_fail(1)\n"
    "local s1, e1 = dhw_audio.capture_start()\n"
    "assert(s1 == false and type(e1) == 'string' and e1 ~= '', 'start fails with a reason')\n"
    "local st = dhw_audio.capture_state()\n"
    "assert(st:sub(1, 8) == 'failed: ' and #st > 8, 'state failed: ' .. st)\n"
    "assert(type(dhw_audio.spectrum(out)) == 'number')\n"
    "print('  capture: forced failure -> ' .. st)\n"
    "dhw_audio.capture_stop(); assert(dhw_audio.capture_state() == 'off', 'stop clears failed')\n"
    "-- 1.2.4: capture_begin never waits: a refusal shows up in the state, a start that hangs can be stopped at once\n"
    "local function wait_while(state, s) local t0 = os.clock(); while dhw_audio.capture_state() == state and os.clock() - t0 < s do end end\n"
    "assert(dhw_audio.capture_begin() == true, 'begin accepted'); wait_while('starting', 2)\n"
    "assert(dhw_audio.capture_state():sub(1, 8) == 'failed: ', 'begin: the refusal is in the state: ' .. dhw_audio.capture_state())\n"
    "force_fail(2)\n"
    "local c0 = os.clock()\n"
    "assert(dhw_audio.capture_begin() == true, 'begin again after a failure')\n"
    "assert(dhw_audio.capture_state() == 'starting', 'starting: ' .. dhw_audio.capture_state())\n"
    "assert(dhw_audio.capture_begin() == true, 'begin while starting is idempotent')\n"
    "local c1 = os.clock(); assert(c1 - c0 < 0.2, ('begin blocked for %.3f s'):format(c1 - c0))\n"
    "dhw_audio.capture_stop()\n"
    "local c2 = os.clock(); assert(c2 - c1 < 0.5, ('stopping a hanging start took %.3f s'):format(c2 - c1))\n"
    "assert(dhw_audio.capture_state() == 'off', 'off after stopping a hanging start')\n"
    "print(('  capture: hanging start: begin %.0f ms, stop %.0f ms'):format((c1 - c0) * 1000, (c2 - c1) * 1000))\n"
    "assert(dhw_audio.capture_begin() == true); wait_while('starting', 5)\n"
    "assert(dhw_audio.capture_state():find('timed out', 1, true), 'a hanging start fails by itself: ' .. dhw_audio.capture_state())\n"
    "dhw_audio.capture_stop()\n"
    "force_fail(0)\n"
    "-- the real thing: this process's loopback. May succeed or fail on a given machine; both must be graceful.\n"
    "local r1, e2 = dhw_audio.capture_start()\n"
    "local st2 = dhw_audio.capture_state()\n"
    "if r1 then\n"
    "  assert(st2 == 'running', st2)\n"
    "  assert(dhw_audio.capture_start() == true, 'start is idempotent')\n"
    "  assert(type(dhw_audio.spectrum(out)) == 'number')\n"
    "  dhw_audio.capture_stop()\n"
    "  assert(dhw_audio.capture_state() == 'off', 'off after stop')\n"
    "  print('  capture: real process loopback started and stopped (state was ' .. st2 .. ')')\n"
    "else\n"
    "  assert(st2:sub(1, 8) == 'failed: ' and type(e2) == 'string', st2)\n"
    "  print('  capture: real activation failed gracefully: ' .. e2)\n"
    "end\n"
    "assert(dhw_audio.version():find('1.2.4', 1, true), 'version 1.2.4: ' .. dhw_audio.version())\n";

static int l_feed_silence(lua_State* L) {
    static float z[4800 * 2];
    unsigned total = (unsigned)(luaL_checknumber(L, 1) * 48000), done = 0;
    while (done < total) {
        unsigned k = total - done > 4800 ? 4800 : total - done;
        dhw_capture_test_feed(z, k, 2, 48000);
        done += k;
    }
    return 0;
}

static int l_feed_sine(lua_State* L) {
    feed_sine(luaL_checknumber(L, 1), luaL_checknumber(L, 2), luaL_checknumber(L, 3));
    return 0;
}

static int l_force_fail(lua_State* L) {
    dhw_capture_test_force_fail((int)luaL_checkinteger(L, 1));
    return 0;
}

static int run_capture_tests(void) {
    lua_State* L = luaL_newstate();
    int rc;
    luaL_openlibs(L);
    dhw_audio_register(L);
    lua_pushcfunction(L, l_feed_sine);
    lua_setglobal(L, "feed_sine");
    lua_pushcfunction(L, l_feed_silence);
    lua_setglobal(L, "feed_silence");
    lua_pushcfunction(L, l_force_fail);
    lua_setglobal(L, "force_fail");
    dhw_capture_test_reset();
    rc = luaL_dostring(L, k_capture_lua);
    if (rc != LUA_OK) {
        fprintf(stderr, "FAIL (capture): %s\n", lua_tostring(L, -1));
    }
    lua_close(L);
    return rc == LUA_OK ? 0 : 1;
}

int main(int argc, char** argv) {
    lua_State* L;
    int rc;
    if (argc < 2) {
        fprintf(stderr, "usage: test_audio <test_audio.lua> [real.flac|""] [test_audio_b4.lua]\n");
        return 2;
    }
    dhw_audio_set_logger(log_stdout);
    if (!dhw_audio_init(1)) {
        fprintf(stderr, "null-device engine failed to start\n");
        return 1;
    }
    L = luaL_newstate();
    luaL_openlibs(L);
    dhw_audio_register(L);
    lua_pushcfunction(L, l_pump);
    lua_setglobal(L, "pump");
    lua_pushcfunction(L, l_pump_stats);
    lua_setglobal(L, "pump_stats");
    lua_pushcfunction(L, l_sleep);
    lua_setglobal(L, "sleep");
    lua_pushcfunction(L, l_workingset);
    lua_setglobal(L, "workingset");
    lua_pushstring(L, argc > 2 ? argv[2] : "");
    lua_setglobal(L, "REAL_FLAC");
    rc = luaL_dofile(L, argv[1]);
    if (rc != LUA_OK) {
        fprintf(stderr, "FAIL: %s\n", lua_tostring(L, -1));
        lua_close(L);
        dhw_audio_shutdown();
        return 1;
    }
    if (argc > 3) { /* the B4 (1.2.0) checks run in the same state, after the base ones */
        rc = luaL_dofile(L, argv[3]);
        if (rc != LUA_OK) {
            fprintf(stderr, "FAIL (b4): %s\n", lua_tostring(L, -1));
            lua_close(L);
            dhw_audio_shutdown();
            return 1;
        }
    }
    /* a second state (REFramework's "Reset scripts"): the table is registered again and sounds survive */
    lua_close(L);
    dhw_audio_stop_all_now();
    L = luaL_newstate();
    luaL_openlibs(L);
    dhw_audio_register(L);
    rc = luaL_dostring(L,
                       "assert(type(dhw_audio) == 'table')\n"
                       "assert(dhw_audio.length('tone_a') > 1.9, 'sound survives a state reset')\n"
                       "assert(dhw_audio.is_playing('tone_a') == false, 'but is not playing')\n");
    if (rc != LUA_OK) {
        fprintf(stderr, "FAIL (state reset): %s\n", lua_tostring(L, -1));
        lua_close(L);
        dhw_audio_shutdown();
        return 1;
    }
    lua_close(L);
    if (run_capture_tests() != 0) {
        dhw_audio_shutdown();
        return 1;
    }
    dhw_audio_shutdown();
    /* 1.2.2: only the silent Null backend can be opened = no device: a failed start, tried again later, never "playing" */
    dhw_audio_test_force_null_backend(1);
    if (dhw_audio_init(0) != 0 || dhw_audio_init(0) != 0) {
        fprintf(stderr, "FAIL: the Null backend counted as a sound device\n");
        return 1;
    }
    dhw_audio_test_force_null_backend(0);
    if (dhw_audio_init(1) != 1) {
        fprintf(stderr, "FAIL: no start after a failed one\n");
        return 1;
    }
    dhw_audio_shutdown();
    printf("ok\n");
    return 0;
}
