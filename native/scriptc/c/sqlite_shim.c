// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#include "obelisk_shim.h"

#include <limits.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#ifndef SQLITE_DETERMINISTIC
#define SQLITE_DETERMINISTIC 0x000000800
#endif

#define OB_SQLITE_MAX_PATH 4096

static char g_last_error[512] = "";

static void ob_set_error_msg(const char *msg) {
    if (msg == NULL || msg[0] == '\0') {
        snprintf(g_last_error, sizeof(g_last_error), "%s", "unknown sqlite error");
    } else {
        snprintf(g_last_error, sizeof(g_last_error), "%s", msg);
    }
}

static void ob_set_sqlite_error(sqlite3 *db, int rc) {
    if (db != NULL) {
        const char *errmsg = sqlite3_errmsg(db);
        if (errmsg != NULL && errmsg[0] != '\0') {
            ob_set_error_msg(errmsg);
            return;
        }
    }
    const char *errstr = sqlite3_errstr(rc);
    ob_set_error_msg(errstr);
}

static unsigned char ob_ascii_lower(unsigned char c) {
    if (c >= (unsigned char)'A' && c <= (unsigned char)'Z') {
        return (unsigned char)(c + ((unsigned char)'a' - (unsigned char)'A'));
    }
    return c;
}

static int ob_ascii_contains_nocase(
    const unsigned char *hay,
    int hay_len,
    const unsigned char *needle,
    int needle_len
) {
    if (needle_len <= 0) {
        return 1;
    }
    if (hay == NULL || hay_len < needle_len) {
        return 0;
    }
    const int limit = hay_len - needle_len;
    const unsigned char first = ob_ascii_lower(needle[0]);
    for (int i = 0; i <= limit; i++) {
        if (ob_ascii_lower(hay[i]) != first) {
            continue;
        }
        int matched = 1;
        for (int j = 1; j < needle_len; j++) {
            if (ob_ascii_lower(hay[i + j]) != ob_ascii_lower(needle[j])) {
                matched = 0;
                break;
            }
        }
        if (matched) {
            return 1;
        }
    }
    return 0;
}

static void ob_catalogue_contains_fn(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
    if (argc < 4) {
        sqlite3_result_int(ctx, 0);
        return;
    }
    if (sqlite3_value_type(argv[3]) == SQLITE_NULL) {
        sqlite3_result_int(ctx, 1);
        return;
    }
    const unsigned char *needle = sqlite3_value_text(argv[3]);
    const int needle_len = sqlite3_value_bytes(argv[3]);
    if (needle == NULL || needle_len <= 0) {
        sqlite3_result_int(ctx, 1);
        return;
    }

    for (int k = 0; k < 3; k++) {
        if (sqlite3_value_type(argv[k]) == SQLITE_NULL) {
            continue;
        }
        const unsigned char *hay = sqlite3_value_text(argv[k]);
        const int hay_len = sqlite3_value_bytes(argv[k]);
        if (ob_ascii_contains_nocase(hay, hay_len, needle, needle_len)) {
            sqlite3_result_int(ctx, 1);
            return;
        }
    }

    sqlite3_result_int(ctx, 0);
}

static int ob_exec_pragma(sqlite3 *db, const char *sql) {
    char *errmsg = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &errmsg);
    if (rc != SQLITE_OK) {
        if (errmsg != NULL) {
            ob_set_error_msg(errmsg);
            sqlite3_free(errmsg);
        } else {
            ob_set_sqlite_error(db, rc);
        }
    } else if (errmsg != NULL) {
        sqlite3_free(errmsg);
    }
    return rc;
}

static int ob_build_immutable_uri(const char *cpath, char *out_uri, size_t out_cap) {
    size_t pos = 0;
    const char *prefix = "file:";
    const char *suffix = "?immutable=1";
    const size_t prefix_len = strlen(prefix);
    const size_t suffix_len = strlen(suffix);
    if (prefix_len + suffix_len + 2 >= out_cap) {
        return 0;
    }
    memcpy(out_uri, prefix, prefix_len);
    pos = prefix_len;

    for (size_t i = 0; cpath[i] != '\0'; i++) {
        unsigned char ch = (unsigned char)cpath[i];
        const char *esc = NULL;
        if (ch == '%') esc = "%25";
        else if (ch == '?') esc = "%3F";
        else if (ch == '#') esc = "%23";
        else if (ch == ' ') esc = "%20";

        if (esc != NULL) {
            if (pos + 3 + suffix_len >= out_cap) {
                return 0;
            }
            memcpy(out_uri + pos, esc, 3);
            pos += 3;
        } else {
            if (pos + 1 + suffix_len >= out_cap) {
                return 0;
            }
            out_uri[pos++] = (char)ch;
        }
    }

    memcpy(out_uri + pos, suffix, suffix_len);
    pos += suffix_len;
    out_uri[pos] = '\0';
    return 1;
}

