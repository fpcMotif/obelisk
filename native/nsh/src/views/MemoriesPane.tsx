// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { cleanup, computed, List, Scroll, Text, View, windowSize } from "nsh";
import { formatCount, formatShortId, formatTimestamp } from "../format";
import {
  clearMemoryFilters,
  dbExists,
  hasActiveMemoryFilters,
  memoriesList,
  memoryProject,
  memoryQuery,
  memoryTab,
  memoryViewMode,
  openMemorySourceSession,
  projects,
  registerSearchInput,
  selectedMemory,
  selectMemory,
  setActiveSection,
  setMemoryProject,
  setMemoryQuery,
  setMemoryTab,
  setMemoryViewMode,
  stats,
} from "../store";
import {
  Badge,
  Button,
  Card,
  EmptyState,
  Icon,
  KeyValueRow,
  Markdown,
  Pane,
  SearchField,
  Select,
  type SelectItem,
  Separator,
  SplitPane,
  Surface,
  TabButton,
  TabsBar,
} from "../ui";

function resolveBodySourceVariant(bodySource: string) {
  if (bodySource === "inline") return "primary" as const;
  if (bodySource === "file") return "ok" as const;
  return "warn" as const;
}

/**
 * Stage 1 + Stage 3 sync-ready Durable Memories master-detail pane:
 * Active / Archived (`deleted_at != null`) tabs, `memories_fts` search,
 * provenance audit grid (`id`, `updated_at`, `deleted_at`, `content_hash`,
 * `body_source`, `path`), one-click jump to originating session, and
 * Rendered vs Raw Markdown viewer.
 */
