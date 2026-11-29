#!/usr/bin/env bash
# Tacuìn su un mini PC di casa con Ubuntu, in Docker. Una volta sola:
#
#   sudo apt install -y git
#   git clone https://github.com/Denzel18/Tacuin.git ~/tacuin
#   bash ~/tacuin/comandi/linux/"Installa su mini PC (Docker).sh"
#
# Chiede solo email, nome e password del root (la prima volta) e se usare lo schermo del mini PC come hub di casa.
# Poi installa Docker, avvia Tacuìn (riparte da solo a ogni accensione) e tiene il mini PC sempre acceso.
#
#   … .sh             installa, oppure aggiorna all'ultima versione se è già installato
#   … .sh stato       stato dei container e indirizzi da aprire
#   … .sh log         log dell'app in tempo reale (Ctrl+C per uscire)
#   … .sh hub         usa lo schermo del mini PC come hub di casa (si apre da solo all'accensione)
#   … .sh togli-hub   non aprire più l'hub all'accensione
#
# Vedi solo una barra di avanzamento; i dettagli finiscono in installazione-minipc.log (mai le password).
set -eEuo pipefail
cd "$(dirname "$0")/../.."          # lo script sta in comandi/linux: lavoro dalla cartella principale
APP=$(pwd)
LOG="$APP/installazione-minipc.log"
PORT=8080
exec 3>&1

