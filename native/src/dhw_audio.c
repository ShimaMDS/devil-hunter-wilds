/* DevilHunterWildsAudio core: one ma_engine, a table of named voices (one ma_sound each), and the `dhw_audio` Lua API.
 *
 * Rules kept everywhere in this file:
 *  - No lua_error / luaL_check*: a bad argument returns `false, message` (the plugin runs on REFramework's lua_State,
 *    and an error unwinding through the host's C++ frames is not something to risk).
 *  - Every table access happens under g_lock; nothing that can raise a Lua error runs while it is held.
 *  - Volume of a voice is its miniaudio fader (set instantly, or faded); the node volume stays 1. This makes
 *    set_volume / fade / fade-in / fade-out one mechanism (fade settings are applied on the audio thread, latest wins).
 */
#define MA_ENABLE_ONLY_SPECIFIC_BACKENDS
#define MA_ENABLE_WASAPI
#define MA_ENABLE_NULL
#define MA_NO_ENCODING
#define MA_NO_GENERATION
/* stb_vorbis: header part here (this switches on miniaudio's Vorbis support), implementation in dhw_stbvorbis.c */
#define STB_VORBIS_HEADER_ONLY
#include "stb_vorbis.c"
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include "dhw_audio.h"
#include "lauxlib.h"

#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define WIN32_LEAN_AND_MEAN
#include <windows.h>

#define DHW_NAME_MAX 128
#define DHW_MAX_VOICES 512
#define DHW_ERR_MAX 384
#define DHW_SEEN_MAX 64

typedef struct Voice {
    char name[DHW_NAME_MAX];
    ma_sound snd;
    int stream;
    ma_uint64 start_at; /* engine frame a synced start is scheduled for (0 = none) */
} Voice;

static ma_mutex g_lock;
static int g_lock_ready = 0;
static ma_engine g_engine;
static int g_engine_ok = 0;
static int g_null_device = 0;
#define DHW_MAX_STREAMS 128
#define DHW_MAX_SVOICES 4

/* A streamed sound (load_stream): up to DHW_MAX_SVOICES independent ma_sounds opened on the same file, so a segment's
 * tail can overlap its own next start. Each play_at takes a free one and gets a never-reused handle. */
/* Stereo downmix wrapper around a streamed resource-manager data source. miniaudio's engine node would drop every channel
 * after the second ("simple" mix mode: a quad stem would lose its rears), and the built-in converters weigh Vorbis and
 * FLAC differently. Here both codecs go through one explicit mix: 1 ch -> both ears, 2 ch as is, 4 ch (FL FR BL BR)
 * L = 0.707 (FL + BL), R = 0.707 (FR + BR), 6 ch (FL FR FC LFE BL BR) L = 0.5 (FL + 0.707 FC + 0.707 BL) etc., anything
 * else: the first two channels. The inner source's channel count is read lazily (async load): until it is known the
 * wrapper answers BUSY, which the engine plays as silence. */
#define DMX_CHUNK 512
#define DMX_MAXCH 8
typedef struct DmxSource {
    ma_data_source_base ds;
    ma_resource_manager_data_source inner;
    ma_uint32 rate;
    float tmp[DMX_CHUNK * DMX_MAXCH];
} DmxSource;

typedef struct SVoice {
    DmxSource dmx;             /* valid while live */
    ma_sound snd;              /* a fresh ma_sound per play_at (see l_play_at); valid while live */
    int live;
    unsigned long long handle; /* 0 = never used */
    ma_uint64 start;           /* engine frame the voice starts on (0 = at once) */
    ma_uint64 stop;            /* engine frame it stops on (0 = none planned) */
} SVoice;

typedef struct Stream {
    char name[DHW_NAME_MAX];
    wchar_t wpath[1024];
    long long length; /* frames at the engine rate, -1 = not probed yet */
    int nv;
    SVoice v[DHW_MAX_SVOICES];
} Stream;

static Stream* g_streams[DHW_MAX_STREAMS];
static int g_nstreams = 0;
static ma_sound_group g_music;
static int g_music_ok = 0;
static unsigned long long g_next_handle = 1;
static Voice* g_voices[DHW_MAX_VOICES];
static int g_nvoices = 0;
static dhw_log_fn g_logger = NULL;
static char g_err[DHW_ERR_MAX] = "";
static char g_last_error[DHW_ERR_MAX] = "";
static unsigned int g_seen[DHW_SEEN_MAX];
static int g_nseen = 0;
static char g_version[160] = "";
static char g_info[256] = "no engine";

/* ------------------------------------------------------------------------------------------------ logging */

static void log_line(int level, const char* msg) {
    if (g_logger) {
        g_logger(level, msg);
    }
}

static unsigned int hash_str(const char* s) {
    unsigned int h = 2166136261u;
    while (*s) {
        h = (h ^ (unsigned char)*s++) * 16777619u;
    }
    return h;
}

/* errors are logged once each (by message) */
static void log_error_once(const char* msg) {
    unsigned int h = hash_str(msg);
    int i;
    for (i = 0; i < g_nseen; i++) {
        if (g_seen[i] == h) {
            return;
        }
    }
    if (g_nseen < DHW_SEEN_MAX) {
        g_seen[g_nseen++] = h;
    }
    log_line(DHW_LOG_ERROR, msg);
}

void dhw_audio_set_logger(dhw_log_fn fn) { g_logger = fn; }

void dhw_audio_log_msg(int level, const char* msg) { log_line(level, msg); }

const char* dhw_audio_version_string(void) {
    if (!g_version[0]) {
        snprintf(g_version, sizeof g_version, "DevilHunterWildsAudio %s (miniaudio %s, %s)", DHW_AUDIO_VERSION,
                 ma_version_string(), LUA_RELEASE);
    }
    return g_version;
}

static void ensure_lock(void) {
    if (!g_lock_ready) {
        ma_mutex_init(&g_lock);
        g_lock_ready = 1;
    }
}

#define LOCK() ma_mutex_lock(&g_lock)
#define UNLOCK() ma_mutex_unlock(&g_lock)

/* ------------------------------------------------------------------------------------------------ engine */

/* ------------------------------------------------------------------------------------------------ Ogg Vorbis backend
 * miniaudio's built-in Vorbis decoder runs stb_vorbis in push mode: no length, seeking = re-decode from the start, and
 * no end-of-stream trimming. This custom decoding backend (tried before the built-ins) reads the whole *encoded* file
 * (a few MB, never the decoded PCM) and uses stb_vorbis' pull API on it: exact length from the final Ogg granule
 * position (gapless), fast page-bisect seeking. It rejects anything that does not start with "OggS" at once. */
typedef struct OggBackend {
    ma_stbvorbis v; /* must be first: the decoder treats the pointer as the ma_data_source */
    void* buf;
} OggBackend;

/* ma_stbvorbis reports the Vorbis channel map; the decoder converts to its default (Microsoft) order, and for 4 channels
 * those differ (Vorbis quad = FL FR BL BR, Microsoft 4.0 = FL FR FC BC), which silently re-mixed our quad stems. FLAC
 * reports the Microsoft map for its own data, so it passes through untouched; do the same here: the samples keep their
 * file order and dmx_read() (the downmix) interprets them. */
static ma_data_source_vtable g_ogg_ds_vtable;
static int g_ogg_ds_vtable_ready = 0;

static ma_result ogg_ds_format(ma_data_source* ds, ma_format* f, ma_uint32* ch, ma_uint32* rate, ma_channel* map, size_t cap) {
    OggBackend* ob = (OggBackend*)ds;
    ma_result r = ma_stbvorbis_get_data_format(&ob->v, f, ch, rate, NULL, 0);
    if (r == MA_SUCCESS && map != NULL && cap > 0) {
        ma_channel_map_init_standard(ma_standard_channel_map_microsoft, map, cap, *ch);
    }
    return r;
}

