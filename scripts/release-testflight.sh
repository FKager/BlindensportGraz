#!/bin/zsh
# TestFlight release, entirely on this Mac (no GitHub Actions since
# 2026-12-18): tags origin/main as <version>, checks the tag out in a
# temporary worktree, runs the tests, archives and signs the Release build,
# uploads it, waits for App Store Connect processing, then gives it the
# German What-to-Test notes and the Internal group.
#
# Usage: scripts/release-testflight.sh v0.28.0 "What-to-Test text (de)" [--skip-tests] [--dry-run]
#   --dry-run  builds and signs the committed HEAD without tagging or uploading
#
# Re-running with the same version builds the existing tag again (no
# re-tagging); App Store Connect refuses a build number twice, so each run
# takes the highest one there + 1.
# Needs: asc (~/.asc/config.json), the API key in
# ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8, the distribution .p12
# and the "BSG … AppStore" profiles (scripts/lib/signing.zsh), xcodegen.
set -euo pipefail
cd "${0:A:h}/.."
source scripts/lib/signing.zsh

VERSION=${1:?usage: $0 <vX.Y.Z> "<notes>" [--skip-tests] [--dry-run]}; NOTES=${2:?missing notes}
SKIP_TESTS=; DRY_RUN=
for flag in "${@:3}"; do
  case $flag in
    --skip-tests) SKIP_TESTS=1 ;; --dry-run) DRY_RUN=1 ;;
    *) fail "Unknown option $flag" ;;
  esac
done
[[ $VERSION == v<->.<->.<-> ]] || fail "Version must look like v1.2.3"
APP_ID=6807475637
GROUP=Internal
KEY_ID=${ASC_KEY_ID:-HAHVVGS3NX}
ISSUER_ID=${ASC_ISSUER_ID:-$(python3 -c "import json,os;print(json.load(open(os.path.expanduser('~/.asc/config.json')))['issuer_id'])")}
[[ -f "$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8" ]] || fail "API key AuthKey_$KEY_ID.p8 missing"

git fetch -q origin main --tags
REF=$VERSION
if [[ -n $DRY_RUN ]]; then
  REF=$(git rev-parse HEAD)
  log "Dry run: building HEAD ($(git rev-parse --short "$REF")), no tag, no upload."
elif git rev-parse -q --verify "refs/tags/$VERSION" >/dev/null; then
  log "Tag $VERSION exists already — building it again, not re-tagging."
else
  git tag -a "$VERSION" origin/main -m "$NOTES"
  git push -q origin "$VERSION"
  log "Tagged $VERSION at $(git rev-parse --short origin/main)."
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bsg-testflight.XXXXXX")
SRC="$WORK/src"
REPO=$PWD
cleanup() {
  signing_cleanup
  cd "$REPO" && git worktree remove --force "$SRC" 2>/dev/null || true
}
trap cleanup EXIT INT TERM
git worktree add -q --detach "$SRC" "$REF"
log "Logs in $WORK"
cd "$SRC"
xcodegen generate --quiet

if [[ -z $SKIP_TESTS ]]; then
  # Own Simulator, erased each time, so a release never shares state with
  # the audits or a Simulator someone is using.
  SIM=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