# ---------------------------------------------------------------- barra di avanzamento e log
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
bar_end() { CUR_LABEL="Fatto"; [ -t 3 ] && draw && printf '\n' >&3; printf '\n===== %s · tutto ok\n' "$(date '+%H:%M:%S')" >>"$LOG"; }
on_err() {
  local rc=$? line=$1
  [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
  spin_stop
  { echo; echo "!!!!! ERRORE (codice $rc, riga $line) durante: ${CUR_LABEL:-avvio}"; } >>"$LOG" 2>/dev/null || true
  printf '\n\n\033[31m✗ Non è andato a buon fine: %s\033[0m\n' "${CUR_LABEL:-avvio}" >&3
  if [ -s "$LOG" ]; then printf '  Ultime righe del log:\n' >&3; grep -v '^\s*$' "$LOG" | tail -n 6 | sed 's/^/    /' | cut -c1-160 >&3 || true; fi
  printf '\n  Tutti i dettagli sono in %s\n  Rilancia lo stesso comando: riparte da dove si era fermato. Se si ferma ancora, mandami quel file.\n' "$LOG" >&3
  exit "$rc"
}
trap 'on_err $LINENO' ERR
trap 'spin_stop' EXIT
die()  { spin_stop; printf '\nERRORE: %s\n' "$*" >>"$LOG" 2>/dev/null || true; printf '\n\033[31m✗ %s\033[0m\n' "$*" >&3; exit 1; }
tell() { printf '%s\n' "$*" >&3; }
ask() {  # ask VAR "domanda" [predefinito] — la risposta si vede mentre scrivi
  local v def="${3:-}"
  printf '%s%s: ' "$2" "${def:+ [$def]}" >&3
  IFS= read -r v </dev/tty || v=""
  v=${v//$'\e[200~'/}; v=${v//$'\e[201~'/}; v=$(printf '%s' "$v" | tr -d '[:cntrl:]')
  printf -v "$1" '%s' "${v:-$def}"
}
yes_no() { local a; ask a "$1 (s/n)" "$2"; [[ "$a" =~ ^[sSyY] ]]; }

# ---------------------------------------------------------------- utilità
lan_ip() { hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^(192\.168|10\.|172\.(1[6-9]|2[0-9]|3[01]))\.' | head -1 || true; }
envset() {  # envset CHIAVE valore: scrive o sostituisce la riga in .env
  local k=$1 v=$2 tmp
  tmp=$(mktemp)
  if grep -qE "^$k=" .env; then awk -v k="$k" -v v="$v" -F= 'BEGIN{OFS="="} $1==k {print k "=" v; next} {print}' .env >"$tmp"
  else cat .env >"$tmp"; printf '%s=%s\n' "$k" "$v" >>"$tmp"; fi
  cat "$tmp" >.env; rm -f "$tmp"
}
envget() { grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- || true; }

base_tools() {
  command -v curl >/dev/null && command -v git >/dev/null && command -v gpg >/dev/null && { echo "ci sono già"; return; }
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl git gnupg
}
install_docker() {
  if command -v docker >/dev/null && sudo docker compose version >/dev/null 2>&1; then echo "Docker c'è già"; return; fi
  curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
  sudo sh /tmp/get-docker.sh
  sudo systemctl enable --now docker containerd
  sudo usermod -aG docker "$USER" || true
}
always_on() {
  # un server di casa non va mai in sospensione (lo schermo si può comunque spegnere)
  sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
  # se il coperchio si chiude (mini PC con portatile riciclato) non si ferma
  if [ -f /etc/systemd/logind.conf ] && ! grep -q '^HandleLidSwitch=ignore' /etc/systemd/logind.conf; then
    echo 'HandleLidSwitch=ignore' | sudo tee -a /etc/systemd/logind.conf
  fi
}
firewall() {
  if command -v ufw >/dev/null && sudo ufw status | grep -q 'Status: active'; then sudo ufw allow $PORT/tcp comment 'Tacuin'; else echo "firewall non attivo"; fi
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
  # se la password non andava bene il server non crea il root: meglio dirlo subito
  if curl -fsS "http://localhost:$PORT/api/auth" | grep -q '"setup": *true'; then
    sudo docker compose logs --tail 40 tracker
    echo "ROOT NON CREATO: password troppo debole? Servono almeno 8 caratteri, con lettere e numeri insieme."
    return 1
  fi
}
forget_password() { [ -z "$(envget ROOT_PASSWORD)" ] || envset ROOT_PASSWORD ""; }   # il root ormai esiste: la password non resta scritta
update_code() { git pull --ff-only; }
backup_db() {
  [ -f data/tracker.db ] || { echo "nessun database ancora"; return; }
  mkdir -p data/backup
  sudo cp data/tracker.db "data/backup/tracker-$(date +%Y%m%d-%H%M).db"
  sudo chown -R 1000:1000 data/backup
}

# ---------------------------------------------------------------- hub di casa sullo schermo del mini PC
CHROME_DIR="$HOME/.config/tacuin-hub-browser"
AUTOSTART="$HOME/.config/autostart/tacuin-hub.desktop"
browser() { command -v google-chrome-stable || command -v google-chrome || command -v firefox || true; }
install_chrome() {
  # Google Chrome: è il browser che su Linux sa riconoscere la voce («Tocca e parla»). Solo per PC Intel/AMD.
  if command -v google-chrome-stable >/dev/null; then echo "Chrome c'è già"; return; fi
  if [ "$(dpkg --print-architecture)" != "amd64" ]; then echo "PC non Intel/AMD: uso Firefox (senza voce)"; return; fi
  curl -fsSL https://dl.google.com/linux/linux_signing_key.pub | sudo gpg --dearmor --yes -o /usr/share/keyrings/google-chrome.gpg
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" | sudo tee /etc/apt/sources.list.d/google-chrome.list
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y google-chrome-stable
}
kiosk_autostart() {
  local b; b=$(browser); [ -n "$b" ] || { echo "nessun browser trovato"; return 1; }
  local args="--kiosk"
  case "$b" in *chrome*) args="--kiosk --no-first-run --noerrdialogs --disable-infobars --disable-session-crashed-bubble --password-store=basic --user-data-dir=$CHROME_DIR --autoplay-policy=no-user-gesture-required";; esac
  mkdir -p "$(dirname "$AUTOSTART")"
  cat >"$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Name=Tacuìn · hub di casa
Comment=Apre l'hub di Tacuìn a tutto schermo quando l'app è pronta
Exec=sh -c 'until curl -fs http://localhost:$PORT/api/health >/dev/null; do sleep 2; done; exec $b $args http://localhost:$PORT/hub'
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=3
EOF
}
SCREEN="gsettings set org.gnome.desktop.session idle-delay 0; gsettings set org.gnome.desktop.screensaver lock-enabled false; gsettings set org.gnome.desktop.screensaver idle-activation-enabled false; gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type nothing; gsettings set org.gnome.desktop.notifications show-banners false"
screen_on() {
  # niente salvaschermo né blocco: di notte ci pensa la modalità notte dell'hub.
  # Lo rifà a ogni accesso, così funziona anche se lanci lo script da un altro PC via SSH.
  command -v gsettings >/dev/null || { echo "non è GNOME: salto"; return; }
  mkdir -p "$(dirname "$AUTOSTART")"
  printf '[Desktop Entry]\nType=Application\nName=Tacuìn · schermo sempre acceso\nExec=sh -c '"'"'%s'"'"'\nX-GNOME-Autostart-enabled=true\n' "$SCREEN" \
    >"$HOME/.config/autostart/tacuin-schermo.desktop"
  sh -c "$SCREEN" || echo "lo applico al prossimo accesso"
}
auto_login() {
  # all'accensione entra da solo nel tuo utente, così l'hub si apre senza tastiera
  local f=/etc/gdm3/custom.conf
  [ -f "$f" ] || { echo "GDM non trovato: salto l'accesso automatico"; return; }
  sudo sed -i -E '/^\s*#?\s*AutomaticLoginEnable\s*=/d; /^\s*#?\s*AutomaticLogin\s*=/d' "$f"
  sudo sed -i -E "s/^\[daemon\]\s*$/[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=$USER/" "$f"
  grep -q "^AutomaticLogin=$USER" "$f" || printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=%s\n' "$USER" | sudo tee -a "$f"
}
has_desktop() { [ -f /etc/gdm3/custom.conf ] && command -v gsettings >/dev/null; }
no_desktop_note() {
  tell ""
  tell "  Puoi vedere l'hub anche da un altro computer di casa: http://$(lan_ip || true):$PORT/hub"
  tell "  (con la voce: ssh -L $PORT:localhost:$PORT $USER@$(hostname).local e poi http://localhost:$PORT/hub)"
}
# ---- senza interfaccia grafica (Ubuntu Server): «cage» mostra solo Chrome a tutto schermo, niente desktop
UNIT=/etc/systemd/system/tacuin-hub.service
kiosk_packages() {
  # cage = schermo per una sola app; pipewire = audio (voce dell'hub) e microfono; font per le pagine
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y cage pipewire pipewire-pulse wireplumber fonts-dejavu-core fonts-noto-core
  sudo usermod -aG video,render,input,audio "$USER" || true
}
kiosk_service() {
  command -v google-chrome-stable >/dev/null || { echo "Google Chrome non c'è (serve un PC Intel/AMD)"; return 1; }
  sudo tee "$UNIT" >/dev/null <<EOF
[Unit]
Description=Tacuìn · hub di casa a tutto schermo
After=systemd-user-sessions.service network-online.target docker.service
Wants=network-online.target
Conflicts=getty@tty1.service

[Service]
User=$USER
PAMName=login
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
UtmpIdentifier=tty1
UtmpMode=user
Environment=XDG_SESSION_TYPE=wayland
ExecStartPre=/bin/sh -c 'until curl -fs http://localhost:$PORT/api/health >/dev/null; do sleep 2; done'
ExecStart=/usr/bin/cage -s -- /usr/bin/google-chrome-stable --kiosk --ozone-platform=wayland --no-first-run --noerrdialogs --disable-infobars --disable-session-crashed-bubble --password-store=basic --user-data-dir=$CHROME_DIR --autoplay-policy=no-user-gesture-required http://localhost:$PORT/hub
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
  sudo -v </dev/tty
  bar_begin "Hub di casa sullo schermo del mini PC (senza desktop)" 4
  step "Installo Google Chrome (serve per la voce)" install_chrome
  step "Installo lo schermo a tutto schermo e l'audio" kiosk_packages
  step "Apro l'hub da solo all'accensione" kiosk_service
  step "Lo apro adesso" kiosk_start
  bar_end
  tell ""
  tell "  Sullo schermo collegato al mini PC c'è Chrome con l'hub (si riapre da solo a ogni accensione)."
  tell "  Con tastiera e mouse entra con il tuo account Tacuìn e consenti il microfono: poi resta collegato."
  tell "  Per il terminale: Ctrl+Alt+F2. Per non aprirlo più: questo script con «togli-hub»."
}
setup_hub() {
  has_desktop || { setup_hub_server; return 0; }
  sudo -v </dev/tty
  bar_begin "Hub di casa su questo schermo" 4
  step "Installo Google Chrome (serve per la voce)" install_chrome
  step "Apro l'hub da solo all'accensione" kiosk_autostart
  step "Tengo lo schermo acceso e senza blocco" screen_on
  step "Accesso automatico a Ubuntu" auto_login
  bar_end
  tell ""
  tell "  Al prossimo riavvio (sudo reboot) l'hub si apre a tutto schermo."
  tell "  La prima volta entra con il tuo account Tacuìn e consenti il microfono."
  tell "  Per uscire dal tutto schermo: Alt+F4. Per non aprirlo più: questo script con «togli-hub»."
  command -v google-chrome-stable >/dev/null || tell "  Nota: senza Google Chrome la voce non funziona (Firefox non la supporta); puoi sempre scrivere."
}

# ---------------------------------------------------------------- riepilogo
addresses() {
  local ip; ip=$(lan_ip)
  tell ""
  tell "  Tacuìn è acceso. Aprilo da:"
  tell "    · questo mini PC      http://localhost:$PORT   (hub: http://localhost:$PORT/hub)"
  [ -z "$ip" ] || tell "    · telefono e PC di casa  http://$ip:$PORT"
  tell "    · oppure               http://$(hostname).local:$PORT"
  [ -z "$ip" ] || tell "  Consiglio: nel router dai sempre lo stesso indirizzo ($ip) a questo mini PC."
}

# ---------------------------------------------------------------- comandi
case "${1:-}" in
  stato) sudo docker compose ps; addresses; exit 0 ;;
  log) exec sudo docker compose logs -f --tail 100 tracker ;;
  hub) setup_hub; exit 0 ;;
  togli-hub) rm -f "$AUTOSTART" "$HOME/.config/autostart/tacuin-schermo.desktop"
    if [ -f "$UNIT" ]; then sudo systemctl disable --now tacuin-hub.service; sudo rm -f "$UNIT"; sudo systemctl daemon-reload; fi; tell "  Fatto: l'hub non si apre più da solo all'accensione."; exit 0 ;;
  ""|installa|aggiorna) ;;
  *) tell "Comandi: (niente) · stato · log · hub · togli-hub"; exit 1 ;;