static ma_result ogg_be_init(void* ud, ma_read_proc onRead, ma_seek_proc onSeek, ma_tell_proc onTell, void* rud,
                             const ma_decoding_backend_config* cfg, const ma_allocation_callbacks* ac,
                             ma_data_source** ppBackend) {
    unsigned char magic[4];
    size_t got = 0, cap = 1u << 20, len = 0;
    unsigned char* buf;
    OggBackend* ob;
    ma_result r;
    (void)ud;
    (void)onTell;
    if (onRead(rud, magic, 4, &got) != MA_SUCCESS || got != 4 || memcmp(magic, "OggS", 4) != 0) {
        return MA_INVALID_FILE;
    }
    if (onSeek(rud, 0, ma_seek_origin_start) != MA_SUCCESS) {
        return MA_INVALID_FILE;
    }
    buf = (unsigned char*)ma_malloc(cap, ac);
    if (!buf) {
        return MA_OUT_OF_MEMORY;
    }
    for (;;) {
        size_t n = 0;
        if (len == cap) {
            unsigned char* nb;
            if (cap >= (size_t)0x7FFFFFF0 / 2) {
                ma_free(buf, ac);
                return MA_TOO_BIG;
            }
            nb = (unsigned char*)ma_realloc(buf, cap * 2, ac);
            if (!nb) {
                ma_free(buf, ac);
                return MA_OUT_OF_MEMORY;
            }
            buf = nb;
            cap *= 2;
        }
        r = onRead(rud, buf + len, cap - len, &n);
        len += n;
        if (r != MA_SUCCESS || n == 0) {
            break;
        }
    }
    if (len < 64) {
        ma_free(buf, ac);
        return MA_INVALID_FILE;
    }
    ob = (OggBackend*)ma_malloc(sizeof(*ob), ac);
    if (!ob) {
        ma_free(buf, ac);
        return MA_OUT_OF_MEMORY;
    }
    ob->buf = buf;
    r = ma_stbvorbis_init_memory(buf, len, cfg, ac, &ob->v);
    if (r != MA_SUCCESS) {
        ma_free(buf, ac);
        ma_free(ob, ac);
        return r;
    }
    if (!g_ogg_ds_vtable_ready) {
        g_ogg_ds_vtable = *ob->v.ds.vtable;
        g_ogg_ds_vtable.onGetDataFormat = ogg_ds_format;
        g_ogg_ds_vtable_ready = 1;
    }
    ob->v.ds.vtable = &g_ogg_ds_vtable;
    *ppBackend = (ma_data_source*)ob;
    return MA_SUCCESS;
}

static void ogg_be_uninit(void* ud, ma_data_source* pBackend, const ma_allocation_callbacks* ac) {
    OggBackend* ob = (OggBackend*)pBackend;
    (void)ud;
    ma_stbvorbis_uninit(&ob->v, ac);
    ma_free(ob->buf, ac);
    ma_free(ob, ac);
}

static ma_decoding_backend_vtable g_ogg_vtable = { ogg_be_init, NULL, NULL, NULL, ogg_be_uninit };
static ma_decoding_backend_vtable* g_custom_backends[1] = { &g_ogg_vtable };

static ma_result dmx_read(ma_data_source* ds, void* out, ma_uint64 frames, ma_uint64* pRead) {
    DmxSource* d = (DmxSource*)ds;
    ma_format fmt = ma_format_unknown;
    ma_uint32 ch = 0;
    ma_uint64 done = 0;
    float* o = (float*)out;
    ma_result r = ma_data_source_get_data_format(&d->inner, &fmt, &ch, NULL, NULL, 0);
    *pRead = 0;
    if (r != MA_SUCCESS || ch == 0) {
        return MA_BUSY; /* still opening */
    }
    if (ch > DMX_MAXCH || fmt != ma_format_f32) {
        return MA_INVALID_OPERATION;
    }
    while (done < frames) {
        ma_uint64 want = frames - done, got = 0, i;
        if (want > DMX_CHUNK) {
            want = DMX_CHUNK;
        }
        r = ma_data_source_read_pcm_frames(&d->inner, d->tmp, want, &got);
        for (i = 0; i < got; i++) {
            const float* in = d->tmp + i * ch;
            float* w = o + (done + i) * 2;
            switch (ch) {
                case 1: w[0] = w[1] = in[0]; break;
                case 2: w[0] = in[0]; w[1] = in[1]; break;
                case 4: w[0] = 0.70710678f * (in[0] + in[2]); w[1] = 0.70710678f * (in[1] + in[3]); break;
                case 6: w[0] = 0.5f * (in[0] + 0.70710678f * in[2] + 0.70710678f * in[4]);
                        w[1] = 0.5f * (in[1] + 0.70710678f * in[2] + 0.70710678f * in[5]); break;
                default: w[0] = in[0]; w[1] = in[1]; break;
            }
        }
        done += got;
        if (r != MA_SUCCESS || got == 0) {
            break;
        }
    }
    *pRead = done;
    if (done == 0 && r == MA_SUCCESS) {
        r = MA_AT_END;
    }
    return done > 0 ? MA_SUCCESS : r;
}

static ma_result dmx_seek(ma_data_source* ds, ma_uint64 frame) {
    return ma_data_source_seek_to_pcm_frame(&((DmxSource*)ds)->inner, frame);
}

static ma_result dmx_format(ma_data_source* ds, ma_format* f, ma_uint32* ch, ma_uint32* rate, ma_channel* map, size_t cap) {
    DmxSource* d = (DmxSource*)ds;
    *f = ma_format_f32;
    *ch = 2;
    *rate = d->rate;
    if (map && cap > 0) {
        ma_channel_map_init_standard(ma_standard_channel_map_default, map, cap, 2);
    }
    return MA_SUCCESS;
}

static ma_result dmx_cursor(ma_data_source* ds, ma_uint64* c) {
    return ma_data_source_get_cursor_in_pcm_frames(&((DmxSource*)ds)->inner, c);
}

static ma_result dmx_length(ma_data_source* ds, ma_uint64* n) {
    return ma_data_source_get_length_in_pcm_frames(&((DmxSource*)ds)->inner, n);
}

static ma_data_source_vtable g_dmx_vtable = { dmx_read, dmx_seek, dmx_format, dmx_cursor, dmx_length, NULL, 0 };

/* opens `wpath` as a stereo-downmixed stream (async: returns at once, plays silence until the job thread has it) */
static ma_result dmx_init(DmxSource* d, const wchar_t* wpath, int async) {
    ma_data_source_config dc = ma_data_source_config_init();
    ma_result r;
    memset(d, 0, offsetof(DmxSource, tmp));
    d->rate = ma_engine_get_sample_rate(&g_engine);
    dc.vtable = &g_dmx_vtable;
    r = ma_data_source_init(&dc, &d->ds);
    if (r != MA_SUCCESS) {
        return r;
    }
    r = ma_resource_manager_data_source_init_w(g_engine.pResourceManager, wpath,
                                               MA_RESOURCE_MANAGER_DATA_SOURCE_FLAG_STREAM |
                                                   (async ? MA_RESOURCE_MANAGER_DATA_SOURCE_FLAG_ASYNC : 0),
                                               NULL, &d->inner);
    if (r != MA_SUCCESS) {
        ma_data_source_uninit(&d->ds);
    }
    return r;
}

static void dmx_uninit(DmxSource* d) {
    ma_resource_manager_data_source_uninit(&d->inner);
    ma_data_source_uninit(&d->ds);
}

/* test statistics of the last dhw_audio_pump call */
static double g_st_rms = 0, g_st_peak = 0;
static long long g_st_first = -1, g_st_last = -1;

/* 1.2.1: output limiter on the engine's mixed output (audio thread, ma_engine_config.onProcess; also runs in the
   null-device test through ma_engine_read_pcm_frames). Instant attack, exponential release: the gain is the lower of
   the released gain and what keeps this frame's peak at the ceiling, so no sample passes it; a hard clip at 1.0 is the
   last guard. Before it, the output gain (set_output_gain, 0..4) amplifies the whole mix: a single voice above ~1.0
   is cut inside miniaudio (16-bit sources, measured 2026-12-09), but the mixed float sum reaches this callback intact,
   so loudness is added here, after the mix. The music group may also amplify (clamp_gain). */
