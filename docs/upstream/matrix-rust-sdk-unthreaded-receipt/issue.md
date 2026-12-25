# Draft upstream issue: room unread count sticks when the unthreaded receipt is on a thread reply

Status: draft. Nothing is posted. The Round maintainer decides if and when to post it to github.com/matrix-org/matrix-rust-sdk.

Code citations are at upstream main `cfcc7542404abd13df2f0eb578aa659cae521871` (2026-12-23). The same logic is at `5e0a2b834cb81195fba12e8dec93ca9acf816ab1`, the commit of matrix-rust-components-swift 26.11.11.

---

## Title

Event cache: an `Unthreaded` read receipt on an in-thread event is ignored by the room unread counts, and the room stays unread

## Summary

With thread support on, the room unread counts ignore in-thread events. The room also ignores an `Unthreaded` read receipt that points to an in-thread event, because it only matches receipts against the events that it accepts.

The spec says otherwise. The receipts module says that an unthreaded receipt "denotes a read-up-to receipt regardless of threads", and gives the example: "An unthreaded read receipt on D would mark A, B, C, and D as read". A client that sends unthreaded receipts on any event therefore marks the main timeline as read up to that point.

On a cold start, the room loads its stored receipts, and it prefers the `Unthreaded` receipt over the `Main` receipt. If the `Unthreaded` receipt points to an in-thread event, `select_best_receipt` cannot match it, and the `Main` receipt is never a candidate. The room then counts the main-timeline events after the newest own main-timeline event (an implicit receipt), or all loaded main-timeline events if there is no own one.

The result is saved in `RoomInfo` as `latest_active`: on the own event, or on the in-thread event. After that, the store path does not run again. The room stays unread until the user reads a new main-timeline event, or sends one.

The live path has the same gap: a new `Unthreaded` receipt from sync on an in-thread event goes to `pending`, and the room never matches it.

## Steps to reproduce

1. Enable thread support for the event cache.
2. Make a room timeline with two main-timeline messages from another user (`$main1`, `$main2`), then your own reply in the thread of `$main1` (`$reply`).
3. Store your `m.read` receipts: `Unthreaded` on `$reply`, and `Main` on `$main2`.
4. Start from `ReadReceipts::default()` (no `latest_active`) and call `compute_unread_counts`.

The unit test `test_compute_unread_counts_cold_start_unthreaded_receipt_in_thread` in the attached patch does these steps. Other tests in the patch add an own main-timeline message between `$main1` and `$main2`, put the `Main` receipt on `$main1`, or send the `Unthreaded` receipt through sync.

## Expected

`num_unread == 0`. Every main-timeline event is before the `Unthreaded` receipt.

## Actual

- Without an own main-timeline event: `num_unread == 2`, and `latest_active` is `$reply`.
- With an own main-timeline event before `$main2`: `num_unread == 1`, and `latest_active` is the own event.

In both cases, a later computation does not look at the stored receipts again.

In a real room, the count was 1: the newest main-timeline message stayed unread. Opening the thread did not clear it, because thread receipts go to the thread's own counts. A `Main` receipt sent again on the same event clears it only if sync returns a new receipt event for it. If the receipt does not move, the server can send none.

## Code (upstream main `cfcc754`, `crates/matrix-sdk/src/event_cache/caches/read_receipts.rs`)

- L344-349, `RoomReadReceiptEventFilter::filter`: with thread support, an event with a thread root is rejected.
- L351-353, `receipt_thread_matches`: `Unthreaded` and `Main` receipts are both accepted for the room.
- L355-381, `RoomReadReceiptEventFilter::stored_receipt_event_for_user`: returns the stored `Unthreaded` receipt if there is one, and does not look at the `Main` receipt. Store errors are dropped with `.ok()`.
- L470-482, `select_best_receipt`: a new receipt from sync goes to `pending`, also when it points to an in-thread event.
- L498-515, `select_best_receipt`: iterates only over the events that `filter` accepts, so a receipt on an in-thread event (in `latest_active` or in `pending`) never matches.
- L559-583, `try_find_stored_receipts`: the first stored receipt becomes `latest_active`. Only receipts of another `ReceiptType` go to `pending`.
- L603-607, `compute_unread_counts`: the store path runs only if `latest_active` is `None`.
- L632-637: the count after the receipt iterates only over accepted events, so it cannot start at an in-thread receipt event.
- L644-656: with no match, a back-pagination chases `latest_active`. It cannot find it, because the event is loaded but filtered out.
- L658-671: with no match, all loaded main-timeline events are counted.
- `crates/matrix-sdk/src/event_cache/caches/room/state.rs` L903: the new `ReadReceipts`, with the bad `latest_active`, is saved in `RoomInfo`.

