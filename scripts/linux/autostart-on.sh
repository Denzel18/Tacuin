#!/usr/bin/env bash
# Linux: Tacuìn starts by itself, in the background, every time you log in (systemd service of your user, no sudo).
cd "$(dirname "$0")/../.." || exit 1   # scripts live in scripts/linux: work from the project root
APPDIR=$(pwd)
PY=$(command -v python3 || command -v python)
if [ -z "$PY" ] || ! "$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
  echo "  Python 3.9 or newer not found: sudo apt install python3"; exit 1
fi
[ -f .env ] || { echo "  First run scripts/linux/start.sh once to create the .env file"; exit 1; }
PORT=$(grep -E '^PORT=' .env | tail -1 | cut -d= -f2); PORT=${PORT:-8080}

if command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; then
  mkdir -p "$HOME/.config/systemd/user"
  cat > "$HOME/.config/systemd/user/tacuin.service" <<EOF
[Unit]
Description=Tacuìn (server)
After=network-online.target

[Service]
WorkingDirectory=$APPDIR
ExecStart=$PY $APPDIR/server.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable --now tacuin.service || { echo "  Could not enable the service."; exit 1; }
  HOW="a systemd service of your user (systemctl --user status tacuin)"
else
  # no user systemd: use cron, which starts it when the PC boots
  LINE="@reboot cd \"$APPDIR\" && \"$PY\" server.py >/dev/null 2>&1"
  ( crontab -l 2>/dev/null | grep -v "$APPDIR\" && .*server.py"; echo "$LINE" ) | crontab - || { echo "  Could not use cron."; exit 1; }
  nohup "$PY" server.py >/dev/null 2>&1 &
  HOW="an @reboot line in cron (crontab -l)"
fi
sleep 2
xdg-open "http://localhost:$PORT" >/dev/null 2>&1 || true
echo
echo "  Done! Tacuìn now starts by itself, in the background, every time you log in."
echo "  Address:    http://localhost:$PORT"
echo "  Log:        $APPDIR/data/server.log"
echo "  Started by: $HOW"
echo "  To start even before logging in (PC used as a server): sudo loginctl enable-linger $USER"
echo "  To remove it run scripts/linux/autostart-off.sh"
echo
