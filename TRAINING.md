# iPhone training files

## Which file to use

| File | Use | Data and limits |
|---|---|---|
| `.intervalbackup` | Private move to another iPhone | Protected library snapshot, up to 64 MiB. Requires the original passphrase. |
| `.json` | Share workouts and plans | Portable instructions up to 1 MB, including any names and notes you choose to share. |
| `.csv` | Spreadsheet analysis | One row per split. Import accepts the exact six columns below, up to 100,000 rows and 16 MB. |
| `.tcx` | Move a completed running activity | Running laps, duration, distance and supported track breaks. Import up to 16 MB. |

Use **Settings → Backup & restore** for private transfers. **Training files** creates public templates and imports all supported types. Any app receiving a JSON, CSV or TCX file can read it. Review the contents before sharing.

## Move to a new phone

1. Select **Create backup**. Use a unique passphrase of at least 12 characters. Store it separately. No account can recover it.
2. In Files, open **On My iPhone → Interval Run → Interval Run backups**. Copy the encrypted file to offline storage or AirDrop it directly to the new phone. Files inside the app can disappear when you remove the app. Avoid cloud storage for health data.
3. On the new phone, choose **Restore or import from file**. Open the backup, enter the passphrase and review the merge. Choose whether to use the backup’s schedule and preferences. You can keep both versions of conflicting workouts.
4. Merge, then review the result before leaving. **Undo merge** is available on this screen until another change occurs. **Undo change** in My plan separately restores the previous schedule.

Backups include custom workouts, trainer templates, the current goal, accepted schedule, last schedule snapshot, recent change labels, check-ins, recorded history and split summaries. Preferences include distance units, appearance, voice, tones and haptics. Watch settings stay independent. Simulated runs, permissions, connected accounts, routes, raw pulse and per-split energy samples stay out. Restored runs do not write to Apple Health or trigger automatic Strava uploads.

The first format uses the ASCII header `IRBACKUP1` and 16 random salt bytes, followed by the combined AES-256-GCM nonce, ciphertext and authentication tag. The header and salt are authenticated. The key uses PBKDF2-HMAC-SHA256 with 600,000 iterations and the UTF-8 passphrase. Decrypted content is the app’s versioned library representation. Use training JSON for interoperability.

## Share a coach’s plan

Open [saturday.json](Examples/saturday.json) with Interval Run. It schedules an 18-minute session on the first two Saturdays. Each runner chooses a starting week and whether to add these runs to their calendar.

For one workout use `"kind": "workout"`, include one workout and omit `schedule`. A plan can reference up to 100 workouts and 364 distinct days over 52 weeks. Monday is 1. Each repeat has `steps` and `finalRecovery`. Each step has one stage and exactly one of `seconds`, `metres` or `"manual": true`. Optional targets use `paceSecondsPerKm` and `heartBpm`. Optional plan metadata includes `author`, `notes`, `audience` and `equipment`. Attribution is self-declared.

Saving a copy keeps the original schedule. Scheduling pins separate sessions and checks for conflicts. Matching sessions retain a common workout identity for comparisons. Public files use only file-local workout references.

## Activity data

Split CSV header is `start_utc,lap,stage,seconds,metres,completed`. Use the exported UTC timestamp with milliseconds, consecutive lap numbers starting at 1 and `true` or `false`. CSV omits pauses, targets, pulse and routes.

TCX import needs a running activity, start time and lap totals. Active and resting laps become hard and easy. Track breaks can preserve pauses. TCX cannot recover the full original training structure. Import ignores location, heart readings and calories. Use an encrypted backup to preserve richer history.

## Planning through race day

Add a race date to preview the schedule from your first run through race day. In **My plan → Full plan**, open any week to see training and rest days. Tap a run to edit it. The race date stays reserved. With a first run still to record, later sessions are estimates until you check in. With no race date, review one week at a time.

Tap the bell to choose a run time, a reminder at the start or 15 or 30 minutes before, and backup days. Allow iPhone notifications when prompted. The phone queues up to 48 upcoming reminders and refreshes the queue as your schedule changes. Backups retain your routine. Notification permission stays local to each iPhone.

Automatic adjustments start enabled. Tap **I missed it** or reopen the app after a missed day. The planner can move other upcoming runs that week to keep a rest day between sessions. It uses only your usual and backup days, leaves trainer workouts alone and skips a run if it cannot fit. Turn off automatic adjustments to handle missed days yourself.

Tap the outlook to see the evidence behind it. The app compares recent attendance and the longest comfortable distance you recorded each week. A dated goal also compares the recent trend with the distance still to cover by race day. This estimate can't predict a finish time or your chances of finishing. Check in after distance-tracked runs in at least two different weeks to start a trend.

## Optional advice

Choose **Analyze a run**, **Adjust a workout**, **Rework my plan** or **Revisit my goal**. Edit the question and choose what to share. You can include measured pace and choose seven days, fifteen days, a calendar month or custom dates. Check **See full question** for the exact text. Your plans work offline without a ChatGPT account.

Tap **Copy & open ChatGPT**. The local clipboard copy expires after ten minutes. Paste the question into ChatGPT and send it there if you choose. Copy the whole answer, including the reference line, and paste it back into Interval Run. You can also open a plain text reply. Follow-up questions can include the previous answer. Check that answer for details you want to remove before sharing again.

Run analysis leaves your schedule alone. For one workout or the remaining weeks, review proposed reductions to eligible easy runs before applying them. The app checks the reference, dates, time limits and walk breaks. Changing a goal takes a separate confirmation. If the plan, history, day or time zone changes, refresh the question before trying again.
