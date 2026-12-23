#define _DARWIN_C_SOURCE
#define _GNU_SOURCE
#define _DEFAULT_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#include <sqlite3.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __aarch64__
#include <arm_neon.h>
#endif

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} Buf;

static void buf_init(Buf *b, size_t cap) {
    b->cap = cap < 256 ? 256 : cap;
    b->data = (char *)malloc(b->cap);
    if (!b->data) exit(1);
    b->len = 0;
}

static void buf_free(Buf *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static inline void buf_reserve(Buf *b, size_t extra) {
    if (b->len + extra <= b->cap) return;
    size_t next = b->cap;
    while (b->len + extra > next) next *= 2;
    char *p = (char *)realloc(b->data, next);
    if (!p) exit(1);
    b->data = p;
    b->cap = next;
}

static inline void buf_putc(Buf *b, char c) {
    buf_reserve(b, 1);
    b->data[b->len++] = c;
}

static inline void buf_putn(Buf *b, const char *s, size_t n) {
    if (n == 0) return;
    buf_reserve(b, n);
    memcpy(b->data + b->len, s, n);
    b->len += n;
}

static inline void buf_puts(Buf *b, const char *s) {
    buf_putn(b, s, strlen(s));
}

static void buf_put_i64(Buf *b, int64_t v) {
    char tmp[32];
    int n = snprintf(tmp, sizeof(tmp), "%" PRId64, v);
    if (n > 0) buf_putn(b, tmp, (size_t)n);
}

static void buf_put_u64(Buf *b, uint64_t v) {
    char tmp[32];
    int n = snprintf(tmp, sizeof(tmp), "%" PRIu64, v);
    if (n > 0) buf_putn(b, tmp, (size_t)n);
}

static void buf_put_f64(Buf *b, double v) {
    if (!isfinite(v)) {
        buf_puts(b, "0");
        return;
    }
    char tmp[48];
    int n = snprintf(tmp, sizeof(tmp), "%.15g", v);
    if (n > 0) buf_putn(b, tmp, (size_t)n);
}

static void buf_put_json_str_n(Buf *b, const char *s, size_t n) {
    if (!s) {
        buf_puts(b, "null");
        return;
    }
    buf_reserve(b, n + 2);
    b->data[b->len++] = '"';
    size_t i = 0;
#ifdef __aarch64__
    const uint8x16_t v_ctrl = vdupq_n_u8(0x1F);
    const uint8x16_t v_quot = vdupq_n_u8((uint8_t)'"');
    const uint8x16_t v_bsl = vdupq_n_u8((uint8_t)'\\');
    while (i + 16 <= n) {
        uint8x16_t chunk = vld1q_u8((const uint8_t *)(s + i));
        uint8x16_t m0 = vcleq_u8(chunk, v_ctrl);
        uint8x16_t m1 = vceqq_u8(chunk, v_quot);
        uint8x16_t m2 = vceqq_u8(chunk, v_bsl);
        uint8x16_t bad = vorrq_u8(vorrq_u8(m0, m1), m2);
        if (vmaxvq_u8(bad) != 0) break;
        buf_reserve(b, 16);
        vst1q_u8((uint8_t *)(b->data + b->len), chunk);
        b->len += 16;
        i += 16;
    }
#endif
    size_t run_start = i;
    for (; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c >= 0x20 && c != '"' && c != '\\') continue;
        if (i > run_start) buf_putn(b, s + run_start, i - run_start);
        switch (c) {
            case '"': buf_putn(b, "\\\"", 2); break;
            case '\\': buf_putn(b, "\\\\", 2); break;
            case '\b': buf_putn(b, "\\b", 2); break;
            case '\f': buf_putn(b, "\\f", 2); break;
            case '\n': buf_putn(b, "\\n", 2); break;
            case '\r': buf_putn(b, "\\r", 2); break;
            case '\t': buf_putn(b, "\\t", 2); break;
            default: {
                static const char hex[] = "0123456789abcdef";
                char esc[6] = {'\\', 'u', '0', '0', hex[(c >> 4) & 0xF], hex[c & 0xF]};
                buf_putn(b, esc, 6);
                break;
            }
        }
        run_start = i + 1;
    }
    if (n > run_start) buf_putn(b, s + run_start, n - run_start);
    buf_putc(b, '"');
}

static void buf_put_json_cstr(Buf *b, const char *s) {
    if (!s) {
        buf_puts(b, "null");
        return;
    }
    buf_put_json_str_n(b, s, strlen(s));
}

static void buf_put_col_text(Buf *b, sqlite3_stmt *st, int col) {
    if (sqlite3_column_type(st, col) == SQLITE_NULL) {
        buf_puts(b, "null");
        return;
    }
    const unsigned char *txt = sqlite3_column_text(st, col);
    int len = sqlite3_column_bytes(st, col);
    buf_put_json_str_n(b, txt ? (const char *)txt : "", len > 0 ? (size_t)len : 0);
}

static void buf_put_col_int(Buf *b, sqlite3_stmt *st, int col) {
    if (sqlite3_column_type(st, col) == SQLITE_NULL) {
        buf_puts(b, "null");
        return;
    }
    buf_put_i64(b, sqlite3_column_int64(st, col));
}

static uint64_t stat_file_bytes(const char *path) {
    struct stat st;
    if (stat(path, &st) != 0 || st.st_size < 0) return 0;
    return (uint64_t)st.st_size;
}

static int resolve_db_path(const char *explicit_db, char *out, size_t out_cap) {
    const char *home = getenv("HOME");
    if (explicit_db && explicit_db[0] != '\0') {
        if (explicit_db[0] == '~' && (explicit_db[1] == '/' || explicit_db[1] == '\0') && home) {
            snprintf(out, out_cap, "%s%s", home, explicit_db + 1);
        } else {
            snprintf(out, out_cap, "%s", explicit_db);
        }
        return 0;
    }
    const char *ob_home = getenv("OBELISK_HOME");
    if (ob_home && ob_home[0] != '\0') {
        if (ob_home[0] == '~' && (ob_home[1] == '/' || ob_home[1] == '\0') && home) {
            snprintf(out, out_cap, "%s%s/obelisk.sqlite", home, ob_home + 1);
        } else {
            snprintf(out, out_cap, "%s/obelisk.sqlite", ob_home);
        }
        return 0;
    }
    if (!home || home[0] == '\0') return -1;
    char legacy_dir[PATH_MAX];
    snprintf(legacy_dir, sizeof(legacy_dir), "%s/.obelisk", home);
    struct stat st;
    const char *use_xdg = getenv("OBELISK_USE_XDG");
    if (stat(legacy_dir, &st) != 0 && use_xdg && strcmp(use_xdg, "1") == 0) {
        const char *xdg_data = getenv("XDG_DATA_HOME");
        if (xdg_data && xdg_data[0] == '/') {
            snprintf(out, out_cap, "%s/obelisk/obelisk.sqlite", xdg_data);
        } else {
            snprintf(out, out_cap, "%s/.local/share/obelisk/obelisk.sqlite", home);
        }
        return 0;
    }
    snprintf(out, out_cap, "%s/.obelisk/obelisk.sqlite", home);
    return 0;
}

