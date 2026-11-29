#!/usr/bin/env bash
# Linux: back to the previous settings (closed lid = suspend, automatic sleep on AC power).
sudo rm -f /etc/systemd/logind.conf.d/tacuin.conf
sudo systemctl kill -s HUP systemd-logind 2>/dev/null || true
if command -v gsettings >/dev/null && gsettings list-keys org.gnome.settings-daemon.plugins.power >/dev/null 2>&1; then
  gsettings reset org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type
fi
echo
echo "  Done: on AC power the PC sleeps again and suspends when you close the lid."
echo
