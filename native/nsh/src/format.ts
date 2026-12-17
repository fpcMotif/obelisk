// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

/**
 * Pure, deterministic formatting helpers shared across Obelisk NSH views.
 *
 * These formatters operate strictly on canonical ADR-0007 and Stage 1 data
 * shapes without inspecting provider-specific message text or heuristics.
 */

const KNOWN_SOURCE_LABELS: Readonly<Record<string, string>> = {
  claude: "Claude",
  codex: "Codex",
  cursor: "Cursor",
  dsh: "DSH",
  gemini: "Gemini",
  opencode: "OpenCode",
  pi: "Pi",
};

/** Formats an ISO-8601 timestamp into a concise `YYYY-MM-DD HH:MM` string. */
export function formatTimestamp(iso?: string | null): string {
  if (!iso) return "—";
  const trimmed = iso.trim();
  if (!trimmed) return "—";
  const parsed = Date.parse(trimmed);
  if (Number.isNaN(parsed)) {
    return trimmed;
  }
  const date = new Date(parsed);
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  const hours = String(date.getHours()).padStart(2, "0");
  const minutes = String(date.getMinutes()).padStart(2, "0");
  return `${year}-${month}-${day} ${hours}:${minutes}`;
}

/** Formats an ISO-8601 timestamp with seconds (`YYYY-MM-DD HH:MM:SS`) for audit fields. */
export function formatTimestampPrecise(iso?: string | null): string {
  if (!iso) return "—";
  const trimmed = iso.trim();
  if (!trimmed) return "—";
  const parsed = Date.parse(trimmed);
  if (Number.isNaN(parsed)) {
    return trimmed;
  }
  const date = new Date(parsed);
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  const hours = String(date.getHours()).padStart(2, "0");
  const minutes = String(date.getMinutes()).padStart(2, "0");
  const seconds = String(date.getSeconds()).padStart(2, "0");
  return `${year}-${month}-${day} ${hours}:${minutes}:${seconds}`;
}