static sqlite3 *open_ro_with_flags(const char *db_path, int access_flag, int *out_rc) {
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(db_path, &db, access_flag | SQLITE_OPEN_NOMUTEX, NULL);
    if (rc != SQLITE_OK) {
        if (out_rc) *out_rc = rc;
        if (db) sqlite3_close_v2(db);
        return NULL;
    }
    rc = sqlite3_exec(
        db,
        "PRAGMA query_only = ON; PRAGMA busy_timeout = 250; PRAGMA cache_size = -16000; PRAGMA temp_store = MEMORY; PRAGMA mmap_size = 67108864;",
        NULL,
        NULL,
        NULL
    );
    if (rc != SQLITE_OK) {
        if (out_rc) *out_rc = rc;
        sqlite3_close_v2(db);
        return NULL;
    }
    if (out_rc) *out_rc = SQLITE_OK;
    return db;
}

static sqlite3 *open_ro_db(const char *db_path) {
    struct stat st;
    if (stat(db_path, &st) != 0) {
        fprintf(stderr, "Obelisk database not found at %s\n", db_path);
        return NULL;
    }
    int rc = SQLITE_OK;
    sqlite3 *db = open_ro_with_flags(db_path, SQLITE_OPEN_READONLY, &rc);
    if (!db && rc == SQLITE_CANTOPEN) {
        db = open_ro_with_flags(db_path, SQLITE_OPEN_READWRITE, &rc);
    }
    if (!db) {
        fprintf(stderr, "open_ro_db failed (%d) for %s\n", rc, db_path);
        return NULL;
    }
    return db;
}

static int64_t query_pragma_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *st = NULL;
    int64_t val = 0;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) val = sqlite3_column_int64(st, 0);
        sqlite3_finalize(st);
    }
    return val;
}

static void query_pragma_text_lower(sqlite3 *db, const char *sql, char *out, size_t cap) {
    out[0] = '\0';
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) {
            const unsigned char *t = sqlite3_column_text(st, 0);
            if (t) {
                size_t i = 0;
                for (; t[i] != '\0' && i + 1 < cap; i++) {
                    out[i] = (char)tolower(t[i]);
                }
                out[i] = '\0';
            }
        }
        sqlite3_finalize(st);
    }
}

static int cmd_diagnostics(const char *db_path) {
    sqlite3 *db = open_ro_db(db_path);
    if (!db) return 1;

    int64_t query_only = query_pragma_int(db, "PRAGMA query_only");
    int64_t busy_timeout = query_pragma_int(db, "PRAGMA busy_timeout");
    int64_t cache_size = query_pragma_int(db, "PRAGMA cache_size");
    int64_t temp_store = query_pragma_int(db, "PRAGMA temp_store");
    int64_t mmap_size = query_pragma_int(db, "PRAGMA mmap_size");
    int64_t page_size = query_pragma_int(db, "PRAGMA page_size");
    char journal_mode[32];
    query_pragma_text_lower(db, "PRAGMA journal_mode", journal_mode, sizeof(journal_mode));

    int64_t total_sessions = 0;
    int64_t titled_sessions = 0;
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(db, "SELECT COUNT(*), COALESCE(SUM(title IS NOT NULL AND title != ''), 0) FROM sessions", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) {
            total_sessions = sqlite3_column_int64(st, 0);
            titled_sessions = sqlite3_column_int64(st, 1);
        }
        sqlite3_finalize(st);
    }

    int64_t active_memories = 0;
    int64_t archived_memories = 0;
    if (sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(deleted_at IS NULL), 0), COALESCE(SUM(deleted_at IS NOT NULL), 0) FROM memories", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) {
            active_memories = sqlite3_column_int64(st, 0);
            archived_memories = sqlite3_column_int64(st, 1);
        }
        sqlite3_finalize(st);
    }

    char top_session_id[256];
    top_session_id[0] = '\0';
    if (sqlite3_prepare_v2(db, "SELECT id FROM sessions WHERE COALESCE(message_count, 0) > 0 ORDER BY message_count DESC, id ASC LIMIT 1", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) {
            const unsigned char *sid = sqlite3_column_text(st, 0);
            if (sid) snprintf(top_session_id, sizeof(top_session_id), "%s", (const char *)sid);
        }
        sqlite3_finalize(st);
    }

    char wal_path[PATH_MAX];
    snprintf(wal_path, sizeof(wal_path), "%s-wal", db_path);
    uint64_t db_bytes = stat_file_bytes(db_path);
    uint64_t wal_bytes = stat_file_bytes(wal_path);

    Buf out;
    buf_init(&out, 4096);
    buf_puts(&out, "{\"db_path\":");
    buf_put_json_cstr(&out, db_path);
    buf_puts(&out, ",\"db_exists\":true,\"db_bytes\":");
    buf_put_u64(&out, db_bytes);
    buf_puts(&out, ",\"wal_bytes\":");
    buf_put_u64(&out, wal_bytes);
    buf_puts(&out, ",\"page_size_bytes\":");
    buf_put_i64(&out, page_size);
    buf_puts(&out, ",\"read_only\":");
    buf_puts(&out, query_only != 0 ? "true" : "false");
    buf_puts(&out, ",\"journal_mode\":");
    buf_put_json_cstr(&out, journal_mode);
    buf_puts(&out, ",\"busy_timeout_ms\":");
    buf_put_i64(&out, busy_timeout);
    buf_puts(&out, ",\"cache_size\":");
    buf_put_i64(&out, cache_size);
    buf_puts(&out, ",\"temp_store\":");
    buf_put_i64(&out, temp_store);
    buf_puts(&out, ",\"mmap_size\":");
    buf_put_i64(&out, mmap_size);
    buf_puts(&out, ",\"session_count\":");
    buf_put_i64(&out, total_sessions);
    buf_puts(&out, ",\"titled_session_count\":");
    buf_put_i64(&out, titled_sessions);
    buf_puts(&out, ",\"quiet_session_count\":");
    buf_put_i64(&out, total_sessions - titled_sessions);
    buf_puts(&out, ",\"active_memory_count\":");
    buf_put_i64(&out, active_memories);
    buf_puts(&out, ",\"archived_memory_count\":");
    buf_put_i64(&out, archived_memories);
    buf_puts(&out, ",\"top_session_id\":");
    if (top_session_id[0] != '\0') buf_put_json_cstr(&out, top_session_id);
    else buf_puts(&out, "null");
    buf_puts(&out, ",\"sources\":[");

    if (sqlite3_prepare_v2(db, "SELECT COALESCE(source, 'claude') AS src, COUNT(*), MAX(COALESCE(ended_at, started_at)) FROM sessions GROUP BY src ORDER BY COUNT(*) DESC, src ASC", -1, &st, NULL) == SQLITE_OK) {
        bool first = true;
        while (sqlite3_step(st) == SQLITE_ROW) {
            if (!first) buf_putc(&out, ',');
            first = false;
            buf_puts(&out, "{\"source\":");
            buf_put_col_text(&out, st, 0);
            buf_puts(&out, ",\"sessions\":");
            buf_put_i64(&out, sqlite3_column_int64(st, 1));
            buf_puts(&out, ",\"last_indexed\":");
            buf_put_col_text(&out, st, 2);
            buf_putc(&out, '}');
        }
        sqlite3_finalize(st);
    }

    buf_puts(&out, "]}\n");
    fwrite(out.data, 1, out.len, stdout);
    buf_free(&out);
    sqlite3_close_v2(db);
    return 0;
}

