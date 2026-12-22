#define _POSIX_C_SOURCE 200809L
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <ctype.h>
#include <dirent.h>
#include <sys/wait.h>
#include <unistd.h>
#if defined(__GNUC__) || defined(__clang__)
#define TI_UNUSED __attribute__((unused))
#else
#define TI_UNUSED
#endif
typedef struct { void **ptrs; size_t len, cap; } TiArena;
static TiArena g_ti_arena = {0};
static int g_ti_argc = 0; static char **g_ti_argv = NULL;
TI_UNUSED static void *ti_alloc(size_t n) {
    void *p = malloc(n ? n : 1);
    if (!p) { fprintf(stderr, "OutOfMemory\n"); exit(1); }
    if (g_ti_arena.len == g_ti_arena.cap) {
        size_t nc = g_ti_arena.cap ? g_ti_arena.cap * 2 : 32;
        void **np = (void **)realloc(g_ti_arena.ptrs, nc * sizeof(void *));
        if (!np) exit(1);
        g_ti_arena.ptrs = np; g_ti_arena.cap = nc;
    }
    g_ti_arena.ptrs[g_ti_arena.len++] = p; return p;
}
TI_UNUSED static void ti_arena_free(void) {
    for (size_t i = 0; i < g_ti_arena.len; i++) free(g_ti_arena.ptrs[i]);
    free(g_ti_arena.ptrs); g_ti_arena.ptrs = NULL; g_ti_arena.len = g_ti_arena.cap = 0;
}
TI_UNUSED static void ti_assert(bool c, const char *m) { if (!c) { fprintf(stderr, "AssertionError: %s\n", m); ti_arena_free(); exit(1); } }
TI_UNUSED static int64_t ti_args_len(void) { return (int64_t)g_ti_argc; }
TI_UNUSED static const char *ti_args_get(int64_t i) { return (i >= 0 && i < g_ti_argc) ? g_ti_argv[i] : ""; }
TI_UNUSED static int64_t ti_shell(const char *cmd) { return (int64_t)system(cmd ? cmd : ""); }
TI_UNUSED static const char *ti_str_concat(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    size_t la = strlen(a), lb = strlen(b);
    char *r = (char *)ti_alloc(la + lb + 1);
    memcpy(r, a, la); memcpy(r + la, b, lb + 1); return r;
}
TI_UNUSED static int64_t ti_char_at(const char *s, int64_t i) {
    if (!s || i < 0) return -1;
    size_t n = strlen(s); return ((size_t)i < n) ? (int64_t)(unsigned char)s[i] : -1;
}
TI_UNUSED static const char *ti_substr(const char *s, int64_t st, int64_t cnt) {
    if (!s || cnt <= 0) return "";
    size_t n = strlen(s); if (st < 0) st = 0; if ((size_t)st >= n) return "";
    size_t av = n - (size_t)st; size_t tk = ((size_t)cnt < av) ? (size_t)cnt : av;
    char *r = (char *)ti_alloc(tk + 1); memcpy(r, s + st, tk); r[tk] = '\0'; return r;
}
TI_UNUSED static const char *ti_chr(int64_t c) {
    char *r = (char *)ti_alloc(2); r[0] = (char)c; r[1] = '\0'; return r;
}
TI_UNUSED static const char *ti_int_to_str(int64_t v) {
    char *r = (char *)ti_alloc(32); snprintf(r, 32, "%" PRId64, v); return r;
}
typedef struct { int64_t *data; size_t len, cap; } TiVec_i64;
TI_UNUSED static TiVec_i64 ti_vec_i64_new(void) { TiVec_i64 v = {0}; return v; }
TI_UNUSED static void ti_vec_i64_push(TiVec_i64 *v, int64_t x) {
    if (v->len == v->cap) { size_t nc = v->cap ? v->cap * 2 : 8; int64_t *nd = (int64_t *)ti_alloc(nc * sizeof(int64_t)); if (v->data && v->len) memcpy(nd, v->data, v->len * sizeof(int64_t)); v->data = nd; v->cap = nc; }
    v->data[v->len++] = x;
}
TI_UNUSED static void ti_vec_i64_set(TiVec_i64 *v, int64_t i, int64_t x) {
    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, "IndexError\n"); ti_arena_free(); exit(1); }
    v->data[i] = x;
}
TI_UNUSED static int64_t ti_vec_i64_get(const TiVec_i64 *v, int64_t i) {
    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, "IndexError\n"); ti_arena_free(); exit(1); }
    return v->data[i];
}
typedef struct { const char **data; size_t len, cap; } TiSVec;
TI_UNUSED static TiSVec ti_svec_new(void) { TiSVec v = {0}; return v; }
TI_UNUSED static void ti_svec_push(TiSVec *v, const char *s) {
    if (v->len == v->cap) { size_t nc = v->cap ? v->cap * 2 : 16; const char **nd = (const char **)ti_alloc(nc * sizeof(const char *)); if (v->data && v->len) memcpy(nd, v->data, v->len * sizeof(const char *)); v->data = nd; v->cap = nc; }
    v->data[v->len++] = s ? s : "";
}
TI_UNUSED static void ti_svec_set(TiSVec *v, int64_t i, const char *s) {
    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, "IndexError\n"); ti_arena_free(); exit(1); } v->data[i] = s ? s : "";
}
TI_UNUSED static const char *ti_svec_get(const TiSVec *v, int64_t i) {
    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, "IndexError\n"); ti_arena_free(); exit(1); }
    return v->data[i];
}
TI_UNUSED static bool ti_fs_write(const char *p, const char *c) {
    FILE *f = fopen(p, "wb"); if (!f) return false;
    size_t n = fwrite(c, 1, strlen(c), f); fclose(f); return n == strlen(c);
}
TI_UNUSED static const char *ti_fs_read(const char *p) {
    FILE *f = fopen(p, "rb"); if (!f) return "";
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    char *b = (char *)ti_alloc((size_t)(sz > 0 ? sz : 0) + 1);
    size_t rn = sz > 0 ? fread(b, 1, (size_t)sz, f) : 0; b[rn] = '\0'; fclose(f); return b;
}
TI_UNUSED static const char *ti_kerydb_ipc(const char *cmd) {
    const char *sp = getenv("KERYDB_SOCK");
    if (!sp || !sp[0]) sp = "/tmp/kerydb.sock";
    int fd = socket(AF_UNIX, SOCK_STREAM, 0); if (fd < 0) return NULL;
    struct sockaddr_un a; memset(&a, 0, sizeof(a)); a.sun_family = AF_UNIX;
    strncpy(a.sun_path, sp, sizeof(a.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0) { close(fd); return NULL; }
    if (cmd && cmd[0]) { ssize_t w1 = write(fd, cmd, strlen(cmd)); (void)w1; }
    ssize_t w2 = write(fd, "\n", 1); (void)w2;
    size_t cap = 1024, ln = 0; char *buf = (char *)malloc(cap);
    for (;;) { if (ln + 256 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
        ssize_t n = read(fd, buf + ln, cap - ln - 1); if (n <= 0) break; ln += (size_t)n;
        if (ln > 0 && buf[ln - 1] == '\n') { ln--; break; } }
    close(fd); char *out = (char *)ti_alloc(ln + 1); memcpy(out, buf, ln); out[ln] = '\0'; free(buf); return out;
}
TI_UNUSED static const char *ti_kerydb_ping(void) { const char *r = ti_kerydb_ipc("PING"); return r ? r : "kerydb:offline"; }
TI_UNUSED static const char *ti_kerydb_send(const char *c) { const char *r = ti_kerydb_ipc(c); return r ? r : ""; }
TI_UNUSED static const char *ti_kerydb_sql(const char *q) { const char *r = ti_kerydb_ipc(ti_str_concat("SQL ", q)); return r ? r : ""; }
TI_UNUSED static const char *ti_kerydb_get(const char *k) { const char *r = ti_kerydb_ipc(ti_str_concat("GET ", k)); return r ? r : ""; }
TI_UNUSED static bool ti_kerydb_set(const char *k, const char *v) { const char *r = ti_kerydb_ipc(ti_str_concat(ti_str_concat("SET ", k), ti_str_concat(" ", v))); return r && strncmp(r, "OK", 2) == 0; }

typedef struct { bool is_ok; const char *ok; const char *err; } TiResult;
TI_UNUSED static TiResult ti_ok(const char *v) { TiResult r; r.is_ok = true; r.ok = v ? v : ""; r.err = ""; return r; }
TI_UNUSED static TiResult ti_err(const char *e) { TiResult r; r.is_ok = false; r.ok = ""; r.err = e ? e : ""; return r; }
TI_UNUSED static bool ti_is_ok(TiResult r) { return r.is_ok; }
TI_UNUSED static bool ti_is_err(TiResult r) { return !r.is_ok; }
TI_UNUSED static const char *ti_unwrap(TiResult r) { if (!r.is_ok) { fprintf(stderr, "PanicError: unwrap() on Err(%s)\n", r.err); ti_arena_free(); exit(1); } return r.ok; }
TI_UNUSED static const char *ti_unwrap_err(TiResult r) { if (r.is_ok) { fprintf(stderr, "PanicError: unwrap_err() on Ok(%s)\n", r.ok); ti_arena_free(); exit(1); } return r.err; }
TI_UNUSED static TiResult ti_fs_read_res(const char *p) { FILE *f = fopen(p, "rb"); if (!f) return ti_err(ti_str_concat("cannot open ", p)); fclose(f); return ti_ok(ti_fs_read(p)); }
TI_UNUSED static TiResult ti_kerydb_ping_res(void) { const char *r = ti_kerydb_ipc("PING"); return r ? ti_ok(r) : ti_err("kerydb:offline"); }
typedef struct { bool is_some; const char *val; } TiOption;
TI_UNUSED static TiOption ti_some(const char *v) { TiOption o; o.is_some = true; o.val = v ? v : ""; return o; }
TI_UNUSED static TiOption ti_none(void) { TiOption o; o.is_some = false; o.val = ""; return o; }
TI_UNUSED static bool ti_is_some(TiOption o) { return o.is_some; }
TI_UNUSED static bool ti_is_none(TiOption o) { return !o.is_some; }
TI_UNUSED static const char *ti_unwrap_opt(TiOption o) { if (!o.is_some) { fprintf(stderr, "PanicError: unwrap_opt() on None\n"); ti_arena_free(); exit(1); } return o.val; }
TI_UNUSED static const char *ti_unwrap_or(TiOption o, const char *fb) { return o.is_some ? o.val : (fb ? fb : ""); }
typedef struct { TiSVec keys; TiSVec vals; } TiMap;
TI_UNUSED static TiMap ti_map_new(void) { TiMap m; m.keys = ti_svec_new(); m.vals = ti_svec_new(); return m; }
TI_UNUSED static void ti_map_set(TiMap *m, const char *k, const char *v) {
    for (size_t i = 0; i < m->keys.len; i++) { if (strcmp(m->keys.data[i], k) == 0) { m->vals.data[i] = v ? v : ""; return; } }
    ti_svec_push(&m->keys, k ? k : ""); ti_svec_push(&m->vals, v ? v : "");
}
TI_UNUSED static const char *ti_map_get(TiMap m, const char *k) {
    for (size_t i = 0; i < m.keys.len; i++) { if (strcmp(m.keys.data[i], k) == 0) return m.vals.data[i]; }
    return "";
}
TI_UNUSED static bool ti_map_has(TiMap m, const char *k) {
    for (size_t i = 0; i < m.keys.len; i++) { if (strcmp(m.keys.data[i], k) == 0) return true; }
    return false;
}
TI_UNUSED static int64_t ti_map_len(TiMap m) { return (int64_t)m.keys.len; }
TI_UNUSED static int64_t ti_math_abs(int64_t x) { return x < 0 ? -x : x; }
TI_UNUSED static int64_t ti_math_min(int64_t a, int64_t b) { return a < b ? a : b; }
TI_UNUSED static int64_t ti_math_max(int64_t a, int64_t b) { return a > b ? a : b; }
TI_UNUSED static int64_t ti_math_clamp(int64_t x, int64_t lo, int64_t hi) { return x < lo ? lo : (x > hi ? hi : x); }
TI_UNUSED static const char *ti_str_trim(const char *s) {
    if (!s) return "";
    while (*s && isspace((unsigned char)*s)) s++;
    size_t n = strlen(s);
    while (n > 0 && isspace((unsigned char)s[n-1])) n--;
    char *r = (char *)ti_alloc(n + 1); memcpy(r, s, n); r[n] = '\0'; return r;
}
TI_UNUSED static const char *ti_str_upper(const char *s) {
    if (!s) return "";
    size_t n = strlen(s); char *r = (char *)ti_alloc(n + 1);
    for (size_t i = 0; i < n; i++) r[i] = (char)toupper((unsigned char)s[i]);
    r[n] = '\0'; return r;
}
TI_UNUSED static const char *ti_str_lower(const char *s) {
    if (!s) return "";
    size_t n = strlen(s); char *r = (char *)ti_alloc(n + 1);
    for (size_t i = 0; i < n; i++) r[i] = (char)tolower((unsigned char)s[i]);
    r[n] = '\0'; return r;
}
TI_UNUSED static bool ti_str_contains(const char *s, const char *sub) { return s && sub && strstr(s, sub) != NULL; }
TI_UNUSED static bool ti_str_starts_with(const char *s, const char *p) { return s && p && strncmp(s, p, strlen(p)) == 0; }
TI_UNUSED static bool ti_fs_exists(const char *p) { return p && access(p, F_OK) == 0; }
TI_UNUSED static bool ti_fs_append(const char *p, const char *c) { FILE *f = fopen(p, "ab"); if (!f) return false; size_t n = strlen(c ? c : ""); size_t w = fwrite(c ? c : "", 1, n, f); fclose(f); return w == n; }
TI_UNUSED static bool ti_fs_remove(const char *p) { return p && remove(p) == 0; }
TI_UNUSED static TiSVec ti_fs_list_dir(const char *p) {
    TiSVec out = ti_svec_new(); DIR *d = opendir(p ? p : "."); if (!d) return out;
    struct dirent *e; while ((e = readdir(d)) != NULL) { if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue; ti_svec_push(&out, e->d_name); }
    closedir(d); return out;
}
TI_UNUSED static const char *ti_cwd(void) { char buf[4096]; if (!getcwd(buf, sizeof(buf))) return ""; return ti_str_concat(buf, ""); }
TI_UNUSED static const char *ti_input_line(const char *prompt) {
    if (prompt && prompt[0]) { fputs(prompt, stdout); fflush(stdout); }
    char buf[8192]; if (!fgets(buf, sizeof(buf), stdin)) return "";
    size_t n = strlen(buf); while (n > 0 && (buf[n-1] == '\n' || buf[n-1] == '\r')) buf[--n] = '\0';
    return ti_str_concat(buf, "");
}
TI_UNUSED static const char *ti_env_get(const char *k, const char *fb) { const char *v = getenv(k); return v ? v : (fb ? fb : ""); }
TI_UNUSED static const char *ti_json_escape(const char *s) {
    if (!s) return "";
    size_t n = strlen(s); char *r = (char *)ti_alloc(n * 2 + 1); size_t j = 0;
    for (size_t i = 0; i < n; i++) { char c = s[i];
        if (c == '\"' || c == '\\') { r[j++] = '\\'; r[j++] = c; }
        else if (c == '\n') { r[j++] = '\\'; r[j++] = 'n'; }
        else if (c == '\r') { r[j++] = '\\'; r[j++] = 'r'; }
        else if (c == '\t') { r[j++] = '\\'; r[j++] = 't'; }
        else r[j++] = c; }
    r[j] = '\0'; return r;
}
TI_UNUSED static const char *ti_json_unescape(const char *s) {
    if (!s) return "";
    size_t n = strlen(s); char *r = (char *)ti_alloc(n + 1); size_t j = 0;
    for (size_t i = 0; i < n; i++) {
        if (s[i] == '\\' && i + 1 < n) { char nc = s[++i];
            if (nc == 'n') r[j++] = '\n';
            else if (nc == 'r') r[j++] = '\r';
            else if (nc == 't') r[j++] = '\t';
            else r[j++] = nc; }
        else r[j++] = s[i]; }
    r[j] = '\0'; return r;
}
TI_UNUSED static const char *ti_json_skip_ws(const char *p) { while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++; return p; }
TI_UNUSED static const char *ti_json_skip_val(const char *p) {
    p = ti_json_skip_ws(p);
    if (*p == '\"') { p++; while (*p && *p != '\"') { if (*p == '\\' && p[1]) p += 2; else p++; } return *p ? p + 1 : p; }
    if (*p == '{' || *p == '[') { char o = *p, cl = (o == '{') ? '}' : ']'; int d = 1; p++;
        while (*p && d > 0) { if (*p == '\"') { p++; while (*p && *p != '\"') { if (*p == '\\' && p[1]) p += 2; else p++; } if (*p) p++; }
            else { if (*p == o) d++; else if (*p == cl) d--; p++; } } return p; }
    while (*p && *p != ',' && *p != '}' && *p != ']' && *p != ' ' && *p != '\n' && *p != '\r') p++;
    return p;
}
TI_UNUSED static const char *ti_json_extract_here(const char *p) {
    p = ti_json_skip_ws(p);
    if (*p == '\"') { p++; const char *st = p; while (*p && *p != '\"') { if (*p == '\\' && p[1]) p += 2; else p++; }
        size_t ln = (size_t)(p - st); char *r = (char *)ti_alloc(ln + 1); memcpy(r, st, ln); r[ln] = '\0'; return ti_json_unescape(r); }
    const char *st = p; const char *en = ti_json_skip_val(p);
    size_t ln = (size_t)(en - st); char *r = (char *)ti_alloc(ln + 1); memcpy(r, st, ln); r[ln] = '\0'; return r;
}
TI_UNUSED static const char *ti_json_get(const char *json, const char *key) {
    if (!json || !key) return "";
    const char *pat = ti_str_concat(ti_str_concat("\"", key), "\"");
    const char *p = strstr(json, pat); if (!p) return "";
    p += strlen(pat); p = ti_json_skip_ws(p); if (*p == ':') p++;
    return ti_json_extract_here(p);
}
TI_UNUSED static const char *ti_json_get_path(const char *json, const char *path) {
    if (!json || !path) return "";
    const char *cur = ti_json_skip_ws(json);
    const char *pp = path;
    while (*pp) {
        const char *dot = strchr(pp, '.');
        size_t slen = dot ? (size_t)(dot - pp) : strlen(pp);
        char *seg = (char *)ti_alloc(slen + 1); memcpy(seg, pp, slen); seg[slen] = '\0';
        cur = ti_json_skip_ws(cur);
        if (*cur == '[') {
            long idx = strtol(seg, NULL, 10); cur++;
            for (long i = 0; i < idx; i++) { cur = ti_json_skip_val(cur); cur = ti_json_skip_ws(cur); if (*cur == ',') { cur++; } else { return ""; } }
            cur = ti_json_skip_ws(cur);
        } else if (*cur == '{') {
            cur++; int found = 0;
            while (*cur) { cur = ti_json_skip_ws(cur); if (*cur == '}') { break; } if (*cur == ',') { cur++; continue; }
                if (*cur != '\"') { break; } cur++; const char *ks = cur; while (*cur && *cur != '\"') { if (*cur == '\\' && cur[1]) cur += 2; else cur++; }
                size_t kl = (size_t)(cur - ks); if (*cur == '\"') cur++; cur = ti_json_skip_ws(cur); if (*cur == ':') cur++; cur = ti_json_skip_ws(cur);
                if (kl == slen && memcmp(ks, seg, slen) == 0) { found = 1; break; }
                cur = ti_json_skip_val(cur); }
            if (!found) return "";
        } else return "";
        if (!dot) return ti_json_extract_here(cur);
        pp = dot + 1;
    }
    return "";
}
TI_UNUSED static const char *ti_http_exec(const char *method, const char *url, const char *body, const char *auth) {
    const char *bf = "/tmp/ti_http_body.json";
    if (body) ti_fs_write(bf, body);
    int fds[2]; if (pipe(fds) != 0) return "";
    pid_t pid = fork();
    if (pid == 0) {
        close(fds[0]); dup2(fds[1], STDOUT_FILENO); close(fds[1]);
        char *argv[16]; int k = 0;
        argv[k++] = (char *)"curl"; argv[k++] = (char *)"-sS"; argv[k++] = (char *)"-L";
        argv[k++] = (char *)"-X"; argv[k++] = (char *)method;
        if (body) { argv[k++] = (char *)"-H"; argv[k++] = (char *)"Content-Type: application/json"; argv[k++] = (char *)"--data-binary"; argv[k++] = (char *)"@/tmp/ti_http_body.json"; }
        char *ah = NULL;
        if (auth && auth[0]) { ah = (char *)ti_str_concat("Authorization: Bearer ", auth); argv[k++] = (char *)"-H"; argv[k++] = ah; }
        argv[k++] = (char *)url; argv[k] = NULL;
        execvp("curl", argv); _exit(127);
    }
    close(fds[1]); size_t cap = 4096, len = 0; char *buf = (char *)malloc(cap);
    for (;;) { if (len + 1024 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
        ssize_t r = read(fds[0], buf + len, cap - len - 1); if (r <= 0) break; len += (size_t)r; }
    close(fds[0]); buf[len] = '\0'; int st = 0; waitpid(pid, &st, 0);
    if (body) remove(bf);
    char *res = (char *)ti_alloc(len + 1); memcpy(res, buf, len + 1); free(buf); return res;
}
TI_UNUSED static const char *ti_http_get(const char *url) { return ti_http_exec("GET", url, NULL, NULL); }
TI_UNUSED static const char *ti_http_post(const char *url, const char *body) { return ti_http_exec("POST", url, body, NULL); }
TI_UNUSED static const char *ti_http_post_bearer(const char *url, const char *body, const char *tok) { return ti_http_exec("POST", url, body, tok); }
TI_UNUSED static const char *ti_http_post_headers(const char *url, const char *body, const char *h1, const char *h2) {
    const char *bf = "/tmp/ti_http_body.json"; if (body) ti_fs_write(bf, body);
    int fds[2]; if (pipe(fds) != 0) return ""; pid_t pid = fork();
    if (pid == 0) { close(fds[0]); dup2(fds[1], STDOUT_FILENO); close(fds[1]);
        char *argv[20]; int k = 0;
        argv[k++] = (char *)"curl"; argv[k++] = (char *)"-sS"; argv[k++] = (char *)"-L";
        argv[k++] = (char *)"-X"; argv[k++] = (char *)"POST";
        argv[k++] = (char *)"-H"; argv[k++] = (char *)"Content-Type: application/json";
        if (h1 && h1[0]) { argv[k++] = (char *)"-H"; argv[k++] = (char *)h1; }
        if (h2 && h2[0]) { argv[k++] = (char *)"-H"; argv[k++] = (char *)h2; }
        if (body) { argv[k++] = (char *)"--data-binary"; argv[k++] = (char *)"@/tmp/ti_http_body.json"; }
        argv[k++] = (char *)url; argv[k] = NULL; execvp("curl", argv); _exit(127); }
    close(fds[1]); size_t cap = 4096, len = 0; char *buf = (char *)malloc(cap);
    for (;;) { if (len + 1024 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
        ssize_t r = read(fds[0], buf + len, cap - len - 1); if (r <= 0) break; len += (size_t)r; }
    close(fds[0]); buf[len] = '\0'; int st = 0; waitpid(pid, &st, 0); if (body) remove(bf);
    char *res = (char *)ti_alloc(len + 1); memcpy(res, buf, len + 1); free(buf); return res;
}
TI_UNUSED static int64_t ti_http_post_stream(const char *url, const char *body, const char *tok) {
    const char *bf = "/tmp/ti_http_stream.json"; ti_fs_write(bf, body ? body : "");
    int fds[2]; if (pipe(fds) != 0) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        close(fds[0]); dup2(fds[1], STDOUT_FILENO); close(fds[1]);
        char *argv[16]; int k = 0;
        argv[k++] = (char *)"curl"; argv[k++] = (char *)"-N"; argv[k++] = (char *)"-sS"; argv[k++] = (char *)"-L";
        argv[k++] = (char *)"-X"; argv[k++] = (char *)"POST";
        argv[k++] = (char *)"-H"; argv[k++] = (char *)"Content-Type: application/json";
        argv[k++] = (char *)"--data-binary"; argv[k++] = (char *)"@/tmp/ti_http_stream.json";
        if (tok && tok[0]) { argv[k++] = (char *)"-H"; argv[k++] = (char *)ti_str_concat("Authorization: Bearer ", tok); }
        argv[k++] = (char *)url; argv[k] = NULL;
        execvp("curl", argv); _exit(127);
    }
    close(fds[1]); FILE *fp = fdopen(fds[0], "r");
    if (fp) { char line[8192]; while (fgets(line, sizeof(line), fp)) {
        if (strncmp(line, "data: ", 6) == 0) { const char *pl = line + 6;
            if (strncmp(pl, "[DONE]", 6) == 0) break;
            const char *tok_s = ti_json_get_path(pl, "choices.0.delta.content");
            if (tok_s && tok_s[0]) { fputs(tok_s, stdout); fflush(stdout); } }
        else { fputs(line, stdout); fflush(stdout); } }
        fclose(fp); } else close(fds[0]);
    fputs("\n", stdout); fflush(stdout);
    int st = 0; waitpid(pid, &st, 0); remove(bf);
    return WIFEXITED(st) ? (int64_t)WEXITSTATUS(st) : -1;
}
TI_UNUSED static int64_t ti_gcc_build(const char *src_c, const char *out_exe) {
    pid_t pid = fork();
    if (pid == 0) { char *argv[7]; argv[0] = (char *)"gcc"; argv[1] = (char *)"-std=c11"; argv[2] = (char *)"-O2"; argv[3] = (char *)src_c; argv[4] = (char *)"-o"; argv[5] = (char *)out_exe; argv[6] = NULL; execvp("gcc", argv); _exit(127); }
    if (pid < 0) return -1;
    int st = 0; waitpid(pid, &st, 0); return WIFEXITED(st) ? (int64_t)WEXITSTATUS(st) : -1;
}
static int64_t fact(int64_t n);
static int64_t fib(int64_t n);

static int64_t fact(int64_t n) {
    if ((n <= ((int64_t)1))) {
    return ((int64_t)1);
    }
    return (n * fact((n - ((int64_t)1))));
}

static int64_t fib(int64_t n) {
    if ((n <= ((int64_t)1))) {
    return n;
    }
    return (fib((n - ((int64_t)1))) + fib((n - ((int64_t)2))));
}

int main(int argc, char **argv) {
    g_ti_argc = argc; g_ti_argv = argv;
    printf("%s\n", "Recursion on bare ELF64:");
    printf("%" PRId64 "\n", fact(((int64_t)6)));
    printf("%" PRId64 "\n", fact(((int64_t)10)));
    printf("%" PRId64 "\n", fib(((int64_t)10)));
    printf("%" PRId64 "\n", fib(((int64_t)15)));
    ti_arena_free();
    return 0;
}
