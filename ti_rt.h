#ifndef TI_RT_H
#define TI_RT_H

#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* ---------------------------------------------------------------------------
 * Titanium Native Runtime (ti_rt.h)
 * Lightweight C11 runtime: arena-tracked strings, Vec, file I/O, Result, clock
 * --------------------------------------------------------------------------- */

typedef struct {
    void **ptrs;
    size_t len;
    size_t cap;
} TiArena;

static TiArena g_ti_arena = {0};

static void *ti_alloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) {
        fprintf(stderr, "OutOfMemory: allocation failed\n");
        exit(1);
    }
    if (g_ti_arena.len == g_ti_arena.cap) {
        size_t ncap = g_ti_arena.cap ? g_ti_arena.cap * 2 : 32;
        void **np = (void **)realloc(g_ti_arena.ptrs, ncap * sizeof(void *));
        if (!np) exit(1);
        g_ti_arena.ptrs = np;
        g_ti_arena.cap = ncap;
    }
    g_ti_arena.ptrs[g_ti_arena.len++] = p;
    return p;
}

static void ti_arena_free(void) {
    for (size_t i = 0; i < g_ti_arena.len; i++) {
        free(g_ti_arena.ptrs[i]);
    }
    free(g_ti_arena.ptrs);
    g_ti_arena.ptrs = NULL;
    g_ti_arena.len = g_ti_arena.cap = 0;
}

#if defined(__GNUC__) || defined(__clang__)
#define TI_UNUSED __attribute__((unused))
#else
#define TI_UNUSED
#endif

/* --- Core helpers --- */
static TI_UNUSED double ti_clock_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static TI_UNUSED void ti_assert(bool cond, const char *msg, int line) {
    if (!cond) {
        fprintf(stderr, "AssertionError (line %d): %s\n", line, msg);
        ti_arena_free();
        exit(1);
    }
}

static TI_UNUSED const char *ti_env(const char *key, const char *fallback) {
    const char *v = getenv(key);
    return v ? v : fallback;
}

/* --- Strings --- */
static TI_UNUSED const char *ti_str_concat(const char *a, const char *b) {
    size_t la = strlen(a), lb = strlen(b);
    char *out = (char *)ti_alloc(la + lb + 1);
    memcpy(out, a, la);
    memcpy(out + la, b, lb + 1);
    return out;
}

/* --- Result types --- */
typedef struct {
    bool is_ok;
    int64_t ok;
    const char *err;
} TiRes_i64;

typedef struct {
    bool is_ok;
    const char *ok;
    const char *err;
} TiRes_str;

/* --- Dynamic array (Vec<int64_t>) --- */
typedef struct {
    int64_t *data;
    size_t len;
    size_t cap;
} TiVec_i64;

static TI_UNUSED TiVec_i64 ti_vec_i64_new(void) {
    TiVec_i64 v = {0};
    return v;
}

static TI_UNUSED void ti_vec_i64_push(TiVec_i64 *v, int64_t val) {
    if (v->len == v->cap) {
        v->cap = v->cap ? v->cap * 2 : 8;
        v->data = (int64_t *)realloc(v->data, v->cap * sizeof(int64_t));
        if (!v->data) exit(1);
    }
    v->data[v->len++] = val;
}

static TI_UNUSED int64_t ti_vec_i64_get(const TiVec_i64 *v, int64_t idx, int line) {
    if (idx < 0 || (size_t)idx >= v->len) {
        fprintf(stderr, "IndexError (line %d): index %" PRId64 " out of bounds (len=%zu)\n", line, idx, v->len);
        ti_arena_free();
        exit(1);
    }
    return v->data[idx];
}

/* --- File I/O --- */
static TI_UNUSED bool ti_fs_write(const char *path, const char *content) {
    FILE *f = fopen(path, "wb");
    if (!f) return false;
    size_t n = fwrite(content, 1, strlen(content), f);
    fclose(f);
    return n == strlen(content);
}

static TI_UNUSED const char *ti_fs_read(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return "";
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = (char *)ti_alloc((size_t)(sz > 0 ? sz : 0) + 1);
    size_t rn = sz > 0 ? fread(buf, 1, (size_t)sz, f) : 0;
    buf[rn] = '\0';
    fclose(f);
    return buf;
}

/* --- KeryDB IPC stub (connects standalone binaries to KeryDB daemon/bridge) --- */
static TI_UNUSED const char *ti_kerydb_ping(void) {
    return "kerydb:bridge-ready";
}

#endif /* TI_RT_H */
