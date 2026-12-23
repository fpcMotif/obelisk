#define _DARWIN_C_SOURCE
#define _GNU_SOURCE
#define _DEFAULT_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifndef OBELISK_VER_ABI
#define OBELISK_VER_ABI 0
#endif

#ifndef OBELISK_DIAG_ABI
#define OBELISK_DIAG_ABI 4
#endif

#ifndef OBELISK_SCAN_ABI
#define OBELISK_SCAN_ABI 4
#endif

#ifndef OBELISK_SEARCH_ABI
#define OBELISK_SEARCH_ABI 7
#endif

#ifndef OBELISK_SCAN_TAKES_DATA
#define OBELISK_SCAN_TAKES_DATA 0
#endif

typedef int32_t (*fn_thread_enter_t)(void);
typedef void (*fn_thread_leave_t)(void);

typedef uint64_t (*fn_ver_0_t)(void);
typedef int64_t (*fn_ver_2_t)(uint8_t *, size_t);

typedef int64_t (*fn_diag_4_t)(const uint8_t *, size_t, uint8_t *, size_t);
typedef int64_t (*fn_diag_3_t)(const char *, uint8_t *, size_t);

typedef int64_t (*fn_scan_4_t)(const uint8_t *, size_t, uint8_t *, size_t);
typedef int64_t (*fn_scan_3_t)(const char *, uint8_t *, size_t);

typedef int64_t (*fn_search_5_t)(const char *, const char *, int64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_6_t)(const char *, const char *, int64_t, int64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_7_t)(const uint8_t *, size_t, const uint8_t *, size_t, uint64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_70_t)(const char *, const char *, int64_t, int64_t, int64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_8_t)(const uint8_t *, size_t, const uint8_t *, size_t, uint64_t, uint64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_80_t)(const char *, const char *, int64_t, int64_t, int64_t, int32_t, uint8_t *, size_t);
typedef int64_t (*fn_search_9_t)(const uint8_t *, size_t, const uint8_t *, size_t, uint64_t, int64_t, uint64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_10_t)(const uint8_t *, size_t, const uint8_t *, size_t, uint64_t, int64_t, uint64_t, bool, uint8_t *, size_t);

typedef struct {
    double cold_us;
    double mean_us;
    double min_us;
    double p50_us;
    double p95_us;
    double max_us;
    double qps;
    int64_t bytes;
} BenchMetrics;

