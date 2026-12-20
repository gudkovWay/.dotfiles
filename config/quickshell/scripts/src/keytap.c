#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define MAX_KBD 32
#define MAX_HELD 32

static double mono_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static int is_enter(uint16_t c) { return c == 28 || c == 96; }
static int is_big(uint16_t c) { return c == 14 || c == 15 || c == 57 || c == 111; }
static int is_ctrl(uint16_t c) { return c == 29 || c == 97; }
static int is_mod(uint16_t c) { return c == 29 || c == 97 || c == 56 || c == 100 || c == 125 || c == 126; }

static int is_typing(uint16_t c) {
    if ((c >= 2 && c <= 13) || (c >= 16 && c <= 27) || (c >= 30 && c <= 41) ||
        (c >= 43 && c <= 53) || (c >= 71 && c <= 83))
        return 1;
    return c == 55 || c == 86 || c == 98 || is_enter(c) || is_big(c);
}

static int is_repeating(uint16_t c) {
    return is_typing(c) && !is_enter(c) && c != 15 && c != 111;
}

static char sound_for(uint16_t c) {
    return is_enter(c) ? 'e' : is_big(c) ? 'b' : 'k';
}

static int hypr_getoption_int(const char *opt, int fallback) {
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    const char *his = getenv("HYPRLAND_INSTANCE_SIGNATURE");
    if (!xdg || !his) return fallback;
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/hypr/%s/.socket.sock", xdg, his) >= (int)sizeof(addr.sun_path))
        return fallback;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return fallback;
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { close(fd); return fallback; }
    char cmd[128];
    int len = snprintf(cmd, sizeof(cmd), "j/getoption %s", opt);
    if (send(fd, cmd, (size_t)len, 0) != len) { close(fd); return fallback; }
    char buf[512];
    ssize_t n = recv(fd, buf, sizeof(buf) - 1, 0);
    close(fd);
    if (n <= 0) return fallback;
    buf[n] = '\0';
    const char *p = strstr(buf, "\"int\"");
    if (!p) return fallback;
    p = strchr(p, ':');
    if (!p) return fallback;
    return atoi(p + 1);
}

typedef struct {
    int fd;
    char path[64];
} KbdDev;

static KbdDev g_devs[MAX_KBD];
static int g_ndevs = 0;

typedef struct {
    int fd;
    uint16_t code;
} HeldMod;

static HeldMod g_mods[MAX_HELD];
static int g_nmods = 0;

static void add_mod(int fd, uint16_t code) {
    for (int i = 0; i < g_nmods; i++)
        if (g_mods[i].fd == fd && g_mods[i].code == code) return;
    if (g_nmods < MAX_HELD) {
        g_mods[g_nmods].fd = fd;
        g_mods[g_nmods].code = code;
        g_nmods++;
    }
}

static void rem_mod(int fd, uint16_t code) {
    for (int i = 0; i < g_nmods; i++) {
        if (g_mods[i].fd == fd && g_mods[i].code == code) {
            g_mods[i] = g_mods[--g_nmods];
            return;
        }
    }
}

static void clear_mods_fd(int fd) {
    int j = 0;
    for (int i = 0; i < g_nmods; i++)
        if (g_mods[i].fd != fd) g_mods[j++] = g_mods[i];
    g_nmods = j;
}

static int allows_sound(uint16_t code) {
    if (g_nmods == 0) return 1;
    if (code != 14) return 0; // Only Ctrl+Backspace
    for (int i = 0; i < g_nmods; i++)
        if (!is_ctrl(g_mods[i].code)) return 0;
    return 1;
}

static int has_key_bit(const char *hex_line, int bit) {
    // B: KEY= words listed high-to-low, each 64-bit on x86_64
    uint64_t words[32];
    int nw = 0;
    const char *p = hex_line;
    while (*p && nw < 32) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p || *p == '\n') break;
        char *end = NULL;
        unsigned long long v = strtoull(p, &end, 16);
        if (end == p) break;
        words[nw++] = (uint64_t)v;
        p = end;
    }
    int widx = bit / 64;
    int bidx = bit % 64;
    if (widx >= nw) return 0;
    return (words[nw - 1 - widx] >> bidx) & 1ULL;
}

static int dev_opened(const char *path) {
    for (int i = 0; i < g_ndevs; i++)
        if (strcmp(g_devs[i].path, path) == 0) return 1;
    return 0;
}

