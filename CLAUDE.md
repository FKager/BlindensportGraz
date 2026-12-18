# OpenWolf

@.wolf/OPENWOLF.md

This project uses OpenWolf for context management (protocol imported above).


# Project

Club app for Blindensport Graz: tournaments, trainings, teams and memberships, member and account administration.
Two front ends share one Supabase backend: the SwiftUI iOS app (`BlindensportGraz/`) and the web UI (`webui/`, Quarkus + Vaadin).

## Framework
SwiftData is a local offline cache only (no CloudKit/iCloud); accounts, roles and club data live in Supabase and sync via `SupabaseSync`.
Events are visible to every signed-in user; everything else follows the user's role permissions (see BlindensportGraz/CLAUDE.md, Role Hierarchy).


## Accessibility audits (hooks)
`scripts/a11y-audit.sh` runs the audits for what differs from origin/main: the iOS XCUITest audit (BlindensportGrazUITests) in light and dark mode when the app changed, the web UI axe check (webui/a11y; WCAG 2.2 A + AA fail, AAA and best-practice findings are only reported, locally in `.git/a11y-audit/web-report.txt`) against local Supabase when webui/ changed. Locally only the screens/pages the changed files show are checked (`scripts/a11y-audit-map.txt`, picked by `scripts/a11y-audit-select.py`); shared UI or a file the map doesn't know runs everything, and so does `scripts/test-local.sh`. A new screen or audit test gets its line in the map. It runs from the git pre-push hook (`.githooks/pre-push`; activate once per clone with `git config core.hooksPath .githooks`, skip once with `--no-verify`) and from the Claude Code Stop hook (`.claude/settings.json`; findings come back to Claude, exit 2). A passing state is remembered in `.git/a11y-audit/`, so the same files aren't audited twice; `--force`, `--ios`, `--web` run it by hand.

## Tests, releases and installs run on this Mac (no GitHub Actions)
Since 2026-12-18 GitHub Actions are turned off for the repository (Settings → Actions; the workflow files stay for reference): Actions minutes are limited and macOS counts ten times. Nothing on GitHub tests a push or a pull request; check before merging with `scripts/test-local.sh [db] [functions] [web] [cli] [ios]` (all parts without arguments; ios = unit tests + `a11y-audit.sh --ios --force`).
- TestFlight: `scripts/release-testflight.sh vX.Y.Z "<de notes>" [--skip-tests]` tags origin/main, builds the tag in a temporary worktree, runs the tests, archives, uploads, waits for processing, then sets the notes and the Internal group. Build number = highest in App Store Connect + 1.
- iPhone (staging app): `scripts/deploy-iphone.sh` (the `/deploy` command) builds the working tree and installs it with devicectl.
- Web UI: `scripts/deploy-webui.sh` (unchanged).
- Signing (`scripts/lib/signing.zsh`): the team's `.p12` files in `~/Library/Application Support/HotoWaage-signing` (shared with PersoenlichesBudget) in a temporary keychain, and the profiles named by `LOCAL_PROFILE` in project.yml ("BSG AppStore", "BSG Widgets AppStore", "BSG Share AppStore"; "BSG Staging Local", "BSG Staging Widgets Local", "BSG Staging Share Local" with the iPhone), downloaded from App Store Connect on each run. Xcode itself keeps automatic signing.
- Prod backup and keep-alive: `scripts/backup-prod.sh`, Mondays 05:17 on this Mac via launchd (`scripts/install-backup-schedule.sh`), copy on the nuc; restore: `supabase/RESTORE.md`. Nothing is scheduled on GitHub any more.
