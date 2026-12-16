# Interval Run

![Interval Run on iPhone. A 42.2 km goal with today’s easy run and eight weeks of training through race day.](images/hero.png)

**[iPhone & Watch beta](BETA.md#iphone-and-apple-watch)** · **[Android beta](BETA.md#android)** · [Watch the demo](https://github.com/mehdi89/interval-run-app/releases/download/android-v0.1.0-beta.1/facebook.mp4) · [Get help](SUPPORT.md)

Interval Run calls out when to run hard and when to recover. Follow your pace live, compare your first and last efforts, and see how you’re improving each time you repeat a workout. Free and open source. Training and reports work offline without an account.

## New on iPhone · TestFlight 1.0.0 (7)

Pick a distance, a date and the days you can run. **My plan → Full plan** shows every week through race day. Tap a session to change it. Leave the date open if you prefer to plan a week at a time.

Missed a run? Tap **I missed it** or reopen the app after a missed day. Interval Run looks for space that week on your usual days and any backup days you chose. It keeps a rest day between runs and skips a session if it won’t fit. You can undo the move. Your race date stays put.

If you miss your very first run and there’s no room to move it, the next run on your race calendar becomes your starting run. Reopen a plan from build 6 to pick up where you left off.

![Example week. Tuesday’s 30 minutes move to Wednesday and Thursday’s 30 minutes to Friday. Sunday stays at 40 minutes, for 100 minutes in total.](images/reschedule.png)

Tap the bell in **My plan** to set reminders and backup days. After you finish a run, check in from **History**. Tap **Race outlook** (or **Goal outlook** without a date) to see attendance and comfortable distance trends. Moving a run earns no credit until you complete it.

### A second opinion, if you want one

Open a finished run or **My plan → Ask ChatGPT**. Analyze splits, shorten an easy workout, adjust the remaining weeks or reconsider a goal. Review the question, paste it into ChatGPT, then bring the whole reply back. You choose which changes to accept. Changing a goal takes a separate confirmation.

![The optional Ask ChatGPT screen and a sample change from running without stopping to finishing comfortably. The marathon distance and date stay fixed.](images/coach.png)

[Try the new features](BETA.md#what-to-try-in-build-7) · [How planning and sharing work](TRAINING.md#planning-through-race-day)

## Try a 13-minute pyramid

Choose **The Pyramid**. Run hard for 1, 2, 3, 2 and 1 minute, with easy jogging between efforts. Lime marks hard runs. Blue marks recovery. At the finish, compare the opening and closing minutes. Did you have enough left for a faster finish?

| During your run | After your run |
|:---:|:---:|
| ![Android interval timer showing the current effort](images/carousel-02.png) | ![Android interval report comparing hard efforts with recovery jogs](images/carousel-04.png) |

[Workout setup](images/carousel-01.png) · [Live charts](images/carousel-03.png) · [Training history](images/carousel-05.png)

Screens use sample runs. Your pace appears once enough distance has been measured.

## Choose your platform

**[iPhone · iOS 26+](BETA.md#iphone-and-apple-watch)** includes race plans, reminders, optional ChatGPT reviews, live charts, reports, Apple Health, optional Strava export and encrypted backups.

**[Apple Watch · watchOS 11+](BETA.md#iphone-and-apple-watch)** runs workouts independently, gives wrist cues and syncs with iPhone.

**[Android phones · 8.0+](BETA.md#android)** support GPS, voice cues, custom intervals, live charts, distance goals, reports, workout trends and local JSON backup. Race planning and ChatGPT reviews are currently iPhone features.

## Workouts and sharing

Start with Norwegian 4×4, Hill Repeats, The 30/30, Strong Kilometers, Fartlek or The Pyramid. Change the unit in Settings if you prefer miles. Your workout library and training history live on your device.

- **For runners** — [try a sample plan](Examples/saturday.json). Download the JSON file, open **Training files** and review it before importing. Android adds the workouts to your library. iPhone also supports the schedule.
- **For coaches** — share a workout from its setup screen. Workout files contain the intervals and names you choose. Review them before sharing. Keep full backups private.
- **For developers** — [build and test](CONTRIBUTING.md) the Kotlin and Jetpack Compose app in `Android/` or the SwiftUI apps in `Phone/` and `Watch/`. Read the [iPhone file formats](TRAINING.md).

[Privacy and data](PRIVACY.md) · [Beta guide](BETA.md) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE) · [Third-party notices](NOTICE.md)
