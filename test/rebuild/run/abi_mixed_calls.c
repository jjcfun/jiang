#include <stdint.h>

extern float jiang_sample(int8_t first, float second, uint16_t third, double fourth);

double round_trip(int8_t first, float second, uint16_t third, double fourth) {
    if (first != -100 || second != 3.0f || third != 59999 || fourth != -1.25) return 1;
    return jiang_sample(first - 1, second + 0.25f, third + 1, fourth - 0.25) + 0.25;
}
