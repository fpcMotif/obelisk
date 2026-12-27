// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

type State = Record<string, unknown>;

export interface StateSlot {
  load(): State;
  save(value: unknown): void;
}

interface StateLimits {
  maxKeys: number;
  maxKeyBytes: number;
  maxTotalBytes: number;
  ttlMs: number;
}

// Entries hold JSON text, so load() always returns a fresh copy and a failed
// script cannot change saved state.
interface Entry {
  json: string;
  bytes: number;
  usedAt: number;
}

const MIB = 1024 * 1024;
const DEFAULT_LIMITS: StateLimits = {
  maxKeys: 32,
  maxKeyBytes: 64 * MIB,
  maxTotalBytes: 256 * MIB,
  ttlMs: 30 * 60 * 1000,
};

function isPlainObject(value: unknown): value is State {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  const prototype: unknown = Object.getPrototypeOf(value);
  return prototype === null || Object.getPrototypeOf(prototype) === null;
}

function describe(value: unknown): string {
  if (value === undefined || typeof value === 'number') return String(value);
  if (Array.isArray(value)) return 'an array with holes or extra properties';
  if (typeof value === 'object' && value !== null) return `a ${value.constructor?.name || 'custom object'}`;
  return `a ${typeof value}`;
}

function assertSavable(value: unknown, path: string, ancestors: readonly unknown[]): void {
  if (value === null || typeof value === 'string' || typeof value === 'boolean' || Number.isFinite(value)) return;
  if (ancestors.includes(value)) throw new TypeError(`${path} refers back to itself, so it cannot be saved`);
  const within = [...ancestors, value];
  if (Array.isArray(value) && Object.keys(value).length === value.length) {
    value.forEach((item, index) => assertSavable(item, `${path}[${index}]`, within));
  } else if (isPlainObject(value)) {
    for (const [key, item] of Object.entries(value)) {
      if (item !== undefined) assertSavable(item, `${path}.${key}`, within);
    }
  } else {
    throw new TypeError(
      `${path} is ${describe(value)}, which cannot be saved; `
      + 'use plain objects, arrays, strings, finite numbers, booleans or null',
    );
  }
}

export class StateStore {
  readonly #entries = new Map<string, Entry>();
  readonly #limits: StateLimits;
  readonly #now: () => number;

  constructor({ now = () => performance.now(), limits = {} }: { now?: () => number; limits?: Partial<StateLimits> } = {}) {
    this.#now = now;
    this.#limits = { ...DEFAULT_LIMITS, ...limits };
  }

  slot(key: string): StateSlot {
    return {
      load: () => this.#load(key),
      save: value => this.#save(key, value),
    };
  }

  #load(key: string): State {
    const now = this.#now();
    for (const [candidate, entry] of this.#entries) {
      if (now - entry.usedAt >= this.#limits.ttlMs) this.#entries.delete(candidate);
    }
    const entry = this.#entries.get(key);
    if (!entry) return {};
    this.#put(key, { ...entry, usedAt: now });
    return JSON.parse(entry.json) as State;
  }

  #save(key: string, value: unknown): void {
    if (!isPlainObject(value)) throw new TypeError('state must stay a plain object; set properties on it instead');
    assertSavable(value, 'state', []);
    const { maxKeyBytes } = this.#limits;
    const tooLarge = (size: string, cause?: unknown): RangeError => new RangeError(
      `state is ${size}, over the ${maxKeyBytes} byte limit; delete or shorten data on state`,
      { cause },
    );
    let json: string;
    try {
      json = JSON.stringify(value);
    } catch (error) {
      throw tooLarge('too long to serialize', error);
    }
    const bytes = Buffer.byteLength(json);
    if (bytes > maxKeyBytes) throw tooLarge(`${bytes} bytes`);
    if (json === '{}') this.#entries.delete(key);
    else this.#put(key, { json, bytes, usedAt: this.#now() });
    this.#evict();
  }

  // Map order is recency order: re-inserting moves the key to the newest end, and
  // #evict() drops from the oldest.
  #put(key: string, entry: Entry): void {
    this.#entries.delete(key);
    this.#entries.set(key, entry);
  }

  #evict(): void {
    let total = 0;
    for (const { bytes } of this.#entries.values()) total += bytes;
    for (const [key, { bytes }] of this.#entries) {
      if (this.#entries.size <= this.#limits.maxKeys && total <= this.#limits.maxTotalBytes) return;
      this.#entries.delete(key);
      total -= bytes;
    }
  }
}
