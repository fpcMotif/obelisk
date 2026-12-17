// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { computed, effect, keymap, mount, Text, View, windowSize } from "nsh";
import { isAvailable, Menu, Window } from "nsh/desktop";
import {
  activeSection,
  buildRunning,
  clearError,
  dbExists,
  ensureStore,
  focusActiveSearch,
  lastError,
  refreshAll,
  setActiveSection,
  stats,
  triggerBuild,
  watchRevision,
} from "./src/store";
import {
  Badge,
  Icon,
  IconButton,
  MOTION_CLASS,
  Pane,
  SplitPane,
  TabButton,
  TabsBar,
  WindowChrome,
} from "./src/ui";
import { MemoriesPane } from "./src/views/MemoriesPane";
import { SessionsPane } from "./src/views/SessionsPane";
import { SessionTimelinePane } from "./src/views/SessionTimelinePane";
import { SettingsPane } from "./src/views/SettingsPane";

/**
 * Obelisk Stage 1 Native Shell desktop root:
 * initializes the single-hop `ObeliskStore` read-only WAL snapshot, binds
 * desktop menus and keyboard shortcuts, renders the hidden-system-bar
 * `WindowChrome` header, and switches cleanly between `Sessions`, `Memories`,
 * and `Settings`.
 */
export function App() {
  const isNarrow = computed(() => windowSize().width < 760);

  keymap.bind({
    "mod+1": () => setActiveSection("sessions"),
    "mod+2": () => setActiveSection("memories"),
    "mod+3": () => setActiveSection("settings"),
    "mod+,": () => setActiveSection("settings"),
    "mod+f": () => focusActiveSearch(),
    "mod+r": () => refreshAll(),
  });

  effect(() => {
    const section = activeSection();
    const isBuilding = buildRunning();
    if (!isAvailable) return;
    Menu.setApplicationMenu([
      {
        label: "Obelisk",
        submenu: [
          { role: "about" },
          { type: "separator" },
          {
            label: "Settings…",
            shortcut: "mod+,",
            onSelect: () => setActiveSection("settings"),
          },
          { type: "separator" },
          { role: "hide" },
          { role: "hideOthers" },
          { role: "showAll" },
          { type: "separator" },
          { role: "quit" },
        ],
      },
      {
        label: "File",
        submenu: [
          {
            label: "Refresh Index",
            shortcut: "mod+r",
            onSelect: () => refreshAll(),
          },
          {
            label: "Run obelisk --build",
            disabled: isBuilding,
            onSelect: () => void triggerBuild(),
          },
          { type: "separator" },
          { role: "close" },
        ],
      },
      {
        label: "Edit",
        submenu: [
          { role: "undo" },
          { role: "redo" },
          { type: "separator" },
          { role: "cut" },
          { role: "copy" },
          { role: "paste" },
          { role: "selectAll" },
          { type: "separator" },
          {
            label: "Find…",
            shortcut: "mod+f",
            onSelect: () => focusActiveSearch(),
          },
        ],
      },
      {
        label: "View",
        submenu: [
          {
            label: "Sessions",
            shortcut: "mod+1",
            checked: section === "sessions",
            onSelect: () => setActiveSection("sessions"),
          },
          {
            label: "Memories",
            shortcut: "mod+2",
            checked: section === "memories",
            onSelect: () => setActiveSection("memories"),
          },
          {
            label: "Settings",
            shortcut: "mod+3",
            checked: section === "settings",
            onSelect: () => setActiveSection("settings"),
          },
        ],
      },
      {
        label: "Window",
        submenu: [
          { role: "minimize" },
          { role: "zoom" },
          { role: "toggleFullScreen" },
        ],
      },
    ]);
  });

  return (
    <Window
      id="main"
      title="Obelisk"
      defaultSize={{ width: 1260, height: 820 }}
      minSize={{ width: 760, height: 520 }}
      restoreBounds
      titleBar={{ style: "hidden", height: 40 }}
    >
      <View class="min-h-0 min-w-0 flex-1 bg-background">
        <WindowChrome
          testID="window-chrome"
          title="Obelisk"
          icon="layers"
          center={
            <TabsBar
              testID="nav-tabs"
              accessibilityLabel="Primary navigation"
            >
              <TabButton
                testID="nav-tab-sessions"
                accessibilityLabel="Sessions"
                icon="terminal"
                label="Sessions"
                count={stats().sessions}
                selected={activeSection() === "sessions"}
                onPress={() => setActiveSection("sessions")}
              />
              <TabButton
                testID="nav-tab-memories"
                accessibilityLabel="Memories"
                icon="book-open"
                label="Memories"
                count={stats().memoriesActive}
                selected={activeSection() === "memories"}
                onPress={() => setActiveSection("memories")}
              />
              <TabButton
                testID="nav-tab-settings"
                accessibilityLabel="Settings"
                icon="settings"
                label="Settings"
                selected={activeSection() === "settings"}
                onPress={() => setActiveSection("settings")}
              />
            </TabsBar>
          }
          trailing={
            <View class="flex-row items-center gap-1.5">
              <Badge
                testID="wal-status-badge"
                variant={dbExists() ? "ok" : "warn"}
                icon={dbExists() ? "database" : "alert-triangle"}
                label={dbExists() ? "WAL Read-Only" : "No Index"}
                class={`transition-colors ${MOTION_CLASS.base}`}
              />
              <Badge
                testID="wal-revision-badge"
                variant="outline"
                mono
                label={`r${watchRevision()}`}
              />
              <IconButton
                testID="btn-refresh"
                icon="refresh"
                variant="ghost"
                accessibilityLabel="Refresh index"
                onPress={refreshAll}
              />
            </View>
          }
        />

        <If when={lastError()}>
          {(err) => (
            <View
              testID="app-error-banner"
              class="shrink-0 flex-row items-center justify-between gap-2 border-b border-destructive/30 bg-destructive-tint px-3 py-1.5"
            >
              <View class="min-w-0 flex-1 flex-row items-center gap-2">
                <Icon name="alert-triangle" size={13} tone="danger" />
                <Text
                  class="select-text min-w-0 flex-1 line-clamp-2 text-xs text-destructive"
                >
                  {err()}
                </Text>
              </View>
              <IconButton
                icon="x"
                size="sm"
                variant="ghost"
                accessibilityLabel="Dismiss error"
                onPress={clearError}
              />
            </View>
          )}
        </If>

        <View class="min-h-0 min-w-0 flex-1 bg-background">
          <If when={activeSection() === "sessions"}>
            <SplitPane
              testID="sessions-split-pane"
              axis={isNarrow() ? "vertical" : "horizontal"}
              handleAccessibilityLabel="Resize sessions catalogue and timeline"
            >
              <Pane
                size={isNarrow() ? 300 : 360}
                minSize={isNarrow() ? 200 : 280}
                maxSize={isNarrow() ? 460 : 520}
                fixed
                class="bg-sidebar"
              >
                <SessionsPane />
              </Pane>
              <Pane minSize={isNarrow() ? 240 : 420} class="bg-background">
                <SessionTimelinePane />
              </Pane>
            </SplitPane>
          </If>

          <If when={activeSection() === "memories"}>
            <MemoriesPane />
          </If>

          <If when={activeSection() === "settings"}>
            <SettingsPane />
          </If>
        </View>
      </View>
    </Window>
  );
}

ensureStore();
mount(App);
