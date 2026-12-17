<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="DiskLens icon">
</p>

<h1 align="center">DiskLens</h1>

<p align="center">
  <b>A free, open-source disk space analyzer and cleaner for macOS that explains before it cleans.</b><br>
  See what's filling your Mac, what depends on each item, and free up space safely: caches, Xcode simulators, Docker, node_modules, old SDKs and large files.<br>
  100% local · no AI · no network · no accounts.
</p>

<p align="center">
  <a href="https://github.com/mohitkale/disklens/actions/workflows/ci.yml"><img src="https://github.com/mohitkale/disklens/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-blue" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-brightgreen" alt="Universal">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-orange" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="MIT license"></a>
  <a href="https://github.com/mohitkale/disklens/releases/latest"><img src="https://img.shields.io/github/v/release/mohitkale/disklens?label=download" alt="Latest release"></a>
</p>

<p align="center">
  <a href="https://github.com/mohitkale/disklens/releases/latest"><b>⬇ Download the latest version</b></a> · <a href="#install">Install options</a> · <a href="#safety-model">How it stays safe</a>
</p>

<p align="center">
  <img src="docs/screenshots/overview.png" alt="DiskLens overview: used-space ring, storage bar by category, insights" width="900">
</p>

## Why DiskLens?

"System Data is 200 GB" doesn't tell you what to delete. Most cleaners either show a treemap and leave the decision to you, or delete things behind a single button. DiskLens does neither:

- **It explains every item.** It shows when the item was last used, which app or project uses it, how to get it back, and whether you can undo removing it. For example: *"iOS 17.5 simulator · last used 8 months ago · 2 simulators on it · Xcode last opened 2 days ago"*.
- **It sorts findings into Safe, Review first and Leave alone,** so you always know what can't break anything.
- **It never deletes directly.** Files move to the **Trash** (you empty it), and tool-owned data is cleaned with the tool's own command (`xcrun simctl`, `docker prune`, `brew cleanup`).
- **It checks before every cleanup,** right before acting, that the owning app isn't running and no process has the files open. Versions your projects pin (Android NDK and build-tools, for example) are kept.
- **It's built for developers' Macs,** but works on any Mac.

## Features

