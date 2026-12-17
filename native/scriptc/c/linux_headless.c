// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

#define _POSIX_C_SOURCE 200809L

#include "obelisk_shim.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define OB_LINUX_MAX_PATH 4096
#define OB_BUILD_OUTPUT_CAP 32768

static int32_t g_build_state = OB_BUILD_IDLE;
static int32_t g_build_exit_code = 0;
static pid_t g_build_pid = -1;
static int g_build_pipe_fd = -1;
static char g_build_output[OB_BUILD_OUTPUT_CAP];
static size_t g_build_output_len = 0;

static int ob_write_all(int fd, const char *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return -1;
        }
        if (n == 0) {
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static void ob_append_build_output(const char *chunk, size_t chunk_len) {
    if (chunk == NULL || chunk_len == 0) {
        return;
    }
    const size_t max_len = OB_BUILD_OUTPUT_CAP - 1;
    if (chunk_len >= max_len) {
        memcpy(g_build_output, chunk + (chunk_len - max_len), max_len);
        g_build_output_len = max_len;
        g_build_output[g_build_output_len] = '\0';
        return;
    }
    if (g_build_output_len + chunk_len > max_len) {
        const size_t drop = (g_build_output_len + chunk_len) - max_len;
        memmove(g_build_output, g_build_output + drop, g_build_output_len - drop);
        g_build_output_len -= drop;
    }
    memcpy(g_build_output + g_build_output_len, chunk, chunk_len);
    g_build_output_len += chunk_len;
    g_build_output[g_build_output_len] = '\0';
}

static void ob_drain_build_pipe(void) {
    if (g_build_pipe_fd < 0) {
        return;
    }
    char tmp[4096];
    for (;;) {
        ssize_t n = read(g_build_pipe_fd, tmp, sizeof(tmp));
        if (n > 0) {
            ob_append_build_output(tmp, (size_t)n);
            continue;
        }
        if (n == 0) {
            close(g_build_pipe_fd);
            g_build_pipe_fd = -1;
            break;
        }
        if (errno == EINTR) {
            continue;
        }
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            break;
        }
        close(g_build_pipe_fd);
        g_build_pipe_fd = -1;
        break;
    }
}

static void ob_poll_build_process(void) {
    ob_drain_build_pipe();

    if (g_build_pid <= 0) {
        return;
    }

    int status = 0;
    pid_t w = waitpid(g_build_pid, &status, WNOHANG);
    if (w == 0) {
        return;
    }
    if (w < 0) {
        if (errno == EINTR) {
            return;
        }
        if (g_build_pipe_fd >= 0) {
            close(g_build_pipe_fd);
            g_build_pipe_fd = -1;
        }
        g_build_pid = -1;
        g_build_exit_code = 1;
        g_build_state = OB_BUILD_FAILED;
        return;
    }

    ob_drain_build_pipe();
    if (g_build_pipe_fd >= 0) {
        close(g_build_pipe_fd);
        g_build_pipe_fd = -1;
    }
    g_build_pid = -1;

    if (WIFEXITED(status)) {
        g_build_exit_code = (int32_t)WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        g_build_exit_code = 128 + (int32_t)WTERMSIG(status);
    } else {
        g_build_exit_code = 1;
    }

    g_build_state = (g_build_exit_code == 0) ? OB_BUILD_SUCCEEDED : OB_BUILD_FAILED;
}

static int ob_has_js_suffix(const char *path) {
    size_t n = strlen(path);
    if (n >= 3 && strcmp(path + (n - 3), ".js") == 0) {
        return 1;
    }
    if (n >= 4 && strcmp(path + (n - 4), ".mjs") == 0) {
        return 1;
    }
    return 0;
}

uint8_t ob_platform_is_macos(void) {
    return 0;
}

uint8_t ob_reveal_file(const uint8_t *path_ptr, size_t path_len) {
    if (path_ptr == NULL || path_len == 0 || path_len >= OB_LINUX_MAX_PATH) {
        return 0;
    }
    if (memchr(path_ptr, '\0', path_len) != NULL) {
        return 0;
    }

    char cpath[OB_LINUX_MAX_PATH];
    memcpy(cpath, path_ptr, path_len);
    cpath[path_len] = '\0';

    struct stat st;
    if (stat(cpath, &st) != 0) {
        return 0;
    }

    const char *reveal_log = getenv("OBELISK_TEST_REVEAL_LOG");
    if (reveal_log == NULL || reveal_log[0] == '\0') {
        return 0;
    }

    int fd = open(reveal_log, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        return 0;
    }

    int ok = (ob_write_all(fd, cpath, path_len) == 0 && ob_write_all(fd, "\n", 1) == 0);
    close(fd);
    return ok ? 1 : 0;
}

