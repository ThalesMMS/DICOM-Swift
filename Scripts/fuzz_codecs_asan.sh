#!/usr/bin/env bash
# Issue #3399: the codec mutation campaign of CodecFuzzCampaignTests in a build with AddressSanitizer.
#
# SwiftPM's --sanitize=address instruments every target of the package, including the plain C of
# DicomJPEG2000NEON (the HT block decoder and the EBCOT block decoder), so an out-of-bounds read or
# write there stops the process with an ASan report instead of corrupting memory in silence.
#
# Usage: Scripts/fuzz_codecs_asan.sh [codec ...]
#   codecs: jpeg jpegLS jpeg2000 htj2k jpegXL rle (default: jpeg2000 htj2k, the two that reach the C)
#
# Environment:
#   DICOM_CODEC_FUZZ_ITERATIONS       mutations per seed codestream (default 2000)
#   DICOM_CODEC_FUZZ_SEED             campaign seed (default 3399)
#   DICOM_CODEC_FUZZ_FIRST_ITERATION  first iteration index (default 0)
#   DICOM_CODEC_FUZZ_TIMEOUT_SECONDS  time bound of one decode (default 60 here; the build is slow)
#   DICOM_CODEC_FUZZ_FAILURE_DIR      reproducers and logs (default Tools/Logs/codec-fuzz-asan-<timestamp>)
#   DICOM_CODEC_FUZZ_SCRATCH_PATH     SwiftPM scratch path of the sanitized build
#
# Each codec runs in its own process, so a trap in one does not end the others. The input that was
# being decoded when a process died stays in the failure directory as fuzz-<target>-s<seed>-i<iteration>.bin;
# copy it, name unchanged, to Tests/DicomCoreTests/Fixtures/CodecFuzz/ to make it a regression fixture.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPOSITORY_DIR="$(cd "$PACKAGE_DIR/.." && pwd)"
source "$REPOSITORY_DIR/Tools/Scripts/xcode_common.sh"
ensure_xcodebuild

if [[ "$#" -gt 0 ]]; then CODECS=("$@"); else CODECS=(jpeg2000 htj2k); fi
SCRATCH_PATH="${DICOM_CODEC_FUZZ_SCRATCH_PATH:-${TMPDIR:-/tmp}/dicom-codec-fuzz-asan}"
export DICOM_CODEC_FUZZ_ITERATIONS="${DICOM_CODEC_FUZZ_ITERATIONS:-2000}"
export DICOM_CODEC_FUZZ_SEED="${DICOM_CODEC_FUZZ_SEED:-3399}"
export DICOM_CODEC_FUZZ_TIMEOUT_SECONDS="${DICOM_CODEC_FUZZ_TIMEOUT_SECONDS:-60}"
export DICOM_CODEC_FUZZ_FAILURE_DIR="${DICOM_CODEC_FUZZ_FAILURE_DIR:-$REPOSITORY_DIR/Tools/Logs/codec-fuzz-asan-$(date +%Y%m%d-%H%M%S)}"
# The campaign reads and writes memory through the decoders only; leak detection is not its subject.
export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0:abort_on_error=1}"

mkdir -p "$DICOM_CODEC_FUZZ_FAILURE_DIR"
echo "Scratch path: $SCRATCH_PATH"
echo "Reproducers and logs: $DICOM_CODEC_FUZZ_FAILURE_DIR"
echo "Seed $DICOM_CODEC_FUZZ_SEED, $DICOM_CODEC_FUZZ_ITERATIONS iterations per seed codestream"

swift build --package-path "$PACKAGE_DIR" --scratch-path "$SCRATCH_PATH" --sanitize=address --build-tests \
  > "$DICOM_CODEC_FUZZ_FAILURE_DIR/build.log" 2>&1 || { tail -n 60 "$DICOM_CODEC_FUZZ_FAILURE_DIR/build.log" >&2; exit 1; }

command_exit=0
for codec in "${CODECS[@]}"; do
  log="$DICOM_CODEC_FUZZ_FAILURE_DIR/$codec.log"
  echo "Running $codec"
  set +e
  swift test --package-path "$PACKAGE_DIR" --scratch-path "$SCRATCH_PATH" --sanitize=address --skip-build \
    --filter "CodecFuzzCampaignTests/test_${codec}Mutations_failTypedWithinTheTimeBound" > "$log" 2>&1
  codec_exit=$?
  set -e
  grep -E '^codec-fuzz ' "$log" || true
  if [[ "$codec_exit" -ne 0 ]]; then
    command_exit="$codec_exit"
    echo "$codec failed; inspect $log" >&2
    grep -E 'error:|ERROR: AddressSanitizer|SUMMARY: AddressSanitizer|Fatal error' "$log" >&2 || true
  fi
done

reproducers="$(find "$DICOM_CODEC_FUZZ_FAILURE_DIR" -name 'fuzz-*.bin' | sort)"
if [[ -n "$reproducers" ]]; then
  echo "Reproducers:" >&2
  echo "$reproducers" >&2
  [[ "$command_exit" -ne 0 ]] || command_exit=1
fi
exit "$command_exit"
