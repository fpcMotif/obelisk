// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

export function parseJsonSafe(raw: string | null | undefined): unknown {
  if (typeof raw !== 'string' || raw.trim().length === 0) {
    return null;
  }
  try {
    return JSON.parse(raw);
  } catch {
    // Malformed JSON in untrusted transcript, tool input, or settings degrades safely to null.
    return null;
  }
}

export function asJsonObject(val: unknown): Record<string, unknown> | null {
  if (typeof val === 'object' && val !== null && !Array.isArray(val)) {
    return val as Record<string, unknown>;
  }
  return null;
}

export function getJsonString(obj: Record<string, unknown> | null, key: string): string | null {
  if (obj === null || !Object.prototype.hasOwnProperty.call(obj, key)) {
    return null;
  }
  const val = obj[key];
  return typeof val === 'string' ? val : null;
}

export function getJsonNumber(obj: Record<string, unknown> | null, key: string): number | null {
  if (obj === null || !Object.prototype.hasOwnProperty.call(obj, key)) {
    return null;
  }
  const val = obj[key];
  return typeof val === 'number' && Number.isFinite(val) ? val : null;
}

export function getJsonBoolean(obj: Record<string, unknown> | null, key: string): boolean | null {
  if (obj === null || !Object.prototype.hasOwnProperty.call(obj, key)) {
    return null;
  }
  const val = obj[key];
  return typeof val === 'boolean' ? val : null;
}

export function parseJsonStringArray(raw: string | null | undefined): string[] {
  const parsed = parseJsonSafe(raw);
  if (!Array.isArray(parsed)) {
    return [];
  }
  const items: unknown[] = parsed;
  const result: string[] = [];
  for (let i = 0; i < items.length; i += 1) {
    const item = items[i];
    if (typeof item === 'string') {
      result.push(item);
    }
  }
  return result;
}
