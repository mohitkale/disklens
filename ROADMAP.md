# DiskLens roadmap

DiskLens aims to be **one trustworthy utility instead of five apps**. It cleans, protects, creates and converts, and it always follows the same rules: on-device only, explain before acting, confirm before changing anything, undo wherever possible.

Have an idea or want something sooner? [Open an issue](https://github.com/mohitkale/disklens/issues/new/choose), or 👍 an existing one. The most-wanted items move up.

## Done

- **3.0**, a big one:
  - **Quick access**: a launcher that works from any app, drop any file to see what suits it, Apple Shortcuts actions, more Finder services, a jobs list, Keep Awake, bigger pages
  - Recorder: pause and resume, see yourself, click rings and shortcuts, sound test and silence warnings, disk space checks. Edit a video: trim, fit a size limit, GIF, subtitles on the Mac only, cleaner sound. Saving a video no longer leaves a hidden second copy.
  - **Share Safely** (what a file gives away, with one button to fix it; cover faces and text for good; mark up pictures; copy text off the screen) and more **PDF Tools**: arrange pages, sign and fill in, passwords, page numbers, watermark, pictures to PDF and back.
  - **Find & Organise**: find files by what you remember, rename many at once, names suggested from what's inside (fixed rules, shown to you), sort loose files into folders, see where files came from, and every screenshot in one place. All previewed and undoable.
  - **Full Checkup** ("Is my Mac OK?" answered in one sentence, then each check in plain words), battery health, health over time, what's slowing your Mac, a backup reminder, a checkup PDF without names or serial numbers, and optional Quick Scans on a schedule that never clean by themselves.
  - **Undo from History** (files go back where they were, with a reason when they can't), **bring files back from an archive** (every file checked, nothing overwritten), **Trust Check** (who made each app, whether Apple checked it, where you downloaded it; all read offline), and startup items whose app is gone.
  - **Screen Recorder** (screen, window or part of the screen; camera overlay; computer audio and microphone; rename and bulk Trash) and a **Homebrew** install.
- **1.0**: full scan, Quick Scan / Quick Clean, Safe / Review first / Leave alone, dependency details for every item, the review sheet with safety checks, Explore with Spotlight search, History with trends, a universal app.
- **1.2**: **Media Studio**: events → video (title, zoom-and-pan, crossfades, music, free up space afterwards), collages, and converting and resizing photos and videos (formats, sizes, target file size, GIF).
- **1.5**: **Health** (drive health from the SSD's own report, "System Data" explained, archive to an external drive with verified copies, watched folders), big files untouched for a year, Messages attachments, a weekly summary notification.
- **1.4**: **Shrink** (biggest files with estimated savings, checked smaller copies), **PDF Tools** (compress with an honest "already compact", merge, split, make searchable, real redaction), videos to a **size limit**, **Cut Out** (remove background), **Downloads tidy-up**, iCloud Drive **Remove Download**, **Time Machine local snapshots**.
- **1.3**: **Apps** (uninstaller with leftovers, leftovers of removed apps, startup items, browser extensions), **sensitive screenshots**, Office files cleaned in place, **similar and blurry photos**, **Enhance** with a before/after slider, clip **trim and reorder**, **built-in music**, the **menu bar** extra, **low-space notifications**, open at login, the Finder service **Make Private Copy**, and a "what grew since your last scan" insight.
- **1.1**: **Privacy Shield** (what files reveal: GPS location, device and serial numbers, names; places your files point to; lossless removal with originals in the Trash) and **Duplicates** (content-based, detects APFS clones, suggests the copy to keep).

## Next

### Clean
- [x] **App uninstaller**: remove an app together with its leftover settings, caches and containers, showing each item's size and why it belongs to the app (1.3)
- [x] Scheduled reminders when free space runs low, and a menu-bar mini view (1.3)
- [x] A "what grew this month" report (1.3)

### Protect
- [x] **Finder Quick Action "Share without location"**: right-click → shares a stripped copy (1.3)
- [x] Office documents: remove author, company and editor names in place (reported only today) (1.3)
- [x] Sensitive screenshot finder: on-device text recognition flags card numbers, passwords, OTPs, IDs and QR codes (1.3)
- [x] A read-only list of background helpers, login items and browser extensions, with what each one is (1.3)

### Media (shared with the iPhone app)
- [x] Similar photos (not just identical), blurry photos and burst cleanup in folders and the Photos library (1.3)
- [x] Converter and resizer, event videos and collages (1.2)
- [x] Video trimming and reordering before building an event video (1.3)
- [x] Bundled royalty-free music tracks (1.3)
- [x] Batch photo enhancement (exposure, colour, noise), with a before/after slider (1.3)

### What's next
- [x] A launcher with a shortcut that works in every app, and drop any file to see what DiskLens can do with it (3.0)
- [x] Actions for Apple Shortcuts, and more Finder services (3.0)
- [x] A list of jobs, Keep Awake, and what's stopping your Mac from sleeping (3.0)
- [x] Keyboard, VoiceOver and larger pages (3.0)

Everything planned in [docs/MILESTONES.md](docs/MILESTONES.md) is built. Only signing with a Developer ID is left, and it's optional.

## Sibling apps (separate repos)

| Platform | What it is |
|---|---|
| **iPhone** | Photo, video and privacy utility: duplicates and clutter cleanup, Privacy Audit and Safe Share, event videos, converter, enhancement. iOS doesn't let apps scan the phone's storage, so it works with your photo library and the files you pick. |
| **Android** | The iPhone app's sibling, plus shared-storage file cleanup (Downloads, APKs, chat media) and a per-app storage view. |
| **Windows** | A full disk cleaner like DiskLens: temp and update caches, browsers, developer tools, WSL/Docker disks, Recycle Bin only, Restart Manager checks before acting. |

## Never

RAM "boosters", "battery doctors", registry cleaners, fake antivirus scans, accounts, ads, telemetry or anything that sends your data anywhere.
