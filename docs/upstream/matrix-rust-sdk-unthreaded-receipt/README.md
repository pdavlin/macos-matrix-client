# matrix-rust-sdk: room unread count sticks when the stored unthreaded receipt is on a thread reply

Story: MATRIX-328 (follows MATRIX-326). Date: 2026-12-25.

This folder keeps a repro test and a fix for a matrix-rust-sdk fault. Nothing is posted upstream. The Round maintainer decides if it is posted. Round app code does not change.

Files:

- `README.md`: this file. The fault, the commits, the fix, how to run the tests, and the results.
- `issue.md`: a draft upstream issue, with code citations at upstream main.
- `fix.patch`: two commits in `git format-patch` form against matrix-rust-sdk `5e0a2b8`. Commit 1 adds the tests. Commit 2 is the fix. The author is a placeholder (`Round <noreply@example.invalid>`, UTC date). Put the real author in when you post it.

## The fault

Round enables thread support in the event cache. Then the room unread counts ignore in-thread events.

The SDK reads the stored receipts of the user only when the room has no `latest_active` receipt (a cold start). For the room, it then takes the `Unthreaded` receipt if there is one, and it does not look at the `Main` receipt.

If the `Unthreaded` `m.read` is on a thread reply, the room cannot match it, because the room matches receipts only against the events that it accepts. The `Main` receipt is never a candidate. Then one of two things occurs:

- If an own main-timeline message is loaded, the newest one becomes the receipt (an implicit receipt). The main-timeline messages after it count as unread, and `latest_active` is saved on the own message.
- If no own main-timeline message is loaded, all loaded main-timeline messages count as unread, and `latest_active` is saved on the thread reply.

`latest_active` is saved in `RoomInfo`. After that, the store path does not run again. The room stays unread until the user reads or sends a new main-timeline message. Opening the thread does not clear it, because thread receipts go to the thread's own counts.

The spec says that an unthreaded receipt "denotes a read-up-to receipt regardless of threads" (receipts module, with the example "An unthreaded read receipt on D would mark A, B, C, and D as read"). So an `Unthreaded` receipt on a thread reply marks all main-timeline events before it as read. The SDK ignores it. A new `Unthreaded` receipt from sync on a thread reply has the same gap: it goes to `pending` and never matches.

Real case (MATRIX-326): the own thread reply at the newest position held the `Unthreaded` `m.read`. The `Main` `m.read` was on the newest main-timeline event. The room showed 1 unread. The count of 1 matches the first form: an own main-timeline message before the newest main-timeline message.

Code: `crates/matrix-sdk/src/event_cache/caches/read_receipts.rs`. See `issue.md` for the line citations.

## Commits

| What | Commit |
| --- | --- |
| Pinned SDK (matrix-rust-components-swift 26.11.11) | `5e0a2b834cb81195fba12e8dec93ca9acf816ab1` |
| Upstream main, checked 2026-12-25 | `cfcc7542404abd13df2f0eb578aa659cae521871` (2026-12-23) |

Upstream main has the same faulty logic. Main changed other parts of `read_receipts.rs` (for example, `find_and_process_events` now iterates backwards), but `stored_receipt_event_for_user`, `try_find_stored_receipts` and the store-path condition in `compute_unread_counts` are the same.

## The fix

Three changes. All are in commit 2.

1. Read-up-to for receipts on rejected events (`read_receipts.rs`).
   - `select_best_receipt` matches `latest_active` and `pending` against all events of the linked chunk, not only the accepted ones.
   - An implicit receipt still comes only from an accepted event. An own in-thread event is an implicit receipt for its thread only.
   - `compute_unread_counts` counts the accepted events after the receipt event. The receipt event stays in the iteration even if the filter rejects it.
   - This fixes the cold start and the live path (a new `Unthreaded` receipt from sync on a thread reply).
2. Both stored receipts (`read_receipts.rs`).
   - `EventFilter::stored_receipt_event_for_user` becomes `stored_receipt_events_for_user` and returns `Result<Vec<_>, StoreError>`.
   - The room filter returns the `Unthreaded` receipt first and then the `Main` receipt. The thread filter returns its one receipt, as before.
   - `try_find_stored_receipts` makes the first one `latest_active` if there is none. The others go to `pending`. A receipt that is already `latest_active` or in `pending` is not added again.
   - `select_best_receipt` then picks the receipt on the most recent event. This matters when the `Main` receipt is on a newer event than the `Unthreaded` receipt.