The module documentation says: "The read receipt that wins is always the one that points to the most recent event in the linked chunk ordering. In other words, the receipt type (as described above) doesn't matter".

## Proposed fix

Three changes. The patch has unit tests and two integration tests.

1. Read-up-to for receipts on rejected events. `select_best_receipt` matches `latest_active` and `pending` against all events of the linked chunk. An implicit receipt still comes only from an accepted event, because an own in-thread event is an implicit receipt for its thread only. `compute_unread_counts` counts the accepted events after the receipt event, and keeps the receipt event in the iteration even if the filter rejects it. This fixes the cold start and the live path.
2. Both stored receipts. `EventFilter::stored_receipt_events_for_user` (renamed) returns `Result<Vec<_>, StoreError>`. The room filter returns the `Unthreaded` receipt and then the `Main` receipt. `try_find_stored_receipts` makes the first one `latest_active` if there is none, and puts the others in `pending` (no duplicates). `select_best_receipt` then picks the receipt on the most recent event. This matters when the `Main` receipt is on a newer event than the `Unthreaded` receipt.
3. Read the stored receipts once per room per process. `compute_unread_counts` gets a `load_stored_receipts: bool` argument, and returns whether the stored receipts loaded without a store error. `RoomEventCacheState` gets a non-persisted flag: the room event cache passes `true` until a load succeeds. The thread cache passes `false`, because a thread has one kind of stored receipt. This heals a room that an earlier version saved in either bad state.

The store reads stay bounded: four reads per room per process, plus each update with no `latest_active` (as before), plus a retry after a store error. The heal runs at the first read receipts update of the room after the start: a sync response for the room, a back-pagination, a chunk loaded from disk, or a decryption. An integration test checks this path, and another one checks that the store is not read a second time.

A `#[serde(skip)]` flag in `ReadReceipts` also works, but `ReadReceipts` is compared to decide when to save the `RoomInfo`, so each room would get a save at the start.

Why this is correct for thread-unaware clients:

- A thread-unaware client sends `Unthreaded` receipts. Change 1 gives these receipts the meaning that the spec gives them, also on in-thread events.
- The `Unthreaded` receipt is still first. It wins when its event is the most recent receipt event. The test `test_compute_unread_counts_cold_start_unthreaded_receipt_newer_than_main` shows this.
- With thread support off, `filter` accepts all events. Change 1 does nothing, and changes 2 and 3 only add candidates in `pending`. The test `test_compute_unread_counts_cold_start_unthreaded_receipt_threads_disabled` shows that the `Unthreaded` receipt on the newest event still wins.
- The thread filter accepts all events of its thread, so change 1 does nothing for a thread.

What is left:

- A `Main` receipt on an in-thread event (not valid in the spec) is also treated as read-up-to, because `pending` does not keep the receipt thread.
- A stored receipt whose event is not loaded stays in `pending`. While `pending` is not empty, `select_best_receipt` scans all loaded events, as it did before.
- The live path pushes new receipts to `pending` with no dedupe, as before. The store path has a dedupe.
- `try_find_stored_receipts` stops at the first store error, so the receipts of the other receipt type are not read in that call. It returns `false`, and the next update tries again.
- The thread unread counts still ignore an `Unthreaded` receipt, because `ThreadReadReceiptEventFilter::receipt_thread_matches` accepts only `Thread(id)`. So an `Unthreaded` receipt on a main-timeline event after the thread replies does not clear the thread counts, although the spec says that it covers them. This occurred before the patch, and the patch does not change it.
