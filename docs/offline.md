# Offline changes

Open Pupler while connected and use the device status link to check what is
saved locally. The service worker caches the public shell. An account's
snapshot, pending changes and unconfirmed requests live in IndexedDB. The
device can start or stop timers, edit time entries and change shopping lists
and items without a connection.

Changes appear immediately in the local preview. The timer and shopping
queues sync independently. Newly created lists receive temporary IDs until
the server confirms them. A rejected change and its dependents remain queued
for review. A conflict can mean another device changed the record or a
list manager changed your access.

A disconnected browser retains its last saved copy. Online, the device page
checks the signed-in account before opening that copy and refreshes it when
[permissions or list roles](access.md) change. This also works with a blocked
queue. Previously saved item and project labels are dropped from pending changes.
The queue retains your submitted values and any unconfirmed request for recovery.
The server checks current access before applying or replaying a change.

## Recover a queue

1. Reopen Pupler on the same origin and sign in to the same account. Allow
   pending writes to sync. A server restart preserves the FlexDB receipts.
2. If a conflict remains, download the pending changes and compare them
   with the server records. For timer switches, check both the timer that
   stopped and the timer that started.
3. Save any changes you still need before choosing **Discard**. It clears
   the remaining queue for this account, including blocked operations.
   Reapply the intended changes to the current records.

Clearing browser storage loses unsent changes. Signing out disables the active
device copy. Signing in to the same account resumes it. Before migrating an
older installation, sync every device while the original service is available.
A database backup cannot recover a browser's unsent writes.

See [offline limits and conflict handling](flexscript.md#offline-changes-and-recovery)
for snapshot sizes, version checks and receipt retention.
