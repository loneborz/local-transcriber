# Local Transcriber

**Media in. Markdown out.**

Local Transcriber is a native macOS app that turns audio, video, YouTube links and your own recordings into timestamped Markdown transcripts. I built it because the media was already on my Mac and I didn't want to send it somewhere else to get text back. Speech recognition runs locally on your Mac. The 0.9.0 download uses Apple's on-device speech stack; a second engine, a locally running Whisper model, is in development for a future release (see below). Transcription needs no cloud service and no account.

<img src="website/assets/library-light.webp" alt="The Local Transcriber window: Transcribe is selected in the sidebar, Processing shows a long file being transcribed in English with its progress, the Library lists pinned and recent transcripts and folders, and New Transcription asks which language is spoken in Interview Lisbon.m4a." width="1920" height="1272">

*One file is transcribing in the background (Processing, near the top of the sidebar) while the next one waits for its language: New Transcription shows its name and a Choose Language menu above the recording row. The Library below Processing holds pinned and recent transcripts, New badges and folders; each transcript is a Markdown file you keep.*

## Download

[Local Transcriber 0.9.0](https://github.com/loneborz/local-transcriber/releases/download/v0.9.0/LocalTranscriber-0.9.0.dmg) (DMG, 15.9 MB), from the [v0.9.0 release](https://github.com/loneborz/local-transcriber/releases/tag/v0.9.0).

It needs macOS 26 or later on a Mac with Apple silicon. There is no Intel or universal build. The DMG and the app are signed with Developer ID and notarized by Apple. Open the DMG, drag Local Transcriber to Applications and open it from there. The first time, macOS asks you to confirm opening an app downloaded from the Internet.

SHA-256: `95fc26962fb3f2a47472dc2b89c9e5fa516e8946a4169dca3fd17037adae0659`. Check it with `shasum -a 256 LocalTranscriber-0.9.0.dmg`; the release also has a `.sha256` file.

## What it does

Drag media onto the window, click the drop area to choose files, paste files or a YouTube link with ⌘V, or press Record. Each item then asks which language is spoken in it, and choosing the language starts it (see below). The app transcribes one file or link at a time; the sidebar's Processing section shows its stage and the recognized audio position while you keep working in the Library, a finished transcript appears there with a small New badge until you open it, and each finished transcript is saved to the output folder you chose the first time. Dropping a link from a browser's address bar works after you select the URL first (I have only seen that in Safari).

- Local files: MP4, MOV, M4A, MP3 and WAV. For video, AVFoundation first extracts the audio to a temporary M4A.
- YouTube links: `youtube.com` (including `www.`, `m.` and `music.`) and `youtu.be` watch, shorts, live and embed links. A link transcribes one video, so playlist parameters are dropped.
- Recordings: the microphone, one running app's audio, or both. Nothing is captured until you press Record, and macOS asks for the microphone and Screen & System Audio Recording permissions the first time you need them, not at launch. Stop saves the M4A in its own folder, `Recording <date> <time> (<source>)/`, in the output folder first and then asks for its language like any dropped file; the transcript is written into the same folder. A saved recording that was never given a language (because you quit first, for example) is offered again the next time the app opens. The recording stays there, and the app never deletes it by itself (Move to Trash in the sidebar moves the whole folder to the Trash, after asking). Closing the window or quitting while you record asks first: Keep Recording, or Stop and Save. Closing saves the recording and asks for its language in another window, or in the next window you open; quitting saves only the audio, and the app asks for its language at the next launch. Whole-system audio is not offered, and the app keeps no video or screen recordings.

You choose the language for each file, link or recording yourself; nothing is preselected and there is no default. While an item waits, the New Transcription area shows its name and one Choose Language menu, with the three languages you used most recently at the top and every supported language below them: English (`en-US`), Dutch (`nl-NL`), German (`de-DE`), French (`fr-FR`), Russian (`ru-RU`), Spanish (`es-ES`), Italian (`it-IT`), Portuguese (`pt-BR`), Turkish (`tr-TR`) or Swedish (`sv-SE`). A job keeps the language it was started with. For the language you pick, the app uses whichever Apple speech module supports it, and macOS may download Apple's language assets the first time you use one. Apple lets an app keep only a few languages prepared at a time (five on my Mac); when a new language needs room, the app releases the one it used least recently, so that language may have to be downloaded again the next time you use it.

You can add several files at once, and more while one is transcribing. They are offered one at a time ("2 more waiting"); Remove skips one without touching the original. Each item whose language you chose waits its turn, and one job runs at a time. A failed job offers Retry, Show Original and Dismiss. If an automatic save fails, the job stays complete and offers Save Transcript…, Copy and Dismiss. When everything you started in a window is done, that window opens the last transcript it saved, unless you have opened something else in the meantime.

Settings (⌘,) has three pages. General has Appearance: System follows macOS, while Light and Dark keep the app in that look whatever macOS uses. Models has the transcription engine and the Whisper model. Output shows the output folder, which you click to show in Finder (you change the folder in the window's footer), and the two options described below.

### Whisper Large V3 Turbo (in development, not in the 0.9.0 download)

Builds after v0.9.0 support two transcription engines, selected globally in Settings › Models: Apple Speech (the default) and Whisper Large V3 Turbo. An item waiting for its language follows the current setting and shows the engine above Choose Language. The engine is fixed when you choose the language and the item joins the queue: a queued or running job keeps it even if you change the setting, Retry uses it again, and the Processing row names it. If Whisper is selected and its model isn't installed, Choose Language is disabled with a link to Settings › Models. One engine never stands in for the other. Whisper runs on your Mac through [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) and works with files, video (the audio is extracted first, as for Apple Speech) and YouTube links, in all ten languages of the menu.

The model (about 1.6 GB) is not in the app. Settings › Models shows its state and has Download, which fetches a fixed version from Hugging Face (`argmaxinc/whisperkit-coreml`) only when you click it, checks every file against a pinned SHA-256 and installs it only when all files match. An interrupted download is never treated as installed; Download again keeps the files that were already verified. That page also shows the disk use and has a trash icon, which asks first, deletes only the model and is unavailable while a Whisper job is waiting or running. The Whisper tokenizer files are part of the app. The first Whisper job on a Mac (and after a macOS update) prepares the model for that Mac, which took about a minute and a half on mine; the job shows "Preparing Whisper model…" meanwhile. On an Apple M5 Mac (24 GB RAM, macOS 27.0.1), 9:58 of English audio was transcribed in 26.1 seconds after model loading. Observed process memory ranged from approximately 0.5 to 1.7 GB across the measured jobs; this does not include all GPU and Neural Engine memory. These are individual measurements, not performance guarantees. Multi-hour transcription has not yet been validated inside the app.

On one English test file, Whisper wrote the first minute in lowercase with little punctuation (the words were right); the same audio as a 16 kHz WAV did not do that.

## Output

The first time you transcribe, the app asks for an output folder and remembers it. To change it, click "Saves to …" in the window's footer (right-click it to show the folder in Finder); it can't change while something is transcribing or recording. The app never overwrites anything: each transcript gets its own folder named after the media (`Weekly Meeting/`), and a name that already exists becomes `Weekly Meeting 2/`, `Weekly Meeting 3/` and so on.

Each transcript is one Markdown file, ordered by audio time and grouped by minute:

```markdown
# example

**Source:** `example.m4a`  
**Duration:** 00:05:00  
**Language:** en-US  
**Engine:** Apple SpeechAnalyzer  
**Transcriber:** SpeechTranscriber

## Transcript

### 00:00:00

Transcript text...
```

Every new transcript is a folder with the same name inside:

```text
<output folder>/
  Meetings/                      a folder you made in the app (a real folder, also in Finder)
    Weekly Meeting/
      Weekly Meeting.md          the timestamped transcript
      Weekly Meeting.timing.json timing data for playback
      entry.json                 when it was created, pinned, archived
```

A YouTube link is saved the same way, named after the video's title. In that form the `Source` line names the downloaded audio file, not the video URL, and the audio is not kept.

For research or archiving, turn on Save YouTube Links as Source Packages in Settings › Output. The folder then also holds the audio and where it came from:

```text
<output folder>/
  Me at the zoo/
    Me at the zoo.md   the timestamped transcript, with the video's URL, channel and date
    audio.m4a          the downloaded audio
    source.json        where it came from
    entry.json
```

The audio content is the same as YouTube provided. Builds after v0.9.0 repackage streaming M4A audio into a standard M4A container without re-encoding, allowing Review to play it. Packages created by v0.9.0 retain their original audio files, which Review may refuse to play. `source.json` is a small versioned file that the app defines itself (schema version 1). It holds the video's URL, ID, title, channel, publication date and duration, when it was fetched, the audio file name and the transcription language. `entry.json` (schema version 1) holds `createdAt` (the start of a recording, the moment a file was added, or the moment a link was fetched), and `pinned` and `archived` when set. An existing folder is never reused, and a folder that can't be completed isn't left half-written. Transcripts saved by v0.6 and earlier (a loose `.md`, or a source package with `transcript.md`) stay listed and readable and are never changed or moved; they can only be managed in Finder.

For Obsidian Properties or other Markdown tools, turn on Add YAML Frontmatter to New Transcripts in Settings › Output (off by default). Transcripts saved after that start with a YAML block, followed by the same Markdown as before:

```yaml
---
source: "https://www.youtube.com/watch?v=jNQXAC9IVRw"
language: "en-US"
transcriber: "SpeechTranscriber"
duration: 19
published: 2005-04-24
---
```

Only values that are known are written: `source` (the file name, or the video's URL), `language`, `transcriber`, `duration` in seconds, `recorded` for recordings (local date and time) and `published` for YouTube videos. There is no title. In a source package only the transcript gets the block; `audio.m4a` and `source.json` don't change. Existing transcripts are never rewritten, whichever way the setting is turned.

## Library and review

Transcribe at the top of the sidebar opens New Transcription and stays selected while it is shown. Below it the sidebar lists what is in your output folder: Pinned, Folders (real folders you create with the plus button next to Folders or ⇧⌘N), Recent (transcripts in no folder) and Archive, with the one in progress above them. Right-click a transcript (or use the Transcript menu) to rename it, pin it, archive it, move it to a folder, or move it to the Trash. You can also drag a transcript onto a folder to move it there; an open transcript stays open and keeps playing. Rename changes the folder and file name only; archive changes nothing on disk except `entry.json`; Move to Trash asks first and never deletes permanently. The app scans the output folder and the folders directly inside it, nothing deeper. Nothing is imported and no database or index is created, so changes made in Finder show up after a refresh (⌘R). Select a transcript to read it in the window. The Markdown file stays the source of truth, and Copy puts all of it on the clipboard, except a YAML block at the top of the file.

Each new transcript also gets a `Name.timing.json` next to its Markdown (`transcript.timing.json` inside a source package) with the recognizer's timing. The Markdown itself doesn't change. The timing is used only when it belongs to that Markdown, by its checksum and the text of its lines. Otherwise the transcript opens as plain Markdown with a short note, which is also how transcripts made before 0.6 open.

When the recording sits next to its transcript, a player appears. Click a timestamp or any timed line to jump there and play. The current line is highlighted, the view follows it, and Jump to Playing takes you back if you scroll away. The audio is the file named by the transcript's `Source` line in the same folder (or `audio.m4a` in a source package folder), and its duration has to match the transcript's to within a second. Audio imported from somewhere else, and YouTube transcripts saved without their audio, open for reading without a player. Jump positions are only as exact as the recognizer's timing.

Builds after v0.9.0 can search the transcript you're reading. Type in the field above it (⌘F puts the cursor there) to highlight every match, ignoring case, with the number of matches beside the field. Return or ⌘G goes to the next match and ⇧⌘G to the previous one, wrapping around at the end. Going to a match scrolls to it and, when the audio is loaded, moves playback to the start of that line without pausing or starting it. Escape or the clear button ends the search. Typing doesn't move playback or the view. The search covers only the open transcript and is never saved: no index, no history, and the files aren't touched.

## Privacy

Transcription never leaves your Mac. So do extraction, recording, and reading and writing transcripts. The app uses the network in two places: to download a YouTube link's audio, and for Apple's language assets, which macOS manages. The in-development Whisper engine adds a third, only when you click Download in Settings › Models: the Whisper model download. Recognition itself, with either engine, uses no network. A YouTube download is temporary and is deleted when the job ends, and any leftovers are swept at the next launch. The exception is a source package: the audio is copied into the package folder first, and that `audio.m4a` stays next to the transcript on purpose.

YouTube audio is fetched by a small helper bundled in the app: a pinned [yt-dlp](https://github.com/yt-dlp/yt-dlp) release run by an arm64 build of Python 3.13. It runs as a child of the app inside the same App Sandbox with no entitlements of its own beyond inheriting the app's. It never updates itself, and ffmpeg and a JavaScript runtime are not bundled, so a change on YouTube's side can break downloads until the pinned yt-dlp is replaced. Versions, checksums and licence notes are in [`Vendor/YouTubeHelper/README.md`](Vendor/YouTubeHelper/README.md).

## Limitations

- Apple silicon only. The YouTube helper is arm64 and Intel Macs are untested.
- Recognition quality is that of the engine: Apple's, or Whisper's in builds after v0.9.0. Dutch Dictation output can be sparse, and I haven't fixed that.
- YouTube is the only link source (no other sites, playlists or channels), and a single download is limited to 30 minutes.
- Retrying a job that fails for a lasting reason, such as an unavailable video, simply fails again. There is no retry limit or backoff.
- The microphone is the system default input. Closing or quitting asks before it ends a recording, and a saved recording without a transcript is offered again at the next launch, but a recording is not recovered after a crash or a force quit, and quitting while a file is transcribing loses that job (files you added but had not started are forgotten; their originals are not touched).
- A failed write of a source package has been tested only for failure at folder creation, not later in the write.

The app does not summarize, edit or correct transcripts, it does not search across transcripts (builds after v0.9.0 search only within the open one), and it has no cloud transcription or accounts. The in-development Whisper engine uses one fixed model; there is no model picker.

## Build and run

You need a Mac running macOS 26 or later and Xcode. I have only used Apple silicon with Xcode 27.

```bash
git clone https://github.com/loneborz/local-transcriber.git
cd local-transcriber
scripts/dev.sh        # build only
scripts/dev.sh run    # build, install and launch the development app
```

`scripts/dev.sh` builds the Debug configuration, which is a separate app, Local Transcriber Dev (bundle id `nl.wavesweb.LocalTranscriberDev`, with a DEV icon). It never replaces or shares settings and permissions with an installed Local Transcriber. `run` installs the one development copy at `~/Applications/Local Transcriber Dev.app`, quits a running copy first and opens it. A build phase copies the YouTube helper into the app and signs it.

Debug is signed manually with an Apple Development certificate of the project's team (`JZ9667QFWA`). To build with a different team you need a matching Apple Development certificate and changes to the Debug signing settings (`DEVELOPMENT_TEAM`, `CODE_SIGN_IDENTITY`). Distribution builds use `scripts/release.sh` and Developer ID. `swift test` at the repository root runs the automated tests for the transcript, timing, sidecar, library and review logic without building the app; the app itself, including the views and audio playback, is checked by running it.

The app is SwiftUI. It uses Apple's `SpeechAnalyzer` for recognition (and, after v0.9.0, WhisperKit for the optional Whisper engine), AVFoundation for extraction and microphone recording, and ScreenCaptureKit for app audio. It runs in the App Sandbox with user-selected read/write access (the output folder), network client access (YouTube and, after v0.9.0, the optional Whisper model download; recognition itself uses no network) and audio input.

## About the project

Local Transcriber is a free, open-source [Wavesweb](https://wavesweb.nl/) Labs project that I develop and maintain independently. It started with a practical need, turning media into local Markdown transcripts without unnecessary complexity, and that is still the point. It is an early, working project, and I work on it when I have time rather than to a roadmap or release schedule. The [Journal](https://transcribe.wavesweb.nl/journal/) tells how each release came about, and the [website](https://transcribe.wavesweb.nl/) has the screenshots.

Bug reports, ideas and feature requests are welcome, by email at [info@wavesweb.nl](mailto:info@wavesweb.nl) or as a [GitHub issue](https://github.com/loneborz/local-transcriber/issues). I read them as time allows, but I can't promise a reply or that a request will be built. New features are considered when they add real value and stay within what the app does: turn media or a link into a local transcript.

Local Transcriber is released under the [MIT License](LICENSE), without guaranteed support or service-level commitments. Bundled third-party components keep their own licences:

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) (Unlicense; the zipapp also contains ISC- and MIT-licensed code).
- [CPython](https://www.python.org/) 3.13 from [python-build-standalone](https://github.com/astral-sh/python-build-standalone) (Python Software Foundation licence), which statically links OpenSSL.

The exact versions and checksums are in [`Vendor/YouTubeHelper/README.md`](Vendor/YouTubeHelper/README.md). Their licence texts, including OpenSSL's, ship inside the app and appear in its About panel.
