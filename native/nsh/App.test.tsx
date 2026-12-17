// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { expect, open, test } from "nsh/test";
import { ObeliskFixture } from "obelisk-store";

async function withSeededHome<T>(
  fn: (ctx: { homeDir: string; mockCli: string }) => Promise<T>,
): Promise<T> {
  const homeDir = ObeliskFixture.seedTempHome();
  const mockCli = ObeliskFixture.writeMockCli(homeDir);
  try {
    return await fn({ homeDir, mockCli });
  } finally {
    ObeliskFixture.cleanupTempHome(homeDir);
  }
}

test(
  "opens fast on macOS desktop viewport and filters Sessions catalogue via messages_fts and facets",
  async () => {
    await withSeededHome(async ({ homeDir }) => {
      const app = await open("./App.tsx", {
        width: 1280,
        height: 820,
        platform: "macos",
        host: { params: { obeliskHome: homeDir } },
      });

      // Single-hop read-only WAL startup renders catalogue + first timeline on initial commit.
      expect(app.shows("id:window-chrome")).toBe(true);
      expect(app.shows("id:wal-status-badge")).toBe(true);
      expect(app.texts()).toContain("WAL Read-Only");
      expect(app.workCounts().commits).toBeLessThanOrEqual(5);

      // Default catalogue shows the 3 titled sessions and hides the untitled quiet session.
      expect(app.texts()).toContain("3 sessions");
      expect(app.shows("id:session-row-codex:/workspace/obelisk:sess-002")).toBe(
        true,
      );
      expect(app.shows("id:session-row-pi:/workspace/dotfiles:sess-003")).toBe(
        true,
      );
      expect(
        app.shows("id:session-row-claude:/workspace/obelisk:sess-001"),
      ).toBe(true);
      expect(
        app.shows("id:session-row-claude:/workspace/scratch:sess-quiet"),
      ).toBe(false);

      // Toggle Quiet sessions on and back off.
      await app.press("id:btn-toggle-quiet");
      expect(app.texts()).toContain("4 sessions");
      expect(
        app.shows("id:session-row-claude:/workspace/scratch:sess-quiet"),
      ).toBe(true);
      await app.press("id:btn-toggle-quiet");
      expect(app.texts()).toContain("3 sessions");

      // Filter by provider source ("Codex (1)").
      await app.press("id:filter-source");
      await app.press("text:Codex (1)");
      expect(app.texts()).toContain("1 session");
      expect(app.shows("id:session-row-codex:/workspace/obelisk:sess-002")).toBe(
        true,
      );
      expect(
        app.shows("id:session-row-claude:/workspace/obelisk:sess-001"),
      ).toBe(false);

      // Reset filters and filter by project ("dotfiles (1)").
      await app.press("id:btn-clear-filters");
      expect(app.texts()).toContain("3 sessions");
      await app.press("id:filter-project");
      await app.press("text:dotfiles (1)");
      expect(app.texts()).toContain("1 session");
      expect(app.shows("id:session-row-pi:/workspace/dotfiles:sess-003")).toBe(
        true,
      );
      await app.press("id:btn-clear-filters");

      // Full-text search via messages_fts displays FTS5 badge and match hit count.
      await app.type("id:sessions-search", "cache_size");
      expect(app.shows("id:badge-fts5")).toBe(true);
      expect(app.texts()).toContain("1 session");
      expect(
        app.shows("id:session-row-claude:/workspace/obelisk:sess-001"),
      ).toBe(true);

      // Superseded `inactive` and `hidden` records must never surface via messages_fts.
      await app.clear("id:sessions-search");
      await app.type("id:sessions-search", "INACTIVE_SUPERSEDED_SECRET");
      expect(app.shows("id:sessions-empty-results")).toBe(true);
      expect(app.texts()).toContain("No matching sessions");

      await app.clear("id:sessions-search");
      await app.type("id:sessions-search", "HIDDEN_TRANSPORT_ENVELOPE_PAYLOAD");
      expect(app.shows("id:sessions-empty-results")).toBe(true);
    });
  },
);

