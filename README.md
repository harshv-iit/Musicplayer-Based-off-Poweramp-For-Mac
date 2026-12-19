# PowerampMac

A native macOS audiophile music player inspired by Poweramp, built entirely in Swift with SwiftUI, SwiftData, Accelerate (`vDSP`), CoreAudio, and a custom in-process 64-bit real-time DSP engine.

> **Disclaimer — Read This First**
>
> **This project is vibecoded.** It works for my own setup, and I'm sharing it as-is, **not** as a battle-tested commercial app.
>
> - **Untested across diverse hardware:** This has **not** been tested across different Mac models, macOS versions, external USB/Bluetooth DACs, audio interfaces, HDMI/fixed-volume outputs, multi-channel devices, or weird/corrupted media libraries.
> - **Use at your own risk (especially with headphones):** It includes ReplayGain boosts, parametric EQ, ISO 226 loudness compensation, reverb, and a 0 dBFS safety limiter—turn your volume down before trying a new audio device or toggling DSP features.
> - **Debugging & contributions:** If something crashes, glitches, sounds wrong, or fails to build on your machine, **it's on you to debug it, open a PR, or file a detailed issue letting me know** (macOS version, audio output device, file format, sample rate, and repro steps).

---

## Summary

PowerampMac is a local-library music player for macOS focused on folder-first browsing, bit-accurate format handling, and a Poweramp-style dark matte DSP console. Rather than routing audio through `AVAudioEngine`'s default `mainMixerNode`, playback runs directly through a custom lock-free, in-process `AUAudioUnit`:

```text
AVAudioPlayerNode ──▶ StereoWidthAudioUnit (64-bit DSP) ──▶ outputNode
```

It skips `mainMixerNode` completely, dynamically requests matching hardware sample rates from CoreAudio, and runs all DSP state transitions through lock-free atomics and pre-allocated buffers (zero heap allocations or locks on the audio render thread).

---

## Features

### Real-Time 64-Bit DSP Signal Chain
Every stage inside `StereoWidthDSPKernel` runs in strict gain-staging order with bit-exact bypass fast paths when disabled:

1. **Stage 1 — ReplayGain 2.0 & Opus R128 Preamp**
   - Normalizes to **−18 LUFS** with Track, Album, `Track → Album`, and `Album → Track` fallback modes.
   - Pure-Swift tag readers for **FLAC**, **Ogg Vorbis**, **Opus**, **ID3v2.2 / v2.3 / v2.4** (`TXXX`, including unsynchronisation, extended headers, UTF-16/UTF-8/Latin-1), and **MP4 / M4A** freeform (`----`) atoms.
   - **RFC 7845 Opus handling:** Prefers `R128_*_GAIN` (Q7.8, automatic **+5.0 dB** shift from −23 LUFS → −18 LUFS) and applies `OpusHead.output_gain` once to compensate for `AVAudioFile` ignoring it on macOS.
   - Separate **RG Preamp** and **No-RG (Untagged) Preamp** sliders (±16 dB) with optional **Peak Clipping Prevention** (`≤ −20·log10(peak)`).
   - Live Stage 1 math readout in Settings (tag, user preamp, peak, clamp, net dB, and linear multiplier).

2. **Zero-Mixer Overlapping Crossfade & Gapless Engine**
   - Pre-allocated lock-free `CrossfadeOverlapBuffer` (up to 1.44M frames/channel — **15s @ 96 kHz**) lazily backed via `calloc` so unused capacity doesn't bloat resident RAM.
   - Configurable **Auto-Advance** (`Gapless`, `Cut`, `Fade`, `Crossfade`) and **Manual Track Change** (`Cut`, `Fade`, `Crossfade`).
   - **Equal Power** (`cos`/`sin`) and **Linear** crossfade curves.
   - **Keep same album gapless** rule (matches album + album artist/artist).
   - **40% duration safety guard** so short interludes aren't swallowed by long crossfades.
   - Gracefully falls back to **Fade-Out → Native Rate Switch → Fade-In** when crossfading tracks with mismatched sample rates or channel counts.

3. **64-Bit Parametric EQ & Independent Tone Shelves**
   - Up to **32 parametric bands** using 64-bit Double Transposed Direct Form II RBJ biquads.
   - Filter types: **Peaking (`PK`)**, **Low Shelf (`LS`)**, **High Shelf (`HS`)**, **Low Pass (`LP`)**, **High Pass (`HP`)**, **Notch (`NO`)**, and **Band Pass (`BP`)**.
   - Per-band channel routing: **`L+R`**, **`M` (Mid)**, **`S` (Side)**, **`L`**, **`R`** (M/S matrix computed only when an M/S band is active).
   - Per-band bypass, color cycling, lock, and delete, plus pinned EQ Preamp fader (−24 to +12 dB) and **live magnitude response graph** (`20 Hz – 20 kHz`).
   - **Independent Tone stage:** Bass (`100 Hz` low shelf) & Treble (`10 kHz` high shelf), ±12 dB.
   - **AutoEQ / Equalizer APO `.txt` importer** (paste text or pick file) supporting `Preamp:`, `ON`/`OFF`, comments, Unicode minus (`−`), and warnings for unrecognized lines.
   - Built-in `Flat` preset + custom local preset save/rename/delete.

