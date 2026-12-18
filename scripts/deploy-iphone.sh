#!/bin/zsh
# Builds the staging app ("BSG Staging", Debug configuration, talks to the
# staging Supabase) from this working tree and installs and launches it on
# the iPhone. Replaces the self-hosted "iOS Device Deploy" workflow
# (2026-12-18); the TestFlight app on the phone is not touched, it has its
# own bundle id.
#
# Usage: scripts/deploy-iphone.sh [--build-only]   (--build-only: sign and build, don't install)
#
# Signs with the development .p12 and the "BSG Staging … Local" profiles in a
# temporary keychain (scripts/lib/signing.zsh), so Xcode's account and the
# login keychain are not needed. The phone must be unlocked, and paired once
# through Xcode. A new iPhone: put its CoreDevice id in DEVICE_ID
# (xcrun devicectl list devices), register it (asc devices register) and
# add it to the three development profiles.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/lib/signing.zsh

DEVICE_ID=${BSG_DEVICE_ID:-BD764E6D-F84C-5BC9-B52C-BB372A7B3190}   # "iPhone von Franz"
BUNDLE_ID=it.a11y.BlindensportGraz.staging
BUILD_ONLY=${1:-}
DERIVED="$HOME/Library/Caches/bsg-local/DerivedData-device"

[[ -z $(git status --porcelain -- BlindensportGraz BlindensportGrazWidgets BlindensportGrazShareExtension project.yml) ]] \
  || log "Note: uncommitted app changes are included in this build."

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bsg-iphone.XXXXXX")
trap signing_cleanup EXIT INT TERM
signing_setup development "$WORK"
install_profiles IOS_APP_DEVELOPMENT "$WORK" "BSG Staging Local" "BSG Staging Widgets Local" "BSG Staging Share Local"

xcodegen generate --quiet
# --build-only needs no phone: any iOS device.
DESTINATION="id=$DEVICE_ID"
[[ $BUILD_ONLY == --build-only ]] && DESTINATION="generic/platform=iOS"
log "Building BSG Staging ($(git rev-parse --short HEAD)) for the iPhone… (log: $WORK/build.log)"
xcodebuild build \
  -project BlindensportGraz.xcodeproj -scheme BlindensportGraz -configuration Debug \
  -destination "$DESTINATION" -derivedDataPath "$DERIVED" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_SHA1" 'PROVISIONING_PROFILE_SPECIFIER=$(LOCAL_PROFILE)' \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  > "$WORK/build.log" 2>&1 || {
    grep -E "error:|FAILED|locked" "$WORK/build.log" | sort -u | tail -20 >&2
    fail "Build failed (a locked phone fails here too: unlock it and run again), see $WORK/build.log"; }

APP=$(print -l "$DERIVED"/Build/Products/Debug-iphoneos/*.app(N) | head -1)
[[ -n $APP ]] || fail "No .app built"
if [[ $BUILD_ONLY == --build-only ]]; then log "Built and signed: $APP (not installed)"; exit 0; fi
log "Installing and launching…"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP" > "$WORK/install.log" 2>&1 \
  || { tail -20 "$WORK/install.log" >&2; fail "Install failed (phone locked or not reachable?)"; }
xcrun devicectl device process launch --terminate-existing --device "$DEVICE_ID" "$BUNDLE_ID" > "$WORK/launch.log" 2>&1 \
  || { tail -20 "$WORK/launch.log" >&2; fail "Installed, but launching failed (phone locked?)"; }
log "Done: BSG Staging is installed and running on the iPhone."
