#include <stdint.h>

intptr_t count = 39;
intptr_t status = 0;
void update(void) { count++; status = 1; }