| | |
|---|---|
| **Full scan** | Measures the whole drive from scratch: categories, hidden space, macOS system, free space (1–3 min, read-only). |
| **Quick Scan + Quick Clean** | A ~15 s check of caches, logs and leftovers that nothing depends on. It shows a review and waits for your confirmation. |
| **Clean Up** | Includes big files you haven't opened in a year, Messages attachments (with Apple's own storage tools, so conversations stay intact), Downloads you're done with (exact duplicate downloads, archives you've already unpacked, installers for installed apps, unfinished downloads), iCloud Drive files you can keep online only ("Remove Download", nothing deleted), and Time Machine local snapshots. Filter by Safe / Review first / Leave alone, use **Select all**, open each item's details (*what depends on this*), then **Review Selected…** → **Clean**. |
| **Privacy Shield** | Finds photos, videos, PDFs and Office files that reveal **where they were taken** (GPS), **which device made them** (model and serial numbers) or **your name**, and shows places your files point to, such as home. It removes that information without re-compressing photos, and keeps their orientation and date. Originals go to the Trash, or you can keep them and save clean copies. |
| **Shrink** | Finds the videos, PDFs and images that could be much smaller (screen recordings, camera videos, scanned PDFs, uncompressed PNGs) with an estimate for each, and saves a checked smaller copy next to the original. Videos are verified to play for their full length; a copy is kept only if it saves at least 20%. The original moves to the Trash only after a separate review. |
| **Share Safely** | **Before You Share:** drop in a file and read what it would tell people ("This photo shows 3 faces and a card number, and records where it was taken"), then save a safe copy with one button. **Cover & Mark Up:** black out text, blur faces, add arrows, boxes, notes and a background, or crop. Covered parts are replaced, and the copy is read again to check that nothing can be recovered. **Capture Text:** copy words from any part of the screen (⇧⌘T). |
| **PDF Tools** | **Arrange pages** (reorder, turn, leave out, save some on their own), **sign and fill in forms**, **add or remove a password**, **page numbers and watermark**, **pictures to PDF and back**, **compress** (images downsampled with text and links kept; scanned PDFs re-encoded and made searchable; optional size limit, and an honest "already compact" when a PDF can't shrink), **merge**, **split** by page ranges, **make searchable** (on-device text recognition) and **redact**, which really removes the words (the page under the black box is replaced, and the result is searched again to check). Nothing is uploaded. |
| **Health** | **Full Checkup** answers "Is my Mac OK?" in one sentence, then explains each check: storage, drive, battery, backups, macOS updates, FileVault, firewall, startup items and leftovers. When something can't be read, it says so. Save it as a PDF without names or serial numbers. **What's slowing my Mac** names the app and lets you quit it, after asking. **Health over time** shows battery, drive wear, data written and free space by month. **Drive health** from the SSD's own report (wear, spare capacity, temperature, hours, lifetime writes, errors) with a plain verdict, no admin rights needed. **"System Data" explained**: what macOS lumps together there, piece by piece, with links to what reduces each part. **Archive to an external drive**: copies files you rarely need and checks every file (size and SHA-256) before the originals can go to the Trash, and brings them back later with the same checks. **Watched folders**: a notification when a folder grows past the size you set. |
| **Sensitive screenshots** | Reads the text in your screenshots on this Mac (Apple's Vision framework) and flags card numbers (Luhn-checked), one-time codes, passwords, ID numbers, IBANs, crypto recovery phrases and QR codes, with blurred previews. |
| **Duplicates** | Identical files (compared byte for byte, not by name) across your home folder, with a suggested copy to keep. APFS clones are detected, so you're never promised space you won't get. **Similar & blurry photos:** bursts and retakes that look alike, and out-of-focus shots, in a folder or your Photos library; the sharpest of each set is kept. |
| **Find & Organise** | **Find** files by what you remember ("big videos from last month", "pdfs from example.com about budget") and see how it was understood. **Rename** many files at once, with a preview and clash warnings. **Smart Names** reads PDFs, scans and screenshots on your Mac and suggests a name from the type, sender and date, shows the words it relied on, and skips the file when unsure (fixed rules, no AI). **Tidy Folders** sorts loose files by kind or by where they came from. **Downloaded From** and **Screenshots** group what piles up. Nothing is overwritten, and History can undo it all. |
| **Apps** | **Uninstall** an app together with the caches, containers, settings and logs it leaves in your Library, each listed with its size. **Leftovers** of apps you already removed. **Startup items** (login items, background helpers) and **browser extensions**, with the ones that can read every website flagged. **Trust Check** says who made each app, whether Apple checked it and which website it came from, read from your Mac without going online; when it can't tell, it says so. Startup items whose app is gone are pointed out. |
| **Media Studio** | **Events → Video:** photos and clips are grouped into events by date and place (from a folder or your Photos library), then turned into one 1080p video with an opening title, gentle zoom-and-pan on photos, crossfades, and optional music (ducked under clip sound), in landscape, portrait or square. Then optionally **free up space**: originals go to the Trash or Recently Deleted, after you confirm. **Collage:** grid or album rows in 1:1, 4:5, 9:16, 4:3 or 16:9. **Drag to reorder** and **trim clips**, and pick a **built-in music** mood (generated on your Mac, free to use anywhere) or your own file. **Cut Out:** remove the background of people, pets and objects (transparent PNG or a solid colour). **Enhance:** automatic light and colour fixes, noise reduction and sharpening, with a before/after slider; saves copies. **Convert & Resize:** HEIC/JPEG/PNG/TIFF; longest side, percentage, crop to a shape, or "under 1 MB"; videos to HEVC/H.264 at 4K–540p, to a size limit (under 16 MB for WhatsApp, 25 MB for email), or GIF. Location is removed by default. |
| **Screen Recorder** | Records the **whole screen, one window or part of the screen**, your **camera**, or your screen with you in a circle, square or rectangle that you can drag and resize. Adds your Mac's sound and your microphone, mixed into one track that plays anywhere. Saves an MP4 on this Mac; rename recordings or move them to the Trash from the list. Nothing is captured until you press Record, and DiskLens's own windows are left out of the video. **Pause and resume**, see yourself while recording, rings where you click and the shortcuts you press (never ordinary typing), a sound test first, and a warning if the microphone stayed silent. **Edit** any video: trim, fit under a size limit, save a GIF, write subtitles on this Mac only, or clean up the sound. |
| **Quick access** | Press **⌃⌥D** in any app, type "shrink" or "blur" and press Return. **Drop any file** on the window or the Dock icon to see the tools that suit it. Finder services for smaller copies, converting and copying text from pictures. **Apple Shortcuts** actions: make files smaller or safe to share, convert pictures, read text, merge PDFs, check free space. A list of what's running and what was saved. **Keep Awake**, and which app is stopping your Mac from sleeping. Works with the keyboard alone, names its controls for VoiceOver, and makes its pages bigger with ⌘+. |
| **Menu bar, alerts and Finder** | Free space in the menu bar with Quick Clean and Scan Now, an optional notification when space runs low, a weekly summary, a reminder when your backup is over a week old, optional scheduled Quick Scans that only tell you what they found, open at login, and **Finder → Services → Make Private Copy (DiskLens)** to save a copy of any photo, video, PDF or Office file without location and camera details. |
| **Insights** | What grew since your last scan, free-space trend and forecast, biggest safe win, projects untouched for 6+ months, simulators last used months ago, apps you haven't opened, space hidden by macOS privacy. |
| **Explore** | Browse any folder by size, filter by name, or search every subfolder with Spotlight. Show in Finder or copy the path. |
| **History** | An interactive free/used trend chart, free space per scan, a before/after comparison of any two scans, and a cleanup log with **Undo**: files go back to the folders they came from, byte for byte, until you empty the Trash. If one can't go back, it says why. |

### Take the tour

<p align="center">
  <img src="docs/tour.gif" alt="DiskLens tour: welcome, overview, Clean Up, review before cleaning, Quick Clean, Privacy Shield, Shrink, PDF Tools, Health, Duplicates, similar photos, Apps, Media Studio, Screen Recorder, Explore, History" width="900">
</p>

### Screenshots

<table>
  <tr>
    <td width="50%"><b>Clean Up</b>: filter by group, select all, open the details of any item<br><img src="docs/screenshots/cleanup-selected.png" alt="Clean Up"></td>
    <td width="50%"><b>Review before cleaning</b>: every item is re-checked, and risks are spelled out<br><img src="docs/screenshots/review-sheet.png" alt="Review before cleaning"></td>
  </tr>
  <tr>
    <td><b>Find a tool</b>: press ⌃⌥D anywhere, type a word, press Return<br><img src="docs/screenshots/launcher.png" alt="Find a tool"></td>
    <td><b>Drop any file</b>: see what DiskLens can do with it<br><img src="docs/screenshots/launcher-files.png" alt="Drop any file"></td>
  </tr>
  <tr>
    <td><b>Before You Share</b>: what a file gives away, with one button to fix it<br><img src="docs/screenshots/share.png" alt="Before You Share"></td>
    <td><b>Find & Organise</b>: find files by what you remember about them<br><img src="docs/screenshots/organise.png" alt="Find & Organise"></td>
  </tr>
  <tr>
    <td><b>Edit a recording</b>: trim, shrink, make a GIF, write subtitles, clean up the sound<br><img src="docs/screenshots/video-trim.png" alt="Edit a recording"></td>
    <td><b>Arrange PDF pages</b>: reorder, turn, remove, or save some on their own<br><img src="docs/screenshots/pdf-pages.png" alt="Arrange PDF pages"></td>
  </tr>
  <tr>
    <td><b>Privacy Shield</b>: what your files reveal, and the places they point to<br><img src="docs/screenshots/privacy.png" alt="Privacy Shield"></td>
    <td><b>Remove info safely</b>: location only, or everything that identifies you<br><img src="docs/screenshots/privacy-sheet.png" alt="Privacy Shield clean options"></td>
  </tr>
  <tr>
    <td><b>Quick Clean</b>: caches, logs and leftovers that nothing depends on<br><img src="docs/screenshots/quick-clean-sheet.png" alt="Quick Clean"></td>
    <td><b>Explore</b>: browse any folder by size, or search all subfolders<br><img src="docs/screenshots/explore.png" alt="Explore"></td>
  </tr>
  <tr>
    <td><b>Media Studio: Events → Video</b>: one video per birthday, trip or outing<br><img src="docs/screenshots/media.png" alt="Events to video"></td>
    <td><b>Collage</b>: grid or album rows, in any shape<br><img src="docs/screenshots/media-collage.png" alt="Collage"></td>
  </tr>
  <tr>
    <td><b>Convert & Resize</b>: formats, sizes, "under 1 MB", video to HEVC or GIF<br><img src="docs/screenshots/media-convert.png" alt="Convert and resize"></td>
    <td><b>Duplicates</b>: identical files, with a suggested copy to keep<br><img src="docs/screenshots/duplicates.png" alt="Duplicates"></td>
  </tr>
  <tr>
    <td><b>Shrink</b>: big videos, PDFs and images, with what each could save<br><img src="docs/screenshots/shrink.png" alt="Shrink big files"></td>
    <td><b>PDF Tools</b>: compress, merge, split, make searchable, redact<br><img src="docs/screenshots/pdf.png" alt="PDF Tools"></td>
  </tr>
  <tr>
    <td><b>Screen Recorder</b>: your screen, a window or an area, with you in the corner<br><img src="docs/screenshots/record-camera.png" alt="Screen Recorder with a camera overlay"></td>
    <td><b>Recordings</b>: play, rename, or move several to the Trash at once<br><img src="docs/screenshots/record-list.png" alt="List of recordings"></td>
  </tr>
  <tr>
    <td><b>Full Checkup</b>: "Is my Mac OK?" in one sentence, then what to do<br><img src="docs/screenshots/health.png" alt="Drive health and System Data explained"></td>
    <td><b>Shrink</b>: estimated savings for every big file<br><img src="docs/screenshots/shrink.png" alt="Shrink"></td>
  </tr>
  <tr>
    <td><b>Cut Out</b>: remove the background on your Mac<br><img src="docs/screenshots/media-cutout.png" alt="Remove background"></td>
    <td><b>Leftovers</b>: data from apps you already removed<br><img src="docs/screenshots/apps-leftovers.png" alt="Leftovers of removed apps"></td>
  </tr>
  <tr>
    <td><b>Similar & blurry photos</b>: keep the sharpest shot of each burst<br><img src="docs/screenshots/duplicates-similar.png" alt="Similar and blurry photos"></td>
    <td><b>Enhance</b>: automatic fixes with a before/after slider<br><img src="docs/screenshots/media-enhance.png" alt="Enhance photos"></td>
  </tr>
  <tr>
    <td><b>Apps</b>: uninstall with everything an app leaves behind<br><img src="docs/screenshots/apps.png" alt="App uninstaller"></td>
    <td><b>Browser extensions</b>: which ones can read every website<br><img src="docs/screenshots/apps-extensions.png" alt="Browser extensions"></td>
  </tr>
  <tr>
    <td><b>Startup items</b>: what starts with your Mac, and what's missing<br><img src="docs/screenshots/apps-startup.png" alt="Startup items"></td>
    <td></td>
  </tr>
  <tr>
    <td><b>History</b>: free and used space over time, with a reading for any scan<br><img src="docs/screenshots/history.png" alt="History"></td>
    <td><b>First run</b>: a full scan is recommended before anything else<br><img src="docs/screenshots/welcome.png" alt="Welcome"></td>
  </tr>
</table>

### What it understands

Each rule only appears if that tool or app exists on your Mac:

- **Xcode:** simulator runtimes (with last-used dates and the simulators on each), orphaned simulators, simulator app data, DerivedData, device support, archives
- **Docker:** build cache, unused images, stopped containers and volumes, each labelled with its Compose project
- **JavaScript:** `node_modules` across all your projects (with framework, package manager and last-touched date), npm/npx/Yarn/Bun/pnpm caches
- **Other toolchains:** Gradle, Android SDK (NDKs, build-tools and system images your projects don't use), Cargo, Go, conda, Maven, NuGet, Dart/Flutter, CocoaPods, SwiftPM, Homebrew
- **Editors:** old version caches for VS Code, Cursor, Windsurf, VSCodium and other VS Code-based editors
- **macOS:** app caches (owner app and when you last opened it), logs, temp files, Mail attachment downloads, iPhone/iPad backups and firmware, macOS installers, apps not opened in 3+ months, large files over 1 GB, Downloads (with the site each file came from)
- **Leave alone, with reasons:** Photos and Music libraries, Mail, Messages, iCloud Drive, virtual machines, app-managed databases

## Install

DiskLens needs **macOS 14 (Sonoma) or later** and runs natively on Apple Silicon and Intel.

### Option 1: Download (recommended)

1. Download **`DiskLens-<version>-macOS.zip`** from the [latest release](https://github.com/mohitkale/disklens/releases/latest) (also under **Releases** on the right of this page).
2. Unzip it and drag **DiskLens.app** into your **Applications** folder.
3. Open it. The first time, macOS asks you to confirm because the app isn't notarized yet:
   - **macOS 15 and later:** open DiskLens once and dismiss the warning, then go to **System Settings → Privacy & Security** and click **Open Anyway** next to DiskLens.
   - **macOS 14:** right-click DiskLens.app → **Open** → **Open**.
   - Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/DiskLens.app`

   You only do this once per version you download. DiskLens has no paid developer certificate, so macOS can't look up who made it. If you'd rather not trust a download, build it from the source below.

### Option 2: Homebrew

```bash
brew tap mohitkale/disklens https://github.com/mohitkale/disklens
brew install --cask mohitkale/disklens/disklens
```

Update with `brew update && brew upgrade --cask mohitkale/disklens/disklens`. The first launch needs the same step as a download (see above). `brew uninstall --cask disklens` removes the app and keeps your history; add `--zap` to move the history and settings to the Trash too.

### Option 3: One command from source

```bash
git clone https://github.com/mohitkale/disklens.git && cd disklens && ./install.sh
```

`install.sh` checks your macOS version, installs Apple's Command Line Tools if Swift is missing, builds the app, copies it into `/Applications` (or `~/Applications`), and opens it. Run it again any time to update; the previous copy goes to the Trash. Add `--universal` to build for both Apple Silicon and Intel.

### Option 4: Build it yourself

```bash
scripts/build-app.sh            # universal DiskLens.app in build/
open build/DiskLens.app
```

`build-app.sh` signs with your Apple Development certificate if you have one, otherwise ad-hoc.

**Optional:** grant **Full Disk Access** (System Settings → Privacy & Security → Full Disk Access → add DiskLens) so it can also measure the Trash, Mail and iPhone backups.

**Screen Recorder** asks for **Screen & System Audio Recording**, **Camera** and **Microphone**, each only when you first use it, and uses them only while you record (and for the preview on its page).

**After an update,** macOS may ask for these permissions again, because it treats each new version as a new app. If one looks switched on but doesn't work, remove DiskLens from that list in System Settings and add it again. Your scan history and settings are kept.

**Command line** (read-only, saves nothing):

```bash
swift run DiskLens --scan            # human-readable report
swift run DiskLens --scan --json     # machine-readable
swift run DiskLens --scan --quick    # what Quick Clean would find
swift run DiskLens --scan --apps     # app sizes, leftovers, startup items, extensions (counts only)
```

## Safety model

1. **Scanning is read-only.** DiskLens never scans or cleans on its own.
2. **Every cleanup goes through a review.** It re-checks each item, says what will happen and what could go wrong, and leaves out anything blocked (for example "Quit Cursor first"). You must tick *I understand* for anything the Trash can't undo, or anything marked *Review first*.
3. **Files only ever move to the Trash** (`FileManager.trashItem`). DiskLens never empties it.
4. **Tool-owned data is cleaned by the tool:** `xcrun simctl`, `docker … prune`, `brew cleanup`, `go clean`, `pnpm store prune`, `conda clean`.
5. **There are hard path guards.** DiskLens only touches items inside your home folder below its top-level folders, or a single non-App Store app bundle in Applications that isn't running. Keychains, `~/.ssh`, `~/Documents` itself and the system are never touched (see `Executor.isSafeToTrash` and its tests).
6. **Everything stays local.** Facts come from Spotlight metadata, app bundles, project files and each tool's own output. There are no network calls, analytics or AI.

## Development

```bash
swift build && swift test
DISKLENS_LIVE_TEST=1 swift test --filter Live   # moves two throwaway folders to your Trash
scripts/screenshots.sh                          # regenerates screenshots, tour GIF and social preview from sample data (needs ffmpeg)
```

| Path | What |
|---|---|
| `Sources/DiskLensCore/` | Models, history store, version logic (platform-neutral) |
| `Sources/DiskLensCore/Mac/` | Scanner, home-folder index, app index, disk measurement, executor |
| `Sources/DiskLensCore/Mac/Rules/` | Cleanup rules: Xcode, caches, projects, apps, package managers |
| `Sources/DiskLensApp/` | SwiftUI app (`DemoData.swift` powers the screenshots) |

Scan history is stored locally in `~/Library/Application Support/DiskLens/`.

Contributions are welcome, especially new cleanup rules. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Roadmap

See [ROADMAP.md](ROADMAP.md) for the full plan. Highlights:

- A full checkup that answers "is my Mac OK?"
- Sibling apps for iPhone, Android and Windows (separate repos)

## License

[MIT](LICENSE) © 2026 Mohit Kale
