# Watcher backend options for Obelisk

Date: 2026-08-21

Scope: on macOS, the live index does not update when a file was opened before the subscription, is appended to continuously, and stays open for a long time. Fix that without holding a watcher resource for each of about 23k paths.

## Conclusion

Do not write a general "better chokidar", and do not bring in Watchman, a Rust sidecar or a native daemon of our own for this problem.

What fits Obelisk is a **domain-specific hybrid watcher coordinator**:

1. Keep the recursive directory subscription of `@parcel/watcher`. It finds created, deleted and renamed files and directories, and most ordinary updates.
2. Poll a strictly limited number of "hot" transcripts with asynchronous `stat`. Changes in `size`, `mtimeMs`, file identity and existence cover the real-time gap of macOS FSEvents.
3. Keep the **exact file targets** a provider declares, such as `history.jsonl` and `session_index.jsonl`, permanently in a small polling set. They cannot be Parcel subscription roots.
4. Keep the full reconcile every 5 minutes as the backstop for lost events, evicted hot files and platform differences.

This does not reinvent chokidar. It uses what Obelisk knows about its working set: the tree has about 23k paths, but few sessions are being written at once. Resources should be `O(directory roots + hot sessions)`, not `O(all paths)`.

## Confirmed facts and limits

Confirmed on a local machine:

