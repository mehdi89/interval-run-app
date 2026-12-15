# Build and contribute

To use Interval Run without a development toolchain, [check beta access for your device](BETA.md). For code changes, fork the repo and create a short-lived branch. Keep examples synthetic and use local builds for development.

## Android

Open `Android/` in Android Studio or use a terminal with JDK 17, Android SDK platform 36 and the SDK path set in `ANDROID_HOME`. From the repository root run

```sh
cd Android
./gradlew testDebugUnitTest lintDebug assembleDebug
./gradlew installDebug
```

On Windows use `gradlew.bat`. The debug application has an independent package name and data store. For a local release compile use `./gradlew assembleRelease`. This creates an unsigned APK. Build and sign your own distribution with your own identity. No signing secrets belong in this repository.

The Android app uses Kotlin and Jetpack Compose. The clock and distance logic are in `Engine.kt`. `RunService.kt` owns the active workout. `Session.kt` and `Library.kt` manage state. `Transfer.kt` reads and writes files. Debug examples are in `app/src/debug`.

## iPhone and Apple Watch

Use Xcode with iOS 26+ and watchOS 11+ SDKs. Install XcodeGen and run these commands from the repository root.

```sh
xcodegen generate
open IntervalRun.xcodeproj
```

Select the IntervalRun or RunWatch scheme and a compatible simulator. The project uses sample bundle identifiers. To run on devices set your own `RUN_BUNDLE_ID` in `project.yml`, regenerate and select your development team for both targets. Keep the companion bundle identifier aligned. Use your own unique redirect scheme for any Strava connection.

```sh
swift test --package-path RunCore -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
scripts/check.sh
```

The first command runs the platform-independent engine. The second also builds both Apple targets in Debug and Release and runs hosted and UI tests with a compatible iPhone simulator. Set `TEST_PHONE_ID` to select a simulator. The public targets use synthesized speech and generated tones. The Xcode project is generated from `project.yml`.

## Pull requests

- Describe the runner’s problem, the change and the smallest test that proves it. For interface changes include screenshots with demo data and check large text, screen-reader labels and light or dark contrast.
- Preserve all six presets. Keep timing separate from sensor quality. Test pause, missing GPS, repeated sessions and missing measurements. Pace uses summed active time divided by corresponding distance.
- Keep device data local. Never include real run files, account data, signing files or location trails in a contribution.
- Keep shared workout JSON compatible with [the sample](Examples/saturday.json). Test imports with malformed data as well as valid files.

Project code is [MIT licensed](LICENSE). Contributions are made under the same license.
