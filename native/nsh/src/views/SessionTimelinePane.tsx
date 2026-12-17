// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { computed, List, Text, View } from "nsh";
import {
  formatCount,
  formatDurationMs,
  formatProjectLabel,
  formatRoleLabel,
  formatShortId,
  formatSourceLabel,
  formatTimestamp,
  formatTokenPair,
  formatTokens,
  truncateSingleLine,
} from "../format";
import {
  activeSessionDetail,
  activeSubagentDetail,
  closeSubagent,
  dbExists,
  diffLayout,
  expandedMessageText,
  expandedToolCalls,
  isDisclosed,
  loadFullMessageText,
  loadFullToolCall,
  openSubagent,
  setActiveSection,
  type SubagentDetailView,
  type TimelineMessageView,
  toggleDiffLayout,
  toggleDisclosure,
  type ToolCallView,
} from "../store";
import {
  Badge,
  Button,
  CodeDiff,
  Disclosure,
  EmptyState,
  Icon,
  Markdown,
  Surface,
} from "../ui";

type TimelineRowKind = "meta" | "thinking" | "turn";

function classifyTimelineRowKind(message: TimelineMessageView): TimelineRowKind {
  if (message.isMeta) return "meta";
  if (message.contentType === "thinking") return "thinking";
  return "turn";
}

function resolveDisplayedMessageText(message: TimelineMessageView): string {
  const expanded = expandedMessageText()[message.uuid];
  if (expanded !== undefined) return expanded;
  return message.text ?? "";
}

function resolveToolIcon(toolCall: ToolCallView) {
  if (toolCall.diff) return "file-code" as const;
  if (toolCall.command) return "terminal" as const;
  if (toolCall.subagent) return "cpu" as const;
  if (toolCall.workflow) return "layers" as const;
  if (toolCall.presentation === "skill") return "book-open" as const;
  return "code" as const;
}