- On macOS, for a Codex JSONL that was already open before the subscription and is appended to without a close, both Parcel's `fs-events` backend and Node's `fs.watch` deliver 0 events until the descriptor is closed.
- For the same writes, Parcel's `kqueue` backend produces `update` immediately.
- Lowering the FSEvents latency or turning on the file-level flag is not a fix. Parcel 2.6.0 already uses a latency of `0.001s` and `kFSEventStreamCreateFlagFileEvents`, see [`FSEventsBackend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/macos/FSEventsBackend.cc#L206-L234).
- "No notification until a long-open descriptor closes" was measured with the real Codex writer. Apple's documents neither promise nor describe that timing, so it is not a general law for all FSEvents writes.

Apple's description of the two mechanisms agrees with the measurement. FSEvents is for large directory hierarchies. kqueue suits fine-grained notification about single files, costs more on large hierarchies, and needs an open descriptor per file. See [Apple: Kernel Queues, Choosing an Event Mechanism](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/KernelQueues/KernelQueues.html#//apple_ref/doc/uid/TP40005289-CH5-SW3) and [Using Kernel Queues](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/KernelQueues/KernelQueues.html#//apple_ref/doc/uid/TP40005289-CH5-SW4). [kqueue(2)](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/kqueue.2.html) also says that `EVFILT_VNODE` takes a descriptor as its identifier and offers `NOTE_WRITE` and `NOTE_EXTEND`.

Apple calls the FSEvents history list advisory and recommends a periodic full sweep for applications that need completeness. That is why reconcile stays and the watcher is not the only source of truth. See [Apple: Using the File System Events API](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html#//apple_ref/doc/uid/TP40005289-CH4-SW6).

## A separate problem in the code of that time: file roots

The provider contract described directories and files alike as `string[]`:

- Codex returned its transcript directories and `session_index.jsonl`.
- Claude returned the `projects` directory and `history.jsonl`.

Parcel's FSEvents backend requires a subscription root to be a directory and throws `ENOTDIR` otherwise, see [`FSEventsBackend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/macos/FSEventsBackend.cc#L195-L203). Passing `session_index.jsonl` to `subscribe()` was therefore a modelling error, not a symptom of the long-append problem.

The proposal is a typed target:

```ts
type WatchTarget =
  | { kind: 'tree'; path: string }
  | { kind: 'file'; path: string };
```

`tree` goes to Parcel and `file` to the exact-file polling set. Do not simply subscribe to the parent of the file: that widens the recursive scope for some providers and still does not give low latency for long appends on macOS.

## Options compared

| Option | Fixes the reproduced macOS append | Resources for about 23k paths | Integration | Verdict |
|---|---|---:|---|---|
| Parcel + bounded polling | Yes. Polling does not depend on an FSEvents callback | `O(roots + hot files)` | Existing dependency | **Recommended** |
| Parcel kqueue on the whole tree | Yes | `O(all entries)` descriptors | Only a backend switch | Not acceptable |
| Watchman | Not shown. Its main path on macOS is still FSEvents | A daemon manages the tree, with good recovery | New install, packaging and daemon lifecycle | Not a fix for this problem |
| Rust `notify` / watchexec | FSEvents by default. PollWatcher fixes it but usually scans the whole tree | FSEvents, kqueue per path, or whole-tree polling | New sidecar and cross-platform packaging | No better semantics |
| Own exact-file kqueue addon or daemon | Yes | `O(hot files)` descriptors | Native build, signing, prebuilds, recovery protocol | Second stage, if polling is not enough |
| General "better chokidar" | Only as a hybrid | Depends on a bounded active set | Takes on cross-platform watcher maintenance again | Not worth generalizing |

### `@parcel/watcher`

Parcel uses FSEvents by default on macOS and accepts an explicit `kqueue`, see [`Backend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/Backend.cc#L30-L68).

Its recursive kqueue subscription first builds the complete directory tree, then calls `open(path, O_EVTONLY)` and registers `EVFILT_VNODE` for every entry, see [`KqueueBackend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/kqueue/KqueueBackend.cc#L120-L176). That explains why it is immediate, and it is exactly the descriptor per path that has to be avoided.

On Linux, Parcel uses one inotify instance, registers a watch per directory and subscribes to `IN_MODIFY`, see [`InotifyBackend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/linux/InotifyBackend.cc#L55-L82). [inotify(7)](https://man7.org/linux/man-pages/man7/inotify.7.html) defines `IN_MODIFY` as a change by `write(2)` or `truncate(2)`. It also says that directory watches are not recursive, that subdirectories need their own, and that `max_user_watches` limits them. Long appends should therefore do better on Linux than on macOS, but that has to be tested.

On Windows, Parcel calls `ReadDirectoryChangesW(..., TRUE, ...)` recursively on one directory handle and watches size and last write, see [`WindowsBackend.cc`](https://github.com/parcel-bundler/watcher/blob/v2.6.0/src/windows/WindowsBackend.cc#L71-L145). Microsoft says that size and last-write changes may only be detected once the cache is flushed, and that a lost buffer requires a new enumeration, see [ReadDirectoryChangesW](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-readdirectorychangesw). Windows needs the long-open writer test too.

### Watchman

Watchman's strength is recovery, not new file event semantics on macOS:

- It recrawls the tree when the watcher falls out of sync, see [troubleshooting: recrawl](https://github.com/facebook/watchman/blob/5a2736bedac5f196cf95acea193b634e0c746d80/website/docs/troubleshooting.md#L26-L43).
- An old clock or a new daemon triggers fresh-instance semantics and returns the current set of files, see the [query docs](https://github.com/facebook/watchman/blob/5a2736bedac5f196cf95acea193b634e0c746d80/website/docs/cmd/query.md#L89-L95).

These goals resemble the full reconcile Obelisk already has. They do not promise low latency for an append when FSEvents produced no event.

Watchman has an opt-in `kqueue+fsevents` watcher: the root and its direct files use kqueue, subdirectories use FSEvents, see [kqueue_and_fsevents.cpp](https://github.com/facebook/watchman/blob/5a2736bedac5f196cf95acea193b634e0c746d80/watchman/watcher/kqueue_and_fsevents.cpp#L87-L92) and its [conditions](https://github.com/facebook/watchman/blob/5a2736bedac5f196cf95acea193b634e0c746d80/watchman/watcher/kqueue_and_fsevents.cpp#L305-L323). Transcripts usually sit deep in the tree, so this does not cover them, and making every session's parent a root multiplies watchers and descriptors. Watchman's pure kqueue watcher also opens each file with `O_EVTONLY`, see [kqueue.cpp](https://github.com/facebook/watchman/blob/5a2736bedac5f196cf95acea193b634e0c746d80/watchman/watcher/kqueue.cpp#L71-L137).

Unless Obelisk later needs a watcher shared between processes, persistent clock queries or large-scale recrawl management, a Watchman daemon costs more than it gives.

### Rust `notify` / watchexec

Another language does not change what the OS offers:

- `notify` defaults to FSEvents on macOS, with kqueue as an optional feature, see [`notify/Cargo.toml`](https://github.com/notify-rs/notify/blob/9be985bbe6ad978b2669c4a766aa9e6232c4961e/notify/Cargo.toml#L20-L24).
- Recursive kqueue walks the directory and calls `add_single_watch` per entry, see [`notify/src/kqueue.rs`](https://github.com/notify-rs/notify/blob/9be985bbe6ad978b2669c4a766aa9e6232c4961e/notify/src/kqueue.rs#L427-L450).
- `PollWatcher` closes the gap but rescans all watched paths at each interval, see [`notify/src/poll.rs`](https://github.com/notify-rs/notify/blob/9be985bbe6ad978b2669c4a766aa9e6232c4961e/notify/src/poll.rs#L640-L687). Obelisk should borrow polling, not poll the whole tree.
- watchexec offers the same recommended or poll watcher of notify, see [`watchexec/fs.rs`](https://github.com/watchexec/watchexec/blob/f29ce3f2ba128e2c1d22b812b9931292ec69a49a/crates/lib/src/sources/fs.rs#L25-L64).

A Rust sidecar adds packaging, signing, upgrades and process lifecycle to Electron without new backend semantics.

### What VS Code shows

VS Code uses Parcel for recursive watching and Node's `fs.watch` for non-recursive watching. It uses `fs.watchFile` at 5 seconds only to wait for a missing or deleted path to return. See [VS Code File Watcher Internals](https://github.com/microsoft/vscode/wiki/File-Watcher-Internals). Parcel plus a helper is therefore a mature combination, but VS Code has no ready overlay for long-open appends.

## Recommended architecture

### 1. Normalize watch targets

Keep the target type between the provider registry and the watcher:

- `tree` goes to Parcel. When it is missing, keep the existing async access and retry.
- `file` goes to the exact-file poller. Missing is a normal state. Appearing, being replaced, being deleted and growing all produce a changed path.

Remove duplicate trees. A file covered by a tree stays in the poller, because polling is there for the timing of updates, not for directory coverage.

### 2. A bounded set of hot files

There are two kinds of entries:

- `pinned`: a provider's exact file targets, few and fixed.
- `hot transcripts`: at most 64. Configurable, but always with a hard limit.

Hot files come from:

1. the `watchHints` of recently processed transcripts that a startup or full reconcile build returns
2. Parcel create or update events that hit a transcript, which promote it at once
3. polling that sees a change, which refreshes its place in the LRU (least recently used) order
4. above the limit, only the least recently active entry that is not pinned is evicted

A short time limit alone is not enough, because a session that pauses for tens of minutes and continues is normal. A bounded LRU keeps the latest 64, and the 5-minute reconcile bounds recovery for the few that are evicted.

### 3. Poll loop

- Start with an interval of 1 second and allow only one tick in flight, so slow disks do not stack ticks.
- Use asynchronous `stat` with limited concurrency. Do not call synchronous file APIs in Electron's main process.
- The baseline stores at least `{ dev, ino, size, mtimeMs }`. Comparing identity detects a replaced path.
- `ENOENT` and `ENOTDIR` mean missing and log no warning. Other errors keep the existing deduplicated warning per target.
- On a change, only call the existing `onChange(path)`. That reuses the `changedPaths` grouping, the stability debounce and the incremental cursor. The poller never builds by itself.
- The timer can be stopped and does not block exit. Expose the hot count, tick duration and stat error count.

With 64 hot files at 1 second this is at most about 64 metadata probes per second and no long-held descriptor per file. This is an estimate, not a measured performance result.

### 4. Reconcile stays the correctness boundary

Events and hot polling give low latency, and the full reconcile gives eventual consistency. A dropped Parcel event, a recovered root, an evicted file or an unreachable path needs no elaborate proof, only a request for one full inventory. This matches Apple's advice of advisory events plus a periodic sweep.

### 5. When to move to native exact-file kqueue

Only when a real workload shows that 64 async stats per second cost too much, or that a delay of 1 second is not good enough. Then build an exact-file kqueue addon that watches **only the hot set**, stays at `O(hot files)` descriptors and uses the same coordinator interface.

Do not switch a whole Parcel root to kqueue. Parcel 2.6.0 offers recursive directory subscriptions, not an exact-file kqueue overlay.

## Test matrix

The test writer must cover both "opened before the subscription" and "opened after it". A helper that opens, writes and closes for each append does not represent production.

| Platform and case | How it writes | Expected |
|---|---|---|
| macOS APFS, opened before the subscription | One descriptor appends every second for at least 30 seconds without a close | Even with 0 Parcel events, the poller advances the database cursor and the UI within about 2 seconds |
| macOS APFS, opened after the subscription | Same | Same, with no storm of repeated builds |
| macOS, hot file pauses and resumes | Continue on the same descriptor after more than the normal debounce | Updated within about 2 seconds while the file is still in the LRU |
| macOS, inventory of 23k paths | Start, idle, bulk create and delete | Descriptors do not grow with the number of files. The hot set stays within its limit. Record idle CPU and tick duration |
| Exact file root | `session_index.jsonl` present, missing, created later or replaced | No Parcel subscription on the file. Each case gives a changed path and no `ENOTDIR` |
| Root deleted and recreated | Delete a tree root, recreate it seconds later and create a transcript | Retry restores the subscription and triggers a full inventory |
| Rapid appends | 10 to 50 appends at short intervals without a close | Stability grouping works, the final cursor is complete, and there are no endless rebuilds |
| Linux, local file system | Append on a long-open descriptor | Check that Parcel/inotify reports it in time, and that polling does not cause extra builds |
| Windows NTFS | Long open, with and without a flush | Measure the latency of ReadDirectoryChangesW. If the system is late, the poller still meets the goal |
| Supported WSL or network paths | Normal writes, temporarily unreachable, recovered | Async probes do not block the UI, warnings are deduplicated, and recovery triggers a full inventory |
| Injected watcher loss or error | Callback error or an equivalent of overflow | The dead subscription is removed and retried, then a full inventory repairs the state |

Suggested acceptance limits:

- p95 time until an active local transcript is visibly updated is at most 2 seconds
- the hot set never exceeds its limit
- descriptors do not grow linearly with the number of files at 23k paths
- polling ticks do not overlap, and no timer or subscription survives exit
- the database cursor and the source files agree after the 5-minute reconcile

## Order of work

1. Fix the `WatchTarget` type and route file roots separately. This is a known correctness problem.
2. Add `watchHints` and the bounded async stat poller. Use it for hot transcripts on macOS only, and for exact file targets on every platform.
3. Decide on hot polling for all platforms after the Linux and Windows tests with long-open writers. The cache semantics Microsoft documents make a per-platform switch the safer choice.
4. Keep the existing Parcel retry, changed-path debounce and 5-minute reconcile.
5. Design a native exact-file kqueue overlay only if measurements show that polling misses its goals. Never use kqueue on the whole tree.

## Final judgment

A "better chokidar" that promises immediate, cross-platform, recursive events for all files cannot escape the trade-off below it. FSEvents is cheap but has a real-time gap for this workload. kqueue is precise but needs a descriptor per target. Polling the whole tree needs no descriptors, but its I/O grows with the tree.

Obelisk can do better because it knows which files are probably being written, not because it has a new general watcher. A bounded hot set, Parcel's cheap directory coverage and an infrequent full reconcile fix the reproduced problem with the smallest change.
