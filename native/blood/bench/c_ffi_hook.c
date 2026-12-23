#define _DARWIN_C_SOURCE
#define _GNU_SOURCE
#define _DEFAULT_SOURCE
#include <dlfcn.h>
#include <inttypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef int32_t (*fn_thread_enter_t)(void);
typedef void (*fn_thread_leave_t)(void);
typedef uint32_t (*fn_ver_t)(void);
typedef uint64_t (*fn_open_t)(const uint8_t *, size_t);
typedef void (*fn_close_t)(uint64_t);
typedef int64_t (*fn_search_handle_t)(uint64_t, const uint8_t *, size_t, uint64_t, int64_t, uint64_t, uint8_t *, size_t);
typedef int64_t (*fn_search_t)(const uint8_t *, size_t, const uint8_t *, size_t, uint64_t, int64_t, uint64_t, uint8_t *, size_t);
typedef int64_t (*fn_diag_t)(const uint8_t *, size_t, uint8_t *, size_t);
typedef int32_t (*fn_scan_t)(const uint8_t *, size_t, uint64_t *, size_t);

typedef struct {
    double cold_us;
    double mean_us;
    double min_us;
    double p50_us;
    double p95_us;
    double max_us;
    double qps;
    int64_t value;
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

static void summarize(double *samples, int iters, double cold_us, int64_t val, BenchMetrics *m) {
    double sum_us = 0.0;
    for (int i = 0; i < iters; i++) sum_us += samples[i];
    qsort(samples, (size_t)iters, sizeof(double), cmp_double);
    m->cold_us = cold_us;
    m->mean_us = sum_us / (double)iters;
    m->min_us = samples[0];
    m->p50_us = samples[iters / 2];
    m->p95_us = samples[(iters * 95) / 100];
    m->max_us = samples[iters - 1];
    m->qps = m->mean_us > 0.0 ? (1000000.0 / m->mean_us) : 0.0;
    m->value = val;
}

static void print_metrics_obj(const BenchMetrics *m, const char *val_key) {
    printf(
        "{\"cold_us\":%.2f,\"mean_us\":%.2f,\"min_us\":%.2f,\"p50_us\":%.2f,\"p95_us\":%.2f,\"max_us\":%.2f,\"qps\":%.1f,\"%s\":%" PRId64 "}",
        m->cold_us, m->mean_us, m->min_us, m->p50_us, m->p95_us, m->max_us, m->qps, val_key, m->value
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

    fn_ver_t sym_ver = (fn_ver_t)dlsym(lib, "obelisk_blood_version");
    fn_open_t sym_open = (fn_open_t)dlsym(lib, "obelisk_blood_open");
    fn_close_t sym_close = (fn_close_t)dlsym(lib, "obelisk_blood_close");
    fn_search_handle_t sym_search_handle = (fn_search_handle_t)dlsym(lib, "obelisk_blood_search_handle_json");
    fn_search_t sym_search = (fn_search_t)dlsym(lib, "obelisk_blood_search_json");
    fn_diag_t sym_diag = (fn_diag_t)dlsym(lib, "obelisk_blood_diagnostics_json");
    fn_scan_t sym_scan = (fn_scan_t)dlsym(lib, "obelisk_blood_scan_jsonl");

    if (!sym_ver || !sym_open || !sym_close || !sym_search_handle || !sym_search || !sym_diag || !sym_scan) {
        fprintf(stderr, "missing FFI exports in %s\n", dylib_path);
        if (leave_fn) leave_fn();
        dlclose(lib);
        return 2;
    }

    uint32_t ver_num = sym_ver();
    if (ver_num != 200u) {
        fprintf(stderr, "unexpected obelisk_blood_version: %u\n", ver_num);
        return 1;
    }

    size_t out_cap = 8 * 1024 * 1024;
    uint8_t *out = (uint8_t *)malloc(out_cap);
    double *samples = (double *)malloc((size_t)iters * sizeof(double));
    if (!out || !samples) return 1;

    size_t db_len = strlen(db_path);
    size_t term_len = strlen(term);
    size_t jsonl_len = strlen(jsonl_path);

    uint64_t slot = sym_open((const uint8_t *)db_path, db_len);
    if (slot == 0) {
        fprintf(stderr, "obelisk_blood_open failed for %s\n", db_path);
        return 1;
    }

    uint64_t t0 = mono_ns();
    int64_t rc = sym_search_handle(slot, (const uint8_t *)term, term_len, 20, 24, 0, out, out_cap);
    uint64_t t1 = mono_ns();
    if (rc < 0 || first_non_ws(out, rc) != '[') {
        fprintf(stderr, "obelisk_blood_search_handle_json cold failed (rc=%" PRId64 ")\n", rc);
        sym_close(slot);
        return 1;
    }
    double search_cold_us = (double)(t1 - t0) / 1000.0;
    for (int i = 0; i < iters; i++) {
        uint64_t s0 = mono_ns();
        int64_t wrc = sym_search_handle(slot, (const uint8_t *)term, term_len, 20, 24, 0, out, out_cap);
        uint64_t s1 = mono_ns();
        if (wrc < 0 || first_non_ws(out, wrc) != '[') {
            fprintf(stderr, "obelisk_blood_search_handle_json warm failed at %d\n", i);
            sym_close(slot);
            return 1;
        }
        samples[i] = (double)(s1 - s0) / 1000.0;
        rc = wrc;
    }
    BenchMetrics m_search_warm;
    summarize(samples, iters, search_cold_us, rc, &m_search_warm);
    sym_close(slot);

    int diag_iters = iters > 100 ? 100 : iters;
    t0 = mono_ns();
    int64_t drc = sym_diag((const uint8_t *)db_path, db_len, out, out_cap);
    t1 = mono_ns();
    if (drc < 0 || first_non_ws(out, drc) != '{') {
        fprintf(stderr, "obelisk_blood_diagnostics_json failed (rc=%" PRId64 ")\n", drc);
        return 1;
    }
    double diag_cold_us = (double)(t1 - t0) / 1000.0;
    for (int i = 0; i < diag_iters; i++) {
        uint64_t s0 = mono_ns();
        int64_t wdrc = sym_diag((const uint8_t *)db_path, db_len, out, out_cap);
        uint64_t s1 = mono_ns();
        if (wdrc < 0 || first_non_ws(out, wdrc) != '{') return 1;
        samples[i] = (double)(s1 - s0) / 1000.0;
        drc = wdrc;
    }
    BenchMetrics m_diag;
    summarize(samples, diag_iters, diag_cold_us, drc, &m_diag);

    int scan_iters = iters > 25 ? 25 : iters;
    uint64_t scan_stats[5] = {0, 0, 0, 0, 0};
    t0 = mono_ns();
    int32_t src = sym_scan((const uint8_t *)jsonl_path, jsonl_len, scan_stats, 5);
    t1 = mono_ns();
    if (src != 0 || scan_stats[0] == 0 || scan_stats[1] == 0) {
        fprintf(stderr, "obelisk_blood_scan_jsonl failed (rc=%d bytes=%" PRIu64 " lines=%" PRIu64 ")\n", src, scan_stats[0], scan_stats[1]);
        return 1;
    }
    double scan_cold_us = (double)(t1 - t0) / 1000.0;
    for (int i = 0; i < scan_iters; i++) {
        uint64_t s0 = mono_ns();
        int32_t wsrc = sym_scan((const uint8_t *)jsonl_path, jsonl_len, scan_stats, 5);
        uint64_t s1 = mono_ns();
        if (wsrc != 0 || scan_stats[1] == 0) return 1;
        samples[i] = (double)(s1 - s0) / 1000.0;
    }
    BenchMetrics m_scan;
    summarize(samples, scan_iters, scan_cold_us, (int64_t)scan_stats[1], &m_scan);

    printf(
        "{\"version_ret\":%u,\"iterations\":%d,\"cold_us\":%.2f,\"mean_us\":%.2f,\"min_us\":%.2f,\"p50_us\":%.2f,\"p95_us\":%.2f,\"max_us\":%.2f,\"qps\":%.1f,\"bytes\":%" PRId64 ",\"search_warm_handle\":",
        ver_num, iters, m_search_warm.cold_us, m_search_warm.mean_us, m_search_warm.min_us, m_search_warm.p50_us, m_search_warm.p95_us, m_search_warm.max_us, m_search_warm.qps, m_search_warm.value
    );
    print_metrics_obj(&m_search_warm, "bytes");
    printf(",\"diagnostics_stateless\":");
    print_metrics_obj(&m_diag, "bytes");
    printf(",\"scan_jsonl_64mb\":");
    print_metrics_obj(&m_scan, "lines");
    printf("}\n");

    free(samples);
    free(out);
    if (leave_fn) leave_fn();
    dlclose(lib);
    return 0;
}