static inline uint64_t mono_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int cmp_double(const void *a, const void *b) {
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

static char first_non_ws(const uint8_t *buf, int64_t n) {
    for (int64_t i = 0; i < n; i++) {
        uint8_t c = buf[i];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r') return (char)c;
    }
    return '\0';
}

static int64_t invoke_diag(void *sym, const char *db_path, size_t db_len, uint8_t *out, size_t out_cap) {
#if OBELISK_DIAG_ABI == 3
    (void)db_len;
    return ((fn_diag_3_t)sym)(db_path, out, out_cap);
#else
    return ((fn_diag_4_t)sym)((const uint8_t *)db_path, db_len, out, out_cap);
#endif
}

static int64_t invoke_scan(void *sym, const uint8_t *in_ptr, size_t in_len, uint8_t *out, size_t out_cap) {
#if OBELISK_SCAN_ABI == 3
    (void)in_len;
    return ((fn_scan_3_t)sym)((const char *)in_ptr, out, out_cap);
#else
    return ((fn_scan_4_t)sym)(in_ptr, in_len, out, out_cap);
#endif
}

static int64_t invoke_search(void *sym, const char *db_path, size_t db_len, const char *term, size_t term_len, uint8_t *out, size_t out_cap) {
#if OBELISK_SEARCH_ABI == 5
    (void)db_len;
    (void)term_len;
    return ((fn_search_5_t)sym)(db_path, term, 20, out, out_cap);
#elif OBELISK_SEARCH_ABI == 6
    (void)db_len;
    (void)term_len;
    return ((fn_search_6_t)sym)(db_path, term, 20, 0, out, out_cap);
#elif OBELISK_SEARCH_ABI == 70
    (void)db_len;
    (void)term_len;
    return ((fn_search_70_t)sym)(db_path, term, 20, 24, 0, out, out_cap);
#elif OBELISK_SEARCH_ABI == 80
    (void)db_len;
    (void)term_len;
    return ((fn_search_80_t)sym)(db_path, term, 20, 24, 0, 1, out, out_cap);
#elif OBELISK_SEARCH_ABI == 8
    return ((fn_search_8_t)sym)((const uint8_t *)db_path, db_len, (const uint8_t *)term, term_len, 20, 0, out, out_cap);
#elif OBELISK_SEARCH_ABI == 9
    return ((fn_search_9_t)sym)((const uint8_t *)db_path, db_len, (const uint8_t *)term, term_len, 20, 24, 0, out, out_cap);
#elif OBELISK_SEARCH_ABI == 10
    return ((fn_search_10_t)sym)((const uint8_t *)db_path, db_len, (const uint8_t *)term, term_len, 20, 24, 0, true, out, out_cap);
#else
    return ((fn_search_7_t)sym)((const uint8_t *)db_path, db_len, (const uint8_t *)term, term_len, 20, out, out_cap);
#endif
}

typedef struct {
    void *sym;
    const char *db_path;
    size_t db_len;
    const char *term;
    size_t term_len;
    const uint8_t *scan_ptr;
    size_t scan_len;
    int kind;
} CallCtx;

static int64_t run_one(const CallCtx *ctx, uint8_t *out, size_t out_cap) {
    if (ctx->kind == 0) return invoke_search(ctx->sym, ctx->db_path, ctx->db_len, ctx->term, ctx->term_len, out, out_cap);
    if (ctx->kind == 1) return invoke_diag(ctx->sym, ctx->db_path, ctx->db_len, out, out_cap);
    return invoke_scan(ctx->sym, ctx->scan_ptr, ctx->scan_len, out, out_cap);
}

static int measure_op(const CallCtx *ctx, char expected_prefix, int iters, uint8_t *out, size_t out_cap, BenchMetrics *m) {
    uint64_t t0 = mono_ns();
    int64_t rc = run_one(ctx, out, out_cap);
    uint64_t t1 = mono_ns();
    if (rc < 0 || first_non_ws(out, rc) != expected_prefix) {
        fprintf(stderr, "FFI cold validation failed (kind=%d rc=%" PRId64 " prefix='%c')\n", ctx->kind, rc, rc > 0 ? (char)out[0] : '?');
        return -1;
    }
    m->cold_us = (double)(t1 - t0) / 1000.0;
    m->bytes = rc;

    double *samples = (double *)malloc((size_t)iters * sizeof(double));
    if (!samples) return -1;
    double sum_us = 0.0;
    for (int i = 0; i < iters; i++) {
        uint64_t s0 = mono_ns();
        int64_t wrc = run_one(ctx, out, out_cap);
        uint64_t s1 = mono_ns();
        if (wrc < 0 || first_non_ws(out, wrc) != expected_prefix) {
            fprintf(stderr, "FFI warm validation failed at iter %d (kind=%d rc=%" PRId64 ")\n", i, ctx->kind, wrc);
            free(samples);
            return -1;
        }
        double us = (double)(s1 - s0) / 1000.0;
        samples[i] = us;
        sum_us += us;
        m->bytes = wrc;
    }
    qsort(samples, (size_t)iters, sizeof(double), cmp_double);
    m->mean_us = sum_us / (double)iters;
    m->min_us = samples[0];
    m->p50_us = samples[iters / 2];
    m->p95_us = samples[(iters * 95) / 100];
    m->max_us = samples[iters - 1];
    m->qps = m->mean_us > 0.0 ? (1000000.0 / m->mean_us) : 0.0;
    free(samples);
    return 0;
}

static void print_metrics_obj(const BenchMetrics *m) {
    printf(
        "{\"cold_us\":%.2f,\"mean_us\":%.2f,\"min_us\":%.2f,\"p50_us\":%.2f,\"p95_us\":%.2f,\"max_us\":%.2f,\"qps\":%.1f,\"bytes\":%" PRId64 "}",
        m->cold_us, m->mean_us, m->min_us, m->p50_us, m->p95_us, m->max_us, m->qps, m->bytes
    );
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "Usage: c_ffi_hook <libobelisk_blood.dylib> <db_path> <jsonl_path> [iterations=500] [search_term=sqlite]\n");
        return 1;
    }
    const char *dylib_path = argv[1];
    const char *db_path = argv[2];
    const char *jsonl_path = argv[3];
    int iters = argc >= 5 ? atoi(argv[4]) : 500;
    if (iters < 1) iters = 500;
    const char *term = argc >= 6 ? argv[5] : "sqlite";

    void *lib = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        fprintf(stderr, "dlopen(%s) failed: %s\n", dylib_path, dlerror());
        return 1;
    }

    fn_thread_enter_t enter_fn = (fn_thread_enter_t)dlsym(lib, "blood_thread_enter");
    fn_thread_leave_t leave_fn = (fn_thread_leave_t)dlsym(lib, "blood_thread_leave");
    if (enter_fn) (void)enter_fn();

    void *sym_ver = dlsym(lib, "obelisk_blood_version");
    void *sym_search = dlsym(lib, "obelisk_blood_search_json");
    void *sym_diag = dlsym(lib, "obelisk_blood_diagnostics_json");
    void *sym_scan = dlsym(lib, "obelisk_blood_scan_jsonl");
    if (!sym_ver || !sym_search || !sym_diag || !sym_scan) {
        fprintf(
            stderr,
            "missing FFI exports in %s (version=%p search=%p diagnostics=%p scan=%p)\n",
            dylib_path, sym_ver, sym_search, sym_diag, sym_scan
        );
        if (leave_fn) leave_fn();
        dlclose(lib);
        return 2;
    }

    size_t out_cap = 8 * 1024 * 1024;
    uint8_t *out = (uint8_t *)malloc(out_cap);
    if (!out) return 1;

    uint64_t ver_num = 0;