static bool is_canonical_iso_ts(const char *s, size_t n) {
    if (!s || n != 24) return false;
    static const char pat[24] = {
        'd','d','d','d','-','d','d','-','d','d','T',
        'd','d',':','d','d',':','d','d','.','d','d','d','Z'
    };
    for (size_t i = 0; i < 24; i++) {
        if (pat[i] == 'd') {
            if (s[i] < '0' || s[i] > '9') return false;
        } else if (s[i] != pat[i]) {
            return false;
        }
    }
    return true;
}

static char *build_safe_fts_query(const char *raw) {
    size_t len = strlen(raw);
    Buf b;
    buf_init(&b, len * 2 + 32);
    size_t words = 0;
    size_t i = 0;
    while (i < len && words < 12) {
        while (i < len && !isalnum((unsigned char)raw[i])) i++;
        if (i >= len) break;
        size_t start = i;
        while (i < len && isalnum((unsigned char)raw[i])) i++;
        if (words > 0) buf_putc(&b, ' ');
        buf_putc(&b, '"');
        buf_putn(&b, raw + start, i - start);
        buf_putc(&b, '"');
        words++;
    }
    buf_putc(&b, '\0');
    return b.data;
}

typedef struct {
    char *uuid;
    char *text;
    char *content_type;
    int64_t is_meta;
    char *role;
    char *timestamp;
    char *model;
    char *visibility;
    char *source;
    int order_idx;
} CtxRow;

static char *dup_col_opt(sqlite3_stmt *st, int col) {
    if (sqlite3_column_type(st, col) == SQLITE_NULL) return NULL;
    const unsigned char *p = sqlite3_column_text(st, col);
    int n = sqlite3_column_bytes(st, col);
    if (!p || n < 0) return strdup("");
    char *copy = (char *)malloc((size_t)n + 1);
    if (!copy) exit(1);
    if (n > 0) memcpy(copy, p, (size_t)n);
    copy[n] = '\0';
    return copy;
}

static void free_ctx_row(CtxRow *r) {
    free(r->uuid);
    free(r->text);
    free(r->content_type);
    free(r->role);
    free(r->timestamp);
    free(r->model);
    free(r->visibility);
    free(r->source);
}

static int cmp_ctx_rows(const void *a, const void *b) {
    const CtxRow *ra = (const CtxRow *)a;
    const CtxRow *rb = (const CtxRow *)b;
    if (ra->timestamp == NULL && rb->timestamp == NULL) return ra->order_idx - rb->order_idx;
    if (ra->timestamp == NULL) return -1;
    if (rb->timestamp == NULL) return 1;
    int c = strcmp(ra->timestamp, rb->timestamp);
    return c != 0 ? c : (ra->order_idx - rb->order_idx);
}

typedef struct {
    const char *term;
    int64_t limit;
    int64_t snippet_tokens;
    bool has_snippet_tokens;
    int64_t context_limit;
    bool compact;
    const char *session_id;
    const char *project_path;
    const char *after;
    const char *before;
    const char *source;
} SearchOpts;

static sqlite3_stmt *prepare_search_stmt(sqlite3 *db, const SearchOpts *opts) {
    Buf sql;
    buf_init(&sql, 1024);
    buf_puts(&sql, "SELECT m.uuid, COALESCE(m.session_id, mf.session_id, ''), ");
    if (opts->has_snippet_tokens) {
        buf_puts(&sql, "COALESCE(snippet(messages_fts, 2, '', '', '\xE2\x80\xA6', ");
        buf_put_i64(&sql, opts->snippet_tokens);
        buf_puts(&sql, "), ''), COALESCE(length(m.text), 0), ");
    } else {
        buf_puts(&sql, "m.text, NULL, ");
    }
    buf_puts(
        &sql,
        "m.content_type, COALESCE(m.is_meta, 0), m.role, m.timestamp, m.model, m.cwd, "
        "COALESCE(m.visibility, 'visible'), m.source, "
        "s.id, s.title, s.project, s.started_at, s.source, mf.rank "
        "FROM messages_fts mf "
        "JOIN messages m ON m.rowid = mf.rowid "
        "LEFT JOIN sessions s ON s.id = m.session_id "
        "WHERE mf.text MATCH ?1 AND COALESCE(m.is_meta, 0) = 0 AND COALESCE(m.visibility, 'visible') = 'visible'"
    );
    int next_param = 3;
    if (opts->session_id) {
        buf_puts(&sql, " AND mf.session_id = ?");
        buf_put_i64(&sql, next_param++);
    }
    if (opts->project_path) {
        buf_puts(&sql, " AND s.project_path = ?");
        buf_put_i64(&sql, next_param++);
    }
    if (opts->after) {
        buf_puts(&sql, " AND m.timestamp > ?");
        buf_put_i64(&sql, next_param++);
    }
    if (opts->before) {
        buf_puts(&sql, " AND m.timestamp < ?");
        buf_put_i64(&sql, next_param++);
    }
    if (opts->source && strcmp(opts->source, "all") != 0) {
        buf_puts(&sql, " AND COALESCE(m.source, s.source, 'claude') = ?");
        buf_put_i64(&sql, next_param++);
    }
    buf_puts(&sql, " ORDER BY mf.rank LIMIT ?2");
    buf_putc(&sql, '\0');

    sqlite3_stmt *st = NULL;
    int rc = sqlite3_prepare_v2(db, sql.data, -1, &st, NULL);
    buf_free(&sql);
    if (rc != SQLITE_OK) return NULL;

    sqlite3_bind_int64(st, 2, opts->limit);
    int p = 3;
    if (opts->session_id) sqlite3_bind_text(st, p++, opts->session_id, -1, SQLITE_STATIC);
    if (opts->project_path) sqlite3_bind_text(st, p++, opts->project_path, -1, SQLITE_STATIC);
    if (opts->after) sqlite3_bind_text(st, p++, opts->after, -1, SQLITE_STATIC);
    if (opts->before) sqlite3_bind_text(st, p++, opts->before, -1, SQLITE_STATIC);
    if (opts->source && strcmp(opts->source, "all") != 0) sqlite3_bind_text(st, p++, opts->source, -1, SQLITE_STATIC);
    return st;
}

