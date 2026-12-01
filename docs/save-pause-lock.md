# The shared save-pause lock (K943)

GilaMonster and another backup tool can both pause a server's saving to copy its worlds. Each would read the other's
save-off as "saving was already off" and leave it off, and a stop in the middle of the other tool's copy leaves that
copy half made. These files in the server folder let the two take turns. The formats were agreed with the other tool,
and GilaMonster builds to them exactly.

## The files

| File | Who writes it | What it says |
| --- | --- | --- |
| `.save-pause.lock` | Nobody. Created empty if missing, never written, renamed or deleted. | Held with `flock(LOCK_EX\|LOCK_NB)` on an fd opened with `O_CLOEXEC`, `O_NOFOLLOW` and `O_NONBLOCK`, by whoever is pausing saving or stopping the server. GilaMonster uses it only when `fstat` says it's an ordinary file. |
| `.save-pause.who` | The holder, after locking | One line: `copy <who> <pid>` or `stop <who> <pid>`. Old file removed first, the new line written to `.save-pause.tmp.<pid>` and renamed in. Whatever is at the temp name is removed first, and the temp file is made with `O_EXCL` and `O_NOFOLLOW`, so a link planted there is never written through. Removed by the holder before it unlocks. |
| `.save-pause.hold.<holderpid>` | The other tool only | One line: `until <holderpid> <who> <why>` or `pid <holderpid> <who> <why>`, written by rename. Live while that pid is alive. GilaMonster never removes one. |

Every `.save-pause.*` name is left out of backups (the item list, so both the clone and the plain archive), out of a
whole-folder restore (the live files are kept where they are, and none is extracted from an old backup), and removed
from the top of a Lab or upgrade-check copy after it's made. A folder with that name is left alone; files and links are
removed.

Checked on this Mac: `flock` and zsh's `zsystem flock` (which uses `fcntl` locks) exclude each other both ways. zsh
opens the file for writing and won't create it, so GilaMonster creates it with mode 0644 when it first locks.

## Reading what holds it

- A failed `LOCK_NB` with `EWOULDBLOCK` means another open file holds it. Then `.who` is read (the first 4 KB only).
- `stop <who> <pid>` is trusted only while the lock is held and that pid is alive (`kill(pid, 0)` succeeds or says
  `EPERM`). Anything else, including a missing file, an unknown word, a bad pid or a dead pid, counts as `copy`.
- A hold marker counts as live when the pid in its file name is alive. A name without a pid isn't a marker. Its text
  is untrusted: control characters are dropped, runs of spaces folded, and `who` capped at 40 characters and `why` at
  120. An unreadable or malformed line still counts as live, shown as "no reason given".
- The lock is per open file, so GilaMonster's own second fd on the file sees its own hold as busy. Each server knows
  when it holds the lock itself (a pause it started, or its own stop), and never waits on itself.

## Copies: backups, Lab copies, plugin checks

Before a copy starts on a running server, it waits for its turn:

1. A live hold marker: wait, showing who and why.
2. GilaMonster's own pause already running on this server: join it, as before (K923). It already holds the lock.
3. Otherwise take the lock as `copy GilaMonster <pid>`. Busy: wait, showing what `.who` says.

It checks every second (injectable). The page shows a banner, "Waiting to start a backup" (or a Lab copy, or a plugin
check), with what it's waiting for and a **Cancel** button. The wait can be cancelled there, by Quit (the same signal
that stops clone copies), or by the server stopping. A cancelled backup says "The backup was called off while it waited
for another backup tool. Nothing was copied." A cancelled automatic backup logs that, is tried again in an hour if it's
still due, and raises no issue: someone chose it. It runs on its own task: the 5-second ticker now starts automatic
backups without awaiting them, so restarts, warnings and the player counts keep running during a wait.

The banner gives a clock time and names the tool: "GilaMonster starts the backup as soon as PlayBackup finishes, and
skips it at 3:42 PM if PlayBackup is still copying then." Cancel is read by VoiceOver as "Cancel the backup".

After 20 minutes (injectable) the copy is skipped. A backup throws "Another backup tool was still copying after 20
minutes, so this backup was skipped.", logs a warning, records an event and raises its own issue
(`wrapper:backup-lock-wait`) with its own steps. A failed automatic backup is tried again after an hour if it's still
due (`backupRetryAfter`, kept in memory). A manual one isn't retried. So the issue says exactly that, and never "the next
scheduled backup will try again". A Lab copy or plugin check says to try again later.
When a live hold marker kept it waiting, the skip and the issue name the marker's file (`.save-pause.hold.<pid>`) and
its program number, and the issue's steps say: "If <tool> has quit, its request was left behind. Remove <file> from the
server folder, and copies can start again." The program number may belong to another program by then. A copy waiting
on such a request says it starts "as soon as <tool> allows it".

