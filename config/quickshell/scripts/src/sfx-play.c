#define _GNU_SOURCE
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <pulse/error.h>
#include <pulse/simple.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define OUT_RATE 48000
#define CHUNK_FRAMES 256
#define MAX_VOICES 16
#define MAX_CACHE 96
#define IDLE_CLOSE_CHUNKS ((OUT_RATE * 3) / CHUNK_FRAMES)

typedef struct {
    char *path;
    float *samples;
    size_t len;
    uint64_t last_used;
} Sound;

typedef struct {
    int active;
    int audition;
    Sound *sound;
    size_t pos;
    float vol;
    uint64_t seq;
} Voice;

static pthread_mutex_t g_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_cv = PTHREAD_COND_INITIALIZER;
static Sound g_cache[MAX_CACHE];
static int g_cache_n = 0;
static Voice g_voices[MAX_VOICES];
static uint64_t g_seq = 0;
static int g_quit = 0;

static uint16_t rd16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int load_wav_mono_48k(const char *path, float **out_samples, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return -1; }
    long fsz = ftell(f);
    if (fsz < 44 || fsz > 16 * 1024 * 1024) { fclose(f); return -1; }
    rewind(f);
    uint8_t *buf = malloc((size_t)fsz);
    if (!buf) { fclose(f); return -1; }
    if (fread(buf, 1, (size_t)fsz, f) != (size_t)fsz) { free(buf); fclose(f); return -1; }
    fclose(f);

    if (memcmp(buf, "RIFF", 4) != 0 || memcmp(buf + 8, "WAVE", 4) != 0) { free(buf); return -1; }

    uint16_t audio_fmt = 0, channels = 0, bits = 0;
    uint32_t sample_rate = 0;
    const uint8_t *data_ptr = NULL;
    uint32_t data_sz = 0;

    size_t off = 12;
    while (off + 8 <= (size_t)fsz) {
        uint32_t csz = rd32(buf + off + 4);
        if (off + 8 + csz > (size_t)fsz) break;
        if (memcmp(buf + off, "fmt ", 4) == 0 && csz >= 16) {
            audio_fmt = rd16(buf + off + 8);
            channels = rd16(buf + off + 10);
            sample_rate = rd32(buf + off + 12);
            bits = rd16(buf + off + 22);
        } else if (memcmp(buf + off, "data", 4) == 0) {
            data_ptr = buf + off + 8;
            data_sz = csz;
        }
        off += 8 + csz + (csz & 1);
    }

    if (!data_ptr || channels == 0 || sample_rate == 0 || (audio_fmt != 1 && audio_fmt != 3)) {
        free(buf);
        return -1;
    }

    size_t bps = bits / 8;
    if (bps == 0) { free(buf); return -1; }
    size_t in_frames = data_sz / (bps * channels);
    if (in_frames == 0) { free(buf); return -1; }

    float *mono = malloc(in_frames * sizeof(float));
    if (!mono) { free(buf); return -1; }

    for (size_t i = 0; i < in_frames; i++) {
        float acc = 0.0f;
        for (uint16_t ch = 0; ch < channels; ch++) {
            const uint8_t *sp = data_ptr + (i * channels + ch) * bps;
            float v = 0.0f;
            if (audio_fmt == 1 && bits == 16) {
                int16_t s = (int16_t)rd16(sp);
                v = (float)s / 32768.0f;
            } else if (audio_fmt == 1 && bits == 8) {
                v = ((float)sp[0] - 128.0f) / 128.0f;
            } else if (audio_fmt == 3 && bits == 32) {
                memcpy(&v, sp, sizeof(float));
            }
            acc += v;
        }
        mono[i] = acc / (float)channels;
    }
    free(buf);

    if (sample_rate == OUT_RATE) {
        *out_samples = mono;
        *out_len = in_frames;
        return 0;
    }

    size_t dst_len = (size_t)((double)in_frames * (double)OUT_RATE / (double)sample_rate);
    if (dst_len == 0) dst_len = 1;
    float *resampled = malloc(dst_len * sizeof(float));
    if (!resampled) { free(mono); return -1; }

    double ratio = (double)sample_rate / (double)OUT_RATE;
    for (size_t i = 0; i < dst_len; i++) {
        double src = (double)i * ratio;
        size_t i0 = (size_t)src;
        if (i0 >= in_frames - 1) {
            resampled[i] = mono[in_frames - 1];
        } else {
            float frac = (float)(src - (double)i0);
            resampled[i] = mono[i0] * (1.0f - frac) + mono[i0 + 1] * frac;
        }
    }
    free(mono);
    *out_samples = resampled;
    *out_len = dst_len;
    return 0;
}

