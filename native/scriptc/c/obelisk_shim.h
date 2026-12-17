// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#ifndef OBELISK_SHIM_H
#define OBELISK_SHIM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// UI mode constants
#define OB_MODE_SESSIONS 0
#define OB_MODE_MEMORIES 1
#define OB_MODE_SETTINGS 2

// UI event kind constants
#define OB_EVT_NONE              0
#define OB_EVT_QUIT              1
#define OB_EVT_MODE_CHANGED      2
#define OB_EVT_SEARCH_CHANGED    3
#define OB_EVT_SOURCE_CHANGED    4
#define OB_EVT_PROJECT_CHANGED   5
#define OB_EVT_SIDEBAR_SELECTED  6
#define OB_EVT_TIMELINE_SELECTED 7
#define OB_EVT_SUBAGENT_SELECTED 8
#define OB_EVT_ACTION_PRIMARY    9
#define OB_EVT_ACTION_SECONDARY  10
#define OB_EVT_ACTION_JUMP       11
#define OB_EVT_TRIGGER_BUILD     12
#define OB_EVT_REFRESH           13
#define OB_EVT_FS_CHANGED        14
#define OB_EVT_BUILD_FINISHED    15

// Build state constants
#define OB_BUILD_IDLE      0
#define OB_BUILD_RUNNING   1
#define OB_BUILD_SUCCEEDED 2
#define OB_BUILD_FAILED    3

typedef void (*ob_string_cb)(const uint8_t *ptr, size_t len, void *ctx);
typedef void (*ob_status_cb)(int32_t state, int32_t exit_code, const uint8_t *ptr, size_t len, void *ctx);
typedef void (*ob_event_cb)(int32_t kind, int32_t arg, const uint8_t *ptr, size_t len, void *ctx);

// Read-only system libsqlite3 WAL shim (c/sqlite_shim.c)
void *ob_sqlite_open_readonly(const uint8_t *path_ptr, size_t path_len);
void ob_sqlite_close(void *db_ptr);
void ob_sqlite_last_error(ob_string_cb cb, void *ctx);
int64_t ob_sqlite_pragma_int64(void *db_ptr, const uint8_t *name_ptr, size_t name_len);

void *ob_sqlite_prepare(void *db_ptr, const uint8_t *sql_ptr, size_t sql_len);
int32_t ob_sqlite_bind_text(void *stmt_ptr, int32_t idx, const uint8_t *val_ptr, size_t val_len);
int32_t ob_sqlite_bind_int64(void *stmt_ptr, int32_t idx, int64_t val);
int32_t ob_sqlite_bind_null(void *stmt_ptr, int32_t idx);
int32_t ob_sqlite_step(void *stmt_ptr);
int32_t ob_sqlite_reset(void *stmt_ptr);
void ob_sqlite_finalize(void *stmt_ptr);

int32_t ob_sqlite_column_type(void *stmt_ptr, int32_t col);
int64_t ob_sqlite_column_int64(void *stmt_ptr, int32_t col);
double ob_sqlite_column_double(void *stmt_ptr, int32_t col);
int32_t ob_sqlite_column_text(void *stmt_ptr, int32_t col, ob_string_cb cb, void *ctx);

// Platform, FSEvents, safe file reveal, background build, and AppKit UI shim
// (c/macos_appkit.m on macOS; c/linux_headless.c on Linux)
uint8_t ob_platform_is_macos(void);
uint8_t ob_reveal_file(const uint8_t *path_ptr, size_t path_len);

uint8_t ob_fsevents_start(const uint8_t *dirs_newline_ptr, size_t dirs_newline_len);
void ob_fsevents_stop(void);
uint8_t ob_fsevents_consume_dirty(void);

uint8_t ob_build_trigger(const uint8_t *obelisk_home_ptr, size_t obelisk_home_len);
int32_t ob_build_status(ob_status_cb cb, void *ctx);

uint8_t ob_ui_init(const uint8_t *title_ptr, size_t title_len, int32_t width, int32_t height);
void ob_ui_set_mode(int32_t mode);
void ob_ui_set_search_text(const uint8_t *text_ptr, size_t text_len);
void ob_ui_set_status(
    const uint8_t *status_ptr, size_t status_len,
    const uint8_t *header_title_ptr, size_t header_title_len,
    const uint8_t *header_meta_ptr, size_t header_meta_len);
void ob_ui_set_filter_options(
    const uint8_t *sources_ptr, size_t sources_len, int32_t selected_source_idx,
    const uint8_t *projects_ptr, size_t projects_len, int32_t selected_project_idx);
void ob_ui_set_subagent_options(
    const uint8_t *subagents_ptr, size_t subagents_len, int32_t selected_idx);

void ob_ui_sidebar_begin(int32_t count);
void ob_ui_sidebar_set_row(
    int32_t idx,
    const uint8_t *primary_ptr, size_t primary_len,
    const uint8_t *secondary_ptr, size_t secondary_len);
void ob_ui_sidebar_commit(int32_t selected_idx);

void ob_ui_timeline_begin(int32_t count);
void ob_ui_timeline_set_row(
    int32_t idx,
    const uint8_t *badge_ptr, size_t badge_len,
    const uint8_t *meta_ptr, size_t meta_len,
    const uint8_t *preview_ptr, size_t preview_len,
    uint8_t is_error);
void ob_ui_timeline_commit(int32_t selected_idx);

void ob_ui_set_detail_text(const uint8_t *text_ptr, size_t text_len);
void ob_ui_set_actions(
    uint8_t can_primary, const uint8_t *primary_ptr, size_t primary_len,
    uint8_t can_secondary, const uint8_t *secondary_ptr, size_t secondary_len,
    uint8_t can_jump);

int32_t ob_ui_next_event(int32_t wait_ms, ob_event_cb cb, void *ctx);
void ob_ui_shutdown(void);

#ifdef __cplusplus
}
#endif

#endif // OBELISK_SHIM_H