#define DHW_LIM_CEIL 0.891f        /* -1 dBFS */
#define DHW_LIM_RELEASE_S 0.15
static float g_lim_gain = 1.0f;     /* audio thread only */
static float g_lim_rel = 0.9999f;   /* per-frame release factor, set at engine start */
static ma_uint32 g_lim_ch = 2;
static volatile float g_lim_min = 1.0f;   /* lowest gain since the last dhw_audio.limiter() read */
static volatile float g_out_gain = 1.0f;  /* set_output_gain: the whole mix, before limiting */

static void dhw_limiter(void* user, float* out, ma_uint64 frames) {
    ma_uint64 f;
    ma_uint32 c, ch = g_lim_ch;
    float g = g_lim_gain, lo = g_lim_min, og = g_out_gain;
    (void)user;
    for (f = 0; f < frames; f++) {
        float* s = out + f * ch;
        float peak = 0.0f, need;
        for (c = 0; c < ch; c++) {
            float a;
            if (og != 1.0f) {
                s[c] *= og;
            }
            a = s[c] < 0 ? -s[c] : s[c];
            if (a > peak) {
                peak = a;
            }
        }
        g = 1.0f - (1.0f - g) * g_lim_rel;          /* release toward 1 */
        if (g > 0.9999f) {
            g = 1.0f;                                /* the exponential never quite arrives */
        }
        need = (peak * g > DHW_LIM_CEIL) ? DHW_LIM_CEIL / peak : g;
        if (need < g) {
            g = need;                                /* attack: at once */
        }
        if (g < lo) {
            lo = g;
        }
        if (g < 0.99999f) {
            for (c = 0; c < ch; c++) {
                s[c] *= g;
            }
        }
        for (c = 0; c < ch; c++) {
            if (s[c] > 1.0f) {
                s[c] = 1.0f;
            } else if (s[c] < -1.0f) {
                s[c] = -1.0f;
            }
        }
    }
    g_lim_gain = g;
    g_lim_min = lo;
}

/* 1.2.2: with no usable output device miniaudio falls back to its silent Null backend and reports success, so everything
 * "played" unheard for the whole session, while DHW kept Wilds' own battle music muted. That backend now counts as a
 * failed start, and a failed start is tried again (engine_up runs on every call) at most every DHW_RETRY_MS. */
#define DHW_RETRY_MS 10000
static ULONGLONG g_retry_at = 0;
static char g_start_err[DHW_ERR_MAX] = "";
static int g_force_null = 0;
static ma_context g_test_ctx;
void dhw_audio_test_force_null_backend(int on) {
    if (g_force_null) {
        ma_context_uninit(&g_test_ctx);
        g_force_null = 0;
    }
    if (on) {
        ma_backend b = ma_backend_null;
        g_force_null = ma_context_init(&b, 1, NULL, &g_test_ctx) == MA_SUCCESS;
    }
    g_retry_at = 0;
}

static int start_failed(const char* why) {
    snprintf(g_start_err, sizeof g_start_err, "audio engine failed to start: %s", why);
    strcpy(g_err, g_start_err);
    g_retry_at = GetTickCount64() + DHW_RETRY_MS;
    return 0;
}

/* lock held (or single-threaded setup) */
static int engine_up(int null_device) {
    ma_engine_config cfg;
    ma_result r;
    if (g_engine_ok) {
        return 1;
    }
    if (!null_device && GetTickCount64() < g_retry_at) {
        strcpy(g_err, g_start_err);
        return 0;
    }
    cfg = ma_engine_config_init();
    if (g_force_null && !null_device) {
        cfg.pContext = &g_test_ctx;
    }
    cfg.onProcess = dhw_limiter;
    cfg.pProcessUserData = NULL;
    if (null_device) {
        cfg.noDevice = MA_TRUE;
        cfg.channels = 2;
        cfg.sampleRate = 48000;
    }
    r = ma_engine_init(&cfg, &g_engine);
    if (r != MA_SUCCESS) {
        return start_failed(ma_result_description(r));
    }
    if (!null_device) {
        ma_device* d = ma_engine_get_device(&g_engine);
        if (d && d->pContext && d->pContext->backend == ma_backend_null) {
            ma_engine_uninit(&g_engine);
            return start_failed("no sound output device");
        }
    }
    /* our Ogg backend goes in before any sound is loaded (the resource manager reads this on every decoder init) */
    if (g_engine.pResourceManager) {
        g_engine.pResourceManager->config.ppCustomDecodingBackendVTables = g_custom_backends;
        g_engine.pResourceManager->config.customDecodingBackendCount = 1;
        g_engine.pResourceManager->config.pCustomDecodingBackendUserData = NULL;
    }
    g_lim_ch = ma_engine_get_channels(&g_engine);
    if (g_lim_ch < 1) {
        g_lim_ch = 2;
    }
    g_lim_rel = (float)exp(-1.0 / ((double)ma_engine_get_sample_rate(&g_engine) * DHW_LIM_RELEASE_S));
    g_lim_gain = 1.0f;
    if (ma_sound_group_init(&g_engine, MA_SOUND_FLAG_NO_SPATIALIZATION, NULL, &g_music) == MA_SUCCESS) {
        g_music_ok = 1;
    }
    g_engine_ok = 1;
    g_null_device = null_device ? 1 : 0;
    {
        char dev[128] = "(none)";
        ma_device* d = ma_engine_get_device(&g_engine);
        if (d) {
            if (ma_device_get_name(d, ma_device_type_playback, dev, sizeof dev, NULL) != MA_SUCCESS) {
                strcpy(dev, "(unknown)");
            }
        }
        snprintf(g_info, sizeof g_info, "device=%s rate=%u channels=%u", dev, ma_engine_get_sample_rate(&g_engine),
                 ma_engine_get_channels(&g_engine));
        {
            char line[400];
            snprintf(line, sizeof line, "%s: %s", dhw_audio_version_string(), g_info);
            log_line(DHW_LOG_INFO, line);
        }
    }
    return 1;
}

int dhw_audio_init(int null_device) {
    int ok;
    ensure_lock();
    LOCK();
    ok = engine_up(null_device);
    if (!ok) {
        strcpy(g_last_error, g_err);
        log_error_once(g_err);
    }
    UNLOCK();
    return ok;
}

void dhw_audio_pump_stats(double* rms, double* peak, long long* first_nz, long long* last_nz) {
    *rms = g_st_rms;
    *peak = g_st_peak;
    *first_nz = g_st_first;
    *last_nz = g_st_last;
}

unsigned int dhw_audio_sample_rate(void) { return g_engine_ok ? ma_engine_get_sample_rate(&g_engine) : 0; }

unsigned long long dhw_audio_pump(unsigned int frames) {
    static float buf[2048 * 2];
    unsigned long long t = 0;
    if (!g_lock_ready) {
        return 0;
    }
    LOCK();
    if (g_engine_ok && g_null_device) {
        double sq = 0, total = 0;
        long long idx = 0;
        g_st_rms = g_st_peak = 0;
        g_st_first = g_st_last = -1;
        while (frames > 0) {
            ma_uint64 got = 0;
            unsigned int n = frames > 2048 ? 2048 : frames, i;
            ma_engine_read_pcm_frames(&g_engine, buf, n, &got);
            for (i = 0; i < n; i++, idx++) {
                float a = fabsf(buf[i * 2]) > fabsf(buf[i * 2 + 1]) ? fabsf(buf[i * 2]) : fabsf(buf[i * 2 + 1]);
                sq += (double)buf[i * 2] * buf[i * 2] + (double)buf[i * 2 + 1] * buf[i * 2 + 1];
                total += 2;
                if (a > g_st_peak) {
                    g_st_peak = a;
                }
                if (a > 1e-5f) {
                    if (g_st_first < 0) {
                        g_st_first = idx;
                    }
                    g_st_last = idx;
                }
            }
            frames -= n;
        }
        g_st_rms = total > 0 ? sqrt(sq / total) : 0;
        t = ma_engine_get_time_in_pcm_frames(&g_engine);
    }
    UNLOCK();
    return t;
}