static Sound *cache_get_or_load_locked(const char *path) {
    for (int i = 0; i < g_cache_n; i++) {
        if (strcmp(g_cache[i].path, path) == 0) {
            g_cache[i].last_used = ++g_seq;
            return &g_cache[i];
        }
    }

    // Unlock while reading/decoding from disk
    pthread_mutex_unlock(&g_mu);
    float *samples = NULL;
    size_t len = 0;
    int rc = load_wav_mono_48k(path, &samples, &len);
    pthread_mutex_lock(&g_mu);
    if (rc != 0) return NULL;

    // Re-check in case another call added it
    for (int i = 0; i < g_cache_n; i++) {
        if (strcmp(g_cache[i].path, path) == 0) {
            free(samples);
            g_cache[i].last_used = ++g_seq;
            return &g_cache[i];
        }
    }

    int slot = -1;
    if (g_cache_n < MAX_CACHE) {
        slot = g_cache_n++;
    } else {
        // Evict LRU sound not currently referenced by an active voice
        uint64_t best_ts = UINT64_MAX;
        for (int i = 0; i < g_cache_n; i++) {
            int in_use = 0;
            for (int v = 0; v < MAX_VOICES; v++) {
                if (g_voices[v].active && g_voices[v].sound == &g_cache[i]) {
                    in_use = 1;
                    break;
                }
            }
            if (!in_use && g_cache[i].last_used < best_ts) {
                best_ts = g_cache[i].last_used;
                slot = i;
            }
        }
        if (slot < 0) {
            free(samples);
            return NULL;
        }
        free(g_cache[slot].path);
        free(g_cache[slot].samples);
    }

    g_cache[slot].path = strdup(path);
    g_cache[slot].samples = samples;
    g_cache[slot].len = len;
    g_cache[slot].last_used = ++g_seq;
    return &g_cache[slot];
}

static void trigger_voice(const char *path, float vol, int audition) {
    if (vol <= 0.0005f) return;
    if (vol > 2.0f) vol = 2.0f;

    pthread_mutex_lock(&g_mu);
    Sound *s = cache_get_or_load_locked(path);
    if (!s) {
        pthread_mutex_unlock(&g_mu);
        return;
    }

    int chosen = -1;
    if (audition) {
        chosen = 0;
    } else {
        // Restart same sound if already playing (matches QML SoundEffect stop()+play())
        for (int i = 1; i < MAX_VOICES; i++) {
            if (g_voices[i].active && g_voices[i].sound == s) {
                chosen = i;
                break;
            }
        }
        if (chosen < 0) {
            for (int i = 1; i < MAX_VOICES; i++) {
                if (!g_voices[i].active) {
                    chosen = i;
                    break;
                }
            }
        }
        if (chosen < 0) {
            uint64_t oldest = UINT64_MAX;
            for (int i = 1; i < MAX_VOICES; i++) {
                if (g_voices[i].seq < oldest) {
                    oldest = g_voices[i].seq;
                    chosen = i;
                }
            }
        }
    }

    g_voices[chosen].active = 1;
    g_voices[chosen].audition = audition;
    g_voices[chosen].sound = s;
    g_voices[chosen].pos = 0;
    g_voices[chosen].vol = vol;
    g_voices[chosen].seq = ++g_seq;
    pthread_cond_signal(&g_cv);
    pthread_mutex_unlock(&g_mu);
}

static void clear_cache(void) {
    pthread_mutex_lock(&g_mu);
    for (int v = 0; v < MAX_VOICES; v++) g_voices[v].active = 0;
    for (int i = 0; i < g_cache_n; i++) {
        free(g_cache[i].path);
        free(g_cache[i].samples);
    }
    g_cache_n = 0;
    pthread_mutex_unlock(&g_mu);
}

static int any_active_locked(void) {
    for (int i = 0; i < MAX_VOICES; i++) {
        if (g_voices[i].active) return 1;
    }
    return 0;
}