function ToolCallDisclosureRow(props: { tc: () => ToolCallView }) {
  const disclosureKey = () => `tool:${props.tc().id}`;
  const fullPayload = () => expandedToolCalls()[props.tc().id];
  const inputText = () =>
    fullPayload()?.inputJson ?? props.tc().inputPreview ?? "";
  const outputText = () =>
    fullPayload()?.resultContent ?? props.tc().resultPreview ?? "";
  const isError = () => fullPayload()?.isError ?? props.tc().isError;

  return (
    <Disclosure
      compact
      testID={`tool-toggle-${props.tc().id}`}
      open={isDisclosed(disclosureKey())}
      onToggle={() => toggleDisclosure(disclosureKey())}
      tone={
        isError()
          ? "danger"
          : props.tc().presentation === "skill"
            ? "info"
            : "muted"
      }
      icon={resolveToolIcon(props.tc())}
      title={props.tc().name}
      subtitle={props.tc().argPreview}
      monoSubtitle
      badge={
        <View class="flex-row items-center gap-1">
          <If when={props.tc().presentation === "skill"}>
            <Badge variant="info" label="Skill" />
          </If>
          <If when={props.tc().diff}>
            {(diff) => (
              <Badge
                variant="outline"
                mono
                label={`+${diff().addedLines} -${diff().deletedLines}`}
              />
            )}
          </If>
          <If when={props.tc().subagent}>
            <Badge variant="info" label="Subagent" />
          </If>
          <If when={props.tc().workflow}>
            <Badge variant="primary" label="Workflow" />
          </If>
          <If when={isError()}>
            <Badge variant="danger" label="error" />
          </If>
        </View>
      }
    >
      <View class="gap-2.5">
        <If when={props.tc().subagent}>
          {(sub) => (
            <Surface tone="card" class="gap-2">
              <View class="flex-row flex-wrap items-center justify-between gap-2">
                <View class="flex-row flex-wrap items-center gap-1.5">
                  <Badge variant="info" icon="cpu" label="Subagent" />
                  <Badge variant="outline" mono label={sub().agentId} />
                  <If when={sub().agentType}>
                    <Badge variant="primary" label={sub().agentType} />
                  </If>
                </View>
                <View class="flex-row flex-wrap items-center gap-1.5">
                  <If when={formatTokens(sub().totalTokens)}>
                    {(tok) => <Badge variant="neutral" mono label={tok()} />}
                  </If>
                  <If
                    when={
                      sub().durationMs !== null &&
                      sub().durationMs !== undefined
                    }
                  >
                    <Badge
                      variant="neutral"
                      icon="clock"
                      mono
                      label={formatDurationMs(sub().durationMs)}
                    />
                  </If>
                  <Button
                    testID={`btn-open-subagent-${sub().agentId}`}
                    variant="primary"
                    size="sm"
                    icon="external"
                    label="Inspect subagent"
                    onPress={() => openSubagent(sub().agentId)}
                  />
                </View>
              </View>
              <If when={sub().description}>
                <Text class="select-text text-xs leading-relaxed text-foreground">
                  {sub().description}
                </Text>
              </If>
            </Surface>
          )}
        </If>

        <If when={props.tc().workflow}>
          {(wf) => (
            <Surface tone="card" class="gap-2">
              <View class="flex-row flex-wrap items-center justify-between gap-2">
                <View class="flex-row flex-wrap items-center gap-1.5">
                  <Badge
                    variant="primary"
                    icon="layers"
                    label={wf().workflowName ?? "Workflow"}
                  />
                  <If when={wf().status}>
                    <Badge
                      variant={
                        wf().status === "complete"
                          ? "ok"
                          : wf().status === "failed" || wf().status === "error"
                            ? "danger"
                            : "info"
                      }
                      label={wf().status}
                    />
                  </If>
                  <Badge
                    variant="outline"
                    mono
                    label={`${formatCount(wf().agentCount)} agents`}
                  />
                </View>
                <View class="flex-row flex-wrap items-center gap-1.5">
                  <If when={formatTokens(wf().totalTokens)}>
                    {(tok) => <Badge variant="neutral" mono label={tok()} />}
                  </If>
                  <If
                    when={
                      wf().durationMs !== null && wf().durationMs !== undefined
                    }
                  >
                    <Badge
                      variant="neutral"
                      icon="clock"
                      mono
                      label={formatDurationMs(wf().durationMs)}
                    />
                  </If>
                </View>
              </View>

              <If when={wf().agents.length > 0}>
                <View class="gap-1 pt-0.5">
                  <Each of={wf().agents} key={(agent) => agent.agentId}>
                    {(agent) => (
                      <View class="flex-row flex-wrap items-center justify-between gap-2 rounded-(--radius-control) border border-hairline bg-surface-inset px-2.5 py-1.5">
                        <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
                          <If when={agent().phase}>
                            <Badge variant="outline" label={agent().phase} />
                          </If>
                          <Text
                            class="select-text line-clamp-1 text-xs font-medium text-foreground"
                          >
                            {agent().label ?? agent().agentId}
                          </Text>
                          <If when={agent().model}>
                            <Text class="font-mono text-[11px] text-muted-foreground">
                              {agent().model}
                            </Text>
                          </If>
                        </View>
                        <View class="flex-row items-center gap-1.5">
                          <If
                            when={
                              agent().toolCalls !== null &&
                              agent().toolCalls !== undefined
                            }
                          >
                            <Text class="font-mono text-[11px] text-muted-foreground">
                              {`${formatCount(agent().toolCalls)} tools`}
                            </Text>
                          </If>
                          <If when={formatTokens(agent().tokens)}>
                            {(tok) => (
                              <Text class="font-mono text-[11px] text-muted-foreground">
                                {tok()}
                              </Text>
                            )}
                          </If>
                          <If
                            when={
                              agent().durationMs !== null &&
                              agent().durationMs !== undefined
                            }
                          >
                            <Text class="font-mono text-[11px] text-muted-foreground">
                              {formatDurationMs(agent().durationMs)}
                            </Text>
                          </If>
                          <If when={agent().state}>
                            <Badge
                              variant={
                                agent().state === "complete"
                                  ? "ok"
                                  : agent().state === "failed" ||
                                      agent().state === "error"
                                    ? "danger"
                                    : "neutral"
                              }
                              label={agent().state}
                            />
                          </If>
                        </View>
                      </View>
                    )}
                  </Each>
                </View>
              </If>
            </Surface>
          )}
        </If>

        <If when={props.tc().diff}>
          {(diff) => (
            <View class="gap-1.5">
              <View class="flex-row items-center justify-between gap-2">
                <View class="min-w-0 flex-1 flex-row items-center gap-1.5">
                  <Icon name="file-code" size={13} tone="muted" />
                  <Text
                    class="select-text min-w-0 flex-1 line-clamp-1 font-mono text-xs font-medium text-foreground"
                  >
                    {diff().filePath ?? props.tc().filePath ?? "Diff"}
                  </Text>
                </View>
                <View class="flex-row items-center gap-1.5">
                  <Badge variant="ok" mono label={`+${diff().addedLines}`} />
                  <Badge
                    variant="danger"
                    mono
                    label={`-${diff().deletedLines}`}
                  />
                </View>
              </View>
              <CodeDiff
                testID={`tool-diff-${props.tc().id}`}
                oldValue={diff().oldValue}
                newValue={diff().newValue}
                patch={diff().patch}
                language={diff().language}
                layout={diffLayout()}
              />
            </View>
          )}
        </If>

        <If when={props.tc().command && !fullPayload()}>
          <View class="gap-1">
            <Text class="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
              Command
            </Text>
            <Surface tone="code" class="px-2.5 py-2">
              <Text class="select-text font-mono text-xs leading-relaxed text-foreground">
                {`$ ${props.tc().command ?? ""}`}
              </Text>
            </Surface>
          </View>
        </If>

        <If
          when={
            inputText().trim().length > 0 &&
            ((!props.tc().diff && !props.tc().command) || Boolean(fullPayload()))
          }
        >
          <View class="gap-1">
            <Text class="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground">
              Input
            </Text>
            <Surface tone="code" class="px-2.5 py-2">
              <Text class="select-text font-mono text-xs leading-relaxed text-foreground">
                {inputText()}
              </Text>
            </Surface>
          </View>
        </If>

        <If when={props.tc().hasResult || outputText().length > 0}>
          <View class="gap-1">
            <Text
              class={`text-[11px] font-semibold uppercase tracking-wider ${
                isError() ? "text-destructive" : "text-muted-foreground"
              }`}
            >
              {isError() ? "Error Output" : "Output"}
            </Text>
            <Surface
              tone="code"
              class={
                isError()
                  ? "border-destructive/40 bg-destructive-tint px-2.5 py-2"
                  : "px-2.5 py-2"
              }
            >
              <Text
                class={`select-text font-mono text-xs leading-relaxed ${
                  isError() ? "text-destructive" : "text-foreground"
                }`}
              >
                {outputText().length > 0 ? outputText() : "(empty output)"}
              </Text>
            </Surface>
          </View>
        </If>

        <If
          when={
            (props.tc().inputTruncated || props.tc().resultTruncated) &&
            !expandedToolCalls()[props.tc().id]
          }
        >
          <Button
            testID={`btn-load-tool-${props.tc().id}`}
            variant="outline"
            size="sm"
            icon="eye"
            label="Load full payload"
            onPress={() => loadFullToolCall(props.tc().id)}
            class="self-start"
          />
        </If>
      </View>
    </Disclosure>
  );
}

