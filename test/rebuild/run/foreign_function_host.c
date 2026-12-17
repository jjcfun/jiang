#include <stdint.h>

extern intptr_t jiang_host_answer(intptr_t base);

intptr_t invoke_host(void) {
    return jiang_host_answer(40);
}
