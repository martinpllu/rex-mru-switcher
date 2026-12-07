#!/bin/sh
# Installs a macOS login agent that runs mru_watch.lua whenever you're logged
# in. Run it again after moving this folder. To remove the agent:
#   launchctl bootout gui/$(id -u)/local.rex-mru-watch
#   rm ~/Library/LaunchAgents/local.rex-mru-watch.plist
set -eu

dir=$(cd "$(dirname "$0")" && pwd)
rex=$(command -v rex) || {
  echo "rex isn't on PATH. Run this from a Rex terminal." >&2
  exit 1
}
label=local.rex-mru-watch
plist="$HOME/Library/LaunchAgents/$label.plist"
log="$HOME/Library/Logs/rex-mru-watch.log"

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"

# --autostart=false: when Rex isn't running, fail and let launchd try again
# rather than start a server.
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$rex</string>
    <string>--autostart=false</string>
    <string>do</string>
    <string>$dir/mru_watch.lua</string>
    <string>--all</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>StandardOutPath</key>
  <string>$log</string>
  <key>StandardErrorPath</key>
  <string>$log</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Installed $plist"
echo "Log: $log"
