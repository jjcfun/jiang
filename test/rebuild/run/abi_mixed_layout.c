#include <stdint.h>

struct Sample { uint8_t tag; double measure; int16_t delta; };
struct Sample specimens[2] = {{254, 3.25, -300}, {7, -1.5, 500}};

intptr_t sample_size(void) { return sizeof(struct Sample); }
intptr_t sample_alignment(void) { return _Alignof(struct Sample); }
intptr_t check_samples(void) {
    return specimens[0].tag == 254 && specimens[0].measure == 3.25 && specimens[0].delta == -42 &&
           specimens[1].tag == 7 && specimens[1].measure == 42.5 && specimens[1].delta == 500 ? 42 : 1;
}