3. Read the stored receipts once per room per process (`read_receipts.rs`, `room/state.rs`, `thread/state.rs`).
   - `compute_unread_counts` gets a `load_stored_receipts: bool` argument. If it is true, the stored receipts load even if there is a `latest_active` receipt. They go to `pending`.
   - `compute_unread_counts` returns `true` if the stored receipts loaded in this call without a store error.
   - `RoomEventCacheState` gets a field `stored_read_receipts_loaded: bool`, which starts as `false` and is not persisted. `update_read_receipts` passes `!stored_read_receipts_loaded`, and sets the field only when `compute_unread_counts` returns `true`. After a store error, the next update tries again.
   - The thread cache passes `false`. A thread has one kind of stored receipt, so a saved `latest_active` cannot hide another stored receipt.

Change 1 fixes the cold start and the live path. Change 3 heals a room that an older SDK saved in the bad state, both forms. Change 2 makes the newest of the two stored receipts win.

When the heal runs: `update_read_receipts` runs only for these causes. Making the room event cache or subscribing to it does not run it.

- A sync response for the room with timeline events, a receipt event, or a gap. This includes a response with only known events.
- A back-pagination of the room.
- A chunk loaded from disk that holds a receipt target.
- A decryption of events of the room.

A quiet room with none of these after the start keeps its saved count until one occurs. Not checked: if the first sync after a start sends timeline events or receipts for every room.

Why the store reads stay bounded:

- The store is read in the first update of each room event cache, and in each update with no `latest_active` (as before). After a store error, it is read again at the next update. For the room, one read is four store reads (two receipt types, two threads).
- `RoomEventCacheState` is made once per room per process, so a long session does not read the store again. The integration test `test_stored_receipts_not_read_again_with_latest_active` checks this.

Why this is better than other bounded rules:

- A flag in `ReadReceipts` with `#[serde(skip)]` also works, but `ReadReceipts` is compared with `PartialEq` to decide when to save the `RoomInfo`. A non-persisted field there gives a `RoomInfo` save and a room-list update for each room at the start. The flag in the event cache state does not touch `RoomInfo`.
- A rule "drop a `latest_active` on a filtered-out event" (an earlier version of this patch) heals only the second form. The real room is in the first form, where the own message passes the filter.

The load can also cause one `RoomInfo` save. If a stored receipt stays in `pending` (its event is not loaded), `ReadReceipts` changes, and the room gets one save and one room-list update. This occurs once for each such room, not at each start: the dedupe stops a second add, because the saved `pending` already holds the receipt.

Why this is correct for thread-unaware clients:

- A thread-unaware client sends `Unthreaded` receipts. Change 1 gives these receipts the meaning that the spec gives them, also on in-thread events.
- The `Unthreaded` receipt is still first. It wins when its event is the most recent receipt event. A control test shows this.
- With thread support off, the filter accepts all events. Change 1 does nothing, and changes 2 and 3 only add candidates in `pending`. A control test shows that the `Unthreaded` receipt on the newest event still wins.
- The thread filter accepts all events of its thread, so change 1 does nothing for a thread.

What is left:

- A `Main` receipt on an in-thread event (not valid in the spec) is also treated as read-up-to, because `pending` does not keep the receipt thread.
- A stored receipt whose event is not loaded stays in `pending`. While `pending` is not empty, `select_best_receipt` cannot stop early, so it scans all loaded events. It did this before for any receipt that was not matched.
- The store path adds a receipt to `pending` only once. The live path (new receipt events from sync) pushes with no dedupe, as before. With change 1, a live receipt on an in-thread event now matches when its event is loaded, so it does not stay in `pending` for good.
- If `select_best_receipt` finds no receipt, the back-pagination for receipts also chases the targets in `pending` (as before).
- `try_find_stored_receipts` stops at the first store error, so the receipts of the other receipt type are not read in that call. It returns `false`, and the next update tries again.
- The thread unread counts still ignore an `Unthreaded` receipt, because `ThreadReadReceiptEventFilter::receipt_thread_matches` accepts only `Thread(id)`. So an `Unthreaded` receipt on a main-timeline event after the thread replies does not clear the thread counts, although the spec says that it covers them. This occurred before the patch, and the patch does not change it.

Why not "use `Main` when `Unthreaded` is in a thread" in the store lookup: that is not what the spec says. The `Unthreaded` receipt is valid on an in-thread event, and it covers the main timeline too.

## Tests

The patch adds eleven async unit tests in the `tests` module of `read_receipts.rs`, and two integration tests in `crates/matrix-sdk/tests/integration/event_cache/read_receipts.rs`. Commit 1 adds nine unit tests and both integration tests, with the old signature of `compute_unread_counts`. Commit 2 adds two unit tests that use the new argument and return value, and adds the argument `true` to the calls of commit 1.

