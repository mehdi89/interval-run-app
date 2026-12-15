# Join the Interval Run beta

## iPhone and Apple Watch

**Public enrollment is not open yet.** You need an invitation from the developer. Installing TestFlight alone won't add Interval Run. When Apple approves an external build and the link is active, this section will carry the join button. Bookmark [this section](https://github.com/mehdi89/interval-run-app/blob/main/BETA.md#iphone-and-apple-watch) or choose **Watch → Custom → Releases** on GitHub for release announcements. Keep your Apple Account email private.

1. On an **iPhone with iOS 26 or later**, install Apple's free [TestFlight app](https://apps.apple.com/app/testflight/id899247664).
2. Open your invitation on that iPhone. For an email, tap **View in TestFlight**. For a public invite, open the link in Safari. Check the app name is **Interval Run**, then tap **Accept → Install**. Returning testers can tap **Update**.
3. Open **Interval Run**. Set a goal or skip setup. In **Workouts**, choose **The 30/30 → Start run**. Listen for the change from hard to easy at 30 seconds. Pause, resume, finish and open **History**. Allow location for outdoor pace. A brief test may show no pace yet.
4. Apple Watch is optional. On a paired watch with **watchOS 11 or later**, open the iPhone **Watch** app and install Interval Run under **Available Apps** if needed. Open both apps once while paired. Start each workout on one device.

**Feedback and updates.** Open **TestFlight → Interval Run → Send Beta Feedback**. Include the build, device and steps. Omit routes, health details and backups. Turn on **Automatic Updates** in TestFlight or tap **Update** when a build appears. Builds expire after 90 days at most. A full or closed beta needs a new opening. A code prompt means you need the actual invitation. [Apple's TestFlight guide](https://testflight.apple.com/) explains invitations, updates and leaving a beta.

Before removing the app or switching builds, [make a private backup](TRAINING.md). If you don't have an invite, developers can also [build from source](CONTRIBUTING.md). The APK below runs on Android only.

## Android

**Android phone running 8.0 or later?** [Download the signed Android beta](https://github.com/mehdi89/interval-run-app/releases/download/android-v0.1.0-beta.1/Interval-Run-0.1.0-beta.1.apk). No invite, account or payment. This beta is distributed directly on GitHub. It has no automatic updates.

### Install the GitHub beta

1. Open this page in your phone’s browser. Follow the download link above or pick **Interval-Run-0.1.0-beta.1.apk** under **Assets** on [the release page](https://github.com/mehdi89/interval-run-app/releases/tag/android-v0.1.0-beta.1). The ZIP and tar.gz archives contain source code.
2. Open the APK in Downloads. If prompted, allow installation from the browser or file manager you used, then tap **Install**. You can switch that permission off again afterwards. If your device blocks installation, leave its protections on.
3. Open **Interval Run**. Scroll to **Presets → The 30/30 → Start run**. Precise location enables GPS pace and distance. For a timer-only test, decline location and select **Start timer**. Notifications let you return to the active run.

Only install from this repository. The release includes SHA-256 checksums and a signing certificate fingerprint. A mismatch means stop. Never uninstall to get around an update failure. Removing the app can erase your local history.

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