/* ------------------------------------------------------------------------------------------------ voices (lock held) */

static int voice_index(const char* name) {
    int i;
    for (i = 0; i < g_nvoices; i++) {
        if (strcmp(g_voices[i]->name, name) == 0) {
            return i;
        }
    }
    return -1;
}

static Voice* voice_find(const char* name) {
    int i = voice_index(name);
    return i < 0 ? NULL : g_voices[i];
}

static void voice_free(Voice* v) {
    ma_sound_uninit(&v->snd);
    free(v);
}

static ma_uint64 secs_to_frames(double s) {
    if (s <= 0) {
        return 0;
    }
    return (ma_uint64)(s * (double)ma_engine_get_sample_rate(&g_engine) + 0.5);
}

static void voice_gain_now(Voice* v, float g) { ma_sound_set_fade_in_pcm_frames(&v->snd, g, g, 0); }

/* (Re)start from 0 at gain `vol`, fading in over `fade_in` seconds; start_at > 0 schedules it on that engine frame. */
static void voice_restart(Voice* v, float vol, double fade_in, ma_uint64 start_at) {
    ma_sound_stop(&v->snd);
    ma_sound_reset_start_time(&v->snd);
    ma_sound_reset_stop_time(&v->snd);
    ma_sound_seek_to_pcm_frame(&v->snd, 0);
    if (fade_in > 0) {
        ma_sound_set_fade_in_pcm_frames(&v->snd, 0, vol, secs_to_frames(fade_in));
    } else {
        voice_gain_now(v, vol);
    }
    v->start_at = start_at;
    if (start_at) {
        ma_sound_set_start_time_in_pcm_frames(&v->snd, start_at);
    }
    ma_sound_start(&v->snd);
}

static int voice_playing(Voice* v) {
    if (v->start_at && ma_engine_get_time_in_pcm_frames(&g_engine) < v->start_at) {
        return 1; /* scheduled */
    }
    return ma_sound_is_playing(&v->snd) && !ma_sound_at_end(&v->snd);
}

/* ---- streams (lock held for all of these) ---- */

enum { SV_DONE = 0, SV_SCHEDULED, SV_PLAYING };

static int stream_index(const char* name) {
    int i;
    for (i = 0; i < g_nstreams; i++) {
        if (strcmp(g_streams[i]->name, name) == 0) {
            return i;
        }
    }
    return -1;
}

static void sv_release(SVoice* sv) {
    if (sv->live) {
        ma_sound_uninit(&sv->snd); /* stops it and detaches the node ... */
        dmx_uninit(&sv->dmx);      /* ... then releases its decoder / stream pages */
        sv->live = 0;
    }
    sv->handle = 0; /* its old handle now reads "done" (handles are never reused) */
    sv->start = sv->stop = 0;
}

static void stream_free(Stream* st) {
    int i;
    for (i = 0; i < st->nv; i++) {
        sv_release(&st->v[i]);
    }
    free(st);
}

static void stream_remove(int idx) {
    stream_free(g_streams[idx]);
    g_streams[idx] = g_streams[--g_nstreams];
    g_streams[g_nstreams] = NULL;
}

static int sv_state(SVoice* sv, ma_uint64 now) {
    if (sv->handle == 0) {
        return SV_DONE;
    }
    if (sv->stop && now >= sv->stop) {
        return SV_DONE;
    }
    if (sv->start && now < sv->start) {
        return SV_SCHEDULED;
    }
    if (ma_sound_at_end(&sv->snd)) {
        return SV_DONE;
    }
    return SV_PLAYING;
}

static SVoice* sv_find(unsigned long long h, ma_uint64 now, int* state) {
    int i, j;
    for (i = 0; i < g_nstreams; i++) {
        for (j = 0; j < g_streams[i]->nv; j++) {
            if (g_streams[i]->v[j].handle == h) {
                *state = sv_state(&g_streams[i]->v[j], now);
                return &g_streams[i]->v[j];
            }
        }
    }
    return NULL;
}

static void sv_stop_now(SVoice* sv, ma_uint64 now) {
    if (sv->live) {
        ma_sound_stop(&sv->snd);
    }
    sv->stop = now ? now : 1;
}

static void streams_stop_all(void) {
    int i, j;
    ma_uint64 now = ma_engine_get_time_in_pcm_frames(&g_engine);
    for (i = 0; i < g_nstreams; i++) {
        for (j = 0; j < g_streams[i]->nv; j++) {
            if (g_streams[i]->v[j].handle) {
                sv_stop_now(&g_streams[i]->v[j], now);
            }
        }
    }
}

void dhw_audio_stop_all_now(void) {
    int i;
    if (!g_lock_ready) {
        return;
    }
    LOCK();
    if (g_engine_ok) {
        for (i = 0; i < g_nvoices; i++) {
            ma_sound_stop(&g_voices[i]->snd);
            g_voices[i]->start_at = 0;
        }
        streams_stop_all();
    }
    UNLOCK();
}

void dhw_audio_shutdown(void) {
    int i;
    dhw_capture_stop_now();
    if (!g_lock_ready) {
        return;
    }
    LOCK();
    for (i = 0; i < g_nvoices; i++) {
        voice_free(g_voices[i]);
        g_voices[i] = NULL;
    }
    g_nvoices = 0;
    while (g_nstreams > 0) {
        stream_remove(g_nstreams - 1);
    }
    if (g_engine_ok) {
        if (g_music_ok) {
            ma_sound_group_uninit(&g_music);
            g_music_ok = 0;
        }
        if (g_engine.pResourceManager) { /* the resource manager frees this pointer on uninit: it must not be our static */
            g_engine.pResourceManager->config.ppCustomDecodingBackendVTables = NULL;
            g_engine.pResourceManager->config.customDecodingBackendCount = 0;
        }
        ma_engine_uninit(&g_engine);
        g_engine_ok = 0;
    }
    UNLOCK();
}

/* ------------------------------------------------------------------------------------------------ Lua helpers */

static int fail(lua_State* L) {
    strcpy(g_last_error, g_err);
    log_error_once(g_err);
    lua_pushboolean(L, 0);
    lua_pushstring(L, g_err);
    return 2;
}

#define FAILF(L, ...)                                          \
    do {                                                       \
        snprintf(g_err, sizeof g_err, __VA_ARGS__);            \
        return fail(L);                                        \
    } while (0)

static int succeed(lua_State* L) {
    lua_pushboolean(L, 1);
    return 1;
}

/* idx must be a string */
static int get_str(lua_State* L, int idx, const char** out) {
    if (lua_type(L, idx) != LUA_TSTRING) {
        return 0;
    }
    *out = lua_tostring(L, idx);
    return 1;
}

/* optional number: none/nil -> def. Returns 0 when present but not a finite number. */
static int get_num(lua_State* L, int idx, double* out, double def) {
    int t = lua_type(L, idx);
    if (t == LUA_TNONE || t == LUA_TNIL) {
        *out = def;
        return 1;
    }
    if (t != LUA_TNUMBER) {
        return 0;
    }
    *out = (double)lua_tonumber(L, idx);
    return isfinite(*out) ? 1 : 0;
}

static float clamp01(double v) { return (float)(v < 0 ? 0 : (v > 1 ? 1 : v)); }
/* 1.2.1: voice / fade / group gains may amplify (the DMC5 stems and voice lines are quiet next to Wilds); the output
   limiter (dhw_limiter) keeps the mixed sum below its ceiling */
#define DHW_GAIN_MAX 4.0
static float clamp_gain(double v) { return (float)(v < 0 ? 0 : (v > DHW_GAIN_MAX ? DHW_GAIN_MAX : v)); }
/* 1.2.2: the music group's own cap. It carries volume x the track's makeup gain x its head room, up to x9.4 at volume 200;
 * at 4, 17 of the 21 tracks stopped getting louder before 200 (Bury the Light above 85). The limiter catches the sum. */
#define DHW_GROUP_GAIN_MAX 16.0
static float clamp_group(double v) { return (float)(v < 0 ? 0 : (v > DHW_GROUP_GAIN_MAX ? DHW_GROUP_GAIN_MAX : v)); }