| Test | Without fix | With fix |
| --- | --- | --- |
| `test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread` (cold start, no own main event) | FAILED, `left: 2` | ok |
| `test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread_own_event` (cold start, own main event, as in the real room) | FAILED, `left: 1` | ok |
| `test_compute_unread_counts_recovers_from_latest_active_on_own_event` (saved state of the real room: `latest_active` on `$own`, 1 unread) | FAILED, `left: 1` | ok |
| `test_compute_unread_counts_recovers_from_latest_active_in_thread` (saved state on the thread reply) | FAILED, `left: 2` | ok |
| `test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread_newer_than_main` (spec probe: `Unthreaded` on the reply, `Main` on `$main1`) | FAILED, `left: 2` | ok |
| `test_compute_unread_counts_new_unthreaded_receipt_in_thread` (spec probe, live path: the `Unthreaded` receipt comes from sync) | FAILED, `left: 1` | ok |
| `test_compute_unread_counts_cold_start_main_receipt_newer_than_unthreaded_in_thread` (`Main` receipt on a newer event than the in-thread `Unthreaded` receipt) | FAILED, `left: 2` | ok |
| `test_compute_unread_counts_cold_start_unthreaded_receipt_threads_disabled` (control) | ok | ok |
| `test_compute_unread_counts_cold_start_unthreaded_receipt_newer_than_main` (control, thread-unaware client) | ok | ok |
| `test_compute_unread_counts_reads_stored_receipts_only_when_asked` (no store read with `false`, recovery with `true`) | (commit 2 only) | ok |
| `test_compute_unread_counts_reports_stored_receipts_loaded` (return value: `false` after a store error and with `false`, `true` after a load) | (commit 2 only) | ok |
| Integration: `test_stored_main_receipt_heals_latest_active_saved_on_own_event` (a first client stores the receipts and saves the bad `RoomInfo` state; a second client with the same stores gets a sync with the four events) | FAILED, `left: 1` | ok |
| Integration: `test_stored_receipts_not_read_again_with_latest_active` (a receipt put only in the store after the first update is not used) | ok | ok |

All `right` values are `0`. The test data uses only example IDs (`@alice:example.org`, `@bob:example.org`, `!omelette:fromage.fr`, `$main1`, `$main2`, `$own`, `$reply`, `$1` to `$3`).

The two integration tests go through `update_read_receipts`, so they check the flag:

- If the flag is never set (`load_stored_receipts` always `true`), `test_stored_receipts_not_read_again_with_latest_active` fails with `left: 0, right: 1`. This was run: the reviewer's mutant.
- If the flag is set before the first load (`load_stored_receipts` always `false`), `test_stored_main_receipt_heals_latest_active_saved_on_own_event` fails, because the store is not read. This is by the code: the test fails the same way without the fix (not run as a mutant).
- The retry after a store error is checked only at the unit level, through the return value.

## Results at the pin (`5e0a2b8`)

"Without fix" is commit 1 of the patch (tests only). "With fix" is commit 2. Each column comes from a fresh build (`cargo clean -p matrix-sdk` first).

| Command | Without fix | With fix |
| --- | --- | --- |
| `cargo test -p matrix-sdk --lib event_cache::caches::read_receipts` (before the patch: 19 passed) | 21 passed, 7 failed | 30 passed |
| `cargo test -p matrix-sdk --lib event_cache` | 108 passed, 7 failed | 117 passed |
| `cargo test -p matrix-sdk --lib` | 707 passed, 7 failed | 716 passed |
| `cargo test -p matrix-sdk --features testing --test integration read_receipt` | 31 passed, 1 failed | 32 passed |
| `cargo test -p matrix-sdk --features testing --test integration event_cache` | 75 passed, 1 failed | 76 passed |
| `cargo test -p matrix-sdk --features testing --test integration` | 462 passed, 1 failed | 463 passed |

With the fix, `cargo clippy -p matrix-sdk --all-targets --features testing` gives no warnings. `rustfmt --check` with the repo's `.rustfmt.toml` is clean for the four changed files.

The failing lines without the fix:

```
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_new_unthreaded_receipt_in_thread ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_recovers_from_latest_active_in_thread ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_recovers_from_latest_active_on_own_event ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread_own_event ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_cold_start_main_receipt_newer_than_unthreaded_in_thread ... FAILED
test event_cache::caches::read_receipts::tests::test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread_newer_than_main ... FAILED
test result: FAILED. 21 passed; 7 failed; 0 ignored; 0 measured; 686 filtered out
test event_cache::read_receipts::test_stored_main_receipt_heals_latest_active_saved_on_own_event ... FAILED
```

With the fix:

```
test result: ok. 30 passed; 0 failed; 0 ignored; 0 measured; 686 filtered out
test result: ok. 463 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out
```

## Results at upstream main (`cfcc754`)

`git apply --check fix.patch` on a clean main checkout fails:

```
error: patch failed: crates/matrix-sdk/src/event_cache/caches/read_receipts.rs:775
error: patch failed: crates/matrix-sdk/tests/integration/event_cache/read_receipts.rs:34
error: patch failed: crates/matrix-sdk/src/event_cache/caches/read_receipts.rs:629
error: patch failed: crates/matrix-sdk/src/event_cache/caches/room/state.rs:103
```

