#!/usr/bin/env bash
# Installs lan-gateway on this Mac as a login service, or removes it. It opens port 8788 on the Mac's home network
# addresses. Run it only when you want that: whoever has the key controls this Mac's terminals through the hub.
#
#   lan-gateway/install-macos.sh            # build, install and start
#   lan-gateway/install-macos.sh --remove   # stop and remove the service; the certificate and the key stay
set -euo pipefail
# Check the arguments before anything stops or starts.
case "$#:${1:-}" in
  0:|1:--remove) ;;
  *) echo "use: $0 [--remove]" >&2; exit 2 ;;
esac
cd "$(dirname "$0")"
label=com.llm-brain.lan-gateway
plist="$HOME/Library/LaunchAgents/$label.plist"
program="$HOME/.local/share/brain-lan-gateway/lan-gateway"
state="$HOME/.local/state/brain-lan-gateway"
domain="gui/$(id -u)"

if launchctl print "$domain/$label" >/dev/null 2>&1; then
  launchctl bootout "$domain/$label"
  # bootout returns before the old program has gone, and bootstrap fails until it has.
  for _ in $(seq 1 100); do
    launchctl print "$domain/$label" >/dev/null 2>&1 || break
    perl -e 'select undef, undef, undef, 0.1'
  done
fi
if [ "${1:-}" = --remove ]; then
  rm -f "$plist" "$program"
  echo "Removed $label. The certificate and the key stay in $state."
  exit 0
fi

name="$(scutil --get LocalHostName).local"
mkdir -p "$(dirname "$program")" "$HOME/Library/LaunchAgents"
mkdir -p -m 700 "$state"
CGO_ENABLED=0 go build -trimpath -o "$program" .
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>$program</string><string>serve</string><string>-names</string><string>$name</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$state/gateway.log</string>
  <key>StandardErrorPath</key><string>$state/gateway.log</string>
</dict></plist>
EOF
launchctl bootstrap "$domain" "$plist"
echo "Started $label for $name on port 8788. Log: $state/gateway.log"