static double clamp_secs(double s) { return s < 0 ? 0 : (s > 3600 ? 3600 : s); }

/* name checks: sets g_err on failure */
static int name_ok(const char* name) {
    size_t n = strlen(name);
    if (n == 0 || n >= DHW_NAME_MAX) {
        snprintf(g_err, sizeof g_err, "sound name must be 1..%d characters", DHW_NAME_MAX - 1);
        return 0;
    }
    return 1;
}

static Voice* need_voice(const char* name) {
    Voice* v;
    if (!name_ok(name)) {
        return NULL;
    }
    v = voice_find(name);
    if (!v) {
        if (stream_index(name) >= 0) {
            snprintf(g_err, sizeof g_err, "'%s' is a streamed sound: use play_at / stop_at", name);
        } else {
            snprintf(g_err, sizeof g_err, "unknown sound '%s' (not loaded)", name);
        }
    }
    return v;
}

/* ------------------------------------------------------------------------------------------------ Lua API */

static int l_load(lua_State* L) {
    const char *name, *path;
    int stream = 0, t3 = lua_type(L, 3);
    Voice* nv;
    wchar_t wpath[1024];
    ma_result r;
    int idx;
    if (!get_str(L, 1, &name) || !get_str(L, 2, &path)) {
        FAILF(L, "load(name, path [, stream]): name and path must be strings");
    }
    if (t3 == LUA_TBOOLEAN) {
        stream = lua_toboolean(L, 3);
    } else if (t3 != LUA_TNONE && t3 != LUA_TNIL) {
        FAILF(L, "load: stream must be a boolean");
    }
    if (MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, 1024) <= 0) {
        FAILF(L, "load: path is not valid UTF-8 or too long");
    }
    LOCK();
    if (!name_ok(name)) {
        UNLOCK();
        return fail(L);
    }
    if (!engine_up(g_null_device)) {
        UNLOCK();
        return fail(L);
    }
    idx = voice_index(name);
    if (idx < 0 && stream_index(name) >= 0) {
        stream_remove(stream_index(name)); /* names share one namespace: a plain load replaces a stream */
    }
    if (idx < 0 && g_nvoices >= DHW_MAX_VOICES) {
        UNLOCK();
        FAILF(L, "too many sounds loaded (max %d)", DHW_MAX_VOICES);
    }
    nv = (Voice*)calloc(1, sizeof(Voice));
    if (!nv) {
        UNLOCK();
        FAILF(L, "out of memory");
    }
    strcpy(nv->name, name);
    nv->stream = stream;
    r = ma_sound_init_from_file_w(&g_engine, wpath,
                                  MA_SOUND_FLAG_NO_SPATIALIZATION | (stream ? MA_SOUND_FLAG_STREAM : MA_SOUND_FLAG_DECODE),
                                  NULL, NULL, &nv->snd);
    if (r != MA_SUCCESS) {
        free(nv);
        snprintf(g_err, sizeof g_err, "cannot load '%s' from '%s': %s", name, path, ma_result_description(r));
        UNLOCK();
        return fail(L);
    }
    if (idx >= 0) {
        voice_free(g_voices[idx]);
        g_voices[idx] = nv;
    } else {
        g_voices[g_nvoices++] = nv;
    }
    UNLOCK();
    return succeed(L);
}

static int l_unload(lua_State* L) {
    const char* name;
    int idx;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "unload(name): name must be a string");
    }
    LOCK();
    idx = name_ok(name) ? voice_index(name) : -1;
    if (idx < 0 && name_ok(name) && stream_index(name) >= 0) {
        stream_remove(stream_index(name));
        UNLOCK();
        return succeed(L);
    }
    if (idx < 0) {
        if (name_ok(name)) {
            snprintf(g_err, sizeof g_err, "unknown sound '%s' (not loaded)", name);
        }
        UNLOCK();
        return fail(L);
    }
    voice_free(g_voices[idx]);
    g_voices[idx] = g_voices[--g_nvoices];
    g_voices[g_nvoices] = NULL;
    UNLOCK();
    return succeed(L);
}

static int l_play(lua_State* L) {
    const char* name;
    double vol, fade;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "play(name [, volume [, fade_in]]): name must be a string");
    }
    if (!get_num(L, 2, &vol, 1.0)) {
        FAILF(L, "play: volume must be a number");
    }
    if (!get_num(L, 3, &fade, 0.0)) {
        FAILF(L, "play: fade_in must be a number");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!g_engine_ok) {
        snprintf(g_err, sizeof g_err, "audio engine not available");
    }
    if (!v) {
        UNLOCK();
        return fail(L);
    }
    voice_restart(v, clamp01(vol), clamp_secs(fade), 0);
    UNLOCK();
    return succeed(L);
}

static int l_stop(lua_State* L) {
    const char* name;
    double fade;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "stop(name [, fade_out]): name must be a string");
    }
    if (!get_num(L, 2, &fade, 0.0)) {
        FAILF(L, "stop: fade_out must be a number");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    fade = clamp_secs(fade);
    v->start_at = 0;
    if (fade > 0 && voice_playing(v)) {
        ma_sound_stop_with_fade_in_pcm_frames(&v->snd, secs_to_frames(fade));
    } else {
        ma_sound_stop(&v->snd);
    }
    UNLOCK();
    return succeed(L);
}

static int l_stop_all(lua_State* L) {
    double fade;
    int i;
    if (!get_num(L, 1, &fade, 0.0)) {
        FAILF(L, "stop_all: fade_out must be a number");
    }
    fade = clamp_secs(fade);
    LOCK();
    if (g_engine_ok) {
        for (i = 0; i < g_nvoices; i++) {
            Voice* v = g_voices[i];
            v->start_at = 0;
            if (fade > 0 && voice_playing(v)) {
                ma_sound_stop_with_fade_in_pcm_frames(&v->snd, secs_to_frames(fade));
            } else {
                ma_sound_stop(&v->snd);
            }
        }
        streams_stop_all();
    }
    UNLOCK();
    return succeed(L);
}

static int l_set_volume(lua_State* L) {
    const char* name;
    double vol;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "set_volume(name, v): name must be a string");
    }
    if (lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &vol, 0)) {
        FAILF(L, "set_volume: v must be a number");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    voice_gain_now(v, clamp01(vol));
    UNLOCK();
    return succeed(L);
}

static int l_set_master_volume(lua_State* L) {
    double vol;
    if (lua_type(L, 1) != LUA_TNUMBER || !get_num(L, 1, &vol, 0)) {
        FAILF(L, "set_master_volume(v): v must be a number");
    }
    LOCK();
    if (!g_engine_ok) {
        UNLOCK();
        FAILF(L, "audio engine not available");
    }
    ma_engine_set_volume(&g_engine, clamp01(vol));
    UNLOCK();
    return succeed(L);
}

static int l_fade(lua_State* L) {
    const char* name;
    double to, secs;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "fade(name, to_volume, seconds): name must be a string");
    }
    if (lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &to, 0)) {
        FAILF(L, "fade: to_volume must be a number");
    }
    if (lua_type(L, 3) != LUA_TNUMBER || !get_num(L, 3, &secs, 0)) {
        FAILF(L, "fade: seconds must be a number");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    ma_sound_set_fade_in_pcm_frames(&v->snd, -1.0f, clamp01(to), secs_to_frames(clamp_secs(secs)));
    UNLOCK();
    return succeed(L);
}

static int l_is_playing(lua_State* L) {
    const char* name;
    int playing = 0;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "is_playing(name): name must be a string");
    }
    LOCK();
    if (g_engine_ok && name_ok(name)) {
        Voice* v = voice_find(name);
        playing = v ? voice_playing(v) : 0;
    }
    UNLOCK();
    lua_pushboolean(L, playing);
    return 1;
}

/* position / length / volume share one shape: a number for a loaded sound, else false + message */
enum { Q_POS, Q_LEN, Q_VOL };

