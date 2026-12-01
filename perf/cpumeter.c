// cpumeter: measure a process's CPU over a window, including reaped child processes.
//
//   cc -O2 -o perf/cpumeter perf/cpumeter.c
//   perf/cpumeter <pid> <seconds> [live-child-pid...]
//
// Children are only charged to the parent when they exit, so a long-running helper has to be passed explicitly:
// its own CPU over the window is reported as live_ms/s and included in total_ms/s. This only works for helpers
// the caller may inspect; setuid-root ones (top) are measured with ps in popup-bench.sh instead.
// Prints one line: self/children CPU in ms per second, idle wakeups per second,
// billed energy in mJ per second, and current/peak physical footprint in MB.
// `top`/`ps` miss the children column, which is where nettop/top/ps spawns land.

#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <unistd.h>

static double ticks_to_ms(uint64_t t) {
    static mach_timebase_info_data_t tb;
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (double)t * tb.numer / tb.denom / 1e6;
}

static int sample(pid_t pid, struct rusage_info_v4 *ri) {
    return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)ri);
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: %s <pid> <seconds>\n", argv[0]); return 2; }
    pid_t pid = atoi(argv[1]);
    double secs = atof(argv[2]);
    struct rusage_info_v4 a, b;
    int nlive = argc - 3;
    struct rusage_info_v4 la[16], lb[16];
    if (nlive > 16) nlive = 16;
    if (sample(pid, &a) != 0) { perror("proc_pid_rusage"); return 1; }
    for (int i = 0; i < nlive; i++) if (sample(atoi(argv[3 + i]), &la[i]) != 0) la[i].ri_user_time = (uint64_t)-1;
    usleep((useconds_t)(secs * 1e6));
    if (sample(pid, &b) != 0) { perror("proc_pid_rusage"); return 1; }
    double live_ms = 0;
    for (int i = 0; i < nlive; i++) {
        if (la[i].ri_user_time == (uint64_t)-1 || sample(atoi(argv[3 + i]), &lb[i]) != 0) continue;
        live_ms += ticks_to_ms((lb[i].ri_user_time - la[i].ri_user_time) + (lb[i].ri_system_time - la[i].ri_system_time));
    }

    double self_ms = ticks_to_ms((b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time));
    double child_ms = ticks_to_ms((b.ri_child_user_time - a.ri_child_user_time) + (b.ri_child_system_time - a.ri_child_system_time));
    double wakeups = (double)((b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) + (b.ri_interrupt_wkups - a.ri_interrupt_wkups));
    double energy_mj = (double)(b.ri_billed_energy - a.ri_billed_energy) / 1e6;

    printf("self_ms/s=%.2f child_ms/s=%.2f live_ms/s=%.2f total_ms/s=%.2f wakeups/s=%.1f energy_mJ/s=%.2f footprint_MB=%.1f peak_MB=%.1f\n",
           self_ms / secs, child_ms / secs, live_ms / secs, (self_ms + child_ms + live_ms) / secs, wakeups / secs, energy_mj / secs,
           b.ri_phys_footprint / 1048576.0, b.ri_lifetime_max_phys_footprint / 1048576.0);
    return 0;
}