function MetaTimelineRow(props: {
  msg: () => TimelineMessageView;
  keyPrefix: string;
}) {
  const disclosureKey = () => `${props.keyPrefix}meta:${props.msg().uuid}`;
  const bodyText = () => resolveDisplayedMessageText(props.msg());

  return (
    <Disclosure
      compact
      tone="muted"
      icon="layers"
      testID={`meta-toggle-${props.msg().uuid}`}
      open={isDisclosed(disclosureKey())}
      onToggle={() => toggleDisclosure(disclosureKey())}
      title="System"
      subtitle={truncateSingleLine(bodyText(), 96)}
      badge={
        props.msg().timestamp ? (
          <Text class="font-mono text-[10px] text-muted-foreground">
            {formatTimestamp(props.msg().timestamp)}
          </Text>
        ) : undefined
      }
    >
      <View class="gap-2">
        <Markdown
          markdown={bodyText().trim().length > 0 ? bodyText() : "(empty system record)"}
          compact
        />
        <If
          when={
            props.msg().textTruncated &&
            expandedMessageText()[props.msg().uuid] === undefined
          }
        >
          <Button
            testID={`btn-load-message-${props.msg().uuid}`}
            variant="outline"
            size="sm"
            icon="eye"
            label="Load full message"
            onPress={() => loadFullMessageText(props.msg().uuid)}
            class="self-start"
          />
        </If>
      </View>
    </Disclosure>
  );
}

