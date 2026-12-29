/* DevilHunterWildsAudio, part 2: loopback capture of THIS process's own audio (the game), analysed into 16 log-spaced
 * frequency bands for the HUD's rings. Windows 10 build 19041+ "process loopback" (ActivateAudioInterfaceAsync with
 * VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK, include-target-process-tree, target = our own PID).
 *
 * Design:
 *  - A dedicated thread (COM MTA) activates the client, initialises it for loopback + event callback, and reads packets.
 *    Nothing here touches the playback engine in dhw_audio.c: a failed capture step only sets the state to "failed: ...".
 *  - Analysis: mono mix -> 1024-sample ring -> every 512 new samples a Hann-windowed 1024-point FFT -> 16 bands from
 *    40 Hz to min(16 kHz, 0.45 * rate), max magnitude per band -> dB (60 dB range) -> divide by a slowly decaying peak
 *    (instant rise, ~6 s fall, floor so noise is not amplified) -> attack 30 ms / release 250 ms smoothing.
 *  - The result (16 floats + level) sits under a CRITICAL_SECTION; the Lua side copies it into the caller's table.
 *  - No logging from the capture thread (the host's log is only used from the Lua thread).
 * The analysis can also be fed synthetic audio (dhw_capture_test_feed) so the test harness covers it without a device. */
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <process.h>

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "dhw_audio.h"

#define N_FFT 1024
#define HOP 512
#define NB 16
#define FMIN_HZ 40.0
#define FMAX_HZ 16000.0

/* ------------------------------------------------------------------------------------------------ analysis */

typedef struct Analyzer {
    float ring[N_FFT];
    int pos, since;
    unsigned rate;
    int lo[NB], hi[NB], interp[NB];
    float frac[NB];
    float smooth[NB];
    float peak;
    float level_s, level_peak;
} Analyzer;

static CRITICAL_SECTION g_cs;
static int g_cs_ready = 0;
static Analyzer g_an;
static float g_win[N_FFT], g_cos[N_FFT / 2], g_sin[N_FFT / 2];
static int g_tab_ready = 0;
static float g_pub[NB];
static float g_pub_level = 0.0f;

static void cap_init_once(void) {
    if (!g_cs_ready) {
        InitializeCriticalSection(&g_cs);
        g_cs_ready = 1;
    }
    if (!g_tab_ready) {
        int i;
        const double two_pi = 6.283185307179586;
        for (i = 0; i < N_FFT; i++) {
            g_win[i] = (float)(0.5 - 0.5 * cos(two_pi * i / N_FFT));
        }
        for (i = 0; i < N_FFT / 2; i++) {
            g_cos[i] = (float)cos(two_pi * i / N_FFT);
            g_sin[i] = (float)sin(two_pi * i / N_FFT);
        }
        g_tab_ready = 1;
    }
}

static void an_set_rate(Analyzer* a, unsigned rate) {
    int b;
    double binhz, fmax;
    if (rate < 8000) {
        rate = 48000;
    }
    if (a->rate == rate) {
        return;
    }
    a->rate = rate;
    binhz = (double)rate / N_FFT;
    fmax = FMAX_HZ < 0.45 * rate ? FMAX_HZ : 0.45 * rate;
    for (b = 0; b < NB; b++) {
        double f0 = FMIN_HZ * pow(fmax / FMIN_HZ, (double)b / NB);
        double f1 = FMIN_HZ * pow(fmax / FMIN_HZ, (double)(b + 1) / NB);
        int lo = (int)ceil(f0 / binhz), hi = (int)floor(f1 / binhz);
        if (lo < 1) {
            lo = 1;
        }
        if (hi > N_FFT / 2 - 1) {
            hi = N_FFT / 2 - 1;
        }
        a->interp[b] = 0;
        if (hi < lo) { /* band narrower than one bin: interpolate at its centre */
            double pos = sqrt(f0 * f1) / binhz;
            int p = (int)floor(pos);
            if (p < 1) {
                p = 1;
            }
            if (p > N_FFT / 2 - 2) {
                p = N_FFT / 2 - 2;
            }
            a->interp[b] = 1;
            a->lo[b] = p;
            a->frac[b] = (float)(pos - p < 0 ? 0 : (pos - p > 1 ? 1 : pos - p));
        } else {
            a->lo[b] = lo;
            a->hi[b] = hi;
        }
    }
}