test(
  "renders canonical ADR-0007 session timeline, native diffs, skills, workflows, and subagent inspector with zero provider branching",
  async () => {
    await withSeededHome(async ({ homeDir }) => {
      const app = await open("./App.tsx", {
        width: 1280,
        height: 820,
        platform: "macos",
        host: { params: { obeliskHome: homeDir } },
      });

      // Newest session (`codex:/workspace/obelisk:sess-002`) is selected on launch.
      expect(app.texts()).toContain("Port session timeline to Native Shell");
      expect(app.shows("id:thinking-toggle-codex-ans-1")).toBe(true);

      // Expand Codex `apply_patch` tool call -> native CodeDiff (`DiffView`) mounts.
      await app.press("id:tool-toggle-call-codex-patch-1");
      expect(app.shows("id:tool-diff-call-codex-patch-1")).toBe(true);

      // Toggle Unified -> Split diff layout.
      expect(app.texts()).toContain("Unified");
      await app.press("id:btn-diff-layout");
      expect(app.texts()).toContain("Split");

      // Expand failed `exec_command` tool call -> error output renders cleanly.
      await app.press("id:tool-toggle-call-codex-cmd-1");
      expect(app.texts()).toContain("ERROR OUTPUT");
      expect(app.texts()).toContain("Exit code 1: missing token");

      // Switch to Claude session (`claude:/workspace/obelisk:sess-001`).
      await app.press("id:session-row-claude:/workspace/obelisk:sess-001");
      expect(app.texts()).toContain(
        "Optimize SQLite WAL reader and FTS5 search",
      );

      // Inactive and hidden messages must never appear in the timeline.
      expect(app.texts()).not.toContain("INACTIVE_SUPERSEDED_SECRET");
      expect(app.texts()).not.toContain("HIDDEN_TRANSPORT_ENVELOPE_PAYLOAD");

      // Expand `Edit` tool call -> native CodeDiff renders `old_string` / `new_string` (+2 / -1).
      await app.press("id:tool-toggle-call-s1-edit");
      expect(app.shows("id:tool-diff-call-s1-edit")).toBe(true);
      expect(app.texts()).toContain("+2");
      expect(app.texts()).toContain("-1");

      // Scroll down to inspect standalone Skill, Workflow agents, and Subagent inspector.
      if (!app.shows("id:tool-toggle-call-subagent-1")) {
        await app.scroll("id:session-timeline-list", 420);
      }
      expect(app.shows("id:skill-toggle-s1-msg-11-skill")).toBe(true);

      await app.press("id:tool-toggle-call-wf-1");
      expect(app.texts()).toContain("stage1-verify");
      expect(app.texts()).toContain("Schema & WAL Auditor");

      await app.press("id:tool-toggle-call-subagent-1");
      expect(app.shows("id:btn-open-subagent-agent-audit-1")).toBe(true);

      // Enter subagent timeline inspector (`agent-audit-1`) and verify subagent turns & tool calls.
      await app.press("id:btn-open-subagent-agent-audit-1");
      expect(app.shows("id:subagent-inspector")).toBe(true);
      expect(app.texts()).toContain("agent-audit-1");
      expect(app.texts()).toContain("reviewer");
      expect(app.shows("id:tool-toggle-call-sub-1")).toBe(true);

      // Return to parent session timeline.
      await app.press("id:btn-close-subagent");
      expect(app.shows("id:subagent-inspector")).toBe(false);
      expect(app.shows("id:session-detail-header")).toBe(true);
    });
  },
);