/** Formats an ISO-8601 timestamp into a compact relative age (`3m ago`, `2h ago`, `2026-12-17`). */
export function formatRelativeTime(iso?: string | null, nowMs: number = Date.now()): string {
  if (!iso) return "—";
  const parsed = Date.parse(iso);
  if (Number.isNaN(parsed)) {
    return iso;
  }
  const deltaSec = Math.round((nowMs - parsed) / 1000);
  if (deltaSec < 0) {
    return formatTimestamp(iso);
  }
  if (deltaSec < 45) {
    return "just now";
  }
  const deltaMin = Math.floor(deltaSec / 60);
  if (deltaMin < 60) {
    return `${deltaMin}m ago`;
  }
  const deltaHours = Math.floor(deltaMin / 60);
  if (deltaHours < 24) {
    return `${deltaHours}h ago`;
  }
  const deltaDays = Math.floor(deltaHours / 24);
  if (deltaDays < 14) {
    return `${deltaDays}d ago`;
  }
  const date = new Date(parsed);
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

/** Formats a duration in milliseconds (`142 ms`, `2.4 s`, `3m 12s`). */
export function formatDurationMs(ms?: number | null): string {
  if (ms === null || ms === undefined || !Number.isFinite(ms) || ms < 0) {
    return "—";
  }
  if (ms < 1000) {
    return `${Math.round(ms)} ms`;
  }
  const totalSeconds = ms / 1000;
  if (totalSeconds < 60) {
    return `${totalSeconds.toFixed(1)} s`;
  }
  const totalMinutes = Math.floor(totalSeconds / 60);
  const remSeconds = Math.round(totalSeconds % 60);
  if (totalMinutes < 60) {
    return remSeconds > 0 ? `${totalMinutes}m ${remSeconds}s` : `${totalMinutes}m`;
  }
  const hours = Math.floor(totalMinutes / 60);
  const remMinutes = totalMinutes % 60;
  return `${hours}h ${String(remMinutes).padStart(2, "0")}m`;
}

/** Formats a byte size using binary IEC units (`B`, `KiB`, `MiB`, `GiB`). */
export function formatBytes(bytes?: number | null): string {
  if (bytes === null || bytes === undefined || !Number.isFinite(bytes) || bytes < 0) {
    return "—";
  }
  if (bytes === 0) return "0 B";
  if (bytes < 1024) return `${Math.round(bytes)} B`;
  const kib = bytes / 1024;
  if (kib < 1024) return `${kib.toFixed(1)} KiB`;
  const mib = kib / 1024;
  if (mib < 1024) return `${mib.toFixed(1)} MiB`;
  const gib = mib / 1024;
  return `${gib.toFixed(2)} GiB`;
}

/** Formats an integer count with thousands grouping (`1,284`). */
export function formatCount(count?: number | null): string {
  if (count === null || count === undefined || !Number.isFinite(count)) {
    return "0";
  }
  return Math.round(count).toLocaleString("en-US");
}

/** Formats a token count compactly (`840`, `12.4k`, `1.2M`). */
export function formatCompactNumber(value?: number | null): string {
  if (value === null || value === undefined || !Number.isFinite(value)) {
    return "—";
  }
  const abs = Math.abs(value);
  if (abs < 1000) {
    return String(Math.round(value));
  }
  if (abs < 1_000_000) {
    const scaled = value / 1000;
    return `${scaled >= 100 ? Math.round(scaled) : scaled.toFixed(1)}k`;
  }
  const scaled = value / 1_000_000;
  return `${scaled.toFixed(2)}M`;
}

/** Formats a single total token count (`12.4k tok`) or returns `null` when absent. */
export function formatTokens(tokens?: number | null): string | null {
  if (tokens === null || tokens === undefined || !Number.isFinite(tokens) || tokens <= 0) {
    return null;
  }
  return `${formatCompactNumber(tokens)} tok`;
}

/** Formats input/output token usage (`1.2k in / 420 out`) or returns `null` when neither is recorded. */
export function formatTokenPair(
  inputTokens?: number | null,
  outputTokens?: number | null,
): string | null {
  const hasIn = inputTokens !== null && inputTokens !== undefined && inputTokens > 0;
  const hasOut = outputTokens !== null && outputTokens !== undefined && outputTokens > 0;
  if (hasIn && hasOut) {
    return `${formatCompactNumber(inputTokens)} in / ${formatCompactNumber(outputTokens)} out`;
  }
  if (hasIn) {
    return `${formatCompactNumber(inputTokens)} in`;
  }
  if (hasOut) {
    return `${formatCompactNumber(outputTokens)} out`;
  }
  return null;
}

/** Shortens a UUID or opaque identifier for compact provenance chips (`a1b2c3d4…9e0f`). */
export function formatShortId(id?: string | null, head: number = 8, tail: number = 4): string {
  if (!id) return "—";
  const trimmed = id.trim();
  if (trimmed.length <= head + tail + 1) {
    return trimmed;
  }
  if (tail <= 0) {
    return `${trimmed.slice(0, head)}…`;
  }
  return `${trimmed.slice(0, head)}…${trimmed.slice(-tail)}`;
}

/** Shortens a SHA-256 `contentHash` digest (`8f3c2a1b9d4e…`). */
export function formatHashDigest(hash?: string | null, prefixLength: number = 12): string {
  if (!hash) return "—";
  const trimmed = hash.trim();
  if (trimmed.length <= prefixLength) {
    return trimmed;
  }
  return `${trimmed.slice(0, prefixLength)}…`;
}

/** Extracts the trailing `maxSegments` path components (`…/obelisk/session.jsonl`). */
export function formatPathTail(filePath?: string | null, maxSegments: number = 2): string {
  if (!filePath) return "—";
  const normalized = filePath.trim().replace(/\\/g, "/");
  if (!normalized) return "—";
  const parts = normalized.split("/").filter((part) => part.length > 0);
  if (parts.length <= maxSegments) {
    return normalized;
  }
  return `…/${parts.slice(-maxSegments).join("/")}`;
}

/** Resolves a display label for a project slug or workspace path. */
export function formatProjectLabel(project?: string | null, projectPath?: string | null): string {
  if (project && project.trim().length > 0) {
    return project.trim();
  }
  if (projectPath && projectPath.trim().length > 0) {
    return formatPathTail(projectPath, 1);
  }
  return "(no project)";
}

/** Formats a canonical source identifier into a display badge label. */
export function formatSourceLabel(source?: string | null): string {
  if (!source) return "Unknown";
  const normalized = source.trim().toLowerCase();
  if (!normalized) return "Unknown";
  const known = KNOWN_SOURCE_LABELS[normalized];
  if (known) return known;
  return normalized
    .split(/[-_\s]+/)
    .filter((segment) => segment.length > 0)
    .map((segment) => segment.charAt(0).toUpperCase() + segment.slice(1))
    .join(" ");
}

/** Maps canonical ADR-0007 message role/meta fields to an auditable turn label. */
export function formatRoleLabel(
  messageType: string,
  isMeta: boolean,
  contentType?: string | null,
): string {
  if (isMeta) return "System";
  if (contentType === "thinking") return "Thinking";
  const normalized = messageType.trim().toLowerCase();
  if (normalized === "user" || normalized === "human") return "Prompt";
  if (normalized === "assistant" || normalized === "agent") return "Assistant";
  if (normalized === "system") return "System";
  if (!normalized) return "Turn";
  return normalized.charAt(0).toUpperCase() + normalized.slice(1);
}

/** Collapses newlines/whitespace into a single preview line clamped to `maxChars`. */
export function truncateSingleLine(text?: string | null, maxChars: number = 120): string {
  if (!text) return "";
  const single = text.replace(/\s+/g, " ").trim();
  if (single.length <= maxChars) {
    return single;
  }
  return `${single.slice(0, Math.max(1, maxChars - 1)).trimEnd()}…`;
}

/** Formats SQLite `PRAGMA temp_store` numeric code (`2` -> `MEMORY (2)`). */
export function formatTempStore(tempStore?: number | null): string {
  if (tempStore === null || tempStore === undefined) return "—";
  if (tempStore === 2) return "MEMORY (2)";
  if (tempStore === 1) return "FILE (1)";
  if (tempStore === 0) return "DEFAULT (0)";
  return String(tempStore);
}

/** Formats SQLite `PRAGMA cache_size` value (`-16000` -> `-16000 KiB (~15.6 MiB)`). */
export function formatCacheSizeKib(cacheSizeKib?: number | null): string {
  if (cacheSizeKib === null || cacheSizeKib === undefined) return "—";
  if (cacheSizeKib < 0) {
    const absKib = Math.abs(cacheSizeKib);
    return `${cacheSizeKib} (${formatBytes(absKib * 1024)} ceiling)`;
  }
  return `${cacheSizeKib} pages`;
}
