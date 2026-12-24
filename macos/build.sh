#!/bin/bash
# Builds the Rust core, generates its Swift bindings, builds the Swift app and wraps it in
# macos/build/RustFilesPlus.app (Krenaktron fork: the app is RustFilesPlus). Usage: macos/build.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
# The app runs on macOS 26 and later; the Rust core's C parts (zstd, …) must be built for it too.
export MACOSX_DEPLOYMENT_TARGET=26.0
SWIFT_SRC=macos/Sources

# Krenaktron fork: the compilers write source paths into the programs (panic messages, asserts); the home folder's
# name is the builder's, so it is written as "~" instead, and the project's folder as "rustfilesplus".
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~ --remap-path-prefix=$PWD=rustfilesplus"
export CFLAGS="${CFLAGS:-} -ffile-prefix-map=$HOME=~ -ffile-prefix-map=$PWD=rustfilesplus"
export CXXFLAGS="${CXXFLAGS:-} -ffile-prefix-map=$HOME=~ -ffile-prefix-map=$PWD=rustfilesplus"

# rf-mac is a workspace of its own (the root workspace is the Windows app's); its build goes
# to target/mac so it never disturbs the Windows build's files.
RF_MAC=(--manifest-path crates/rf-mac/Cargo.toml --target-dir target/mac)

echo "==> Rust core (rf-mac)"
# (RF_CORE_FEATURES=virtual-phone: a development build with a pretend phone, see Phones.swift; never for a release)
cargo build "${RF_MAC[@]}" --lib --release ${RF_CORE_FEATURES:+--features "$RF_CORE_FEATURES"}
# Krenaktron fork: the NTFS reading service of the instant search (installed once from Settings)
cargo build "${RF_MAC[@]}" --bin rf-mft-helper --release
# RF_UNIVERSAL=1 (release.sh): Apple silicon and Intel in one app. The core is built for
# both and joined into one library; Package.swift links that one (RF_RUST_LIB).
SWIFT_ARCH=()
if [ "${RF_UNIVERSAL:-0}" = 1 ]; then
    cargo build "${RF_MAC[@]}" --lib --release --target aarch64-apple-darwin
    cargo build "${RF_MAC[@]}" --lib --release --target x86_64-apple-darwin
    mkdir -p target/mac/universal
    lipo -create target/mac/aarch64-apple-darwin/release/librf_mac.a target/mac/x86_64-apple-darwin/release/librf_mac.a \
        -output target/mac/universal/librf_mac.a
    export RF_RUST_LIB="$PWD/target/mac/universal/librf_mac.a"
    SWIFT_ARCH=(--arch arm64 --arch x86_64)
fi

echo "==> Swift bindings"
cargo run -q --release "${RF_MAC[@]}" --bin uniffi-bindgen -- generate \
    --library target/mac/release/librf_mac.dylib --language swift --out-dir target/mac/uniffi-swift
mkdir -p "$SWIFT_SRC/RustyFiles/Generated" "$SWIFT_SRC/rf_macFFI/include"
cp target/mac/uniffi-swift/rf_mac.swift "$SWIFT_SRC/RustyFiles/Generated/RustCore.swift"
cp target/mac/uniffi-swift/rf_macFFI.h "$SWIFT_SRC/rf_macFFI/include/rf_macFFI.h"
cp target/mac/uniffi-swift/rf_macFFI.modulemap "$SWIFT_SRC/rf_macFFI/include/module.modulemap"

echo "==> Swift app ($CONFIG)"
# RF_JOBS=4: fewer cores at once, for a Mac that must stay cool (cargo: CARGO_BUILD_JOBS)
swift build ${RF_JOBS:+-j "$RF_JOBS"} --package-path macos -c "$CONFIG" ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"}
BIN="$(swift build --package-path macos -c "$CONFIG" ${SWIFT_ARCH[@]+"${SWIFT_ARCH[@]}"} --show-bin-path)"