static void fft(float* re, float* im) {
    int i, j, len;
    for (i = 1, j = 0; i < N_FFT; i++) {
        int bit = N_FFT >> 1;
        for (; j & bit; bit >>= 1) {
            j ^= bit;
        }
        j ^= bit;
        if (i < j) {
            float t = re[i];
            re[i] = re[j];
            re[j] = t;
            t = im[i];
            im[i] = im[j];
            im[j] = t;
        }
    }
    for (len = 2; len <= N_FFT; len <<= 1) {
        int half = len >> 1, step = N_FFT / len;
        for (i = 0; i < N_FFT; i += len) {
            int k;
            for (k = 0; k < half; k++) {
                float wr = g_cos[k * step], wi = -g_sin[k * step];
                float xr = re[i + k + half], xi = im[i + k + half];
                float tr = xr * wr - xi * wi, ti = xr * wi + xi * wr;
                re[i + k + half] = re[i + k] - tr;
                im[i + k + half] = im[i + k] - ti;
                re[i + k] += tr;
                im[i + k] += ti;
            }
        }
    }
}

static float db_to_unit(float mag) { /* mag 1.0 = a full-scale sine; -60 dB and below = 0 */
    float v;
    if (mag < 1e-9f) {
        return 0.0f;
    }
    v = (20.0f * log10f(mag) + 60.0f) / 60.0f;
    return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v);
}

static void analyze(Analyzer* a) {
    static float re[N_FFT], im[N_FFT], mag[N_FFT / 2];
    float raw[NB], maxraw = 0.0f, sumsq = 0.0f, lvl, dt, dec, att, rel;
    int i, b;
    for (i = 0; i < N_FFT; i++) {
        float s = a->ring[(a->pos + i) & (N_FFT - 1)];
        sumsq += s * s;
        re[i] = s * g_win[i];
        im[i] = 0.0f;
    }
    fft(re, im);
    for (i = 0; i < N_FFT / 2; i++) {
        mag[i] = sqrtf(re[i] * re[i] + im[i] * im[i]) / (N_FFT / 4.0f);
    }
    for (b = 0; b < NB; b++) {
        float m;
        if (a->interp[b]) {
            m = mag[a->lo[b]] * (1.0f - a->frac[b]) + mag[a->lo[b] + 1] * a->frac[b];
        } else {
            int k;
            m = 0.0f;
            for (k = a->lo[b]; k <= a->hi[b]; k++) {
                if (mag[k] > m) {
                    m = mag[k];
                }
            }
        }
        raw[b] = db_to_unit(m);
        if (raw[b] > maxraw) {
            maxraw = raw[b];
        }
    }
    lvl = db_to_unit(sqrtf(sumsq / N_FFT) * 1.41421356f);

    dt = (float)HOP / (float)a->rate;
    dec = expf(-dt / 6.0f);
    att = 1.0f - expf(-dt / 0.030f);
    rel = 1.0f - expf(-dt / 0.250f);
    a->peak *= dec;
    if (a->peak < 0.25f) {
        a->peak = 0.25f;
    }
    if (maxraw > a->peak) {
        a->peak = maxraw;
    }
    a->level_peak *= dec;
    if (a->level_peak < 0.25f) {
        a->level_peak = 0.25f;
    }
    if (lvl > a->level_peak) {
        a->level_peak = lvl;
    }
    for (b = 0; b < NB; b++) {
        float v = raw[b] / a->peak;
        a->smooth[b] += (v - a->smooth[b]) * (v > a->smooth[b] ? att : rel);
        if (a->smooth[b] < 0.0f) {
            a->smooth[b] = 0.0f;
        } else if (a->smooth[b] > 1.0f) {
            a->smooth[b] = 1.0f;
        }
    }
    {
        float v = lvl / a->level_peak;
        a->level_s += (v - a->level_s) * (v > a->level_s ? att : rel);
        if (a->level_s < 0.0f) {
            a->level_s = 0.0f;
        } else if (a->level_s > 1.0f) {
            a->level_s = 1.0f;
        }
    }
    EnterCriticalSection(&g_cs);
    memcpy(g_pub, a->smooth, sizeof g_pub);
    g_pub_level = a->level_s;
    LeaveCriticalSection(&g_cs);
}