static void *audio_thread(void *arg) {
    (void)arg;
    static const pa_sample_spec ss = {
        .format = PA_SAMPLE_FLOAT32LE,
        .rate = OUT_RATE,
        .channels = 1,
    };
    static const pa_buffer_attr ba = {
        .maxlength = (uint32_t)-1,
        .tlength = CHUNK_FRAMES * sizeof(float) * 3,
        .prebuf = CHUNK_FRAMES * sizeof(float),
        .minreq = (uint32_t)-1,
        .fragsize = (uint32_t)-1,
    };

    pa_simple *pa = NULL;
    float mix[CHUNK_FRAMES];
    int idle_chunks = 0;

    for (;;) {
        pthread_mutex_lock(&g_mu);
        while (!g_quit && !pa && !any_active_locked()) {
            pthread_cond_wait(&g_cv, &g_mu);
        }
        if (g_quit) {
            pthread_mutex_unlock(&g_mu);
            break;
        }

        int active = 0;
        memset(mix, 0, sizeof(mix));
        for (int v = 0; v < MAX_VOICES; v++) {
            Voice *vc = &g_voices[v];
            if (!vc->active || !vc->sound) continue;
            active = 1;
            size_t avail = vc->sound->len - vc->pos;
            size_t n = avail < CHUNK_FRAMES ? avail : CHUNK_FRAMES;
            const float *src = vc->sound->samples + vc->pos;
            float vol = vc->vol;
            for (size_t i = 0; i < n; i++) mix[i] += src[i] * vol;
            vc->pos += n;
            if (vc->pos >= vc->sound->len) vc->active = 0;
        }
        pthread_mutex_unlock(&g_mu);

        if (active) {
            idle_chunks = 0;
            for (int i = 0; i < CHUNK_FRAMES; i++) {
                if (mix[i] > 1.0f) mix[i] = 1.0f;
                else if (mix[i] < -1.0f) mix[i] = -1.0f;
            }
            if (!pa) {
                int err = 0;
                pa = pa_simple_new(NULL, "quickshell-sfx", PA_STREAM_PLAYBACK, NULL,
                                   "UI Sounds", &ss, NULL, &ba, &err);
                if (!pa) {
                    struct timespec ts = {0, 100000000};
                    nanosleep(&ts, NULL);
                    continue;
                }
            }
        } else if (pa) {
            idle_chunks++;
            if (idle_chunks >= IDLE_CLOSE_CHUNKS) {
                int err = 0;
                pa_simple_drain(pa, &err);
                pa_simple_free(pa);
                pa = NULL;
                idle_chunks = 0;
                continue;
            }
        } else {
            continue;
        }

        int err = 0;
        if (pa_simple_write(pa, mix, sizeof(mix), &err) < 0) {
            pa_simple_free(pa);
            pa = NULL;
            idle_chunks = 0;
        }
    }

    if (pa) pa_simple_free(pa);
    return NULL;
}

static const char *strip_file_scheme(const char *s) {
    if (strncmp(s, "file://", 7) == 0) return s + 7;
    return s;
}

int main(void) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    signal(SIGPIPE, SIG_IGN);

    pthread_t th;
    if (pthread_create(&th, NULL, audio_thread, NULL) != 0) return 1;

    char line[4096];
    while (fgets(line, sizeof(line), stdin)) {
        size_t n = strlen(line);
        while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r')) line[--n] = '\0';
        if (n == 0) continue;

        if (strcmp(line, "clear") == 0) {
            clear_cache();
        } else if (strncmp(line, "preload ", 8) == 0) {
            const char *p = strip_file_scheme(line + 8);
            pthread_mutex_lock(&g_mu);
            cache_get_or_load_locked(p);
            pthread_mutex_unlock(&g_mu);
        } else if (strncmp(line, "play ", 5) == 0 || strncmp(line, "audition ", 9) == 0) {
            int aud = (line[0] == 'a');
            char *rest = line + (aud ? 9 : 5);
            char *sp = strchr(rest, ' ');
            if (!sp) continue;
            *sp = '\0';
            float vol = strtof(rest, NULL);
            const char *p = strip_file_scheme(sp + 1);
            trigger_voice(p, vol, aud);
        }
    }

    pthread_mutex_lock(&g_mu);
    g_quit = 1;
    pthread_cond_signal(&g_cv);
    pthread_mutex_unlock(&g_mu);
    pthread_join(th, NULL);
    clear_cache();
    return 0;
}