function StandaloneThinkingRow(props: {
  msg: () => TimelineMessageView;
  keyPrefix: string;
}) {
  const disclosureKey = () => `${props.keyPrefix}thinking:${props.msg().uuid}`;
  const content = () =>
    props.msg().thinking ?? resolveDisplayedMessageText(props.msg());

  return (
    <Disclosure
      compact
      tone="muted"
      icon="sparkles"
      testID={`thinking-toggle-${props.msg().uuid}`}
      open={isDisclosed(disclosureKey())}
      onToggle={() => toggleDisclosure(disclosureKey())}
      title="Thinking"
      subtitle={truncateSingleLine(content(), 96)}
    >
      <Markdown
        markdown={content().trim().length > 0 ? content() : "(empty thinking trace)"}
        compact
      />
    </Disclosure>
  );
}

function ConversationTurnRow(props: {
  msg: () => TimelineMessageView;
  keyPrefix: string;
}) {
  const roleLabel = () =>
    formatRoleLabel(
      props.msg().messageType,
      props.msg().isMeta,
      props.msg().contentType,
    );
  const isPrompt = () => roleLabel() === "Prompt";
  const bodyText = () => resolveDisplayedMessageText(props.msg());
  const tokenSummary = () =>
    formatTokenPair(props.msg().inputTokens, props.msg().outputTokens);
  const thinkingKey = () => `${props.keyPrefix}thinking:${props.msg().uuid}`;
  const skillKey = () => `${props.keyPrefix}skill:${props.msg().uuid}`;

  return (
    <View
      class={`gap-2.5 rounded-(--radius-card) border p-3.5 ${
        isPrompt()
          ? "border-primary/30 bg-surface-raised"
          : "border-border bg-card"
      }`}
    >
      <View class="flex-row flex-wrap items-center justify-between gap-2">
        <View class="flex-row flex-wrap items-center gap-1.5">
          <Badge
            variant={isPrompt() ? "primary" : "neutral"}
            label={roleLabel()}
          />
          <If when={props.msg().model}>
            <Badge variant="outline" mono label={props.msg().model} />
          </If>
          <If when={props.msg().skill}>
            <Badge variant="info" icon="book-open" label={props.msg().skill} />
          </If>
        </View>

        <View class="flex-row flex-wrap items-center gap-1.5">
          <If when={tokenSummary()}>
            {(tok) => <Badge variant="outline" mono label={tok()} />}
          </If>
          <If
            when={
              props.msg().turnDurationMs !== null &&
              props.msg().turnDurationMs !== undefined
            }
          >
            <Badge
              variant="outline"
              icon="clock"
              mono
              label={formatDurationMs(props.msg().turnDurationMs)}
            />
          </If>
          <If when={props.msg().timestamp}>
            <Text class="font-mono text-[11px] text-muted-foreground">
              {formatTimestamp(props.msg().timestamp)}
            </Text>
          </If>
          <Text
            class="select-text font-mono text-[10px] text-muted-foreground"
          >
            {formatShortId(props.msg().uuid, 6, 4)}
          </Text>
        </View>
      </View>

      <If when={props.msg().thinking}>
        <Disclosure
          compact
          tone="muted"
          icon="sparkles"
          testID={`thinking-toggle-${props.msg().uuid}`}
          open={isDisclosed(thinkingKey())}
          onToggle={() => toggleDisclosure(thinkingKey())}
          title="Thinking"
          subtitle={truncateSingleLine(props.msg().thinking, 88)}
        >
          <Markdown markdown={props.msg().thinking ?? ""} compact />
        </Disclosure>
      </If>

      <If when={props.msg().skillMd}>
        <Disclosure
          compact
          tone="info"
          icon="book-open"
          testID={`skill-toggle-${props.msg().uuid}`}
          open={isDisclosed(skillKey())}
          onToggle={() => toggleDisclosure(skillKey())}
          title="Skill instructions"
          subtitle={truncateSingleLine(props.msg().skillMd, 88)}
        >
          <Markdown markdown={props.msg().skillMd ?? ""} compact />
        </Disclosure>
      </If>

      <If when={bodyText().trim().length > 0}>
        <Markdown markdown={bodyText()} />
      </If>

      <If
        when={
          bodyText().trim().length === 0 && props.msg().toolCalls.length === 0
        }
      >
        <Text class="text-xs italic text-muted-foreground">
          (no text content)
        </Text>
      </If>

      <If
        when={
          props.msg().textTruncated &&
          expandedMessageText()[props.msg().uuid] === undefined
        }
      >
        <Button
          testID={`btn-load-message-${props.msg().uuid}`}
          variant="outline"
          size="sm"
          icon="eye"
          label="Load full message"
          onPress={() => loadFullMessageText(props.msg().uuid)}
          class="self-start"
        />
      </If>

      <If when={props.msg().toolCalls.length > 0}>
        <View class="gap-1.5">
          <Each of={props.msg().toolCalls} key={(tc) => tc.id}>
            {(tc) => <ToolCallDisclosureRow tc={tc} />}
          </Each>
        </View>
      </If>
    </View>
  );
}