/* mono samples in; runs the analysis every HOP samples */
static void an_feed(Analyzer* a, const float* mono, unsigned n) {
    unsigned i;
    for (i = 0; i < n; i++) {
        a->ring[a->pos] = mono[i];
        a->pos = (a->pos + 1) & (N_FFT - 1);
        if (++a->since >= HOP) {
            a->since = 0;
            analyze(a);
        }
    }
}

static void an_reset(Analyzer* a, unsigned rate) {
    memset(a, 0, sizeof *a);
    a->peak = a->level_peak = 0.25f;
    an_set_rate(a, rate);
    EnterCriticalSection(&g_cs);
    memset(g_pub, 0, sizeof g_pub);
    g_pub_level = 0.0f;
    LeaveCriticalSection(&g_cs);
}

/* interleaved float frames -> mono chunks -> analyzer */
static void feed_interleaved_f32(const float* in, unsigned frames, unsigned ch) {
    float mono[1024];
    unsigned done = 0;
    if (ch == 0) {
        return;
    }
    while (done < frames) {
        unsigned n = frames - done > 1024 ? 1024 : frames - done, i, c;
        for (i = 0; i < n; i++) {
            float s = 0.0f;
            for (c = 0; c < ch; c++) {
                s += in[(size_t)(done + i) * ch + c];
            }
            mono[i] = s / (float)ch;
        }
        an_feed(&g_an, mono, n);
        done += n;
    }
}

static void feed_interleaved_s16(const short* in, unsigned frames, unsigned ch) {
    float mono[1024];
    unsigned done = 0;
    if (ch == 0) {
        return;
    }
    while (done < frames) {
        unsigned n = frames - done > 1024 ? 1024 : frames - done, i, c;
        for (i = 0; i < n; i++) {
            float s = 0.0f;
            for (c = 0; c < ch; c++) {
                s += (float)in[(size_t)(done + i) * ch + c];
            }
            mono[i] = s / (32768.0f * (float)ch);
        }
        an_feed(&g_an, mono, n);
        done += n;
    }
}

static void feed_zeros(unsigned frames) {
    float z[1024];
    memset(z, 0, sizeof z);
    while (frames > 0) {
        unsigned n = frames > 1024 ? 1024 : frames;
        an_feed(&g_an, z, n);
        frames -= n;
    }
}

/* ------------------------------------------------------------------------------------------------ test hooks */

static int g_force_fail = 0;

void dhw_capture_test_feed(const float* interleaved, unsigned frames, unsigned channels, unsigned rate) {
    cap_init_once();
    if (g_an.rate != rate) {
        an_reset(&g_an, rate);
    }
    feed_interleaved_f32(interleaved, frames, channels);
}

void dhw_capture_test_reset(void) {
    cap_init_once();
    an_reset(&g_an, 48000);
}

void dhw_capture_test_force_fail(int on) { g_force_fail = on; }

/* ------------------------------------------------------------------------------------------------ COM glue */

#define ACT_PROCESS_LOOPBACK 1
#define LOOPBACK_INCLUDE_TREE 0
typedef struct DhwActivationParams {
    int ActivationType;
    struct {
        DWORD TargetProcessId;
        int ProcessLoopbackMode;
    } ProcessLoopbackParams;
} DhwActivationParams;

static const GUID k_iid_unknown = { 0x00000000, 0x0000, 0x0000, { 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 } };
static const GUID k_iid_handler = { 0x41D949AB, 0x9862, 0x444A, { 0x80, 0xF6, 0xC2, 0x61, 0x33, 0x4D, 0xA5, 0xEB } };
static const GUID k_iid_agile = { 0x94ea2b94, 0xe9cc, 0x49e0, { 0xc0, 0xff, 0xee, 0x64, 0xca, 0x8f, 0x5b, 0x90 } };
static const GUID k_iid_audioclient = { 0x1CB9AD4C, 0xDBFA, 0x4c32, { 0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2 } };
static const GUID k_iid_captureclient = { 0xC8ADBD64, 0xE71E, 0x48a0, { 0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17 } };