static int cmd_search(const char *db_path, const SearchOpts *opts) {
    if (opts->limit == 0 || opts->term[0] == '\0') {
        fwrite("[]\n", 1, 3, stdout);
        return 0;
    }
    sqlite3 *db = open_ro_db(db_path);
    if (!db) return 1;

    sqlite3_stmt *st = prepare_search_stmt(db, opts);
    if (!st) {
        fprintf(stderr, "failed to prepare search query: %s\n", sqlite3_errmsg(db));
        sqlite3_close_v2(db);
        return 1;
    }

    sqlite3_stmt *ctx_indexed = NULL;
    sqlite3_stmt *ctx_scan = NULL;
    if (opts->context_limit > 0) {
        static const char *INDEXED_CTX_SQL =
            "WITH "
            "null_rows AS ("
            "  SELECT rowid AS message_rowid FROM messages "
            "  WHERE session_id = ?1 AND uuid != ?2 AND COALESCE(is_meta, 0) = 0 AND COALESCE(visibility, 'visible') = 'visible' AND timestamp IS NULL "
            "  ORDER BY rowid LIMIT 6"
            "), "
            "before_rows AS ("
            "  SELECT rowid AS message_rowid FROM messages "
            "  WHERE session_id = ?1 AND uuid != ?2 AND COALESCE(is_meta, 0) = 0 AND COALESCE(visibility, 'visible') = 'visible' AND timestamp <= ?3 "
            "  ORDER BY timestamp DESC, rowid ASC LIMIT 6"
            "), "
            "after_rows AS ("
            "  SELECT rowid AS message_rowid FROM messages "
            "  WHERE session_id = ?1 AND uuid != ?2 AND COALESCE(is_meta, 0) = 0 AND COALESCE(visibility, 'visible') = 'visible' AND timestamp > ?3 "
            "  ORDER BY timestamp ASC, rowid ASC LIMIT 6"
            "), "
            "candidates AS ("
            "  SELECT * FROM null_rows UNION ALL SELECT * FROM before_rows UNION ALL SELECT * FROM after_rows"
            ") "
            "SELECT uuid, text, content_type, COALESCE(is_meta, 0), role, timestamp, model, "
            "       COALESCE(visibility, 'visible'), COALESCE(source, 'claude') "
            "FROM candidates JOIN messages ON messages.rowid = candidates.message_rowid "
            "ORDER BY ABS(JULIANDAY(timestamp) - JULIANDAY(?3)), message_rowid "
            "LIMIT 6";
        static const char *SCAN_CTX_SQL =
            "SELECT uuid, text, content_type, COALESCE(is_meta, 0), role, timestamp, model, "
            "       COALESCE(visibility, 'visible'), COALESCE(source, 'claude') "
            "FROM messages "
            "WHERE session_id = ?1 AND uuid != ?2 AND COALESCE(is_meta, 0) = 0 AND COALESCE(visibility, 'visible') = 'visible' "
            "ORDER BY ABS(JULIANDAY(timestamp) - JULIANDAY(?3)), rowid "
            "LIMIT 6";
        sqlite3_prepare_v2(db, INDEXED_CTX_SQL, -1, &ctx_indexed, NULL);
        sqlite3_prepare_v2(db, SCAN_CTX_SQL, -1, &ctx_scan, NULL);
    }

    sqlite3_bind_text(st, 1, opts->term, -1, SQLITE_STATIC);
    int rc = sqlite3_step(st);
    char *safe_term = NULL;
    if (rc != SQLITE_ROW && rc != SQLITE_DONE) {
        sqlite3_reset(st);
        safe_term = build_safe_fts_query(opts->term);
        if (safe_term[0] == '\0') {
            free(safe_term);
            if (ctx_indexed) sqlite3_finalize(ctx_indexed);
            if (ctx_scan) sqlite3_finalize(ctx_scan);
            sqlite3_finalize(st);
            sqlite3_close_v2(db);
            fwrite("[]\n", 1, 3, stdout);
            return 0;
        }
        sqlite3_bind_text(st, 1, safe_term, -1, SQLITE_STATIC);
        rc = sqlite3_step(st);
    }

    Buf out;
    buf_init(&out, 32768);
    buf_putc(&out, '[');
    bool first_hit = true;
    const char *nl1 = opts->compact ? "" : "\n  ";
    const char *nl2 = opts->compact ? "" : "\n    ";
    const char *nl3 = opts->compact ? "" : "\n      ";
    const char *nl4 = opts->compact ? "" : "\n        ";
    const char *sp = opts->compact ? "" : " ";

    while (rc == SQLITE_ROW) {
        if (!first_hit) buf_putc(&out, ',');
        first_hit = false;

        const char *m_uuid = (const char *)sqlite3_column_text(st, 0);
        int m_uuid_len = sqlite3_column_bytes(st, 0);
        const char *m_sid = (const char *)sqlite3_column_text(st, 1);
        int m_sid_len = sqlite3_column_bytes(st, 1);
        const char *m_ts = sqlite3_column_type(st, 7) == SQLITE_NULL ? NULL : (const char *)sqlite3_column_text(st, 7);
        int m_ts_len = m_ts ? sqlite3_column_bytes(st, 7) : 0;

        const char *m_src = sqlite3_column_type(st, 11) == SQLITE_NULL ? NULL : (const char *)sqlite3_column_text(st, 11);
        const char *s_src = sqlite3_column_type(st, 16) == SQLITE_NULL ? NULL : (const char *)sqlite3_column_text(st, 16);
        const char *src_val = (m_src && m_src[0]) ? m_src : ((s_src && s_src[0]) ? s_src : "claude");
        const char *sess_src = (s_src && s_src[0]) ? s_src : src_val;

        buf_puts(&out, nl1);
        buf_putc(&out, '{');
        buf_puts(&out, nl2);
        buf_puts(&out, "\"message\":");
        buf_puts(&out, sp);
        buf_putc(&out, '{');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"uuid\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 0);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"text\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 2);
        if (opts->has_snippet_tokens) {
            buf_putc(&out, ',');
            buf_puts(&out, nl3);
            buf_puts(&out, "\"textLength\":");
            buf_puts(&out, sp);
            buf_put_i64(&out, sqlite3_column_int64(st, 3));
            buf_putc(&out, ',');
            buf_puts(&out, nl3);
            buf_puts(&out, "\"isSnippet\":");
            buf_puts(&out, sp);
            buf_puts(&out, "true");
        }
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"content_type\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 4);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"is_meta\":");
        buf_puts(&out, sp);
        buf_put_i64(&out, sqlite3_column_int64(st, 5));
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"role\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 6);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"timestamp\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 7);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"model\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 8);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"cwd\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 9);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"visibility\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 10);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"source\":");
        buf_puts(&out, sp);
        buf_put_json_cstr(&out, src_val);
        buf_puts(&out, nl2);
        buf_puts(&out, "},");

        buf_puts(&out, nl2);
        buf_puts(&out, "\"session\":");
        buf_puts(&out, sp);
        buf_putc(&out, '{');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"id\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 12);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"title\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 13);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"project\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 14);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"started_at\":");
        buf_puts(&out, sp);
        buf_put_col_text(&out, st, 15);
        buf_putc(&out, ',');
        buf_puts(&out, nl3);
        buf_puts(&out, "\"source\":");
        buf_puts(&out, sp);
        buf_put_json_cstr(&out, sess_src);
        buf_puts(&out, nl2);
        buf_puts(&out, "},");

        buf_puts(&out, nl2);
        buf_puts(&out, "\"rank\":");
        buf_puts(&out, sp);
        buf_put_f64(&out, sqlite3_column_double(st, 17));
        buf_putc(&out, ',');
        buf_puts(&out, nl2);
        buf_puts(&out, "\"context\":");
        buf_puts(&out, sp);
        buf_putc(&out, '[');

        if (opts->context_limit > 0 && m_sid && m_uuid) {
            bool canonical = is_canonical_iso_ts(m_ts, (size_t)m_ts_len);
            sqlite3_stmt *cst = canonical ? ctx_indexed : ctx_scan;
            if (cst) {
                sqlite3_reset(cst);
                sqlite3_clear_bindings(cst);
                sqlite3_bind_text(cst, 1, m_sid, m_sid_len, SQLITE_TRANSIENT);
                sqlite3_bind_text(cst, 2, m_uuid, m_uuid_len, SQLITE_TRANSIENT);
                if (m_ts) sqlite3_bind_text(cst, 3, m_ts, m_ts_len, SQLITE_TRANSIENT);
                else sqlite3_bind_null(cst, 3);

                CtxRow rows[6];
                size_t n_ctx = 0;
                while (n_ctx < (size_t)opts->context_limit && n_ctx < 6 && sqlite3_step(cst) == SQLITE_ROW) {
                    rows[n_ctx].uuid = dup_col_opt(cst, 0);
                    rows[n_ctx].text = dup_col_opt(cst, 1);
                    rows[n_ctx].content_type = dup_col_opt(cst, 2);
                    rows[n_ctx].is_meta = sqlite3_column_int64(cst, 3);
                    rows[n_ctx].role = dup_col_opt(cst, 4);
                    rows[n_ctx].timestamp = dup_col_opt(cst, 5);
                    rows[n_ctx].model = dup_col_opt(cst, 6);
                    rows[n_ctx].visibility = dup_col_opt(cst, 7);
                    rows[n_ctx].source = dup_col_opt(cst, 8);
                    rows[n_ctx].order_idx = (int)n_ctx;
                    n_ctx++;
                }
                if (n_ctx > 1) qsort(rows, n_ctx, sizeof(CtxRow), cmp_ctx_rows);
                for (size_t ci = 0; ci < n_ctx; ci++) {
                    if (ci > 0) buf_putc(&out, ',');
                    buf_puts(&out, nl3);
                    buf_putc(&out, '{');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"uuid\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].uuid);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"text\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].text);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"content_type\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].content_type);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"is_meta\":");
                    buf_puts(&out, sp);
                    buf_put_i64(&out, rows[ci].is_meta);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"role\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].role);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"timestamp\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].timestamp);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"model\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].model);
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"visibility\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].visibility ? rows[ci].visibility : "visible");
                    buf_putc(&out, ',');
                    buf_puts(&out, nl4);
                    buf_puts(&out, "\"source\":");
                    buf_puts(&out, sp);
                    buf_put_json_cstr(&out, rows[ci].source ? rows[ci].source : "claude");
                    buf_puts(&out, nl3);
                    buf_putc(&out, '}');
                    free_ctx_row(&rows[ci]);
                }
                if (n_ctx > 0) buf_puts(&out, nl2);
            }
        }
        buf_putc(&out, ']');
        buf_puts(&out, nl1);
        buf_putc(&out, '}');

        rc = sqlite3_step(st);
    }

    if (!first_hit && !opts->compact) buf_putc(&out, '\n');
    buf_puts(&out, "]\n");

    free(safe_term);
    if (ctx_indexed) sqlite3_finalize(ctx_indexed);
    if (ctx_scan) sqlite3_finalize(ctx_scan);
    sqlite3_finalize(st);
    sqlite3_close_v2(db);

    if (rc != SQLITE_DONE) {
        buf_free(&out);
        fprintf(stderr, "search step failed (%d)\n", rc);
        return 1;
    }

    fwrite(out.data, 1, out.len, stdout);
    buf_free(&out);
    return 0;
}

