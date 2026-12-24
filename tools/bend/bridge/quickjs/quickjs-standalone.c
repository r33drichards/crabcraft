// The pinned QuickJS excludes the implementation of this helper for
// __EMSCRIPTEN__ but still calls it from JS_FreeRuntime.
#include "quickjs.c"
#ifndef CONFIG_ATOMICS
static void js_atomics_free_waiters(JSRuntime *rt) { (void)rt; }
#endif