typedef struct Handler {
    IActivateAudioInterfaceCompletionHandler iface; /* first member */
    LONG refs;
    HANDLE evt;
} Handler;

static HRESULT STDMETHODCALLTYPE h_qi(IActivateAudioInterfaceCompletionHandler* self, REFIID riid, void** out) {
    if (!out) {
        return E_POINTER;
    }
    if (memcmp(riid, &k_iid_unknown, sizeof(GUID)) == 0 || memcmp(riid, &k_iid_handler, sizeof(GUID)) == 0 ||
        memcmp(riid, &k_iid_agile, sizeof(GUID)) == 0) {
        InterlockedIncrement(&((Handler*)self)->refs);
        *out = self;
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE h_addref(IActivateAudioInterfaceCompletionHandler* self) {
    return (ULONG)InterlockedIncrement(&((Handler*)self)->refs);
}
static ULONG STDMETHODCALLTYPE h_release(IActivateAudioInterfaceCompletionHandler* self) {
    Handler* h = (Handler*)self;
    LONG n = InterlockedDecrement(&h->refs);
    if (n == 0) {
        CloseHandle(h->evt);
        HeapFree(GetProcessHeap(), 0, h);
    }
    return (ULONG)n;
}
static HRESULT STDMETHODCALLTYPE h_completed(IActivateAudioInterfaceCompletionHandler* self,
                                             IActivateAudioInterfaceAsyncOperation* op) {
    (void)op;
    SetEvent(((Handler*)self)->evt);
    return S_OK;
}
static IActivateAudioInterfaceCompletionHandlerVtbl g_h_vtbl = { h_qi, h_addref, h_release, h_completed };

typedef HRESULT(WINAPI* ActivateFn)(LPCWSTR, REFIID, PROPVARIANT*, IActivateAudioInterfaceCompletionHandler*,
                                    IActivateAudioInterfaceAsyncOperation**);

static HANDLE g_stop_evt = NULL; /* set = the capture thread must end */

/* One activation of a process-loopback IAudioClient. Fails with a message; never blocks longer than ~3 s, and (1.2.4) not
 * once the thread was told to stop. */
static int activate_client(IAudioClient** out, char* err, size_t errsz) {
    static ActivateFn fn = NULL;
    DhwActivationParams params;
    PROPVARIANT pv;
    Handler* h;
    IActivateAudioInterfaceAsyncOperation* op = NULL;
    HRESULT hr, act = E_FAIL;
    IUnknown* unk = NULL;
    HANDLE waits[2];
    DWORD w;
    *out = NULL;
    if (g_force_fail == 2) { /* test: Windows never answers */
        w = WaitForSingleObject(g_stop_evt, 3000);
        snprintf(err, errsz, w == WAIT_OBJECT_0 ? "stopped" : "activation timed out (forced by test)");
        return 0;
    }
    if (g_force_fail) {
        snprintf(err, errsz, "activation refused (forced by test)");
        return 0;
    }
    if (!fn) {
        HMODULE m = LoadLibraryExW(L"Mmdevapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (m) {
            fn = (ActivateFn)GetProcAddress(m, "ActivateAudioInterfaceAsync");
        }
        if (!fn) {
            snprintf(err, errsz, "process loopback capture is not available on this Windows (needs Windows 10 build 19041+)");
            return 0;
        }
    }
    h = (Handler*)HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(Handler));
    if (!h) {
        snprintf(err, errsz, "out of memory");
        return 0;
    }
    h->iface.lpVtbl = &g_h_vtbl;
    h->refs = 1;
    h->evt = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!h->evt) {
        HeapFree(GetProcessHeap(), 0, h);
        snprintf(err, errsz, "cannot create an event");
        return 0;
    }
    memset(&params, 0, sizeof params);
    params.ActivationType = ACT_PROCESS_LOOPBACK;
    params.ProcessLoopbackParams.TargetProcessId = GetCurrentProcessId();
    params.ProcessLoopbackParams.ProcessLoopbackMode = LOOPBACK_INCLUDE_TREE;
    memset(&pv, 0, sizeof pv);
    pv.vt = VT_BLOB;
    pv.blob.cbSize = sizeof params;
    pv.blob.pBlobData = (BYTE*)&params;
    hr = fn(L"VAD\\Process_Loopback", &k_iid_audioclient, &pv, &h->iface, &op);
    if (FAILED(hr) || !op) {
        snprintf(err, errsz, "ActivateAudioInterfaceAsync failed (0x%08X)", (unsigned)hr);
        h_release(&h->iface);
        return 0;
    }
    waits[0] = h->evt;
    waits[1] = g_stop_evt;
    w = WaitForMultipleObjects(2, waits, FALSE, 3000);
    if (w != WAIT_OBJECT_0) {
        snprintf(err, errsz, w == WAIT_OBJECT_0 + 1 ? "stopped" : "ActivateAudioInterfaceAsync timed out");
        IActivateAudioInterfaceAsyncOperation_Release(op);
        h_release(&h->iface);
        return 0;
    }
    hr = IActivateAudioInterfaceAsyncOperation_GetActivateResult(op, &act, &unk);
    IActivateAudioInterfaceAsyncOperation_Release(op);
    h_release(&h->iface);
    if (FAILED(hr) || FAILED(act) || !unk) {
        snprintf(err, errsz, "process loopback activation failed (0x%08X)", (unsigned)(FAILED(hr) ? hr : act));
        if (unk) {
            IUnknown_Release(unk);
        }
        return 0;
    }
    hr = IUnknown_QueryInterface(unk, &k_iid_audioclient, (void**)out);
    IUnknown_Release(unk);
    if (FAILED(hr) || !*out) {
        snprintf(err, errsz, "activated object is not an IAudioClient (0x%08X)", (unsigned)hr);
        *out = NULL;
        return 0;
    }
    return 1;
}

