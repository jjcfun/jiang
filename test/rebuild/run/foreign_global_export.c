#include <stdint.h>

extern intptr_t jiang_count;
extern const intptr_t jiang_delta;

void increment(void) { jiang_count += jiang_delta; }
