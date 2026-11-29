#!/usr/bin/env bash
# Linux: removes autostart and stops Tacuìn running in the background.
cd "$(dirname "$0")/../.." || exit 1   # scripts live in scripts/linux: work from the project root
APPDIR=$(pwd)
if [ -f "$HOME/.config/systemd/user/tacuin.service" ]; then
  systemctl --user disable --now tacuin.service 2>/dev/null || true
  rm -f "$HOME/.config/systemd/user/tacuin.service"
  systemctl --user daemon-reload 2>/dev/null || true
fi
if crontab -l 2>/dev/null | grep -q "$APPDIR\" && .*server.py"; then
  crontab -l 2>/dev/null | grep -v "$APPDIR\" && .*server.py" | crontab -
fi
pkill -f "$APPDIR/server.py" 2>/dev/null || true
echo
echo "  Autostart disabled and the background Tacuìn stopped."
echo "  You can always start it by hand with scripts/linux/start.sh."
echo