The conflicts are small:

- Commit 1 (tests): main changed the `use` lines of the unit `tests` module and of the integration test file.
- Commit 2 (fix): main changed the `find_and_process_events` call to iterate backwards (`revents`), and main added a field `send_queue_events_missed_by_sync` to `RoomEventCacheState`, next to the new field.

To port the series to main, run `git am -3 fix.patch`. For `-3` to work in a shallow clone, first write the pre-image blobs into the clone with `git hash-object -w` (or use a full clone). Then resolve the conflicts:

- Commit 1, unit `tests` module:
  - `use matrix_sdk_test::{TestRoom, User, async_test, event_factory::EventFactory};`
  - In `use ruma::{...}`, add `RoomId, UserId` after `MilliSecondsSinceUnixEpoch`, and add `room_id, user_id,` after the `push::{...}` line.
  - In `use super::{...}`, keep main's list and add `compute_unread_counts`. Do not add `Receipts`: main's tests do not use it.
- Commit 1, integration test file:
  - Take the patch's `use matrix_sdk_base::{...}` block.
  - `use matrix_sdk_test::{JoinedRoomBuilder, TestRoom, User, async_test, event_factory::EventFactory};`
  - In `use ruma::{...}`, add `owned_event_id, room_id,` at the end. Main removed `room_id` there, and the new tests use it.
- Commit 2, `read_receipts.rs`, the `find_and_process_events` call in `compute_unread_counts`: keep main's `revents()` and its comment, and use the patch's `filter_map` closure (accepted events, or the receipt event).
- Commit 2, `room/state.rs`: keep both fields, in the struct and in the constructor. Put `stored_read_receipts_loaded` after `send_queue_events_missed_by_sync`.

After each resolution, run `git add` and `git am --continue`.

Results on main with the ported series, from fresh builds:

| Command | Without fix | With fix |
| --- | --- | --- |
| `cargo test -p matrix-sdk --lib event_cache::caches::read_receipts` | 21 passed, 7 failed (the same seven tests) | 30 passed |
| `cargo test -p matrix-sdk --features testing --test integration test_stored` | 1 passed, 1 failed (the heal test) | 2 passed |
| `cargo test -p matrix-sdk --lib` | not run | 761 passed, 1 ignored |
| `cargo test -p matrix-sdk --features testing --test integration` | not run | 470 passed |
| `cargo clippy -p matrix-sdk --all-targets --features testing` | not run | no warnings |

The fault reproduces on main, and the fix works on main.

## How to apply and run

Use any folder outside the Round repo. The first build takes some minutes. Use a separate cargo target folder for each checkout, or run `cargo clean -p matrix-sdk` when you change between checkouts, so that no old test binary runs.

1. Get the SDK at the pin:

   ```
   mkdir sdk && cd sdk
   git init -q
   git remote add origin https://github.com/matrix-org/matrix-rust-sdk.git
   git fetch --depth 1 origin 5e0a2b834cb81195fba12e8dec93ca9acf816ab1
   git checkout FETCH_HEAD
   ```

2. Check and apply the patch. `git am` makes the two commits.

   ```
   git apply --check <round>/docs/upstream/matrix-rust-sdk-unthreaded-receipt/fix.patch
   git am <round>/docs/upstream/matrix-rust-sdk-unthreaded-receipt/fix.patch
   ```

3. Run the tests with the fix. Keep the output in a log file, and read it with `grep`:

   ```
   cargo test -p matrix-sdk --lib event_cache::caches::read_receipts > fix.log 2>&1
   grep -E "FAILED|test result" fix.log
   cargo test -p matrix-sdk --features testing --test integration read_receipt > fix-int.log 2>&1
   grep -E "FAILED|test result" fix-int.log
   ```

4. Run the tests without the fix:

   ```
   git checkout HEAD~1
   cargo test -p matrix-sdk --lib event_cache::caches::read_receipts > nofix.log 2>&1
   grep -E "FAILED|test result|left:|right:" nofix.log
   ```

`fix.patch` does not apply to upstream main as it is. See "Results at upstream main" for the port.

## What Round can do

Round must not hand-roll receipt logic (CLAUDE.md rule 1). The fix belongs in the SDK. When an SDK bump has the fix, Round gets it with the bump story.

Change 3 heals a room that is already stuck at its first read receipts update after the start with the new SDK (see "When the heal runs"), so Round needs no migration. For the smoke test after the bump: the room clears at its next sync update (a new message or receipt from anyone), or at a scroll back in it. Opening the room alone may not be enough.

`fix.patch` has lines that end in a space: the blank context lines and the `-- ` signature line. `git apply` needs them. Do not strip them. `scripts/lint.sh` checks only Swift files, so it does not touch `*.patch`.
