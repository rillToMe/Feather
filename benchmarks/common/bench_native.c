#include <stdint.h>
#include <stdlib.h>
#include <windows.h>

static LARGE_INTEGER bench_frequency;
static int bench_frequency_ready = 0;

int64_t bench_native_now_ns(void) {
    if (!bench_frequency_ready) {
        QueryPerformanceFrequency(&bench_frequency);
        bench_frequency_ready = 1;
    }
    LARGE_INTEGER counter;
    QueryPerformanceCounter(&counter);
    int64_t seconds = counter.QuadPart / bench_frequency.QuadPart;
    int64_t remainder = counter.QuadPart % bench_frequency.QuadPart;
    return seconds * 1000000000LL + (remainder * 1000000000LL) / bench_frequency.QuadPart;
}

static int compare_i64(const void *left, const void *right) {
    int64_t a = *(const int64_t *)left;
    int64_t b = *(const int64_t *)right;
    if (a < b) {
        return -1;
    }
    if (a > b) {
        return 1;
    }
    return 0;
}

void bench_native_sort_i64(int64_t *values, int64_t len) {
    if (values == NULL || len <= 1) {
        return;
    }
    qsort(values, (size_t)len, sizeof(int64_t), compare_i64);
}