/* ------------------------------------------------------------------------------------------------ capture thread */

enum { ST_OFF = 0, ST_RUNNING = 1, ST_FAILED = 2, ST_STARTING = 3 };

static int g_state = ST_OFF;
static char g_err[256] = "";
static char g_fmt_desc[96] = "";
static HANDLE g_thread = NULL, g_ready_evt = NULL;
static volatile LONG g_thread_done = 1;

static void set_state(int st, const char* err) {
    EnterCriticalSection(&g_cs);
    g_state = st;
    snprintf(g_err, sizeof g_err, "%s", err ? err : "");
    LeaveCriticalSection(&g_cs);
}

static void thread_fail(const char* msg) {
    set_state(ST_FAILED, msg);
    SetEvent(g_ready_evt);
}

static unsigned __stdcall capture_thread(void* arg) {
    IAudioClient* ac = NULL;
    IAudioCaptureClient* cc = NULL;
    HANDLE evt = NULL, waits[2];
    WAVEFORMATEX fmt;
    char err[256] = "";
    int attempt, is_float = 0, ok = 0, fatal = 0;
    unsigned rate = 0, ch = 2;
    HRESULT hr;
    LARGE_INTEGER freq, last, now;
    (void)arg;
    hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (FAILED(hr) && hr != RPC_E_CHANGED_MODE) {
        char m[64];
        snprintf(m, sizeof m, "CoInitializeEx failed (0x%08X)", (unsigned)hr);
        thread_fail(m);
        InterlockedExchange(&g_thread_done, 1);
        return 0;
    }
    /* attempt 0: float32 48 kHz with the system's converter; attempt 1: 16-bit 44.1 kHz as in Microsoft's sample */
    for (attempt = 0; attempt < 3 && !ok; attempt++) {
        DWORD flags = AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
        char aerr[256] = "";
        memset(&fmt, 0, sizeof fmt);
        fmt.nChannels = 2;
        if (attempt == 0 || attempt == 2) {
            fmt.wFormatTag = WAVE_FORMAT_IEEE_FLOAT;
            fmt.nSamplesPerSec = 48000;
            fmt.wBitsPerSample = 32;
            if (attempt == 0) {
                flags |= AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
            }
        } else {
            fmt.wFormatTag = WAVE_FORMAT_PCM;
            fmt.nSamplesPerSec = 44100;
            fmt.wBitsPerSample = 16;
        }
        fmt.nBlockAlign = (WORD)(fmt.nChannels * fmt.wBitsPerSample / 8);
        fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
        if (!activate_client(&ac, aerr, sizeof aerr)) {
            snprintf(err, sizeof err, "%s", aerr);
            break; /* activation itself failed: another format will not help */
        }
        hr = IAudioClient_Initialize(ac, AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, &fmt, NULL);
        if (FAILED(hr)) {
            size_t used = strlen(err);
            snprintf(err + used, sizeof err - used, "%sInitialize(%s) failed 0x%08X", used ? "; " : "",
                     attempt == 0 ? "float32 48000 autoconvert" : (attempt == 1 ? "pcm16 44100" : "float32 48000"),
                     (unsigned)hr);
            IAudioClient_Release(ac);
            ac = NULL;
            continue;
        }
        is_float = attempt != 1;
        rate = fmt.nSamplesPerSec;
        ok = 1;
    }
    if (ok) {
        evt = CreateEventW(NULL, FALSE, FALSE, NULL);
        hr = evt ? IAudioClient_SetEventHandle(ac, evt) : E_FAIL;
        if (FAILED(hr)) {
            snprintf(err, sizeof err, "SetEventHandle failed (0x%08X)", (unsigned)hr);
            ok = 0;
        }
    }
    if (ok) {
        hr = IAudioClient_GetService(ac, &k_iid_captureclient, (void**)&cc);
        if (FAILED(hr) || !cc) {
            snprintf(err, sizeof err, "GetService(IAudioCaptureClient) failed (0x%08X)", (unsigned)hr);
            ok = 0;
        }
    }
    if (ok) {
        EnterCriticalSection(&g_cs);
        an_reset(&g_an, rate);
        snprintf(g_fmt_desc, sizeof g_fmt_desc, "%s %u Hz stereo", is_float ? "float32" : "pcm16", rate);
        LeaveCriticalSection(&g_cs);
        hr = IAudioClient_Start(ac);
        if (FAILED(hr)) {
            snprintf(err, sizeof err, "IAudioClient::Start failed (0x%08X)", (unsigned)hr);
            ok = 0;
        }
    }
    if (!ok) {
        if (cc) {
            IAudioCaptureClient_Release(cc);
        }
        if (ac) {
            IAudioClient_Release(ac);
        }
        if (evt) {
            CloseHandle(evt);
        }
        thread_fail(err[0] ? err : "capture setup failed");
        InterlockedExchange(&g_thread_done, 1);
        CoUninitialize();
        return 0;
    }
    set_state(ST_RUNNING, "");
    SetEvent(g_ready_evt);

    waits[0] = g_stop_evt;
    waits[1] = evt;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&last);
    for (;;) {
        DWORD w = WaitForMultipleObjects(2, waits, FALSE, 100);
        UINT32 pkt = 0;
        if (w == WAIT_OBJECT_0) {
            break;
        }
        QueryPerformanceCounter(&now);
        if (w == WAIT_TIMEOUT) {
            /* no packets (nothing is playing): the analysis still has to decay, so feed silence for the elapsed time */
            double secs = (double)(now.QuadPart - last.QuadPart) / (double)freq.QuadPart;
            if (secs > 0.5) {
                secs = 0.5;
            }
            feed_zeros((unsigned)(secs * rate));
        }
        last = now;
        while (SUCCEEDED(IAudioCaptureClient_GetNextPacketSize(cc, &pkt)) && pkt > 0) {
            BYTE* data = NULL;
            UINT32 frames = 0;
            DWORD fl = 0;
            hr = IAudioCaptureClient_GetBuffer(cc, &data, &frames, &fl, NULL, NULL);
            if (FAILED(hr)) {
                snprintf(err, sizeof err, "GetBuffer failed (0x%08X)", (unsigned)hr);
                fatal = 1;
                break;
            }
            if ((fl & AUDCLNT_BUFFERFLAGS_SILENT) || !data) {
                feed_zeros(frames);
            } else if (is_float) {
                feed_interleaved_f32((const float*)data, frames, ch);
            } else {
                feed_interleaved_s16((const short*)data, frames, ch);
            }
            IAudioCaptureClient_ReleaseBuffer(cc, frames);
        }
        if (fatal) {
            break;
        }
    }
    IAudioClient_Stop(ac);
    IAudioCaptureClient_Release(cc);
    IAudioClient_Release(ac);
    CloseHandle(evt);
    /* 1.2.2: told to stop = off. A start that took over 5 s was given up by capture_start, then this thread still said
     * "running" and left, so the HUD's rings stayed dead until Reset scripts. */
    set_state(fatal ? ST_FAILED : ST_OFF, fatal ? err : "");
    InterlockedExchange(&g_thread_done, 1);
    CoUninitialize();
    return 0;
}