static sqlite3 *ob_try_open_configured(const char *target, int flags, int *out_rc) {
    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2(target, &db, flags, NULL);
    if (rc != SQLITE_OK || db == NULL) {
        if (out_rc != NULL) *out_rc = rc;
        ob_set_sqlite_error(db, rc);
        if (db != NULL) {
            sqlite3_close_v2(db);
        }
        return NULL;
    }

    rc = sqlite3_busy_timeout(db, 250);
    if (rc != SQLITE_OK) {
        if (out_rc != NULL) *out_rc = rc;
        ob_set_sqlite_error(db, rc);
        sqlite3_close_v2(db);
        return NULL;
    }

    if ((rc = ob_exec_pragma(db, "PRAGMA query_only = ON;")) != SQLITE_OK ||
        (rc = ob_exec_pragma(db, "PRAGMA temp_store = MEMORY;")) != SQLITE_OK ||
        (rc = ob_exec_pragma(db, "PRAGMA cache_size = -16384;")) != SQLITE_OK ||
        (rc = ob_exec_pragma(db, "PRAGMA mmap_size = 67108864;")) != SQLITE_OK) {
        if (out_rc != NULL) *out_rc = rc;
        sqlite3_close_v2(db);
        return NULL;
    }

    rc = sqlite3_create_function_v2(
        db,
        "catalogue_contains",
        4,
        SQLITE_UTF8 | SQLITE_DETERMINISTIC,
        NULL,
        ob_catalogue_contains_fn,
        NULL,
        NULL,
        NULL
    );
    if (rc != SQLITE_OK) {
        if (out_rc != NULL) *out_rc = rc;
        ob_set_sqlite_error(db, rc);
        sqlite3_close_v2(db);
        return NULL;
    }

    sqlite3_stmt *probe = NULL;
    rc = sqlite3_prepare_v2(db, "SELECT count(*) FROM sqlite_master;", -1, &probe, NULL);
    if (rc != SQLITE_OK || probe == NULL) {
        if (out_rc != NULL) *out_rc = rc;
        ob_set_sqlite_error(db, rc);
        if (probe != NULL) {
            sqlite3_finalize(probe);
        }
        sqlite3_close_v2(db);
        return NULL;
    }

    rc = sqlite3_step(probe);
    if (rc != SQLITE_ROW && rc != SQLITE_DONE) {
        if (out_rc != NULL) *out_rc = rc;
        ob_set_sqlite_error(db, rc);
        sqlite3_finalize(probe);
        sqlite3_close_v2(db);
        return NULL;
    }
    sqlite3_finalize(probe);

    if (out_rc != NULL) *out_rc = SQLITE_OK;
    return db;
}

void *ob_sqlite_open_readonly(const uint8_t *path_ptr, size_t path_len) {
    g_last_error[0] = '\0';

    if (path_ptr == NULL || path_len == 0) {
        ob_set_error_msg("database path must not be empty");
        return NULL;
    }
    if (path_len >= OB_SQLITE_MAX_PATH) {
        ob_set_error_msg("database path exceeds maximum length");
        return NULL;
    }
    if (memchr(path_ptr, '\0', path_len) != NULL) {
        ob_set_error_msg("database path contains embedded NUL byte");
        return NULL;
    }

    char cpath[OB_SQLITE_MAX_PATH];
    memcpy(cpath, path_ptr, path_len);
    cpath[path_len] = '\0';

    struct stat st;
    if (stat(cpath, &st) != 0 || !S_ISREG(st.st_mode)) {
        ob_set_error_msg("unable to open database file");
        return NULL;
    }

    int rc = SQLITE_OK;
    sqlite3 *db = ob_try_open_configured(cpath, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, &rc);
    if (db != NULL) {
        return (void *)db;
    }

    // On macOS system libsqlite3, a WAL-mode database whose -wal/-shm files were
    // cleanly removed when the last writer closed fails SQLITE_OPEN_READONLY with
    // SQLITE_CANTOPEN because unixOpenSharedMemory opens -shm without O_CREAT.
    // Retry without SQLITE_OPEN_CREATE while immediately enforcing PRAGMA query_only = ON
    // so -shm can be mapped for live WAL coordination without permitting any SQL writes.
    if ((rc & 0xff) == SQLITE_CANTOPEN || (rc & 0xff) == SQLITE_READONLY) {
        int rc_rw = SQLITE_OK;
        db = ob_try_open_configured(cpath, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, &rc_rw);
        if (db != NULL) {
            return (void *)db;
        }

        // Final fallback for quiescent WAL databases on strictly read-only mounts/directories.
        char uri[OB_SQLITE_MAX_PATH * 3 + 32];
        if (ob_build_immutable_uri(cpath, uri, sizeof(uri))) {
            int rc_imm = SQLITE_OK;
            db = ob_try_open_configured(
                uri,
                SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX,
                &rc_imm
            );
            if (db != NULL) {
                return (void *)db;
            }
        }
    }

    return NULL;
}

