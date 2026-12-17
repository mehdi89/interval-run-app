# Interval Run

![Interval Run on Android. A live timer shows 2:14 left in a hard effort and a current pace of 4:28 per kilometre.](images/hero.png)

**[Download Android beta 2](https://github.com/mehdi89/interval-run-app/releases/download/android-v1.0.1-beta.2/Interval-Run-1.0.1-beta.2.apk)** · [Installation guide](BETA.md#android) · [Join iPhone & Watch testing](BETA.md#iphone-and-apple-watch) · [Watch a demo](https://github.com/mehdi89/interval-run-app/releases/download/android-v0.1.0-beta.1/facebook.mp4)

Interval Run tells you when to push, when to jog and how long you have left. Run with the screen locked and listen for cues, or follow your pace live. Your workouts and reports stay on your device. Free, open source and usable offline without an account.

## Did you finish stronger?

Try **The Pyramid**. Run hard for 1, 2, 3, 2 and 1 minute, with an easy jog half as long between efforts. In 13 minutes you’ll have two pairs of repeats to compare.

In the example below, the runner went from **5:36/km** in the first minute to **5:10/km** in the last. That’s 26 seconds per kilometre faster. The second two-minute effort was 8 seconds per kilometre slower than the first. Open the report to see both comparisons.

| [Compare repeats](images/android-repeats.png) | [Review four weeks](images/android-history.png) |
|:---:|:---:|
| ![Sample Pyramid report. Hard pace 5:32 per km, easy pace 7:20 per km. The final minute was 26 seconds per km faster than the first.](images/android-repeats.png) | ![Sample History showing 12 runs over four weeks. Hard pace 4:48 per km and easy pace 6:49 per km.](images/android-history.png) |

These Android screens use sample runs. Tap either image for a larger view.

## New in Android 1.0.1 beta 2

- **Run report** shows how your pace changed from the first completed hard interval to the last. When targets differ, it labels the overall change and compares matching repeats separately. A missing first or last reading leaves that comparison out.

- **History → Pace by effort** shows hard runs, easy jogs and walks separately over 7 days, 4 weeks or 12 months. Each pace uses total time divided by total distance for the measured efforts. Check the counts to see what contributed.

- **Timer only** still works without GPS. You’ll see elapsed time and completed intervals even when pace is unavailable.

[Android 8+ installation and updates](BETA.md#android) · [Release notes and checksums](https://github.com/mehdi89/interval-run-app/releases/tag/android-v1.0.1-beta.2) · [Send feedback](SUPPORT.md)

## Training on iPhone and Apple Watch

Choose a distance, a race date and the days you can run. **My plan → Full plan** shows every week through race day. Leave the date open to plan a week at a time.

Miss a day? Tap **I missed it**. The app looks for space on your usual days and any backup days you chose. It keeps a rest day between runs and skips a session if it won’t fit. You can undo a move. Your race date stays put.

![Sample iPhone plan moving Tuesday to Wednesday and Thursday to Friday while keeping Sunday’s run in place.](images/reschedule.png)

Use the bell in **My plan** to set reminders and backup days. After a comfortable run, check in from **History**. Open **Race outlook** to see attendance and distance trends. The Watch can guide a run on its own and sync it back to iPhone.

[TestFlight invitations for iOS 26+ and watchOS 11+](BETA.md#iphone-and-apple-watch) · [Explore the race plan](TRAINING.md#planning-through-race-day)

## Workouts and sharing

Start with Norwegian 4×4, Hill Repeats, The 30/30, Strong Kilometers, Fartlek or The Pyramid. Customize your intervals and choose kilometres or miles in Settings.

- [Try a sample plan](Examples/saturday.json). Download the JSON file, open **Training files** and review it before importing. Android adds the workouts to your library. iPhone also supports the schedule.

- Share a workout from its setup screen. Check the name and intervals first. Keep full backups private. Android backup files are unencrypted.

- [Build and test from source](CONTRIBUTING.md). Android uses Kotlin and Jetpack Compose. iPhone and Apple Watch use SwiftUI and a shared Swift engine.

[Privacy](PRIVACY.md) · [Beta guide](BETA.md) · [Get help](SUPPORT.md) · [MIT license](LICENSE) · [Third-party notices](NOTICE.md)
