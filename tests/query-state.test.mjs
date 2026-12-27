// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { makeTempDir } from './temp-dirs.mjs';

const home = makeTempDir('obelisk-query-state-');
Object.assign(process.env, { HOME: home, USERPROFILE: home, XDG_CONFIG_HOME: join(home, '.config') });
for (const name of ['CODEX_HOME', 'DSH_HOME', 'HERMES_HOME', 'XDG_DATA_HOME', 'MINIMAX_DATA_DIR', 'MAVIS_DATA_DIR']) {
  delete process.env[name];
}

const { executeQuery, StateStore } = await import('../packages/core/src/core.ts');

test('state saved under a key is available to the next query with that key', async () => {
  const states = new StateStore();

  const staged = await executeQuery(
    "state.hits = [{ id: 'a' }, { id: 'b' }]; return state.hits.length;",
    { state: states.slot('task') },
  );
  const next = await executeQuery('return state.hits[1].id;', { state: states.slot('task') });

  assert.equal(staged, 2);
  assert.equal(next, 'b');
});

test('different state keys do not see each other', async () => {
  const states = new StateStore();
  await executeQuery('state.owner = 1;', { state: states.slot('conv-a') });

  assert.deepEqual(await executeQuery('return Object.keys(state);', { state: states.slot('conv-b') }), []);
});

test('replacing the whole state object is saved', async () => {
  const states = new StateStore();
  await executeQuery("state = { phase: 'review' };", { state: states.slot('task') });

  assert.equal(await executeQuery('return state.phase;', { state: states.slot('task') }), 'review');
});

test('a query without a state slot starts empty every time', async () => {
  assert.equal(await executeQuery('state.x = 7; return state.x;'), 7);
  assert.equal(await executeQuery('return state.x ?? null;'), null);
});

test('a failed script leaves state as it was', async () => {
  const states = new StateStore();
  const state = states.slot('task');
  await executeQuery("state.rows = ['kept'];", { state });

  await assert.rejects(
    executeQuery("state.rows.push('lost'); throw new Error('mid-run failure');", { state }),
    { message: 'mid-run failure' },
  );

  assert.deepEqual(await executeQuery('return state.rows;', { state }), ['kept']);
});

test('one value may be stored in two places and undefined properties are dropped', async () => {
  const state = new StateStore().slot('task');
  await executeQuery('const row = { id: 1 }; state.first = row; state.all = [row, row]; state.gap = undefined;', { state });

  assert.deepEqual(await executeQuery('return state;', { state }), { first: { id: 1 }, all: [{ id: 1 }, { id: 1 }] });
});

test('values that JSON cannot represent are rejected by name and leave state as it was', async t => {
  const states = new StateStore();
  const state = states.slot('task');
  await executeQuery("state.rows = ['kept'];", { state });

  for (const [script, message] of [
    ['state.bad = () => 1;', /^state\.bad is a function/],
    ['state.bad = new Map([[1, 2]]);', /^state\.bad is a Map/],
    ['state.bad = new Set([1]);', /^state\.bad is a Set/],
    ['state.bad = new Date(0);', /^state\.bad is a Date/],
    ['state.bad = 10n;', /^state\.bad is a bigint/],
    ['state.bad = 0 / 0;', /^state\.bad is NaN/],
    ['state.nested = { rows: [1, new Map()] };', /^state\.nested\.rows\[1\] is a Map/],
    ['state.bad = [1, undefined];', /^state\.bad\[1\] is undefined/],
    ['state.bad = [1, , 3];', /^state\.bad is an array with holes or extra properties/],
    ["state.bad = 'id 42'.match(/[0-9]+/);", /^state\.bad is an array with holes or extra properties/],
    ["state.bad = { a: 1, toJSON() { return 'gone'; } };", /^state\.bad\.toJSON is a function/],
    ['state.toJSON = () => 5;', /^state\.toJSON is a function/],
    ['state = [1, 2];', /^state must stay a plain object/],
    ['state = null;', /^state must stay a plain object/],
    ['state.self = { state };', /^state\.self\.state refers back to itself/],
  ]) {
    await t.test(script, async () => {
      await assert.rejects(executeQuery(script, { state }), { name: 'TypeError', message });
      assert.deepEqual(await executeQuery('return state;', { state }), { rows: ['kept'] });
    });
  }
});

test('state over the per-key byte limit is rejected and the previous state is kept', async () => {
  const states = new StateStore({ limits: { maxKeyBytes: 100 } });
  const state = states.slot('task');
  await executeQuery("state.note = 'small';", { state });

  await assert.rejects(
    executeQuery("state.note = '界'.repeat(40);", { state }),
    { name: 'RangeError', message: /state is 131 bytes, over the 100 byte limit/ },
  );

  assert.equal(await executeQuery('return state.note;', { state }), 'small');
});

test('the least recently used keys are dropped when there are too many', async () => {
  const states = new StateStore({ limits: { maxKeys: 2 } });
  await executeQuery('state.n = 1;', { state: states.slot('a') });
  await executeQuery('state.n = 2;', { state: states.slot('b') });
  await executeQuery('return state.n;', { state: states.slot('a') });
  await executeQuery('state.n = 3;', { state: states.slot('c') });

  const read = key => executeQuery('return state.n ?? null;', { state: states.slot(key) });
  assert.deepEqual([await read('a'), await read('b'), await read('c')], [1, null, 3]);
});

test('the least recently used keys are dropped when the total is too large', async () => {
  const states = new StateStore({ limits: { maxTotalBytes: 250 } });
  for (const key of ['a', 'b', 'c']) {
    await executeQuery("state.text = 'x'.repeat(88);", { state: states.slot(key) });
  }

  const read = key => executeQuery('return state.text?.length ?? null;', { state: states.slot(key) });
  assert.deepEqual([await read('a'), await read('b'), await read('c')], [null, 88, 88]);
});

test('state expires after the time limit since its last use', async () => {
  let now = 0;
  const states = new StateStore({ now: () => now, limits: { ttlMs: 1000 } });
  const state = states.slot('task');
  const read = () => executeQuery('return state.n ?? null;', { state });
  await executeQuery('state.n = 1;', { state });

  now = 900;
  assert.equal(await read(), 1);
  now = 1800;
  assert.equal(await read(), 1);
  now = 2800;
  assert.equal(await read(), null);
});