void ob_sqlite_close(void *db_ptr) {
    if (db_ptr != NULL) {
        sqlite3_close_v2((sqlite3 *)db_ptr);
    }
}

void ob_sqlite_last_error(ob_string_cb cb, void *ctx) {
    if (cb != NULL) {
        cb((const uint8_t *)g_last_error, strlen(g_last_error), ctx);
    }
}

int64_t ob_sqlite_pragma_int64(void *db_ptr, const uint8_t *name_ptr, size_t name_len) {
    if (db_ptr == NULL || name_ptr == NULL || name_len == 0) {
        return -1;
    }

    const char *sql = NULL;
    int allow_empty_zero = 0;
    if (name_len == 12 && memcmp(name_ptr, "busy_timeout", 12) == 0) {
        sql = "PRAGMA busy_timeout;";
    } else if (name_len == 10 && memcmp(name_ptr, "cache_size", 10) == 0) {
        sql = "PRAGMA cache_size;";
    } else if (name_len == 9 && memcmp(name_ptr, "mmap_size", 9) == 0) {
        sql = "PRAGMA mmap_size;";
        allow_empty_zero = 1;
    } else if (name_len == 10 && memcmp(name_ptr, "query_only", 10) == 0) {
        sql = "PRAGMA query_only;";
    } else if (name_len == 10 && memcmp(name_ptr, "temp_store", 10) == 0) {
        sql = "PRAGMA temp_store;";
    } else if (name_len == 9 && memcmp(name_ptr, "page_size", 9) == 0) {
        sql = "PRAGMA page_size;";
    } else {
        return -1;
    }

    sqlite3 *db = (sqlite3 *)db_ptr;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK || stmt == NULL) {
        ob_set_sqlite_error(db, rc);
        if (stmt != NULL) {
            sqlite3_finalize(stmt);
        }
        return -1;
    }

    int64_t result = -1;
    rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) {
        result = (int64_t)sqlite3_column_int64(stmt, 0);
    } else if (rc == SQLITE_DONE && allow_empty_zero) {
        result = 0;
    } else if (rc != SQLITE_DONE) {
        ob_set_sqlite_error(db, rc);
    }

    sqlite3_finalize(stmt);
    return result;
}

void *ob_sqlite_prepare(void *db_ptr, const uint8_t *sql_ptr, size_t sql_len) {
    if (db_ptr == NULL) {
        ob_set_error_msg("null database handle in prepare");
        return NULL;
    }
    if (sql_ptr == NULL || sql_len == 0) {
        ob_set_error_msg("SQL query must not be empty");
        return NULL;
    }
    if (sql_len > (size_t)INT_MAX) {
        ob_set_error_msg("SQL query exceeds maximum length");
        return NULL;
    }
    if (memchr(sql_ptr, '\0', sql_len) != NULL) {
        ob_set_error_msg("SQL query contains embedded NUL byte");
        return NULL;
    }

    sqlite3 *db = (sqlite3 *)db_ptr;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, (const char *)sql_ptr, (int)sql_len, &stmt, NULL);
    if (rc != SQLITE_OK || stmt == NULL) {
        ob_set_sqlite_error(db, rc);
        if (stmt != NULL) {
            sqlite3_finalize(stmt);
        }
        return NULL;
    }

    return (void *)stmt;
}

