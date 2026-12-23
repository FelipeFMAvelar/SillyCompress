# SillyCompress <img src="icon-source.png" alt="SillyCompress logo" width="32" align="absmiddle">

> **Shrink videos without the fuss.** A small cross-platform Blood app built with `pkg/ui` that compresses a video down to a size you choose.

[![Build](https://github.com/FelipeFMAvelar/SillyCompress/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/FelipeFMAvelar/SillyCompress/actions/workflows/build.yml)

Pick a video, choose a target size, hit **Compress** — the smaller file appears right next to the original. Encoding is handled by `ffmpeg`/`ffprobe`, found beside the executable, inside the macOS app bundle, or on `PATH`. The UI, probing, planning, retries, progress and worker pipeline are all Blood.

<img src="screenshots/empty.png" alt="SillyCompress home screen" width="680" />

<img src="screenshots/loaded.png" alt="SillyCompress with a video loaded and a target size selected" width="680" />

<img src="screenshots/result.png" alt="SillyCompress showing a finished compression" width="680" />

---

## Contents

- [Features](#features)
- [Prebuilt builds](#prebuilt-builds)
- [Requirements](#requirements)
- [Usage](#usage)
- [How it works](#how-it-works)
- [Project structure](#project-structure)
- [Building](#building)
- [License](#license)

## Features

- **Simple input** — click to pick a video (`.movie` files) with the native file picker. (OS file drag-and-drop isn't exposed by `pkg/ui` 0.0.19 yet, so the app uses click-to-browse.)
- **Size you choose** — a slider with 10 / 16 / 20 / 25 / 50 MB presets, led by Discord's 20 MB and WhatsApp's 16 MB limits, with 20 MB always available and the rest capped just below the original file size.
- **A frame that fits the budget** — the picture steps down (1080p, 720p, 540p, …) and 60 fps becomes 30, because at these sizes those bits buy more than the pixels do. The frame you will get is shown before you press **Compress**.
- **Two ways to encode**:

  | Mode | Encoder | Best for |
  | --- | --- | --- |
  | **Fast** | `h264_videotoolbox` on macOS (Apple media engine), `h264_mf` on Windows (Media Foundation), `h264_v4l2m2m` on Linux (V4L2 hardware encoder, e.g. Asahi `apple-ave`), `libx264` `veryfast` fallback | Speed — usually done in seconds |
  | **Quality** | Two-pass `libx264`, `slow` preset | Sharpness at the same file size |

- **Live feedback** — progress bar, file details (size, duration, dimensions), and a result card showing how much smaller the file got and the frame it was encoded at.
- **No clutter** — **Show in Folder** reveals the output (Finder, Explorer, or your file manager); **New video** starts over. Problems show up as a clear error alert.

## Prebuilt builds

The [Build workflow](https://github.com/FelipeFMAvelar/SillyCompress/actions/workflows/build.yml) runs on every push and pull request (and from the **Actions** tab via **Run workflow**). Download the artifacts from the latest run:

| Platform | Artifact | Contents |
| --- | --- | --- |
| Linux x86_64 | `SillyCompress-linux-x86_64` | `SillyCompress` + static `ffmpeg` / `ffprobe` |
| macOS arm64 | `SillyCompress-macos-arm64` | `SillyCompress.app` with the icon and bundled tools |
| Windows x86_64 | `SillyCompress-windows-x86_64` | `SillyCompress.exe` + `ffmpeg.exe` / `ffprobe.exe` |

Pushing a tag like `v2.0.0` also publishes the artifacts on a GitHub Release. The macOS build is ad-hoc signed, so on first launch use **Open** from the Finder context menu if Gatekeeper blocks it. Windows support in Blood is experimental, so that job emits the app IR on Linux and links the Windows executable on the Windows runner.

## Requirements

- **Blood compiler 0.0.19+** and **Clang 16+** (for the native C dependencies of `pkg/ui`).
- **`ffmpeg` and `ffprobe`** — bundled automatically by the build scripts when available on `PATH` (or Homebrew on macOS); otherwise they can be on `PATH` at runtime or pointed to with the `SILLY_FFMPEG` / `SILLY_FFPROBE` environment variables. The CI artifacts include both tools.
- **macOS 15+**, **Windows**, or **Linux** with Wayland/X11 plus wgpu-native, HarfBuzz, FreeType, and Fontconfig headers available for native linking. macOS and Windows link their native UI shells automatically through `pkg/ui`.

## Usage

1. Launch `SillyCompress.app` on macOS, `SillyCompress.exe` on Windows, or `./SillyCompress` on Linux (or [build it](#building)).
2. Click the drop zone to pick a video.
3. Set **Target size** and choose **Fast** or **Quality**.
4. Click **Compress to _N_ MB**.
5. Use **Show in Folder** to locate the result, or **New video** to start again.

Outputs are named `<original>_silly_<N>MB.mp4` (`_hq` is added in Quality mode) and saved alongside the input. Your original file is never touched.

## How it works

```text
video → ffprobe (JSON) → bitrate budget → frame plan → ffmpeg (encode) → size check → output MP4
```

The UI stays thin: `pkg/ui` views handle interaction, while a long-lived worker thread runs the slow work off the UI thread and sends progress updates back to it.

| File | Role |
| --- | --- |
| `src/types.blood` | Shared types (`ProbeResult`, `Plan`, `SillyError`, modes), presets, formatting and output-name helpers |
| `src/state.blood` | UI state and messages |
| `src/planner.blood` | Bitrate budget and frame planner |
| `src/probe.blood` | `ffprobe` JSON parsing and rotation-aware metadata |
| `src/progress.blood` | `ffmpeg -progress` parsing |
| `src/tools.blood` | Locating `ffmpeg`/`ffprobe` (executable dir, macOS Frameworks, `PATH`, overrides) |
| `src/ffmpeg.blood` | Encoder selection, filter/argument construction, encode pipeline |
| `src/job.blood` | Worker thread command/update loop |
| `src/ui.blood` | View layout, widgets and styling |
| `src/app.blood` | `main` entry point, worker wiring and update handling |
| `src/*_tests.blood` | Unit, headless UI, and live ffmpeg integration tests |

### 1. Probe the source

When a file loads, `ffprobe` reports duration, dimensions, frame rate, rotation, and stream types as JSON. The app parses it in `probe.blood`, displays the details, and uses them to work out a bitrate budget and a frame size. A phone's portrait clip is stored sideways with a rotation matrix, so the app plans the displayed shape and lets `ffmpeg` turn the frames back while decoding.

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

Bits per pixel — not bitrate alone — decide whether a picture looks clean. The app picks the largest frame the budget can carry at 0.03 bits per pixel in Quality mode (0.035 in Fast, whose hardware encoder is less efficient per bit), never upscaling and never going above 1080p:

```text
frame rate  = min(source frame rate, 30)
pixels      = video bitrate / (frame rate × bits per pixel)
short side  = 1080 → 720 → 540 → 480 → 360 → 240, the first that fits
```

A 10 MB target for a minute of 1080p is ~0.02 bits per pixel if every pixel is kept — blocky and smeared. Spent on a 720p frame instead, it is ~0.04, which keeps enough detail to look clean at that bitrate: the same budget buys a sharper picture rather than a broken one. The frame the current target can afford is shown under the slider, so a smaller output is never a surprise.

### 4. Encode

The chosen frame arrives as one filter chain: `fps=N` when the frame rate drops, followed by `scale=W:H:flags=lanczos` when the picture shrinks (frame dropping runs first so the scaler only touches the frames that survive). Both modes write H.264 (`yuv420p`, `+faststart` MP4s; High profile on `libx264` and VideoToolbox), and strip the source metadata (rotation included, since it is baked into the frames).

**Fast** picks the best hardware encoder available for the platform — `h264_videotoolbox` on macOS, `h264_mf` on Windows, and `h264_v4l2m2m` on Linux — and falls back to `libx264` (`veryfast`) elsewhere or when the hardware encoder isn't available (it needs an NV12-capable V4L2 M2M device such as Asahi's `apple-ave`). Hardware average-bitrate encoding is imprecise, so after each encode the app checks the output size: if it is over budget, it keeps the frame size and tries again with the video and audio bitrates trimmed by `0.95 × (target / actual)` (up to four attempts). Still too big? You get an error rather than a misleading file.

**Quality** uses two-pass `libx264`:

1. **Pass 1** — `slow` preset, no audio, output discarded; analyzes the footage and writes a temporary pass log (mapped to 0–20% of the progress bar).
2. **Pass 2** — the same `slow` preset using that log, spending bits where they matter most (20–100% of the bar).

Both passes have to run the same preset: a quicker analysis makes the second pass miss the target by more than 10%, which is how a "Quality" file ends up over budget and uglier than it should be. If the result still overshoots, the app trims the bitrate and tries again, same as in Fast mode.

Temporary pass logs are removed even if encoding fails.

### 5. Report progress and errors

Both modes pass `-progress pipe:1` to ffmpeg. The worker reads `out_time_ms=` lines from stdout, divides by the known duration, and sends progress updates to the UI. Failures are surfaced as `SillyError` cases — missing tool, probe failure, encode failure, or target unreachable — and shown in an alert.

### 6. Find and bundle the tools

`tools.blood` looks for `ffmpeg` and `ffprobe` in this order:

1. `SILLY_FFMPEG` / `SILLY_FFPROBE` environment overrides.
2. Next to the executable.
3. `../Frameworks/` inside a macOS `.app` bundle.
4. `PATH` (including Homebrew paths during development).

The build scripts stage the tools when they can:

- **macOS** (`build.sh`): compiles the layered Icon Composer source in `AppIcon.icon` with `actool` when Xcode is available, copies Homebrew's `ffmpeg`/`ffprobe` and all their dylibs into `SillyCompress.app/Contents/Frameworks`, rewrites absolute install names to `@loader_path/...`, writes `Info.plist`, and ad-hoc signs the app. The result is self-contained and can be moved anywhere on an Apple Silicon Mac.
- **Linux** (`build.sh`): builds `./SillyCompress` and stages `dist/` with the binary plus `ffmpeg`/`ffprobe` from `PATH`. CI downloads a static GPL ffmpeg build into `PATH` first so the artifact is self-contained.
- **Windows** (`build.ps1`): builds `SillyCompress.exe` and stages `dist\` with the executable plus `ffmpeg.exe`/`ffprobe.exe` from `PATH`. CI downloads static Windows ffmpeg builds first.

If a tool is missing, the build still succeeds with a warning and the app falls back to `PATH` at runtime.

## Project structure

```text
src/
├── types.blood             Shared types, presets, formatting, output naming
├── state.blood             UI state and messages
├── planner.blood           Bitrate budget and frame planner
├── probe.blood             ffprobe JSON parsing and rotation handling
├── progress.blood          ffmpeg progress parsing
├── tools.blood             ffmpeg/ffprobe lookup and overrides
├── ffmpeg.blood            Encoder selection, args and encode pipeline
├── job.blood               Worker thread command/update loop
├── ui.blood                pkg/ui views and styling
├── app.blood               Entry point, worker wiring and update logic
├── pgo_train.blood         Deterministic PGO training workload
└── *_tests.blood           Unit tests
package.blood               Blood package manifest (deps: pkg/ui, pkg/ui.app)
package.lock                Locked dependency versions
build.sh                    macOS/Linux build helper (bundle/dist staging)
build.ps1                   Windows build helper (dist staging)
pgo-train.sh                Generates .pgo/silly.profdata for max-performance builds
.github/workflows/build.yml GitHub Actions build/test matrix and releases
screenshots/                Screenshots used in this README
AppIcon.icon/               Layered Icon Composer app icon (light, dark, clear, tinted)
icon.svg                    Flat preview of the icon artwork
icon-source.png             Flat icon used in the app header and README
```

## Building

```bash
./build.sh                  # macOS/Linux release build
./build.sh --dev            # debug/dev build
./build.sh --out PATH       # custom binary path
```

```powershell
.\build.ps1                 # Windows release build
.\build.ps1 -Dev            # debug/dev build
.\build.ps1 -Out SillyCompress.exe
```

Or invoke the compiler directly:

```bash
blood build silly.app.main -o SillyCompress
blood test
blood check
```

`blood build` defaults to a release build (`-O3`); pass `--dev` for a development build.

Release builds from `build.sh` / `build.ps1` are tuned for maximum performance:

- **Full LTO** across every Blood shard (`BLOOD_LTO=full` by default; override with `BLOOD_LTO=thin` or `off`).
- **PGO** is applied automatically when `.pgo/silly.profdata` exists. Generate it once per machine/compiler with `./pgo-train.sh` (Linux/macOS; needs `llvm-profdata`, or set `LLVM_PROFDATA=/path/to/llvm-profdata`, e.g. `BLOOD_LLVM_BIN` on NixOS). PGO/LTO cover the app and `ui` Blood code; `ui`'s native C shell and the prebuilt `std` archive are not instrumented.
- **Host CPU tuning**: on Linux/aarch64 Apple M-series hosts, release builds target `armv8.6-a+dotprod+lse+i8mm+bf16+sha3+aes+sha2+crc` (Clang's `native` resolves to a weaker generic target there). Other hosts stay at the target baseline; set `BLOOD_CPU=...` to override. A tuned binary is machine-specific, so build on each machine rather than sharing it.

On macOS, `./build.sh` produces both the root binary and `SillyCompress.app` with embedded tools. On Linux, the GUI needs Wayland or X11 plus the wgpu-native, HarfBuzz, FreeType, and Fontconfig headers; macOS and Windows link their native UI shells automatically through `pkg/ui`.

### Continuous integration

`.github/workflows/build.yml` builds and tests the app on every push and pull request:

- **Linux x86_64** — installs Blood 0.0.19, Clang 23, wgpu-native v29 and the Wayland/XKB/FreeType/HarfBuzz/Fontconfig headers on `ubuntu-24.04`, then runs `blood check`, `blood test`, and `./build.sh`.
- **macOS arm64** — installs Blood 0.0.19 and `ffmpeg` with Homebrew on `macos-15`, runs the checks, and bundles `SillyCompress.app` (icon, signing, embedded dylibs).
- **Windows x86_64** — emits the app's LLVM IR for the Windows target on Linux, then compiles the native `pkg/ui` Windows shards and links `SillyCompress.exe` with LLVM and the MSVC SDK on `windows-2025`.

Artifacts are uploaded from each job; tags matching `v*` also create a GitHub Release with the packaged builds.

## License

MIT — see [LICENSE](LICENSE).