uint8_t ob_fsevents_start(const uint8_t *dirs_newline_ptr, size_t dirs_newline_len) {
    (void)dirs_newline_ptr;
    (void)dirs_newline_len;
    return 0;
}

void ob_fsevents_stop(void) {
}

uint8_t ob_fsevents_consume_dirty(void) {
    return 0;
}

uint8_t ob_build_trigger(const uint8_t *obelisk_home_ptr, size_t obelisk_home_len) {
    ob_poll_build_process();
    if (g_build_state == OB_BUILD_RUNNING) {
        return 0;
    }

    char home_buf[OB_LINUX_MAX_PATH];
    int has_home = 0;
    if (obelisk_home_len > 0) {
        if (obelisk_home_ptr == NULL || obelisk_home_len >= OB_LINUX_MAX_PATH) {
            return 0;
        }
        if (memchr(obelisk_home_ptr, '\0', obelisk_home_len) != NULL) {
            return 0;
        }
        memcpy(home_buf, obelisk_home_ptr, obelisk_home_len);
        home_buf[obelisk_home_len] = '\0';
        has_home = 1;
    }

    int pipefd[2];
    if (pipe(pipefd) != 0) {
        return 0;
    }

    int rflags = fcntl(pipefd[0], F_GETFL, 0);
    if (rflags >= 0) {
        (void)fcntl(pipefd[0], F_SETFL, rflags | O_NONBLOCK);
    }
    (void)fcntl(pipefd[0], F_SETFD, FD_CLOEXEC);
    (void)fcntl(pipefd[1], F_SETFD, FD_CLOEXEC);

    g_build_output_len = 0;
    g_build_output[0] = '\0';
    g_build_exit_code = 0;

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        g_build_state = OB_BUILD_FAILED;
        g_build_exit_code = 1;
        ob_append_build_output("fork() failed for obelisk --build\n", 34);
        return 0;
    }

    if (pid == 0) {
        close(pipefd[0]);

        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            if (devnull > STDERR_FILENO) {
                close(devnull);
            }
        }
        (void)dup2(pipefd[1], STDOUT_FILENO);
        (void)dup2(pipefd[1], STDERR_FILENO);
        if (pipefd[1] > STDERR_FILENO) {
            close(pipefd[1]);
        }

        if (has_home) {
            (void)setenv("OBELISK_HOME", home_buf, 1);
        }

        const char *old_path = getenv("PATH");
        const char *user_home = getenv("HOME");
        char augmented_path[4096];
        if (user_home != NULL && user_home[0] != '\0') {
            snprintf(
                augmented_path,
                sizeof(augmented_path),
                "%s:/opt/homebrew/bin:/usr/local/bin:%s/.local/bin:/usr/bin:/bin",
                (old_path != NULL && old_path[0] != '\0') ? old_path : "/usr/bin:/bin",
                user_home
            );
        } else {
            snprintf(
                augmented_path,
                sizeof(augmented_path),
                "%s:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                (old_path != NULL && old_path[0] != '\0') ? old_path : "/usr/bin:/bin"
            );
        }
        (void)setenv("PATH", augmented_path, 1);

        const char *cli_bin = getenv("OBELISK_CLI_BIN");
        if (cli_bin == NULL || cli_bin[0] == '\0') {
            cli_bin = "obelisk";
        }

        char *argv_exec[3];
        argv_exec[0] = (char *)cli_bin;
        argv_exec[1] = "--build";
        argv_exec[2] = NULL;
        execvp(cli_bin, argv_exec);

        if (errno == EACCES && ob_has_js_suffix(cli_bin)) {
            char *node_argv[4];
            node_argv[0] = "node";
            node_argv[1] = (char *)cli_bin;
            node_argv[2] = "--build";
            node_argv[3] = NULL;
            execvp("node", node_argv);
        }

        dprintf(STDERR_FILENO, "Failed to exec %s --build: %s\n", cli_bin, strerror(errno));
        _exit(127);
    }

    close(pipefd[1]);
    g_build_pid = pid;
    g_build_pipe_fd = pipefd[0];
    g_build_state = OB_BUILD_RUNNING;
    return 1;
}

