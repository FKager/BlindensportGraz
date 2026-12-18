#!/bin/bash
# Runs scripts/backup-prod.sh every Monday at 05:17 on this Mac (launchd; a
# Mac that was asleep then runs it when it wakes). Re-run after moving the
# repository. Remove: launchctl bootout gui/$(id -u)/it.a11y.blindensport.backup
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
LABEL=it.a11y.blindensport.backup
PLIST=$HOME/Library/LaunchAgents/$LABEL.plist
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$REPO/scripts/backup-prod.sh</string></array>
  <key>WorkingDirectory</key><string>$REPO</string>
  <key>StartCalendarInterval</key><dict><key>Weekday</key><integer>1</integer><key>Hour</key><integer>5</integer><key>Minute</key><integer>17</integer></dict>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/bsg-backup.log</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/bsg-backup.log</string>
</dict>
</plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "scheduled: Mondays 05:17 ($PLIST), log ~/Library/Logs/bsg-backup.log"
