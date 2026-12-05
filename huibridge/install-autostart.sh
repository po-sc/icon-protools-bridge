#!/bin/bash
# Автозапуск моста при входе в систему (LaunchAgent). Запускать после ./build.sh.
#   ./install-autostart.sh              — поставить (и сразу запустить)
#   ./install-autostart.sh --daw 1      — контроллер на слоте DAW 1 (по умолчанию 2)
#   ./install-autostart.sh --remove     — убрать автозапуск и остановить мост
set -e
D="$(cd "$(dirname "$0")" && pwd)"
L=io.github.icon-protools-bridge
LEGACY=com.poscripty.p1-huibridge                     # метка ранних версий — убираем, если есть
P="$HOME/Library/LaunchAgents/$L.plist"
DAW=2
[ "$1" = "--daw" ] && DAW="$2"

stop() {
    for l in "$L" "$LEGACY"; do
        launchctl bootout "gui/$(id -u)/$l" 2>/dev/null || true
        rm -f "$HOME/Library/LaunchAgents/$l.plist"
    done
}

if [ "$1" = "--remove" ]; then
    stop; echo "Автозапуск моста удалён, мост остановлен."; exit 0
fi

[ -x "$D/huibridge" ] && [ -x "$D/huicore" ] || { echo "Сначала собери мост: $D/build.sh"; exit 1; }
stop
pkill -f "$D/huibridge" 2>/dev/null || true
pkill -f "$D/huicore" 2>/dev/null || true
cat > "$P" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$L</string>
  <key>ProgramArguments</key><array><string>$D/huibridge</string><string>--daw</string><string>$DAW</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$D/huibridge-agent.log</string>
  <key>StandardErrorPath</key><string>$D/huibridge-agent.log</string>
</dict></plist>
EOF
launchctl bootstrap "gui/$(id -u)" "$P"
sleep 1
launchctl list | grep -q "$L" && echo "Мост запущен (слот DAW $DAW) и будет стартовать при входе в систему." \
                                || echo "Не запустился — смотри $D/huibridge-agent.log"
echo "Если Pro Tools уже открыт: Setup → Peripherals → OK (один раз, чтобы он подключился к мосту)."
