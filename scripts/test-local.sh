#!/usr/bin/env bash
# Runs on this Mac what the GitHub workflows used to run on every push (they
# only start by hand since 2026-12-18; Actions minutes are limited and macOS
# counts ten times).
#
#   scripts/test-local.sh                 everything: db functions web cli ios
#   scripts/test-local.sh db web          only those parts
#
#   db         pgTAP tests, plpgsql lint, Supabase advisors  (database-test.yml)
#   functions  deno check of every Edge Function             (edge-functions-check.yml)
#   web        mvn test, then the axe check in light/dark    (webui-test.yml, webui-a11y.yml)
#   cli        mvn package of the bsg CLI                    (bsg-test.yml, without Windows)
#   ios        unit tests, then all UI audits light/dark     (ios-build-deploy.yml)
#
# Needs: Docker (Colima), the Supabase CLI with the local stack (`supabase
# start`; the db part never resets it), JDK 21 (Homebrew openjdk@21), Xcode,
# xcodegen. The audits are scripts/a11y-audit.sh --force.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

parts=("$@"); [ ${#parts[@]} -eq 0 ] && parts=(db functions web cli ios)
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}
log=$(mktemp -d)/test-local
mkdir -p "$log"

say() { printf '\n[test-local] %s\n' "$*"; }
failed=()
step() {   # step "name" command…: runs it, logs the output, notes a failure, goes on
    local name=$1; shift
    local f="$log/$(tr -c 'A-Za-z0-9' _ <<< "$name").log"
    printf '[test-local] %-45s ' "$name"
    local t0=$SECONDS
    if "$@" > "$f" 2>&1; then
        echo "ok ($((SECONDS - t0)) s)"
    else
        echo "FAIL ($((SECONDS - t0)) s) → $f"
        tail -15 "$f" | sed 's/^/    /'
        failed+=("$name")
    fi
}

project=$(sed -n 's/^project_id *= *"\(.*\)"/\1/p' supabase/config.toml | head -1)
supabase_up() { docker ps --format '{{.Names}}' | grep -qx "supabase_db_$project"; }

run_db() {
    say "db: database tests against the local Supabase ($project)"
    supabase_up || step "supabase start" supabase start
    step "pgTAP tests" supabase test db
    step "plpgsql lint" supabase db lint --level warning --fail-on warning
    step "advisors" supabase/scripts/advisors.sh
}

run_functions() {
    say "functions: Edge Function type check"
    step "deno check" docker run --rm -v "$PWD/supabase/functions:/fn" -w /fn denoland/deno:2.9.8 \
        sh -c 'deno check */index.ts'
}

run_web() {
    say "web: unit tests and the axe check"
    step "mvn test (webui)" bash -c 'cd webui && ./mvnw -B -q test'
    supabase_up || step "supabase start" supabase start
    step "axe light + dark" scripts/a11y-audit.sh --web --force
}

run_cli() {
    say "cli: bsg package"
    step "mvn package (cli)" bash -c 'cd cli && ./mvnw -B -q package'
}

run_ios() {
    say "ios: unit tests and the accessibility audits"
    step "xcodegen" xcodegen generate --quiet
    local sim
    sim=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devs = [d for k, v in json.load(sys.stdin)["devices"].items() if "iOS" in k for d in v if d["name"].startswith("iPhone")]
booted = [d for d in devs if d["state"] == "Booted"]
print((booted or devs or [{"udid": ""}])[0]["udid"])')
    step "unit tests" env TEST_RUNNER_TZ=Europe/Vienna xcodebuild test \
        -project BlindensportGraz.xcodeproj -scheme BlindensportGraz \
        -destination "id=$sim" -testLanguage de -testRegion AT \
        -only-testing:BlindensportGrazTests CODE_SIGNING_ALLOWED=NO
    step "UI audits light + dark" scripts/a11y-audit.sh --ios --force
}

for p in "${parts[@]}"; do
    case $p in
        db) run_db ;; functions) run_functions ;; web) run_web ;; cli) run_cli ;; ios) run_ios ;;
        *) echo "unknown part $p (db, functions, web, cli, ios)"; exit 2 ;;
    esac
done

if [ ${#failed[@]} -gt 0 ]; then
    say "FAILED: ${failed[*]} (logs in $log)"
    exit 1
fi
say "all passed (logs in $log)"