Only a backup started with `backupNow` is refused while a stop of the same server waits. Lab copies and plugin checks
aren't refused: they wait on the lock like any copy, and the stop goes first once the other tool lets go.

The lock is taken in the group's start, before `save-off`, and the group keeps it until the group ends:

- save-on confirmed (`enabled` or `alreadyOn`): released.
- `leftOff` (saving was already off): released. Nothing more happens to saving.
- the server isn't running any more: released.
- save-on not confirmed after two tries: **kept**. Saving may still be off, and letting the other tool start now would
  make it read "already off" and leave it off too. GilaMonster sends save-on again every 30 seconds while it holds it,
  as the other tool does. It lets go when the server confirms saving is on (to this or anyone's save-on, or the
  autosave RPC line), when the server stops, after 10 minutes of tries (the same as the pause limit, so a server that
  answers in words GilaMonster doesn't know can't block the other tool for ever), or when GilaMonster's next own copy
  takes it over. Each release says so in the log.

The lock file can't be opened, isn't an ordinary file, or `flock` fails for another reason (a link, a FIFO or a folder
in its place, a read-only folder, no permission): the backup is skipped with that reason in plain words (a link is in
its place, GilaMonster isn't allowed to, the disk is read-only; anything else gives macOS's error number), and an issue
titled "A copy was skipped: GilaMonster couldn't check for another backup tool", since GilaMonster can't tell whether the other tool
is copying. Same for a Lab copy or plugin check.

## Already off (part 1)

When the group found saving already off, the backup record gets the warning "Saving was already off when this backup
began. GilaMonster didn't turn it off and left it as it was. GilaMonster can't tell whether something turned saving
back on while the worlds were copied, so they may not match each other exactly." The log line is "Saving was already
off, so GilaMonster left it off while N world folders and M files were copied, in S s." The issue reads "(typed
save-off, a plugin, or another backup tool)".

On the path with no clone, the reply from ending the pause is kept. When it's `alreadyOn`, the record's sidecar is
rewritten with a note that saving was turned back on during the copy, the way pinning rewrites it. The server's
"Update autosave from false to true" line (autosave turned on over the management connection) also clears a stale
Saving is off issue.

## Stops

Every stop of a server GilaMonster started goes through `stop(by:)`, and a left-over server through
`stopExternalServer`. Both check the lock first:

- Free: GilaMonster takes it as `stop GilaMonster <pid>` and stops at once. It holds it until the Java process exits,
  then lets go. A crash or a forced shutdown of the Mac can't be held off: the process is gone before anything can ask.
- Held by GilaMonster's own pause on this server: the stop goes ahead, as before. The pause sees the server stopping and
  ends.
- `stop` by a live pid: someone else is already stopping it, so it goes straight ahead.
- `copy` (or anything not trusted as `stop`): the stop waits, rechecking every second, and the server keeps running.
  The page shows a banner, "Waiting to stop until <who> finishes copying", saying what it's waiting for and, when the
  wait has a limit, the clock time it goes ahead. **Don't Stop** is the main button, since it changes nothing, with
  **Stop Anyway** under it. Don't Stop isn't offered for a quit, a Mac shutdown or a signal, where nobody would
  be left to stop the server. While a stop waits, a new backup is refused with a line saying so.
- The lock can't be opened, isn't an ordinary file, or `flock` fails otherwise: the stop goes ahead, with a warning in
  the log and the stop file ("Stopped without checking for another backup tool's copy"). Blocking every
  stop on a broken lock file would be worse than the copy it guards.

VoiceOver hears how a wait ends: "Stopping <server> now" when the copy finished or Stop Anyway was chosen, "<tool> was
still copying at <time>, so <server> is stopping now. That copy may be cut short." at a time limit, that the server
stopped by itself, or that the stop was called off. A later ask with a shorter limit (a quit while a person's stop
waits) is said too, with the new clock time. While GilaMonster quits, a small panel says what the quit waits for, with
**Stop Anyway and Quit**, which has the focus when it opens so Space presses it, and answers Command-Delete (Return never does). Its timer runs in
the common run-loop modes, since a quit answered with `.terminateLater` runs the loop in the modal-panel mode, and
`stopAll` looks again in its own wait. A wait that starts while the panel is up is said aloud.

The stop deadlines (2 minutes, then Java asked to shut down, then 45 seconds and a kill) start only once `stop` is sent.
The stop file (K798) records the ask when it's sent, with a note saying how long it waited, or that it went ahead at
its time limit, or that someone chose Stop Anyway.

