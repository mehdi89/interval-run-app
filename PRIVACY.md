# Where your run data goes

Interval Run has no account system, hosted run database, advertising or analytics SDK.

## Android

- Your workouts, run summaries, interval splits, pace samples, preferences and distance goal are kept in app storage. The app also keeps a local checkpoint during a run.
- Precise location is optional for timed workouts. While GPS is active the app uses position fixes to calculate movement. It stores time and distance samples, discarding the coordinates.
- An ongoing workout uses a foreground service for timing and cues, including while the screen is locked. Notifications can show the current stage. Speech uses your Android text-to-speech engine. Its voice availability and network behavior depend on your system settings.
- The Android app requests no internet permission. A file picker, share destination or external voice engine may use other services. Choose local storage for sensitive files.
- **Create backup** writes readable JSON with your personal history, goals, preferences and custom workouts. Keep it private. **Share workout** sends workout instructions including the name you chose. Check names before sharing.
- Uninstalling removes local app data. Copies you exported or sent elsewhere must be managed separately.

## iPhone and Apple Watch

Your library is stored on device. Paired devices can exchange workouts and records. If authorized, Apple Health can record workouts and supply measurements. The iPhone app offers optional activity upload to Strava. Review the destination before connecting. You can also choose to copy a training summary to a separate AI service. No chat account is needed for local training.

Keep encrypted iPhone backups and their passphrases separate. Activity exports and shareable plans are readable by their recipients. [Read about Apple file formats](TRAINING.md).

## Support

GitHub issues are public. Share only the minimum needed to reproduce a bug. Never attach a backup, route, private key or full health history. For a sensitive vulnerability use GitHub’s private reporting option if enabled. Otherwise request a private contact in an issue without disclosing details.