int32_t ob_sqlite_bind_text(void *stmt_ptr, int32_t idx, const uint8_t *val_ptr, size_t val_len) {
    if (stmt_ptr == NULL) {
        ob_set_error_msg("null statement handle in bind_text");
        return SQLITE_MISUSE;
    }
    if (val_len > (size_t)INT_MAX) {
        ob_set_error_msg("bound text exceeds maximum length");
        return SQLITE_TOOBIG;
    }
    if (val_len > 0 && val_ptr == NULL) {
        ob_set_error_msg("null text pointer with non-zero length in bind_text");
        return SQLITE_MISUSE;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    const char *safe_ptr = (val_len == 0) ? "" : (const char *)val_ptr;
    int rc = sqlite3_bind_text(stmt, (int)idx, safe_ptr, (int)val_len, SQLITE_TRANSIENT);
    if (rc != SQLITE_OK) {
        ob_set_sqlite_error(sqlite3_db_handle(stmt), rc);
    }
    return (int32_t)rc;
}

int32_t ob_sqlite_bind_int64(void *stmt_ptr, int32_t idx, int64_t val) {
    if (stmt_ptr == NULL) {
        ob_set_error_msg("null statement handle in bind_int64");
        return SQLITE_MISUSE;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    int rc = sqlite3_bind_int64(stmt, (int)idx, (sqlite3_int64)val);
    if (rc != SQLITE_OK) {
        ob_set_sqlite_error(sqlite3_db_handle(stmt), rc);
    }
    return (int32_t)rc;
}

int32_t ob_sqlite_bind_null(void *stmt_ptr, int32_t idx) {
    if (stmt_ptr == NULL) {
        ob_set_error_msg("null statement handle in bind_null");
        return SQLITE_MISUSE;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    int rc = sqlite3_bind_null(stmt, (int)idx);
    if (rc != SQLITE_OK) {
        ob_set_sqlite_error(sqlite3_db_handle(stmt), rc);
    }
    return (int32_t)rc;
}

int32_t ob_sqlite_step(void *stmt_ptr) {
    if (stmt_ptr == NULL) {
        ob_set_error_msg("null statement handle in step");
        return -SQLITE_MISUSE;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    int rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) {
        return 1;
    }
    if (rc == SQLITE_DONE) {
        return 0;
    }

    ob_set_sqlite_error(sqlite3_db_handle(stmt), rc);
    return (rc > 0) ? -(int32_t)rc : -1;
}

int32_t ob_sqlite_reset(void *stmt_ptr) {
    if (stmt_ptr == NULL) {
        ob_set_error_msg("null statement handle in reset");
        return SQLITE_MISUSE;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    int rc = sqlite3_reset(stmt);
    if (rc != SQLITE_OK) {
        ob_set_sqlite_error(sqlite3_db_handle(stmt), rc);
    }
    return (int32_t)rc;
}

void ob_sqlite_finalize(void *stmt_ptr) {
    if (stmt_ptr != NULL) {
        sqlite3_finalize((sqlite3_stmt *)stmt_ptr);
    }
}

int32_t ob_sqlite_column_type(void *stmt_ptr, int32_t col) {
    if (stmt_ptr == NULL) {
        return SQLITE_NULL;
    }
    return (int32_t)sqlite3_column_type((sqlite3_stmt *)stmt_ptr, (int)col);
}

int64_t ob_sqlite_column_int64(void *stmt_ptr, int32_t col) {
    if (stmt_ptr == NULL) {
        return 0;
    }
    return (int64_t)sqlite3_column_int64((sqlite3_stmt *)stmt_ptr, (int)col);
}

double ob_sqlite_column_double(void *stmt_ptr, int32_t col) {
    if (stmt_ptr == NULL) {
        return 0.0;
    }
    return sqlite3_column_double((sqlite3_stmt *)stmt_ptr, (int)col);
}

int32_t ob_sqlite_column_text(void *stmt_ptr, int32_t col, ob_string_cb cb, void *ctx) {
    if (stmt_ptr == NULL) {
        return 0;
    }

    sqlite3_stmt *stmt = (sqlite3_stmt *)stmt_ptr;
    if (sqlite3_column_type(stmt, (int)col) == SQLITE_NULL) {
        return 0;
    }

    const unsigned char *txt = sqlite3_column_text(stmt, (int)col);
    int bytes = sqlite3_column_bytes(stmt, (int)col);
    if (bytes < 0) {
        bytes = 0;
    }

    const uint8_t *safe_ptr = (txt != NULL) ? (const uint8_t *)txt : (const uint8_t *)"";
    if (cb != NULL) {
        cb(safe_ptr, (size_t)bytes, ctx);
    }
    return 1;
}