function SubagentTimelineInspector(props: { sub: () => SubagentDetailView }) {
  return (
    <View testID="subagent-inspector" class="min-h-0 min-w-0 flex-1 bg-background">
      <View
        testID="subagent-detail-header"
        class="shrink-0 gap-2 border-b border-hairline bg-card px-4 py-3"
      >
        <View class="flex-row flex-wrap items-center justify-between gap-2">
          <View class="flex-row flex-wrap items-center gap-2">
            <Button
              testID="btn-close-subagent"
              variant="secondary"
              size="sm"
              icon="arrow-left"
              label="Back to session"
              onPress={closeSubagent}
            />
            <Badge variant="info" icon="cpu" label="Subagent" />
            <Badge variant="outline" mono label={props.sub().agentId} />
            <If when={props.sub().agentType}>
              <Badge variant="primary" label={props.sub().agentType} />
            </If>
          </View>

          <View class="flex-row flex-wrap items-center gap-1.5">
            <If when={formatTokens(props.sub().totalTokens)}>
              {(tok) => <Badge variant="neutral" mono label={tok()} />}
            </If>
            <If
              when={
                props.sub().durationMs !== null &&
                props.sub().durationMs !== undefined
              }
            >
              <Badge
                variant="neutral"
                icon="clock"
                mono
                label={formatDurationMs(props.sub().durationMs)}
              />
            </If>
            <Button
              testID="btn-diff-layout"
              variant="outline"
              size="sm"
              icon="code"
              selected={diffLayout() === "split"}
              label={diffLayout() === "unified" ? "Unified" : "Split"}
              accessibilityLabel="Toggle diff layout"
              onPress={toggleDiffLayout}
            />
          </View>
        </View>

        <If when={props.sub().description}>
          <Text class="select-text text-xs leading-relaxed text-foreground">
            {props.sub().description}
          </Text>
        </If>
      </View>

      <If
        when={props.sub().messages.length > 0}
        else={
          <EmptyState
            icon="cpu"
            title="No visible subagent messages"
            description="This subagent recorded no visible conversation turns."
          />
        }
      >
        <List
          testID="subagent-timeline-list"
          each={props.sub().messages}
          keyExtractor={(m) => m.uuid}
          estimatedItemSize={120}
          class="flex-1"
          contentClass="p-4 gap-3"
        >
          {(msg) => {
            const kind = computed(() => classifyTimelineRowKind(msg()));
            return (
              <View testID={`subagent-row-${msg().uuid}`}>
                {kind() === "meta" ? (
                  <MetaTimelineRow msg={msg} keyPrefix="sub:" />
                ) : kind() === "thinking" ? (
                  <StandaloneThinkingRow msg={msg} keyPrefix="sub:" />
                ) : (
                  <ConversationTurnRow msg={msg} keyPrefix="sub:" />
                )}
              </View>
            );
          }}
        </List>
      </If>
    </View>
  );
}

