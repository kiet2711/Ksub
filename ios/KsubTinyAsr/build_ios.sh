#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
UPSTREAM_REPO="https://github.com/dkaraush/tinyasr.git"
UPSTREAM_REV="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
WORK_DIR="${TINYASR_BUILD_DIR:-$SCRIPT_DIR/.build}"
UPSTREAM_DIR="$WORK_DIR/upstream"
TARGET_DIR="$WORK_DIR/target"
VENDOR_DIR="$SCRIPT_DIR/Vendor"
INCLUDE_DIR="$SCRIPT_DIR/Include"

export PATH="$HOME/.cargo/bin:$PATH"
export IPHONEOS_DEPLOYMENT_TARGET=15.5

if ! command -v rustup >/dev/null 2>&1; then
  echo "[KsubTinyAsr] Installing rustup..."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
  export PATH="$HOME/.cargo/bin:$PATH"
fi

rustup toolchain install stable --profile minimal
rustup default stable
rustup target add aarch64-apple-ios
rustc --version
cargo --version

mkdir -p "$WORK_DIR" "$VENDOR_DIR" "$INCLUDE_DIR"

if [[ ! -d "$UPSTREAM_DIR/.git" ]]; then
  git clone --filter=blob:none --no-checkout "$UPSTREAM_REPO" "$UPSTREAM_DIR"
  git -C "$UPSTREAM_DIR" sparse-checkout init --cone
  git -C "$UPSTREAM_DIR" sparse-checkout set src include
fi

if ! git -C "$UPSTREAM_DIR" cat-file -e "$UPSTREAM_REV^{commit}" 2>/dev/null; then
  git -C "$UPSTREAM_DIR" fetch --depth 1 origin "$UPSTREAM_REV"
fi
git -C "$UPSTREAM_DIR" checkout --detach "$UPSTREAM_REV"

echo "[KsubTinyAsr] Compiling libtinyasr.a for aarch64-apple-ios..."
CARGO_TARGET_DIR="$TARGET_DIR" cargo build \
  --manifest-path "$UPSTREAM_DIR/Cargo.toml" \
  --release \
  --features c-api \
  --target aarch64-apple-ios

cp "$TARGET_DIR/aarch64-apple-ios/release/libtinyasr.a" "$VENDOR_DIR/libtinyasr.a"
cp "$UPSTREAM_DIR/include/tinyasr.h" "$INCLUDE_DIR/tinyasr.h"
cp "$UPSTREAM_DIR/include/tinylid.h" "$INCLUDE_DIR/tinylid.h"

ls -lh "$VENDOR_DIR/libtinyasr.a"
echo "[KsubTinyAsr] Done!"
