#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLCHAIN="$(sed -nE 's/^channel = "([^"]+)"$/\1/p' "$ROOT_DIR/rust-toolchain.toml")"
if [[ -z "$TOOLCHAIN" ]]; then
  echo "Could not read the pinned Rust toolchain from rust-toolchain.toml" >&2
  exit 1
fi

# The shared runtime archive is linked into PacketTunnel for device and
# simulator builds. Provider runtime and one-shot control wiring are present,
# but production readiness remains false until Xcode and signed-device traffic
# and leak testing validate the iOS platform adapter.
read -r -a TARGETS <<< "${IOS_RUST_TARGETS:-aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios}"
if [[ "${#TARGETS[@]}" -eq 0 ]]; then
  echo "No iOS Rust targets requested." >&2
  exit 1
fi

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT_DIR/target/ios}"
for target in "${TARGETS[@]}"; do
  echo "Installing Rust target $target for toolchain $TOOLCHAIN"
  rustup target add --toolchain "$TOOLCHAIN" "$target"
  echo "Building usque-macos-runtime for $target"
  cargo "+$TOOLCHAIN" build \
    --locked \
    --package usque-macos-runtime \
    --release \
    --target "$target"
done

TARGETS_STRING=" ${TARGETS[*]} "
if [[ "$TARGETS_STRING" == *" aarch64-apple-ios-sim "* || "$TARGETS_STRING" == *" x86_64-apple-ios "* ]]; then
  for simulator_target in aarch64-apple-ios-sim x86_64-apple-ios; do
    if [[ "$TARGETS_STRING" != *" $simulator_target "* ]]; then
      echo "Both arm64 and x86_64 simulator targets are required to create the universal archive." >&2
      exit 1
    fi
  done
  simulator_arm64_archive="$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libusque_macos_runtime.a"
  simulator_x86_64_archive="$CARGO_TARGET_DIR/x86_64-apple-ios/release/libusque_macos_runtime.a"
  simulator_universal_archive="$CARGO_TARGET_DIR/iphonesimulator/release/libusque_macos_runtime.a"
  mkdir -p "$(dirname "$simulator_universal_archive")"
  lipo -create "$simulator_arm64_archive" "$simulator_x86_64_archive" \
    -output "$simulator_universal_archive"
  lipo "$simulator_universal_archive" -verify_arch arm64 x86_64
  echo "Created universal simulator archive: $simulator_universal_archive"
fi

printf 'Rust iOS build checks complete. Artifacts: %s\n' "$CARGO_TARGET_DIR"