Time limits, after which the stop goes ahead, logs it and records an event:

| What asked | Limit | Why |
| --- | --- | --- |
| A person: toolbar, Overview, Server menu, menu bar, keyboard | none | They see the banner and choose. |
| A session tool | 10 minutes | Nobody may be watching. The caller is told it's waiting, what for, and the limit. |
| GilaMonster itself: scheduled restarts, planned restarts, applying changes, rollbacks, renames | 10 minutes | Not urgent, and a copy usually finishes well inside it. `stopAndWait` counts its 3 minutes from the send. |
| Quit after the K728 question, or Quit during a backup (D215) | 2 minutes | The owner already chose to quit; the app shouldn't hang on. |
| Shutdown, restart or log out | 30 seconds | macOS waits for the app's answer but the person expects the Mac to go off. 30 s plus a normal save fits inside the 3 minutes `stopAll` already allows. |
| A signal (SIGTERM, SIGINT, SIGHUP) | 10 seconds | launchd kills a job about 20 s after SIGTERM, and the save needs the rest. |
| Lab, drill and trial copies | 10 minutes | Their folders are GilaMonster's own, so nothing else should hold their lock. Their own callers force-stop after their own waits, as before. |

When a wait ends, VoiceOver is told: "Stopping <server> now.", "<server> stopped by itself, so there's nothing left to
wait for." or "The stop was called off. <server> keeps running." The announcement comes from the server's controller
through the app, so it's said with the main window closed too.

While GilaMonster quits and any stop waits, a small panel, "Quitting when the other backup tool finishes copying", says
which servers it's waiting for and the latest time, with Stop Anyway. It shows even with the main window closed, and
goes away when nothing waits.

A left-over server that's still running after its SIGTERM wait keeps the stop's hold until its Java process exits, the
same as a server GilaMonster started. A quit or signal that shortens a left-over server's wait is what its stop file
names.

At quit, a Lab server that's busy (a check or upgrade running on it) is force-stopped, as before, so it isn't held.
Trial and drill copies are stopped with their 10-minute limit, and `stopAll` doesn't wait for them: their folders are
GilaMonster's own, so nothing else should hold their lock, and `DrillCopies.endAll()` ends drills at the end.

A second Stop while waiting doesn't start another wait: it logs once that the stop is already waiting and points to
Stop Anyway. A stop from a source with a shorter limit (Quit during a person's wait) shortens it. Force Stop is never
held. When a copy holds the lock, Force Stop says in the log and the stop file that it cut another tool's copy short.
A restart asked while waiting restarts after the stop, as before. **Don't Stop** cancels the wait and any restart. An
action waiting in `stopAndWait` (a rollback, say) is told at once: "The stop was called off, so nothing was changed."
A session tool's stop or restart reply carries `waiting` (in words), `waitingFor` and, when there's a limit,
`goesAheadAt` (ISO 8601).

A typed `stop` in the Console isn't held: it's the person's own command. The log warns when another tool's copy holds
the lock.

Every path and where it lands:

| Path | Lands in |
| --- | --- |
| Toolbar Stop and Restart, Overview Stop and Restart, Server menu Stop and Restart, menu bar Stop | `stop(by:)`, no limit |
| Changes page Restart Now | `restart` then `stop(by:)`, no limit |
| Session tool stop and restart | `stop(by:)`, 10 minutes, the reply says whether it's waiting |
| Scheduled restarts and planned restarts (`tickRestart`), applying pending changes | `stop(by: .app)`, 10 minutes |
| Rollback, shelved upgrade, rename and merge (`stopAndWait`) | `stop(by: .app)`, 10 minutes, then 3 minutes for the stop itself |
| Quit (K728), Quit during a backup (D215), `applicationShouldTerminate`, the quit Apple event, signals | `stopAll`, which calls `stop(by:)` with the quit or Mac or signal source, and `stopExternalServer` for left-over servers |
| `stopExternalServer` (Stop It on a left-over server, and at quit) | its own wait with the same rules, before SIGTERM |
| GilaMonster's own backup or Lab copy running | goes ahead: GilaMonster holds the lock itself |
| Lab servers, restore drills, trial copies | `stop(by: .lab or .app)`, their own folders |
| Force Stop | never held; warns when it cuts a copy short |
| Crash, and the auto-restart after it | nothing to hold. A start isn't a copy or a stop. |

## Not covered

- A crash or a forced power-off can't be held.
- The other tool's side of these rules isn't checked here, only its formats (using zsh `zsystem flock` as a stand-in
  holder in the checks).
- A Mac app quitting by being force-quit leaves the lock to the kernel, which drops it with the process.
