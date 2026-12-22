/*
 * Titanium (.ti) Native Engine — Pure C11 standalone runtime.
 *
 * Build (Linux/macOS/Termux/MinGW):
 *   gcc -std=c11 -O2 -Wall -Wextra -Wpedantic titanium.c -o titanium -lm
 *
 * Usage:
 *   ./titanium run <file.ti>
 *   ./titanium vm <file.ti>      (runs supported subset on C bytecode VM)
 *   ./titanium dis <file.ti>     (disassembles C bytecode)
 *   ./titanium check <file.ti>
 *   ./titanium -e "code"
 *   ./titanium test
 *   ./titanium repl
 *
 * Engineering upgrades:
 *   1. Checked int64 arithmetic (overflow protection, incl. -INT64_MIN & MIN % -1)
 *   2. Full token, AST, environment, and VM memory cleanup
 *   3. Recoverable error handling via setjmp/longjmp (REPL/host-safe)
 *   4. Enforced optional runtime type annotations (let, params, return)
 *   5. Built-in C bytecode compiler + stack VM + disassembler (`vm`, `dis`)
 *   6. Expanded test suite covering nested calls, types, overflow & malformed code
 */

#define _POSIX_C_SOURCE 200809L

#include <ctype.h>
#include <limits.h>
#include <math.h>
#include <setjmp.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

/* ---------------------------------------------------------------------------
 * Error Context & Checked Allocation
 * --------------------------------------------------------------------------- */

typedef struct {
    jmp_buf env;
    bool active;
    bool had_error;
    char kind[32];
    int line;
    char msg[256];
} ErrCtx;

static ErrCtx *g_err = NULL;

static void ti_raise(const char *kind, int line, const char *msg) {
    if (g_err && g_err->active) {
        g_err->had_error = true;
        g_err->line = line;
        snprintf(g_err->kind, sizeof(g_err->kind), "%s", kind);
        snprintf(g_err->msg, sizeof(g_err->msg), "%s", msg);
        longjmp(g_err->env, 1);
    }
    if (line > 0) {
        fprintf(stderr, "%s (line %d): %s\n", kind, line, msg);
    } else {
        fprintf(stderr, "%s: %s\n", kind, msg);
    }
    exit(1);
}

static char *xstrdup(const char *s) {
    size_t len = strlen(s);
    char *copy = (char *)malloc(len + 1);
    if (!copy) ti_raise("OutOfMemory", 0, "malloc failed");
    memcpy(copy, s, len + 1);
    return copy;
}

static char *xstrndup(const char *s, size_t len) {
    char *copy = (char *)malloc(len + 1);
    if (!copy) ti_raise("OutOfMemory", 0, "malloc failed");
    memcpy(copy, s, len);
    copy[len] = '\0';
    return copy;
}

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static char *read_entire_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "FileError: cannot open '%s'\n", path);
        exit(1);
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) ti_raise("OutOfMemory", 0, "malloc failed");
    size_t read_n = fread(buf, 1, (size_t)sz, f);
    buf[read_n] = '\0';
    fclose(f);
    return buf;
}

/* ---------------------------------------------------------------------------
 * Checked 64-bit Integer Arithmetic
 * --------------------------------------------------------------------------- */

static int64_t checked_add(int64_t a, int64_t b, int line) {
    if ((b > 0 && a > INT64_MAX - b) || (b < 0 && a < INT64_MIN - b)) {
        ti_raise("RuntimeError", line, "Integer overflow in addition");
    }
    return a + b;
}

static int64_t checked_sub(int64_t a, int64_t b, int line) {
    if ((b < 0 && a > INT64_MAX + b) || (b > 0 && a < INT64_MIN + b)) {
        ti_raise("RuntimeError", line, "Integer overflow in subtraction");
    }
    return a - b;
}

static int64_t checked_mul(int64_t a, int64_t b, int line) {
    if (a > 0) {
        if (b > 0 && a > INT64_MAX / b) ti_raise("RuntimeError", line, "Integer overflow in multiplication");
        if (b < 0 && b < INT64_MIN / a) ti_raise("RuntimeError", line, "Integer overflow in multiplication");
    } else if (a < 0) {
        if (b > 0 && a < INT64_MIN / b) ti_raise("RuntimeError", line, "Integer overflow in multiplication");
        if (b < 0 && a < INT64_MAX / b) ti_raise("RuntimeError", line, "Integer overflow in multiplication");
    }
    return a * b;
}

static int64_t checked_neg(int64_t a, int line) {
    if (a == INT64_MIN) ti_raise("RuntimeError", line, "Integer overflow in negation");
    return -a;
}

static int64_t checked_mod(int64_t a, int64_t b, int line) {
    if (b == 0) ti_raise("RuntimeError", line, "Modulo by zero");
    if (a == INT64_MIN && b == -1) ti_raise("RuntimeError", line, "Integer overflow in modulo");
    return a % b;
}

/* ---------------------------------------------------------------------------
 * Lexer
 * --------------------------------------------------------------------------- */

typedef enum {
    TK_EOF = 0,
    TK_IDENT, TK_INT, TK_FLOAT, TK_STRING,
    TK_LET, TK_CONST, TK_FN, TK_RETURN, TK_IF, TK_ELSE,
    TK_WHILE, TK_FOR, TK_IN, TK_BREAK, TK_CONTINUE,
    TK_TRUE, TK_FALSE, TK_NULL, TK_AND, TK_OR, TK_NOT,
    TK_LPAREN, TK_RPAREN, TK_LBRACE, TK_RBRACE, TK_COMMA, TK_SEMI, TK_COLON,
    TK_PLUS, TK_MINUS, TK_STAR, TK_SLASH, TK_PERCENT,
    TK_EQ, TK_PLUSEQ, TK_MINUSEQ, TK_STAREQ, TK_SLASHEQ, TK_PERCENTEQ,
    TK_EQEQ, TK_NEQ, TK_LT, TK_LTE, TK_GT, TK_GTE, TK_BANG,
    TK_DOT, TK_DOTDOT, TK_DOTDOTEQ, TK_ARROW,
    TK_STRUCT, TK_EXTERN, TK_MUT
} TokKind;

typedef struct {
    TokKind kind;
    char *text;
    int64_t ival;
    double fval;
    int line;
} Token;

typedef struct {
    Token *data;
    size_t len;
    size_t cap;
} TokVec;

static void tok_push(TokVec *v, Token t) {
    if (v->len == v->cap) {
        v->cap = v->cap ? v->cap * 2 : 64;
        v->data = (Token *)realloc(v->data, v->cap * sizeof(Token));
        if (!v->data) ti_raise("OutOfMemory", 0, "realloc failed");
    }
    v->data[v->len++] = t;
}

static void free_tokens(TokVec *v) {
    for (size_t i = 0; i < v->len; i++) {
        free(v->data[i].text);
    }
    free(v->data);
    v->data = NULL;
    v->len = v->cap = 0;
}

static TokKind keyword_kind(const char *s) {
    if (strcmp(s, "let") == 0) return TK_LET;
    if (strcmp(s, "const") == 0) return TK_CONST;
    if (strcmp(s, "fn") == 0) return TK_FN;
    if (strcmp(s, "return") == 0) return TK_RETURN;
    if (strcmp(s, "if") == 0) return TK_IF;
    if (strcmp(s, "else") == 0) return TK_ELSE;
    if (strcmp(s, "while") == 0) return TK_WHILE;
    if (strcmp(s, "for") == 0) return TK_FOR;
    if (strcmp(s, "in") == 0) return TK_IN;
    if (strcmp(s, "break") == 0) return TK_BREAK;
    if (strcmp(s, "continue") == 0) return TK_CONTINUE;
    if (strcmp(s, "true") == 0) return TK_TRUE;
    if (strcmp(s, "false") == 0) return TK_FALSE;
    if (strcmp(s, "null") == 0) return TK_NULL;
    if (strcmp(s, "and") == 0) return TK_AND;
    if (strcmp(s, "or") == 0) return TK_OR;
    if (strcmp(s, "not") == 0) return TK_NOT;
    if (strcmp(s, "struct") == 0) return TK_STRUCT;
    if (strcmp(s, "extern") == 0) return TK_EXTERN;
    if (strcmp(s, "mut") == 0) return TK_MUT;
    return TK_IDENT;
}