/**
 * Canonical ADR-0007 Session Detail timeline and Subagent Timeline Inspector.
 *
 * Zero provider branching: renders strictly from canonical `TimelineMessageView`
 * and `ToolCallView` fields without inspecting `session.source` or parsing raw
 * message text for provider heuristics.
 */
export function SessionTimelinePane() {
  const session = () => activeSessionDetail()?.session ?? null;
  const summaries = () => activeSessionDetail()?.summaries ?? [];
  const messages = () => activeSessionDetail()?.messages ?? [];

  return (
    <View testID="session-timeline-pane" class="min-h-0 min-w-0 flex-1 bg-background">
      <If
        when={activeSubagentDetail()}
        else={
          <If
            when={dbExists()}
            else={
              <EmptyState
                icon="database"
                title="Index not initialized"
                description="Open Settings to verify Obelisk storage paths or trigger obelisk --build."
                actionLabel="Open Settings"
                onAction={() => setActiveSection("settings")}
              />
            }
          >
            <If
              when={session()}
              else={
                <EmptyState
                  icon="layers"
                  title="Select a session"
                  description="Choose a session from the catalogue to audit its canonical transcript timeline, diffs, tool outputs, and subagents."
                />
              }
            >
              {(hdr) => (
                <View class="min-h-0 min-w-0 flex-1">
                  <View
                    testID="session-detail-header"
                    class="shrink-0 gap-2 border-b border-hairline bg-card px-4 py-3"
                  >
                    <View class="flex-row items-start justify-between gap-3">
                      <View class="min-w-0 flex-1 flex-row flex-wrap items-center gap-2">
                        <Text
                          class="select-text min-w-0 flex-1 text-sm font-semibold text-foreground"
                        >
                          {hdr().title}
                        </Text>
                        <Badge
                          variant="primary"
                          label={formatSourceLabel(hdr().source)}
                        />
                        <If when={hdr().startedBy === "agent"}>
                          <Badge variant="info" label="Started by agent" />
                        </If>
                      </View>

                      <Button
                        testID="btn-diff-layout"
                        variant="outline"
                        size="sm"
                        icon="code"
                        selected={diffLayout() === "split"}
                        label={diffLayout() === "unified" ? "Unified" : "Split"}
                        accessibilityLabel="Toggle diff layout"
                        onPress={toggleDiffLayout}
                      />
                    </View>

                    <View class="flex-row flex-wrap items-center gap-3">
                      <View class="flex-row items-center gap-1">
                        <Icon name="folder" size={12} tone="muted" />
                        <Text
                          class="select-text text-xs font-medium text-muted-foreground"
                        >
                          {formatProjectLabel(hdr().project, hdr().projectPath)}
                        </Text>
                      </View>

                      <If when={hdr().gitBranch}>
                        <View class="flex-row items-center gap-1">
                          <Icon name="git-branch" size={12} tone="muted" />
                          <Text
                            class="select-text font-mono text-xs text-muted-foreground"
                          >
                            {hdr().gitBranch}
                          </Text>
                        </View>
                      </If>

                      <Text class="font-mono text-xs text-muted-foreground">
                        {`${formatCount(hdr().messageCount)} messages`}
                      </Text>

                      <If when={hdr().startedAt || hdr().endedAt}>
                        <View class="flex-row items-center gap-1">
                          <Icon name="clock" size={12} tone="muted" />
                          <Text class="font-mono text-xs text-muted-foreground">
                            {hdr().startedAt &&
                            hdr().endedAt &&
                            hdr().startedAt !== hdr().endedAt
                              ? `${formatTimestamp(hdr().startedAt)} → ${formatTimestamp(
                                  hdr().endedAt,
                                )}`
                              : formatTimestamp(hdr().endedAt ?? hdr().startedAt)}
                          </Text>
                        </View>
                      </If>

                      <If when={hdr().version}>
                        <Badge variant="outline" mono label={`v${hdr().version}`} />
                      </If>
                    </View>

                    <If when={hdr().jsonlPath}>
                      <View class="flex-row items-center gap-1.5">
                        <Icon name="file-code" size={11} tone="muted" />
                        <Text
                          class="select-text min-w-0 flex-1 line-clamp-1 font-mono text-[11px] text-muted-foreground"
                        >
                          {hdr().jsonlPath}
                        </Text>
                      </View>
                    </If>
                  </View>

                  <If when={summaries().length > 0}>
                    <View class="shrink-0 gap-1.5 border-b border-hairline bg-surface-inset px-4 py-2">
                      <Each of={summaries()} key={(s) => s.id}>
                        {(summary) => (
                          <Disclosure
                            compact
                            tone="info"
                            icon="sparkles"
                            testID={`summary-toggle-${summary().id}`}
                            open={isDisclosed(`summary:${summary().id}`)}
                            onToggle={() =>
                              toggleDisclosure(`summary:${summary().id}`)
                            }
                            title="Summary"
                            subtitle={truncateSingleLine(summary().content, 96)}
                            badge={
                              formatTokenPair(
                                summary().inputTokens,
                                summary().outputTokens,
                              ) ? (
                                <Badge
                                  variant="info"
                                  mono
                                  label={formatTokenPair(
                                    summary().inputTokens,
                                    summary().outputTokens,
                                  )}
                                />
                              ) : undefined
                            }
                          >
                            <Markdown markdown={summary().content} compact />
                          </Disclosure>
                        )}
                      </Each>
                    </View>
                  </If>

                  <If
                    when={messages().length > 0}
                    else={
                      <EmptyState
                        icon="terminal"
                        title="No visible turns"
                        description="This session has no visible canonical transcript messages."
                      />
                    }
                  >
                    <List
                      testID="session-timeline-list"
                      each={messages()}
                      keyExtractor={(m) => m.uuid}
                      estimatedItemSize={120}
                      class="flex-1"
                      contentClass="p-4 gap-3"
                    >
                      {(msg) => {
                        const kind = computed(() =>
                          classifyTimelineRowKind(msg()),
                        );
                        return (
                          <View testID={`timeline-row-${msg().uuid}`}>
                            {kind() === "meta" ? (
                              <MetaTimelineRow msg={msg} keyPrefix="" />
                            ) : kind() === "thinking" ? (
                              <StandaloneThinkingRow msg={msg} keyPrefix="" />
                            ) : (
                              <ConversationTurnRow msg={msg} keyPrefix="" />
                            )}
                          </View>
                        );
                      }}
                    </List>
                  </If>
                </View>
              )}
            </If>
          </If>
        }
      >
        {(sub) => <SubagentTimelineInspector sub={sub} />}
      </If>
    </View>
  );
}