/* ------------------------------------------------------------------------------------------------ control */

static void close_thread_handles(void) {
    if (g_thread) {
        CloseHandle(g_thread);
        g_thread = NULL;
    }
    if (g_stop_evt) {
        CloseHandle(g_stop_evt);
        g_stop_evt = NULL;
    }
    if (g_ready_evt) {
        CloseHandle(g_ready_evt);
        g_ready_evt = NULL;
    }
}

/* Makes the events and the thread; the caller has cleaned up the previous one. */
static int launch(char* err, size_t errsz, int state) {
    unsigned tid_dummy;
    g_stop_evt = CreateEventW(NULL, TRUE, FALSE, NULL);
    g_ready_evt = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!g_stop_evt || !g_ready_evt) {
        close_thread_handles();
        snprintf(err, errsz, "cannot create events");
        set_state(ST_FAILED, err);
        return 0;
    }
    set_state(state, "");
    InterlockedExchange(&g_thread_done, 0);
    g_thread = (HANDLE)_beginthreadex(NULL, 0, capture_thread, NULL, 0, &tid_dummy);
    if (!g_thread) {
        InterlockedExchange(&g_thread_done, 1);
        close_thread_handles();
        snprintf(err, errsz, "cannot start the capture thread");
        set_state(ST_FAILED, err);
        return 0;
    }
    return 1;
}