int32_t ob_build_status(ob_status_cb cb, void *ctx) {
    ob_poll_build_process();
    if (cb != NULL) {
        cb(
            g_build_state,
            g_build_exit_code,
            (const uint8_t *)g_build_output,
            g_build_output_len,
            ctx
        );
    }
    return g_build_state;
}

uint8_t ob_ui_init(const uint8_t *title_ptr, size_t title_len, int32_t width, int32_t height) {
    (void)title_ptr;
    (void)title_len;
    (void)width;
    (void)height;
    return 0;
}

void ob_ui_set_mode(int32_t mode) {
    (void)mode;
}

void ob_ui_set_search_text(const uint8_t *text_ptr, size_t text_len) {
    (void)text_ptr;
    (void)text_len;
}

void ob_ui_set_status(
    const uint8_t *status_ptr,
    size_t status_len,
    const uint8_t *header_title_ptr,
    size_t header_title_len,
    const uint8_t *header_meta_ptr,
    size_t header_meta_len
) {
    (void)status_ptr;
    (void)status_len;
    (void)header_title_ptr;
    (void)header_title_len;
    (void)header_meta_ptr;
    (void)header_meta_len;
}

void ob_ui_set_filter_options(
    const uint8_t *sources_ptr,
    size_t sources_len,
    int32_t selected_source_idx,
    const uint8_t *projects_ptr,
    size_t projects_len,
    int32_t selected_project_idx
) {
    (void)sources_ptr;
    (void)sources_len;
    (void)selected_source_idx;
    (void)projects_ptr;
    (void)projects_len;
    (void)selected_project_idx;
}

void ob_ui_set_subagent_options(
    const uint8_t *subagents_ptr,
    size_t subagents_len,
    int32_t selected_idx
) {
    (void)subagents_ptr;
    (void)subagents_len;
    (void)selected_idx;
}

void ob_ui_sidebar_begin(int32_t count) {
    (void)count;
}

void ob_ui_sidebar_set_row(
    int32_t idx,
    const uint8_t *primary_ptr,
    size_t primary_len,
    const uint8_t *secondary_ptr,
    size_t secondary_len
) {
    (void)idx;
    (void)primary_ptr;
    (void)primary_len;
    (void)secondary_ptr;
    (void)secondary_len;
}

void ob_ui_sidebar_commit(int32_t selected_idx) {
    (void)selected_idx;
}

void ob_ui_timeline_begin(int32_t count) {
    (void)count;
}

void ob_ui_timeline_set_row(
    int32_t idx,
    const uint8_t *badge_ptr,
    size_t badge_len,
    const uint8_t *meta_ptr,
    size_t meta_len,
    const uint8_t *preview_ptr,
    size_t preview_len,
    uint8_t is_error
) {
    (void)idx;
    (void)badge_ptr;
    (void)badge_len;
    (void)meta_ptr;
    (void)meta_len;
    (void)preview_ptr;
    (void)preview_len;
    (void)is_error;
}

void ob_ui_timeline_commit(int32_t selected_idx) {
    (void)selected_idx;
}

void ob_ui_set_detail_text(const uint8_t *text_ptr, size_t text_len) {
    (void)text_ptr;
    (void)text_len;
}

void ob_ui_set_actions(
    uint8_t can_primary,
    const uint8_t *primary_ptr,
    size_t primary_len,
    uint8_t can_secondary,
    const uint8_t *secondary_ptr,
    size_t secondary_len,
    uint8_t can_jump
) {
    (void)can_primary;
    (void)primary_ptr;
    (void)primary_len;
    (void)can_secondary;
    (void)secondary_ptr;
    (void)secondary_len;
    (void)can_jump;
}

int32_t ob_ui_next_event(int32_t wait_ms, ob_event_cb cb, void *ctx) {
    (void)wait_ms;
    if (cb != NULL) {
        cb(OB_EVT_QUIT, 0, (const uint8_t *)"", 0, ctx);
    }
    return OB_EVT_QUIT;
}

void ob_ui_shutdown(void) {
}
