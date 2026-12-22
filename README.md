# PowerampMac

**PowerampMac** is a native macOS audiophile music player inspired by Poweramp, engineered in pure Swift with **zero third-party dependencies**. Built on **SwiftUI**, **AppKit**, **SwiftData**, **AVFoundation**, **CoreAudio**, **AudioToolbox**, and **Accelerate**, it combines a Poweramp-style folder-first library and tactile DSP console with a lock-free, zero-allocation **64-bit real-time audio processing engine**, **bit-perfect DAC output management**, **ISO 226:2023 adaptive equal-loudness compensation**, **linear-phase FIR equalization**, and **atomic metadata editing**.

> **Disclaimer:** This app was vibecoded and originally built purely for my own personal use. While it should probably work on most setups, I make no guarantees about compatibility with other people's hardware, DACs, or audio configurations. I may or may not acknowledge or fix any issues or bug reports, as I don't plan to keep investing time and effort into maintaining or supporting hardware other than my own.

---

## Download

Download the latest compiled `.dmg` from the [Releases](https://github.com/harshv-iit/Musicplayer-Based-off-Poweramp-For-Mac/releases/latest) page, drag **PowerampMac** into **Applications**, and launch it.

*(Since the app isn't notarized with a paid Apple Developer ID, go to **System Settings → Privacy & Security → Open Anyway** on first launch, or run `xattr -cr /Applications/PowerampMac.app`.)*

---

## Screenshots

| Now Playing & Albums Library | 32-Band Parametric EQ & Tone Console |
| :---: | :---: |
| ![Now Playing and Albums Library](screenshots/now-playing.png) | ![Parametric EQ Console](screenshots/dsp-eq.png) |

| Stereo Width, Balance & Master Volume | Dattorro Plate Reverb |
| :---: | :---: |
| ![Stereo Width Control](screenshots/dsp-stereo.png) | ![Dattorro Plate Reverb](screenshots/dsp-reverb.png) |

| Audio & Playback Settings (Output Profiles & DAC) | Synced Lyrics |
| :---: | :---: |
| ![Audio & Playback Settings](screenshots/settings-profiles.png) | ![Synced Lyrics View](screenshots/lyrics-view.png) |

| Adaptive Loudness (ISO 226:2023) | Fade, Crossfade & Gapless |
| :---: | :---: |
| ![ISO 226:2023 Adaptive Loudness](screenshots/settings-iso226.png) | ![Fade, Crossfade & Gapless](screenshots/settings-transitions.png) |

---

## Highlights

- **Zero External Dependencies** — Built exclusively with Swift and Apple system frameworks (50 Swift files, ~33,200 lines of code including 65 unit tests).
- **Real-Time 64-Bit Audio Engine** — Custom inline `AUAudioUnit` (`StereoWidthAudioUnit`) hosting a zero-allocation, lock-free signal chain inside `AVAudioEngine`.
- **Dual-Mode Equalization** — Switch smoothly in real time between a **32-band 64-bit RBJ Minimum-Phase Parametric EQ** (with AutoEQ import) and a **2049-tap Type I Linear-Phase FIR EQ** powered by `Accelerate` overlap-add FFT convolution.
- **ISO 226:2023 Adaptive Loudness** — Equal-loudness contour compensation following the 3rd Edition standard, dynamically tracking app volume, CoreAudio system volume, and ReplayGain.
- **Bit-Perfect DAC & Automatic Sample Rate Switching** — CoreAudio Hog Mode, Integer Mode stream-format preference, hardware rate synchronization, and per-output device DSP profiles.
- **Poweramp-Style Tactile UI** — Dark matte DSP console featuring rotary knobs, right-click numeric entry dialogs, vertical PEQ faders, logarithmic frequency/Q dials, a live magnitude response graph, wave seekbar, swipeable artwork deck, and dynamic artwork-tinted backgrounds.
- **Folder-First Library & Smart Sync** — Hierarchical and flat folder browsing alongside Albums, Artists, All Songs, and SwiftData-backed Playlists with security-scoped folder bookmarks.
- **Synced Lyrics & Atomic Tag Editing** — Supports embedded lyrics, sidecar `.lrc`/`.srt` files, optional online lookup via LRCLIB, and atomic in-place tag editing for FLAC, Ogg Opus/Vorbis, and MP3.

---

## Supported Audio Formats

PowerampMac scans and plays the following extensions:

`flac` · `m4a` · `mp3` · `wav` · `wave` · `opus` · `ogg` · `oga`

### Metadata & Tag Read/Write Matrix

| Format | Playback & Metadata Extraction | ReplayGain Reading | Tag Editing (`AudioMetadataEditor`) |
| :--- | :--- | :--- | :--- |
| **FLAC** | AudioToolbox + AVAsset + Pure-Swift Vorbis/Picture parser | Vorbis Comments | Read / Atomic Write |
| **Ogg Opus / Vorbis (`.opus`, `.ogg`, `.oga`)** | Pure-Swift RFC 3533 / RFC 7845 parser (`OggOpusParser`) | Vorbis Comments + Opus R128 header output gain | Read / Atomic Write |
| **MP3** | AudioToolbox + AVAsset + Pure-Swift ID3v2 parser | ID3v2 `TXXX` frames | Read / Atomic Write (ID3v2) |
| **M4A / MP4 / ALAC** | AudioToolbox + AVAsset | iTunes Freeform (`----`) atoms | Read-Only Inspection |
| **WAV / WAVE** | AudioToolbox + AVAsset | ID3v2 `TXXX` frames | Read-Only |

---

## Real-Time 64-Bit DSP Signal Chain

Every audio buffer flows in-place through `StereoWidthDSPKernel` with zero heap allocations inside the render block, lock-free atomic state bridges, and smoothed parameter ramping:

```text
AVAudioPlayerNode
   │
   ▼
1. Stage 1 Pre-DSP Smoothed ReplayGain / Preamp Multiplier (all channels equally)
   │
   ▼
2. Pre-Allocated Lock-Free CrossfadeOverlapBuffer (optional Track A tail + Track B head blend)
   │
   ▼
3. 64-Bit EQ Engine (smooth ~12 ms fade-out / reset / fade-in mode switching)
   ├── Minimum-Phase: 64-Bit RBJ Transposed Direct Form II Parametric EQ + Tone Shelves
   └── Linear-Phase:  2049-Tap Type I FIR (4096-pt FFT, 2048-sample overlap-add)
   │
   ▼
4. 64-Bit ISO 226:2023 Adaptive Equal-Loudness Compensation (4-band damped Gauss-Newton fit)
   │
   ▼
5. Mid/Side Stereo Width (constant-power gain law) → Smoothed Mono Fold → L/R Balance Pan
   │
   ▼
6. True-Stereo 64-Bit Dattorro Plate Reverb
   │
   ▼
7. Sample-Accurate Post-Reverb Fade Envelope (half-cosine S-curve)
   │
   ▼
8. Downstream Float Master Volume (DVC headroom preservation)
   │
   ▼
9. Transparent 0 dBFS Channel-Linked Safety Limiter (bit-exact fast path below 0 dBFS)
```

### DSP Modules in Detail

#### Parametric EQ & Tone Controls (`ParametricEQDSP.swift`)
- **Up to 32 parametric bands**, `10 Hz – 24,000 Hz`, gain `±24 dB`, Q `0.1 – 20.0`, preamp `-24 dB – +12 dB`.
- **7 filter types**: `peaking`, `lowShelf`, `highShelf`, `lowPass`, `highPass`, `notch`, `bandPass`.
- **5 channel routing modes**: `stereo`, `mid`, `side`, `left`, `right`.
- **Independent Tone Shelves**: Bass shelf at `100 Hz` and Treble shelf at `10 kHz` (`±12 dB`, `Q = 0.7071`).
- **AutoEQ Support**: Built-in parser (`AutoEQParser.swift`) and paste sheet for importing AutoEQ headphone correction profiles.
- **Live Response Graph**: Real-time composite magnitude curve preview and preset management persisted via `UserDefaults` JSON.

#### Linear-Phase FIR EQ (`LinearPhaseEQDSP.swift`)
- Odd **Type I 2049-tap FIR** kernel providing an exact **1024-sample constant group delay**.
- **4096-point FFT** with a **2048-sample overlap-add hop size** powered by Apple's `Accelerate` framework.
- Lock-free double-buffered spectrum bridge prevents UI-to-audio thread contention.

#### ISO 226:2023 Adaptive Equal-Loudness (`ISO226LoudnessDSP.swift`)
- Implements **ISO 226:2023 (3rd Edition)** equal-loudness contours.
- Uses a deterministic **4-band damped Gauss-Newton RBJ biquad fitter** running in 64-bit TDF-II.
- **Compensation modes**: `quietOnly`, `bidirectional`, `loudOnly`.
- **Dynamic level tracking**: Combines app volume, live CoreAudio system volume (`SystemVolumeObserver`), and track ReplayGain metadata—or switches to manual SPL mode (`40–110 dB`).
- **Tunable parameters**: Calibration SPL (`70–130 dB`), program offset (`-30 – 0 dB`), reference phon (`60–95`), strength (`0–150%`), independent bass/treble enable & scaling (`0–150%`), max boost (`0–18 dB`), max cut (`-12–0 dB`), auto headroom, and smoothing (`10–250 ms`).

#### Mid/Side Stereo Width, Mono Fold & Balance (`StereoWidthDSP.swift`)
- Constant-power Mid/Side gain law over slider range `[-0.9, +0.9]` (unity at `0.0`), mapped cleanly from Poweramp-style normalized Stereo Expand `[0%, 100%]`.
- Live **Pearson stereo correlation** and smoothed post-DSP **Side/Mid ratio (dB)** telemetry.
- Smoothed mono fold applied prior to output L/R balance pan.

#### True-Stereo Dattorro Plate Reverb (`DattorroPlateReverbDSP.swift`)
- 64-bit plate reverb kernel with 7 parameters: `damp`, `filter`, `fade`, `preDelay`, `preDelayMix`, `size`, and `mix`.
- Includes built-in presets (**Daily Depth**, **Max Separation**), a custom preset store, and a flushable delay tank.

#### Channel-Linked Safety Limiter
- Bypasses cleanly with zero work when the signal stays at or below `0 dBFS`.
- Uses linked peak detection across all channels with a `50 ms` release envelope to prevent clipping without shifting the stereo image.

---

## Hardware Audio Output & Profiles

### Bit-Perfect DAC Mode (`BitPerfectDACManager.swift`)
- **CoreAudio Hog Mode** support for exclusive access to the active output device.
- **Physical Stream Format (Integer Mode)** preference when supported by the connected DAC.
- Live status model surfaced directly inside Settings.

### Automatic Sample Rate Switching (`SampleRateManager.swift`)
- Queries supported hardware sample rates and listens to CoreAudio device changes via `CoreAudioListenerBridge`.
- Automatically aligns the output device sample rate to match the active track and notifies the engine once settled.

### Per-Output Device Profiles (`OutputDeviceProfileManager.swift`)
- Tracks connected audio outputs by CoreAudio device identity.
- Saves and automatically restores **EQ**, **Stereo**, **Reverb**, and **DSP** snapshots per output device—with support for multiple named **sub-profiles** per device (e.g., open-back vs. IEM tuning).

---

## Playback Transitions, Gapless & ReplayGain

### Fade, Crossfade & Gapless (`PlaybackModels.swift`)
- **Auto-Advance Modes**: `gapless`, `noFade` (Cut), `fade` (`100–5,000 ms`), `crossfade` (`500–15,000 ms`).
- **Manual Track Change Modes**: `noFade` (Cut), `fade`, `crossfade` (`50–5,000 ms`).
- **Crossfade Curves**: `equalPower` and `linear`.
- **Smart Album Continuity**: `keepSameAlbumGapless` keeps consecutive tracks on the same album gapless even when fade or crossfade is enabled.
- **Silence & Length Guard**: Clamps crossfade duration to at most `40%` of the shorter track's duration.
- **Pre-Allocated Overlap Buffer**: `CrossfadeOverlapBuffer` holds up to `1,440,000` frames (`15 s` at 96 kHz, `30 s` at 48 kHz, `7.5 s` at 192 kHz) using lazily paged virtual memory.
- **Play/Pause/Stop & Seek Fades**: Configurable click-free half-cosine fades (`50–1,500 ms` play/pause/stop, `20–500 ms` seek).

### ReplayGain (`ReplayGainReader.swift`)
- Modes: `track`, `album`, `trackFallbackAlbum`, `albumFallbackTrack`.
- Separate preamps for tagged (`rgPreampDB`) and untagged (`untaggedPreampDB`) tracks.
- Optional peak-based clipping prevention and Opus R128 header output gain integration.
- Live gain breakdown surfaced in the UI and fed into ISO 226:2023 tracking.

---

## Library, Artwork & Lyrics

- **Persistence**: `SwiftData` models (`LibraryFolder`, `TrackRecord`, `PlaylistRecord`) store the library index and in-app playlists without modifying the user's music folders.
- **Folder Access**: `BookmarkManager` persists security-scoped bookmarks so added music directories remain accessible across launches under macOS App Sandbox.
- **Incremental Scanning**: `LibraryScanner` actor scans folders asynchronously with live progress reporting and force re-index support.
- **Navigation Views**:
  - `FolderHierarchyView` (nested directory browsing with breadcrumbs)
  - `FlatFoldersView` (all leaf folders flattened)
  - `AlbumsGridView` (smooth List ↔ Grid zooming)
  - `ArtistsListView`
  - `AllSongsView`
  - `PlaylistsView` (in-app SwiftData playlists)
- **Trackpad Pinch-to-Zoom Presentation**: Smoothly transitions between `Compact List`, `Large List`, `Grid`, and `Large Grid`.
- **Artwork Cache & Palette Extraction**: Actor-based `ArtworkCache` hashes keys via `CryptoKit`, caches resized thumbnails via `ImageIO`, and extracts a primary/secondary/accent hex palette for `DynamicArtworkBackground`.
- **Lyrics Resolution Priority (`LyricsService.swift` & `LRCLIBClient.swift`)**:
  1. Embedded lyrics (Vorbis comments, ID3v2 `SYLT`/`USLT`/`TXXX`, MP4 `©lyr`)
  2. Local sidecar `.lrc`
  3. Local sidecar `.srt`
  4. Online lookup via `https://lrclib.net/api` (with optional one-click save to sidecar `.lrc`)
- **System Integration**: `NowPlayingService` publishes track metadata, artwork, and playback state to macOS Control Center / `MediaPlayer`.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘P` | Play / Pause |
| `⌘→` | Next Track |
| `⌘←` | Previous Track |
| `⌘S` | Toggle Shuffle |
| `⌘R` | Cycle Repeat Mode (Off → All → One) |
| `⌘⇧O` | Add Music Folder… |
| `⌘⇧R` | Rescan Folders |

---

## Project Structure

```text
Powerampformac/
└── PowerampMac/
    ├── PowerampMac.xcodeproj/
    ├── PowerampMac/
    │   ├── PowerampMacApp.swift              # App entry point, SwiftData container, menu commands
    │   ├── Assets.xcassets/                  # App icon & accent color
    │   ├── Models/
    │   │   ├── LibraryFolder.swift           # SwiftData folder record
    │   │   ├── PlaybackModels.swift          # Enums, fade/crossfade settings, grouping & palette models
    │   │   ├── PlaylistRecord.swift          # SwiftData playlist record & item DTO
    │   │   └── TrackRecord.swift             # SwiftData track record, TrackItem, AudioFormatFormatter
    │   ├── State/
    │   │   ├── LibraryStore.swift            # Scanning, playlists, derived folder/album/artist views
    │   │   └── PlayerStore.swift             # Central playback, queue, DSP, DAC, lyrics & profile state
    │   ├── Services/
    │   │   ├── ArtworkCache.swift            # Actor-based artwork cache & palette sampler
    │   │   ├── AudioEnginePlayer.swift       # AVAudioEngine orchestration, gapless & transitions
    │   │   ├── AudioMetadataEditor.swift     # Atomic FLAC/Ogg/MP3 tag editor & MP4 inspector
    │   │   ├── AudioMetadataExtractor.swift  # AudioToolbox/AVAsset/Vorbis metadata extractor
    │   │   ├── AutoEQParser.swift            # AutoEQ parametric profile parser
    │   │   ├── BitPerfectDACManager.swift    # CoreAudio Hog Mode & Integer Mode manager
    │   │   ├── BookmarkManager.swift         # Security-scoped folder bookmarks
    │   │   ├── DattorroPlateReverbDSP.swift  # 64-bit true-stereo Dattorro plate reverb
    │   │   ├── ISO226LoudnessDSP.swift       # ISO 226:2023 curves, Gauss-Newton fitter & volume observer
    │   │   ├── LRCLIBClient.swift            # Online synced lyrics client & .lrc writer
    │   │   ├── LibraryScanner.swift          # Async incremental folder scanner actor
    │   │   ├── LinearPhaseEQDSP.swift        # Type I FIR designer & Accelerate overlap-add kernel
    │   │   ├── LyricsService.swift           # Embedded, .lrc & .srt lyrics loader
    │   │   ├── NowPlayingService.swift       # macOS MediaPlayer integration
    │   │   ├── OggOpusParser.swift           # Pure-Swift RFC 3533 / RFC 7845 Opus parser
    │   │   ├── OutputDeviceProfileManager.swift # Per-device DSP profile & sub-profile store
    │   │   ├── ParametricEQDSP.swift         # 32-band 64-bit RBJ TDF-II parametric EQ & tone shelves
    │   │   ├── ReplayGainReader.swift        # Multi-format ReplayGain & Opus R128 reader
    │   │   ├── SampleRateManager.swift       # Automatic hardware sample rate switching
    │   │   └── StereoWidthDSP.swift          # Inline AUAudioUnit, M/S width, crossfade slab & limiter
    │   └── Views/
    │       ├── MainWindowView.swift          # Adaptive split window shell
    │       ├── SettingsView.swift            # DAC, Profiles, ReplayGain, ISO 226, Fade, Lyrics & Cache UI
    │       ├── Components/
    │       │   ├── ArtworkImageView.swift
    │       │   ├── CollectionGridCards.swift
    │       │   ├── FormatBadgeView.swift
    │       │   └── TrackpadSwipeRepresentable.swift
    │       ├── Library/
    │       │   ├── FolderHierarchyView.swift
    │       │   ├── LibraryViews.swift
    │       │   ├── PlaylistsView.swift
    │       │   └── TrackRowView.swift
    │       └── NowPlaying/
    │           ├── DynamicArtworkBackground.swift
    │           ├── MetadataEditorSheet.swift
    │           ├── NowPlayingView.swift
    │           ├── PowerampDSPConsoleView.swift
    │           ├── PowerampNumericInputDialog.swift
    │           ├── PowerampRotaryKnob.swift
    │           ├── PowerampWaveSeekbar.swift
    │           ├── ReverbControlView.swift
    │           ├── StereoWidthControlView.swift
    │           ├── SwipeableArtworkDeck.swift
    │           └── SyncedLyricsView.swift
    ├── PowerampMacTests/
    │   ├── PowerampMacTests.swift            # 65 Swift Testing (@Test) unit tests
    │   └── sample.opus                       # Audio parser fixture
    └── PowerampMacUITests/
        └── PowerampMacUITests.swift          # UI test target
```

---

## Requirements & Building

### Requirements
- **macOS 15.0** or later (`MACOSX_DEPLOYMENT_TARGET = 15.0`)
- **Xcode** with Swift 5.0+ toolchain (last upgraded with Xcode 27.2 project format)
- **No external packages or CocoaPods/SPM dependencies required**

### Sandbox Capabilities
The app target is configured with:
- App Sandbox enabled (`ENABLE_APP_SANDBOX = YES`)
- Read-only Music folder access (`ENABLE_FILE_ACCESS_MUSIC_FOLDER = readonly`)
- Read/write user-selected files access (`ENABLE_USER_SELECTED_FILES = readwrite`)
- Outgoing network connections (`ENABLE_OUTGOING_NETWORK_CONNECTIONS = YES`) — used for LRCLIB lyrics lookups

### Build & Run
1. Open `PowerampMac/PowerampMac.xcodeproj` in Xcode.
2. Select the **PowerampMac** scheme and a macOS destination (**My Mac**).
3. Build and run with `⌘R`.

### Running Tests
Press `⌘U` in Xcode to execute the test suite (`PowerampMacTests` — 65 `@Test` cases covering the DSP kernels, audio parsers, ReplayGain, metadata editing, and transition logic, plus `PowerampMacUITests`).

---

## License

Released under the [MIT License](LICENSE). Copyright © 2026 Harshvardhan Banerjee.