echo "==> Bundle"
# Krenaktron fork: RustFilesPlus has a version of its own (macos/VERSION); the rustyfiles it is
# based on keeps its own (Cargo.toml), shown in About
BASE_VERSION="$(sed -n '/^\[workspace.package\]/,/^\[/s/^version = "\(.*\)"/\1/p' Cargo.toml)"
VERSION="$(cat macos/VERSION)"
APP=macos/build/RustFilesPlus.app
rm -rf macos/build/rustyfiles.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/RustyFiles" "$APP/Contents/MacOS/RustyFiles"
cp target/mac/release/rf-mft-helper "$APP/Contents/MacOS/rf-mft-helper"
mkdir -p "$APP/Contents/Resources/ntfs-service"
cp macos/ntfs-service/install.sh macos/ntfs-service/uninstall.sh "$APP/Contents/Resources/ntfs-service/"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BASE_VERSION__/$BASE_VERSION/g" macos/Info.plist > "$APP/Contents/Info.plist"

# The app icon, from the logo the Windows icon is made from (made again only when it changes).
# Krenaktron fork: RustFilesPlus's own logo, the same folder and bolt plus a "+" (2026-12-13).
LOGO=macos/rustfilesplus-logo.svg
ICNS=target/mac/AppIcon.icns
if [ ! -f "$ICNS" ] || [ "$LOGO" -nt "$ICNS" ] || [ macos/tools/make_icon.swift -nt "$ICNS" ]; then
    swift macos/tools/make_icon.swift "$LOGO" "$ICNS"
fi
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"

# The Lucide icons the interface draws (the set the Windows app uses, from gpui-kit-assets).
# That crate belongs to the Windows workspace, not rf-mac, so a Mac that never built the
# workspace lacks it: cargo fetches it then (issue 760).
lucide() { ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/gpui-kit-assets-0.9.0/assets/icons 2>/dev/null | head -1 || true; }
LUCIDE="$(lucide)"
if [ -z "$LUCIDE" ]; then
    echo "fetching gpui-kit-assets (the icons) with cargo..."
    cargo fetch --locked --manifest-path Cargo.toml --target "$(rustc -vV | sed -n 's/^host: //p')"
    LUCIDE="$(lucide)"
    [ -n "$LUCIDE" ] || { echo "gpui-kit-assets-0.9.0 is not in cargo's registry; run: cargo fetch" >&2; exit 1; }
fi
mkdir -p "$APP/Contents/Resources/icons"
grep -v '^#' macos/icons.txt | while read -r name; do
    [ -n "$name" ] && cp "$LUCIDE/$name.svg" "$APP/Contents/Resources/icons/"
done
cp "$LUCIDE/../../LICENSE-LUCIDE" "$APP/Contents/Resources/icons/"

# The interface in other languages (macos/Localization/<lang>.json)
python3 macos/tools/l10n.py macos/Sources/RustyFiles macos/Localization "$APP/Contents/Resources"
# the shared crates' texts (archive errors…) in every language, from the Windows app's translations (issue 1225)
python3 macos/tools/core_texts.py . macos/Localization > "$APP/Contents/Resources/core-texts.json"
# Krenaktron fork: signed with the local certificate "rustyfiles local signing" (login keychain)
# when this Mac has it, so every build is the same app to macOS: the Desktop / Documents
# permission and the reading service's Full Disk Access are not asked again after each build.
# Without it, an ad hoc signature as before (each build a new app to macOS).
SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | awk '/"rustyfiles local signing"/ {print $2; exit}')"
if [ -n "$SIGN_ID" ]; then
    codesign --force --sign "$SIGN_ID" --identifier com.krenaktron.rustyfiles.mfthelper "$APP/Contents/MacOS/rf-mft-helper" >/dev/null
    codesign --force --sign "$SIGN_ID" "$APP" >/dev/null
else
    codesign --force --sign - "$APP" >/dev/null
fi
echo "$APP"