4. **Stage 3 — ISO 226:2023 Adaptive Equal-Loudness Compensation**
   - Implements official **ISO 226:2023 (3rd Edition)** 29-band contours (`20 Hz – 12.5 kHz`) using Formula (1).
   - Deterministic **4-band damped Gauss-Newton RBJ biquad fitter** (`60 Hz` LS, `220 Hz` PK, `3.15 kHz` PK, `10 kHz` HS) with weighted 1 kHz anchor, 16 kHz anchor, Nyquist safety, and 64-point peak overshoot scan.
   - Live **CoreAudio system volume observer** with hot-plug device rebinding and debouncing (priority: `VolumeDecibels` → `VolumeScalarToDecibels` → scalar fallback), plus tracking toggles for app volume, system volume, ReplayGain delta, or manual SPL override.
   - Modes: **Quiet Only**, **Bidirectional**, **Loud Only**.
   - Independent Bass/Treble enable & scale (0–150%), Strength (0–150%), Calibration SPL, Program Offset, Reference Phon, Smoothing (10–250 ms), Max Boost/Cut clamps.
   - **Auto-headroom protection** (strictly excluded from SPL estimation to prevent feedback/oscillation).
   - Live curve preview (dashed ISO target vs. solid fitted 4-band response) and SPL formula readout.

5. **Mid/Side Stereo Expand, Balance & Mono**
   - `vDSP`-vectorized constant-power Mid/Side widening (`0% – 100%`) with quick M/S bypass (right-click the top-bar `DSP` pill).
   - Live post-DSP telemetry (**Pearson correlation `r`** & **Side/Mid ratio in dB**) shown separately from the **target knob M/S gain law**.
   - Smoothed **Mono fold** and **L/R Balance** (`−1.00` to `+1.00`).

6. **True-Stereo 64-Bit Dattorro (1997) Plate Reverb**
   - Independent L/R pre-delay, bandwidth filter, and 4-stage input allpass diffusers (**no mono-summing**).
   - Cross-coupled figure-8 tank scaled from the 29,761 Hz reference clock with quadrature LFO modulation and Catmull-Rom cubic delay interpolation.
   - Pre-allocated up to **384 kHz**.
   - 7 controls: `Damp`, `Filter`, `Fade`, `Pre-Delay`, `Pre-Delay Mix`, `Size`, `Mix`.
   - Click-free 4 ms tank flush on seek/track switch that mutes new excitation during fade-out so new transients stay intact.
   - Built-in presets (`Daily Depth`, `Max Separation`) + custom local presets.

7. **Post-Reverb Fade Envelope, DVC Headroom & Safety Limiter**
   - Sample-accurate half-cosine S-curve fades for **Play / Pause / Stop** and **Seek** (with smooth mid-fade reversal if you resume during a pause fade).
   - Master float volume applied **downstream** of DSP to preserve headroom.
   - **Channel-linked 0 dBFS safety limiter** using `nextafterf` so rounding can't exceed `1.0`.

### Automatic Hardware Sample-Rate Switching
- Listens for output device hot-plugs and available nominal rate changes via CoreAudio.
- Smart rate selection with no artificial upper ceiling:
  1. Exact match (discrete or inside a continuous range)
  2. Smallest exact integer multiple (e.g. `44.1 kHz → 88.2 kHz`, not `96 kHz`)
  3. Nearest higher supported rate
  4. Largest exact integer divisor if above the DAC ceiling, else max supported rate

### Audio Formats & Metadata Parsing
- Supported extensions: **`.flac`**, **`.m4a`** (ALAC / AAC), **`.mp3`**, **`.wav` / `.wave`**, **`.opus`**, **`.ogg` / `.oga`**.
- **Pure-Swift RFC 7845 Ogg Opus parser:** Handles multi-page `OpusTags` (including multi-MB embedded cover art across hundreds of pages) and backward tail-window scanning with page-boundary verification for exact `(lastValidGranulePos - preSkip) / 48000.0` duration.
- **FLAC** `STREAMINFO`, `VORBIS_COMMENT`, and `PICTURE` header probing.
- **AudioToolbox** + **`AVURLAsset`** metadata probing with filename fallback (`01 - Track Title.ext`).
- Embedded artwork fallback order: Vorbis/FLAC picture → `AVURLAsset` artwork → sidecar image (`trackname.jpg/png/webp`) → folder cover (`cover`, `folder`, `front`, `album`, `artwork`).

