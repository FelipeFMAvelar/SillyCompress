# SillyCompress <img src="icon-source.png" alt="SillyCompress logo" width="32" align="absmiddle">

> **Shrink videos without the fuss.** A small native macOS app that compresses a video down to a size you choose.

Drop in a video, pick a target size, hit **Compress** — the smaller file appears right next to the original. Encoding is handled by `ffmpeg`/`ffprobe`, bundled inside the app, so there is nothing for the end user to install.

<img width="597" height="519" alt="image" src="https://github.com/user-attachments/assets/051f9265-f613-47cf-84f7-4009f326b370" />
<img width="599" height="651" alt="image" src="https://github.com/user-attachments/assets/c7a90855-6cdc-4a15-abe6-a700d4f2320f" />

---

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Usage](#usage)
- [How it works](#how-it-works)
- [Project structure](#project-structure)
- [Building](#building)
- [License](#license)

## Features

- **Simple input** — drag and drop a video, or click to browse (`.movie` files).
- **Size you choose** — a slider with 5 / 10 / 20 / 50 MB presets, always capped just below the original file size.
- **Two ways to encode**:

  | Mode | Encoder | Best for |
  | --- | --- | --- |
  | **Fast** | `h264_videotoolbox` (Apple hardware media engine) | Speed — usually done in seconds |
  | **Quality** | Two-pass `libx264`, `slow` preset | Sharpness at the same file size |

- **Live feedback** — progress bar, file details (size, duration, dimensions), and a result card showing how much smaller the file got.
- **No clutter** — "Show in Finder" reveals the output; "New video" starts over. Problems show up as a clear error alert.

## Requirements

- **macOS 26+** — the UI uses Liquid Glass SwiftUI APIs, and the bundle declares `LSMinimumSystemVersion` 26.0.
- **Swift 6.2 / Xcode 26** to build from source.
- **Homebrew `ffmpeg` and `ffprobe`** (Apple Silicon paths under `/opt/homebrew/bin`) to run `build.sh`, which embeds them in the app bundle.

## Usage

1. Launch `SillyCompress.app` (or [build it](#building)).
2. Drop a video onto the window, or click the drop zone to pick one.
3. Set **Target size** and choose **Fast** or **Quality**.
4. Click **Compress to _N_ MB**.
5. Use **Show in Finder** to locate the result, or **New video** to start again.

Outputs are named `<original>_silly_<N>MB.mp4` (`_hq` is added in Quality mode) and saved alongside the input. Your original file is never touched.

## How it works

```text
video → ffprobe (metadata) → bitrate budget → ffmpeg (encode) → size check → output MP4
```

The UI stays thin: SwiftUI views handle interaction, while a view model runs the slow work off the main thread and publishes progress back to it.

| File | Role |
| --- | --- |
| `App.swift` | `@main` entry point and window setup |
| `ContentView.swift` | All SwiftUI views and glass styling — no storyboard |
| `CompressViewModel.swift` | State (source, target, mode, progress, errors) and detached background tasks |
| `VideoCompressor.swift` | `ffprobe`/`ffmpeg` wrapper and the full encoding pipeline |

### 1. Probe the source

When a file loads, `ffprobe` reports duration, dimensions, and stream types as JSON. The app parses it with `JSONSerialization`, displays the details, and uses the duration to work out a bitrate budget.

### 2. Compute the bitrate budget

With 1 MB treated as 1,000,000 bytes, the encoder works backwards from the requested size:

```text
total bitrate  = (target bytes × 8) / duration in seconds
audio bitrate  = min(128 kbps, 18% of total)    # only when audio exists
video bitrate  = (total − audio) × safety factor
```

The safety factor leaves room for container overhead: `0.90` in Fast mode, `0.965` in Quality mode. A floor of 80 kbps keeps tiny targets from collapsing.

### 3. Encode

**Fast** uses `h264_videotoolbox` (High profile, `yuv420p`) plus AAC audio when present, and writes `+faststart` MP4s. Hardware average-bitrate encoding is imprecise, so after the first pass the app checks the output size: if it is over budget, it scales the bitrate by `0.88 × (target / actual)` and retries once. Still too big? You get an error rather than a misleading file.

**Quality** uses two-pass `libx264`:

1. **Pass 1** — `medium` preset, no audio, output to `/dev/null`; analyzes the footage and writes a temporary pass log (mapped to 0–20% of the progress bar).
2. **Pass 2** — `slow` preset, using that log to spend bits where they matter most (20–100% of the bar).

Temporary pass logs are removed via `defer`, even if encoding fails.

### 4. Report progress and errors

Both modes pass `-progress pipe:1` to ffmpeg. The app reads `out_time_ms=` lines from stdout, divides by the known duration, and updates the progress bar. Stderr is discarded; failures are surfaced as `SillyError` cases — missing tool, probe failure, encode failure, or target unreachable — and shown in an alert.

### 5. Bundle the tools

`Tools` looks for `ffmpeg` and `ffprobe` in `Contents/Frameworks/` of the app bundle first, falling back to Homebrew paths for development. `build.sh` assembles that bundle: it builds the Swift binary, generates the icon from `icon.svg` (`qlmanage` → `render_icon.swift` → `sips` → `iconutil`), copies the Homebrew binaries and all their dylibs into `Contents/Frameworks`, rewrites absolute install names to `@loader_path/...`, writes `Info.plist`, ad-hoc signs the app, and verifies the bundled ffmpeg runs. The result is self-contained and can be moved anywhere on an Apple Silicon Mac.

## Project structure

```text
Sources/SillyCompress/
├── App.swift               App entry point / window
├── ContentView.swift       SwiftUI views and styling
├── CompressViewModel.swift UI state and background tasks
└── VideoCompressor.swift   ffprobe + ffmpeg encoding pipeline
build.sh                    Builds the self-contained .app bundle
render_icon.swift           Icon transparency helper
icon.svg                    Source artwork for the app icon
Package.swift               Swift package manifest (macOS 26, Swift 6.2)
```

## Building

```bash
./build.sh
```

This creates `SillyCompress.app` in the repository root with ffmpeg and ffprobe embedded. For development, `swift build -c release` also works — the app will fall back to Homebrew's tools.

## License

MIT — see [LICENSE](LICENSE).