static int query(lua_State* L, int what) {
    const char* name;
    double out = 0;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "name must be a string");
    }
    LOCK();
    if (what == Q_LEN && g_engine_ok) { /* 1.2.3: a streamed sound's length too (its probe already knows it) */
        int si = stream_index(name);
        if (si >= 0) {
            out = (double)g_streams[si]->length / (double)ma_engine_get_sample_rate(&g_engine);
            UNLOCK();
            lua_pushnumber(L, (lua_Number)out);
            return 1;
        }
    }
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    if (what == Q_POS) {
        float f = 0;
        ma_sound_get_cursor_in_seconds(&v->snd, &f);
        out = f;
    } else if (what == Q_LEN) {
        float f = 0;
        ma_sound_get_length_in_seconds(&v->snd, &f);
        out = f;
    } else {
        out = ma_sound_get_current_fade_volume(&v->snd);
    }
    UNLOCK();
    lua_pushnumber(L, (lua_Number)out);
    return 1;
}

static int l_position(lua_State* L) { return query(L, Q_POS); }
static int l_length(lua_State* L) { return query(L, Q_LEN); }
static int l_volume(lua_State* L) { return query(L, Q_VOL); }

static int l_seek(lua_State* L) {
    const char* name;
    double secs;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "seek(name, seconds): name must be a string");
    }
    if (lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &secs, 0) || secs < 0) {
        FAILF(L, "seek: seconds must be a number >= 0");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    ma_sound_seek_to_pcm_frame(&v->snd, secs_to_frames(secs));
    UNLOCK();
    return succeed(L);
}

static int l_set_looping(lua_State* L) {
    const char* name;
    Voice* v;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "set_looping(name, bool): name must be a string");
    }
    if (lua_type(L, 2) != LUA_TBOOLEAN) {
        FAILF(L, "set_looping: second argument must be a boolean");
    }
    LOCK();
    v = g_engine_ok ? need_voice(name) : NULL;
    if (!v) {
        UNLOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
        }
        return fail(L);
    }
    ma_sound_set_looping(&v->snd, lua_toboolean(L, 2) ? MA_TRUE : MA_FALSE);
    UNLOCK();
    return succeed(L);
}

/* play_synced({names}, volumes, fade_in): volumes = nil | number (all) | table (per index, default 1) */
static int l_play_synced(lua_State* L) {
    Voice* vs[64];
    float vols[64];
    int n, i, vt = lua_type(L, 2);
    double fade, allvol = 1.0;
    ma_uint64 at;
    if (lua_type(L, 1) != LUA_TTABLE) {
        FAILF(L, "play_synced({names}, volumes, fade_in): first argument must be a table of names");
    }
    n = (int)lua_rawlen(L, 1);
    if (n < 1 || n > 64) {
        FAILF(L, "play_synced: names table must hold 1..64 entries");
    }
    if (vt == LUA_TNUMBER) {
        if (!get_num(L, 2, &allvol, 1.0)) {
            FAILF(L, "play_synced: volumes must be a number or a table");
        }
    } else if (vt != LUA_TNONE && vt != LUA_TNIL && vt != LUA_TTABLE) {
        FAILF(L, "play_synced: volumes must be a number or a table");
    }
    if (!get_num(L, 3, &fade, 0.0)) {
        FAILF(L, "play_synced: fade_in must be a number");
    }
    /* read names and volumes first (rawgeti only: no metamethods, no errors), validate under the lock */
    {
        char names[64][DHW_NAME_MAX];
        for (i = 0; i < n; i++) {
            const char* s;
            lua_rawgeti(L, 1, i + 1);
            if (lua_type(L, -1) != LUA_TSTRING) {
                lua_pop(L, 1);
                FAILF(L, "play_synced: names[%d] is not a string", i + 1);
            }
            s = lua_tostring(L, -1);
            if (strlen(s) >= DHW_NAME_MAX) {
                lua_pop(L, 1);
                FAILF(L, "play_synced: names[%d] is too long", i + 1);
            }
            strcpy(names[i], s);
            lua_pop(L, 1);
            vols[i] = clamp01(allvol);
            if (vt == LUA_TTABLE) {
                lua_rawgeti(L, 2, i + 1);
                if (lua_type(L, -1) == LUA_TNUMBER) {
                    double d = (double)lua_tonumber(L, -1);
                    if (isfinite(d)) {
                        vols[i] = clamp01(d);
                    }
                } else if (lua_type(L, -1) != LUA_TNIL) {
                    lua_pop(L, 1);
                    FAILF(L, "play_synced: volumes[%d] is not a number", i + 1);
                }
                lua_pop(L, 1);
            }
        }
        LOCK();
        if (!g_engine_ok) {
            snprintf(g_err, sizeof g_err, "audio engine not available");
            UNLOCK();
            return fail(L);
        }
        for (i = 0; i < n; i++) {
            vs[i] = need_voice(names[i]);
            if (!vs[i]) {
                UNLOCK();
                return fail(L); /* nothing started: all-or-nothing */
            }
        }
    }
    /* all start on one engine frame, a little ahead of now so no voice is late */
    at = ma_engine_get_time_in_pcm_frames(&g_engine) + ma_engine_get_sample_rate(&g_engine) / 50;
    fade = clamp_secs(fade);
    for (i = 0; i < n; i++) {
        voice_restart(vs[i], vols[i], fade, at);
    }
    UNLOCK();
    return succeed(L);
}

/* ---- B4 additions (1.2.0): streamed sounds with sample-accurate scheduling ---- */

#define NEED_ENGINE_OR_FAIL(L)                                         \
    do {                                                               \
        if (!g_engine_ok && !engine_up(g_null_device)) {               \
            UNLOCK();                                                  \
            return fail(L);                                            \
        }                                                              \
    } while (0)

static ma_uint64 secs_to_abs_frames(double t) { return t <= 0 ? 0 : (ma_uint64)(t * (double)ma_engine_get_sample_rate(&g_engine) + 0.5); }

static int l_time(lua_State* L) {
    double t;
    LOCK();
    NEED_ENGINE_OR_FAIL(L);
    t = (double)ma_engine_get_time_in_pcm_frames(&g_engine) / (double)ma_engine_get_sample_rate(&g_engine);
    UNLOCK();
    lua_pushnumber(L, (lua_Number)t);
    return 1;
}

/* load_stream(name, path [, voices]) */
static int l_load_stream(lua_State* L) {
    const char *name, *path;
    double nvd;
    int nv, idx, sidx;
    wchar_t wpath[1024];
    Stream* st;
    if (!get_str(L, 1, &name) || !get_str(L, 2, &path)) {
        FAILF(L, "load_stream(name, path [, voices]): name and path must be strings");
    }
    if (!get_num(L, 3, &nvd, 2.0) || nvd < 1 || nvd > DHW_MAX_SVOICES || nvd != floor(nvd)) {
        FAILF(L, "load_stream: voices must be an integer 1..%d", DHW_MAX_SVOICES);
    }
    nv = (int)nvd;
    if (MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, 1024) <= 0) {
        FAILF(L, "load_stream: path is not valid UTF-8 or too long");
    }
    LOCK();
    if (!name_ok(name)) {
        UNLOCK();
        return fail(L);
    }
    NEED_ENGINE_OR_FAIL(L);
    if (!g_music_ok) {
        UNLOCK();
        FAILF(L, "music group is not available");
    }
    sidx = stream_index(name);
    idx = voice_index(name);
    if (sidx < 0 && g_nstreams >= DHW_MAX_STREAMS) {
        UNLOCK();
        FAILF(L, "too many streamed sounds loaded (max %d)", DHW_MAX_STREAMS);
    }
    st = (Stream*)calloc(1, sizeof(Stream));
    if (!st) {
        UNLOCK();
        FAILF(L, "out of memory");
    }
    strcpy(st->name, name);
    wcscpy(st->wpath, wpath);
    st->length = -1;
    st->nv = nv;
    /* Probe the file once, now, so a missing or undecodable file is reported here (and the length is known); the
     * voices themselves are opened per play_at, asynchronously. 1.2.2: a plain decoder with the resource manager's settings,
     * not a stream: opening a stream decodes about 2 s of audio, on the game's thread, only to throw it away. */
    {
        ma_decoder probe;
        ma_uint64 len = 0;
        ma_decoder_config dc = ma_decoder_config_init(ma_format_f32, 0, ma_engine_get_sample_rate(&g_engine));
        ma_result r;
        dc.ppCustomBackendVTables = g_custom_backends;
        dc.customBackendCount = 1;
        r = ma_decoder_init_file_w(wpath, &dc, &probe);
        if (r != MA_SUCCESS) {
            free(st);
            snprintf(g_err, sizeof g_err, "cannot stream '%s' from '%s': %s", name, path, ma_result_description(r));
            UNLOCK();
            return fail(L);
        }
        ma_decoder_get_length_in_pcm_frames(&probe, &len);
        st->length = (long long)len;
        ma_decoder_uninit(&probe);
    }
    if (idx >= 0) { /* a plain sound of that name is replaced */
        voice_free(g_voices[idx]);
        g_voices[idx] = g_voices[--g_nvoices];
        g_voices[g_nvoices] = NULL;
    }
    if (sidx >= 0) {
        stream_free(g_streams[sidx]);
        g_streams[sidx] = st;
    } else {
        g_streams[g_nstreams++] = st;
    }
    UNLOCK();
    return succeed(L);
}