static int cmd_session(const char *db_path, const char *session_id) {
    sqlite3 *db = open_ro_db(db_path);
    if (!db) return 1;

    Buf out;
    buf_init(&out, 65536);
    buf_puts(&out, "{\"session\":");

    sqlite3_stmt *st = NULL;
    bool found_session = false;
    if (sqlite3_prepare_v2(
            db,
            "SELECT s.id, s.title, s.project, s.project_path, s.started_at, s.ended_at, s.git_branch, s.version, COALESCE(s.message_count, 0), s.jsonl_path, COALESCE(s.source, 'claude') FROM sessions s WHERE s.id = ?1",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        if (sqlite3_step(st) == SQLITE_ROW) {
            found_session = true;
            buf_puts(&out, "{\"id\":");
            buf_put_col_text(&out, st, 0);
            buf_puts(&out, ",\"title\":");
            buf_put_col_text(&out, st, 1);
            buf_puts(&out, ",\"project\":");
            buf_put_col_text(&out, st, 2);
            buf_puts(&out, ",\"project_path\":");
            buf_put_col_text(&out, st, 3);
            buf_puts(&out, ",\"started_at\":");
            buf_put_col_text(&out, st, 4);
            buf_puts(&out, ",\"ended_at\":");
            buf_put_col_text(&out, st, 5);
            buf_puts(&out, ",\"git_branch\":");
            buf_put_col_text(&out, st, 6);
            buf_puts(&out, ",\"version\":");
            buf_put_col_text(&out, st, 7);
            buf_puts(&out, ",\"message_count\":");
            buf_put_i64(&out, sqlite3_column_int64(st, 8));
            buf_puts(&out, ",\"jsonl_path\":");
            buf_put_col_text(&out, st, 9);
            buf_puts(&out, ",\"source\":");
            buf_put_col_text(&out, st, 10);
            buf_putc(&out, '}');
        }
        sqlite3_finalize(st);
    }
    if (!found_session) buf_puts(&out, "null");

    Buf msgs_buf;
    buf_init(&msgs_buf, 65536);
    buf_putc(&msgs_buf, '[');
    int64_t msg_count = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT m.uuid, COALESCE(NULLIF(m.type, ''), m.role, ''), m.timestamp, m.text, COALESCE(m.content_type, ''), "
            "CASE WHEN m.content_type = 'thinking' THEN m.parent_uuid END, COALESCE(m.is_meta, 0), COALESCE(m.session_id, ''), "
            "m.cwd, m.model, m.input_tokens, m.output_tokens, m.turn_duration_ms "
            "FROM messages m "
            "WHERE m.session_id = ?1 AND (m.agent_id IS NULL OR m.agent_id = m.session_id) AND COALESCE(m.visibility, 'visible') = 'visible' "
            "ORDER BY m.timestamp, m.uuid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            if (msg_count > 0) buf_putc(&msgs_buf, ',');
            msg_count++;
            buf_puts(&msgs_buf, "{\"uuid\":");
            buf_put_col_text(&msgs_buf, st, 0);
            buf_puts(&msgs_buf, ",\"kind\":");
            buf_put_col_text(&msgs_buf, st, 1);
            buf_puts(&msgs_buf, ",\"timestamp\":");
            buf_put_col_text(&msgs_buf, st, 2);
            buf_puts(&msgs_buf, ",\"text\":");
            buf_put_col_text(&msgs_buf, st, 3);
            buf_puts(&msgs_buf, ",\"content_type\":");
            buf_put_col_text(&msgs_buf, st, 4);
            buf_puts(&msgs_buf, ",\"parent_uuid\":");
            buf_put_col_text(&msgs_buf, st, 5);
            buf_puts(&msgs_buf, ",\"is_meta\":");
            buf_puts(&msgs_buf, sqlite3_column_int64(st, 6) != 0 ? "true" : "false");
            buf_puts(&msgs_buf, ",\"session_id\":");
            buf_put_col_text(&msgs_buf, st, 7);
            buf_puts(&msgs_buf, ",\"cwd\":");
            buf_put_col_text(&msgs_buf, st, 8);
            buf_puts(&msgs_buf, ",\"model\":");
            buf_put_col_text(&msgs_buf, st, 9);
            buf_puts(&msgs_buf, ",\"input_tokens\":");
            buf_put_col_int(&msgs_buf, st, 10);
            buf_puts(&msgs_buf, ",\"output_tokens\":");
            buf_put_col_int(&msgs_buf, st, 11);
            buf_puts(&msgs_buf, ",\"turn_duration_ms\":");
            buf_put_col_int(&msgs_buf, st, 12);
            buf_putc(&msgs_buf, '}');
        }
        sqlite3_finalize(st);
    }
    buf_putc(&msgs_buf, ']');

    int64_t tc_count = 0;
    int64_t tc_bytes = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT tc.id, COALESCE(tc.message_uuid, ''), COALESCE(tc.name, ''), COALESCE(tc.presentation, '') = 'skill', COALESCE(tc.input_json, '') "
            "FROM messages m CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid "
            "WHERE m.session_id = ?1 AND (m.agent_id IS NULL OR m.agent_id = m.session_id) AND COALESCE(m.visibility, 'visible') = 'visible' AND tc.session_id = ?1 "
            "ORDER BY tc.rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            tc_count++;
            tc_bytes += sqlite3_column_bytes(st, 0) + sqlite3_column_bytes(st, 2) + sqlite3_column_bytes(st, 4);
        }
        sqlite3_finalize(st);
    }

    int64_t tr_count = 0;
    int64_t tr_bytes = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT tr.tool_use_id, COALESCE(tr.message_uuid, ''), COALESCE(tr.session_id, ''), COALESCE(tr.content, ''), tr.file_path, COALESCE(tr.is_error, 0) "
            "FROM messages m CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid "
            "WHERE m.session_id = ?1 AND (m.agent_id IS NULL OR m.agent_id = m.session_id) AND COALESCE(m.visibility, 'visible') = 'visible' AND tr.session_id = ?1 "
            "ORDER BY tr.rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            tr_count++;
            tr_bytes += sqlite3_column_bytes(st, 0) + sqlite3_column_bytes(st, 3);
        }
        sqlite3_finalize(st);
    }

    int64_t sa_count = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT agent_id, COALESCE(parent_tool_use_id, ''), agent_type, description, duration_ms, total_tokens FROM subagents WHERE session_id = ?1 ORDER BY rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            sa_count++;
            (void)sqlite3_column_text(st, 0);
            (void)sqlite3_column_text(st, 3);
        }
        sqlite3_finalize(st);
    }

    int64_t wf_count = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT run_id, parent_tool_use_id, workflow_name, status, duration_ms, total_tokens, COALESCE(agent_count, 0) FROM workflows WHERE session_id = ?1 ORDER BY rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            wf_count++;
            (void)sqlite3_column_text(st, 0);
        }
        sqlite3_finalize(st);
    }

    int64_t wa_count = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT agent_id, run_id, phase, label, state, tokens, duration_ms FROM workflow_agents WHERE session_id = ?1 ORDER BY rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            wa_count++;
            (void)sqlite3_column_text(st, 0);
        }
        sqlite3_finalize(st);
    }

    int64_t sum_count = 0;
    if (sqlite3_prepare_v2(
            db,
            "SELECT CAST(id AS TEXT), COALESCE(session_id, ''), timestamp, COALESCE(source, ''), COALESCE(content, ''), input_tokens, output_tokens "
            "FROM summaries WHERE session_id = ?1 AND COALESCE(visibility, 'visible') = 'visible' ORDER BY rowid",
            -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, session_id, -1, SQLITE_STATIC);
        while (sqlite3_step(st) == SQLITE_ROW) {
            sum_count++;
            (void)sqlite3_column_text(st, 4);
        }
        sqlite3_finalize(st);
    }

    buf_puts(&out, ",\"message_count\":");
    buf_put_i64(&out, msg_count);
    buf_puts(&out, ",\"tool_call_count\":");
    buf_put_i64(&out, tc_count);
    buf_puts(&out, ",\"tool_call_bytes\":");
    buf_put_i64(&out, tc_bytes);
    buf_puts(&out, ",\"tool_result_count\":");
    buf_put_i64(&out, tr_count);
    buf_puts(&out, ",\"tool_result_bytes\":");
    buf_put_i64(&out, tr_bytes);
    buf_puts(&out, ",\"subagent_count\":");
    buf_put_i64(&out, sa_count);
    buf_puts(&out, ",\"workflow_count\":");
    buf_put_i64(&out, wf_count);
    buf_puts(&out, ",\"workflow_agent_count\":");
    buf_put_i64(&out, wa_count);
    buf_puts(&out, ",\"summary_count\":");
    buf_put_i64(&out, sum_count);
    buf_puts(&out, ",\"messages\":");
    buf_putn(&out, msgs_buf.data, msgs_buf.len);
    buf_puts(&out, "}\n");

    buf_free(&msgs_buf);
    fwrite(out.data, 1, out.len, stdout);
    buf_free(&out);
    sqlite3_close_v2(db);
    return 0;
}

