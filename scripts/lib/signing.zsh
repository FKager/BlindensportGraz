# Signing on this Mac without Xcode accounts or the login keychain, for
# scripts/release-testflight.sh and scripts/deploy-iphone.sh (source it).
#
# The team's identities live as .p12 files (+ .p12.password) in
# $SIGNING_DIR, shared with the team's other apps (../PersoenlichesBudget):
#   distribution-8679Y3Y7H3.p12   Apple/iOS Distribution  (TestFlight)
#   development-V783K54Q7X.p12    Apple Development       (iPhone installs)
# The profiles are the LOCAL_PROFILE names in project.yml, made for exactly
# these certificates (asc profiles create, 2026-12-18) and downloaded from
# App Store Connect on every run, so a renewed profile needs no step here.
# They are imported into a temporary keychain that is searched before the
# login keychain and deleted at exit: no Security Agent prompt, which a
# non-interactive shell can't answer (errSecInternalComponent).

SIGNING_DIR=${SIGNING_DIR:-"$HOME/Library/Application Support/HotoWaage-signing"}
TEAM_ID=5Q57Y9YT8J

log() { print -- "▸ $*" >&2; }
fail() { print -u2 -- "✗ $*"; exit 1; }

# signing_setup <development|distribution> <work dir>
# Sets KEYCHAIN and SIGN_SHA1; the caller's EXIT trap must call signing_cleanup.
signing_setup() {
  local kind=$1 work=$2 p12
  p12=$(print -l "$SIGNING_DIR"/$kind-*.p12(N) | head -1)
  [[ -n $p12 && -f "$p12.password" ]] || fail "No $kind-*.p12 (+ .password) in $SIGNING_DIR"
  KEYCHAIN="$work/signing.keychain-db"
  local pw; pw=$(uuidgen)
  ORIGINAL_KEYCHAINS=("${(@f)$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')}")
  security create-keychain -p "$pw" "$KEYCHAIN"
  security set-keychain-settings -lut 7200 "$KEYCHAIN"
  security unlock-keychain -p "$pw" "$KEYCHAIN"
  security import "$p12" -P "$(<"$p12.password")" -A -t cert -f pkcs12 -k "$KEYCHAIN" >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -k "$pw" "$KEYCHAIN" >/dev/null
  security list-keychains -d user -s "$KEYCHAIN" "${ORIGINAL_KEYCHAINS[@]}"
  local pattern='"Apple Development:'
  [[ $kind == distribution ]] && pattern='"(Apple|iPhone|iOS) Distribution:'
  SIGN_SHA1=$(security find-identity -v -p codesigning "$KEYCHAIN" | awk -v p="$pattern" '$0 ~ p {print $2; exit}')
  [[ -n $SIGN_SHA1 ]] || fail "No $kind identity in $p12"
}

signing_cleanup() {
  [[ -n ${ORIGINAL_KEYCHAINS:-} ]] && security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}" 2>/dev/null
  [[ -n ${KEYCHAIN:-} ]] && security delete-keychain "$KEYCHAIN" 2>/dev/null
  return 0
}

# install_profiles <IOS_APP_STORE|IOS_APP_DEVELOPMENT> <work dir> <name>...
# Downloads the named active profiles into Xcode's profile folder.
install_profiles() {
  local type=$1 work=$2; shift 2
  asc profiles list --profile-type "$type" --paginate --output json > "$work/profiles.json"
  python3 - "$work/profiles.json" "$HOME/Library/MobileDevice/Provisioning Profiles" "$@" <<'PY' \
    || fail "Profile missing or not active: $* (see scripts/lib/signing.zsh)"
import json, sys, base64, os
data, folder, names = json.load(open(sys.argv[1]))["data"], sys.argv[2], set(sys.argv[3:])
os.makedirs(folder, exist_ok=True)
found = set()
for p in data:
    a = p["attributes"]
    if a["name"] in names and a["profileState"] == "ACTIVE":
        open(os.path.join(folder, a["uuid"] + ".mobileprovision"), "wb").write(base64.b64decode(a["profileContent"]))
        found.add(a["name"])
missing = names - found
if missing:
    print("missing: " + ", ".join(sorted(missing)), file=sys.stderr)
sys.exit(0 if not missing else 1)
PY
}