/* 1.2.4: starts the capture without waiting for it. Returns 1 when it runs or is on its way (the state goes "starting" ->
 * "running" or "failed: ..."), 0 + reason when it can't be started now. */
static int capture_begin(char* err, size_t errsz) {
    int st;
    cap_init_once();
    EnterCriticalSection(&g_cs);
    st = g_state;
    LeaveCriticalSection(&g_cs);
    if ((st == ST_RUNNING || st == ST_STARTING) && !g_thread_done) {
        return 1;
    }
    if (g_thread) {
        if (!g_thread_done && WaitForSingleObject(g_thread, 50) != WAIT_OBJECT_0) {
            SetEvent(g_stop_evt);
            snprintf(err, errsz, "the previous capture thread is still shutting down");
            return 0;
        }
        close_thread_handles();
    }
    return launch(err, errsz, ST_STARTING);
}

/* Returns 1 if running afterwards. On failure the state is "failed" and `err` holds the reason. Blocks up to 5 s. */
static int capture_start(char* err, size_t errsz) {
    int st;
    cap_init_once();
    EnterCriticalSection(&g_cs);
    st = g_state;
    LeaveCriticalSection(&g_cs);
    if (st == ST_RUNNING && !g_thread_done) {
        return 1;
    }
    /* clean up a finished thread (failed earlier, or died) before trying again */
    if (g_thread) {
        if (!g_thread_done) {
            SetEvent(g_stop_evt);
            if (WaitForSingleObject(g_thread, 3000) != WAIT_OBJECT_0) {
                snprintf(err, errsz, "the previous capture thread is still shutting down");
                set_state(ST_FAILED, err);
                return 0;
            }
        }
        close_thread_handles();
    }
    if (!launch(err, errsz, ST_OFF)) {
        return 0;
    }
    if (WaitForSingleObject(g_ready_evt, 5000) != WAIT_OBJECT_0) {
        SetEvent(g_stop_evt);
        snprintf(err, errsz, "capture did not start within 5 s");
        set_state(ST_FAILED, err);
        return 0;
    }
    EnterCriticalSection(&g_cs);
    st = g_state;
    snprintf(err, errsz, "%s", g_err);
    LeaveCriticalSection(&g_cs);
    return st == ST_RUNNING;
}

