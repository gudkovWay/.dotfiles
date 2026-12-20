#define _GNU_SOURCE
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static double mono_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void sleep_ms(long ms) {
    struct timespec ts = { ms / 1000, (ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

int main(void) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    signal(SIGPIPE, SIG_DFL);

    const char *xdg = getenv("XDG_RUNTIME_DIR");
    const char *his = getenv("HYPRLAND_INSTANCE_SIGNATURE");
    if (!xdg || !his) return 1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/hypr/%s/.socket.sock", xdg, his) >= (int)sizeof(addr.sun_path))
        return 1;

    char last[64] = "";
    double moved = 0.0;

    for (;;) {
        int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (fd < 0) {
            sleep_ms(1000);
            continue;
        }
        if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 &&
            send(fd, "cursorpos", 9, 0) == 9) {
            char buf[64];
            ssize_t n = recv(fd, buf, sizeof(buf) - 1, 0);
            close(fd);
            if (n > 0) {
                buf[n] = '\0';
                // Strip comma and trailing whitespace -> "x y"
                char out[64];
                size_t j = 0;
                for (ssize_t i = 0; i < n && j + 1 < sizeof(out); i++) {
                    if (buf[i] == ',' || buf[i] == '\r' || buf[i] == '\n') continue;
                    out[j++] = buf[i];
                }
                out[j] = '\0';
                if (j > 0 && strcmp(out, last) != 0) {
                    memcpy(last, out, j + 1);
                    moved = mono_now();
                    if (puts(out) == EOF || fflush(stdout) == EOF)
                        return 0;
                }
            }
        } else {
            close(fd);
            sleep_ms(1000);
            continue;
        }
        sleep_ms((mono_now() - moved < 0.5) ? 4 : 16);
    }
}
