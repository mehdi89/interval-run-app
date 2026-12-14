# Interval Run

![Interval Run · Run. Recover. Repeat. A free interval coach for runners.](images/hero.png)

**[Download Android beta](https://github.com/mehdi89/interval-run-app/releases/download/android-v0.1.0-beta.1/Interval-Run-0.1.0-beta.1.apk)** · [How to join](BETA.md) · [Watch the demo](https://github.com/mehdi89/interval-run-app/releases/download/android-v0.1.0-beta.1/facebook.mp4) · [Report a problem](https://github.com/mehdi89/interval-run-app/issues/new?template=beta.yml)

Interval Run calls out when to run hard and when to recover. Keep an eye on pace as you run, then see whether you held it through your last repeat. Training and reports work offline. Free, open source and no account required.

## Try a 13-minute pyramid

Choose **The Pyramid**. Run hard for 1, 2, 3, 2 and 1 minute, with easy jogging between efforts. Lime marks hard runs. Blue marks recovery. At the finish, compare the opening and closing minutes. Did you have enough left for a faster finish?

| Choose a session | Run on cue | Adjust your pace | Follow progress |
|:---:|:---:|:---:|:---:|
| ![Workout setup](images/carousel-01.png) | ![Live interval timer](images/carousel-02.png) | ![Live performance charts](images/carousel-03.png) | ![Training history](images/carousel-05.png) |

[See a full interval report](images/carousel-04.png)

Screens use sample runs. Your pace appears once enough distance has been measured.

## Choose your platform

| Platform | Access | What's included |
|---|---|---|
| Android phones, 8.0+ | [Public beta APK](BETA.md) | GPS, voice cues, custom intervals, live charts, distance goals, run reports, workout trends and local JSON backup |
| iPhone, iOS 26+ | Source build or existing private TestFlight invitation | Live charts, detailed reports, adaptive planning, Apple Health, optional Strava export and encrypted backups |
| Apple Watch, watchOS 11+ | Build with the iPhone project | Standalone workouts, wrist cues and sync to iPhone |

Android beta runs on the phone. Wear OS, Apple Health, Strava, adaptive planning and heart-rate sensors are outside this Android release. There is no public TestFlight link.

## Workouts and sharing

Start with Norwegian 4×4, Hill Repeats, The 30/30, Strong Kilometers, Fartlek or The Pyramid. Change the unit in Settings if you prefer miles. Your workout library and training history live on your device.

- **For runners** — [try a sample plan](Examples/saturday.json). Download the JSON file, open **Training files** and review it before importing. Android adds the workouts to your library. iPhone also supports the schedule.
- **For coaches** — share a workout from its setup screen. Workout files contain the intervals and names you choose. Review them before sharing. Keep full backups private.
- **For developers** — [build and test](CONTRIBUTING.md) the Kotlin and Jetpack Compose app in `Android/` or the SwiftUI apps in `Phone/` and `Watch/`. Read the [iPhone file formats](TRAINING.md).

[Privacy and data](PRIVACY.md) · [Beta guide](BETA.md) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE) · [Third-party notices](NOTICE.md)
