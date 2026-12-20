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

After a successful backup the app ejects the disk (`diskutil eject`, retried up
to 4 times in case Spotlight is still reading it) so it is safe to unplug or
undock. Per-disk tick box "Eject the disk when the backup finishes" (on by
default). If the eject fails the app says so in the status bar and asks you to
eject by hand.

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
folder is created fresh each day (a second run on the same day replaces it).
Old copies are deleted BEFORE the new one starts, so peak space is
`copiesToKeep` copies, never `copiesToKeep + 1`. The run also refuses to start
unless the disk has room for the whole copy plus a little spare, and says so
(including the tip about the hidden Trash on the stick). Restoring is `ditto`
from the dated folder into a folder you pick. The job only runs when the
hidden marker file on the disk matches the token stored in the settings, so a
different disk with the same name is never written to.

Some USB sticks are formatted exFAT/FAT, which cannot store every file name a
Mac can (for example names containing `:`, `*`, `?`, `<`, `>`, `|`, `"`, `\`,
or names that end in a space or a dot, and links/aliases are not stored at
all). When that happens `ditto` reports `Invalid argument` for the file and
used to fail the whole folder. Since 0.13.0 the app recovers: after a failed
copy it finds the files that did not land on the disk and copies them again,
saving the awkward ones under a safe, adjusted name (for example a `:` becomes
`-`). It logs each one as `Copied "<name>" (... saved as "<new name>")` so you
can see exactly what was adjusted. Some files are also stored compressed on the Mac (the `com.apple.decmpfs`
attribute) - typically older text files restored from an old backup. `ditto`
cannot put those onto an exFAT stick and reports `Invalid argument`. The app
now detects that and copies the file's contents directly, so compressed text
files land on the stick as normal, readable files.

If a file still cannot be copied for another
reason, the app retries once and then lists the file in the log and marks the
backup incomplete.

The app also shows, per disk, how big the chosen folders are and what
`copiesToKeep` copies will need, with a red warning if that is more than the
disk holds.

If the copy fails with "Operation not permitted", give the app Full Disk
Access: System Settings > Privacy & Security > Full Disk Access > add
USB Backup.

## v0.14.0 - smaller backups, tidy log

- Folder copies now skip **regenerable junk** (`.cache`, `.npm`, `.local`,
  plus the older `.Trashes`, `.Spotlight-V100`, `.fseventsd`, `.DS_Store` and
  `._*` sidecar files). Caches and logs are not real data - they rebuild
  themselves - and they were what made the USB stick fill up and fail. The log
  says exactly what was skipped and how much space that saved.
- The **log can no longer grow forever**. Once `USBBackup.log` passes 512 KB it
  is moved to `USBBackup.log.old` and a fresh log starts. There is also a
  **Clear log** button next to "Show log file" on each disk's Activity tab -
  it moves the current log to `USBBackup.log.old` and starts fresh.
