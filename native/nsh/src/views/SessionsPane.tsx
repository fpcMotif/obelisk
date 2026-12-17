// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { cleanup, computed, List, Text, View } from "nsh";
import {
  formatCount,
  formatProjectLabel,
  formatSourceLabel,
  formatTimestamp,
} from "../format";
import {
  cataloguePage,
  clearSessionFilters,
  dbExists,
  hasActiveFilters,
  includeQuiet,
  projectFilter,
  projects,
  registerSearchInput,
  searchQuery,
  selectedSessionId,
  selectSession,
  setActiveSection,
  setProjectFilter,
  setSearchQuery,
  setSourceFilter,
  sortDescending,
  sourceFilter,
  sources,
  toggleIncludeQuiet,
  toggleSortDescending,
} from "../store";
import {
  Badge,
  Button,
  EmptyState,
  Icon,
  IconButton,
  SearchField,
  Select,
  type SelectItem,
} from "../ui";

/**
 * Stage 1 Sessions catalogue master pane: full-text (`messages_fts`) and
 * metadata search, provider/project facet filters, quiet-session toggle, and
 * virtualized recycling session list with zero per-cell state.
 */
export function SessionsPane() {
  cleanup(() => registerSearchInput("sessions", null));

  const sourceItems = computed<SelectItem[]>(() => [
    { value: "all", title: "All sources" },
    ...sources().map((src) => ({
      value: src.id,
      title: `${src.label} (${formatCount(src.sessionCount)})`,
    })),
  ]);

  const projectItems = computed<SelectItem[]>(() => [
    { value: "all", title: "All projects" },
    ...projects().map((proj) => ({
      value: proj.project,
      title: `${proj.project} (${formatCount(proj.sessionCount)})`,
    })),
  ]);

  const quietButtonLabel = () => {
    const quietCount = cataloguePage().quietTotal;
    return quietCount > 0 ? `Quiet (${formatCount(quietCount)})` : "Quiet";
  };

  return (
    <View testID="sessions-pane" class="min-h-0 min-w-0 flex-1 bg-sidebar">
      <View class="shrink-0 gap-2 border-b border-hairline p-3">
        <SearchField
          testID="sessions-search"
          accessibilityLabel="Search sessions and messages"
          placeholder="Search messages (FTS5), titles, branches…"
          value={searchQuery()}
          onChange={setSearchQuery}
          inputRef={(ref) => registerSearchInput("sessions", ref)}
        />

        <View class="flex-row items-center gap-1.5">
          <Select
            testID="filter-source"
            accessibilityLabel="Filter by source"
            items={sourceItems()}
            value={sourceFilter()}
            onChange={setSourceFilter}
            leadingIcon="layers"
            class="min-w-0 flex-1"
          />
          <Select
            testID="filter-project"
            accessibilityLabel="Filter by project"
            items={projectItems()}
            value={projectFilter()}
            onChange={setProjectFilter}
            leadingIcon="folder"
            searchable={projects().length > 8}
            class="min-w-0 flex-1"
          />
          <IconButton
            testID="btn-sort-order"
            accessibilityLabel="Toggle sort order"
            variant="outline"
            icon={sortDescending() ? "arrow-down" : "arrow-up"}
            onPress={toggleSortDescending}
          />
          <Button
            testID="btn-toggle-quiet"
            variant="outline"
            selected={includeQuiet()}
            label={quietButtonLabel()}
            onPress={toggleIncludeQuiet}
          />
        </View>

        <View class="flex-row items-center justify-between gap-2 pt-0.5">
          <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
            <Text class="font-mono text-[11px] font-medium text-muted-foreground">
              {`${formatCount(cataloguePage().total)} ${
                cataloguePage().total === 1 ? "session" : "sessions"
              }`}
            </Text>
            <If when={cataloguePage().usedFts}>
              <Badge testID="badge-fts5" variant="primary" mono label="FTS5" />
            </If>
            <Text class="text-[11px] text-muted-foreground">
              {sortDescending() ? "· Newest" : "· Oldest"}
            </Text>
          </View>
          <If when={hasActiveFilters()}>
            <Button
              testID="btn-clear-filters"
              variant="ghost"
              size="sm"
              class="h-6 px-2"
              label="Clear filters"
              onPress={clearSessionFilters}
            />
          </If>
        </View>
      </View>

      <If
        when={dbExists()}
        else={
          <EmptyState
            testID="sessions-empty-no-db"
            icon="database"
            title="No Obelisk index found"
            description="Run obelisk --build in Settings or your terminal to index local coding-agent transcripts."
            actionLabel="Open Settings"
            actionTestID="btn-sessions-open-settings"
            onAction={() => setActiveSection("settings")}
          />
        }
      >
        <If
          when={cataloguePage().rows.length > 0}
          else={
            <EmptyState
              testID="sessions-empty-results"
              icon="search"
              title={
                hasActiveFilters()
                  ? "No matching sessions"
                  : "No visible titled sessions"
              }
              description={
                cataloguePage().quietTotal > 0 && !includeQuiet()
                  ? `${formatCount(
                      cataloguePage().quietTotal,
                    )} untitled quiet sessions match — toggle Quiet or clear filters.`
                  : hasActiveFilters()
                    ? "No sessions or visible transcript messages matched the active query and filters."
                    : "Run obelisk --build in Settings after recording coding-agent sessions."
              }
              actionLabel={hasActiveFilters() ? "Clear filters" : "Open Settings"}
              actionTestID={
                hasActiveFilters()
                  ? "btn-empty-clear-filters"
                  : "btn-sessions-open-settings"
              }
              onAction={
                hasActiveFilters()
                  ? clearSessionFilters
                  : () => setActiveSection("settings")
              }
            />
          }
        >
          <List
            testID="sessions-list"
            each={cataloguePage().rows}
            keyExtractor={(row) => row.id}
            estimatedItemSize={76}
            class="flex-1"
            contentClass="p-2 gap-1"
          >
            {(row) => (
              <Button
                testID={`session-row-${row().id}`}
                variant="ghost"
                selected={selectedSessionId() === row().id}
                onPress={() => selectSession(row().id)}
                class="h-auto w-full flex-col items-stretch justify-start gap-1.5 rounded-(--radius) px-3 py-2.5 active:scale-100 active:bg-accent"
              >
                <View class="flex-row items-start justify-between gap-2">
                  <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
                    <If when={selectedSessionId() === row().id}>
                      <View class="h-3.5 w-1 shrink-0 rounded-full bg-primary" />
                    </If>
                    <Text
                      class={`min-w-0 flex-1 line-clamp-1 text-xs font-semibold ${
                        row().isQuiet
                          ? "italic text-muted-foreground"
                          : "text-foreground"
                      }`}
                    >
                      {row().title}
                    </Text>
                  </View>
                  <Badge
                    variant="outline"
                    label={formatSourceLabel(row().source)}
                  />
                </View>

                <View class="flex-row flex-wrap items-center gap-2">
                  <View class="flex-row items-center gap-1">
                    <Icon name="folder" size={11} tone="muted" />
                    <Text class="line-clamp-1 text-[11px] font-medium text-muted-foreground">
                      {formatProjectLabel(row().project, row().projectPath)}
                    </Text>
                  </View>

                  <If when={row().gitBranch}>
                    <View class="flex-row items-center gap-1">
                      <Icon name="git-branch" size={11} tone="muted" />
                      <Text class="line-clamp-1 font-mono text-[11px] text-muted-foreground">
                        {row().gitBranch}
                      </Text>
                    </View>
                  </If>

                  <If when={row().startedBy === "agent"}>
                    <Badge variant="info" label="agent" />
                  </If>

                  <View class="ml-auto flex-row items-center gap-2">
                    <Text class="font-mono text-[11px] text-muted-foreground">
                      {`${formatCount(row().messageCount)} msg`}
                    </Text>
                    <Text class="text-[11px] text-muted-foreground">
                      {formatTimestamp(row().endedAt ?? row().startedAt)}
                    </Text>
                  </View>
                </View>

                <If when={row().matchSnippet || row().matchCount > 0}>
                  <View class="mt-0.5 flex-row items-start justify-between gap-2 rounded-(--radius-badge) border border-hairline bg-surface-inset px-2 py-1.5">
                    <Text class="min-w-0 flex-1 line-clamp-2 text-[11px] leading-snug text-foreground">
                      {row().matchSnippet ?? "Matched in transcript messages"}
                    </Text>
                    <If when={row().matchCount > 0}>
                      <Badge
                        variant="primary"
                        mono
                        label={`${formatCount(row().matchCount)} ${
                          row().matchCount === 1 ? "hit" : "hits"
                        }`}
                      />
                    </If>
                  </View>
                </If>
              </Button>
            )}
          </List>
        </If>
      </If>
    </View>
  );
}
