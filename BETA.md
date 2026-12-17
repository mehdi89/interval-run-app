# Join the Interval Run beta

## iPhone and Apple Watch

**TestFlight enrollment is by invitation.** [Request an invitation by email](mailto:hasanmehdi89@gmail.com?subject=Interval%20Run%20TestFlight%20invite). Keep your email address out of public issues. If you already have Interval Run, open **TestFlight → Interval Run → Update**.

1. On an **iPhone with iOS 26 or later**, install Apple's free [TestFlight app](https://apps.apple.com/app/testflight/id899247664).
2. Open the invitation email on that iPhone. Tap **View in TestFlight**. Check that the app is **Interval Run**, then tap **Accept → Install**.
3. Open **Interval Run**. Set a goal or skip setup. In **Workouts**, choose **The 30/30 → Start run**. Listen for the change from hard to easy at 30 seconds. Pause, resume, finish and open **History**. Allow location for outdoor pace. A brief test may show no pace yet.
4. Apple Watch is optional. On a paired watch with **watchOS 11 or later**, open the iPhone **Watch** app and install Interval Run under **Available Apps** if needed. Open both apps once while paired. Start each workout on one device.

**Feedback and updates.** Open **TestFlight → Interval Run → Send Beta Feedback**. Include the build, device and steps. Omit routes, health details and backups. Turn on **Automatic Updates** in TestFlight or tap **Update** when a build appears. Builds expire after 90 days at most. A full or closed beta needs a new opening. A code prompt means you need the actual invitation. [Apple's TestFlight guide](https://testflight.apple.com/) explains invitations, updates and leaving a beta.

Before removing the app or switching builds, [make a private backup](TRAINING.md). Developers can also [build from source](CONTRIBUTING.md). The APK below runs on Android only.

### What to try in build 7

If you missed the starting run in a dated plan on build 6, reopen **My plan** after updating. The next available run becomes your starting run, even when no backup day fits.

1. Set a race date. In **My plan → Full plan**, open the last week and find race day.
2. Tap the bell. Choose a reminder time and backup days, then save and allow notifications. Tap **I missed it** on a run due today. Check the updated dates, then try **Undo**.
3. Check in after a comfortable GPS run. Open the outlook to see the measurements behind it. Distance trends need check-ins from two different weeks.
4. Try **Ask ChatGPT** on a finished run. Inspect the question before copying it. Sharing is optional. Paste a complete reply back to review it and ask a follow-up.

![A sample missed run moves to Wednesday and leaves Thursday free for rest.](images/reschedule.png)

## Android

**[Download Android 1.0.1 beta 2 (APK)](https://github.com/mehdi89/interval-run-app/releases/download/android-v1.0.1-beta.2/Interval-Run-1.0.1-beta.2.apk)** · Android 8.0 or later · Free without an invitation or account. GitHub updates are manual.

Already using the first GitHub beta? Save a backup in **Workouts → Training files → Create backup**, then install this APK over the existing app. Tap **Update** when prompted. Keep the original installed so your history, custom workouts and preferences stay in place.

### Install the GitHub beta

1. Open this page in your phone’s browser. Follow the download link above or pick **Interval-Run-1.0.1-beta.2.apk** under **Assets** on [the release page](https://github.com/mehdi89/interval-run-app/releases/tag/android-v1.0.1-beta.2). The ZIP and tar.gz archives contain source code.
2. Open the APK in Downloads. If prompted, allow installation from the browser or file manager you used, then tap **Install**. You can switch that permission off again afterwards. If your device blocks installation, leave its protections on.
3. Open **Interval Run**. Scroll to **Presets → The 30/30 → Start run**. Precise location enables GPS pace and distance. For a timer-only test, decline location and select **Start timer**. Notifications let you return to the active run.

Only install from this repository. The release includes SHA-256 checksums and a signing certificate fingerprint. A mismatch means stop. Never uninstall to get around an update failure. Removing the app can erase your local history.

### New in Android beta 2

Open **History** and switch between **7 days**, **4 weeks** and **12 months**. Under **Pace by effort**, hard runs, easy jogs and walks each show how many completed intervals had usable readings. Try Strong Kilometers to see walking recoveries. A timer-only session adds active time without inventing a pace.

Complete **The Pyramid** with GPS, then open it in **History**. Compare the first and last one-minute efforts, then scroll to **Matching hard efforts** for the two-minute pair. Each comparison needs readings at both ends.

### What to test in two minutes

| Try | Look for |
|---|---|
| Start **The 30/30** | The first 30 seconds are hard, then the cue changes to an easy jog. |
| Pause, wait, resume | The paused seconds stay out of active time. |
| Turn the screen off for one interval | Check the cue timing and reopen the run from its notification. |
| Pause → Finish → Finish & save | Open **History** and find the saved effort. A short test can have no pace yet. |
| Optional outdoor test | With precise GPS, watch the live pace and scroll for more charts. Compare two completed sessions of the same workout. |

**Updates and backup** — In **Workouts → Training files → Create backup**, save the file somewhere private outside the app before updating. Android backup JSON is unencrypted. To restore, choose **Import from files** and review the proposed merge and settings. Download newer APKs from [Releases](https://github.com/mehdi89/interval-run-app/releases) and install over the existing app.

**[Send beta feedback](https://github.com/mehdi89/interval-run-app/issues/new?template=beta.yml)** with phone model, Android version, beta version, what you did and what happened. GitHub issues are public. Please leave out your location, health data, backup files, tokens and identifying details. A GitHub account is needed to file an issue.

For installation help, see [Support](SUPPORT.md).