/* length_frames(name) -> frames (integer, in engine sample-rate frames), for plain and streamed sounds */
static int l_length_frames(lua_State* L) {
    const char* name;
    ma_uint64 n = 0;
    ma_sound* snd = NULL;
    int known = 0;
    if (!get_str(L, 1, &name)) {
        FAILF(L, "length_frames(name): name must be a string");
    }
    LOCK();
    if (g_engine_ok && name_ok(name)) {
        Voice* v = voice_find(name);
        int si = stream_index(name);
        if (v) {
            snd = &v->snd;
        } else if (si >= 0) {
            n = (ma_uint64)g_streams[si]->length;
            known = 1;
        }
    }
    if (!snd && !known) {
        snprintf(g_err, sizeof g_err, "unknown sound '%s' (not loaded)", name);
        UNLOCK();
        return fail(L);
    }
    if (snd) {
        ma_sound_get_length_in_pcm_frames(snd, &n);
    }
    UNLOCK();
    lua_pushinteger(L, (lua_Integer)n);
    return 1;
}

/* play_at(name, t [, volume [, fade_in_s [, offset_s]]]) -> handle | nil, err */
static int l_play_at(lua_State* L) {
    const char* name;
    double t, vol, fade, offset;
    int si, i;
    Stream* st;
    SVoice* sv = NULL;
    ma_uint64 now, start, fadef;
    ma_result r;
    if (!get_str(L, 1, &name) || lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &t, 0)) {
        goto bad_args;
    }
    if (!get_num(L, 3, &vol, 1.0) || !get_num(L, 4, &fade, 0.0) || !get_num(L, 5, &offset, 0.0) || offset < 0) {
        goto bad_args;
    }
    LOCK();
    if (!name_ok(name)) {
        UNLOCK();
        goto fail_nil;
    }
    NEED_ENGINE_OR_FAIL(L);
    si = stream_index(name);
    if (si < 0) {
        snprintf(g_err, sizeof g_err, "unknown streamed sound '%s' (use load_stream)", name);
        UNLOCK();
        goto fail_nil;
    }
    st = g_streams[si];
    now = ma_engine_get_time_in_pcm_frames(&g_engine);
    /* free the finished voices of this stream (their decoders and page buffers), then pick a free slot */
    for (i = 0; i < st->nv; i++) {
        if (sv_state(&st->v[i], now) == SV_DONE) {
            sv_release(&st->v[i]);
            if (!sv) {
                sv = &st->v[i];
            }
        }
    }
    if (!sv) {
        snprintf(g_err, sizeof g_err, "no free voice");
        UNLOCK();
        goto fail_nil;
    }
    start = secs_to_abs_frames(t);
    if (start <= now) {
        start = 0;
    }
    fadef = secs_to_frames(clamp_secs(fade));
    /* A fresh ma_sound every time, opened asynchronously (the job thread opens the file and decodes the first pages while
     * Lua plans ahead). Re-using one ma_sound for several plays does not work with streams: miniaudio applies a seek on
     * the audio thread when the node first runs, and a seek on a stream that has already been read leaves it silent or
     * on stale pages (measured: 3rd reuse of a slot never played). Opening a stream sound is cheap with ASYNC. */
    r = dmx_init(&sv->dmx, st->wpath, 1);
    if (r == MA_SUCCESS) {
        r = ma_sound_init_from_data_source(&g_engine, &sv->dmx, MA_SOUND_FLAG_NO_SPATIALIZATION | MA_SOUND_FLAG_NO_PITCH,
                                           &g_music, &sv->snd);
        if (r != MA_SUCCESS) {
            dmx_uninit(&sv->dmx);
        }
    }
    if (r != MA_SUCCESS) {
        snprintf(g_err, sizeof g_err, "cannot open '%s': %s", name, ma_result_description(r));
        sv->handle = 0;
        UNLOCK();
        goto fail_nil;
    }
    sv->live = 1;
    if (offset > 0) {
        /* seek the data source ourselves, now, on this thread (ma_sound_seek_to_pcm_frame would defer it to the audio
         * thread's first read of the node, where a stream answers BUSY = silence until its job round trip is done) */
        ma_data_source_seek_to_pcm_frame(&sv->dmx, secs_to_frames(offset));
    }
    ma_sound_set_volume(&sv->snd, clamp01(vol));
    if (fadef > 0) {
        ma_sound_set_fade_start_in_pcm_frames(&sv->snd, 0, 1, fadef, start ? start : ~(ma_uint64)0);
    }
    sv->handle = g_next_handle++;
    sv->start = start;
    sv->stop = 0;
    if (start) {
        ma_sound_set_start_time_in_pcm_frames(&sv->snd, start);
    }
    ma_sound_start(&sv->snd);
    UNLOCK();
    lua_pushinteger(L, (lua_Integer)sv->handle);
    return 1;
bad_args:
    snprintf(g_err, sizeof g_err, "play_at(name, t [, volume [, fade_in [, offset]]]): bad arguments");
fail_nil:
    strcpy(g_last_error, g_err);
    log_error_once(g_err);
    lua_pushnil(L);
    lua_pushstring(L, g_err);
    return 2;
}

/* reads a handle argument; returns 0 when not a positive integer-valued number */
static int get_handle(lua_State* L, int idx, unsigned long long* h) {
    double d;
    if (lua_type(L, idx) != LUA_TNUMBER) {
        return 0;
    }
    d = (double)lua_tonumber(L, idx);
    if (!isfinite(d) || d < 1 || d != floor(d) || d > 9e15) {
        return 0;
    }
    *h = (unsigned long long)d;
    return 1;
}

static int bool_result(lua_State* L, int ok, const char* why) {
    if (!ok) {
        snprintf(g_err, sizeof g_err, "%s", why);
        strcpy(g_last_error, g_err);
    }
    lua_pushboolean(L, ok);
    return 1;
}

/* stop_at(handle, t [, fade_s]) */
static int l_stop_at(lua_State* L) {
    unsigned long long h;
    double t, fade;
    int state, ok = 0;
    SVoice* sv;
    if (!get_handle(L, 1, &h) || lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &t, 0) || !get_num(L, 3, &fade, 0.0)) {
        return bool_result(L, 0, "stop_at(handle, t [, fade_s]): bad arguments");
    }
    LOCK();
    if (g_engine_ok) {
        ma_uint64 now = ma_engine_get_time_in_pcm_frames(&g_engine);
        sv = sv_find(h, now, &state);
        if (sv && state != SV_DONE) {
            ma_uint64 stop = secs_to_abs_frames(t), ff = secs_to_frames(clamp_secs(fade));
            if (stop < now) {
                stop = now;
            }
            if (ff > stop - now) {
                ff = stop - now; /* the fade must end at t: shorten it if t is too close */
            }
            if (stop <= now) {
                sv_stop_now(sv, now);
            } else {
                ma_sound_set_stop_time_with_fade_in_pcm_frames(&sv->snd, stop, ff);
                sv->stop = stop;
            }
            ok = 1;
        }
    }
    UNLOCK();
    return bool_result(L, ok, "stop_at: voice is not active");
}