test(
  "inspects sync-ready active and tombstoned Memories and jumps back to originating session",
  async () => {
    await withSeededHome(async ({ homeDir }) => {
      const app = await open("./App.tsx", {
        width: 1280,
        height: 820,
        platform: "macos",
        host: { params: { obeliskHome: homeDir } },
      });

      await app.press("id:nav-tab-memories");
      expect(app.shows("id:memories-pane")).toBe(true);
      expect(app.texts()).toContain("2 active memories");

      // Select mem-001 and verify sync-ready envelope (`id`, `updated_at`, `deleted_at`, `body`).
      await app.press("id:memory-row-mem-001");
      expect(app.shows("id:memory-provenance-card")).toBe(true);
      expect(app.texts()).toContain("mem-001");
      expect(app.texts()).toContain("2026-12-15T10:00:00.000Z");
      expect(app.texts()).toContain("Active (not deleted)");

      // Switch body inspector to Raw Markdown to assert exact inline markdown body.
      await app.press("id:tab-memory-raw");
      expect(app.shows("id:memory-raw-markdown")).toBe(true);
      expect(
        app.texts().some((line) => line.includes("# WAL Read-Only Contract")),
      ).toBe(true);

      // Switch to Archived tab to audit tombstoned `mem-003` (`deleted_at` + reason).
      await app.press("id:tab-memories-archived");
      expect(app.texts()).toContain("1 archived memory");
      expect(app.shows("id:memory-row-mem-003")).toBe(true);
      expect(app.texts()).toContain("Archived Tombstone");
      expect(
        app
          .texts()
          .some((line) =>
            line.includes(
              "2026-12-16T18:30:00.000Z (Superseded by ADR 0007 canonical seam)",
            ),
          ),
      ).toBe(true);

      // Jump directly from memory provenance to the originating session timeline.
      await app.press("id:btn-memory-open-session");
      expect(app.shows("id:session-timeline-pane")).toBe(true);
      expect(app.texts()).toContain(
        "Optimize SQLite WAL reader and FTS5 search",
      );
    });
  },
);

test(
  "manages Settings WAL diagnostics, .metadata_never_index Spotlight shield, obelisk --build, and live WAL watcher",
  async () => {
    await withSeededHome(async ({ homeDir, mockCli }) => {
      const app = await open("./App.tsx", {
        width: 1280,
        height: 820,
        platform: "macos",
        host: {
          params: {
            obeliskHome: homeDir,
            obeliskCli: mockCli,
          },
        },
      });

      await app.press("id:nav-tab-settings");
      expect(app.shows("id:settings-pane")).toBe(true);

      // Verify resolved DB path and read-only WAL pragma diagnostics.
      expect(app.texts()).toContain(`${homeDir}/obelisk.sqlite`);
      expect(app.texts()).toContain("WAL");
      expect(app.texts()).toContain("ON (true)");
      expect(app.texts()).toContain("250 ms");

      // Toggle `.metadata_never_index` Spotlight WAL shield on.
      expect(app.texts()).toContain("Unprotected");
      await app.press("id:switch-metadata-never-index");
      expect(app.texts()).toContain("Protected");

      // Trigger async `obelisk --build` off the UI thread and verify result banner.
      await app.press("id:btn-trigger-build");
      await app.waitFor("id:build-result-banner");
      expect(app.texts()).toContain("Build Succeeded");

      // Append a live WAL turn and verify native OS watcher advances revision and refreshes timeline.
      ObeliskFixture.appendLiveTurn(
        homeDir,
        "codex:/workspace/obelisk:sess-002",
        "live-wal-turn-1",
        "LIVE_WAL_WATCHER_TURN_VERIFIED",
      );
      await app.waitUntil(
        () => !app.texts().includes("r0") && !app.texts().includes("r1"),
        {
          timeout: 4000,
        },
      );

      await app.press("id:nav-tab-sessions");
      expect(
        app
          .texts()
          .some((line) => line.includes("LIVE_WAL_WATCHER_TURN_VERIFIED")),
      ).toBe(true);
    });
  },
);

test(
  "renders cleanly in dark mode with reducedMotion enabled and narrow stacked split fallback",
  async () => {
    await withSeededHome(async ({ homeDir }) => {
      const app = await open("./App.tsx", {
        width: 700,
        height: 820,
        platform: "macos",
        colorScheme: "dark",
        reducedMotion: true,
        host: { params: { obeliskHome: homeDir } },
      });

      expect(app.shows("id:window-chrome")).toBe(true);
      const catalogueFrame = app.layout("id:sessions-pane");
      const timelineFrame = app.layout("id:session-timeline-pane");
      expect(catalogueFrame).not.toBeNull();
      expect(timelineFrame).not.toBeNull();
      expect(catalogueFrame!.width).toBeLessThanOrEqual(700);
      expect(timelineFrame!.width).toBeLessThanOrEqual(700);
      // Below 760pt, SplitPane switches from horizontal side-by-side to vertical stack.
      expect(timelineFrame!.y).toBeGreaterThan(catalogueFrame!.y);
    });
  },
);
