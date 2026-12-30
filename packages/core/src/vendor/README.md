# Vendor: multi-frame Zstandard decoder

Codex archives old sessions as `.jsonl.zst`, a Zstandard container that can hold
several frames. Node's one-shot decoder stops at the first frame, so Obelisk uses
the decoder of DeepSeek Harness, which has no standalone package we could depend
on. It is vendored here as a self-contained read-only module.

## Sources

Upstream: <https://github.com/deepseek-ai/deepseek-harness> (MIT License)

Vendored at commit `99f6f02fecdb7dff40c3fbc9470f5907c29f74ca`
(last touch `25dcd7293c` "docs: purge chain-of-thought leakage from prose").

| Vendored module | Upstream file(s) |
|---|---|
| `dsh-zstd.ts` | `packages/session/session-persistence-jsonl/src/zstd.ts`, `zstd-public-decoder.ts`, `zstd-private-decoder.ts` |

## Adaptation notes

The module preserves upstream logic verbatim and only adapts boundaries for
Obelisk:

- **Read-only**: the upstream write-side helpers (`compressZstdFrame`,
  `decompressZstdPrefix`) are omitted. Obelisk never writes session logs.
- **Self-contained**: Obelisk must not depend on `@deepseek-ai/*` packages.
- **Bounded reads**: `ZstdFrameScanner` and `ZstdFrameDecoder.streamFrame()` are local
  additions that let the transcript reader scan and decode a frame from a file in pieces
  instead of materializing it (ADR 0018). Upstream has no equivalent; a future port keeps
  them beside the ported functions.
- The MIT copyright attribution is kept in the module header.

## Sync procedure

When upstream changes one of these files, port the delta into the vendored
copy:

1. Diff `deepseek-harness/packages/session/session-persistence-jsonl/src/zstd*.ts`
   against the vendored module.
2. Carry over decoder-side changes only; skip write-side helpers.
3. Re-apply the self-containment adaptation (drop `@deepseek-ai/*` imports,
   inline the local types).
4. Update the vendored-at commit + last-touch hashes in this README and in
   the module header.
5. Run `node --test tests/codex-zst.test.mjs`, which covers the vendored path.
