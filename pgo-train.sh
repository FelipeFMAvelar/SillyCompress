#!/usr/bin/env bash
# Generates a PGO profile for SillyCompress's Blood code and writes it to
# .pgo/silly.profdata. build.sh / build.ps1 pick that profile up automatically
# on the next release build.
#
# The profile is toolchain- and platform-specific: regenerate it on each machine
# (and after significant code changes). It covers the app + ui Blood packages;
# the prebuilt std archive and native C shells are not instrumented.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PGO="$DIR/.pgo"
RAW="$PGO/raw"

export BLOOD_LTO="${BLOOD_LTO:-full}"
unset BLOOD_PGO_USE || true
unset BLOOD_PGO_GENERATE || true

if [ -z "${BLOOD_CPU:-}" ] && [ "$(uname -s)" = "Linux" ] && [ "$(uname -m)" = "aarch64" ] &&
   grep -qi "model name[[:space:]]*: Apple M5" /proc/cpuinfo 2>/dev/null; then
  export BLOOD_CPU="-march=armv8.6-a+dotprod+lse+i8mm+bf16+sha3+aes+sha2+crc"
fi

rm -rf "$RAW"
mkdir -p "$RAW"

echo "==> Building PGO training workload"
blood build silly.pgo_train.main -o "$PGO/train-bin" --release --opt 3 --pgo "generate=$RAW"

echo "==> Building instrumented SillyCompress"
blood build silly.app.main -o "$PGO/app-train" --release --opt 3 --pgo "generate=$RAW"

echo "==> Running training workload"
LLVM_PROFILE_FILE="$RAW/train-%p-%m.profraw" "$PGO/train-bin"

echo "==> Running instrumented app headlessly for main-loop profile data"
run_app() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 30 "$@"
  else
    "$@"
  fi
}
if LLVM_PROFILE_FILE="$RAW/app-%p-%m.profraw" run_app "$PGO/app-train" \
    --headless-render "$PGO/headless.png" --frames 30 >/dev/null 2>&1; then
  :
else
  echo "warning: headless app training run did not complete; using workload profile only" >&2
fi

prof="${LLVM_PROFDATA:-}"
if [ -z "$prof" ] && [ -n "${BLOOD_LLVM_BIN:-}" ] && [ -x "$BLOOD_LLVM_BIN/llvm-profdata" ]; then
  prof="$BLOOD_LLVM_BIN/llvm-profdata"
fi
if [ -z "$prof" ] && command -v llvm-profdata >/dev/null 2>&1; then
  prof="$(command -v llvm-profdata)"
fi
if [ -z "$prof" ]; then
  for cand in /opt/homebrew/opt/llvm/bin/llvm-profdata /usr/local/opt/llvm/bin/llvm-profdata \
              /usr/bin/llvm-profdata /usr/lib/llvm-*/bin/llvm-profdata; do
    if [ -x "$cand" ]; then prof="$cand"; break; fi
  done
fi
if [ -z "$prof" ]; then
  echo "error: llvm-profdata not found; set LLVM_PROFDATA=/path/to/llvm-profdata" >&2
  exit 1
fi

shopt -s nullglob
raws=("$RAW"/*.profraw)
shopt -u nullglob
if [ "${#raws[@]}" -eq 0 ]; then
  echo "error: no .profraw files were produced in $RAW" >&2
  exit 1
fi

echo "==> Merging profile with $prof"
"$prof" merge -sparse -o "$PGO/silly.profdata" "${raws[@]}"
rm -rf "$RAW" "$PGO/train-bin" "$PGO/app-train" "$PGO/headless.png"

echo
echo "Done: $PGO/silly.profdata"
echo "Run ./build.sh (release) to build with PGO + LTO."