### Library, Playlists & Caching
- **Views:** Folder Hierarchy (responsive 4-tier collapsing breadcrumbs), Flat Folders, Albums, Artists, All Songs, and Playlists.
- **SwiftData persistence** using immutable `Sendable` value-type snapshots (`TrackRecord → TrackItem`, `PlaylistRecord → PlaylistItem`) across UI, queue, and audio threads.
- **Security-scoped bookmarks** so root music folder permissions survive app restarts.
- **Incremental background scanner** (`@ModelActor`, bounded concurrency of 6) with automatic parser-version upgrade rescans.
- **Private in-app playlists** (never writes files into your music folders).
- **Search & sorting** for both tracks (`Track #`, `Title`, `Filename`, `Artist`, `Album`, `Duration`, `Date Modified`, `Quality`) and collections (`Name`, `Track Count`, `Date Modified`).
- **Presentation modes:** `Compact List`, `Large List`, `Grid`, `Large Grid` with smooth **trackpad pinch-to-zoom** scaling.
- **SHA-256 deduplicated artwork cache** (1024px full / 240px thumbnails) with automatic dynamic color palette extraction.
- **Cached waveform peaks** (quantized `UInt8` bars) with instant deterministic placeholder waveforms while real peaks compute in the background.

### Synced & Embedded Lyrics
- Priority: **embedded lyrics first** → matching sidecar **`.lrc` / `.srt`** file fallback (exact stem, case-insensitive, language suffix like `.en.lrc`, stripped track number, or track title).
- Embedded support:
  - **FLAC / Ogg Vorbis / Opus:** `SYNCEDLYRICS`, `LYRICS`, `UNSYNCEDLYRICS`
  - **MP3 / WAV / AIFF:** ID3v2.3 / v2.4 `SYLT`, `USLT`, `TXXX`
  - **M4A / ALAC / MP4:** `©lyr`
- Supports enhanced LRC (strips inline word timestamps), `[offset:±ms]`, SRT formatting tag stripping, and plain unsynced text.
- Tap-to-seek on synced lines, **pinch-to-resize** lyrics font, optional source badge (`Embedded`, `.lrc`, `.srt`).

### Native macOS UI & Tactile Controls
- Dynamic artwork-tinted background + swipeable **3D-tilting artwork deck** (swipe `←`/`→` to skip with peeking adjacent artwork, swipe `↑` for lyrics, swipe `↓` to dismiss).
- Interactive `Canvas` **waveform seekbar** with hover preview tint, floating timestamp pill, and clickable remaining/total time toggle.
- **Poweramp-matched rotary knobs:** vertical drag, `Shift` + drag for fine control, double-click to reset, scroll-wheel fine adjustment.
- **Direct right-click numeric entry modal:** right-click (or `Ctrl`-click) any knob readout, preamp/gain fader readout, or Settings slider value pill to type an exact value (accepts optional unit suffixes like `%`, `dB`, `ms`, `Hz`)—no macOS context menu popping up.
- Live DSP console signal-chain status strip (`RG`, `DVC`, `EQ`, `TONE`, `ISO`, `LMT`, `STX`, `REV`, `MONO`, `BAL`) with active orange warnings for limiting, RG clipping clamps, and ISO headroom pull-down.
- Responsive split pane with drag divider and auto-collapsing sidebar (`200pt` → `54pt` compact rail).
- Full **`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`** support for macOS media keys, Control Center, and Lock Screen scrubbing.

---

## Keyboard & Trackpad Controls

| Action | Shortcut / Gesture |
| --- | --- |
| Play / Pause | `Space` (outside text fields) or `⌘P` |
| Previous / Next Track | `⌘←` / `⌘→` or two-finger swipe `←`/`→` on artwork |
| Shuffle | `⌘S` |
| Cycle Repeat Mode | `⌘R` |
| Toggle Lyrics | `⌘L` or two-finger swipe `↑` on artwork (`↓` to close) |
| Toggle M/S Stereo Bypass | Right-click the `DSP` pill in the Now Playing top bar |
| Exact Numeric Input | Right-click (or `Ctrl`-click) any DSP/Settings value readout |
| Fine Knob Adjustment | Hold `Shift` while dragging or scrolling on a knob |
| Reset Knob / Fader | Double-click |
| Zoom Library (List ↔ Grid) | Two-finger pinch in the library pane |
| Resize Lyrics Text | Two-finger pinch in the lyrics view |
| Navigate Back | Two-finger horizontal swipe in drill-down views |
| Add Music Folder | `⇧⌘O` |
| Rescan Folders | `⇧⌘R` |
| Open Settings | `⌘,` |
| Close DSP Console / Dialog | `Esc` |

---

## Project Structure