esac

[ "$(id -u)" -ne 0 ] || die "lancialo come utente normale (senza sudo): la password di sudo te la chiede lui quando serve"
command -v apt-get >/dev/null || die "questo script è per Ubuntu/Debian"
: >>"$LOG"

if [ -f .env ] && [ -f data/tracker.db ]; then
  # ---------- già installato: aggiorno
  sudo -v </dev/tty
  ( while sleep 50; do sudo -n true 2>/dev/null || exit; done ) 2>/dev/null &
  bar_begin "Aggiorno Tacuìn" 5
  step "Salvo una copia del database" backup_db
  step "Scarico l'ultima versione" update_code
  step "Ricostruisco e riavvio (qualche minuto)" start_app
  step "Aspetto che risponda" wait_ready
  step "Tengo il mini PC sempre acceso" always_on
  bar_end
  addresses
  exit 0
fi

# ---------- prima installazione: le uniche domande
tell ""
tell "  Tacuìn sul mini PC: rispondi a poche domande, poi faccio tutto da solo."
tell ""
if [ -f data/tracker.db ]; then
  tell "  Ho trovato i tuoi dati (data/tracker.db): uso gli account che ci sono già."
elif [ ! -f .env ] || [ -z "$(envget ROOT_EMAIL)" ]; then
  while :; do ask ROOT_EMAIL "  Email dell'amministratore (root)"; ROOT_EMAIL=$(printf '%s' "$ROOT_EMAIL" | tr -d ' ')
    [[ "$ROOT_EMAIL" =~ ^[^@]+@[^@]+\.[a-z]{2,}$ ]] && break; tell "  «$ROOT_EMAIL» non è un indirizzo email valido, riprova."; done
  ask ROOT_NAME "  Il tuo nome" "Amministratore"
  while :; do ask ROOT_PASSWORD "  Password (almeno 8 caratteri, lettere e numeri; si vede mentre scrivi)"
    if [ ${#ROOT_PASSWORD} -lt 8 ]; then tell "  Troppo corta, riprova."
    elif ! [[ "$ROOT_PASSWORD" =~ [0-9] && "$ROOT_PASSWORD" =~ [^0-9] ]]; then tell "  Usa lettere e numeri insieme, riprova."
    else break; fi; done
fi
HUB=0; yes_no "  Hai collegato uno schermo al mini PC e vuoi usarlo come hub di casa?" "s" && HUB=1
tell ""
sudo -v </dev/tty     # la password di sudo, una volta sola qui (non durante la barra)
( while sleep 50; do sudo -n true 2>/dev/null || exit; done ) 2>/dev/null &   # resta valida fino alla fine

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

bar_begin "Installo Tacuìn" 10
step "Installo i programmi di base" base_tools
step "Installo Docker" install_docker
step "Preparo le impostazioni" write_env
step "Preparo la cartella dei dati" prepare_data
step "Costruisco e avvio l'app (la prima volta 5-10 minuti)" start_app
step "Aspetto che risponda" wait_ready
step "Controllo l'account amministratore" root_ok
step "Tolgo la password dal file .env (il root ormai esiste)" forget_password
step "Tengo il mini PC sempre acceso" always_on
step "Apro la porta $PORT agli altri dispositivi di casa" firewall
bar_end
addresses
if [ "$HUB" -eq 1 ]; then setup_hub; else no_desktop_note; fi
tell ""
tell "  Riparte da solo a ogni accensione. Per aggiornare, rilancia questo stesso script."
