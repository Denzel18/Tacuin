#!/usr/bin/env bash
# Linux: on AC power the PC stays on (even with the lid closed), so Tacuìn is always available.
# On battery it still goes to sleep as usual. Asks for the administrator password (sudo).
echo
echo "  Setting the PC to stay on while plugged in, even with the lid closed."
echo "  On battery it still goes to sleep as usual."
echo
sudo mkdir -p /etc/systemd/logind.conf.d || exit 1
printf '[Login]\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' | sudo tee /etc/systemd/logind.conf.d/tacuin.conf >/dev/null || exit 1
# GNOME (Ubuntu, Fedora): no automatic suspend on AC power
if command -v gsettings >/dev/null && gsettings list-keys org.gnome.settings-daemon.plugins.power >/dev/null 2>&1; then
  gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'
fi
# KDE and others: the desktop power manager may still suspend after some idle time: check its settings
sudo systemctl kill -s HUP systemd-logind 2>/dev/null || true
echo "  Done! On AC power the PC no longer goes to sleep, not even when closing the lid."
echo "  The screen still turns off by itself to save energy."
echo "  To go back: scripts/linux/stay-awake-off.sh"
echo