```text
PowerampMac/
├── PowerampMacApp.swift            # App entry point, SwiftData container, menus & Settings scene
├── models/
│   ├── LibraryFolder.swift         # SwiftData model for root folders & security-scoped bookmarks
│   ├── PlaybackModels.swift        # Tabs, repeat/fade/crossfade enums, sort/view modes, groups
│   ├── PlaylistRecord.swift        # SwiftData playlist model + Sendable PlaylistItem snapshot
│   └── TrackRecord.swift           # SwiftData track model + Sendable TrackItem + format helpers
├── services/
│   ├── ArtworkCache.swift          # Actor-based SHA-256 disk/memory cache & palette extractor
│   ├── AudioEnginePlayer.swift     # AVAudioEngine graph, gapless/fade/crossfade orchestration
│   ├── AudioMetadataExtractor.swift# AudioToolbox, AVURLAsset, FLAC/Opus probes & waveform peaks
│   ├── BookmarkManager.swift       # macOS security-scoped bookmark lifecycle manager
│   ├── DattorroPlateReverbDSP.swift# True-stereo 64-bit Jon Dattorro (1997) plate reverb
│   ├── ISO226LoudnessDSP.swift     # ISO 226:2023 model, CoreAudio vol observer, Gauss-Newton fitter
│   ├── LibraryScanner.swift        # @ModelActor incremental folder indexer (concurrency = 6)
│   ├── LyricsService.swift         # Embedded + sidecar .lrc / .srt parser
│   ├── NowPlayingService.swift     # MPNowPlayingInfoCenter & MPRemoteCommandCenter bridge
│   ├── OggOpusParser.swift         # RFC 7845 Ogg Opus multi-page tag & exact granule parser
│   ├── ParametricEQDSP.swift       # 32-band 64-bit RBJ TDF-II PEQ + Tone shelves + presets
│   ├── AutoEQParser.swift          # Equalizer APO / AutoEQ .txt parser
│   ├── ReplayGainReader.swift      # RG 2.0 & Opus R128 reader (FLAC/Ogg/Opus/ID3v2/MP4)
│   ├── SampleRateManager.swift     # Automatic CoreAudio DAC sample-rate matcher
│   └── StereoWidthDSP.swift        # Custom AUAudioUnit, CrossfadeOverlapBuffer, M/S, limiter
├── state/
│   ├── LibraryStore.swift          # @Observable library, folders, playlists & derived views
│   └── PlayerStore.swift           # @Observable playback, queue, DSP settings & telemetry
└── views/
    ├── ArtworkImageView.swift
    ├── CollectionGridCards.swift
    ├── DynamicArtworkBackground.swift
    ├── FolderHierarchyView.swift
    ├── FormatBadgeView.swift
    ├── LibraryViews.swift
    ├── MainWindowView.swift
    ├── NowPlayingView.swift
    ├── PlaylistsView.swift
    ├── PowerampDSPConsoleView.swift
    ├── PowerampNumericInputDialog.swift
    ├── PowerampRotaryKnob.swift
    ├── PowerampWaveSeekbar.swift
    ├── ReverbControlView.swift
    ├── SettingsView.swift
    ├── StereoWidthControlView.swift
    ├── SyncedLyricsView.swift
    ├── TrackpadSwipeRepresentable.swift
    └── TrackRowView.swift
```

---

## Requirements & Building

- **macOS 15+** (uses Swift's `Synchronization` module for lock-free `Atomic` state)
- **Xcode** with Swift 6 concurrency support
- No external package dependencies — pure Apple frameworks (`SwiftUI`, `SwiftData`, `AVFoundation`, `AudioToolbox`, `CoreAudio`, `Accelerate`, `MediaPlayer`, `CryptoKit`, `Synchronization`, `AppKit`)

### Build
1. Open the `.xcodeproj` in Xcode.
2. Select your Mac as the run destination and ensure signing is set to your local team (or ad-hoc/personal team).
3. Press **`⌘R`** to build and run.
4. Click **`+`** next to **Root Folders** (or press **`⇧⌘O`**) to index a music folder.

---

## Known Limitations / Notes

- **Vibecoded caveats apply:** Bugs, edge cases with unusual DACs/aggregate devices, or subtle audio quirks may exist—especially on setups I haven't personally tested.
- **Tempo / pitch time-stretching** is currently an intentionally dimmed `Tempo · Soon` placeholder in the Stereo / Output tab.
- **Ogg Vorbis duration/codec details** depend on macOS CoreAudio support for playback.
- **`⌘←` / `⌘→` shortcuts** are bound globally in the Playback menu and may intercept standard line-jump cursor shortcuts while typing in text fields.
- **Feedback / fixes:** Found a bug or made it work better on your hardware? Please open an issue with full details or submit a PR!

---

## License

MIT License
