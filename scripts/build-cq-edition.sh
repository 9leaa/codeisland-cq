#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
case "$configuration" in
    release|debug) ;;
    *) echo "Usage: $0 [release|debug]" >&2; exit 2 ;;
esac

if ! command -v cargo >/dev/null && [ -x /opt/homebrew/opt/rustup/bin/cargo ]; then
    export PATH="/opt/homebrew/opt/rustup/bin:$PATH"
fi
swift_args=(-c "$configuration" --arch arm64 --jobs 4)
arch -arm64 swift build "${swift_args[@]}"
products="$(arch -arm64 swift build "${swift_args[@]}" --show-bin-path)"
cargo build --locked --release --target aarch64-apple-darwin --manifest-path quota-helper/Cargo.toml

app=".build/cq-edition/CodeIsland CQ.app"
stage_root="$(mktemp -d ".build/cq-edition.XXXXXX")"
trap 'rm -rf "$stage_root"' EXIT
stage="$stage_root/CodeIsland CQ.app"
contents="$stage/Contents"
mkdir -p "$contents"/{MacOS,Helpers,Resources,Frameworks}
cp "$products/CodeIsland" "$contents/MacOS/"
cp "$products/codeisland-bridge" "$contents/Helpers/"
cp quota-helper/target/aarch64-apple-darwin/release/cq-meter-quota "$contents/Helpers/"
cp Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.codeisland.cqmeter "$contents/Info.plist"
plutil -replace CFBundleName -string "CodeIsland CQ" "$contents/Info.plist"
plutil -insert CFBundleDisplayName -string "CodeIsland CQ" "$contents/Info.plist"
for key in SUFeedURL SUPublicEDKey SUEnableAutomaticChecks SUAutomaticallyUpdate SUScheduledCheckInterval; do
    plutil -remove "$key" "$contents/Info.plist"
done

ditto "$products/CodeIsland_CodeIsland.bundle" "$contents/Resources/CodeIsland_CodeIsland.bundle"
cp Sources/CodeIsland/Resources/AppIcon.icns "$contents/Resources/"
cp LICENSE "$contents/Resources/CodeIsland-LICENSE"
cp quota-helper/LICENSE "$contents/Resources/CQ-Meter-LICENSE"
framework=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
ditto "$framework" "$contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath '@executable_path/../Frameworks' "$contents/MacOS/CodeIsland"

codesign --force --sign - "$contents/Helpers/codeisland-bridge"
codesign --force --sign - "$contents/Helpers/cq-meter-quota"
codesign --force --sign - --entitlements CodeIsland.entitlements "$stage"
codesign --verify --deep --strict "$stage"
mkdir -p "$(dirname "$app")"
rm -rf "$app"
mv "$stage" "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
