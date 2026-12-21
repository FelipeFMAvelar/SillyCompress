# SillyCompress <img src="icon-source.png" alt="SillyCompress logo" width="32" align="absmiddle">

> **Shrink videos without the fuss.** A small native macOS app that compresses a video down to a size you choose.

Drop in a video, pick a target size, hit **Compress** — the smaller file appears right next to the original. Encoding is handled by `ffmpeg`/`ffprobe`, bundled inside the app, so there is nothing for the end user to install.

<img width="707" height="646" alt="image" src="https://github.com/user-attachments/assets/82834162-946f-4bb1-9950-e887531d9687" />
<img width="714" height="649" alt="image" src="https://github.com/user-attachments/assets/285014f0-1bf2-42ff-b2de-21debc9561d9" />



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
- **Size you choose** — a slider with 10 / 16 / 20 / 25 / 50 MB presets, led by Discord's 20 MB and WhatsApp's 16 MB limits, with 20 MB always available and the rest capped just below the original file size.
- **A frame that fits the budget** — the picture steps down (1080p, 720p, 540p, …) and 60 fps becomes 30, because at these sizes those bits buy more than the pixels do. The frame you will get is shown before you press **Compress**.
- **Two ways to encode**:

  | Mode | Encoder | Best for |
  | --- | --- | --- |
  | **Fast** | `h264_videotoolbox` (Apple hardware media engine) | Speed — usually done in seconds |
  | **Quality** | Two-pass `libx264`, `slow` preset | Sharpness at the same file size |

- **Live feedback** — progress bar, file details (size, duration, dimensions), and a result card showing how much smaller the file got and the frame it was encoded at.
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
video → ffprobe (metadata) → bitrate budget → frame size → ffmpeg (encode) → size check → output MP4
```

The UI stays thin: SwiftUI views handle interaction, while a view model runs the slow work off the main thread and publishes progress back to it.

| File | Role |
| --- | --- |
| `App.swift` | `@main` entry point and window setup |
| `ContentView.swift` | All SwiftUI views and glass styling — no storyboard |
| `CompressViewModel.swift` | State (source, target, mode, progress, errors) and detached background tasks |
| `VideoCompressor.swift` | `ffprobe`/`ffmpeg` wrapper, the frame planner, and the full encoding pipeline |

### 1. Probe the source

When a file loads, `ffprobe` reports duration, dimensions, frame rate, rotation, and stream types as JSON. The app parses it with `JSONSerialization`, displays the details, and uses them to work out a bitrate budget and a frame size. A phone's portrait clip is stored sideways with a rotation matrix, so the app plans the displayed shape and lets `ffmpeg` turn the frames back while decoding.

### 2. Compute the bitrate budget

With 1 MB treated as 1,000,000 bytes, the encoder works backwards from the requested size:

```text
total bitrate  = (target bytes × 8) / duration in seconds
audio bitrate  = 128 / 96 / 64 kbps by budget    # only when audio exists
                 capped at 18% of the total
video bitrate  = (total − audio) × safety factor
```

The safety factor leaves room for container overhead: `0.90` in Fast mode, `0.965` in Quality mode. A floor of 60 kbps keeps tiny targets from collapsing.

### 3. Fit the frame to the budget

Bits per pixel — not bitrate alone — decide whether a picture looks clean. The app picks the largest frame the budget can carry at 0.08 bits per pixel in Quality mode (0.10 in Fast, whose hardware encoder is less efficient per bit), never upscaling and never going above 1080p:

```text
frame rate  = min(source frame rate, 30)
pixels      = video bitrate / (frame rate × bits per pixel)
short side  = 1080 → 720 → 540 → 480 → 360 → 240, the first that fits
```

A 10 MB target for a minute of 1080p is ~0.04 bits per pixel if every pixel is kept — blocky and smeared. Spent on a 480p frame instead, it is ~0.10, which is clean: the same budget buys a smaller picture rather than a broken one. The frame the current target can afford is shown under the slider, so a smaller output is never a surprise.

### 4. Encode

The chosen frame arrives as one filter chain: `scale=W:H:flags=lanczos` when the picture shrinks, and `fps=N` when the frame rate drops. Both modes write High-profile H.264, `yuv420p`, `+faststart` MP4s, and strip the source metadata (rotation included, since it is baked into the frames).

**Fast** uses `h264_videotoolbox`. Hardware average-bitrate encoding is imprecise, so after each encode the app checks the output size: if it is over budget, it keeps the frame size and tries again with the video and audio bitrates trimmed by `0.95 × (target / actual)` (up to four attempts). Still too big? You get an error rather than a misleading file.

**Quality** uses two-pass `libx264`:

1. **Pass 1** — `slow` preset, no audio, output to `/dev/null`; analyzes the footage and writes a temporary pass log (mapped to 0–20% of the progress bar).
2. **Pass 2** — the same `slow` preset using that log, spending bits where they matter most (20–100% of the bar).

Both passes have to run the same preset: a quicker analysis makes the second pass miss the target by more than 10%, which is how a "Quality" file ends up over budget and uglier than it should be. If the result still overshoots, the app trims the bitrate and tries again, same as in Fast mode.

Temporary pass logs are removed via `defer`, even if encoding fails.

### 5. Report progress and errors

Both modes pass `-progress pipe:1` to ffmpeg. The app reads `out_time_ms=` lines from stdout, divides by the known duration, and updates the progress bar. Stderr is discarded; failures are surfaced as `SillyError` cases — missing tool, probe failure, encode failure, or target unreachable — and shown in an alert.

### 6. Bundle the tools

`Tools` looks for `ffmpeg` and `ffprobe` in `Contents/Frameworks/` of the app bundle first, falling back to Homebrew paths for development. `build.sh` assembles that bundle: it builds the Swift binary, compiles the layered Icon Composer source in `AppIcon.icon` with `actool` (producing `Assets.car` with the default, dark, clear and tinted appearances plus a fallback `AppIcon.icns`), exports the flattened default appearance as `Logo.png` and `icon-source.png` with Icon Composer's `ictool`, copies the Homebrew binaries and all their dylibs into `Contents/Frameworks`, rewrites absolute install names to `@loader_path/...`, writes `Info.plist`, ad-hoc signs the app, and verifies the bundled ffmpeg runs. The result is self-contained and can be moved anywhere on an Apple Silicon Mac.

## Project structure

```text
Sources/SillyCompress/
├── App.swift               App entry point / window
├── ContentView.swift       SwiftUI views and styling
├── CompressViewModel.swift UI state and background tasks
└── VideoCompressor.swift   ffprobe + ffmpeg encoding pipeline
build.sh                    Builds the self-contained .app bundle
AppIcon.icon/               Layered Icon Composer app icon (light, dark, clear, tinted)
icon.svg                     Flat preview of the icon artwork
Package.swift               Swift package manifest (macOS 26, Swift 6.2)
```

## Building

```bash
./build.sh
```

This creates `SillyCompress.app` in the repository root with ffmpeg and ffprobe embedded. For development, `swift build -c release` also works — the app will fall back to Homebrew's tools.

## License

MIT — see [LICENSE](LICENSE).
