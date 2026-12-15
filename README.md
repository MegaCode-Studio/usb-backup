# USB Backup

A small Mac app that keeps dated copies of chosen folders on a USB disk,
automatically, every day the disk is plugged in.

## What a copy is

Each day the disk is plugged in, the app saves a dated folder on the disk:

```
Backups/2026-12-14/Documents/...
Backups/2026-12-15/Documents/...
```

Older dated folders are never changed. When the disk already holds the number
of copies you asked for (3 by default, adjustable in the app), the oldest one
is deleted before the new one is saved. Plugging the disk in a second time on
the same day just refreshes that day's copy.

To get an old file back, plug the disk in and either use the **Restore this
copy…** button in the app or open the disk in Finder and copy the file out of
the dated folder. There is also a `READ ME - how to restore.txt` on the disk.

While a copy is running the app shows a progress bar (percent, bytes copied of
total), and it always shows a bar for how much of the disk is used and how much
is free (with a red warning if less than 10% is left).

## Where things live

| Thing | Where |
|---|---|
| Settings | `~/Library/Application Support/USBBackup/config.json` |
| Log | `~/Library/Logs/USBBackup.log` |
| Copies on the disk | `Backups/<date>/<folder name>/` |
| Marker file on the disk | `.usbbackup-target` (hidden; press Cmd+Shift+. in Finder to see it) |

## Building it (GitHub Actions)

This repository builds itself on GitHub. Push to `main` (or click **Run
workflow** on the Actions tab) and two files appear in the run's **Artifacts**
section:

- `USBBackup-arm64.zip` for Apple Silicon Macs (M1/M2/M3/M4)
- `USBBackup-x86_64.zip` for Intel Macs

Download the right one, unzip, drag **USB Backup.app** into Applications, then
right-click it and choose **Open** the first time (macOS warns about an app
downloaded from the internet; that is expected because the app is not
notarised).

To build it yourself on the Mac instead:

```sh
bash scripts/make-app.sh "$(uname -m)"
# result: build/USB Backup.app
```

## How it works underneath

- `Sources/USBBackup/USBBackupApp.swift` – app entry point, window and menu bar
- `Sources/USBBackup/AppModel.swift` – settings, mount watching, running jobs, restore
- `Sources/USBBackup/Engine.swift` – disk helpers, marker file, dated copies, rsync, pruning
- `Sources/USBBackup/Views.swift` – the screens
- `scripts/make-app.sh` – turns the built program into a .app bundle.
  Builds with Swift Package Manager so no Xcode project file is needed.
- `.github/workflows/build.yml` – builds both architectures on GitHub, ad-hoc
  signs, zips, uploads as artifacts.

Each copy is made with macOS's built-in `/usr/bin/ditto --norsrc --noextattr`
from each chosen folder into `Backups/<date>/<folder name>`. (`/usr/bin/rsync`
is deliberately NOT used: on macOS 15 it is openrsync, which fails with
`mkstempat ... No such file or directory` on deep folder trees.) The dated
folder is created fresh per day, topped up on later runs that day, and pruned
so at most `copiesToKeep` dated folders remain. Restoring is `ditto` from the
dated folder into a folder you pick. The job only runs when the hidden marker
file on the disk matches the token stored in the settings, so a different
disk with the same name is never written to.

A same-day top-up merges: files are added or replaced, never removed. That is
what you want in a backup, but it does mean the exclude list in older versions
is no longer used (ditto has no exclude option), so `.DS_Store` and friends
get copied too - they are tiny.

If the copy fails with "Operation not permitted", give the app Full Disk
Access: System Settings > Privacy & Security > Full Disk Access > add
USB Backup.
