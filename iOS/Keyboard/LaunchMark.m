#import "LaunchMark.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

// The launch log's first line for this process (D71), written before iOS starts any opening. iOS sometimes kills a
// new keyboard process inside its own launch code, before any Vikey code runs (D70: "___nsx_pingHost:", 13 crash
// reports from 12 phones), and the phone keeps nothing the user can find. A process whose lines stop at this one
// died that way. Plain C, a few microseconds: nothing here may slow the launch (D64).

static double launchUptime = 0;

double VKLaunchUptime(void) { return launchUptime; }

void VKWriteLaunchLine(const char *path) {
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd < 0) return;
    time_t now = time(NULL);
    struct tm tm;
    localtime_r(&now, &tm);
    char ts[24];
    strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", &tm);
    char line[128];
    int n = snprintf(line, sizeof line, "%s S pid=%d boot=%.0fs\n", ts, getpid(), launchUptime);
    if (n > 0 && n < (int)sizeof line) write(fd, line, (size_t)n);
    close(fd);
}

__attribute__((constructor)) static void VKMarkLaunch(void) {
    struct timespec up;
    clock_gettime(CLOCK_MONOTONIC, &up);
    launchUptime = up.tv_sec + up.tv_nsec / 1e9;
    const char *home = getenv("HOME");   // the keyboard's own container: writable without Full Access
    if (!home) return;
    char path[1024];
    if (snprintf(path, sizeof path, "%s/Library/Caches/" VK_LAUNCH_FILE, home) >= (int)sizeof path) return;
    VKWriteLaunchLine(path);
}