static void scan_keyboards(void) {
    FILE *f = fopen("/proc/bus/input/devices", "r");
    if (!f) return;
    char line[1024];
    char handlers[1024] = "";
    int has_q = 0, has_a = 0, has_space = 0;

    for (;;) {
        char *r = fgets(line, sizeof(line), f);
        int blank = (!r || line[0] == '\n' || line[0] == '\r');
        if (blank) {
            if (has_q && has_a && has_space && handlers[0]) {
                char *save = NULL;
                for (char *tok = strtok_r(handlers, " \t\r\n", &save); tok; tok = strtok_r(NULL, " \t\r\n", &save)) {
                    if (strncmp(tok, "event", 5) == 0 && g_ndevs < MAX_KBD) {
                        char path[64];
                        snprintf(path, sizeof(path), "/dev/input/%s", tok);
                        if (!dev_opened(path)) {
                            int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
                            if (fd >= 0) {
                                g_devs[g_ndevs].fd = fd;
                                snprintf(g_devs[g_ndevs].path, sizeof(g_devs[g_ndevs].path), "%s", path);
                                g_ndevs++;
                            }
                        }
                    }
                }
            }
            handlers[0] = '\0';
            has_q = has_a = has_space = 0;
            if (!r) break;
            continue;
        }
        if (strncmp(line, "H: Handlers=", 12) == 0) {
            snprintf(handlers, sizeof(handlers), "%s", line + 12);
        } else if (strncmp(line, "B: KEY=", 7) == 0) {
            has_q = has_key_bit(line + 7, 16);
            has_a = has_key_bit(line + 7, 30);
            has_space = has_key_bit(line + 7, 57);
        }
    }
    fclose(f);
}

int main(void) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    signal(SIGPIPE, SIG_DFL);

    int delay_ms = hypr_getoption_int("input:repeat_delay", 600);
    int rate = hypr_getoption_int("input:repeat_rate", 25);
    double repeat_delay = (delay_ms > 0 ? delay_ms : 0) / 1000.0;
    double repeat_interval = 0.0;
    if (rate > 0) {
        int step = (int)(rate * 0.08 + 0.5);
        if (step < 1) step = 1;
        repeat_interval = (double)step / (double)rate;
    }

    int rep_active = 0;
    int rep_fd = -1;
    uint16_t rep_code = 0;
    double next_repeat = 0.0;
    double last_scan = -10.0;

    for (;;) {
        double now = mono_now();
        if (now - last_scan > 5.0) {
            last_scan = now;
            scan_keyboards();
        }
        if (g_ndevs == 0) {
            struct timespec ts = {5, 0};
            nanosleep(&ts, NULL);
            continue;
        }

        struct pollfd pfds[MAX_KBD];
        for (int i = 0; i < g_ndevs; i++) {
            pfds[i].fd = g_devs[i].fd;
            pfds[i].events = POLLIN;
            pfds[i].revents = 0;
        }

        int timeout_ms = 5000;
        if (rep_active) {
            double rem = (next_repeat - now) * 1000.0;
            if (rem < 0.0) rem = 0.0;
            if (rem > 5000.0) rem = 5000.0;
            timeout_ms = (int)rem;
        }

        int pr = poll(pfds, (nfds_t)g_ndevs, timeout_ms);
        if (pr > 0) {
            for (int i = g_ndevs - 1; i >= 0; i--) {
                if (!(pfds[i].revents & (POLLIN | POLLERR | POLLHUP))) continue;
                struct input_event evs[64];
                ssize_t n = read(g_devs[i].fd, evs, sizeof(evs));
                if (n <= 0) {
                    if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                    int dead_fd = g_devs[i].fd;
                    close(dead_fd);
                    g_devs[i] = g_devs[--g_ndevs];
                    clear_mods_fd(dead_fd);
                    if (rep_active && rep_fd == dead_fd) rep_active = 0;
                    continue;
                }
                char out[128];
                int out_n = 0;
                size_t cnt = (size_t)n / sizeof(struct input_event);
                for (size_t k = 0; k < cnt; k++) {
                    if (evs[k].type != EV_KEY) continue;
                    uint16_t code = evs[k].code;
                    int32_t val = evs[k].value;
                    if (is_mod(code)) {
                        if (val) add_mod(g_devs[i].fd, code);
                        else rem_mod(g_devs[i].fd, code);
                    } else if (val == 0 && rep_active && rep_fd == g_devs[i].fd && rep_code == code) {
                        rep_active = 0;
                    } else if (val == 1 && is_typing(code)) {
                        int aud = allows_sound(code);
                        if (aud && out_n + 1 < (int)sizeof(out))
                            out[out_n++] = sound_for(code);
                        if (repeat_interval > 0.0 && is_repeating(code) && (aud || code == 14)) {
                            rep_active = 1;
                            rep_fd = g_devs[i].fd;
                            rep_code = code;
                            next_repeat = mono_now() + repeat_delay;
                        }
                    }
                }
                if (out_n > 0) {
                    out[out_n] = '\0';
                    if (puts(out) == EOF || fflush(stdout) == EOF) return 0;
                }
            }
        }

        now = mono_now();
        if (rep_active && now >= next_repeat) {
            if (allows_sound(rep_code)) {
                char ch = sound_for(rep_code);
                if (printf("%c\n", ch) < 0 || fflush(stdout) == EOF) return 0;
            }
            while (next_repeat <= now) next_repeat += repeat_interval;
        }
    }
}
