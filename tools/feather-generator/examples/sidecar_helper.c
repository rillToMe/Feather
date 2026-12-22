#ifndef FEATHER_SIDECAR_TEST
#error FEATHER_SIDECAR_TEST must be defined by the sidecar build flags
#endif

#include <stdint.h>

int64_t feather_sidecar_value(void) {
    return 42;
}
