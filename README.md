# SnoreLab Importer

Import Android SnoreLab data on a Mac using either the ADB command below or
the sandboxed menu bar app. Both workflows keep originals and work locally.

## Android export and audio via ADB

Install Python 3.11+ and Android SDK Platform Tools with `adb` on your PATH.
Enable USB debugging, connect and unlock your phone, authorize your trusted
Mac and check `adb devices`. Use SnoreLab's English UI. Finish recording first.
Leave the phone awake and untouched while the command navigates the app.

Run from this checkout, choosing a private local folder outside Git:

```sh
python3 snorelab_adb.py "$HOME/Documents/SnoreLab"
```

Each invocation opens SnoreLab, navigates to Settings → Export Data, taps
Export Data and waits for both new CSVs in the app cache. It dismisses the
standard Android chooser with Back if present. It never picks a recipient.
This is a user-invoked companion. The menu bar app does not run it in the
background. Use only a trusted phone and disable debugging when finished.

- The default night is yesterday on the Mac. Use `--night YYYY-MM-DD` for
  another evening. Phone and Mac should use the same local calendar.
- Use `--serial SERIAL` to select one authorized device.
- Use `--wait-unlock 3600` to start with an authorized, locked phone after
  recording ends. Keep the command running and USB connected. The importer
  checks for one candidate audio folder and stages missing clips privately.
  It waits up to an hour for the phone to be awake with the lock screen
  dismissed, then opens SnoreLab automatically. Leave the phone untouched
  during export. The fresh CSV selects the session and the importer verifies
  the recording checksums again before publishing any clips.
- Ctrl-C cancels the wait. The default is immediate export. If the device
  does not expose its lock state, unlock it first and omit `--wait-unlock`.
- Use `--cached` to retry from the latest complete cached pair without UI.
  The cache may be cleared by Android. A normal run requires a fresh pair.
- Full CSV exports can contain previous nights and notes. Both files go in
  the chosen folder. Only the requested night's recordings are copied to
  `Audio/YYYY-MM-DD/`. Use an unshared folder with enough free space.
- The importer matches one distinct CSV start time from local noon through
  the following morning to a timestamped samples folder on internal storage
  or a removable volume. Multiple sessions or folders require manual review.
  A valid CSV pair stays available if the audio step fails.
- Clips must have HHMMSS.m4a names. Local SHA-256 checksums must match the
  phone before new clips are published. Repeating an import skips matching
  clips and fetches missing ones. A conflicting file stops the import.
- Tested with SnoreLab 2.34 on Android. UI changes, overlays, localized labels
  or storage restrictions may prevent import. If navigation fails, open
  SnoreLab Settings and retry. The command cannot unlock the device.

Run the offline companion tests with
`python3 -m unittest discover -s Tests -p 'test_*.py'`.
The full `make test` suite also needs the Mac build tools below.

## Menu bar app for Downloads

A small, unofficial macOS menu bar app that copies Android SnoreLab CSV exports from Downloads to a folder you choose. Originals stay in Downloads. No account or network connection is required.

### Build and run

Use macOS 13 or later with Swift 6 and the macOS SDK (Xcode Command Line Tools). Build on the Mac that will run the app.

```sh
make test
make build
open build/SnoreLabImporter.app
```

The default build uses local ad hoc signing. For a signing identity in your keychain, use `make build IDENTITY="Your signing identity"`. This project does not ship a notarized binary. Rebuilding can require reselecting your destination.

For regular use, copy the app to Applications before launching it. Click **Choose Destination…** and select a dedicated local import folder. Avoid granting access to an entire document library. If prompted, allow Downloads access. Reopen the app in Finder to see the full destination path and status. Use the moon and **SL** menu to check the latest scan, run **Import Now**, change or forget the destination, or enable **Launch at Login**. Login items may require approval in System Settings. Disable login at startup before removing the app.

### What gets copied

The app checks the top level of Downloads on launch, on wake, when you choose a destination and on **Import Now**. While running, it uses macOS Dispatch filesystem events to detect directory changes and writes to matching CSVs. It groups bursts of notifications after 0.5 seconds of quiet. There is no repeating timer. A recent write schedules a one-time check after the remaining settling period. Notifications received during a scan are queued for a follow-up.

Keep the app running for automatic imports. If the Downloads folder itself is removed and later recreated, click **Import Now** to reconnect. Each matching file uses a file descriptor while watched. If the system reports too many open files, move old exports out of Downloads and retry.

It recognizes the following English export formats by filename and quoted first line.

| Filename | CSV title |
| --- | --- |
| `Export Data-*.csv` | `SnoreLab Data Export` |
| `SnoreLab Remedies and Factors-*.csv` | `SnoreLab Remedies and Factors` |

Only regular UTF-8 files up to 32 MiB with at least four nonempty lines qualify. Files must be at least 15 seconds old and stable during the read. An interrupted transfer that already meets these checks could still be incomplete. Export to a temporary filename until transfer finishes when possible. Audio and other export layouts are outside the scope of this tool.

Matching names with identical contents are skipped. Changed contents get a short SHA-256 suffix. Different filenames are treated as separate exports. The app creates private copies (0600) without replacing existing files. It does not parse health metrics or delete the originals. Moving an imported file out of the destination while its original remains in Downloads causes another copy on the next scan.

### Permissions

App Sandbox allows read access to Downloads, including unrelated files. The importer filters filenames before opening candidates. A security-scoped bookmark stores access to the folder chosen through the system picker. The app requests no general Documents or network entitlement. **Forget Destination** clears the saved bookmark and pauses imports. The app does not control any sync service already running on your folders.

Tests use generated files in a temporary directory. They exercise copying and real filesystem notifications, including slow writes, batch arrival, atomic replacement, cancellation and idle behavior. The macOS permission dialogs and login items are outside the test harness.

### License

MIT. This independent project is not affiliated with SnoreLab.
