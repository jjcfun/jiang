#include <stdint.h>

static intptr_t twice(intptr_t n) { return n * 2; }
intptr_t (*callback)(intptr_t) = twice;