/* fade_at(handle, to_volume, secs, t) */
static int l_fade_at(lua_State* L) {
    unsigned long long h;
    double to, secs, t;
    int state, ok = 0;
    SVoice* sv;
    if (!get_handle(L, 1, &h) || lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &to, 0) || lua_type(L, 3) != LUA_TNUMBER ||
        !get_num(L, 3, &secs, 0) || !get_num(L, 4, &t, 0)) {
        return bool_result(L, 0, "fade_at(handle, to_volume, secs, t): bad arguments");
    }
    LOCK();
    if (g_engine_ok) {
        ma_uint64 now = ma_engine_get_time_in_pcm_frames(&g_engine);
        sv = sv_find(h, now, &state);
        if (sv && state != SV_DONE) {
            ma_uint64 at = secs_to_abs_frames(t);
            ma_sound_set_fade_start_in_pcm_frames(&sv->snd, -1.0f, clamp01(to), secs_to_frames(clamp_secs(secs)),
                                                  at > now ? at : ~(ma_uint64)0);
            ok = 1;
        }
    }
    UNLOCK();
    return bool_result(L, ok, "fade_at: voice is not active");
}

static int l_set_voice_volume(lua_State* L) {
    unsigned long long h;
    double v;
    int state, ok = 0;
    SVoice* sv;
    if (!get_handle(L, 1, &h) || lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &v, 0)) {
        return bool_result(L, 0, "set_voice_volume(handle, v): bad arguments");
    }
    LOCK();
    if (g_engine_ok) {
        sv = sv_find(h, ma_engine_get_time_in_pcm_frames(&g_engine), &state);
        if (sv && state != SV_DONE) {
            ma_sound_set_volume(&sv->snd, clamp01(v));
            ok = 1;
        }
    }
    UNLOCK();
    return bool_result(L, ok, "set_voice_volume: voice is not active");
}

static int l_voice_state(lua_State* L) {
    unsigned long long h;
    const char* res = "invalid";
    if (get_handle(L, 1, &h)) {
        LOCK();
        if (h < g_next_handle) {
            int state = SV_DONE;
            res = "done"; /* issued once and never reused: not found = finished (or its sound was unloaded) */
            if (g_engine_ok && sv_find(h, ma_engine_get_time_in_pcm_frames(&g_engine), &state)) {
                res = state == SV_SCHEDULED ? "scheduled" : (state == SV_PLAYING ? "playing" : "done");
            }
        }
        UNLOCK();
    }
    lua_pushstring(L, res);
    return 1;
}

static int l_set_group_volume(lua_State* L) {
    const char* g;
    double v;
    if (!get_str(L, 1, &g) || lua_type(L, 2) != LUA_TNUMBER || !get_num(L, 2, &v, 0)) {
        FAILF(L, "set_group_volume(group, v): bad arguments");
    }
    if (strcmp(g, "music") != 0) {
        FAILF(L, "set_group_volume: unknown group '%s' (only \"music\")", g);
    }
    LOCK();
    NEED_ENGINE_OR_FAIL(L);
    if (g_music_ok) {
        ma_sound_group_set_volume(&g_music, clamp_group(v));
    }
    UNLOCK();
    return succeed(L);
}

static int l_version(lua_State* L) {
    lua_pushstring(L, dhw_audio_version_string());
    return 1;
}

static int l_info(lua_State* L) {
    LOCK();
    lua_pushstring(L, g_info);
    UNLOCK();
    return 1;
}

static int l_last_error(lua_State* L) {
    LOCK();
    lua_pushstring(L, g_last_error);
    UNLOCK();
    return 1;
}

/* 1.2.1: limiter() -> lowest output-limiter gain since the last call (1.0 = never limited), and resets it */
static int l_limiter(lua_State* L) {
    float lo = g_lim_min;
    g_lim_min = 1.0f;
    lua_pushnumber(L, (lua_Number)lo);
    return 1;
}

/* 1.2.1: set_output_gain(g) -> true: amplifies everything this plugin plays, after mixing, before the limiter (0..4) */
static int l_set_output_gain(lua_State* L) {
    double v;
    if (lua_type(L, 1) != LUA_TNUMBER) {
        FAILF(L, "set_output_gain(g): g must be a number");
    }
    v = (double)lua_tonumber(L, 1);
    if (!isfinite(v)) {
        FAILF(L, "set_output_gain(g): g must be finite");
    }
    g_out_gain = clamp_gain(v);
    return succeed(L);
}

/* 1.2.3: list_files(dir) -> { name, ... } (UTF-8, files only, no subfolders, unsorted), or false + message when the folder
 * can't be read. For the player's own songs: REFramework's fs.glob goes through the ANSI code page, so one file name outside
 * it (Japanese on an English Windows) makes the whole call raise. Read-only; needs no audio engine. */
static int l_list_files(lua_State* L) {
    const char* dir;
    wchar_t wdir[1024];
    char name[MAX_PATH * 4];
    WIN32_FIND_DATAW fd;
    HANDLE h;
    int n;
    lua_Integer count = 0;
    if (!get_str(L, 1, &dir)) {
        FAILF(L, "list_files(dir): dir must be a string");
    }
    n = MultiByteToWideChar(CP_UTF8, 0, dir, -1, wdir, 1024 - 2);
    if (n <= 1) {
        FAILF(L, "list_files: the path is empty, not valid UTF-8 or too long");
    }
    n--; /* without the terminator */
    if (wdir[n - 1] != L'/' && wdir[n - 1] != L'\\') {
        wdir[n++] = L'\\';
    }
    wdir[n++] = L'*';
    wdir[n] = 0;
    h = FindFirstFileW(wdir, &fd);
    if (h == INVALID_HANDLE_VALUE) {
        FAILF(L, "list_files: can't read the folder (Windows error %lu)", (unsigned long)GetLastError());
    }
    lua_newtable(L);
    do {
        if (fd.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_HIDDEN)) {
            continue;
        }
        if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, fd.cFileName, -1, name, (int)sizeof name, NULL, NULL) <= 0) {
            continue; /* a broken name: it could not be opened again either */
        }
        lua_pushstring(L, name);
        lua_rawseti(L, -2, ++count);
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return 1;
}

static const luaL_Reg k_funcs[] = {
    { "list_files", l_list_files },
    { "limiter", l_limiter },
    { "set_output_gain", l_set_output_gain },
    { "load", l_load },
    { "unload", l_unload },
    { "play", l_play },
    { "stop", l_stop },
    { "stop_all", l_stop_all },
    { "set_volume", l_set_volume },
    { "set_master_volume", l_set_master_volume },
    { "fade", l_fade },
    { "is_playing", l_is_playing },
    { "position", l_position },
    { "length", l_length },
    { "volume", l_volume },
    { "seek", l_seek },
    { "set_looping", l_set_looping },
    { "play_synced", l_play_synced },
    { "time", l_time },
    { "load_stream", l_load_stream },
    { "length_frames", l_length_frames },
    { "play_at", l_play_at },
    { "stop_at", l_stop_at },
    { "fade_at", l_fade_at },
    { "set_voice_volume", l_set_voice_volume },
    { "voice_state", l_voice_state },
    { "set_group_volume", l_set_group_volume },
    { "version", l_version },
    { "info", l_info },
    { "last_error", l_last_error },
    { NULL, NULL },
};

int dhw_audio_register(lua_State* L) {
    const luaL_Reg* f;
    ensure_lock();
    lua_createtable(L, 0, 24);
    for (f = k_funcs; f->name; f++) {
        lua_pushcfunction(L, f->func);
        lua_setfield(L, -2, f->name);
    }
    dhw_capture_add_api(L);
    lua_setglobal(L, "dhw_audio");
    return 1;
}
