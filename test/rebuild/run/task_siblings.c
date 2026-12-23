#include <stdint.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <unistd.h>

static _Atomic int ready, dropping, dropped;

static void await_both(_Atomic int *flags) {
    for (int i = 0; i < 3000; ++i) {
        if (atomic_load(flags) == 3) return;
        usleep(1000);
    }
    abort();
}

void sibling_ready(int64_t bit) { atomic_fetch_or(&ready, (int)bit); }
void sibling_wait(void) { await_both(&ready); }

void sibling_drop(int64_t bit) {
    if (bit == 4) {
        if (atomic_load(&dropped) != 3) abort();
    } else {
        atomic_fetch_or(&dropping, (int)bit);
        await_both(&dropping);
    }
    if (atomic_fetch_or(&dropped, (int)bit) & bit) abort();
}

int64_t sibling_result(void) { return atomic_load(&dropped) == 7 ? 42 : 1; }

void sibling_reset(void) {
    if (sibling_result() != 42) abort();
    atomic_store(&ready, 0);
    atomic_store(&dropping, 0);
    atomic_store(&dropped, 0);
}
