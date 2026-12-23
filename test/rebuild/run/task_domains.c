#include <stdatomic.h>
#include <stdint.h>
#include <unistd.h>

static _Atomic int lanes[3];

int64_t probe_lane(int64_t group) {
    atomic_fetch_add(&lanes[group], 1);
    if (!group) {
        usleep(40000);
        return atomic_fetch_sub(&lanes[group], 1) == 1 ? 7 : 0;
    }
    for (int i = 0; i < 3000; ++i) {
        if (atomic_load(&lanes[group]) == 2) return 7;
        usleep(1000);
    }
    return 0;
}
