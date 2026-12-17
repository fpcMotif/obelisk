// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { cleanup, Clipboard, Scroll, signal, Text, View } from "nsh";
import {
  formatBytes,
  formatCacheSizeKib,
  formatCount,
  formatDurationMs,
  formatTempStore,
  formatTimestampPrecise,
} from "../format";
import {
  buildRunning,
  dbExists,
  isDisclosed,
  lastBuildResult,
  metadataNeverIndex,
  paths,
  pragmas,
  settingsSnapshot,
  stats,
  toggleDisclosure,
  toggleMetadataNeverIndex,
  triggerBuild,
} from "../store";
import {
  Badge,
  Button,
  Card,
  Disclosure,
  Icon,
  KeyValueRow,
  Separator,
  Surface,
  Switch,
} from "../ui";

/**
 * Stage 1 Settings & Diagnostics inspector:
 * - Storage layout (`custom` / `xdg` / `legacy`), DB path copy, file sizes, and legacy warnings
 * - macOS Spotlight WAL Shield (`.metadata_never_index`) toggle
 * - Async `obelisk --build` CLI runner with daemon arbitration status and stdout/stderr disclosure
 * - Live read-only SQLite WAL pragma audit
 */
export function SettingsPane() {
  const copiedDbPath = signal(false);
  let copyTimer: number | undefined;
  cleanup(() => clearTimeout(copyTimer));

  const snap = () => settingsSnapshot();
  const activePaths = () => snap()?.paths ?? paths();
  const activeStats = () => snap()?.stats ?? stats();
  const activePragmas = () => snap()?.pragmas ?? pragmas();
  const activeDbExists = () => snap()?.dbExists ?? dbExists();
  const spotlightProtected = () =>
    snap()?.metadataNeverIndex ?? metadataNeverIndex();

  const handleCopyDbPath = () => {
    const targetPath = activePaths()?.dbPath;
    if (!targetPath) return;
    void Clipboard.writeText(targetPath).then(() => {
      copiedDbPath.set(true);
      clearTimeout(copyTimer);
      copyTimer = setTimeout(() => {
        copiedDbPath.set(false);
      }, 1500);
    });
  };

  return (
    <Scroll
      testID="settings-pane"
      class="flex-1 bg-background"
      contentClass="p-4"
    >
      <View class="mx-auto w-full max-w-4xl gap-4">
      <Card
        testID="card-storage-paths"
        title="Storage & Database Path"
        icon="database"
        description="Resolved Obelisk directories matching packages/core/src/paths.ts (OBELISK_HOME > ~/.obelisk > OBELISK_USE_XDG=1)."
        badge={
          <Badge
            testID="badge-storage-layout"
            variant="primary"
            mono
            label={activePaths()?.layout ?? "legacy"}
          />
        }
        actions={
          <Button
            testID="btn-copy-db-path"
            variant="secondary"
            size="sm"
            icon={copiedDbPath() ? "check" : "copy"}
            iconTone={copiedDbPath() ? "ok" : "default"}
            label={copiedDbPath() ? "Copied" : "Copy DB path"}
            disabled={!activePaths()?.dbPath}
            onPress={handleCopyDbPath}
          />
        }
        bodyClass="gap-1.5"
      >
        <If when={activePaths()?.legacyWarning}>
          {(warningText) => (
            <Surface
              testID="settings-legacy-warning"
              tone="inset"
              class="mb-2 flex-row items-start gap-2 border-status-warn/40 bg-status-warn-tint p-3"
            >
              <Icon name="alert-triangle" size={15} tone="warn" />
              <Text
                class="select-text min-w-0 flex-1 text-xs leading-relaxed text-status-warn"
              >
                {warningText()}
              </Text>
            </Surface>
          )}
        </If>

        <KeyValueRow
          label="Database path"
          value={activePaths()?.dbPath ?? "—"}
          valueTestID="settings-db-path"
          mono
        />
        <Separator />
        <KeyValueRow
          label="Index state"
          trailing={
            <Badge
              variant={activeDbExists() ? "ok" : "warn"}
              label={
                activeDbExists()
                  ? "WAL Read-Only Connected"
                  : "Database Not Initialized"
              }
            />
          }
        />
        <Separator />
        <KeyValueRow
          label="Database / WAL size"
          value={`${formatBytes(snap()?.dbSizeBytes ?? 0)} DB · ${formatBytes(
            snap()?.walSizeBytes ?? 0,
          )} WAL`}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Data directory"
          value={activePaths()?.dataDir ?? "—"}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Config directory"
          value={activePaths()?.configDir ?? "—"}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Settings file"
          value={activePaths()?.settingsPath ?? "—"}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Writer lease lock"
          value={activePaths()?.writerLockPath ?? "—"}
          mono
        />
      </Card>

      <Card
        testID="card-spotlight-shield"
        title="macOS Spotlight WAL Shield (.metadata_never_index)"
        icon="shield"
        description="Placing .metadata_never_index inside the Obelisk data directory prevents macOS Spotlight (mds_stores) from scanning obelisk.sqlite-wal and contending with active coding-agent writes on APFS."
        badge={
          <Badge
            testID="badge-spotlight-status"
            variant={spotlightProtected() ? "ok" : "warn"}
            label={spotlightProtected() ? "Protected" : "Unprotected"}
          />
        }
        bodyClass="gap-3"
      >
        <KeyValueRow
          label="Marker path"
          value={activePaths()?.metadataNeverIndexPath ?? "—"}
          mono
        />
        <Separator />
        <Switch
          testID="switch-metadata-never-index"
          accessibilityLabel="Prevent Spotlight indexing (.metadata_never_index)"
          label="Prevent Spotlight indexing (.metadata_never_index)"
          description="Creates or removes <dataDir>/.metadata_never_index without touching obelisk.sqlite."
          checked={spotlightProtected()}
          onChange={() => toggleMetadataNeverIndex()}
        />
      </Card>

      <Card
        testID="card-index-build"
        title="Index Build (obelisk --build)"
        icon="terminal"
        description="Invokes the Obelisk CLI off the UI thread while honoring writer lease and daemon arbitration (__app_heartbeat__)."
        actions={
          <Button
            testID="btn-trigger-build"
            variant="primary"
            size="sm"
            icon="play"
            label={
              buildRunning()
                ? "Running obelisk --build…"
                : "Run obelisk --build"
            }
            busy={buildRunning()}
            disabled={buildRunning()}
            onPress={() => void triggerBuild()}
          />
        }
        bodyClass="gap-1.5"
      >
        <KeyValueRow
          label="Resolved CLI"
          value={snap()?.cliResolved ?? "obelisk (PATH)"}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Last successful build"
          value={formatTimestampPrecise(snap()?.lastBuildAt)}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Daemon heartbeat"
          value={formatTimestampPrecise(snap()?.daemonHeartbeatAt)}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Sessions"
          value={`${formatCount(activeStats().sessions)} total (${formatCount(
            activeStats().titledSessions,
          )} titled · ${formatCount(activeStats().quietSessions)} quiet)`}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Messages"
          value={formatCount(activeStats().messages)}
          mono
        />
        <Separator />
        <KeyValueRow
          label="Durable memories"
          value={`${formatCount(
            activeStats().memoriesActive,
          )} active · ${formatCount(activeStats().memoriesArchived)} archived`}
          mono
        />

        <If when={lastBuildResult()}>
          {(res) => (
            <View class="mt-2 gap-2">
              <Surface
                testID="build-result-banner"
                tone="inset"
                class={`gap-1.5 p-3 ${
                  res().skipped
                    ? "border-status-warn/40 bg-status-warn-tint"
                    : res().ok
                      ? "border-status-ok/40 bg-status-ok-tint"
                      : "border-destructive/40 bg-destructive-tint"
                }`}
              >
                <View class="flex-row flex-wrap items-center justify-between gap-2">
                  <View class="flex-row flex-wrap items-center gap-1.5">
                    <Badge
                      variant={
                        res().skipped ? "warn" : res().ok ? "ok" : "danger"
                      }
                      label={
                        res().skipped
                          ? "Skipped (daemon active)"
                          : res().ok
                            ? "Build Succeeded"
                            : `Build Failed (exit ${res().exitCode})`
                      }
                    />
                    <Badge
                      variant="outline"
                      icon="clock"
                      mono
                      label={formatDurationMs(res().durationMs)}
                    />
                    <If
                      when={
                        res().sessionsIndexed !== null &&
                        res().sessionsIndexed !== undefined
                      }
                    >
                      <Badge
                        variant="neutral"
                        mono
                        label={`${formatCount(res().sessionsIndexed)} sessions`}
                      />
                    </If>
                    <If
                      when={
                        res().messagesIndexed !== null &&
                        res().messagesIndexed !== undefined
                      }
                    >
                      <Badge
                        variant="neutral"
                        mono
                        label={`${formatCount(res().messagesIndexed)} messages`}
                      />
                    </If>
                  </View>
                  <Text
                    class="select-text font-mono text-[11px] text-muted-foreground"
                  >
                    {res().command}
                  </Text>
                </View>

                <If when={res().reason}>
                  <Text class="select-text text-xs text-foreground">
                    {res().reason}
                  </Text>
                </If>
              </Surface>

              <Disclosure
                compact
                testID="disclosure-build-output"
                open={isDisclosed("settings:build-output", true)}
                onToggle={() => toggleDisclosure("settings:build-output", true)}
                icon="terminal"
                tone={res().ok || res().skipped ? "muted" : "danger"}
                title="CLI stdout / stderr"
                subtitle={res().command}
                monoSubtitle
              >
                <View class="gap-2">
                  <If when={res().stdout.trim().length > 0}>
                    <View class="gap-1">
                      <Text class="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
                        stdout
                      </Text>
                      <Surface tone="code" class="px-2.5 py-2">
                        <Text
                          class="select-text font-mono text-xs leading-relaxed text-foreground"
                        >
                          {res().stdout.trim()}
                        </Text>
                      </Surface>
                    </View>
                  </If>
                  <If when={res().stderr.trim().length > 0}>
                    <View class="gap-1">
                      <Text class="text-[11px] font-semibold uppercase tracking-wider text-destructive">
                        stderr
                      </Text>
                      <Surface
                        tone="code"
                        class="border-destructive/30 bg-destructive-tint px-2.5 py-2"
                      >
                        <Text
                          class="select-text font-mono text-xs leading-relaxed text-destructive"
                        >
                          {res().stderr.trim()}
                        </Text>
                      </Surface>
                    </View>
                  </If>
                  <If
                    when={
                      res().stdout.trim().length === 0 &&
                      res().stderr.trim().length === 0
                    }
                  >
                    <Text class="text-xs italic text-muted-foreground">
                      (no CLI output captured)
                    </Text>
                  </If>
                </View>
              </Disclosure>
            </View>
          )}
        </If>
      </Card>

      <Card
        testID="card-pragma-audit"
        title="Read-Only WAL Pragma Audit"
        icon="cpu"
        description="Verified live PRAGMA settings read back from the native rusqlite read-only WAL handle."
        bodyClass="gap-1.5"
      >
        <If
          when={activePragmas()}
          else={
            <Text class="text-xs text-muted-foreground">
              No SQLite connection open — run obelisk --build to verify active
              WAL pragmas.
            </Text>
          }
        >
          {(p) => (
            <View class="gap-1.5">
              <KeyValueRow
                label="journal_mode"
                value={p().journalMode.toUpperCase()}
                mono
              />
              <Separator />
              <KeyValueRow
                label="query_only"
                value={p().queryOnly ? "ON (true)" : "OFF (false)"}
                mono
              />
              <Separator />
              <KeyValueRow
                label="busy_timeout"
                value={`${p().busyTimeoutMs} ms`}
                mono
              />
              <Separator />
              <KeyValueRow
                label="cache_size"
                value={formatCacheSizeKib(p().cacheSizeKib)}
                mono
              />
              <Separator />
              <KeyValueRow
                label="temp_store"
                value={formatTempStore(p().tempStore)}
                mono
              />
              <Separator />
              <KeyValueRow
                label="mmap_size"
                value={`${formatBytes(p().mmapSizeBytes)} (${p().mmapSizeBytes} B)`}
                mono
              />
              <Separator />
              <KeyValueRow
                label="page_size"
                value={`${formatBytes(p().pageSizeBytes)} (${p().pageSizeBytes} B)`}
                mono
              />
              <Separator />
              <KeyValueRow
                label="data_version"
                value={String(p().dataVersion)}
                mono
              />
            </View>
          )}
        </If>
      </Card>
      </View>
    </Scroll>
  );
}
