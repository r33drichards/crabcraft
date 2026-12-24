// Single-threaded Lean 4.34 runtime subset for the generated BendTT C.
// No parser, term operations or checking rules are implemented here.
#include <lean/lean.h>
#include <string.h>

typedef lean_object *Obj;
extern Obj l_Book_parse(Obj), l_Book_check(Obj), l_Book_of(Obj);
extern Obj l_Book_nil, l_ByteArray_empty;

#define REQUIRE(ok) do { if (!(ok)) __builtin_trap(); } while (0)

// A single request owns all of its objects. Dropping the final reference
// never reclaims space until the next request. Retaining child references
// can make Lean copy more often but never grants exclusive access early.
extern unsigned char __heap_base;
static uintptr_t cursor;
void *bendtt_arena(size_t n) {
    uintptr_t p = cursor;
    size_t end = __builtin_wasm_memory_size(0) * 65536;
    REQUIRE(p <= end && n <= end - p);
    cursor = (p + n + 7) & ~7u;
    return (void *)p;
}
Obj lean_alloc_object(size_t n) { return bendtt_arena(n); }
void lean_dec_ref_cold(Obj o) {}
void lean_free_object(Obj o) {}
void lean_inc_heartbeat(void) {}

// The generated code borrows these closed values. Keep the entire graph
// immutable. Don't populate process-wide caches with arena pointers.
static Obj persistent(Obj o) {
    if (lean_is_scalar(o) || !o->m_rc) return o;
    o->m_rc = 0;
    if (lean_is_ctor(o))
        for (unsigned i = 0; i < lean_ptr_other(o); i++) persistent(lean_ctor_get(o, i));
    else if (lean_is_array(o))
        for (size_t i = 0; i < lean_array_size(o); i++) persistent(lean_array_get_core(o, i));
    else REQUIRE(lean_is_string(o) || lean_is_sarray(o));
    return o;
}
Obj lean_obj_once_cold(Obj *loc, lean_once_cell_t *tok, Obj (*init)(void)) {
    return persistent(init());
}

// Only these saturated call shapes are reachable from Book.parse/check.
Obj lean_apply_1(Obj f, Obj x) {
    unsigned n = lean_closure_num_fixed(f);
    REQUIRE(lean_closure_arity(f) == n + 1 && n <= 1);
    void *fn = lean_to_closure(f)->m_fun;
    if (!n) return ((Obj (*)(Obj))fn)(x);
    Obj captured = lean_closure_get(f, 0);
    lean_inc(captured);
    return ((Obj (*)(Obj, Obj))fn)(captured, x);
}
Obj lean_apply_2(Obj f, Obj a, Obj b) {
    REQUIRE(lean_closure_arity(f) == 2 && !lean_closure_num_fixed(f));
    return ((Obj (*)(Obj, Obj))lean_to_closure(f)->m_fun)(a, b);
}
Obj lean_apply_5(Obj f, Obj a, Obj b, Obj c, Obj d, Obj e) {
    REQUIRE(lean_closure_arity(f) == 5 && !lean_closure_num_fixed(f));
    return ((Obj (*)(Obj, Obj, Obj, Obj, Obj))lean_to_closure(f)->m_fun)(a, b, c, d, e);
}

// Runtime arrays backing Lean's generated HashMap and checker scratch space.
Obj lean_mk_array(Obj count, Obj value) {
    size_t n = lean_unbox(count);
    Obj a = lean_alloc_array(n, n);
    for (size_t i = 0; i < n; i++) {
        lean_inc(value);
        lean_array_set_core(a, i, value);
    }
    return a;
}
Obj lean_copy_expand_array_nonlinear(Obj a, bool expand) {
    size_t n = lean_array_size(a);
    Obj r = lean_alloc_array(n, expand ? 2 * n + 1 : n);
    for (size_t i = 0; i < n; i++) {
        Obj x = lean_array_get_core(a, i);
        lean_inc(x);
        lean_array_set_core(r, i, x);
    }
    return r;
}
Obj lean_array_push(Obj a, Obj value) {
    size_t n = lean_array_size(a);
    if (!lean_is_exclusive(a) || n == lean_array_capacity(a))
        a = lean_copy_expand_array_nonlinear(a, true);
    lean_array_set_size(a, n + 1);
    lean_array_set_core(a, n, value);
    return a;
}
Obj lean_array_to_list(Obj a) {
    Obj tail = lean_box(0);
    for (size_t i = lean_array_size(a); i > 0; i--) {
        Obj x = lean_array_get_core(a, i - 1);
        lean_inc(x);
        Obj cons = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(cons, 0, x);
        lean_ctor_set(cons, 1, tail);
        tail = cons;
    }
    return tail;
}

// ByteArray.extract always copies into a new, empty destination.
Obj lean_byte_array_copy_slice(Obj src, Obj index, Obj dst, Obj off, Obj len, uint8_t exact) {
    REQUIRE(!lean_sarray_size(dst) && !lean_unbox(off) && exact);
    size_t pos = lean_unbox(index), n = lean_unbox(len), size = lean_sarray_size(src);
    REQUIRE(pos <= size && n <= size - pos);
    Obj out = lean_alloc_sarray(1, n, n);
    memcpy(lean_sarray_cptr(out), lean_sarray_cptr(src) + pos, n);
    return out;
}