static inline bool span_contains(const uint8_t *hay, size_t hay_len, const char *needle, size_t needle_len) {
    if (hay_len < needle_len) return false;
    return memmem(hay, hay_len, needle, needle_len) != NULL;
}

static inline void classify_jsonl_line(
    const uint8_t *line,
    size_t len,
    uint64_t *user_records,
    uint64_t *assistant_records,
    uint64_t *tool_records
) {
    if (len == 0) return;
    size_t head = len < 384 ? len : 384;
    if (span_contains(line, head, "\"type\":\"tool", 12) ||
        span_contains(line, len, "\"tool_use\"", 10) ||
        span_contains(line, len, "\"tool_result\"", 13) ||
        span_contains(line, head, "\"function_call", 14)) {
        (*tool_records)++;
    }
    if (span_contains(line, head, "\"type\":\"user\"", 13) ||
        span_contains(line, head, "\"role\":\"user\"", 13)) {
        (*user_records)++;
    } else if (span_contains(line, head, "\"type\":\"assistant\"", 18) ||
               span_contains(line, head, "\"role\":\"assistant\"", 18)) {
        (*assistant_records)++;
    }
}

static int cmd_scan(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "open(%s) failed: %s\n", path, strerror(errno));
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < 0) {
        fprintf(stderr, "fstat(%s) failed: %s\n", path, strerror(errno));
        close(fd);
        return 1;
    }
    size_t total = (size_t)st.st_size;
    if (total == 0) {
        close(fd);
        printf("{\"bytes\":0,\"newlines\":0,\"lines\":0,\"user_records\":0,\"assistant_records\":0,\"tool_records\":0}\n");
        return 0;
    }

    const uint8_t *data = (const uint8_t *)mmap(NULL, total, PROT_READ, MAP_PRIVATE, fd, 0);
    if (data == MAP_FAILED) {
        fprintf(stderr, "mmap(%s) failed: %s\n", path, strerror(errno));
        close(fd);
        return 1;
    }
    madvise((void *)data, total, MADV_SEQUENTIAL);

    uint64_t newlines = 0;
    uint64_t user_records = 0;
    uint64_t assistant_records = 0;
    uint64_t tool_records = 0;
    size_t line_start = 0;
    size_t i = 0;

