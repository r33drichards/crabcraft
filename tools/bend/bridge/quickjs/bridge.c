// The build invokes bend_init once, then snapshots the runtime into memory.
// All memory referenced by ctx and compile_fn is owned by this module.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"

static JSContext *ctx;
static JSValue compile_fn;
static char *input;
static size_t capacity;
static uint32_t *reply;
static size_t limit = 65536;

__attribute__((export_name("bend_alloc")))
char *bend_alloc(size_t bytes) {
    if (bytes > (ctx ? limit : 8 * 1024 * 1024)) return NULL;
    if (!input || bytes > capacity) {
        char *grown = realloc(input, bytes + 1);
        if (!grown) return NULL;
        input = grown;
        capacity = bytes;
    }
    return input;
}

static uint32_t *respond(JSValue value) {
    if (JS_IsException(value)) {
        JSValue exception = JS_GetException(ctx);
        JSValue message = JS_ToString(ctx, exception);
        JS_FreeValue(ctx, exception);
        JSValue error = JS_NewObject(ctx);
        JS_SetPropertyStr(ctx, error, "error", message);
        value = JS_JSONStringify(ctx, error, JS_UNDEFINED, JS_UNDEFINED);
        JS_FreeValue(ctx, error);
    }
    size_t n;
    const char *s = JS_ToCStringLen(ctx, &n, value);
    if (s) {
        reply = malloc(4 + n);
        if (reply) {
            *reply = n;
            memcpy(reply + 1, s, n);
        }
        JS_FreeCString(ctx, s);
    }
    JS_FreeValue(ctx, value);
    return reply;
}

__attribute__((export_name("bend_init")))
uint32_t *bend_init(char *src, size_t n) {
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) __builtin_trap();
    JS_SetMaxStackSize(rt, 1536 * 1024);
    ctx = JS_NewContext(rt);
    if (!ctx) __builtin_trap();
    src[n] = 0;
    JSValue loaded = JS_Eval(ctx, src, n, "compiler.js", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(loaded)) return respond(loaded);
    JS_FreeValue(ctx, loaded);
    JSValue global = JS_GetGlobalObject(ctx);
    compile_fn = JS_GetPropertyStr(ctx, global, "compile");
    JSValue full = JS_GetPropertyStr(ctx, global, "fullCompiler");
    if (JS_IsBool(full) && JS_ToBool(ctx, full)) limit = 262144;
    JS_FreeValue(ctx, full);
    JS_FreeValue(ctx, global);
    if (!JS_IsFunction(ctx, compile_fn)) {
        return respond(JS_ThrowTypeError(ctx, "compiler.js must define globalThis.compile"));
    }
    // Avoid storing the source twice in the image (the freed input and bytecode).
    for (size_t i = 0; i < n; i++) ((volatile char *)input)[i] = 0;
    free(input);
    input = NULL;
    capacity = 0;
    JS_RunGC(rt);
    return NULL;
}

__attribute__((export_name("bend_compile")))
uint32_t *bend_compile(char *src, size_t n) {
    free(reply);
    reply = NULL;
    if (!src || src != input || n > capacity) return NULL;
    JSValue arg = JS_NewStringLen(ctx, src, n);
    if (JS_IsException(arg)) return respond(arg);
    JSValue result = JS_Call(ctx, compile_fn, JS_UNDEFINED, 1, &arg);
    JS_FreeValue(ctx, arg);
    return respond(result);
}