for k, v in json.load(sys.stdin)["devices"].items():
    for d in v:
        if "iOS" in k and d["name"] == "Release iPhone": print(d["udid"]); sys.exit()')
  if [[ -z $SIM ]]; then
    TYPE=$(xcrun simctl list devicetypes -j | python3 -c '
import json, re, sys
t = [d for d in json.load(sys.stdin)["devicetypes"] if re.fullmatch(r"iPhone \d+ Pro", d["name"])]
print(max(t, key=lambda d: int(re.search(r"\d+", d["name"]).group()))["identifier"])')
    SIM=$(xcrun simctl create "Release iPhone" "$TYPE")
  fi
  xcrun simctl shutdown "$SIM" 2>/dev/null || true
  xcrun simctl erase "$SIM"
  log "Testing $VERSION (unit tests and UI audits) on Simulator $SIM…"
  TEST_RUNNER_TZ=Europe/Vienna xcodebuild test \
    -project BlindensportGraz.xcodeproj -scheme BlindensportGraz \
    -destination "id=$SIM" -testLanguage de -testRegion AT \
    -retry-tests-on-failure -test-iterations 2 \
    -derivedDataPath "$HOME/Library/Caches/bsg-local/DerivedData-test" \
    CODE_SIGNING_ALLOWED=NO > "$WORK/test.log" 2>&1 \
    || { grep -E "error:|failed|FAILED" "$WORK/test.log" | sort -u | tail -30 >&2; fail "Tests failed, see $WORK/test.log; nothing uploaded"; }
  xcrun simctl shutdown "$SIM" 2>/dev/null || true
  log "Tests passed."
fi

LAST=$(asc builds list --app "$APP_ID" --paginate --fields version --output json \
  | python3 -c 'import json,sys; v=[int(b["attributes"]["version"]) for b in json.load(sys.stdin).get("data",[]) if b["attributes"].get("version","").isdigit()]; print(max(v) if v else 0)')
BUILD=$(( LAST + 1 ))
MARKETING=${VERSION#v}
log "Blindensport Graz $MARKETING ($BUILD), commit $(git rev-parse --short HEAD)"

signing_setup distribution "$WORK"
typeset -A PROFILES=(
  it.a11y.BlindensportGraz                "BSG AppStore"
  it.a11y.BlindensportGraz.Widgets        "BSG Widgets AppStore"
  it.a11y.BlindensportGraz.ShareExtension "BSG Share AppStore"
)
install_profiles IOS_APP_STORE "$WORK" "${(@v)PROFILES}"

log "Archiving (Release)…"
xcodebuild archive \
  -project BlindensportGraz.xcodeproj -scheme BlindensportGraz -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$WORK/BSG.xcarchive" \
  -derivedDataPath "$HOME/Library/Caches/bsg-local/DerivedData-release" \
  MARKETING_VERSION="$MARKETING" CURRENT_PROJECT_VERSION="$BUILD" \
  DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_SHA1" 'PROVISIONING_PROFILE_SPECIFIER=$(LOCAL_PROFILE)' \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  > "$WORK/archive.log" 2>&1 || { grep -E "error:|FAILED" "$WORK/archive.log" | sort -u | tail -20 >&2; fail "Archive failed, see $WORK/archive.log"; }

PLIST_PROFILES=""
for bundle name in "${(@kv)PROFILES}"; do
  PLIST_PROFILES+="<key>$bundle</key><string>$name</string>"
done
cat > "$WORK/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>$SIGN_SHA1</string>
  <key>provisioningProfiles</key><dict>$PLIST_PROFILES</dict>
  <key>destination</key><string>export</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
</dict>
</plist>
EOF
log "Exporting IPA…"
xcodebuild -exportArchive -archivePath "$WORK/BSG.xcarchive" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" -exportPath "$WORK/export" \
  > "$WORK/export.log" 2>&1 || { grep -E "error|FAILED" "$WORK/export.log" | sort -u | tail -20 >&2; fail "Export failed, see $WORK/export.log"; }
IPA=$(print -l "$WORK"/export/*.ipa(N) | head -1)
[[ -n $IPA ]] || fail "No .ipa exported"

if [[ -n $DRY_RUN ]]; then log "Dry run done: $IPA signed with $SIGN_SHA1 (not uploaded)."; exit 0; fi

# Keep the archive (with its dSYMs) where Xcode's Organizer finds it.
ARCHIVES="$HOME/Library/Developer/Xcode/Archives/$(date +%Y-%m-%d)"
mkdir -p "$ARCHIVES"
cp -R "$WORK/BSG.xcarchive" "$ARCHIVES/BlindensportGraz $MARKETING ($BUILD).xcarchive"

log "Uploading to App Store Connect…"
xcrun altool --upload-app -f "$IPA" -t ios --apiKey "$KEY_ID" --apiIssuer "$ISSUER_ID" \
  > "$WORK/upload.log" 2>&1 || { tail -30 "$WORK/upload.log" >&2; fail "Upload failed"; }

log "Waiting for App Store Connect processing (usually 5–30 minutes)…"
SEL=(--app "$APP_ID" --build-number "$BUILD" --platform IOS)
asc builds wait "${SEL[@]}" --timeout 60m --poll-interval 30s --fail-on-invalid --output table >&2 \
  || fail "Build $BUILD not processed yet; assign it later: asc builds add-groups ${SEL[*]} --group $GROUP"
asc builds add-groups "${SEL[@]}" --group "$GROUP" --output table >&2
asc builds test-notes create "${SEL[@]}" --version "$MARKETING" --locale de-DE --whats-new "$NOTES" --output table >/dev/null \
  && log "What-to-Test notes set" || log "Notes not set (already there?)"
log "Done: $VERSION (build $BUILD) is in the $GROUP group."