static TokVec tokenize(const char *src) {
    TokVec out = {0};
    const char *p = src;
    int line = 1;

    while (*p) {
        if (*p == ' ' || *p == '\t' || *p == '\r') { p++; continue; }
        if (*p == '\n') { line++; p++; continue; }
        if ((*p == '/' && p[1] == '/') || *p == '#') {
            while (*p && *p != '\n') p++;
            continue;
        }
        if (*p == '/' && p[1] == '*') {
            int start_line = line;
            p += 2;
            while (*p && !(*p == '*' && p[1] == '/')) {
                if (*p == '\n') line++;
                p++;
            }
            if (!*p) {
                free_tokens(&out);
                ti_raise("LexError", start_line, "Unterminated block comment");
            }
            p += 2;
            continue;
        }
        if (*p == '"' || *p == '\'') {
            char q = *p++;
            int start_line = line;
            size_t cap = 32, len = 0;
            char *buf = (char *)malloc(cap);
            while (*p && *p != q) {
                char ch = *p++;
                if (ch == '\n') line++;
                if (ch == '\\') {
                    if (!*p) { free(buf); free_tokens(&out); ti_raise("LexError", start_line, "Unterminated escape sequence"); }
                    char e = *p++;
                    if (e == 'n') ch = '\n';
                    else if (e == 't') ch = '\t';
                    else if (e == 'r') ch = '\r';
                    else ch = e;
                }
                if (len + 1 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
                buf[len++] = ch;
            }
            if (*p != q) { free(buf); free_tokens(&out); ti_raise("LexError", start_line, "Unterminated string literal"); }
            p++;
            buf[len] = '\0';
            tok_push(&out, (Token){TK_STRING, buf, 0, 0.0, start_line});
            continue;
        }
        if (isdigit((unsigned char)*p)) {
            bool is_float = false;
            size_t cap = 32, len = 0;
            char *buf = (char *)malloc(cap);
            while (isdigit((unsigned char)*p) || *p == '_') {
                if (*p != '_') {
                    if (len + 1 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
                    buf[len++] = *p;
                }
                p++;
            }
            if (*p == '.' && isdigit((unsigned char)p[1])) {
                is_float = true;
                if (len + 1 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
                buf[len++] = *p++;
                while (isdigit((unsigned char)*p) || *p == '_') {
                    if (*p != '_') {
                        if (len + 1 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); }
                        buf[len++] = *p;
                    }
                    p++;
                }
            }
            buf[len] = '\0';
            if (is_float) {
                tok_push(&out, (Token){TK_FLOAT, NULL, 0, strtod(buf, NULL), line});
            } else {
                tok_push(&out, (Token){TK_INT, NULL, strtoll(buf, NULL, 10), 0.0, line});
            }
            free(buf);
            continue;
        }
        if (isalpha((unsigned char)*p) || *p == '_') {
            const char *start = p;
            while (isalnum((unsigned char)*p) || *p == '_') p++;
            char *word = xstrndup(start, (size_t)(p - start));
            tok_push(&out, (Token){keyword_kind(word), word, 0, 0.0, line});
            continue;
        }

        if (p[0] == '.' && p[1] == '.' && p[2] == '=') { tok_push(&out, (Token){TK_DOTDOTEQ, NULL, 0, 0.0, line}); p += 3; continue; }
        if (p[0] == '.' && p[1] == '.') { tok_push(&out, (Token){TK_DOTDOT, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '=' && p[1] == '=') { tok_push(&out, (Token){TK_EQEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '!' && p[1] == '=') { tok_push(&out, (Token){TK_NEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '<' && p[1] == '=') { tok_push(&out, (Token){TK_LTE, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '>' && p[1] == '=') { tok_push(&out, (Token){TK_GTE, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '&' && p[1] == '&') { tok_push(&out, (Token){TK_AND, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '|' && p[1] == '|') { tok_push(&out, (Token){TK_OR, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '+' && p[1] == '=') { tok_push(&out, (Token){TK_PLUSEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '-' && p[1] == '=') { tok_push(&out, (Token){TK_MINUSEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '*' && p[1] == '=') { tok_push(&out, (Token){TK_STAREQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '/' && p[1] == '=') { tok_push(&out, (Token){TK_SLASHEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '%' && p[1] == '=') { tok_push(&out, (Token){TK_PERCENTEQ, NULL, 0, 0.0, line}); p += 2; continue; }
        if (p[0] == '-' && p[1] == '>') { tok_push(&out, (Token){TK_ARROW, NULL, 0, 0.0, line}); p += 2; continue; }

        char ch = *p++;
        switch (ch) {
            case '(': tok_push(&out, (Token){TK_LPAREN, NULL, 0, 0.0, line}); break;
            case ')': tok_push(&out, (Token){TK_RPAREN, NULL, 0, 0.0, line}); break;
            case '{': tok_push(&out, (Token){TK_LBRACE, NULL, 0, 0.0, line}); break;
            case '}': tok_push(&out, (Token){TK_RBRACE, NULL, 0, 0.0, line}); break;
            case ',': tok_push(&out, (Token){TK_COMMA, NULL, 0, 0.0, line}); break;
            case ';': tok_push(&out, (Token){TK_SEMI, NULL, 0, 0.0, line}); break;
            case ':': tok_push(&out, (Token){TK_COLON, NULL, 0, 0.0, line}); break;
            case '+': tok_push(&out, (Token){TK_PLUS, NULL, 0, 0.0, line}); break;
            case '-': tok_push(&out, (Token){TK_MINUS, NULL, 0, 0.0, line}); break;
            case '*': tok_push(&out, (Token){TK_STAR, NULL, 0, 0.0, line}); break;
            case '/': tok_push(&out, (Token){TK_SLASH, NULL, 0, 0.0, line}); break;
            case '%': tok_push(&out, (Token){TK_PERCENT, NULL, 0, 0.0, line}); break;
            case '=': tok_push(&out, (Token){TK_EQ, NULL, 0, 0.0, line}); break;
            case '<': tok_push(&out, (Token){TK_LT, NULL, 0, 0.0, line}); break;
            case '>': tok_push(&out, (Token){TK_GT, NULL, 0, 0.0, line}); break;
            case '!': tok_push(&out, (Token){TK_BANG, NULL, 0, 0.0, line}); break;
            case '.': tok_push(&out, (Token){TK_DOT, NULL, 0, 0.0, line}); break;
            default: {
                char msg[64];
                snprintf(msg, sizeof(msg), "Unexpected character '%c'", ch);
                free_tokens(&out);
                ti_raise("LexError", line, msg);
            }
        }
    }
    tok_push(&out, (Token){TK_EOF, NULL, 0, 0.0, line});
    return out;
}

/* ---------------------------------------------------------------------------
 * Value & Type Checking
 * --------------------------------------------------------------------------- */

typedef enum { VAL_NULL, VAL_BOOL, VAL_INT, VAL_FLOAT, VAL_STRING } ValKind;

typedef struct {
    ValKind kind;
    union {
        bool b;
        int64_t i;
        double f;
        char *s;
    } as;
} Value;

static Value val_null(void) { return (Value){VAL_NULL, {.i = 0}}; }
static Value val_bool(bool b) { return (Value){VAL_BOOL, {.b = b}}; }
static Value val_int(int64_t i) { return (Value){VAL_INT, {.i = i}}; }
static Value val_float(double f) { return (Value){VAL_FLOAT, {.f = f}}; }
static Value val_str_copy(const char *s) { return (Value){VAL_STRING, {.s = xstrdup(s)}}; }

static Value val_clone(Value v) { return v.kind == VAL_STRING ? val_str_copy(v.as.s) : v; }
static void val_free(Value v) { if (v.kind == VAL_STRING) free(v.as.s); }

static bool val_truthy(Value v) {
    switch (v.kind) {
        case VAL_NULL: return false;
        case VAL_BOOL: return v.as.b;
        case VAL_INT: return v.as.i != 0;
        case VAL_FLOAT: return v.as.f != 0.0;
        case VAL_STRING: return v.as.s[0] != '\0';
    }
    return false;
}

static const char *val_type_name(Value v) {
    switch (v.kind) {
        case VAL_NULL: return "null";
        case VAL_BOOL: return "bool";
        case VAL_INT: return "int";
        case VAL_FLOAT: return "float";
        case VAL_STRING: return "str";
    }
    return "unknown";
}

static void check_type(Value v, const char *ann, int line, const char *ctx) {
    if (!ann || strcmp(ann, "any") == 0) return;
    if (strcmp(ann, "void") == 0) ann = "null";
    const char *actual = val_type_name(v);
    if (strcmp(ann, "num") == 0 && (v.kind == VAL_INT || v.kind == VAL_FLOAT)) return;
    if (strcmp(ann, "float") == 0 && v.kind == VAL_INT) return;
    if (strcmp(actual, ann) != 0) {
        char msg[160];
        snprintf(msg, sizeof(msg), "%s: expected '%s', got '%s'", ctx, ann, actual);
        ti_raise("TypeError", line, msg);
    }
}

static char *val_to_cstr(Value v) {
    char buf[64];
    switch (v.kind) {
        case VAL_NULL: return xstrdup("null");
        case VAL_BOOL: return xstrdup(v.as.b ? "true" : "false");
        case VAL_INT: snprintf(buf, sizeof(buf), "%lld", (long long)v.as.i); return xstrdup(buf);
        case VAL_FLOAT: snprintf(buf, sizeof(buf), "%g", v.as.f); return xstrdup(buf);
        case VAL_STRING: return xstrdup(v.as.s);
    }
    return xstrdup("null");
}

static bool val_eq(Value a, Value b) {
    if (a.kind == b.kind) {
        switch (a.kind) {
            case VAL_NULL: return true;
            case VAL_BOOL: return a.as.b == b.as.b;
            case VAL_INT: return a.as.i == b.as.i;
            case VAL_FLOAT: return a.as.f == b.as.f;
            case VAL_STRING: return strcmp(a.as.s, b.as.s) == 0;
        }
    }
    if ((a.kind == VAL_INT && b.kind == VAL_FLOAT) || (a.kind == VAL_FLOAT && b.kind == VAL_INT)) {
        double da = a.kind == VAL_INT ? (double)a.as.i : a.as.f;
        double db = b.kind == VAL_INT ? (double)b.as.i : b.as.f;
        return da == db;
    }
    return false;
}

/* ---------------------------------------------------------------------------
 * AST Nodes & Cleanup
 * --------------------------------------------------------------------------- */

typedef enum {
    ST_LET, ST_ASSIGN, ST_EXPR, ST_BLOCK, ST_IF, ST_WHILE, ST_FOR,
    ST_RETURN, ST_BREAK, ST_CONTINUE, ST_FN, ST_STRUCT, ST_EXTERN, ST_FIELD_ASSIGN
} StmtKind;

typedef enum { EX_LIT, EX_VAR, EX_UNARY, EX_BIN, EX_CALL, EX_STRUCT_LIT, EX_FIELD } ExprKind;

typedef struct Expr Expr;
typedef struct Stmt Stmt;

struct Expr {
    ExprKind kind;
    int line;
    Value lit;
    char *name;
    TokKind op;
    Expr *left;
    Expr *right;
    Expr **args;
    char **field_names;
    size_t argc;
};

struct Stmt {
    StmtKind kind;
    int line;
    char *name;
    char *type_ann;
    char *ret_type;
    bool is_const;
    bool is_mut;
    TokKind op;
    Expr *expr;
    Expr *expr2;
    bool inclusive;
    Stmt *body;
    Stmt *else_branch;
    Stmt **stmts;
    size_t stmt_count;
    char **params;
    char **param_types;
    size_t param_count;
};

static Expr *new_expr(ExprKind k, int line) {
    Expr *e = (Expr *)calloc(1, sizeof(Expr));
    if (!e) ti_raise("OutOfMemory", 0, "calloc failed");
    e->kind = k;
    e->line = line;
    return e;
}

static Stmt *new_stmt(StmtKind k, int line) {
    Stmt *s = (Stmt *)calloc(1, sizeof(Stmt));
    if (!s) ti_raise("OutOfMemory", 0, "calloc failed");
    s->kind = k;
    s->line = line;
    return s;
}

static void free_expr(Expr *e) {
    if (!e) return;
    val_free(e->lit);
    free(e->name);
    free_expr(e->left);
    free_expr(e->right);
    for (size_t i = 0; i < e->argc; i++) {
        free_expr(e->args[i]);
        if (e->field_names) free(e->field_names[i]);
    }
    free(e->args);
    free(e->field_names);
    free(e);
}

static void free_stmt(Stmt *s) {
    if (!s) return;
    free(s->name);
    free(s->type_ann);
    free(s->ret_type);
    free_expr(s->expr);
    free_expr(s->expr2);
    free_stmt(s->body);
    free_stmt(s->else_branch);
    for (size_t i = 0; i < s->stmt_count; i++) free_stmt(s->stmts[i]);
    free(s->stmts);
    for (size_t i = 0; i < s->param_count; i++) {
        free(s->params[i]);
        free(s->param_types[i]);
    }
    free(s->params);
    free(s->param_types);
    free(s);
}

static void free_program(Stmt **prog, size_t len) {
    for (size_t i = 0; i < len; i++) free_stmt(prog[i]);
    free(prog);
}

/* ---------------------------------------------------------------------------
 * Parser
 * --------------------------------------------------------------------------- */

typedef struct {
    TokVec toks;
    size_t pos;
} Parser;

static Token *p_cur(Parser *p) { return &p->toks.data[p->pos]; }

static bool p_match(Parser *p, TokKind k) {
    if (p_cur(p)->kind == k) { p->pos++; return true; }
    return false;
}

static Token *p_expect(Parser *p, TokKind k, const char *msg) {
    Token *t = p_cur(p);
    if (t->kind != k) ti_raise("ParseError", t->line, msg);
    p->pos++;
    return t;
}

static char *parse_optional_type(Parser *p) {
    if (!p_match(p, TK_COLON)) return NULL;
    Token *t = p_cur(p);
    if (t->kind == TK_IDENT || t->kind == TK_NULL) {
        p->pos++;
        return xstrdup(t->text);
    }
    ti_raise("ParseError", t->line, "Expected type name after ':'");
    return NULL;
}

static Expr *parse_expr(Parser *p);
static Stmt *parse_stmt(Parser *p);

static Expr *parse_primary(Parser *p) {
    Token *t = p_cur(p);
    if (p_match(p, TK_INT)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_int(t->ival); return e; }
    if (p_match(p, TK_FLOAT)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_float(t->fval); return e; }
    if (p_match(p, TK_STRING)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_str_copy(t->text); return e; }
    if (p_match(p, TK_TRUE)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_bool(true); return e; }
    if (p_match(p, TK_FALSE)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_bool(false); return e; }
    if (p_match(p, TK_NULL)) { Expr *e = new_expr(EX_LIT, t->line); e->lit = val_null(); return e; }
    if (p_match(p, TK_LPAREN)) {
        Expr *e = parse_expr(p);
        p_expect(p, TK_RPAREN, "Expected ')'");
        return e;
    }
    if (p_match(p, TK_IDENT)) {
        Expr *e = NULL;
        if (p_match(p, TK_LPAREN)) {
            e = new_expr(EX_CALL, t->line);
            e->name = xstrdup(t->text);
            size_t cap = 4;
            e->args = (Expr **)malloc(cap * sizeof(Expr *));
            if (p_cur(p)->kind != TK_RPAREN) {
                do {
                    if (e->argc == cap) { cap *= 2; e->args = (Expr **)realloc(e->args, cap * sizeof(Expr *)); }
                    e->args[e->argc++] = parse_expr(p);
                } while (p_match(p, TK_COMMA));
            }
            p_expect(p, TK_RPAREN, "Expected ')' after arguments");
        } else if (p_cur(p)->kind == TK_LBRACE &&
                   p->pos + 1 < p->toks.len &&
                   (p->toks.data[p->pos + 1].kind == TK_RBRACE ||
                    (p->toks.data[p->pos + 1].kind == TK_IDENT &&
                     p->pos + 2 < p->toks.len &&
                     p->toks.data[p->pos + 2].kind == TK_COLON))) {
            p->pos++; /* consume '{' */
            e = new_expr(EX_STRUCT_LIT, t->line);
            e->name = xstrdup(t->text);
            size_t cap = 4;
            e->args = (Expr **)malloc(cap * sizeof(Expr *));
            e->field_names = (char **)malloc(cap * sizeof(char *));
            while (p_cur(p)->kind != TK_RBRACE && p_cur(p)->kind != TK_EOF) {
                Token *fn = p_expect(p, TK_IDENT, "Expected field name in struct literal");
                p_expect(p, TK_COLON, "Expected ':' after field name");
                Expr *fv = parse_expr(p);
                if (e->argc == cap) {
                    cap *= 2;
                    e->args = (Expr **)realloc(e->args, cap * sizeof(Expr *));
                    e->field_names = (char **)realloc(e->field_names, cap * sizeof(char *));
                }
                e->field_names[e->argc] = xstrdup(fn->text);
                e->args[e->argc] = fv;
                e->argc++;
                if (!p_match(p, TK_COMMA)) break;
            }
            p_expect(p, TK_RBRACE, "Expected '}' after struct literal");
        } else {
            e = new_expr(EX_VAR, t->line);
            e->name = xstrdup(t->text);
        }
        while (p_match(p, TK_DOT)) {
            Token *fld = p_expect(p, TK_IDENT, "Expected field name after '.'");
            Expr *acc = new_expr(EX_FIELD, fld->line);
            acc->left = e;
            acc->name = xstrdup(fld->text);
            e = acc;
        }
        return e;
    }
    ti_raise("ParseError", t->line, "Expected expression");
    return NULL;
}

static Expr *parse_unary(Parser *p) {
    Token *t = p_cur(p);
    if (t->kind == TK_MINUS || t->kind == TK_BANG || t->kind == TK_NOT) {
        p->pos++;
        Expr *e = new_expr(EX_UNARY, t->line);
        e->op = t->kind;
        e->left = parse_unary(p);
        return e;
    }
    return parse_primary(p);
}

static Expr *parse_factor(Parser *p) {
    Expr *left = parse_unary(p);
    while (p_cur(p)->kind == TK_STAR || p_cur(p)->kind == TK_SLASH || p_cur(p)->kind == TK_PERCENT) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = op->kind; e->left = left; e->right = parse_unary(p);
        left = e;
    }
    return left;
}

static Expr *parse_term(Parser *p) {
    Expr *left = parse_factor(p);
    while (p_cur(p)->kind == TK_PLUS || p_cur(p)->kind == TK_MINUS) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = op->kind; e->left = left; e->right = parse_factor(p);
        left = e;
    }
    return left;
}

static Expr *parse_cmp(Parser *p) {
    Expr *left = parse_term(p);
    while (p_cur(p)->kind == TK_LT || p_cur(p)->kind == TK_LTE ||
           p_cur(p)->kind == TK_GT || p_cur(p)->kind == TK_GTE) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = op->kind; e->left = left; e->right = parse_term(p);
        left = e;
    }
    return left;
}

static Expr *parse_eq(Parser *p) {
    Expr *left = parse_cmp(p);
    while (p_cur(p)->kind == TK_EQEQ || p_cur(p)->kind == TK_NEQ) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = op->kind; e->left = left; e->right = parse_cmp(p);
        left = e;
    }
    return left;
}

static Expr *parse_and(Parser *p) {
    Expr *left = parse_eq(p);
    while (p_cur(p)->kind == TK_AND) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = TK_AND; e->left = left; e->right = parse_eq(p);
        left = e;
    }
    return left;
}

static Expr *parse_expr(Parser *p) {
    Expr *left = parse_and(p);
    while (p_cur(p)->kind == TK_OR) {
        Token *op = p_cur(p); p->pos++;
        Expr *e = new_expr(EX_BIN, op->line);
        e->op = TK_OR; e->left = left; e->right = parse_and(p);
        left = e;
    }
    return left;
}

static Stmt *parse_block(Parser *p) {
    Token *t = p_expect(p, TK_LBRACE, "Expected '{'");
    Stmt *b = new_stmt(ST_BLOCK, t->line);
    size_t cap = 8;
    b->stmts = (Stmt **)malloc(cap * sizeof(Stmt *));
    while (p_match(p, TK_SEMI)) {}
    while (p_cur(p)->kind != TK_RBRACE && p_cur(p)->kind != TK_EOF) {
        if (b->stmt_count == cap) { cap *= 2; b->stmts = (Stmt **)realloc(b->stmts, cap * sizeof(Stmt *)); }
        b->stmts[b->stmt_count++] = parse_stmt(p);
        while (p_match(p, TK_SEMI)) {}
    }
    p_expect(p, TK_RBRACE, "Expected '}'");
    return b;
}

static Stmt *parse_if(Parser *p) {
    Token *t = p_expect(p, TK_IF, "Expected 'if'");
    Stmt *s = new_stmt(ST_IF, t->line);
    s->expr = parse_expr(p);
    s->body = parse_block(p);
    if (p_match(p, TK_ELSE)) {
        s->else_branch = (p_cur(p)->kind == TK_IF) ? parse_if(p) : parse_block(p);
    }
    return s;
}

static Stmt *parse_stmt(Parser *p) {
    Token *t = p_cur(p);
    if (t->kind == TK_LET || t->kind == TK_CONST) {
        bool is_const = (t->kind == TK_CONST);
        p->pos++;
        bool is_mut = false;
        if (!is_const && p_match(p, TK_MUT)) is_mut = true;
        Token *name = p_expect(p, TK_IDENT, "Expected variable name");
        char *ann = parse_optional_type(p);
        p_expect(p, TK_EQ, "Expected '=' in binding");
        Stmt *s = new_stmt(ST_LET, t->line);
        s->name = xstrdup(name->text);
        s->type_ann = ann;
        s->is_const = is_const;
        s->is_mut = is_mut;
        s->expr = parse_expr(p);
        return s;
    }
    if (t->kind == TK_STRUCT) {
        p->pos++;
        Token *name = p_expect(p, TK_IDENT, "Expected struct name");
        p_expect(p, TK_LBRACE, "Expected '{' after struct name");
        Stmt *s = new_stmt(ST_STRUCT, t->line);
        s->name = xstrdup(name->text);
        size_t cap = 4;
        s->params = (char **)malloc(cap * sizeof(char *));
        s->param_types = (char **)malloc(cap * sizeof(char *));
        while (p_cur(p)->kind != TK_RBRACE && p_cur(p)->kind != TK_EOF) {
            Token *fn = p_expect(p, TK_IDENT, "Expected field name");
            p_expect(p, TK_COLON, "Expected ':' after field name");
            Token *ft = p_expect(p, TK_IDENT, "Expected field type");
            if (s->param_count == cap) {
                cap *= 2;
                s->params = (char **)realloc(s->params, cap * sizeof(char *));
                s->param_types = (char **)realloc(s->param_types, cap * sizeof(char *));
            }
            s->params[s->param_count] = xstrdup(fn->text);
            s->param_types[s->param_count] = xstrdup(ft->text);
            s->param_count++;
            if (!p_match(p, TK_COMMA)) break;
        }
        p_expect(p, TK_RBRACE, "Expected '}' after struct fields");
        return s;
    }
    if (t->kind == TK_EXTERN) {
        p->pos++;
        p_expect(p, TK_FN, "Expected 'fn' after 'extern'");
        Token *name = p_expect(p, TK_IDENT, "Expected extern function name");
        p_expect(p, TK_LPAREN, "Expected '('");
        Stmt *s = new_stmt(ST_EXTERN, t->line);
        s->name = xstrdup(name->text);
        size_t cap = 4;
        s->params = (char **)malloc(cap * sizeof(char *));
        s->param_types = (char **)malloc(cap * sizeof(char *));
        if (p_cur(p)->kind != TK_RPAREN) {
            do {
                Token *pm = p_expect(p, TK_IDENT, "Expected parameter name");
                char *pt = parse_optional_type(p);
                if (s->param_count == cap) {
                    cap *= 2;
                    s->params = (char **)realloc(s->params, cap * sizeof(char *));
                    s->param_types = (char **)realloc(s->param_types, cap * sizeof(char *));
                }
                s->params[s->param_count] = xstrdup(pm->text);
                s->param_types[s->param_count] = pt;
                s->param_count++;
            } while (p_match(p, TK_COMMA));
        }
        p_expect(p, TK_RPAREN, "Expected ')'");
        if (p_match(p, TK_ARROW)) {
            Token *rt = p_cur(p);
            if (rt->kind == TK_IDENT || rt->kind == TK_NULL) {
                s->ret_type = xstrdup(rt->text);
                p->pos++;
            } else {
                ti_raise("ParseError", rt->line, "Expected return type after '->'");
            }
        }
        return s;
    }
    if (t->kind == TK_FN) {
        p->pos++;
        Token *name = p_expect(p, TK_IDENT, "Expected function name");
        p_expect(p, TK_LPAREN, "Expected '('");
        Stmt *s = new_stmt(ST_FN, t->line);
        s->name = xstrdup(name->text);
        size_t cap = 4;
        s->params = (char **)malloc(cap * sizeof(char *));
        s->param_types = (char **)malloc(cap * sizeof(char *));
        if (p_cur(p)->kind != TK_RPAREN) {
            do {
                Token *pm = p_expect(p, TK_IDENT, "Expected parameter name");
                char *pt = parse_optional_type(p);
                if (s->param_count == cap) {
                    cap *= 2;
                    s->params = (char **)realloc(s->params, cap * sizeof(char *));
                    s->param_types = (char **)realloc(s->param_types, cap * sizeof(char *));
                }
                s->params[s->param_count] = xstrdup(pm->text);
                s->param_types[s->param_count] = pt;
                s->param_count++;
            } while (p_match(p, TK_COMMA));
        }
        p_expect(p, TK_RPAREN, "Expected ')'");
        if (p_match(p, TK_ARROW)) {
            Token *rt = p_cur(p);
            if (rt->kind == TK_IDENT || rt->kind == TK_NULL) {
                s->ret_type = xstrdup(rt->text);
                p->pos++;
            } else {
                ti_raise("ParseError", rt->line, "Expected return type after '->'");
            }
        }
        s->body = parse_block(p);
        return s;
    }
    if (t->kind == TK_IF) return parse_if(p);
    if (t->kind == TK_WHILE) {
        p->pos++;
        Stmt *s = new_stmt(ST_WHILE, t->line);
        s->expr = parse_expr(p);
        s->body = parse_block(p);
        return s;
    }
    if (t->kind == TK_FOR) {
        p->pos++;
        Token *var = p_expect(p, TK_IDENT, "Expected loop variable");
        p_expect(p, TK_IN, "Expected 'in'");
        Stmt *s = new_stmt(ST_FOR, t->line);
        s->name = xstrdup(var->text);
        s->expr = parse_expr(p);
        Token *rng = p_cur(p);
        if (rng->kind == TK_DOTDOT || rng->kind == TK_DOTDOTEQ) {
            s->inclusive = (rng->kind == TK_DOTDOTEQ);
            p->pos++;
            s->expr2 = parse_expr(p);
        } else {
            ti_raise("ParseError", rng->line, "Expected '..' or '..=' range in for loop");
        }
        s->body = parse_block(p);
        return s;
    }
    if (t->kind == TK_RETURN) {
        p->pos++;
        Stmt *s = new_stmt(ST_RETURN, t->line);
        if (p_cur(p)->kind != TK_SEMI && p_cur(p)->kind != TK_RBRACE && p_cur(p)->kind != TK_EOF) {
            s->expr = parse_expr(p);
        }
        return s;
    }
    if (t->kind == TK_BREAK) { p->pos++; return new_stmt(ST_BREAK, t->line); }
    if (t->kind == TK_CONTINUE) { p->pos++; return new_stmt(ST_CONTINUE, t->line); }
    if (t->kind == TK_LBRACE) return parse_block(p);

    if (t->kind == TK_IDENT) {
        TokKind nxt = p->toks.data[p->pos + 1].kind;
        if (nxt == TK_EQ || nxt == TK_PLUSEQ || nxt == TK_MINUSEQ ||
            nxt == TK_STAREQ || nxt == TK_SLASHEQ || nxt == TK_PERCENTEQ) {
            Stmt *s = new_stmt(ST_ASSIGN, t->line);
            s->name = xstrdup(t->text);
            s->op = nxt;
            p->pos += 2;
            s->expr = parse_expr(p);
            return s;
        }
        if (nxt == TK_DOT && p->pos + 3 < p->toks.len &&
            p->toks.data[p->pos + 2].kind == TK_IDENT) {
            TokKind op = p->toks.data[p->pos + 3].kind;
            if (op == TK_EQ || op == TK_PLUSEQ || op == TK_MINUSEQ ||
                op == TK_STAREQ || op == TK_SLASHEQ || op == TK_PERCENTEQ) {
                Stmt *s = new_stmt(ST_FIELD_ASSIGN, t->line);
                s->name = xstrdup(t->text);
                s->type_ann = xstrdup(p->toks.data[p->pos + 2].text);
                s->op = op;
                p->pos += 4;
                s->expr = parse_expr(p);
                return s;
            }
        }
    }
    Stmt *s = new_stmt(ST_EXPR, t->line);
    s->expr = parse_expr(p);
    return s;
}

/* ---------------------------------------------------------------------------
 * Environment & AST Evaluator
 * --------------------------------------------------------------------------- */

typedef struct {
    char *name;
    char *type_ann;
    Value val;
    bool is_const;
} VarEntry;

typedef struct Env Env;
struct Env {
    VarEntry *vars;
    size_t len;
    size_t cap;
    Env *parent;
};

typedef struct {
    char *name;
    Stmt *decl;
} FnEntry;

typedef struct {
    FnEntry *fns;
    size_t fn_len;
    size_t fn_cap;
    Env *globals;
    bool has_return;
    Value ret_val;
    bool has_break;
    bool has_continue;
    int loop_depth;
    int fn_depth;
    uint64_t steps;
    uint64_t max_steps;
} VM;

static Env *env_new(Env *parent) {
    Env *e = (Env *)calloc(1, sizeof(Env));
    if (!e) ti_raise("OutOfMemory", 0, "calloc failed");
    e->parent = parent;
    return e;
}

static void env_free(Env *e) {
    if (!e) return;
    for (size_t i = 0; i < e->len; i++) {
        free(e->vars[i].name);
        free(e->vars[i].type_ann);
        val_free(e->vars[i].val);
    }
    free(e->vars);
    free(e);
}

static void env_define(Env *e, const char *name, const char *type_ann, Value v, bool is_const) {
    for (size_t i = 0; i < e->len; i++) {
        if (strcmp(e->vars[i].name, name) == 0) {
            val_free(e->vars[i].val);
            free(e->vars[i].type_ann);
            e->vars[i].val = v;
            e->vars[i].type_ann = type_ann ? xstrdup(type_ann) : NULL;
            e->vars[i].is_const = is_const;
            return;
        }
    }
    if (e->len == e->cap) {
        e->cap = e->cap ? e->cap * 2 : 16;
        e->vars = (VarEntry *)realloc(e->vars, e->cap * sizeof(VarEntry));
    }
    e->vars[e->len++] = (VarEntry){xstrdup(name), type_ann ? xstrdup(type_ann) : NULL, v, is_const};
}

static VarEntry *env_lookup(Env *e, const char *name) {
    for (Env *cur = e; cur; cur = cur->parent) {
        for (size_t i = cur->len; i > 0; i--) {
            if (strcmp(cur->vars[i - 1].name, name) == 0) return &cur->vars[i - 1];
        }
    }
    return NULL;
}

static void vm_register_fn(VM *vm, Stmt *decl) {
    for (size_t i = 0; i < vm->fn_len; i++) {
        if (strcmp(vm->fns[i].name, decl->name) == 0) { vm->fns[i].decl = decl; return; }
    }
    if (vm->fn_len == vm->fn_cap) {
        vm->fn_cap = vm->fn_cap ? vm->fn_cap * 2 : 16;
        vm->fns = (FnEntry *)realloc(vm->fns, vm->fn_cap * sizeof(FnEntry));
    }
    vm->fns[vm->fn_len++] = (FnEntry){decl->name, decl};
}

static Stmt *vm_find_fn(VM *vm, const char *name) {
    for (size_t i = 0; i < vm->fn_len; i++) {
        if (strcmp(vm->fns[i].name, name) == 0) return vm->fns[i].decl;
    }
    return NULL;
}

static Value eval_expr(VM *vm, Env *env, Expr *e);
static void exec_stmt(VM *vm, Env *env, Stmt *s);

static Value apply_add(Value a, Value b, int line) {
    if (a.kind == VAL_STRING || b.kind == VAL_STRING) {
        char *sa = val_to_cstr(a);
        char *sb = val_to_cstr(b);
        size_t la = strlen(sa), lb = strlen(sb);
        char *out = (char *)malloc(la + lb + 1);
        memcpy(out, sa, la);
        memcpy(out + la, sb, lb + 1);
        free(sa); free(sb);
        return (Value){VAL_STRING, {.s = out}};
    }
    if (a.kind == VAL_INT && b.kind == VAL_INT) return val_int(checked_add(a.as.i, b.as.i, line));
    double da = a.kind == VAL_INT ? (double)a.as.i : a.as.f;
    double db = b.kind == VAL_INT ? (double)b.as.i : b.as.f;
    return val_float(da + db);
}

static Value call_builtin_or_fn(VM *vm, Env *env, Expr *e) {
    const char *name = e->name;
    if (strcmp(name, "print") == 0) {
        for (size_t i = 0; i < e->argc; i++) {
            Value v = eval_expr(vm, env, e->args[i]);
            char *s = val_to_cstr(v);
            if (i > 0) putchar(' ');
            fputs(s, stdout);
            free(s); val_free(v);
        }
        putchar('\n');
        return val_null();
    }
    if (strcmp(name, "len") == 0 && e->argc == 1) {
        Value v = eval_expr(vm, env, e->args[0]);
        if (v.kind != VAL_STRING) { val_free(v); ti_raise("TypeError", e->line, "len() expects a string"); }
        int64_t n = (int64_t)strlen(v.as.s);
        val_free(v);
        return val_int(n);
    }
    if (strcmp(name, "str") == 0 && e->argc == 1) {
        Value v = eval_expr(vm, env, e->args[0]);
        char *s = val_to_cstr(v);
        val_free(v);
        return (Value){VAL_STRING, {.s = s}};
    }
    if (strcmp(name, "int") == 0 && e->argc == 1) {
        Value v = eval_expr(vm, env, e->args[0]);
        int64_t r = 0;
        if (v.kind == VAL_INT) r = v.as.i;
        else if (v.kind == VAL_FLOAT) r = (int64_t)v.as.f;
        else if (v.kind == VAL_STRING) r = strtoll(v.as.s, NULL, 10);
        else if (v.kind == VAL_BOOL) r = v.as.b ? 1 : 0;
        val_free(v);
        return val_int(r);
    }
    if (strcmp(name, "type") == 0 && e->argc == 1) {
        Value v = eval_expr(vm, env, e->args[0]);
        const char *tn = val_type_name(v);
        val_free(v);
        return val_str_copy(tn);
    }
    if (strcmp(name, "clock") == 0 && e->argc == 0) return val_float(now_ms());
    if (strcmp(name, "env") == 0 && (e->argc == 1 || e->argc == 2)) {
        Value k = eval_expr(vm, env, e->args[0]);
        Value def = e->argc == 2 ? eval_expr(vm, env, e->args[1]) : val_null();
        if (k.kind != VAL_STRING) { val_free(k); val_free(def); ti_raise("TypeError", e->line, "env() key must be string"); }
        const char *found = getenv(k.as.s);
        val_free(k);
        if (found) { val_free(def); return val_str_copy(found); }
        return def;
    }
    if (strcmp(name, "assert") == 0 && (e->argc == 1 || e->argc == 2)) {
        Value cond = eval_expr(vm, env, e->args[0]);
        bool ok = val_truthy(cond);
        val_free(cond);
        if (!ok) {
            if (e->argc == 2) {
                Value msg = eval_expr(vm, env, e->args[1]);
                char *s = val_to_cstr(msg);
                val_free(msg);
                char copy[256];
                snprintf(copy, sizeof(copy), "%s", s);
                free(s);
                ti_raise("AssertionError", e->line, copy);
            }
            ti_raise("AssertionError", e->line, "Assertion failed");
        }
        return val_bool(true);
    }

    Stmt *fn = vm_find_fn(vm, name);
    if (!fn) {
        char msg[128];
        snprintf(msg, sizeof(msg), "Undefined function '%s'", name);
        ti_raise("RuntimeError", e->line, msg);
    }
    if (e->argc != fn->param_count) {
        char msg[128];
        snprintf(msg, sizeof(msg), "Function '%s' expects %zu arg(s), got %zu", name, fn->param_count, e->argc);
        ti_raise("RuntimeError", e->line, msg);
    }
    Env *fn_env = env_new(vm->globals);
    for (size_t i = 0; i < fn->param_count; i++) {
        Value arg = eval_expr(vm, env, e->args[i]);
        check_type(arg, fn->param_types[i], e->line, fn->params[i]);
        env_define(fn_env, fn->params[i], fn->param_types[i], arg, false);
    }
    bool prev_ret = vm->has_return;
    Value prev_val = vm->ret_val;
    vm->has_return = false;
    vm->ret_val = val_null();

    vm->fn_depth++;
    exec_stmt(vm, fn_env, fn->body);
    vm->fn_depth--;
    Value res = vm->has_return ? vm->ret_val : val_null();

    vm->has_return = prev_ret;
    vm->ret_val = prev_val;
    env_free(fn_env);
    check_type(res, fn->ret_type, e->line, name);
    return res;
}

static Value eval_expr(VM *vm, Env *env, Expr *e) {
    if (++vm->steps > vm->max_steps) ti_raise("RuntimeError", e->line, "Step limit exceeded");
    switch (e->kind) {
        case EX_LIT: return val_clone(e->lit);
        case EX_VAR: {
            VarEntry *ve = env_lookup(env, e->name);
            if (!ve) {
                char msg[128];
                snprintf(msg, sizeof(msg), "Undefined variable '%s'", e->name);
                ti_raise("RuntimeError", e->line, msg);
            }
            return val_clone(ve->val);
        }
        case EX_UNARY: {
            Value v = eval_expr(vm, env, e->left);
            if (e->op == TK_MINUS) {
                if (v.kind == VAL_INT) return val_int(checked_neg(v.as.i, e->line));
                if (v.kind == VAL_FLOAT) return val_float(-v.as.f);
                val_free(v);
                ti_raise("TypeError", e->line, "Unary '-' requires a number");
            }
            bool res = !val_truthy(v);
            val_free(v);
            return val_bool(res);
        }
        case EX_BIN: {
            if (e->op == TK_AND) {
                Value l = eval_expr(vm, env, e->left);
                if (!val_truthy(l)) return l;
                val_free(l);
                return eval_expr(vm, env, e->right);
            }
            if (e->op == TK_OR) {
                Value l = eval_expr(vm, env, e->left);
                if (val_truthy(l)) return l;
                val_free(l);
                return eval_expr(vm, env, e->right);
            }
            Value a = eval_expr(vm, env, e->left);
            Value b = eval_expr(vm, env, e->right);
            Value out = val_null();
            if (e->op == TK_PLUS) out = apply_add(a, b, e->line);
            else if (e->op == TK_EQEQ) out = val_bool(val_eq(a, b));
            else if (e->op == TK_NEQ) out = val_bool(!val_eq(a, b));
            else if ((a.kind == VAL_INT || a.kind == VAL_FLOAT) && (b.kind == VAL_INT || b.kind == VAL_FLOAT)) {
                bool both_int = (a.kind == VAL_INT && b.kind == VAL_INT);
                double da = a.kind == VAL_INT ? (double)a.as.i : a.as.f;
                double db = b.kind == VAL_INT ? (double)b.as.i : b.as.f;
                switch (e->op) {
                    case TK_MINUS: out = both_int ? val_int(checked_sub(a.as.i, b.as.i, e->line)) : val_float(da - db); break;
                    case TK_STAR: out = both_int ? val_int(checked_mul(a.as.i, b.as.i, e->line)) : val_float(da * db); break;
                    case TK_SLASH:
                        if (db == 0.0) { val_free(a); val_free(b); ti_raise("RuntimeError", e->line, "Division by zero"); }
                        out = val_float(da / db);
                        break;
                    case TK_PERCENT:
                        if (both_int) out = val_int(checked_mod(a.as.i, b.as.i, e->line));
                        else {
                            if (db == 0.0) { val_free(a); val_free(b); ti_raise("RuntimeError", e->line, "Modulo by zero"); }
                            out = val_float(fmod(da, db));
                        }
                        break;
                    case TK_LT: out = val_bool(da < db); break;
                    case TK_LTE: out = val_bool(da <= db); break;
                    case TK_GT: out = val_bool(da > db); break;
                    case TK_GTE: out = val_bool(da >= db); break;
                    default: val_free(a); val_free(b); ti_raise("RuntimeError", e->line, "Unsupported binary operator");
                }
            } else {
                val_free(a); val_free(b);
                ti_raise("TypeError", e->line, "Operator requires numeric operands");
            }
            val_free(a); val_free(b);
            return out;
        }
        case EX_CALL: return call_builtin_or_fn(vm, env, e);
        case EX_STRUCT_LIT:
        case EX_FIELD:
            ti_raise("RuntimeError", e->line, "structs require 'titanium build' or 'titanium emit'");
            return val_null();
    }
    return val_null();
}

static void exec_stmt(VM *vm, Env *env, Stmt *s) {
    if (++vm->steps > vm->max_steps) ti_raise("RuntimeError", s->line, "Step limit exceeded");
    if (vm->has_return || vm->has_break || vm->has_continue) return;

    switch (s->kind) {
        case ST_LET: {
            Value v = eval_expr(vm, env, s->expr);
            check_type(v, s->type_ann, s->line, s->name);
            env_define(env, s->name, s->type_ann, v, s->is_const);
            break;
        }
        case ST_ASSIGN: {
            VarEntry *ve = env_lookup(env, s->name);
            if (!ve) {
                char msg[128];
                snprintf(msg, sizeof(msg), "Cannot assign undefined variable '%s'", s->name);
                ti_raise("RuntimeError", s->line, msg);
            }
            if (ve->is_const) ti_raise("RuntimeError", s->line, "Cannot reassign const variable");
            Value rhs = eval_expr(vm, env, s->expr);
            if (s->op == TK_EQ) {
                check_type(rhs, ve->type_ann, s->line, ve->name);
                val_free(ve->val);
                ve->val = rhs;
            } else if (s->op == TK_PLUSEQ) {
                Value res = apply_add(ve->val, rhs, s->line);
                val_free(rhs);
                check_type(res, ve->type_ann, s->line, ve->name);
                val_free(ve->val);
                ve->val = res;
            } else if ((ve->val.kind == VAL_INT || ve->val.kind == VAL_FLOAT) &&
                       (rhs.kind == VAL_INT || rhs.kind == VAL_FLOAT)) {
                Value res = val_null();
                if (ve->val.kind == VAL_INT && rhs.kind == VAL_INT) {
                    if (s->op == TK_MINUSEQ) res = val_int(checked_sub(ve->val.as.i, rhs.as.i, s->line));
                    else if (s->op == TK_STAREQ) res = val_int(checked_mul(ve->val.as.i, rhs.as.i, s->line));
                    else if (s->op == TK_SLASHEQ) {
                        if (rhs.as.i == 0) { val_free(rhs); ti_raise("RuntimeError", s->line, "Division by zero"); }
                        res = val_float((double)ve->val.as.i / (double)rhs.as.i);
                    } else if (s->op == TK_PERCENTEQ) {
                        res = val_int(checked_mod(ve->val.as.i, rhs.as.i, s->line));
                    }
                } else {
                    double a = ve->val.kind == VAL_INT ? (double)ve->val.as.i : ve->val.as.f;
                    double b = rhs.kind == VAL_INT ? (double)rhs.as.i : rhs.as.f;
                    if (s->op == TK_MINUSEQ) res = val_float(a - b);
                    else if (s->op == TK_STAREQ) res = val_float(a * b);
                    else if (s->op == TK_SLASHEQ) {
                        if (b == 0.0) { val_free(rhs); ti_raise("RuntimeError", s->line, "Division by zero"); }
                        res = val_float(a / b);
                    } else if (s->op == TK_PERCENTEQ) {
                        if (b == 0.0) { val_free(rhs); ti_raise("RuntimeError", s->line, "Modulo by zero"); }
                        res = val_float(fmod(a, b));
                    }
                }
                val_free(rhs);
                check_type(res, ve->type_ann, s->line, ve->name);
                val_free(ve->val);
                ve->val = res;
            } else {
                val_free(rhs);
                ti_raise("TypeError", s->line, "Compound operator requires numeric operands");
            }
            break;
        }
        case ST_EXPR: { Value v = eval_expr(vm, env, s->expr); val_free(v); break; }
        case ST_BLOCK: {
            Env *block_env = env_new(env);
            for (size_t i = 0; i < s->stmt_count; i++) {
                exec_stmt(vm, block_env, s->stmts[i]);
                if (vm->has_return || vm->has_break || vm->has_continue) break;
            }
            env_free(block_env);
            break;
        }
        case ST_IF: {
            Value cond = eval_expr(vm, env, s->expr);
            bool ok = val_truthy(cond);
            val_free(cond);
            if (ok) exec_stmt(vm, env, s->body);
            else if (s->else_branch) exec_stmt(vm, env, s->else_branch);
            break;
        }
        case ST_WHILE: {
            vm->loop_depth++;
            for (;;) {
                Value cond = eval_expr(vm, env, s->expr);
                bool ok = val_truthy(cond);
                val_free(cond);
                if (!ok) break;
                exec_stmt(vm, env, s->body);
                if (vm->has_return) break;
                if (vm->has_break) { vm->has_break = false; break; }
                if (vm->has_continue) { vm->has_continue = false; continue; }
            }
            vm->loop_depth--;
            break;
        }
        case ST_FOR: {
            Value start_v = eval_expr(vm, env, s->expr);
            Value end_v = eval_expr(vm, env, s->expr2);
            if (start_v.kind != VAL_INT || end_v.kind != VAL_INT) {
                val_free(start_v); val_free(end_v);
                ti_raise("TypeError", s->line, "for range bounds must be integers");
            }
            int64_t end = s->inclusive ? checked_add(end_v.as.i, 1, s->line) : end_v.as.i;
            Env *loop_env = env_new(env);
            vm->loop_depth++;
            for (int64_t i = start_v.as.i; i < end; i++) {
                env_define(loop_env, s->name, "int", val_int(i), false);
                exec_stmt(vm, loop_env, s->body);
                if (vm->has_return) break;
                if (vm->has_break) { vm->has_break = false; break; }
                if (vm->has_continue) { vm->has_continue = false; continue; }
            }
            vm->loop_depth--;
            env_free(loop_env);
            break;
        }
        case ST_RETURN:
            if (vm->fn_depth <= 0) ti_raise("RuntimeError", s->line, "'return' used outside of a function");
            vm->ret_val = s->expr ? eval_expr(vm, env, s->expr) : val_null();
            vm->has_return = true;
            break;
        case ST_BREAK:
            if (vm->loop_depth <= 0) ti_raise("RuntimeError", s->line, "'break' used outside of a loop");
            vm->has_break = true;
            break;
        case ST_CONTINUE:
            if (vm->loop_depth <= 0) ti_raise("RuntimeError", s->line, "'continue' used outside of a loop");
            vm->has_continue = true;
            break;
        case ST_FN: vm_register_fn(vm, s); break;
        case ST_STRUCT:
        case ST_EXTERN:
        case ST_FIELD_ASSIGN:
            ti_raise("RuntimeError", s->line, "struct/extern require 'titanium build' or 'titanium emit'");
            break;
    }
}

/* ---------------------------------------------------------------------------
 * Bytecode Compiler & Fast Stack VM (for loops, branches, arithmetic, print)
 * --------------------------------------------------------------------------- */

typedef enum {
    OP_CONST = 0, OP_LOAD, OP_STORE, OP_POP,
    OP_ADD, OP_SUB, OP_MUL, OP_DIV, OP_MOD,
    OP_LT, OP_LTE, OP_GT, OP_GTE, OP_EQ, OP_NEQ,
    OP_NEG, OP_NOT,
    OP_JMP, OP_JMP_FALSE,
    OP_PRINT, OP_HALT
} OpCode;

typedef struct {
    OpCode op;
    int64_t arg;
} Instr;

typedef struct {
    Instr *code;
    size_t len, cap;
    Value *consts;
    size_t const_len, const_cap;
    char **locals;
    size_t local_len, local_cap;
} Chunk;

static void chunk_free(Chunk *c) {
    free(c->code);
    for (size_t i = 0; i < c->const_len; i++) val_free(c->consts[i]);
    free(c->consts);
    for (size_t i = 0; i < c->local_len; i++) free(c->locals[i]);
    free(c->locals);
    memset(c, 0, sizeof(*c));
}

static size_t chunk_emit(Chunk *c, OpCode op, int64_t arg) {
    if (c->len == c->cap) {
        c->cap = c->cap ? c->cap * 2 : 64;
        c->code = (Instr *)realloc(c->code, c->cap * sizeof(Instr));
    }
    size_t idx = c->len;
    c->code[c->len++] = (Instr){op, arg};
    return idx;
}

static int64_t chunk_const(Chunk *c, Value v) {
    if (c->const_len == c->const_cap) {
        c->const_cap = c->const_cap ? c->const_cap * 2 : 16;
        c->consts = (Value *)realloc(c->consts, c->const_cap * sizeof(Value));
    }
    size_t idx = c->const_len;
    c->consts[c->const_len++] = val_clone(v);
    return (int64_t)idx;
}

static int64_t chunk_slot(Chunk *c, const char *name) {
    for (size_t i = 0; i < c->local_len; i++) {
        if (strcmp(c->locals[i], name) == 0) return (int64_t)i;
    }
    if (c->local_len == c->local_cap) {
        c->local_cap = c->local_cap ? c->local_cap * 2 : 16;
        c->locals = (char **)realloc(c->locals, c->local_cap * sizeof(char *));
    }
    size_t idx = c->local_len;
    c->locals[c->local_len++] = xstrdup(name);
    return (int64_t)idx;
}

static const char *op_name(OpCode op) {
    static const char *names[] = {
        "CONST", "LOAD", "STORE", "POP",
        "ADD", "SUB", "MUL", "DIV", "MOD",
        "LT", "LTE", "GT", "GTE", "EQ", "NEQ",
        "NEG", "NOT", "JMP", "JMP_FALSE", "PRINT", "HALT"
    };
    return names[(int)op];
}

static void chunk_disassemble(const Chunk *c) {
    printf("== Titanium Bytecode (%zu ops, %zu locals) ==\n", c->len, c->local_len);
    for (size_t i = 0; i < c->len; i++) {
        printf("%04zu  %-10s %lld\n", i, op_name(c->code[i].op), (long long)c->code[i].arg);
    }
}

static void compile_expr(Chunk *c, Expr *e) {
    if (e->kind == EX_LIT) { chunk_emit(c, OP_CONST, chunk_const(c, e->lit)); return; }
    if (e->kind == EX_VAR) { chunk_emit(c, OP_LOAD, chunk_slot(c, e->name)); return; }
    if (e->kind == EX_UNARY) {
        compile_expr(c, e->left);
        chunk_emit(c, e->op == TK_MINUS ? OP_NEG : OP_NOT, 0);
        return;
    }
    if (e->kind == EX_CALL && strcmp(e->name, "print") == 0 && e->argc == 1) {
        compile_expr(c, e->args[0]);
        chunk_emit(c, OP_PRINT, 0);
        chunk_emit(c, OP_CONST, chunk_const(c, val_null()));
        return;
    }
    if (e->kind == EX_BIN) {
        compile_expr(c, e->left);
        compile_expr(c, e->right);
        switch (e->op) {
            case TK_PLUS: chunk_emit(c, OP_ADD, 0); break;
            case TK_MINUS: chunk_emit(c, OP_SUB, 0); break;
            case TK_STAR: chunk_emit(c, OP_MUL, 0); break;
            case TK_SLASH: chunk_emit(c, OP_DIV, 0); break;
            case TK_PERCENT: chunk_emit(c, OP_MOD, 0); break;
            case TK_LT: chunk_emit(c, OP_LT, 0); break;
            case TK_LTE: chunk_emit(c, OP_LTE, 0); break;
            case TK_GT: chunk_emit(c, OP_GT, 0); break;
            case TK_GTE: chunk_emit(c, OP_GTE, 0); break;
            case TK_EQEQ: chunk_emit(c, OP_EQ, 0); break;
            case TK_NEQ: chunk_emit(c, OP_NEQ, 0); break;
            default: ti_raise("CompileError", e->line, "Unsupported op in bytecode VM");
        }
        return;
    }
    ti_raise("CompileError", e->line, "Unsupported expression in bytecode VM (use 'run' mode)");
}

static void compile_stmt(Chunk *c, Stmt *s) {
    if (s->kind == ST_LET) {
        compile_expr(c, s->expr);
        chunk_emit(c, OP_STORE, chunk_slot(c, s->name));
    } else if (s->kind == ST_ASSIGN) {
        int64_t slot = chunk_slot(c, s->name);
        if (s->op == TK_EQ) {
            compile_expr(c, s->expr);
        } else {
            chunk_emit(c, OP_LOAD, slot);
            compile_expr(c, s->expr);
            OpCode bop = OP_ADD;
            if (s->op == TK_MINUSEQ) bop = OP_SUB;
            else if (s->op == TK_STAREQ) bop = OP_MUL;
            else if (s->op == TK_SLASHEQ) bop = OP_DIV;
            else if (s->op == TK_PERCENTEQ) bop = OP_MOD;
            chunk_emit(c, bop, 0);
        }
        chunk_emit(c, OP_STORE, slot);
    } else if (s->kind == ST_EXPR) {
        compile_expr(c, s->expr);
        chunk_emit(c, OP_POP, 0);
    } else if (s->kind == ST_BLOCK) {
        for (size_t i = 0; i < s->stmt_count; i++) compile_stmt(c, s->stmts[i]);
    } else if (s->kind == ST_IF) {
        compile_expr(c, s->expr);
        size_t jmp_else = chunk_emit(c, OP_JMP_FALSE, 0);
        compile_stmt(c, s->body);
        if (s->else_branch) {
            size_t jmp_end = chunk_emit(c, OP_JMP, 0);
            c->code[jmp_else].arg = (int64_t)c->len;
            compile_stmt(c, s->else_branch);
            c->code[jmp_end].arg = (int64_t)c->len;
        } else {
            c->code[jmp_else].arg = (int64_t)c->len;
        }
    } else if (s->kind == ST_WHILE) {
        size_t start = c->len;
        compile_expr(c, s->expr);
        size_t jmp_exit = chunk_emit(c, OP_JMP_FALSE, 0);
        compile_stmt(c, s->body);
        chunk_emit(c, OP_JMP, (int64_t)start);
        c->code[jmp_exit].arg = (int64_t)c->len;
    } else if (s->kind == ST_FOR) {
        char end_name[32];
        snprintf(end_name, sizeof(end_name), "__end_%zu", c->len);
        int64_t end_slot = chunk_slot(c, end_name);
        int64_t i_slot = chunk_slot(c, s->name);
        compile_expr(c, s->expr2);
        chunk_emit(c, OP_STORE, end_slot);
        compile_expr(c, s->expr);
        chunk_emit(c, OP_STORE, i_slot);
        size_t start = c->len;
        chunk_emit(c, OP_LOAD, i_slot);
        chunk_emit(c, OP_LOAD, end_slot);
        chunk_emit(c, s->inclusive ? OP_LTE : OP_LT, 0);
        size_t jmp_exit = chunk_emit(c, OP_JMP_FALSE, 0);
        compile_stmt(c, s->body);
        chunk_emit(c, OP_LOAD, i_slot);
        chunk_emit(c, OP_CONST, chunk_const(c, val_int(1)));
        chunk_emit(c, OP_ADD, 0);
        chunk_emit(c, OP_STORE, i_slot);
        chunk_emit(c, OP_JMP, (int64_t)start);
        c->code[jmp_exit].arg = (int64_t)c->len;
    } else {
        ti_raise("CompileError", s->line, "Unsupported statement in bytecode VM (use 'run' mode)");
    }
}

static void run_bytecode(const Chunk *c) {
    Value stack[256];
    size_t sp = 0;
    Value *locals = (Value *)calloc(c->local_len ? c->local_len : 1, sizeof(Value));
    size_t ip = 0;
    uint64_t steps = 0;
    const uint64_t max_steps = 50000000ULL;

    while (ip < c->len) {
        if (++steps > max_steps) { free(locals); ti_raise("RuntimeError", 0, "VM step limit exceeded"); }
        Instr ins = c->code[ip++];
        switch (ins.op) {
            case OP_CONST: stack[sp++] = val_clone(c->consts[ins.arg]); break;
            case OP_LOAD: stack[sp++] = val_clone(locals[ins.arg]); break;
            case OP_STORE: val_free(locals[ins.arg]); locals[ins.arg] = stack[--sp]; break;
            case OP_POP: val_free(stack[--sp]); break;
            case OP_NEG: {
                Value v = stack[--sp];
                stack[sp++] = v.kind == VAL_INT ? val_int(checked_neg(v.as.i, 0)) : val_float(-v.as.f);
                break;
            }
            case OP_NOT: { Value v = stack[--sp]; bool r = !val_truthy(v); val_free(v); stack[sp++] = val_bool(r); break; }
            case OP_ADD: { Value b = stack[--sp], a = stack[--sp]; stack[sp++] = apply_add(a, b, 0); val_free(a); val_free(b); break; }
            case OP_SUB: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = (a.kind == VAL_INT && b.kind == VAL_INT)
                    ? val_int(checked_sub(a.as.i, b.as.i, 0))
                    : val_float((a.kind == VAL_INT ? (double)a.as.i : a.as.f) - (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_MUL: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = (a.kind == VAL_INT && b.kind == VAL_INT)
                    ? val_int(checked_mul(a.as.i, b.as.i, 0))
                    : val_float((a.kind == VAL_INT ? (double)a.as.i : a.as.f) * (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_DIV: {
                Value b = stack[--sp], a = stack[--sp];
                double db = b.kind == VAL_INT ? (double)b.as.i : b.as.f;
                if (db == 0.0) { free(locals); ti_raise("RuntimeError", 0, "Division by zero"); }
                stack[sp++] = val_float((a.kind == VAL_INT ? (double)a.as.i : a.as.f) / db);
                break;
            }
            case OP_MOD: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = val_int(checked_mod(a.as.i, b.as.i, 0));
                break;
            }
            case OP_LT: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = val_bool((a.kind == VAL_INT ? (double)a.as.i : a.as.f) < (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_LTE: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = val_bool((a.kind == VAL_INT ? (double)a.as.i : a.as.f) <= (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_GT: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = val_bool((a.kind == VAL_INT ? (double)a.as.i : a.as.f) > (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_GTE: {
                Value b = stack[--sp], a = stack[--sp];
                stack[sp++] = val_bool((a.kind == VAL_INT ? (double)a.as.i : a.as.f) >= (b.kind == VAL_INT ? (double)b.as.i : b.as.f));
                break;
            }
            case OP_EQ: { Value b = stack[--sp], a = stack[--sp]; stack[sp++] = val_bool(val_eq(a, b)); val_free(a); val_free(b); break; }
            case OP_NEQ: { Value b = stack[--sp], a = stack[--sp]; stack[sp++] = val_bool(!val_eq(a, b)); val_free(a); val_free(b); break; }
            case OP_JMP: ip = (size_t)ins.arg; break;
            case OP_JMP_FALSE: { Value v = stack[--sp]; if (!val_truthy(v)) ip = (size_t)ins.arg; val_free(v); break; }
            case OP_PRINT: { Value v = stack[--sp]; char *s = val_to_cstr(v); puts(s); free(s); val_free(v); break; }
            case OP_HALT: goto done;
        }
    }
done:
    for (size_t i = 0; i < sp; i++) val_free(stack[i]);
    for (size_t i = 0; i < c->local_len; i++) val_free(locals[i]);
    free(locals);
}

/* ---------------------------------------------------------------------------
 * Standalone .ti -> C11 Native Compiler (`emit` / `build` — zero Python!)
 * --------------------------------------------------------------------------- */

typedef struct {
    char *buf;
    size_t len;
    size_t cap;
} StrBuf;

static void sb_append(StrBuf *sb, const char *s) {
    size_t sl = strlen(s);
    if (sb->len + sl + 1 > sb->cap) {
        size_t ncap = sb->cap ? sb->cap * 2 : 1024;
        while (ncap < sb->len + sl + 1) ncap *= 2;
        sb->buf = (char *)realloc(sb->buf, ncap);
        if (!sb->buf) ti_raise("OutOfMemory", 0, "realloc failed");
        sb->cap = ncap;
    }
    memcpy(sb->buf + sb->len, s, sl + 1);
    sb->len += sl;
}

static void sb_append_i64(StrBuf *sb, int64_t v) {
    char tmp[32];
    snprintf(tmp, sizeof(tmp), "%lldLL", (long long)v);
    sb_append(sb, tmp);
}

static void sb_append_cstr(StrBuf *sb, const char *s) {
    sb_append(sb, "\"");
    for (const char *p = s; *p; p++) {
        if (*p == '\\') sb_append(sb, "\\\\");
        else if (*p == '"') sb_append(sb, "\\\"");
        else if (*p == '\n') sb_append(sb, "\\n");
        else if (*p == '\r') sb_append(sb, "\\r");
        else if (*p == '\t') sb_append(sb, "\\t");
        else { char c[2] = {*p, '\0'}; sb_append(sb, c); }
    }
    sb_append(sb, "\"");
}

static void sb_indent(StrBuf *sb, int n) {
    for (int i = 0; i < n; i++) sb_append(sb, "    ");
}

typedef struct {
    char *name;
    const char *ctype;
    bool is_mut;
} CTypeBinding;

typedef struct {
    CTypeBinding *items;
    size_t len;
    size_t cap;
} CTypeEnv;

typedef struct {
    char *name;
    char **fields;
    char **field_ctypes;
    size_t field_count;
} CStructDef;

typedef struct {
    CStructDef *items;
    size_t len;
    size_t cap;
} CStructReg;

static CStructReg *g_cg_structs = NULL;

static void cenv_set_ex(CTypeEnv *env, const char *name, const char *ctype, bool is_mut) {
    for (size_t i = env->len; i > 0; i--) {
        if (strcmp(env->items[i - 1].name, name) == 0) {
            env->items[i - 1].ctype = ctype;
            env->items[i - 1].is_mut = is_mut;
            return;
        }
    }
    if (env->len == env->cap) {
        env->cap = env->cap ? env->cap * 2 : 16;
        env->items = (CTypeBinding *)realloc(env->items, env->cap * sizeof(CTypeBinding));
        if (!env->items) { fprintf(stderr, "Out of memory\n"); exit(1); }
    }
    env->items[env->len].name = xstrdup(name);
    env->items[env->len].ctype = ctype;
    env->items[env->len].is_mut = is_mut;
    env->len++;
}

static const CTypeBinding *cenv_find(const CTypeEnv *env, const char *name) {
    if (!env) return NULL;
    for (size_t i = env->len; i > 0; i--) {
        if (strcmp(env->items[i - 1].name, name) == 0) return &env->items[i - 1];
    }
    return NULL;
}

static const char *cenv_get(const CTypeEnv *env, const char *name) {
    const CTypeBinding *b = cenv_find(env, name);
    return b ? b->ctype : NULL;
}

static void cenv_free(CTypeEnv *env) {
    for (size_t i = 0; i < env->len; i++) free(env->items[i].name);
    free(env->items);
    env->items = NULL;
    env->len = env->cap = 0;
}

static const CStructDef *cstruct_find(const CStructReg *reg, const char *name) {
    if (!reg || !name) return NULL;
    for (size_t i = 0; i < reg->len; i++) {
        if (strcmp(reg->items[i].name, name) == 0) return &reg->items[i];
    }
    return NULL;
}

static const char *cstruct_field_type(const CStructReg *reg, const char *sname, const char *fname) {
    const CStructDef *d = cstruct_find(reg, sname);
    if (!d) return NULL;
    for (size_t i = 0; i < d->field_count; i++) {
        if (strcmp(d->fields[i], fname) == 0) return d->field_ctypes[i];
    }
    return NULL;
}

static const char *ti_to_c_type(const char *ann) {
    if (!ann) return "int64_t";
    if (strcmp(ann, "int") == 0) return "int64_t";
    if (strcmp(ann, "float") == 0 || strcmp(ann, "num") == 0) return "double";
    if (strcmp(ann, "bool") == 0) return "bool";
    if (strcmp(ann, "str") == 0) return "const char *";
    if (strcmp(ann, "void") == 0 || strcmp(ann, "null") == 0) return "void";
    if (strcmp(ann, "Vec") == 0) return "TiVec_i64";
    if (strcmp(ann, "SVec") == 0) return "TiSVec";
    if (cstruct_find(g_cg_structs, ann)) return ann;
    return "int64_t";
}

static const char *infer_c_expr_type(Expr *e, const CTypeEnv *vars, const CTypeEnv *fns) {
    if (!e) return "int64_t";
    if (e->kind == EX_LIT) {
        if (e->lit.kind == VAL_FLOAT) return "double";
        if (e->lit.kind == VAL_BOOL) return "bool";
        if (e->lit.kind == VAL_STRING) return "const char *";
        return "int64_t";
    }
    if (e->kind == EX_VAR) {
        const char *vt = cenv_get(vars, e->name);
        return vt ? vt : "int64_t";
    }
    if (e->kind == EX_STRUCT_LIT) {
        return e->name;
    }
    if (e->kind == EX_FIELD) {
        const char *ot = infer_c_expr_type(e->left, vars, fns);
        const char *ft = cstruct_field_type(g_cg_structs, ot, e->name);
        return ft ? ft : "int64_t";
    }
    if (e->kind == EX_UNARY) {
        if (e->op == TK_NOT) return "bool";
        return infer_c_expr_type(e->left, vars, fns);
    }
    if (e->kind == EX_CALL) {
        if (strcmp(e->name, "clock") == 0 || strcmp(e->name, "clock_ms") == 0) return "double";
        if (strcmp(e->name, "env") == 0 || strcmp(e->name, "fs_read") == 0 ||
            strcmp(e->name, "kerydb_ping") == 0 || strcmp(e->name, "kerydb_send") == 0 ||
            strcmp(e->name, "kerydb_sql") == 0 || strcmp(e->name, "kerydb_get") == 0) return "const char *";
        if (strcmp(e->name, "fs_write") == 0 || strcmp(e->name, "kerydb_set") == 0) return "bool";
        if (strcmp(e->name, "vec_new") == 0) return "TiVec_i64";
        if (strcmp(e->name, "svec_new") == 0) return "TiSVec";
        if (strcmp(e->name, "substr") == 0 || strcmp(e->name, "chr") == 0 ||
            strcmp(e->name, "int_to_str") == 0 || strcmp(e->name, "args_get") == 0 ||
            strcmp(e->name, "svec_get") == 0) return "const char *";
        if (strcmp(e->name, "char_at") == 0 || strcmp(e->name, "args_len") == 0 ||
            strcmp(e->name, "shell") == 0 || strcmp(e->name, "svec_len") == 0) return "int64_t";
        if (strcmp(e->name, "svec_push") == 0) return "void";
        if (strcmp(e->name, "vec_len") == 0 || strcmp(e->name, "vec_get") == 0 ||
            strcmp(e->name, "len") == 0) return "int64_t";
        if (strcmp(e->name, "vec_push") == 0 || strcmp(e->name, "vec_set") == 0) return "void";
        const char *ft = cenv_get(fns, e->name);
        if (ft) return ft;
        return "int64_t";
    }
    if (e->kind == EX_BIN) {
        if (e->op == TK_SLASH) return "double";
        if (e->op == TK_EQEQ || e->op == TK_NEQ || e->op == TK_LT ||
            e->op == TK_LTE || e->op == TK_GT || e->op == TK_GTE ||
            e->op == TK_AND || e->op == TK_OR) return "bool";
        const char *lt = infer_c_expr_type(e->left, vars, fns);
        const char *rt = infer_c_expr_type(e->right, vars, fns);
        if (e->op == TK_PLUS && (strcmp(lt, "const char *") == 0 || strcmp(rt, "const char *") == 0))
            return "const char *";
        if (strcmp(lt, "double") == 0 || strcmp(rt, "double") == 0)
            return "double";
    }
    return "int64_t";
}

static void emit_c_expr(StrBuf *sb, Expr *e, const CTypeEnv *vars, const CTypeEnv *fns) {
    switch (e->kind) {
        case EX_LIT:
            if (e->lit.kind == VAL_INT) { sb_append(sb, "((int64_t)"); sb_append_i64(sb, e->lit.as.i); sb_append(sb, ")"); }
            else if (e->lit.kind == VAL_FLOAT) { char tmp[64]; snprintf(tmp, sizeof(tmp), "%g", e->lit.as.f); sb_append(sb, tmp); }
            else if (e->lit.kind == VAL_BOOL) sb_append(sb, e->lit.as.b ? "true" : "false");
            else if (e->lit.kind == VAL_STRING) sb_append_cstr(sb, e->lit.as.s);
            else sb_append(sb, "0");
            break;
        case EX_VAR: sb_append(sb, e->name); break;
        case EX_STRUCT_LIT:
            sb_append(sb, "((");
            sb_append(sb, e->name);
            sb_append(sb, "){ ");
            for (size_t i = 0; i < e->argc; i++) {
                if (i > 0) sb_append(sb, ", ");
                sb_append(sb, ".");
                sb_append(sb, e->field_names[i]);
                sb_append(sb, " = ");
                emit_c_expr(sb, e->args[i], vars, fns);
            }
            sb_append(sb, " })");
            break;
        case EX_FIELD:
            sb_append(sb, "(");
            emit_c_expr(sb, e->left, vars, fns);
            sb_append(sb, ".");
            sb_append(sb, e->name);
            sb_append(sb, ")");
            break;
        case EX_UNARY:
            sb_append(sb, e->op == TK_MINUS ? "(-(" : "(!(");
            emit_c_expr(sb, e->left, vars, fns);
            sb_append(sb, "))");
            break;
        case EX_BIN: {
            const char *lt = infer_c_expr_type(e->left, vars, fns);
            const char *rt = infer_c_expr_type(e->right, vars, fns);
            if (e->op == TK_PLUS && (strcmp(lt, "const char *") == 0 || strcmp(rt, "const char *") == 0)) {
                sb_append(sb, "ti_str_concat(");
                emit_c_expr(sb, e->left, vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->right, vars, fns);
                sb_append(sb, ")");
                break;
            }
            if ((e->op == TK_EQEQ || e->op == TK_NEQ) &&
                strcmp(lt, "const char *") == 0 && strcmp(rt, "const char *") == 0) {
                sb_append(sb, "(strcmp(");
                emit_c_expr(sb, e->left, vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->right, vars, fns);
                sb_append(sb, e->op == TK_EQEQ ? ") == 0)" : ") != 0)");
                break;
            }
            const char *op = "+";
            switch (e->op) {
                case TK_PLUS: op = "+"; break;
                case TK_MINUS: op = "-"; break;
                case TK_STAR: op = "*"; break;
                case TK_SLASH: op = "/"; break;
                case TK_PERCENT: op = "%"; break;
                case TK_EQEQ: op = "=="; break;
                case TK_NEQ: op = "!="; break;
                case TK_LT: op = "<"; break;
                case TK_LTE: op = "<="; break;
                case TK_GT: op = ">"; break;
                case TK_GTE: op = ">="; break;
                case TK_AND: op = "&&"; break;
                case TK_OR: op = "||"; break;
                default: break;
            }
            if (e->op == TK_SLASH) {
                sb_append(sb, "((double)(");
                emit_c_expr(sb, e->left, vars, fns);
                sb_append(sb, ") / (double)(");
                emit_c_expr(sb, e->right, vars, fns);
                sb_append(sb, "))");
            } else {
                sb_append(sb, "(");
                emit_c_expr(sb, e->left, vars, fns);
                sb_append(sb, " ");
                sb_append(sb, op);
                sb_append(sb, " ");
                emit_c_expr(sb, e->right, vars, fns);
                sb_append(sb, ")");
            }
            break;
        }
        case EX_CALL:
            if (strcmp(e->name, "clock") == 0 || strcmp(e->name, "clock_ms") == 0) {
                sb_append(sb, "ti_clock_ms()");
            } else if (strcmp(e->name, "len") == 0 && e->argc == 1) {
                sb_append(sb, "((int64_t)strlen(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, "))");
            } else if (strcmp(e->name, "vec_new") == 0) {
                sb_append(sb, "ti_vec_i64_new()");
            } else if (strcmp(e->name, "vec_push") == 0 && e->argc == 2) {
                sb_append(sb, "ti_vec_i64_push(&");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[1], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "vec_len") == 0 && e->argc == 1) {
                sb_append(sb, "((int64_t)");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ".len)");
            } else if (strcmp(e->name, "vec_set") == 0 && e->argc == 3) {
                char lbuf[16];
                snprintf(lbuf, sizeof(lbuf), "%d", e->line);
                sb_append(sb, "ti_vec_i64_set(&");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[1], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[2], vars, fns);
                sb_append(sb, ", ");
                sb_append(sb, lbuf);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "vec_get") == 0 && e->argc == 2) {
                char lbuf[16];
                snprintf(lbuf, sizeof(lbuf), "%d", e->line);
                sb_append(sb, "ti_vec_i64_get(&");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[1], vars, fns);
                sb_append(sb, ", ");
                sb_append(sb, lbuf);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "fs_write") == 0 && e->argc == 2) {
                sb_append(sb, "ti_fs_write(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[1], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "fs_read") == 0 && e->argc == 1) {
                sb_append(sb, "ti_fs_read(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "char_at") == 0 && e->argc == 2) {
                sb_append(sb, "ti_char_at("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[1], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "substr") == 0 && e->argc == 3) {
                sb_append(sb, "ti_substr("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[1], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[2], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "chr") == 0 && e->argc == 1) {
                sb_append(sb, "ti_chr("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "int_to_str") == 0 && e->argc == 1) {
                sb_append(sb, "ti_int_to_str("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "args_len") == 0) {
                sb_append(sb, "ti_args_len()");
            } else if (strcmp(e->name, "args_get") == 0 && e->argc == 1) {
                sb_append(sb, "ti_args_get("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "shell") == 0 && e->argc == 1) {
                sb_append(sb, "ti_shell("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "gcc_build") == 0 && e->argc == 2) {
                sb_append(sb, "ti_gcc_build("); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[1], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "svec_new") == 0) {
                sb_append(sb, "ti_svec_new()");
            } else if (strcmp(e->name, "svec_push") == 0 && e->argc == 2) {
                sb_append(sb, "ti_svec_push(&"); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[1], vars, fns); sb_append(sb, ")");
            } else if (strcmp(e->name, "svec_len") == 0 && e->argc == 1) {
                sb_append(sb, "((int64_t)"); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ".len)");
            } else if (strcmp(e->name, "svec_get") == 0 && e->argc == 2) {
                char lbuf[16]; snprintf(lbuf, sizeof(lbuf), "%d", e->line);
                sb_append(sb, "ti_svec_get(&"); emit_c_expr(sb, e->args[0], vars, fns); sb_append(sb, ", "); emit_c_expr(sb, e->args[1], vars, fns); sb_append(sb, ", "); sb_append(sb, lbuf); sb_append(sb, ")");
            } else if (strcmp(e->name, "kerydb_ping") == 0) {
                sb_append(sb, "ti_kerydb_ping()");
            } else if (strcmp(e->name, "kerydb_send") == 0 && e->argc == 1) {
                sb_append(sb, "ti_kerydb_send(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "kerydb_sql") == 0 && e->argc == 1) {
                sb_append(sb, "ti_kerydb_sql(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "kerydb_get") == 0 && e->argc == 1) {
                sb_append(sb, "ti_kerydb_get(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "kerydb_set") == 0 && e->argc == 2) {
                sb_append(sb, "ti_kerydb_set(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                emit_c_expr(sb, e->args[1], vars, fns);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "env") == 0 && e->argc >= 1) {
                sb_append(sb, "ti_env(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                if (e->argc >= 2) emit_c_expr(sb, e->args[1], vars, fns);
                else sb_append(sb, "\"\"");
                sb_append(sb, ")");
            } else if (strcmp(e->name, "assert") == 0 && e->argc >= 1) {
                char lbuf[16];
                snprintf(lbuf, sizeof(lbuf), "%d", e->line);
                sb_append(sb, "ti_assert(");
                emit_c_expr(sb, e->args[0], vars, fns);
                sb_append(sb, ", ");
                if (e->argc >= 2) emit_c_expr(sb, e->args[1], vars, fns);
                else sb_append(sb, "\"Assertion failed\"");
                sb_append(sb, ", ");
                sb_append(sb, lbuf);
                sb_append(sb, ")");
            } else if (strcmp(e->name, "print") == 0) {
                if (e->argc == 0) { sb_append(sb, "puts(\"\")"); break; }
                sb_append(sb, "printf(\"");
                for (size_t i = 0; i < e->argc; i++) {
                    if (i > 0) sb_append(sb, " ");
                    const char *t = infer_c_expr_type(e->args[i], vars, fns);
                    if (strcmp(t, "double") == 0) sb_append(sb, "%g");
                    else if (strcmp(t, "const char *") == 0) sb_append(sb, "%s");
                    else if (strcmp(t, "bool") == 0) sb_append(sb, "%s");
                    else sb_append(sb, "%\" PRId64 \"");
                }
                sb_append(sb, "\\n\"");
                for (size_t i = 0; i < e->argc; i++) {
                    sb_append(sb, ", ");
                    const char *t = infer_c_expr_type(e->args[i], vars, fns);
                    if (strcmp(t, "bool") == 0) {
                        sb_append(sb, "(");
                        emit_c_expr(sb, e->args[i], vars, fns);
                        sb_append(sb, " ? \"true\" : \"false\")");
                    } else {
                        emit_c_expr(sb, e->args[i], vars, fns);
                    }
                }
                sb_append(sb, ")");
            } else {
                sb_append(sb, e->name);
                sb_append(sb, "(");
                for (size_t i = 0; i < e->argc; i++) {
                    if (i > 0) sb_append(sb, ", ");
                    emit_c_expr(sb, e->args[i], vars, fns);
                }
                sb_append(sb, ")");
            }
            break;
    }
}

static void emit_c_stmt(StrBuf *sb, Stmt *s, int indent, CTypeEnv *vars, const CTypeEnv *fns) {
    switch (s->kind) {
        case ST_LET: {
            const char *ctype = s->type_ann ? ti_to_c_type(s->type_ann) : infer_c_expr_type(s->expr, vars, fns);
            cenv_set_ex(vars, s->name, ctype, s->is_mut);
            sb_indent(sb, indent);
            sb_append(sb, ctype);
            sb_append(sb, " ");
            sb_append(sb, s->name);
            sb_append(sb, " = ");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ";\n");
            break;
        }
        case ST_ASSIGN: {
            const CTypeBinding *b = cenv_find(vars, s->name);
            if (b && !b->is_mut) {
                char msg[128];
                snprintf(msg, sizeof(msg), "Cannot mutate immutable variable '%s' (use 'let mut')", s->name);
                ti_raise("TypeError", s->line, msg);
            }
            const char *vt = b ? b->ctype : NULL;
            sb_indent(sb, indent);
            if (s->op == TK_PLUSEQ && vt && strcmp(vt, "const char *") == 0) {
                sb_append(sb, s->name);
                sb_append(sb, " = ti_str_concat(");
                sb_append(sb, s->name);
                sb_append(sb, ", ");
                emit_c_expr(sb, s->expr, vars, fns);
                sb_append(sb, ");\n");
                break;
            }
            const char *op = "=";
            if (s->op == TK_PLUSEQ) op = "+=";
            else if (s->op == TK_MINUSEQ) op = "-=";
            else if (s->op == TK_STAREQ) op = "*=";
            else if (s->op == TK_SLASHEQ) op = "/=";
            else if (s->op == TK_PERCENTEQ) op = "%=";
            sb_append(sb, s->name);
            sb_append(sb, " ");
            sb_append(sb, op);
            sb_append(sb, " ");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ";\n");
            break;
        }
        case ST_FIELD_ASSIGN: {
            const CTypeBinding *b = cenv_find(vars, s->name);
            if (b && !b->is_mut) {
                char msg[128];
                snprintf(msg, sizeof(msg), "Cannot mutate field of immutable struct '%s' (use 'let mut')", s->name);
                ti_raise("TypeError", s->line, msg);
            }
            const char *ft = b ? cstruct_field_type(g_cg_structs, b->ctype, s->type_ann) : NULL;
            sb_indent(sb, indent);
            if (s->op == TK_PLUSEQ && ft && strcmp(ft, "const char *") == 0) {
                sb_append(sb, s->name);
                sb_append(sb, ".");
                sb_append(sb, s->type_ann);
                sb_append(sb, " = ti_str_concat(");
                sb_append(sb, s->name);
                sb_append(sb, ".");
                sb_append(sb, s->type_ann);
                sb_append(sb, ", ");
                emit_c_expr(sb, s->expr, vars, fns);
                sb_append(sb, ");\n");
                break;
            }
            const char *op = "=";
            if (s->op == TK_PLUSEQ) op = "+=";
            else if (s->op == TK_MINUSEQ) op = "-=";
            else if (s->op == TK_STAREQ) op = "*=";
            else if (s->op == TK_SLASHEQ) op = "/=";
            else if (s->op == TK_PERCENTEQ) op = "%=";
            sb_append(sb, s->name);
            sb_append(sb, ".");
            sb_append(sb, s->type_ann);
            sb_append(sb, " ");
            sb_append(sb, op);
            sb_append(sb, " ");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ";\n");
            break;
        }
        case ST_EXPR:
            sb_indent(sb, indent);
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ";\n");
            break;
        case ST_BLOCK:
            sb_indent(sb, indent);
            sb_append(sb, "{\n");
            for (size_t i = 0; i < s->stmt_count; i++) emit_c_stmt(sb, s->stmts[i], indent + 1, vars, fns);
            sb_indent(sb, indent);
            sb_append(sb, "}\n");
            break;
        case ST_IF:
            sb_indent(sb, indent);
            sb_append(sb, "if (");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ") {\n");
            for (size_t i = 0; i < s->body->stmt_count; i++) emit_c_stmt(sb, s->body->stmts[i], indent + 1, vars, fns);
            sb_indent(sb, indent);
            sb_append(sb, "}");
            if (s->else_branch) {
                sb_append(sb, " else ");
                if (s->else_branch->kind == ST_IF) {
                    emit_c_stmt(sb, s->else_branch, 0, vars, fns);
                } else {
                    sb_append(sb, "{\n");
                    for (size_t i = 0; i < s->else_branch->stmt_count; i++) emit_c_stmt(sb, s->else_branch->stmts[i], indent + 1, vars, fns);
                    sb_indent(sb, indent);
                    sb_append(sb, "}\n");
                }
            } else {
                sb_append(sb, "\n");
            }
            break;
        case ST_WHILE:
            sb_indent(sb, indent);
            sb_append(sb, "while (");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, ") {\n");
            for (size_t i = 0; i < s->body->stmt_count; i++) emit_c_stmt(sb, s->body->stmts[i], indent + 1, vars, fns);
            sb_indent(sb, indent);
            sb_append(sb, "}\n");
            break;
        case ST_FOR:
            cenv_set_ex(vars, s->name, "int64_t", false);
            sb_indent(sb, indent);
            sb_append(sb, "for (int64_t ");
            sb_append(sb, s->name);
            sb_append(sb, " = ");
            emit_c_expr(sb, s->expr, vars, fns);
            sb_append(sb, "; ");
            sb_append(sb, s->name);
            sb_append(sb, s->inclusive ? " <= " : " < ");
            emit_c_expr(sb, s->expr2, vars, fns);
            sb_append(sb, "; ");
            sb_append(sb, s->name);
            sb_append(sb, "++) {\n");
            for (size_t i = 0; i < s->body->stmt_count; i++) emit_c_stmt(sb, s->body->stmts[i], indent + 1, vars, fns);
            sb_indent(sb, indent);
            sb_append(sb, "}\n");
            break;
        case ST_RETURN:
            sb_indent(sb, indent);
            if (s->expr) { sb_append(sb, "return "); emit_c_expr(sb, s->expr, vars, fns); sb_append(sb, ";\n"); }
            else sb_append(sb, "return;\n");
            break;
        case ST_BREAK: sb_indent(sb, indent); sb_append(sb, "break;\n"); break;
        case ST_CONTINUE: sb_indent(sb, indent); sb_append(sb, "continue;\n"); break;
        case ST_FN:
        case ST_STRUCT:
        case ST_EXTERN:
            break;
    }
}

static char *emit_c_program(Stmt **prog, size_t len) {
    StrBuf sb = {0};
    CStructReg structs = {0};
    CTypeEnv fns = {0};
    g_cg_structs = &structs;

    /* Pass 1: register structs */
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind == ST_STRUCT) {
            Stmt *sd = prog[i];
            if (structs.len == structs.cap) {
                structs.cap = structs.cap ? structs.cap * 2 : 8;
                structs.items = (CStructDef *)realloc(structs.items, structs.cap * sizeof(CStructDef));
                if (!structs.items) { fprintf(stderr, "Out of memory\n"); exit(1); }
            }
            CStructDef *d = &structs.items[structs.len++];
            d->name = sd->name;
            d->fields = sd->params;
            d->field_ctypes = (char **)malloc(sd->param_count * sizeof(char *));
            d->field_count = sd->param_count;
            for (size_t j = 0; j < sd->param_count; j++) {
                d->field_ctypes[j] = (char *)ti_to_c_type(sd->param_types[j]);
            }
        }
    }

    /* Pass 2: register extern & user functions */
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind == ST_FN || prog[i]->kind == ST_EXTERN) {
            cenv_set_ex(&fns, prog[i]->name, ti_to_c_type(prog[i]->ret_type), false);
        }
    }

    sb_append(&sb,
        "#define _POSIX_C_SOURCE 200809L\n"
        "#include <inttypes.h>\n"
        "#include <stdbool.h>\n"
        "#include <stdint.h>\n"
        "#include <stdio.h>\n"
        "#include <stdlib.h>\n"
        "#include <string.h>\n"
        "#include <sys/socket.h>\n"
        "#include <sys/un.h>\n"
        "#include <sys/wait.h>\n#include <unistd.h>\n"
        "#include <time.h>\n"
        "#if defined(__GNUC__) || defined(__clang__)\n"
        "#define TI_UNUSED __attribute__((unused))\n"
        "#else\n"
        "#define TI_UNUSED\n"
        "#endif\n"
        "typedef struct { void **ptrs; size_t len, cap; } TiArena;\n"
        "static TiArena g_ti_arena = {0};\n"
        "TI_UNUSED static void *ti_alloc(size_t n) {\n"
        "    void *p = malloc(n ? n : 1);\n"
        "    if (!p) { fprintf(stderr, \"OutOfMemory\\n\"); exit(1); }\n"
        "    if (g_ti_arena.len == g_ti_arena.cap) {\n"
        "        size_t nc = g_ti_arena.cap ? g_ti_arena.cap * 2 : 32;\n"
        "        void **np = (void **)realloc(g_ti_arena.ptrs, nc * sizeof(void *));\n"
        "        if (!np) exit(1);\n"
        "        g_ti_arena.ptrs = np; g_ti_arena.cap = nc;\n"
        "    }\n"
        "    g_ti_arena.ptrs[g_ti_arena.len++] = p;\n"
        "    return p;\n"
        "}\n"
        "TI_UNUSED static void ti_arena_free(void) {\n"
        "    for (size_t i = 0; i < g_ti_arena.len; i++) free(g_ti_arena.ptrs[i]);\n"
        "    free(g_ti_arena.ptrs); g_ti_arena.ptrs = NULL; g_ti_arena.len = g_ti_arena.cap = 0;\n"
        "}\n"
        "TI_UNUSED static double ti_clock_ms(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6; }\n"
        "TI_UNUSED static void ti_assert(bool c, const char *m, int l) { if (!c) { fprintf(stderr, \"AssertionError (line %d): %s\\n\", l, m); ti_arena_free(); exit(1); } }\n"
        "TI_UNUSED static const char *ti_env(const char *k, const char *d) { const char *v = getenv(k); return v ? v : d; }\n"
        "TI_UNUSED static const char *ti_str_concat(const char *a, const char *b) {\n"
        "    if (!a) a = \"\";\n"
        "    if (!b) b = \"\";\n"
        "    size_t la = strlen(a), lb = strlen(b);\n"
        "    char *r = (char *)ti_alloc(la + lb + 1);\n"
        "    memcpy(r, a, la); memcpy(r + la, b, lb + 1);\n"
        "    return r;\n"
        "}\n"
        "typedef struct { int64_t *data; size_t len, cap; } TiVec_i64;\n"
        "TI_UNUSED static TiVec_i64 ti_vec_i64_new(void) { TiVec_i64 v = {0}; return v; }\n"
        "TI_UNUSED static void ti_vec_i64_push(TiVec_i64 *v, int64_t x) {\n"
        "    if (v->len == v->cap) {\n"
        "        v->cap = v->cap ? v->cap * 2 : 8;\n"
        "        v->data = (int64_t *)realloc(v->data, v->cap * sizeof(int64_t));\n"
        "        if (!v->data) exit(1);\n"
        "    }\n"
        "    v->data[v->len++] = x;\n"
        "}\n"
        "TI_UNUSED static void ti_vec_i64_set(TiVec_i64 *v, int64_t i, int64_t x, int l) {\n"
        "    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, \"IndexError (line %d): %\" PRId64 \" out of bounds\\n\", l, i); ti_arena_free(); exit(1); }\n"
        "    v->data[i] = x;\n"
        "}\n"
        "TI_UNUSED static int64_t ti_vec_i64_get(const TiVec_i64 *v, int64_t i, int l) {\n"
        "    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, \"IndexError (line %d): %\" PRId64 \" out of bounds\\n\", l, i); ti_arena_free(); exit(1); }\n"
        "    return v->data[i];\n"
        "}\n"
        "TI_UNUSED static bool ti_fs_write(const char *p, const char *c) {\n"
        "    FILE *f = fopen(p, \"wb\"); if (!f) return false;\n"
        "    size_t n = fwrite(c, 1, strlen(c), f); fclose(f); return n == strlen(c);\n"
        "}\n"
        "TI_UNUSED static const char *ti_fs_read(const char *p) {\n"
        "    FILE *f = fopen(p, \"rb\"); if (!f) return \"\";\n"
        "    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);\n"
        "    char *b = (char *)ti_alloc((size_t)(sz > 0 ? sz : 0) + 1);\n"
        "    size_t rn = sz > 0 ? fread(b, 1, (size_t)sz, f) : 0; b[rn] = '\\0'; fclose(f); return b;\n"
        "}\n"
        );
    sb_append(&sb,
        "static int g_ti_argc = 0; static char **g_ti_argv = NULL;\n"
        "TI_UNUSED static int64_t ti_args_len(void) { return (int64_t)g_ti_argc; }\n"
        "TI_UNUSED static const char *ti_args_get(int64_t i) { return (i >= 0 && i < g_ti_argc) ? g_ti_argv[i] : \"\"; }\n"
        "TI_UNUSED static int64_t ti_shell(const char *cmd) { return (int64_t)system(cmd ? cmd : \"\"); }\n"
    );
    sb_append(&sb,
        "TI_UNUSED static int64_t ti_gcc_build(const char *src_c, const char *out_exe) {\n"
        "    pid_t pid = fork();\n"
        "    if (pid == 0) { char *argv[7]; argv[0] = (char *)\"gcc\"; argv[1] = (char *)\"-std=c11\"; argv[2] = (char *)\"-O2\"; argv[3] = (char *)src_c; argv[4] = (char *)\"-o\"; argv[5] = (char *)out_exe; argv[6] = NULL; execvp(\"gcc\", argv); _exit(127); }\n"
        "    if (pid < 0) return -1;\n"
        "    int st = 0; waitpid(pid, &st, 0); return WIFEXITED(st) ? (int64_t)WEXITSTATUS(st) : -1;\n"
        "}\n"
        "TI_UNUSED static int64_t ti_char_at(const char *s, int64_t i) {\n"
        "    if (!s || i < 0) return -1;\n"
        "    size_t n = strlen(s);\n"
        "    return ((size_t)i < n) ? (int64_t)(unsigned char)s[i] : -1;\n"
        "}\n"
        "TI_UNUSED static const char *ti_substr(const char *s, int64_t start, int64_t count) {\n"
        "    if (!s || count <= 0) return \"\";\n"
        "    size_t n = strlen(s);\n"
        "    if (start < 0) start = 0;\n"
        "    if ((size_t)start >= n) return \"\";\n"
        "    size_t avail = n - (size_t)start;\n"
        "    size_t take = ((size_t)count < avail) ? (size_t)count : avail;\n"
        "    char *r = (char *)ti_alloc(take + 1);\n"
        "    memcpy(r, s + start, take); r[take] = '\\0';\n"
        "    return r;\n"
        "}\n"
        "TI_UNUSED static const char *ti_chr(int64_t c) {\n"
        "    char *r = (char *)ti_alloc(2);\n"
        "    r[0] = (char)c; r[1] = '\\0';\n"
        "    return r;\n"
        "}\n"
        "TI_UNUSED static const char *ti_int_to_str(int64_t v) {\n"
        "    char *r = (char *)ti_alloc(32);\n"
        "    snprintf(r, 32, \"%\" PRId64, v);\n"
        "    return r;\n"
        "}\n"
        "typedef struct { const char **data; size_t len, cap; } TiSVec;\n"
        "TI_UNUSED static TiSVec ti_svec_new(void) { TiSVec v = {0}; return v; }\n"
        "TI_UNUSED static void ti_svec_push(TiSVec *v, const char *s) {\n"
        "    if (v->len == v->cap) {\n"
        "        v->cap = v->cap ? v->cap * 2 : 16;\n"
        "        v->data = (const char **)realloc(v->data, v->cap * sizeof(const char *));\n"
        "        if (!v->data) exit(1);\n"
        "    }\n"
        "    v->data[v->len++] = s ? s : \"\";\n"
        "}\n"
        "TI_UNUSED static const char *ti_svec_get(const TiSVec *v, int64_t i, int l) {\n"
        "    if (i < 0 || (size_t)i >= v->len) { fprintf(stderr, \"IndexError (line %d): %\" PRId64 \" out of bounds\\n\", l, i); ti_arena_free(); exit(1); }\n"
        "    return v->data[i];\n"
        "}\n"
        "TI_UNUSED static const char *ti_kerydb_ipc(const char *cmd) {\n"
        "    const char *sock_path = getenv(\"KERYDB_SOCK\");\n"
        "    if (!sock_path || !sock_path[0]) sock_path = \"/tmp/kerydb.sock\";\n"
        "    int fd = socket(AF_UNIX, SOCK_STREAM, 0);\n"
        "    if (fd < 0) return \"\";\n"
        "    struct sockaddr_un addr;\n"
        "    memset(&addr, 0, sizeof(addr));\n"
        "    addr.sun_family = AF_UNIX;\n"
        "    strncpy(addr.sun_path, sock_path, sizeof(addr.sun_path) - 1);\n"
        "    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { close(fd); return NULL; }\n"
        "    if (cmd && cmd[0]) {\n"
        "        size_t cl = strlen(cmd);\n"
        "        ssize_t w1 = write(fd, cmd, cl); (void)w1;\n"
        "    }\n"
        "    ssize_t w2 = write(fd, \"\\n\", 1); (void)w2;\n"
        "    size_t cap = 1024, len = 0;\n"
        "    char *buf = (char *)malloc(cap);\n"
        "    if (!buf) { close(fd); exit(1); }\n"
        "    for (;;) {\n"
        "        if (len + 256 >= cap) { cap *= 2; buf = (char *)realloc(buf, cap); if (!buf) { close(fd); exit(1); } }\n"
        "        ssize_t n = read(fd, buf + len, cap - len - 1);\n"
        "        if (n <= 0) break;\n"
        "        len += (size_t)n;\n"
        "        if (len > 0 && buf[len - 1] == '\\n') { len--; break; }\n"
        "    }\n"
        "    close(fd);\n"
        "    char *out = (char *)ti_alloc(len + 1);\n"
        "    memcpy(out, buf, len); out[len] = '\\0';\n"
        "    free(buf);\n"
        "    return out;\n"
        "}\n"
        "TI_UNUSED static const char *ti_kerydb_ping(void) {\n"
        "    const char *r = ti_kerydb_ipc(\"PING\");\n"
        "    return r ? r : \"kerydb:offline\";\n"
        "}\n"
        "TI_UNUSED static const char *ti_kerydb_send(const char *cmd) {\n"
        "    const char *r = ti_kerydb_ipc(cmd);\n"
        "    return r ? r : \"\";\n"
        "}\n"
        "TI_UNUSED static const char *ti_kerydb_sql(const char *q) {\n"
        "    const char *r = ti_kerydb_ipc(ti_str_concat(\"SQL \", q));\n"
        "    return r ? r : \"\";\n"
        "}\n"
        "TI_UNUSED static const char *ti_kerydb_get(const char *k) {\n"
        "    const char *r = ti_kerydb_ipc(ti_str_concat(\"GET \", k));\n"
        "    return r ? r : \"\";\n"
        "}\n"
        "TI_UNUSED static bool ti_kerydb_set(const char *k, const char *v) {\n"
        "    const char *cmd = ti_str_concat(ti_str_concat(\"SET \", k), ti_str_concat(\" \", v));\n"
        "    const char *r = ti_kerydb_ipc(cmd);\n"
        "    return r && strncmp(r, \"OK\", 2) == 0;\n"
        "}\n\n"
    );

    /* Emit struct typedefs */
    for (size_t i = 0; i < structs.len; i++) {
        CStructDef *d = &structs.items[i];
        sb_append(&sb, "typedef struct {\n");
        for (size_t j = 0; j < d->field_count; j++) {
            sb_append(&sb, "    ");
            sb_append(&sb, d->field_ctypes[j]);
            sb_append(&sb, " ");
            sb_append(&sb, d->fields[j]);
            sb_append(&sb, ";\n");
        }
        sb_append(&sb, "} ");
        sb_append(&sb, d->name);
        sb_append(&sb, ";\n\n");
    }

    /* Emit extern fn declarations */
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind == ST_EXTERN) {
            Stmt *ex = prog[i];
            sb_append(&sb, "extern ");
            sb_append(&sb, ti_to_c_type(ex->ret_type));
            sb_append(&sb, " ");
            sb_append(&sb, ex->name);
            sb_append(&sb, "(");
            if (ex->param_count == 0) sb_append(&sb, "void");
            for (size_t j = 0; j < ex->param_count; j++) {
                if (j > 0) sb_append(&sb, ", ");
                sb_append(&sb, ti_to_c_type(ex->param_types[j]));
                sb_append(&sb, " ");
                sb_append(&sb, ex->params[j]);
            }
            sb_append(&sb, ");\n");
        }
    }
    sb_append(&sb, "\n");

    /* Emit forward declarations for mutual recursion */
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind == ST_FN) {
            Stmt *fn = prog[i];
            sb_append(&sb, "static ");
            sb_append(&sb, ti_to_c_type(fn->ret_type));
            sb_append(&sb, " ");
            sb_append(&sb, fn->name);
            sb_append(&sb, "(");
            if (fn->param_count == 0) sb_append(&sb, "void");
            for (size_t j = 0; j < fn->param_count; j++) {
                if (j > 0) sb_append(&sb, ", ");
                sb_append(&sb, ti_to_c_type(fn->param_types[j]));
                sb_append(&sb, " ");
                sb_append(&sb, fn->params[j]);
            }
            sb_append(&sb, ");\n");
        }
    }
    sb_append(&sb, "\n");

    /* Emit user functions */
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind == ST_FN) {
            Stmt *fn = prog[i];
            CTypeEnv fn_vars = {0};
            sb_append(&sb, "static ");
            sb_append(&sb, ti_to_c_type(fn->ret_type));
            sb_append(&sb, " ");
            sb_append(&sb, fn->name);
            sb_append(&sb, "(");
            if (fn->param_count == 0) sb_append(&sb, "void");
            for (size_t j = 0; j < fn->param_count; j++) {
                const char *pt = ti_to_c_type(fn->param_types[j]);
                cenv_set_ex(&fn_vars, fn->params[j], pt, false);
                if (j > 0) sb_append(&sb, ", ");
                sb_append(&sb, pt);
                sb_append(&sb, " ");
                sb_append(&sb, fn->params[j]);
            }
            sb_append(&sb, ") {\n");
            for (size_t j = 0; j < fn->body->stmt_count; j++) emit_c_stmt(&sb, fn->body->stmts[j], 1, &fn_vars, &fns);
            sb_append(&sb, "}\n\n");
            cenv_free(&fn_vars);
        }
    }

    CTypeEnv main_vars = {0};
    sb_append(&sb, "int main(int argc, char **argv) {\n    g_ti_argc = argc; g_ti_argv = argv;\n");
    for (size_t i = 0; i < len; i++) {
        if (prog[i]->kind != ST_FN && prog[i]->kind != ST_STRUCT && prog[i]->kind != ST_EXTERN) {
            emit_c_stmt(&sb, prog[i], 1, &main_vars, &fns);
        }
    }
    sb_append(&sb, "    ti_arena_free();\n    return 0;\n}\n");

    for (size_t i = 0; i < structs.len; i++) free(structs.items[i].field_ctypes);
    free(structs.items);
    g_cg_structs = NULL;
    cenv_free(&main_vars);
    cenv_free(&fns);
    return sb.buf;
}

static bool build_native_exe(Stmt **prog, size_t len, const char *out_path) {
    char *c_code = emit_c_program(prog, len);
    const char *tdir = getenv("TMPDIR");
    if (!tdir || !tdir[0]) tdir = "/tmp";
    static char tmp_c[512];
    snprintf(tmp_c, sizeof(tmp_c), "%s/titanium_build_tmp.c", tdir);
    FILE *f = fopen(tmp_c, "wb");
    if (!f) { free(c_code); ti_raise("FileError", 0, "Cannot write temp C file"); }
    fwrite(c_code, 1, strlen(c_code), f);
    fclose(f);
    free(c_code);

    char cmd[2048];
    snprintf(cmd, sizeof(cmd), "gcc -std=c11 -O2 %s -o %s -lm", tmp_c, out_path);
    int rc = system(cmd);
    remove(tmp_c);
    if (rc != 0) {
        fprintf(stderr, "BuildError: gcc failed (exit %d)\n", rc);
        return false;
    }
    printf("Built standalone native binary: %s\n", out_path);
    return true;
}

/* ---------------------------------------------------------------------------
 * Top-Level Execution (with recoverable error boundary)
 * --------------------------------------------------------------------------- */

typedef enum { MODE_RUN, MODE_CHECK, MODE_VM, MODE_DIS, MODE_EMIT, MODE_BUILD } RunMode;

static bool execute_source_ex(const char *src, RunMode mode, const char *out_path, ErrCtx *err_out) {
    ErrCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.active = true;
    ErrCtx *prev = g_err;
    g_err = &ctx;

    TokVec toks = {0};
    Stmt **volatile prog = NULL;
    volatile size_t len = 0, cap = 0;
    VM vm = {0};
    Chunk chunk = {0};

    if (setjmp(ctx.env) != 0) {
        free_program((Stmt **)prog, len);
        free_tokens(&toks);
        env_free(vm.globals);
        free(vm.fns);
        chunk_free(&chunk);
        g_err = prev;
        if (err_out) *err_out = ctx;
        else {
            if (ctx.line > 0) fprintf(stderr, "%s (line %d): %s\n", ctx.kind, ctx.line, ctx.msg);
            else fprintf(stderr, "%s: %s\n", ctx.kind, ctx.msg);
        }
        return false;
    }

    toks = tokenize(src);
    Parser p = {toks, 0};
    while (p_match(&p, TK_SEMI)) {}
    while (p_cur(&p)->kind != TK_EOF) {
        Stmt *st = parse_stmt(&p);
        if (len == cap) {
            size_t ncap = cap ? cap * 2 : 16;
            Stmt **np = (Stmt **)realloc((Stmt **)prog, ncap * sizeof(Stmt *));
            if (!np) { free_stmt(st); ti_raise("OutOfMemory", 0, "realloc failed"); }
            prog = np;
            cap = ncap;
        }
        ((Stmt **)prog)[len] = st;
        len = len + 1;
        while (p_match(&p, TK_SEMI)) {}
    }

    if (mode == MODE_CHECK) {
        printf("OK: parsed %zu statement(s)\n", len);
    } else if (mode == MODE_EMIT) {
        char *c_code = emit_c_program((Stmt **)prog, len);
        fputs(c_code, stdout);
        free(c_code);
    } else if (mode == MODE_BUILD) {
        if (!build_native_exe((Stmt **)prog, len, out_path ? out_path : "ti_app")) {
            env_free(vm.globals);
            free(vm.fns);
            free_program((Stmt **)prog, len);
            free_tokens(&toks);
            g_err = prev;
            return false;
        }
    } else if (mode == MODE_VM || mode == MODE_DIS) {
        for (size_t i = 0; i < len; i++) compile_stmt(&chunk, prog[i]);
        chunk_emit(&chunk, OP_HALT, 0);
        if (mode == MODE_DIS) chunk_disassemble(&chunk);
        else run_bytecode(&chunk);
    } else {
        vm.globals = env_new(NULL);
        vm.max_steps = 50000000ULL;
        for (size_t i = 0; i < len; i++) exec_stmt(&vm, vm.globals, prog[i]);
    }

    chunk_free(&chunk);
    env_free(vm.globals);
    free(vm.fns);
    free_program((Stmt **)prog, len);
    free_tokens(&toks);
    g_err = prev;
    return true;
}

static bool execute_source(const char *src, RunMode mode, ErrCtx *err_out) {
    return execute_source_ex(src, mode, NULL, err_out);
}

static void expect_err(const char *src, const char *want_substr, const char *label) {
    ErrCtx err = {0};
    bool ok = execute_source(src, MODE_RUN, &err);
    if (ok) {
        fprintf(stderr, "FAIL [%s]: expected error containing '%s'\n", label, want_substr);
        exit(1);
    }
    if (!strstr(err.msg, want_substr) && !strstr(err.kind, want_substr)) {
        fprintf(stderr, "FAIL [%s]: got %s: %s (wanted '%s')\n", label, err.kind, err.msg, want_substr);
        exit(1);
    }
}

static void run_self_tests(void) {
    /* 1. Core loops, recursion, nested calls, types */
    ErrCtx err = {0};
    bool ok = execute_source(
        "let total: int = 0\n"
        "for i in 0..10000 { total += i }\n"
        "assert(total == 49995000, 'loop sum mismatch')\n"
        "fn add(a: int, b: int) -> int { return a + b }\n"
        "fn fib(n: int) -> int {\n"
        "  if n <= 1 { return n }\n"
        "  return add(fib(n - 1), fib(n - 2))\n"
        "}\n"
        "assert(fib(10) == 55, 'nested fib mismatch')\n"
        "const label: str = 'ti'\n"
        "assert(label + '!' == 'ti!', 'concat mismatch')\n"
        "assert(len(label) == 2, 'len mismatch')\n"
        "assert((false and (1 / 0 == 0)) == false, 'short circuit failed')\n",
        MODE_RUN, &err
    );
    if (!ok) { fprintf(stderr, "FAIL [core]: %s: %s\n", err.kind, err.msg); exit(1); }

    /* 2. Bytecode VM run */
    ok = execute_source(
        "let s = 0\n"
        "for i in 1..=100 { s += i }\n",
        MODE_VM, &err
    );
    if (!ok) { fprintf(stderr, "FAIL [vm]: %s: %s\n", err.kind, err.msg); exit(1); }

    /* 3. Overflow protection */
    expect_err("let x = 9223372036854775807 + 1", "overflow", "add overflow");
    expect_err("let x = 9223372036854775807 * 2", "overflow", "mul overflow");

    /* 4. Enforced runtime type checking */
    expect_err("let x: int = 'oops'", "TypeError", "let type check");
    expect_err("fn f(n: int) -> str { return n }\nf(1)", "TypeError", "return type check");
    expect_err("fn g(s: str) { print(s) }\ng(42)", "TypeError", "param type check");

    /* 5. Malformed programs & recoverable errors */
    expect_err("let x = 'unterminated", "Unterminated string", "unterminated string");
    expect_err("let x = 1 /* unclosed", "Unterminated block comment", "unterminated comment");
    expect_err("if true { let x = 1", "Expected '}'", "missing brace");
    expect_err("break", "outside", "break outside loop");
    expect_err("return 5", "outside", "return outside fn");

    puts("Titanium Native (C11) self-tests: 12/12 passed");
}

static void run_repl(void) {
    puts("Titanium Native REPL (type 'exit' to quit)");
    char line[4096];
    for (;;) {
        printf("ti> ");
        fflush(stdout);
        if (!fgets(line, sizeof(line), stdin)) break;
        if (strncmp(line, "exit", 4) == 0 || strncmp(line, "quit", 4) == 0) break;
        ErrCtx err = {0};
        if (!execute_source(line, MODE_RUN, &err)) {
            if (err.line > 0) fprintf(stderr, "%s (line %d): %s\n", err.kind, err.line, err.msg);
            else fprintf(stderr, "%s: %s\n", err.kind, err.msg);
        }
    }
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <run|build|emit|vm|dis|check|test|repl|-e> [file|code] [-o out]\n", argv[0]);
        return 1;
    }
    if (strcmp(argv[1], "test") == 0) { run_self_tests(); return 0; }
    if (strcmp(argv[1], "repl") == 0) { run_repl(); return 0; }
    if (strcmp(argv[1], "-e") == 0 && argc >= 3) {
        return execute_source(argv[2], MODE_RUN, NULL) ? 0 : 1;
    }
    if (argc < 3) {
        fprintf(stderr, "Usage: %s %s <file.ti>\n", argv[0], argv[1]);
        return 1;
    }
    char *src = read_entire_file(argv[2]);
    RunMode mode = MODE_RUN;
    const char *out_path = "ti_app";
    if (strcmp(argv[1], "check") == 0) mode = MODE_CHECK;
    else if (strcmp(argv[1], "vm") == 0) mode = MODE_VM;
    else if (strcmp(argv[1], "dis") == 0) mode = MODE_DIS;
    else if (strcmp(argv[1], "emit") == 0) mode = MODE_EMIT;
    else if (strcmp(argv[1], "build") == 0) {
        mode = MODE_BUILD;
        if (argc >= 5 && strcmp(argv[3], "-o") == 0) out_path = argv[4];
    } else if (strcmp(argv[1], "run") != 0) {
        fprintf(stderr, "Unknown subcommand '%s'\n", argv[1]);
        free(src);
        return 1;
    }
    bool ok = execute_source_ex(src, mode, out_path, NULL);
    free(src);
    return ok ? 0 : 1;
}