static size_t characters(const uint8_t *src, size_t n) {
    size_t count = 0;
    for (size_t i = 0; i < n; count++) {
        uint8_t c = src[i++];
        if (c < 128) continue;
        unsigned extra = c < 224 ? 1 : c < 240 ? 2 : 3;
        if (c < 194 || c > 244 || n - i < extra) return SIZE_MAX;
        uint8_t d = src[i];
        if ((c == 224 && d < 160) || (c == 237 && d >= 160) ||
            (c == 240 && d < 144) || (c == 244 && d >= 144)) return SIZE_MAX;
        while (extra--) if ((src[i++] & 192) != 128) return SIZE_MAX;
    }
    return count;
}
static Obj string(const uint8_t *src, size_t n) {
    size_t count = characters(src, n);
    REQUIRE(count != SIZE_MAX);
    Obj s = lean_alloc_string(n + 1, n + 1, count);
    memcpy(lean_to_string(s)->m_data, src, n);
    lean_to_string(s)->m_data[n] = 0;
    return s;
}
uint8_t lean_string_validate_utf8(Obj a) {
    return characters(lean_sarray_cptr(a), lean_sarray_size(a)) != SIZE_MAX;
}
Obj lean_string_from_utf8_unchecked(Obj a) {
    return string(lean_sarray_cptr(a), lean_sarray_size(a));
}
Obj lean_string_to_utf8(Obj s) {
    size_t n = lean_string_size(s) - 1;
    Obj a = lean_alloc_sarray(1, n, n);
    memcpy(lean_sarray_cptr(a), lean_string_cstr(s), n);
    return a;
}
bool lean_string_eq_cold(Obj x, Obj y) {
    return !memcmp(lean_string_cstr(x), lean_string_cstr(y), lean_string_size(x));
}
uint64_t lean_string_hash(Obj s) {
    // Only bucket placement is observable here. Keys compare by exact bytes.
    uint32_t h = 2166136261u;
    for (size_t i = 0; i + 1 < lean_string_size(s); i++)
        h = (h ^ (uint8_t)lean_string_cstr(s)[i]) * 16777619u;
    return h;
}
Obj lean_string_append(Obj a, Obj b) {
    size_t n = lean_string_size(a) - 1, m = lean_string_size(b);
    Obj s = lean_alloc_string(n + m, n + m, lean_string_len(a) + lean_string_len(b));
    memcpy(lean_to_string(s)->m_data, lean_string_cstr(a), n);
    memcpy(lean_to_string(s)->m_data + n, lean_string_cstr(b), m);
    return s;
}
Obj l_Nat_reprFast(Obj value) {
    REQUIRE(lean_is_scalar(value));
    size_t n = lean_unbox(value), len = 0;
    uint8_t buf[10];
    do { buf[9 - len++] = '0' + (n % 10); n /= 10; } while (n);
    return string(buf + 10 - len, len);
}

// Lean's 31-bit scalar Nat covers the kernel fuel and ordinary indices.
// Propagate unsupported operations as a runtime trap, never a proof result.
void lean_internal_panic_overflow(void) { __builtin_trap(); }
void lean_internal_panic_out_of_memory(void) { __builtin_trap(); }
size_t lean_usize_of_big_nat(Obj a) { __builtin_trap(); }
Obj lean_big_usize_to_nat(size_t n) { __builtin_trap(); }
Obj lean_nat_overflow_mul(size_t a, size_t b) { __builtin_trap(); }
Obj lean_nat_big_mul(Obj a, Obj b) { __builtin_trap(); }
Obj lean_nat_big_div(Obj a, Obj b) { __builtin_trap(); }
Obj lean_nat_big_add(Obj a, Obj b) { __builtin_trap(); }
Obj lean_nat_big_sub(Obj a, Obj b) { __builtin_trap(); }
bool lean_nat_big_eq(Obj a, Obj b) { __builtin_trap(); }
bool lean_nat_big_le(Obj a, Obj b) { __builtin_trap(); }
bool lean_nat_big_lt(Obj a, Obj b) { __builtin_trap(); }

static uint8_t *input;
static size_t length;
static Obj message;

__attribute__((export_name("bendtt_alloc")))
uint8_t *bendtt_alloc(size_t n) {
    REQUIRE(n <= 256 * 1024);
    cursor = (uintptr_t)&__heap_base;
    length = n;
    message = NULL;
    return input = bendtt_arena(n);
}
__attribute__((export_name("bendtt_check")))
int bendtt_check(void) {
    REQUIRE(input);
    Obj text = string(input, length);
    input = NULL;
    // Only these two dynamic Lean globals are used by the linked projection.
    l_ByteArray_empty = persistent(lean_alloc_sarray(1, 0, 0));
    l_Book_nil = persistent(l_Book_of(lean_box(0)));
    Obj result = l_Book_parse(text);
    if (lean_obj_tag(result) == 1) result = l_Book_check(lean_ctor_get(result, 0));
    if (lean_obj_tag(result) == 1) return 1;
    REQUIRE(lean_obj_tag(result) == 0);
    message = lean_ctor_get(result, 0);
    REQUIRE(lean_is_string(message));
    return 0;
}
__attribute__((export_name("bendtt_error")))
const char *bendtt_error(void) { return message ? lean_string_cstr(message) : NULL; }
__attribute__((export_name("bendtt_error_len")))
size_t bendtt_error_len(void) { return message ? lean_string_size(message) - 1 : 0; }
