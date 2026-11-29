#!/usr/bin/env bash
# Tacuìn on a home mini PC with Ubuntu, in Docker. Once:
#
#   sudo apt install -y git
#   git clone https://github.com/Denzel18/Tacuin.git ~/tacuin
#   bash ~/tacuin/scripts/linux/install-minipc.sh
#
# Asks only for the root email, name and password (the first time) and whether to use the mini PC screen as the home hub.
# Then installs Docker, starts Tacuìn (it restarts by itself at every boot) and keeps the mini PC always on.
#
#   install-minipc.sh              install, or update to the latest version if already installed
#   install-minipc.sh status       container status and addresses to open
#   install-minipc.sh logs         live app logs (Ctrl+C to quit)
#   install-minipc.sh hub          use the mini PC screen as the home hub (opens by itself at boot)
#   install-minipc.sh hub-off      stop opening the hub at boot
#   install-minipc.sh browser [url]   open a browser on the mini PC screen now (default http://localhost:8080)
#
# You only see a progress bar; details go to install-minipc.log (never the passwords).
set -eEuo pipefail
cd "$(dirname "$0")/../.."          # the script lives in scripts/linux: work from the project root
APP=$(pwd)
LOG="$APP/install-minipc.log"
PORT=8080
exec 3>&1

# ---------------------------------------------------------------- progress bar and log
CUR_I=0; CUR_N=1; CUR_LABEL=""; SPIN=""
FR=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
cols() { local c; c=$(tput cols 2>/dev/null || echo 80); [ "$c" -gt 20 ] 2>/dev/null && echo "$c" || echo 80; }
draw() {
  local pct=$((CUR_I * 100 / CUR_N)) w=20 f lab room
  f=$((CUR_I * w / CUR_N)); room=$(( $(cols) - w - 18 )); [ "$room" -gt 8 ] || room=8
  lab=$CUR_LABEL; [ ${#lab} -le "$room" ] || lab="${lab:0:$((room - 1))}…"
  printf '\r\033[K  [%s%s] %3d%%  %s %s %s' "$(printf '%*s' "$f" '' | sed 's/ /█/g')" "$(printf '%*s' $((w - f)) '' | sed 's/ /░/g')" \
    "$pct" "$lab" "${1:-}" "${2:-}" >&3
}
spin_start() {
  if [ ! -t 3 ]; then printf '  [%d/%d] %s\n' "$((CUR_I + 1))" "$CUR_N" "$CUR_LABEL" >&3; return 0; fi
  ( trap - ERR; t0=$SECONDS; i=0; while :; do draw "${FR[i % 10]}" "$((SECONDS - t0))s"; i=$((i + 1)); sleep 0.2; done ) 2>/dev/null &
  SPIN=$!
}
spin_stop() { if [ -n "$SPIN" ]; then kill "$SPIN" 2>/dev/null || true; wait "$SPIN" 2>/dev/null || true; SPIN=""; fi; }
bar_begin() { CUR_I=0; CUR_N=$2; { echo "########## $(date '+%Y-%m-%d %H:%M:%S') · $1"; echo; } >>"$LOG"; printf '\n\033[1m%s\033[0m\n' "$1" >&3; }
step() {
  CUR_LABEL=$1; shift
  printf '\n===== %s · %s\n' "$(date '+%H:%M:%S')" "$CUR_LABEL" >>"$LOG"
  spin_start; "$@" >>"$LOG" 2>&1; spin_stop
  CUR_I=$((CUR_I + 1))
}
bar_end() { CUR_LABEL="Done"; [ -t 3 ] && draw && printf '\n' >&3; printf '\n===== %s · all ok\n' "$(date '+%H:%M:%S')" >>"$LOG"; }
on_err() {
  local rc=$? line=$1
  [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
  spin_stop
  { echo; echo "!!!!! ERROR (code $rc, line $line) during: ${CUR_LABEL:-start}"; } >>"$LOG" 2>/dev/null || true
  printf '\n\n\033[31m✗ Failed: %s\033[0m\n' "${CUR_LABEL:-start}" >&3
  if [ -s "$LOG" ]; then printf '  Last lines of the log:\n' >&3; grep -v '^\s*$' "$LOG" | tail -n 6 | sed 's/^/    /' | cut -c1-160 >&3 || true; fi
  printf '\n  All the details are in %s\n  Run the same command again: it picks up where it stopped. If it stops again, send that file.\n' "$LOG" >&3
  exit "$rc"
}
trap 'on_err $LINENO' ERR
trap 'spin_stop' EXIT
die()  { spin_stop; printf '\nERROR: %s\n' "$*" >>"$LOG" 2>/dev/null || true; printf '\n\033[31m✗ %s\033[0m\n' "$*" >&3; exit 1; }
tell() { printf '%s\n' "$*" >&3; }
ask() {  # ask VAR "question" [default] — the answer is visible while typing
  local v def="${3:-}"
  printf '%s%s: ' "$2" "${def:+ [$def]}" >&3
  IFS= read -r v </dev/tty || v=""
  v=${v//$'\e[200~'/}; v=${v//$'\e[201~'/}; v=$(printf '%s' "$v" | tr -d '[:cntrl:]')
  printf -v "$1" '%s' "${v:-$def}"
}
yes_no() { local a; ask a "$1 (y/n)" "$2"; [[ "$a" =~ ^[yYsS] ]]; }
keep_sudo() {  # sudo password once, here (not during the bar); it stays valid until the end
  sudo -v </dev/tty
  ( while sleep 50; do sudo -n true 2>/dev/null || exit; done ) 2>/dev/null &
}

# ---------------------------------------------------------------- helpers
lan_ip() { hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^(192\.168|10\.|172\.(1[6-9]|2[0-9]|3[01]))\.' | head -1 || true; }
envset() {  # envset KEY value: writes or replaces the line in .env
  local k=$1 v=$2 tmp
  tmp=$(mktemp)
  if grep -qE "^$k=" .env; then awk -v k="$k" -v v="$v" -F= 'BEGIN{OFS="="} $1==k {print k "=" v; next} {print}' .env >"$tmp"
  else cat .env >"$tmp"; printf '%s=%s\n' "$k" "$v" >>"$tmp"; fi
  cat "$tmp" >.env; rm -f "$tmp"
}
envget() { grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- || true; }

base_tools() {
  command -v curl >/dev/null && command -v git >/dev/null && command -v gpg >/dev/null && { echo "already installed"; return; }
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl git gnupg
}
install_docker() {
  if command -v docker >/dev/null && sudo docker compose version >/dev/null 2>&1; then echo "Docker already installed"; return; fi
  curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  sudo sh /tmp/get-docker.sh
  sudo systemctl enable --now docker containerd
  sudo usermod -aG docker "$USER" || true
}
always_on() {
  # a home server never goes to sleep (the screen can still turn off)
  sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
  # if the lid closes (mini PC made from an old laptop) it keeps running
  if [ -f /etc/systemd/logind.conf ] && ! grep -q '^HandleLidSwitch=ignore' /etc/systemd/logind.conf; then
    echo 'HandleLidSwitch=ignore' | sudo tee -a /etc/systemd/logind.conf
  fi
}
firewall() {
  if command -v ufw >/dev/null && sudo ufw status | grep -q 'Status: active'; then sudo ufw allow $PORT/tcp comment 'Tacuin'; else echo "firewall not active"; fi
}
prepare_data() { mkdir -p data; sudo chown -R 1000:1000 data; }
start_app() { sudo docker compose up -d --build --remove-orphans; }
wait_ready() {
  local i
  for i in $(seq 1 90); do curl -fsS "http://localhost:$PORT/api/health" >/dev/null 2>&1 && return 0; sleep 2; done
  sudo docker compose ps; sudo docker compose logs --tail 60 tracker
  return 1
}
root_ok() {
  # if the password was not accepted the server doesn't create root: better to say so right away
  if curl -fsS "http://localhost:$PORT/api/auth" | grep -q '"setup": *true'; then
    sudo docker compose logs --tail 40 tracker
    echo "ROOT NOT CREATED: password too weak? At least 8 characters, letters and numbers together."
    return 1
  fi
}
forget_password() { [ -z "$(envget ROOT_PASSWORD)" ] || envset ROOT_PASSWORD ""; }   # root exists now: the password doesn't stay written down
update_code() { git pull --ff-only; }
backup_db() {
  [ -f data/tracker.db ] || { echo "no database yet"; return; }
  mkdir -p data/backup
  sudo cp data/tracker.db "data/backup/tracker-$(date +%Y%m%d-%H%M).db"
  sudo chown -R 1000:1000 data/backup
}

# ---------------------------------------------------------------- home hub on the mini PC screen
CHROME_DIR="$HOME/.config/tacuin-hub-browser"
AUTOSTART="$HOME/.config/autostart/tacuin-hub.desktop"
SCREEN_AUTOSTART="$HOME/.config/autostart/tacuin-screen.desktop"
browser() { command -v google-chrome-stable || command -v google-chrome || command -v firefox || true; }
install_chrome() {
  # Google Chrome: on Linux it is the browser that can recognise speech («Tap and talk»). Intel/AMD PCs only.
  if command -v google-chrome-stable >/dev/null; then echo "Chrome already installed"; return; fi
  if [ "$(dpkg --print-architecture)" != "amd64" ]; then echo "not an Intel/AMD PC: using Firefox (no speech)"; return; fi
  curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | sudo gpg --dearmor --yes -o /usr/share/keyrings/google-chrome.gpg
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" | sudo tee /etc/apt/sources.list.d/google-chrome.list
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y google-chrome-stable
}
browser_args() {  # browser_args <browser>: kiosk options for that browser
  case "$1" in
    *chrome*) echo "--no-first-run --noerrdialogs --disable-infobars --disable-session-crashed-bubble --password-store=basic --user-data-dir=$CHROME_DIR --autoplay-policy=no-user-gesture-required";;
    *) echo "";;
  esac
}

# ---- with a desktop (Ubuntu Desktop): autostart entry, no screensaver, automatic login
kiosk_autostart() {
  local b; b=$(browser); [ -n "$b" ] || { echo "no browser found"; return 1; }
  mkdir -p "$(dirname "$AUTOSTART")"
  cat >"$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Name=Tacuìn · home hub
Comment=Opens the Tacuìn hub full screen when the app is ready
Exec=sh -c 'until curl -fs http://localhost:$PORT/api/health >/dev/null; do sleep 2; done; exec $b --kiosk $(browser_args "$b") http://localhost:$PORT/hub'
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=3
EOF
}
SCREEN="gsettings set org.gnome.desktop.session idle-delay 0; gsettings set org.gnome.desktop.screensaver lock-enabled false; gsettings set org.gnome.desktop.screensaver idle-activation-enabled false; gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type nothing; gsettings set org.gnome.desktop.notifications show-banners false"
screen_on() {
  # no screensaver or lock: at night the hub night mode takes care of it.
  # Re-applied at every login, so it also works if you run the script from another PC over SSH.
  command -v gsettings >/dev/null || { echo "not GNOME: skipping"; return; }
  mkdir -p "$(dirname "$SCREEN_AUTOSTART")"
  printf '[Desktop Entry]\nType=Application\nName=Tacuìn · screen always on\nExec=sh -c '"'"'%s'"'"'\nX-GNOME-Autostart-enabled=true\n' "$SCREEN" >"$SCREEN_AUTOSTART"
  sh -c "$SCREEN" || echo "applied at the next login"
}
auto_login() {
  # at boot it logs into your user by itself, so the hub opens without a keyboard
  local f=/etc/gdm3/custom.conf
  [ -f "$f" ] || { echo "GDM not found: skipping automatic login"; return; }
  sudo sed -i -E '/^\s*#?\s*AutomaticLoginEnable\s*=/d; /^\s*#?\s*AutomaticLogin\s*=/d' "$f"
  sudo sed -i -E "s/^\[daemon\]\s*$/[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=$USER/" "$f"
  grep -q "^AutomaticLogin=$USER" "$f" || printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=%s\n' "$USER" | sudo tee -a "$f"
}
has_desktop() { [ -f /etc/gdm3/custom.conf ] && command -v gsettings >/dev/null; }

# ---- without a desktop (Ubuntu Server): «cage» shows only the browser full screen, «seatd» gives it the screen
UNIT=/etc/systemd/system/tacuin-hub.service
kiosk_packages() {
  # cage = a screen for one app; seatd = access to screen/keyboard (also when started over SSH);
  # pipewire = audio (hub voice) and microphone; fonts for the pages
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y cage seatd pipewire pipewire-pulse wireplumber fonts-dejavu-core fonts-noto-core
  sudo systemctl enable --now seatd
  sudo usermod -aG video,render,input,audio "$USER" || true
}
kiosk_service() {
  local b; b=$(browser); [ -n "$b" ] || { echo "no browser found"; return 1; }
  local ozone=""; case "$b" in *chrome*) ozone="--ozone-platform=wayland";; esac
  sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Tacuìn · home hub full screen
After=systemd-user-sessions.service network-online.target docker.service seatd.service
Wants=network-online.target seatd.service
Conflicts=getty@tty1.service

[Service]
User=$USER
SupplementaryGroups=video render input audio
PAMName=login
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
UtmpIdentifier=tty1
UtmpMode=user
Environment=XDG_SESSION_TYPE=wayland
Environment=LIBSEAT_BACKEND=seatd
ExecStartPre=/bin/sh -c 'until curl -fs http://localhost:$PORT/api/health >/dev/null; do sleep 2; done'
ExecStart=/usr/bin/cage -s -- $b --kiosk $ozone $(browser_args "$b") http://localhost:$PORT/hub
Restart=always
RestartSec=5
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable tacuin-hub.service
}
kiosk_start() { sudo systemctl restart tacuin-hub.service; sleep 3; systemctl is-active tacuin-hub.service; }

setup_hub_server() {
  keep_sudo
  bar_begin "Home hub on the mini PC screen (no desktop)" 4
  step "Installing Google Chrome (needed for speech)" install_chrome
  step "Installing the full-screen display and audio" kiosk_packages
  step "Opening the hub by itself at boot" kiosk_service
  step "Opening it now" kiosk_start
  bar_end
  tell ""
  tell "  The screen connected to the mini PC shows the hub (it reopens by itself at every boot)."
  tell "  With keyboard and mouse, sign in with your Tacuìn account and allow the microphone: then it stays signed in."
  tell "  For the terminal: Ctrl+Alt+F2. To stop opening it: this script with «hub-off»."
}
setup_hub() {
  has_desktop || { setup_hub_server; return 0; }
  keep_sudo
  bar_begin "Home hub on this screen" 4
  step "Installing Google Chrome (needed for speech)" install_chrome
  step "Opening the hub by itself at boot" kiosk_autostart
  step "Keeping the screen on and unlocked" screen_on
  step "Automatic login to Ubuntu" auto_login
  bar_end
  tell ""
  tell "  At the next reboot (sudo reboot) the hub opens full screen."
  tell "  The first time, sign in with your Tacuìn account and allow the microphone."
  tell "  To leave full screen: Alt+F4. To stop opening it: this script with «hub-off»."
  command -v google-chrome-stable >/dev/null || tell "  Note: without Google Chrome speech doesn't work (Firefox doesn't support it); you can always type."
}
hub_off() {
  rm -f "$AUTOSTART" "$SCREEN_AUTOSTART"
  if [ -f "$UNIT" ]; then sudo systemctl disable --now tacuin-hub.service; sudo rm -f "$UNIT"; sudo systemctl daemon-reload; fi
  tell "  Done: the hub no longer opens by itself at boot."
}
open_browser() {  # opens a browser on the mini PC screen now; closing it (Ctrl+W / Ctrl+Q) brings you back here
  local url=${1:-http://localhost:$PORT} b; b=$(browser)
  [ -n "$b" ] || die "no browser: install one first (this script with «hub», or: sudo snap install firefox)"
  if has_desktop; then exec "$b" "$url"; fi
  command -v cage >/dev/null && systemctl is-active --quiet seatd \
    || die "missing cage/seatd: run this script with «hub» once (or: sudo apt install -y cage seatd && sudo systemctl enable --now seatd)"
  local ozone=""; case "$b" in *chrome*) ozone="--ozone-platform=wayland";; esac
  # shellcheck disable=SC2046
  LIBSEAT_BACKEND=seatd exec cage -- "$b" $ozone $(browser_args "$b") "$url"
}

# ---------------------------------------------------------------- summary
no_desktop_note() {
  local ip; ip=$(lan_ip); ip=${ip:-$(hostname).local}
  tell ""
  tell "  You can also see the hub from another computer at home: http://$ip:$PORT/hub"
  tell "  (with speech: ssh -L $PORT:localhost:$PORT $USER@$(hostname).local and then http://localhost:$PORT/hub)"
}
addresses() {
  local ip; ip=$(lan_ip)
  tell ""
  tell "  Tacuìn is running. Open it from:"
  tell "    · this mini PC          http://localhost:$PORT   (hub: http://localhost:$PORT/hub)"
  [ -z "$ip" ] || tell "    · phones and PCs at home  http://$ip:$PORT"
  tell "    · or                     http://$(hostname).local:$PORT"
  [ -z "$ip" ] || tell "  Tip: in your router, always give this mini PC the same address ($ip)."
}

# ---------------------------------------------------------------- commands
case "${1:-}" in
  status) sudo docker compose ps; addresses; exit 0 ;;
  logs) exec sudo docker compose logs -f --tail 100 tracker ;;
  hub) setup_hub; exit 0 ;;
  hub-off) hub_off; exit 0 ;;
  browser) open_browser "${2:-}" ;;
  ""|install|update) ;;
  *) tell "Commands: (none) · status · logs · hub · hub-off · browser [url]"; exit 1 ;;