#if OBELISK_VER_ABI == 2
    int64_t vrc = ((fn_ver_2_t)sym_ver)(out, out_cap);
    if (vrc <= 0) {
        fprintf(stderr, "obelisk_blood_version failed (%" PRId64 ")\n", vrc);
        return 1;
    }
    ver_num = (uint64_t)vrc;
#else
    ver_num = ((fn_ver_0_t)sym_ver)();
    if (ver_num == 0) {
        fprintf(stderr, "obelisk_blood_version returned 0\n");
        return 1;
    }
#endif

    int jfd = open(jsonl_path, O_RDONLY);
    const uint8_t *mapped_jsonl = NULL;
    size_t mapped_len = 0;
    if (jfd >= 0) {
        struct stat jst;
        if (fstat(jfd, &jst) == 0 && jst.st_size > 0) {
            mapped_len = (size_t)jst.st_size;
            void *p = mmap(NULL, mapped_len, PROT_READ, MAP_PRIVATE, jfd, 0);
            if (p != MAP_FAILED) mapped_jsonl = (const uint8_t *)p;
        }
    }

    const uint8_t *scan_input = (const uint8_t *)jsonl_path;
    size_t scan_input_len = strlen(jsonl_path);
#if OBELISK_SCAN_TAKES_DATA == 1
    if (mapped_jsonl) {
        scan_input = mapped_jsonl;
        scan_input_len = mapped_len;
    }
#else
    if (OBELISK_SCAN_ABI == 4 && mapped_jsonl) {
        int64_t probe_rc = invoke_scan(sym_scan, scan_input, scan_input_len, out, out_cap);
        if (probe_rc > 0 && (size_t)probe_rc < out_cap) out[probe_rc] = '\0';
        if (probe_rc < 0 || (probe_rc > 0 && (strstr((const char *)out, "\"lines\":0") != NULL || strstr((const char *)out, "\"lines\": 0") != NULL))) {
            scan_input = mapped_jsonl;
            scan_input_len = mapped_len;
        }
    }
#endif

    size_t db_len = strlen(db_path);
    size_t term_len = strlen(term);

    CallCtx search_ctx = {sym_search, db_path, db_len, term, term_len, NULL, 0, 0};
    CallCtx diag_ctx = {sym_diag, db_path, db_len, NULL, 0, NULL, 0, 1};
    CallCtx scan_ctx = {sym_scan, NULL, 0, NULL, 0, scan_input, scan_input_len, 2};

    BenchMetrics m_search, m_diag, m_scan;
    int scan_iters = iters > 50 ? 50 : iters;
    if (measure_op(&search_ctx, '[', iters, out, out_cap, &m_search) != 0 ||
        measure_op(&diag_ctx, '{', iters, out, out_cap, &m_diag) != 0 ||
        measure_op(&scan_ctx, '{', scan_iters, out, out_cap, &m_scan) != 0) {
        if (mapped_jsonl) munmap((void *)mapped_jsonl, mapped_len);
        if (jfd >= 0) close(jfd);
        free(out);
        if (leave_fn) leave_fn();
        dlclose(lib);
        return 1;
    }

    printf(
        "{\"version_ret\":%" PRIu64 ",\"iterations\":%d,\"cold_us\":%.2f,\"mean_us\":%.2f,\"min_us\":%.2f,\"p50_us\":%.2f,\"p95_us\":%.2f,\"max_us\":%.2f,\"qps\":%.1f,\"bytes\":%" PRId64 ",\"search\":",
        ver_num, iters, m_search.cold_us, m_search.mean_us, m_search.min_us, m_search.p50_us, m_search.p95_us, m_search.max_us, m_search.qps, m_search.bytes
    );
    print_metrics_obj(&m_search);
    printf(",\"diagnostics\":");
    print_metrics_obj(&m_diag);
    printf(",\"scan_jsonl\":");
    print_metrics_obj(&m_scan);
    printf("}\n");

    if (mapped_jsonl) munmap((void *)mapped_jsonl, mapped_len);
    if (jfd >= 0) close(jfd);
    free(out);
    if (leave_fn) leave_fn();
    dlclose(lib);
    return 0;
}