#ifdef __aarch64__
    const uint8x16_t nl_vec = vdupq_n_u8((uint8_t)'\n');
    while (i + 64 <= total) {
        uint8x16_t c0 = vld1q_u8(data + i);
        uint8x16_t c1 = vld1q_u8(data + i + 16);
        uint8x16_t c2 = vld1q_u8(data + i + 32);
        uint8x16_t c3 = vld1q_u8(data + i + 48);
        uint8x16_t e0 = vceqq_u8(c0, nl_vec);
        uint8x16_t e1 = vceqq_u8(c1, nl_vec);
        uint8x16_t e2 = vceqq_u8(c2, nl_vec);
        uint8x16_t e3 = vceqq_u8(c3, nl_vec);
        uint8x16_t any = vorrq_u8(vorrq_u8(e0, e1), vorrq_u8(e2, e3));
        if (vmaxvq_u8(any) == 0) {
            i += 64;
            continue;
        }
        uint8x16_t eqs[4] = {e0, e1, e2, e3};
        for (size_t b = 0; b < 4; b++) {
            if (vmaxvq_u8(eqs[b]) == 0) continue;
            uint8x8_t narrow = vshrn_n_u16(vreinterpretq_u16_u8(eqs[b]), 4);
            uint64_t mask = vget_lane_u64(vreinterpret_u64_u8(narrow), 0);
            size_t base = i + b * 16;
            while (mask != 0) {
                unsigned bit = (unsigned)__builtin_ctzll(mask);
                unsigned lane = bit >> 2;
                size_t pos = base + (size_t)lane;
                newlines++;
                classify_jsonl_line(data + line_start, pos - line_start, &user_records, &assistant_records, &tool_records);
                line_start = pos + 1;
                mask &= ~(0xFULL << (lane * 4));
            }
        }
        i += 64;
    }
