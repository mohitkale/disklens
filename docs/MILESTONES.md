# Milestones

What came after 1.5, in order. All seven milestones shipped together in 3.0. Sizes: **S** small, **M** medium, **L** large.

## Rules for every task

1. **Local always.** No AI services, accounts, uploads or analytics. Apple's built-in frameworks (Vision, Speech, PDFKit) are fine only when they run on the Mac. If a feature would need the internet, it isn't added.
2. **Works on every supported Mac**, Intel included (macOS 14+). Nothing depends on Apple Intelligence. If a Mac can't do something, the app says why.
3. **Explain, don't just measure.** Every result follows the insight standard below.
4. **Ask first, undo after.** Show exactly what will change, confirm, use the Trash, keep originals.
5. **Be honest when unsure.** Say "couldn't check" instead of guessing. No scare words or made-up scores.

### The insight standard

Every finding answers four questions in plain words:

| Question | Example |
|---|---|
| What is it? | "Your battery holds 81% of what it did when new." |
| Does it matter? | "That is normal after 640 charge cycles." |
| What can I do? | "Nothing yet. Below 80%, consider a replacement." |
| How sure are we? | "Read from the battery itself, today at 9:41." |

A task isn't done until its good, warning and "couldn't check" sentences are written and tested.

---

## M1 · Recorder release (3.0)

*Record your screen, and install with one command.*

- [x] Screen Recorder: screen, window or area; camera overlay; computer audio and microphone; rename and bulk Trash
- [x] **S** Recorder in the README, screenshots, tour and release notes
- [x] **S** Release script: universal build, checks, checksum, and no developer name in the signature
- [x] **S** Homebrew cask, served from this repository

**Done when** it installs from a download and from Homebrew, the first-launch step is explained, and an upgraded 1.5 keeps its history and settings.

## M2 · Undo and Trust (3.0)

*Change your mind, and know who made your apps.*

- [x] **M** **Undo from History:** put files back where they were; explain when that isn't possible (Trash emptied, or something else now has that name)
- [x] **M** Record where each trashed item came from and went, for every feature
- [x] **M** **Archive restore:** bring files back from an archive drive, checked with SHA-256, never overwriting
- [x] **L** **Trust Check** in Apps: who signed it, whether Apple checked it, where it was downloaded from
- [x] **S** Prove the Trust Check works offline. If Apple's check can't be read locally, say "couldn't check"
- [x] **M** Startup items: match each one to its app and flag those whose app is gone

> "**Zoom** is signed by Zoom Communications and checked by Apple. You downloaded it from zoom.us in March."
> "**Helper X** still starts with your Mac, but its app is gone. It does nothing useful now."

**Done when** a mixed cleanup can be fully undone, with files matching byte for byte.

## M3 · Full Checkup and Health over time (3.0)

*One button that answers "is my Mac OK?"*

- [x] **L** **Full Checkup:** storage, drive, battery, backups, macOS updates, FileVault, firewall, startup items and leftovers in one report
- [x] **M** The report leads with the answer: "Your Mac is fine" or "2 things need you", most important first
- [x] **M** **Battery health:** capacity, cycles and condition, with what is normal for its age
- [x] **M** **Health history:** battery, drive wear, data written and free space by month
- [x] **M** **What's slowing my Mac:** apps using the most processor and memory right now, in words; quitting always asks
- [x] **S** Backup reminder when Time Machine hasn't finished in over a week
- [x] **S** Save the checkup as a PDF, without serial numbers or names by default
- [x] **S** Scheduled Quick Scans while the app is open (never cleans by itself)

> "Your last backup was 23 days ago. If the drive failed today, you would lose everything since 24 November."
> "You write about 1.2 TB a month. At that pace your drive should last well over 10 years."

**Done when** every check has been tested in its good, bad and unreadable states.

## M4 · Find and organise (3.0)

*Less hunting, no mystery file names.*

- [x] **M** **Batch rename:** find and replace, numbering, dates; full preview, clash warnings and undo
- [x] **L** **Smart names:** reads text in PDFs, scans and screenshots on the Mac and suggests a name from the date, sender and amount. Uses clear rules, shows the words it relied on, and skips the file when unsure
- [x] **M** **Organise Downloads and Desktop** into folders by kind or source, previewed and undoable
- [x] **M** **Find by what you remember:** kind, date, size and source, showing how the search was understood
- [x] **S** **Downloaded from:** group files by the site or app they came from
- [x] **S** **Screenshots:** every screenshot in one place, with old ones suggested for review

> "`scan0001.pdf` looks like an invoice from Acme, dated 3 November. Suggested name: *Acme invoice 2026-11-03*."

**Done when** renaming and organising 500 test files can be undone completely.

## M5 · PDF and privacy tools (3.0)

*Finish paperwork and share safely, with nothing uploaded.*

- [x] **M** Reorder, rotate, delete and extract PDF pages
- [x] **M** Sign and fill in forms
- [x] **S** Add a password, or remove one you know
- [x] **S** Page numbers and watermark; images to PDF and PDF to images
- [x] **M** **Cover up images:** blur faces and black out text permanently, checked by reading the result again
- [x] **M** **Capture text** from any part of the screen
- [x] **M** Mark up screenshots: arrows, boxes, crop, background
- [x] **M** **Before you share:** drop in a file and see what it would reveal, with one button to fix it

> "This photo shows 3 faces and a card number, and records where it was taken. All of it can be removed in a copy."

**Done when** covered text can't be recovered from the saved file by search, copy or text recognition.

## M6 · Recorder and media, part two (3.0)

*Record it, tidy it, send it, in one place.*

- [x] **M** Pause and resume
- [x] **M** See yourself while recording the screen
- [x] **S** Show clicks and, optionally, keys pressed
- [x] **S** Check microphone and computer audio levels first, and warn when either is silent
- [x] **M** Trim a recording, save it as a GIF, or shrink it to a size limit straight from the list
- [x] **L** **Transcribe and add subtitles** on the Mac only. Confirmed: English works offline on Intel Macs; other languages work once their Dictation language is downloaded
- [x] **M** Clean up audio: less background noise, even loudness
- [x] **S** Disk space check before and during recording

> "At this quality, 10 minutes takes about 600 MB. You have room for about 28 hours."
> "Your microphone was silent for the whole recording. Check that the right one is selected."

**Done when** a long recording with pauses keeps sound and picture in sync.

## M7 · Quick access (3.0)

*Every tool a few keys away.*

- [x] **M** **Quick launcher:** a keyboard shortcut, type "shrink" or "blur", press Return
- [x] **M** Drop any file on the app and see the tools that suit it
- [x] **M** Apple Shortcuts actions for the main tools
- [x] **S** More Finder services: Compress, Convert, Capture Text
- [x] **M** Jobs list: what's running, what finished, and what was saved
- [x] **S** Keep Awake, and "what's stopping my Mac from sleeping"
- [x] **M** Accessibility pass: VoiceOver, keyboard only, larger text

**Done when** every main tool can be started without the mouse.

---

## Optional, last

- [ ] **M** Developer ID signing and notarization, so a downloaded copy opens with no warning. It costs a yearly fee and puts a developer's name in the app's signature, so the app ships without it for now

---

## Not planned

- AI chat, AI agents or connections to outside AI apps
- Cloud drives or syncing
- Online translation or online file conversion
- RAM "boosters", antivirus scans and health scores without an explanation
- Developer odds and ends (JSON, Base64 and similar)