export function MemoriesPane() {
  cleanup(() => registerSearchInput("memories", null));

  const isNarrow = computed(() => windowSize().width < 760);

  const projectItems = computed<SelectItem[]>(() => {
    const seen = new Set<string>();
    const options: SelectItem[] = [{ value: "all", title: "All projects" }];
    for (const proj of projects()) {
      if (!seen.has(proj.project)) {
        seen.add(proj.project);
        options.push({ value: proj.project, title: proj.project });
      }
    }
    for (const mem of memoriesList()) {
      if (mem.project && !seen.has(mem.project)) {
        seen.add(mem.project);
        options.push({ value: mem.project, title: mem.project });
      }
    }
    return options;
  });

  return (
    <View testID="memories-pane" class="min-h-0 min-w-0 flex-1 bg-background">
      <SplitPane
        testID="memories-split-pane"
        axis={isNarrow() ? "vertical" : "horizontal"}
        handleAccessibilityLabel="Resize memories list and inspector"
      >
        <Pane
          size={isNarrow() ? 300 : 360}
          minSize={isNarrow() ? 200 : 280}
          maxSize={isNarrow() ? 460 : 520}
          fixed
          class="bg-sidebar"
        >
          <View class="min-h-0 min-w-0 flex-1">
            <View class="shrink-0 gap-2 border-b border-hairline p-3">
              <TabsBar
                testID="memories-tabs"
                accessibilityLabel="Durable memory status"
                class="w-full"
              >
                <TabButton
                  testID="tab-memories-active"
                  accessibilityLabel="Active"
                  label="Active"
                  count={stats().memoriesActive}
                  selected={memoryTab() === "active"}
                  onPress={() => setMemoryTab("active")}
                  class="flex-1"
                />
                <TabButton
                  testID="tab-memories-archived"
                  accessibilityLabel="Archived"
                  label="Archived"
                  count={stats().memoriesArchived}
                  selected={memoryTab() === "archived"}
                  onPress={() => setMemoryTab("archived")}
                  class="flex-1"
                />
              </TabsBar>

              <SearchField
                testID="memories-search"
                accessibilityLabel="Search durable memories"
                placeholder="Search memories (FTS5), summaries, paths…"
                value={memoryQuery()}
                onChange={setMemoryQuery}
                inputRef={(ref) => registerSearchInput("memories", ref)}
              />

              <View class="flex-row items-center gap-1.5">
                <Select
                  testID="memories-project"
                  accessibilityLabel="Filter memories by project"
                  items={projectItems()}
                  value={memoryProject()}
                  onChange={setMemoryProject}
                  leadingIcon="folder"
                  class="min-w-0 flex-1"
                />
                <If when={hasActiveMemoryFilters()}>
                  <Button
                    testID="btn-clear-memory-filters"
                    variant="ghost"
                    size="sm"
                    label="Clear"
                    onPress={clearMemoryFilters}
                  />
                </If>
              </View>

              <View class="flex-row items-center justify-between pt-0.5">
                <Text class="font-mono text-[11px] text-muted-foreground">
                  {`${formatCount(memoriesList().length)} ${
                    memoryTab() === "archived" ? "archived" : "active"
                  } ${memoriesList().length === 1 ? "memory" : "memories"}`}
                </Text>
                <Badge variant="outline" icon="shield" label="Local-first replica" />
              </View>
            </View>

            <If
              when={dbExists()}
              else={
                <EmptyState
                  icon="database"
                  title="No Obelisk index found"
                  description="Initialize the local Obelisk database in Settings to inspect approved durable memories."
                  actionLabel="Open Settings"
                  onAction={() => setActiveSection("settings")}
                />
              }
            >
              <If
                when={memoriesList().length > 0}
                else={
                  <EmptyState
                    testID="memories-empty-state"
                    icon="book-open"
                    title={
                      hasActiveMemoryFilters()
                        ? "No matching memories"
                        : memoryTab() === "archived"
                          ? "No archived tombstones"
                          : "No active durable memories"
                    }
                    description={
                      hasActiveMemoryFilters()
                        ? "No durable memory records matched the active search or project filter."
                        : memoryTab() === "archived"
                          ? "Revoked memories deleted via forget() keep auditable tombstones here for sync convergence."
                          : "Human-approved conclusions recorded via attune() appear here with sync-ready provenance."
                    }
                    actionLabel={
                      hasActiveMemoryFilters() ? "Clear filters" : undefined
                    }
                    onAction={
                      hasActiveMemoryFilters() ? clearMemoryFilters : undefined
                    }
                  />
                }
              >
                <List
                  testID="memories-list"
                  each={memoriesList()}
                  keyExtractor={(m) => m.id}
                  estimatedItemSize={72}
                  class="flex-1"
                  contentClass="p-2 gap-1"
                >
                  {(mem) => (
                    <Button
                      testID={`memory-row-${mem().id}`}
                      variant="ghost"
                      selected={selectedMemory()?.id === mem().id}
                      onPress={() => selectMemory(mem().id)}
                      class="h-auto w-full flex-col items-stretch justify-start gap-1.5 rounded-(--radius) px-3 py-2.5 active:scale-100 active:bg-accent"
                    >
                      <View class="flex-row items-start justify-between gap-2">
                        <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
                          <If when={selectedMemory()?.id === mem().id}>
                            <View class="h-3.5 w-1 shrink-0 rounded-full bg-primary" />
                          </If>
                          <Text class="min-w-0 flex-1 line-clamp-2 text-xs font-semibold text-foreground">
                            {mem().summary || formatShortId(mem().id)}
                          </Text>
                        </View>
                        <Badge
                          variant={resolveBodySourceVariant(mem().bodySource)}
                          mono
                          label={mem().bodySource}
                        />
                      </View>

                      <View class="flex-row flex-wrap items-center gap-2">
                        <View class="flex-row items-center gap-1">
                          <Icon name="folder" size={11} tone="muted" />
                          <Text class="line-clamp-1 text-[11px] font-medium text-muted-foreground">
                            {mem().project ?? "(global)"}
                          </Text>
                        </View>

                        <If when={mem().deletedAt}>
                          <Badge
                            variant="danger"
                            label={`Tombstone · ${formatTimestamp(
                              mem().deletedAt,
                            )}`}
                          />
                        </If>

                        <Text class="ml-auto font-mono text-[11px] text-muted-foreground">
                          {formatTimestamp(mem().updatedAt)}
                        </Text>
                      </View>
                    </Button>
                  )}
                </List>
              </If>
            </If>
          </View>
        </Pane>

        <Pane minSize={isNarrow() ? 240 : 420} class="bg-background">
          <View
            testID="memory-detail-pane"
            class="min-h-0 min-w-0 flex-1 bg-background"
          >
            <If
              when={selectedMemory()}
              else={
                <EmptyState
                  icon="book-open"
                  title="Select a durable memory"
                  description="Inspect sync-ready record fields (id, updated_at, deleted_at, content_hash, body_source) and verify originating session evidence."
                />
              }
            >
              {(mem) => (
                <Scroll class="flex-1" contentClass="p-4 gap-4">
                  <View class="gap-2 rounded-(--radius-card) border border-border bg-card p-4">
                    <View class="flex-row flex-wrap items-start justify-between gap-3">
                      <View class="min-w-0 flex-1 gap-1.5">
                        <Text
                          class="select-text text-base font-semibold text-foreground"
                        >
                          {mem().summary || mem().id}
                        </Text>
                        <View class="flex-row flex-wrap items-center gap-1.5">
                          {mem().deletedAt ? (
                            <Badge
                              variant="danger"
                              label="Archived Tombstone"
                            />
                          ) : (
                            <Badge variant="ok" label="Active Memory" />
                          )}
                          <If when={mem().project}>
                            <Badge
                              variant="outline"
                              icon="folder"
                              label={mem().project}
                            />
                          </If>
                          <Badge
                            variant={resolveBodySourceVariant(mem().bodySource)}
                            mono
                            label={mem().bodySource}
                          />
                        </View>
                      </View>

                      <If when={mem().sessionId}>
                        <Button
                          testID="btn-memory-open-session"
                          variant="primary"
                          size="sm"
                          icon="external"
                          label="Open source session"
                          onPress={() => openMemorySourceSession(mem())}
                        />
                      </If>
                    </View>
                  </View>

                  <Card
                    testID="memory-provenance-card"
                    title="Sync-Ready Contract & Provenance"
                    icon="shield"
                    description="Stage 1 + Stage 3 durable memory envelope. Approved conclusions carry inline Markdown and SHA-256 sync digests while raw session transcripts remain strictly local."
                    bodyClass="gap-1 py-2"
                  >
                    <KeyValueRow
                      label="id"
                      value={mem().id}
                      mono
                      copyText={mem().id}
                      copyTestID="btn-copy-memory-id"
                    />
                    <Separator />
                    <KeyValueRow
                      label="updated_at"
                      value={mem().updatedAt}
                      mono
                    />
                    <Separator />
                    <KeyValueRow
                      label="deleted_at"
                      value={
                        mem().deletedAt
                          ? mem().deletedReason
                            ? `${mem().deletedAt} (${mem().deletedReason})`
                            : mem().deletedAt
                          : "Active (not deleted)"
                      }
                      mono={Boolean(mem().deletedAt)}
                    />
                    <Separator />
                    <KeyValueRow
                      label="content_hash"
                      value={mem().contentHash}
                      mono
                      copyText={mem().contentHash}
                      copyTestID="btn-copy-memory-hash"
                    />
                    <Separator />
                    <KeyValueRow
                      label="body_source"
                      value={mem().bodySource}
                      mono
                    />
                    <If when={mem().path}>
                      <Separator />
                      <KeyValueRow
                        label="path"
                        value={mem().path}
                        mono
                        copyText={mem().path}
                      />
                    </If>
                    <If when={mem().sessionId}>
                      <Separator />
                      <KeyValueRow
                        label="session_id"
                        value={
                          mem().sessionTitle
                            ? `${mem().sessionTitle} (${mem().sessionId})`
                            : mem().sessionId
                        }
                        mono
                      />
                    </If>
                    <If when={mem().messageStart || mem().messageEnd}>
                      <Separator />
                      <KeyValueRow
                        label="message_anchors"
                        value={`${formatShortId(
                          mem().messageStart,
                        )} → ${formatShortId(mem().messageEnd)}`}
                        mono
                      />
                    </If>
                    <If when={mem().createdAt}>
                      <Separator />
                      <KeyValueRow
                        label="created_at"
                        value={mem().createdAt}
                        mono
                      />
                    </If>
                  </Card>

                  <Card
                    testID="memory-body-card"
                    title="Memory Markdown Body"
                    icon="book-open"
                    actions={
                      <TabsBar
                        testID="memory-body-tabs"
                        accessibilityLabel="Memory body presentation"
                      >
                        <TabButton
                          testID="tab-memory-rendered"
                          accessibilityLabel="Rendered"
                          label="Rendered"
                          icon="eye"
                          selected={memoryViewMode() === "rendered"}
                          onPress={() => setMemoryViewMode("rendered")}
                        />
                        <TabButton
                          testID="tab-memory-raw"
                          accessibilityLabel="Raw Markdown"
                          label="Raw Markdown"
                          icon="code"
                          selected={memoryViewMode() === "raw"}
                          onPress={() => setMemoryViewMode("raw")}
                        />
                      </TabsBar>
                    }
                  >
                    <If
                      when={memoryViewMode() === "rendered"}
                      else={
                        <Surface tone="code" class="p-3">
                          <Text
                            testID="memory-raw-markdown"
                            class="select-text font-mono text-xs leading-relaxed text-foreground"
                          >
                            {mem().body}
                          </Text>
                        </Surface>
                      }
                    >
                      <Markdown
                        testID="memory-rendered-markdown"
                        markdown={mem().body}
                      />
                    </If>
                  </Card>
                </Scroll>
              )}
            </If>
          </View>
        </Pane>
      </SplitPane>
    </View>
  );
}
