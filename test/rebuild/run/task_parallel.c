#include <stdint.h>
#include <stdatomic.h>
#include <unistd.h>

static _Atomic int mask;

int64_t task_overlap(int64_t side) {
    atomic_fetch_or(&mask, (int)side);
    for (int n = 0; n < 2000; ++n) {
        if (atomic_load(&mask) == 3) return 21;
        usleep(1000);
    }
    return 0;
}
