# The runtime contract is two-tier, with api-reference.md authoritative

**Context.** Before the TypeScript migration and module extraction, we need to
pin what "the contract" is so refactoring cannot silently change observable
behavior. The four verbs (`build`/`search`/`query`/`attune`) are only the entry
surface; agents actually depend on the *return shapes* of the sandbox helpers
(`search`, `overview`, `memories`, …), which are already documented in
`skill-doc/references/api-reference.md` and relied on by every example in
`skill-doc/references/query-patterns.md`. Current behavior is good and there is no reason to
change it during migration.

**Decision.** Freeze the contract in two tiers. **Tier 1 (hard freeze, golden
tests):** the four-verb CLI I/O envelope (file/args → pretty JSON on stdout,
`{error, stack}` error envelope, exit codes) and the sandbox contract (`sql()`
read-only enforcement, `attune` exposing only `remember`/`forget`, the set of
globals/helpers available inside `query`/`attune`). **Tier 2 (locked to
api-reference.md):** each helper's documented return shape — not frozen forever,
but never allowed to drift silently; contract tests assert the live shape matches
`skill-doc/references/api-reference.md`, so changing a helper forces a doc change plus a
deliberate version bump. `skill-doc/references/api-reference.md` is therefore promoted from
description to authoritative contract, and Phase 1 becomes "make it authoritative
and enforce it," not "write a new contract doc."

**Consequences.** Behavior is preserved across the TS/module refactor by
construction: the golden and contract tests fail if any observable shape moves.
The cost is that helper shapes can no longer be reshaped casually mid-migration.

**Amendment (issue #96).** `help()` is an intentional additive query-only
global. It exposes helper contracts and allowlisted SQLite table metadata;
attune remains unchanged. Recognized query errors may append repair guidance
while retaining the original error and stack and the existing envelope.

**Amendment (fpcMotif/obelisk issue 11).** `state` is an intentional additive
query-only global, and attune remains unchanged. It is a plain object, not a
helper, so it stays out of the helper contract. It starts empty unless a
long-lived caller passes a state slot to `executeQuery()`. Without a slot nothing
is saved or validated, so existing scripts that declare or assign their own
`state` keep working. With a slot, state is stored as JSON after the script
succeeds. Storing text instead of live objects is what gives rollback and
isolation between keys, and values that would read back differently are rejected.

`--eval` is a second way to pass code to `query(code)`, not a fifth verb. It keeps
the same output, error envelope and exit codes, and golden tests compare it with
`--query`. Its `--no-refresh` option answers from the existing index and runs no
index build, including the nonce recovery build of ADR 0008. A separate in-process
debounce was rejected because the index already skips rebuilds for 30 seconds after
the last one.
