---
description: Deploy BlindensportGraz to the iPhone with scripts/deploy-iphone.sh (local build, temporary signing keychain; no GitHub Actions)
---

Install the staging app ("BSG Staging", Debug configuration, staging Supabase;
it sits next to the TestFlight app) on "iPhone von Franz" with
**`scripts/deploy-iphone.sh`**. Since 2026-12-18 nothing runs on GitHub Actions:
the script builds this working tree on the Mac, signs it with the team's
development `.p12` in a temporary keychain (scripts/lib/signing.zsh, so no
errSecInternalComponent from the login keychain) and installs and launches it
with `xcrun devicectl`. Don't use Xcode's Run button instead: it can fail to
reach the device without saying so.

Steps:

1. Make sure the working tree holds what should go on the phone. Uncommitted
   app changes are built too (the script says so); that is fine for trying
   something out. Don't commit unless asked.
2. Run `scripts/deploy-iphone.sh` (takes a few minutes; give the Bash call a
   long timeout or run it in the background).
3. Report the result. On failure, read the log file the script names and
   summarise the actual error. A locked phone fails the build or the launch:
   ask the user to unlock it and run again.

Releases to TestFlight are a different thing: `scripts/release-testflight.sh`.