static void capture_stop(void) {
    if (!g_cs_ready) {
        return;
    }
    if (g_thread) {
        if (!g_thread_done) {
            SetEvent(g_stop_evt);
            if (WaitForSingleObject(g_thread, 3000) != WAIT_OBJECT_0) {
                return; /* leave it; it ends on its own, and a later start refuses until it has */
            }
        }
        close_thread_handles();
    }
    set_state(ST_OFF, "");
    EnterCriticalSection(&g_cs);
    an_reset(&g_an, g_an.rate ? g_an.rate : 48000);
    LeaveCriticalSection(&g_cs);
}

void dhw_capture_stop_now(void) { capture_stop(); }

/* ------------------------------------------------------------------------------------------------ Lua API */

static int l_capture_start(lua_State* L) {
    char err[256] = "";
    if (capture_start(err, sizeof err)) {
        char line[200];
        snprintf(line, sizeof line, "loopback capture running (%s)", g_fmt_desc);
        dhw_audio_log_msg(DHW_LOG_INFO, line);
        lua_pushboolean(L, 1);
        return 1;
    }
    {
        char line[300];
        snprintf(line, sizeof line, "loopback capture failed: %s", err);
        dhw_audio_log_msg(DHW_LOG_ERROR, line);
    }
    lua_pushboolean(L, 0);
    lua_pushstring(L, err);
    return 2;
}

static int l_capture_begin(lua_State* L) {
    char err[256] = "";
    if (capture_begin(err, sizeof err)) {
        lua_pushboolean(L, 1);
        return 1;
    }
    lua_pushboolean(L, 0);
    lua_pushstring(L, err);
    return 2;
}

static int l_capture_stop(lua_State* L) {
    (void)L;
    capture_stop();
    return 0;
}

static int l_capture_state(lua_State* L) {
    char buf[300];
    int st;
    cap_init_once();
    EnterCriticalSection(&g_cs);
    st = g_state;
    if (st == ST_RUNNING) {
        snprintf(buf, sizeof buf, "running");
    } else if (st == ST_STARTING) {
        snprintf(buf, sizeof buf, "starting");
    } else if (st == ST_FAILED) {
        snprintf(buf, sizeof buf, "failed: %s", g_err);
    } else {
        snprintf(buf, sizeof buf, "off");
    }
    LeaveCriticalSection(&g_cs);
    lua_pushstring(L, buf);
    return 1;
}

/* spectrum(out_table): fills out_table[1..16] with 0..1 and returns the overall level. No allocation once the table
 * has its 16 slots. A bad argument returns false, message (never a Lua error). */
static int l_spectrum(lua_State* L) {
    float v[NB], level;
    int i;
    if (lua_type(L, 1) != LUA_TTABLE) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "spectrum(out_table): out_table must be a table");
        return 2;
    }
    cap_init_once();
    EnterCriticalSection(&g_cs);
    memcpy(v, g_pub, sizeof v);
    level = g_pub_level;
    LeaveCriticalSection(&g_cs);
    for (i = 0; i < NB; i++) {
        lua_pushnumber(L, (lua_Number)v[i]);
        lua_rawseti(L, 1, i + 1);
    }
    lua_pushnumber(L, (lua_Number)level);
    return 1;
}

int dhw_capture_add_api(lua_State* L) {
    static const struct {
        const char* name;
        lua_CFunction fn;
    } fns[] = { { "capture_start", l_capture_start },
                { "capture_begin", l_capture_begin },
                { "capture_stop", l_capture_stop },
                { "capture_state", l_capture_state },
                { "spectrum", l_spectrum } };
    int i;
    cap_init_once();
    for (i = 0; i < 5; i++) {
        lua_pushcfunction(L, fns[i].fn);
        lua_setfield(L, -2, fns[i].name);
    }
    return 0;
}