esac

[ "$(id -u)" -ne 0 ] || die "run it as a normal user (without sudo): it asks for the sudo password when needed"
command -v apt-get >/dev/null || die "this script is for Ubuntu/Debian"
: >>"$LOG"

if [ -f .env ] && [ -f data/tracker.db ]; then
  # ---------- already installed: update
  keep_sudo
  bar_begin "Updating Tacuìn" 5
  step "Saving a copy of the database" backup_db
  step "Downloading the latest version" update_code
  step "Rebuilding and restarting (a few minutes)" start_app
  step "Waiting for it to answer" wait_ready
  step "Keeping the mini PC always on" always_on
  bar_end
  addresses
  exit 0
fi

# ---------- first install: the only questions
tell ""
tell "  Tacuìn on the mini PC: answer a few questions, then I do everything by myself."
tell ""
if [ -f data/tracker.db ]; then
  tell "  Found your data (data/tracker.db): using the accounts already in it."
elif [ ! -f .env ] || [ -z "$(envget ROOT_EMAIL)" ]; then
  while :; do ask ROOT_EMAIL "  Administrator (root) email"; ROOT_EMAIL=$(printf '%s' "$ROOT_EMAIL" | tr -d ' ')
    [[ "$ROOT_EMAIL" =~ ^[^@]+@[^@]+\.[a-z]{2,}$ ]] && break; tell "  «$ROOT_EMAIL» is not a valid email address, try again."; done
  ask ROOT_NAME "  Your name" "Administrator"
  while :; do ask ROOT_PASSWORD "  Password (at least 8 characters, letters and numbers; visible while typing)"
    if [ ${#ROOT_PASSWORD} -lt 8 ]; then tell "  Too short, try again."
    elif ! [[ "$ROOT_PASSWORD" =~ [0-9] && "$ROOT_PASSWORD" =~ [^0-9] ]]; then tell "  Use letters and numbers together, try again."
    else break; fi; done
fi
HUB=0; yes_no "  Is a screen connected to the mini PC and do you want to use it as the home hub?" "y" && HUB=1
tell ""
keep_sudo

write_env() {
  [ -f .env ] || cp .env.example .env
  chmod 600 .env
  if [ -n "${ROOT_EMAIL:-}" ]; then envset ROOT_EMAIL "$ROOT_EMAIL"; envset ROOT_NAME "$ROOT_NAME"; envset ROOT_PASSWORD "$ROOT_PASSWORD"; fi
  envset HOST 0.0.0.0
  envset PORT $PORT
  local ip; ip=$(lan_ip); [ -z "$ip" ] || [ -n "$(envget PUBLIC_URL)" ] || envset PUBLIC_URL "http://$ip:$PORT"
  envset KEEP_AWAKE 0
  [ -n "$(envget VISION_TOKEN)" ] || envset VISION_TOKEN "$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')"
}

bar_begin "Installing Tacuìn" 10
step "Installing the basic tools" base_tools
step "Installing Docker" install_docker
step "Preparing the settings" write_env
step "Preparing the data folder" prepare_data
step "Building and starting the app (5-10 minutes the first time)" start_app
step "Waiting for it to answer" wait_ready
step "Checking the administrator account" root_ok
step "Removing the password from .env (root exists now)" forget_password
step "Keeping the mini PC always on" always_on
step "Opening port $PORT to the other devices at home" firewall
bar_end
addresses
if [ "$HUB" -eq 1 ]; then setup_hub; else no_desktop_note; fi
tell ""
tell "  It restarts by itself at every boot. To update, run this same script again."