#endif

    for (; i < total; i++) {
        if (data[i] == '\n') {
            newlines++;
            classify_jsonl_line(data + line_start, i - line_start, &user_records, &assistant_records, &tool_records);
            line_start = i + 1;
        }
    }

    uint64_t lines = newlines;
    if (line_start < total) {
        lines++;
        classify_jsonl_line(data + line_start, total - line_start, &user_records, &assistant_records, &tool_records);
    }

    munmap((void *)data, total);
    close(fd);

    printf(
        "{\"bytes\":%" PRIu64 ",\"newlines\":%" PRIu64 ",\"lines\":%" PRIu64 ",\"user_records\":%" PRIu64 ",\"assistant_records\":%" PRIu64 ",\"tool_records\":%" PRIu64 "}\n",
        (uint64_t)total,
        newlines,
        lines,
        user_records,
        assistant_records,
        tool_records
    );
    return 0;
}

static int parse_nonneg_i64(const char *s, int64_t *out) {
    if (!s || s[0] == '\0') return -1;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(s, &end, 10);
    if (errno != 0 || !end || *end != '\0' || v < 0) return -1;
    *out = (int64_t)v;
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: c_ref [--version | --diagnostics [--db PATH] | --search TERM [opts] | --session ID [--db PATH] | --scan PATH]\n");
        return 1;
    }

    const char *cmd = argv[1];
    if (strcmp(cmd, "--version") == 0 || strcmp(cmd, "-v") == 0) {
        fwrite("0.2.0\n", 1, 6, stdout);
        return 0;
    }

    if (strcmp(cmd, "--diagnostics") == 0) {
        const char *explicit_db = NULL;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--db") == 0 && i + 1 < argc) {
                explicit_db = argv[++i];
            } else if (strncmp(argv[i], "--db=", 5) == 0) {
                explicit_db = argv[i] + 5;
            } else {
                fprintf(stderr, "Unknown --diagnostics option: %s\n", argv[i]);
                return 1;
            }
        }
        char db_path[PATH_MAX];
        if (resolve_db_path(explicit_db, db_path, sizeof(db_path)) != 0) return 1;
        return cmd_diagnostics(db_path);
    }

    if (strcmp(cmd, "--scan") == 0 && argc >= 3) {
        return cmd_scan(argv[2]);
    }

    if (strcmp(cmd, "--session") == 0 && argc >= 3) {
        const char *session_id = argv[2];
        const char *explicit_db = NULL;
        for (int i = 3; i < argc; i++) {
            if (strcmp(argv[i], "--db") == 0 && i + 1 < argc) {
                explicit_db = argv[++i];
            } else if (strncmp(argv[i], "--db=", 5) == 0) {
                explicit_db = argv[i] + 5;
            } else if (strcmp(argv[i], "--compact") == 0) {
                continue;
            } else {
                fprintf(stderr, "Unknown --session option: %s\n", argv[i]);
                return 1;
            }
        }
        char db_path[PATH_MAX];
        if (resolve_db_path(explicit_db, db_path, sizeof(db_path)) != 0) return 1;
        return cmd_session(db_path, session_id);
    }

    if (strcmp(cmd, "--search") == 0 && argc >= 3) {
        SearchOpts opts;
        memset(&opts, 0, sizeof(opts));
        opts.limit = 20;
        opts.context_limit = 6;
        const char *explicit_db = NULL;

        Buf term_buf;
        buf_init(&term_buf, 128);
        for (int i = 2; i < argc; i++) {
            const char *arg = argv[i];
            if (strcmp(arg, "--") == 0) {
                for (int j = i + 1; j < argc; j++) {
                    if (term_buf.len > 0) buf_putc(&term_buf, ' ');
                    buf_puts(&term_buf, argv[j]);
                }
                break;
            }
            if (i == 2) {
                buf_puts(&term_buf, arg);
                continue;
            }
            if (strcmp(arg, "--compact") == 0) {
                opts.compact = true;
            } else if (strcmp(arg, "--db") == 0) {
                if (i + 1 >= argc) return 1;
                explicit_db = argv[++i];
            } else if (strncmp(arg, "--db=", 5) == 0) {
                explicit_db = arg + 5;
            } else if (strcmp(arg, "--limit") == 0) {
                if (i + 1 >= argc || parse_nonneg_i64(argv[++i], &opts.limit) != 0) return 1;
            } else if (strcmp(arg, "--context-limit") == 0) {
                if (i + 1 >= argc || parse_nonneg_i64(argv[++i], &opts.context_limit) != 0 || opts.context_limit > 6) return 1;
            } else if (strcmp(arg, "--snippet-tokens") == 0) {
                if (i + 1 >= argc || parse_nonneg_i64(argv[++i], &opts.snippet_tokens) != 0 || opts.snippet_tokens < 1 || opts.snippet_tokens > 64) return 1;
                opts.has_snippet_tokens = true;
            } else if (strcmp(arg, "--session-id") == 0) {
                if (i + 1 >= argc) return 1;
                opts.session_id = argv[++i];
            } else if (strcmp(arg, "--project-path") == 0) {
                if (i + 1 >= argc) return 1;
                opts.project_path = argv[++i];
            } else if (strcmp(arg, "--after") == 0) {
                if (i + 1 >= argc) return 1;
                opts.after = argv[++i];
            } else if (strcmp(arg, "--before") == 0) {
                if (i + 1 >= argc) return 1;
                opts.before = argv[++i];
            } else if (strcmp(arg, "--source") == 0) {
                if (i + 1 >= argc) return 1;
                opts.source = argv[++i];
            } else if (strcmp(arg, "--nonce") == 0) {
                if (i + 1 >= argc) return 1;
                ++i;
            } else if (strncmp(arg, "--", 2) == 0) {
                fprintf(stderr, "Unknown --search option: %s\n", arg);
                buf_free(&term_buf);
                return 1;
            } else {
                if (term_buf.len > 0) buf_putc(&term_buf, ' ');
                buf_puts(&term_buf, arg);
            }
        }
        buf_putc(&term_buf, '\0');
        opts.term = term_buf.data;
        char db_path[PATH_MAX];
        if (resolve_db_path(explicit_db, db_path, sizeof(db_path)) != 0) {
            buf_free(&term_buf);
            return 1;
        }
        int status = cmd_search(db_path, &opts);
        buf_free(&term_buf);
        return status;
    }

    fprintf(stderr, "Usage: c_ref [--version | --diagnostics [--db PATH] | --search TERM [opts] | --session ID [--db PATH] | --scan PATH]\n");
    return 1;
}
