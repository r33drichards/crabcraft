// QuickJS and libc refer to these four WASI calls even when executing a
// pure string-to-string compiler. No filesystem, environment or real clock
// is needed. Link these implementations into the Wasm itself.
#include <wasi/api.h>

__wasi_errno_t __wrap___wasi_clock_time_get(__wasi_clockid_t id,
        __wasi_timestamp_t precision, __wasi_timestamp_t *out) {
    *out = 0;
    return 0;
}

__wasi_errno_t __wrap___wasi_environ_sizes_get(__wasi_size_t *count, __wasi_size_t *length) {
    *count = *length = 0;
    return 0;
}

__wasi_errno_t __wrap___wasi_environ_get(uint8_t **env, uint8_t *buf) {
    return 0;
}

__wasi_errno_t __wrap___wasi_fd_close(__wasi_fd_t fd) {
    return __WASI_ERRNO_BADF;
}
