#!/bin/bash
# Автозапуск моста huibridge (iCON P1-Nano <-> Pro Tools) при входе в систему.
# Удалить автозапуск: ./install-autostart.sh --remove
set -e
D="$(cd "$(dirname "$0")" && pwd)"
L=com.poscripty.p1-huibridge
P="$HOME/Library/LaunchAgents/$L.plist"

if [ "$1" = "--remove" ]; then
    launchctl bootout "gui/$(id -u)/$L" 2>/dev/null || true
    rm -f "$P"
    echo "Автозапуск моста удалён."
    exit 0
fi

pkill -f "$D/huibridge" 2>/dev/null || pkill -f "./huibridge" 2>/dev/null || true
sleep 1
cat > "$P" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$L</string>
  <key>ProgramArguments</key><array><string>$D/huibridge</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$D/huibridge-agent.log</string>
  <key>StandardErrorPath</key><string>$D/huibridge-agent.log</string>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$L" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$P"
sleep 1
launchctl list | grep -q "$L" && echo "Мост запущен и будет стартовать при входе в систему." || echo "Не запустился — смотри $D/huibridge-agent.log"
echo "Если Pro Tools уже открыт: Setup → Peripherals → OK (чтобы он заново подключился к мосту)."
