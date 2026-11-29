#!/usr/bin/env bash
# Tacuìn on Google Cloud: creates the infrastructure (Terraform), prepares the VM and starts the app.
#
# Run it from Google Cloud Shell (in the browser, it already has gcloud; Terraform, if missing, is installed by itself) or from a PC with gcloud.
#
#   ./deploy.sh up        creates/updates everything and starts the app (the first time it only asks for the root email and password)
#   ./deploy.sh update    downloads the latest app version and restarts it (backup first)
#   ./deploy.sh ssh       opens a shell on the VM (through IAP: port 22 is not open to the internet)
#   ./deploy.sh logs      live app logs (Ctrl+C to quit)
#   ./deploy.sh status    container and app status
#   ./deploy.sh backup    backup now (on top of the nightly one)
#   ./deploy.sh stop      stops the VM (backup first): you don't pay for CPU and RAM, only disk and IP (a few euros a month)
#   ./deploy.sh start     starts the VM again; the app restarts by itself
#   ./deploy.sh reset     DELETES EVERYTHING: data, backups and snapshots; recreates the VM from scratch (IP and domain stay)
#
# While it works you only see a progress bar; all the details go to deploy/gcp/install.log
# (passwords and tokens are never written there). If something goes wrong, send that file.
set -eEuo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
DEPLOY=$(cd "$HERE/.." && pwd)
SECRETS="$HERE/app.env"          # the app .env: stays here (chmod 600) and never goes to GitHub
LOG="$HERE/install.log"
# «Dedicated» install (e.g. the private copy used for testing): deploy/gcp/instance.conf sets its name and images.
# Without that file the script is the generic one, with the public images. The Google project is always the open one.
INSTANCE_NAME="Tacuìn"; INSTANCE_IMAGES=""
# shellcheck source=/dev/null
[ ! -f "$HERE/instance.conf" ] || . "$HERE/instance.conf"
exec 3>&1                        # fd 3 = the screen, even when command output goes to the log
# gcloud must never stop waiting for an answer: with the output in the log the question would not be visible
# and the script would look stuck. The only questions are this script's own (and the login, if needed).
export CLOUDSDK_CORE_DISABLE_PROMPTS=1

# ---------------------------------------------------------------- progress bar and log
CUR_I=0; CUR_N=1; CUR_LABEL=""; SPIN=""
FR=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
cols() { local c; c=$(tput cols 2>/dev/null || echo 80); [ "$c" -gt 20 ] 2>/dev/null && echo "$c" || echo 80; }

draw() {  # draw [spinner] [time]
  local pct=$((CUR_I * 100 / CUR_N)) w=20 f lab room
  f=$((CUR_I * w / CUR_N))
  room=$(( $(cols) - w - 18 )); [ "$room" -gt 8 ] || room=8
  lab=$CUR_LABEL; [ ${#lab} -le "$room" ] || lab="${lab:0:$((room - 1))}…"
  printf '\r\033[K  [%s%s] %3d%%  %s %s %s' "$(printf '%*s' "$f" '' | sed 's/ /█/g')" "$(printf '%*s' $((w - f)) '' | sed 's/ /░/g')" \
    "$pct" "$lab" "${1:-}" "${2:-}" >&3
}
spin_start() {
  if [ ! -t 3 ]; then printf '  [%d/%d] %s\n' "$((CUR_I + 1))" "$CUR_N" "$CUR_LABEL" >&3; return 0; fi
  ( trap - ERR; t0=$SECONDS; i=0
    while :; do draw "${FR[i % 10]}" "$((SECONDS - t0))s"; i=$((i + 1)); sleep 0.2; done ) 2>/dev/null &
  SPIN=$!
}
spin_stop() {
  if [ -n "$SPIN" ]; then kill "$SPIN" 2>/dev/null || true; wait "$SPIN" 2>/dev/null || true; SPIN=""; fi
}
bar_begin() {  # bar_begin "Title" number_of_steps
  CUR_I=0; CUR_N=$2
  { echo "########## $(date '+%Y-%m-%d %H:%M:%S') · $1"; echo; } >>"$LOG"
  printf '\n\033[1m%s\033[0m\n' "$1" >&3
}
step() {  # step "What I am doing" command [arguments]: the command output goes only to the log
  CUR_LABEL=$1; shift
  printf '\n===== %s · %s\n' "$(date '+%H:%M:%S')" "$CUR_LABEL" >>"$LOG"
  spin_start
  "$@" >>"$LOG" 2>&1
  spin_stop
  CUR_I=$((CUR_I + 1))
}
bar_end() {
  CUR_LABEL="Done"; [ -t 3 ] && draw && printf '\n' >&3
  printf '\n===== %s · all ok\n' "$(date '+%H:%M:%S')" >>"$LOG"
}
on_err() {
  local rc=$? line=$1
  [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0   # inside $(…): the caller decides
  spin_stop
  { echo; echo "!!!!! ERROR (code $rc, line $line of deploy.sh) during: ${CUR_LABEL:-start}"; } >>"$LOG" 2>/dev/null || true
  printf '\n\n\033[31m✗ Failed: %s\033[0m\n' "${CUR_LABEL:-start}" >&3
  if [ -s "$LOG" ]; then
    printf '  Last lines of the log:\n' >&3
    grep -v '^\s*$' "$LOG" | tail -n 6 | sed 's/^/    /' | cut -c1-160 >&3 || true
  fi
  printf '\n  All the details are in %s\n  Run the same command again: it picks up where it stopped. If it stops again, send that file.\n' "$LOG" >&3
  exit "$rc"
}
trap 'on_err $LINENO' ERR
trap 'spin_stop' EXIT

say()  { printf '\n== %s\n' "$*"; }   # inside the steps: goes to the log
die()  {
  spin_stop
  printf '\nERROR: %s\n' "$*" >>"$LOG" 2>/dev/null || true
  printf '\n\n\033[31m✗ %s\033[0m\n' "$*" >&3
  [ ! -s "$LOG" ] || printf '  Details in %s\n' "$LOG" >&3
  exit 1
}
tell() { printf '%s\n' "$*" >&3; }   # a message for you, even in the middle of a step
need() { command -v "$1" >/dev/null || die "«$1» is missing: use Google Cloud Shell (it has it already) or install it"; }

# ---------------------------------------------------------------- questions (always visible on screen)
ask() {  # ask VAR "question" [default]
  local v def="${3:-}" again=""
  [ -z "$SPIN" ] || { spin_stop; again=1; printf '\n' >&3; }
  # the answer is visible while typing: with hidden text, pasting from a phone often doesn't work
  printf '%s%s: ' "$2" "${def:+ [$def]}" >&3
  IFS= read -r v </dev/tty || v=""
  # when pasting, some terminals add invisible codes (ESC[200~ … ESC[201~, \r): remove them
  v=${v//$'\e[200~'/}; v=${v//$'\e[201~'/}; v=$(printf '%s' "$v" | tr -d '[:cntrl:]')
  printf -v "$1" '%s' "${v:-$def}"
  [ -z "$again" ] || spin_start
}
ask_email() {  # ask_email VAR "question"
  local e
  while :; do
    ask e "$2"; e=$(printf '%s' "$e" | tr -d ' ')
    if [[ "$e" =~ ^[^@]+@[^@]+\.[a-z]{2,}$ ]]; then printf -v "$1" '%s' "$e"; return; fi
    tell "  «$e» is not a valid email address, try again."
  done
}

# ---------------------------------------------------------------- Google Cloud
# reads a value from terraform.tfvars; if missing, the variables.tf default (so stop/start/update don't need Terraform)
tfvar() {
  local v=""
  [ -f "$HERE/terraform.tfvars" ] && v=$(grep -E "^\s*$1\s*=" "$HERE/terraform.tfvars" | head -1 | sed -E 's/[^"]*"([^"]*)".*/\1/')
  [ -n "$v" ] || v=$(awk -v n="$1" '$1=="variable" && $2=="\""n"\"" {f=1} f && $1=="default" {gsub(/"/,"",$3); print $3; exit}' "$HERE/variables.tf")
  printf '%s' "$v"
}
# Cloud Shell (especially from the phone app or after a long time) can restart with no account linked:
# then gcloud says «You do not currently have an active account selected». Here we log in again.
login() {
  if gcloud auth print-access-token >/dev/null 2>&1; then return; fi
  spin_stop
  tell ""
  tell "  Cloud Shell is not linked to your Google account (happens often from the phone app)."
  tell "  1) tap the link shown below and pick the project account"
  tell "  2) allow access, copy the code Google shows you"
  tell "  3) come back here, paste it and press Enter"
  tell ""
  CLOUDSDK_CORE_DISABLE_PROMPTS=0 gcloud auth login --update-adc --no-launch-browser </dev/tty >&3 2>&3 \
    || die "login failed: try again, or open Cloud Shell from the browser (shell.cloud.google.com)"
}
target() {
  [ -f "$HERE/terraform.tfvars" ] || die "deploy/gcp/terraform.tfvars is missing: run «./deploy.sh up» first (if you are on another device, check you are in the same folder: cd ~/Tacuin/deploy/gcp)"
  need gcloud
  login
  PROJECT=$(tfvar project_id); ZONE=$(tfvar zone); VM=$(tfvar name)
  [[ "$ZONE" =~ ^[a-z]+-[a-z]+[0-9]+-[a-z]$ ]] || die "invalid zone in terraform.tfvars: «$ZONE»"
  gcloud config set project "$PROJECT" >/dev/null 2>&1 || true
}

tfout() { terraform -chdir="$HERE" output -raw "$1" 2>/dev/null; }

# Cloud Shell sometimes no longer has Terraform (there's a message with instructions instead): install it in your home
TF_VERSION=1.9.8
ensure_terraform() {
  export PATH="$HOME/.local/bin:$PATH"
  terraform version 2>/dev/null | grep -q '^Terraform v' && { terraform version | head -1; return 0; }
  say "Installing Terraform $TF_VERSION in your home (once)"
  need curl; need unzip
  local arch tmp; arch=$(uname -m); case "$arch" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; esac
  tmp=$(mktemp -d)
  local base="https://releases.hashicorp.com/terraform/${TF_VERSION}" zip="terraform_${TF_VERSION}_linux_${arch}.zip"
  curl -fsSL "$base/$zip" -o "$tmp/$zip" && curl -fsSL "$base/terraform_${TF_VERSION}_SHA256SUMS" -o "$tmp/SUMS" \
    || die "can't download Terraform from releases.hashicorp.com"
  # check the checksum published by HashiCorp: if the file was tampered with, stop
  (cd "$tmp" && grep " $zip\$" SUMS | sha256sum -c --quiet -) || { rm -rf "$tmp"; die "invalid Terraform checksum: download stopped"; }
  mkdir -p "$HOME/.local/bin"; unzip -oq "$tmp/$zip" terraform -d "$HOME/.local/bin"; rm -rf "$tmp"
  hash -r
  terraform version 2>/dev/null | grep -q '^Terraform v' || die "Terraform install failed"
  echo "  Done: $(terraform version | head -1)"
}
remote() { gcloud compute ssh "$VM" --zone "$ZONE" --project "$PROJECT" --tunnel-through-iap --quiet --command "$1"; }
vm_status() { gcloud compute instances describe "$VM" --zone "$ZONE" --project "$PROJECT" --format='value(status)'; }

wait_ssh() {
  say "Waiting for the VM to be ready for SSH (via IAP)…"
  for _ in $(seq 1 30); do
    if remote "true" >/dev/null 2>&1; then echo "  ready"; return 0; fi
    sleep 10
  done
  die "the VM does not answer over SSH: check in the console that it is running and retry «./deploy.sh up»"
}

# ---------------------------------------------------------------- install steps
project_ok() { [ -n "$1" ] && [ "$(gcloud projects describe "$1" --format='value(lifecycleState)' 2>/dev/null || true)" = ACTIVE ]; }

# The Google project is the one open in Cloud Shell (top of the console). If the folder was set up for
# another project, or a deleted one, set the old configuration aside and follow the open one.
stash_config() {
  local old; old="$HERE/old-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$old"
  for f in terraform.tfvars terraform.tfstate terraform.tfstate.backup app.env .terraform; do [ ! -e "$HERE/$f" ] || mv "$HERE/$f" "$old/"; done
  tell "  The previous configuration is in $old"
}
pick_project() {
  local PID ALL CUR
  CUR=$(gcloud config get-value project 2>/dev/null || true)
  project_ok "$CUR" || CUR=""   # Cloud Shell also remembers deleted projects
  if [ -f "$HERE/terraform.tfvars" ]; then
    PID=$(tfvar project_id)
    if project_ok "$PID" && { [ -z "$CUR" ] || [ "$CUR" = "$PID" ]; }; then return 0; fi
    if [ -n "$CUR" ] && project_ok "$PID"; then
      tell "  Cloud Shell has project «$CUR» open (this folder used «$PID»): installing on «$CUR»."
    else
      tell "  Project «$PID» no longer exists (deleted?): starting over."
    fi
    stash_config
  fi
  PID=$CUR
  if [ -z "$PID" ]; then
    ALL=$(gcloud projects list --filter='lifecycleState:ACTIVE' --format='value(projectId)' 2>/dev/null || true)
    case "$(grep -c . <<<"$ALL" || true)" in
      0) # new account, no projects: create one
         PID="tacuin-$(od -An -N3 -tu4 /dev/urandom | tr -dc 0-9 | cut -c1-6)"
         tell "  You have no Google Cloud projects yet: creating «$PID»."
         gcloud projects create "$PID" --name="Tacuin" >>"$LOG" 2>&1 \
           || die "Google did not let me create the project: the reason is in the log" ;;
      1) PID=$ALL ;;   # only one project: that's it
      *) tell "  Your Google Cloud projects:"; sed 's/^/    /' <<<"$ALL" >&3
         ask PID "Which project should Tacuìn be installed on? (type the ID)" ;;
    esac
  fi
  [[ "$PID" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || die "«$PID» does not look like a project ID (all lowercase, e.g. tacuin-123456)"
  gcloud config set project "$PID" >>"$LOG" 2>&1 || true
  sed "s|^project_id = \"[^\"]*\"|project_id = \"$PID\"|" "$HERE/terraform.tfvars.example" > "$HERE/terraform.tfvars"
  tell "  Google Cloud project: $PID"
}

# Without billing Google won't create the VM. If there is only one billing account I link it;
# if there are none, explain how to create one (a card is needed; new accounts get free credit).
ensure_billing() {
  local PID on ACC n
  PID=$(tfvar project_id)
  # the billing API is free and can be enabled even on a project without billing
  gcloud services enable cloudbilling.googleapis.com --project "$PID" >>"$LOG" 2>&1 || true
  on=$(gcloud billing projects describe "$PID" --format='value(billingEnabled)' 2>>"$LOG" || true)
  [ "${on,,}" = true ] && return 0
  ACC=$(gcloud billing accounts list --filter='open=true' --format='value(name.basename(),displayName)' 2>>"$LOG" || true)
  n=$(grep -c . <<<"$ACC" || true)
  if [ "$n" = 0 ]; then
    tell ""
    tell "  Project $PID has no billing: without it, Google won't create the VM."
    tell "  1) open https://console.cloud.google.com/billing/create and create a billing account"
    tell "     (a card is needed; new accounts get free credit for the first months)"
    tell "  2) come back here and run the same command again: I link it to the project."
    die "billing to be enabled"
  fi
  if [ "$n" = 1 ]; then
    ACC=$(cut -f1 <<<"$ACC")
  else
    tell "  Your billing accounts:"; sed 's/\t/   /; s/^/    /' <<<"$ACC" >&3
    ask ACC "Which one should I link to project $PID? (type the ID, first column)"
  fi
  tell "  Linking billing account $ACC to project $PID."
  # a just-created project is sometimes not «visible» to billing yet: retry for a couple of minutes
  local try
  for try in 1 2 3 4 5 6; do
    gcloud billing projects link "$PID" --billing-account="$ACC" >>"$LOG" 2>&1 && return 0
    [ "$try" = 6 ] || { tell "  The project is not ready for billing yet, retrying in 20 seconds ($try/5)…"; sleep 20; }
  done
  tell ""
  tell "  Google won't let me link billing to project $PID with account $(gcloud config get-value account 2>/dev/null)."
  tell "  It usually means the project was created with another Google account, or that it was deleted."
  tell "  You can link it by hand: https://console.cloud.google.com/billing/linkedaccount?project=$PID"
  die "billing not linked: run the script again after linking it"
}

ask_root() {  # the only questions of the first install
  tell ""
  tell "  Root account: you will sign in to Tacuìn with this email and password."
  tell "  Invitation email, domain, owner details and username are set later from the app."
  ask_email ROOT_EMAIL "Root email (it is your username to sign in)"
  while :; do
    ask ROOT_PASSWORD "Root password (at least 10 characters; empty = I create one)"
    if [ -z "$ROOT_PASSWORD" ]; then ROOT_PASSWORD=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20); GEN_PW=1; break; fi
    [ ${#ROOT_PASSWORD} -ge 10 ] && break
    tell "  Too short (${#ROOT_PASSWORD} characters), try again."
  done
}

enable_apis() {
  # On a new project the APIs are off and Terraform can't even read the project: enable them first
  local PID MISSING=() ON a
  PID=$(tfvar project_id)
  gcloud config set project "$PID"
  ON=$(gcloud services list --enabled --project "$PID" --format='value(config.name)' 2>/dev/null || true)
  for a in cloudresourcemanager serviceusage iam compute iap oslogin storage logging monitoring; do
    grep -qx "$a.googleapis.com" <<<"$ON" || MISSING+=("$a.googleapis.com")
  done
  if [ ${#MISSING[@]} -gt 0 ]; then
    gcloud services enable --project "$PID" "${MISSING[@]}" \
      || die "Google refused to enable the services (billing, permissions or wrong project): the reason is in the log"
  fi
  echo "services enabled"
}

tf_apply() {
  terraform -chdir="$HERE" init -input=false -no-color  # no -upgrade: versions stay the ones in .terraform.lock.hcl
  if ! terraform -chdir="$HERE" state list 2>/dev/null | grep -q google_compute_instance.vm; then
    terraform -chdir="$HERE" apply -input=false -no-color -auto-approve   # first install: just create
    return
  fi
  # existing infrastructure: apply by myself, but ask first if something would be deleted
  local rc=0 summary del
  terraform -chdir="$HERE" plan -input=false -no-color -detailed-exitcode -out="$HERE/.tfplan" || rc=$?
  [ "$rc" -ne 1 ] || die "Terraform can't prepare the changes"
  if [ "$rc" -eq 2 ]; then
    summary=$(terraform -chdir="$HERE" show -no-color "$HERE/.tfplan" | grep -E '^Plan:' || true)
    echo "$summary"
    del=$(sed -nE 's/.* ([0-9]+) to destroy.*/\1/p' <<<"$summary"); del=${del:-0}
    if [ "$del" -gt 0 ]; then
      local ok
      tell ""; tell "  Terraform wants to delete and recreate $del resources (list in the log). With the VM, unsaved data is lost."
      ask ok "Continue? type y for yes" "n"
      [[ "${ok,,}" =~ ^[ys] ]] || { rm -f "$HERE/.tfplan"; die "cancelled: the infrastructure was not touched"; }
    fi
    terraform -chdir="$HERE" apply -input=false -no-color "$HERE/.tfplan"
  else
    echo "no infrastructure changes"
  fi
  rm -f "$HERE/.tfplan"
}

vm_on() {
  target
  [ "$(vm_status)" = RUNNING ] || gcloud compute instances start "$VM" --zone "$ZONE" --project "$PROJECT" --quiet
  echo "VM running"
}

write_env() {
  if [ -f "$SECRETS" ] && grep -q '^DOMAIN=..*' "$SECRETS"; then echo "configuration already present"; return 0; fi
  [ ! -f "$SECRETS" ] || mv "$SECRETS" "$SECRETS.old"
  local DOMAIN ROOT_NAME PASS IP BUCKET
  # the name can be changed from the Profile: meanwhile use the part before the @ (mario.rossi → Mario Rossi)
  ROOT_NAME=$(printf '%s' "${ROOT_EMAIL%%@*}" | tr '._-' '   ' | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) substr($i,2)} 1')
  # temporary address with real HTTPS: sslip.io answers with the IP written in the name (34-154-57-95.sslip.io → 34.154.57.95).
  # Your own domain is added from the app (Settings → Server → Domain) and becomes the main one.
  IP=$(tfout ip || true)
  [[ "$IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "can't find the VM IP (terraform output ip): run «./deploy.sh up» again"
  DOMAIN="${IP//./-}.sslip.io"
  PASS=$(openssl rand -base64 33 | tr -d '\n')
  BUCKET=$(tfout backup_bucket || true)
  umask 077
  # Write with Python (no special-character problems) to a temporary file, then check it and rename it:
  # if something goes wrong no empty or half-written app.env is left behind
  V_COMPOSE_PROFILES=https V_DOMAIN=$DOMAIN V_ROOT_EMAIL=$ROOT_EMAIL V_ROOT_NAME=$ROOT_NAME \
  V_ROOT_PASSWORD=$ROOT_PASSWORD V_SMTP_HOST='' V_SMTP_PORT=587 V_SMTP_SECURITY=starttls V_SMTP_USER='' V_SMTP_PASSWORD='' V_SMTP_FROM='' \
  V_BACKUP_PASSPHRASE=$PASS V_BACKUP_GCS_BUCKET=$BUCKET \
  V_PUBLIC_IP="$IP" V_VISION_URL=http://vision:8090 V_VISION_TOKEN="$(openssl rand -hex 24)" \
  python3 - "$DEPLOY/.env.example" "$SECRETS.tmp" <<'EOPY2'
import os, sys
vals = {k[2:]: v for k, v in os.environ.items() if k.startswith("V_")}
out = []
for line in open(sys.argv[1], encoding="utf-8"):
    key = line.split("=", 1)[0]
    if "=" in line and not line.lstrip().startswith("#") and key in vals:
        line = f"{key}={vals.pop(key)}\n"
    out.append(line)
out += [f"{k}={v}\n" for k, v in vals.items()]   # keys missing from the template: append them
open(sys.argv[2], "w", encoding="utf-8").writelines(out)
EOPY2
  grep -q '^DOMAIN=..*' "$SECRETS.tmp" || { rm -f "$SECRETS.tmp"; die "could not write the configuration"; }
  mv "$SECRETS.tmp" "$SECRETS"
  chmod 600 "$SECRETS"
  echo "configuration saved in $SECRETS (site $DOMAIN)"
  [ -z "${GEN_PW:-}" ] || ROOT_PW_SHOW=$ROOT_PASSWORD   # shown at the end, together with the address
  BACKUP_PASS_SHOW=$PASS
}

copy_files() {
  remote "rm -rf ~/deploy && mkdir -p ~/deploy"
  gcloud compute scp --zone "$ZONE" --project "$PROJECT" --tunnel-through-iap --quiet \
    "$DEPLOY/docker-compose.yml" "$DEPLOY/Caddyfile" "$DEPLOY/.env.example" "$DEPLOY/setup.sh" "$DEPLOY/backup.sh" \
    "$DEPLOY/update.sh" "$DEPLOY/restore.sh" "$DEPLOY/archive.py" "$VM:~/deploy/"
  # gcloud compute ssh via IAP doesn't forward stdin reliably: the configuration travels inside the command
  # itself, in base64, through the encrypted tunnel (only you are on the VM), and is written directly with mode 600
  local B64; B64=$(base64 -w0 < "$SECRETS")
  remote "sudo mkdir -p /opt/tracker && echo '$B64' | base64 -d | sudo tee /opt/tracker/.env >/dev/null && sudo chmod 600 /opt/tracker/.env"
  if ! remote "sudo grep -q '^DOMAIN=..*' /opt/tracker/.env"; then
    echo "Diagnostics: local lines $(grep -c . "$SECRETS"), local DOMAIN: $(grep -c '^DOMAIN=..*' "$SECRETS")"
    remote "sudo ls -la /opt/tracker/; echo lines on the VM: \$(sudo grep -c . /opt/tracker/.env)" || true
    die "the configuration did not reach the VM"
  fi
  echo "files and configuration copied"
}

prepare_vm() { remote "sudo BLOCK_METADATA=1 FROM_DEPLOY=1 bash ~/deploy/setup.sh"; }

# Docker images of the repository the script is run from (this project, a fork or the old private copy)
image_repo() {
  local u; u=$(git -C "$HERE" config --get remote.origin.url 2>/dev/null || true)
  u=${u%.git}; u=${u#*github.com[:/]}
  [[ "$u" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] && echo "ghcr.io/${u,,}"
}
set_image() {
  local img; img=$(image_repo || true)
  [ -n "$img" ] || return 0
  remote "cd /opt/tracker && if sudo grep -q '^TACUIN_IMAGE=' .env; then sudo sed -i 's|^TACUIN_IMAGE=.*|TACUIN_IMAGE=$img|' .env; else echo 'TACUIN_IMAGE=$img' | sudo tee -a .env >/dev/null; fi"
  echo "Images: $img"
}
# the code is the same as the public project: if your repository images are private, use the public ones
PUBLIC_IMAGE=ghcr.io/denzel18/tacuin
use_public_image() {
  remote "cd /opt/tracker && sudo sed -i 's|^TACUIN_IMAGE=.*|TACUIN_IMAGE=$PUBLIC_IMAGE|' .env && sudo grep -q '^TACUIN_IMAGE=' .env || echo 'TACUIN_IMAGE=$PUBLIC_IMAGE' | sudo tee -a .env >/dev/null"
}
images() {
  set_image
  if remote "cd /opt/tracker && sudo docker compose pull -q tracker"; then
    echo "images downloaded"
  elif [ "$INSTANCE_IMAGES" != own ] && use_public_image && remote "cd /opt/tracker && sudo docker compose pull -q tracker"; then
    echo "public project images ($PUBLIC_IMAGE)"
  elif remote "sudo test -f /root/.docker/config.json && sudo grep -q ghcr.io /root/.docker/config.json"; then
    echo "GitHub access already configured"
  else
    local GH_USER GH_TOKEN T64
    tell ""
    tell "  The app images are private: a GitHub token with only the «read:packages» permission is needed"
    tell "  (github.com → Settings → Developer settings → Personal access tokens → Tokens (classic))."
    ask GH_USER "GitHub user"
    ask GH_TOKEN "Token"
    # the token travels in the encrypted tunnel and reaches docker via stdin (not left in the VM history nor in the log)
    T64=$(printf '%s' "$GH_TOKEN" | base64 -w0)
    remote "echo '$T64' | base64 -d | sudo docker login ghcr.io -u '$GH_USER' --password-stdin" >/dev/null \
      || die "GitHub rejected the token: a (classic) token with «read:packages» is needed"
  fi
}

start_app() {
  remote "cd /opt/tracker && sudo docker compose pull -q && (sudo docker compose up -d --wait --wait-timeout 180 vision || echo 'WARNING: the receipt service is not answering yet') && sudo docker compose up -d --remove-orphans && sleep 15 && sudo docker compose ps"
  local ok=""
  for _ in 1 2 3 4 5 6; do
    if remote "cd /opt/tracker && sudo docker compose exec -T tracker python -c \"import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8080/api/health',timeout=5).read().decode())\""; then ok=1; break; fi
    sleep 10
  done
  [ -n "$ok" ] || die "the app does not answer after starting"
  if remote "cd /opt/tracker && sudo docker compose exec -T tracker python -c \"import os,urllib.request;urllib.request.urlopen(os.environ['VISION_URL']+'/health',timeout=5)\""; then
    echo "receipt photos: active"
  else
    VISION_WARN=1; echo "WARNING: receipt photos not active (docker compose logs vision)"
  fi
}

# ---------------------------------------------------------------- commands
cmd_up() {
  need gcloud; need openssl; need python3
  [ -n "${KEEP_LOG:-}" ] || { : >"$LOG"; chmod 600 "$LOG"; }
  login                     # Google login, if needed, before the bar
  pick_project
  ensure_billing
  [ -f "$SECRETS" ] && grep -q '^DOMAIN=..*' "$SECRETS" || ask_root

  bar_begin "Installing $INSTANCE_NAME on Google Cloud" 10
  step "Preparing the tools" ensure_terraform
  export PATH="$HOME/.local/bin:$PATH"
  step "Enabling Google services" enable_apis
  step "Creating the infrastructure (VM, network, backup)" tf_apply
  step "Starting the VM" vm_on
  step "Saving the configuration" write_env
  step "Waiting for the VM to answer" wait_ssh
  step "Copying files to the VM" copy_files
  step "Preparing the server (Docker, firewall, backup)" prepare_vm
  step "Downloading the app" images
  step "Starting Tacuìn" start_app
  bar_end

  local IP DOMAIN
  IP=$(tfout ip || true); DOMAIN=$(grep '^DOMAIN=' "$SECRETS" | cut -d= -f2)
  tell ""
  tell "✓ Tacuìn is online: https://$DOMAIN"
  tell "  (the HTTPS certificate arrives by itself: if it doesn't open the first time, retry in a minute)"
  tell ""
  tell "  • Sign in with $(grep '^ROOT_EMAIL=' "$SECRETS" | cut -d= -f2) and your password."
  tell "  • The setup wizard asks for the rest: invitation email, domain, owner details, username."
  tell "    For your domain: create a DNS A record → $IP, then add it from Settings → Server → Domain."
  [ -z "${VISION_WARN:-}" ] || tell "  • Receipt photos not active yet: details in $LOG"
  [ -z "${ROOT_PW_SHOW:-}" ] || tell "  • Root password (generated): $ROOT_PW_SHOW   ← save it in your password manager"
  if [ -n "${BACKUP_PASS_SHOW:-}" ]; then
    tell "  • Backup passphrase: $BACKUP_PASS_SHOW"
    tell "    ↑ save it in your password manager: without it the encrypted backups can't be opened (it's also in deploy/gcp/app.env)."
  fi
  tell ""
}

update_files() {
  remote "rm -rf ~/deploy && mkdir -p ~/deploy"
  gcloud compute scp --zone "$ZONE" --project "$PROJECT" --tunnel-through-iap --quiet \
    "$DEPLOY/docker-compose.yml" "$DEPLOY/Caddyfile" "$DEPLOY/.env.example" "$DEPLOY/backup.sh" \
    "$DEPLOY/update.sh" "$DEPLOY/restore.sh" "$DEPLOY/archive.py" "$VM:~/deploy/"
  set_image
  # Tacuìn needs the public IP to check new domains added from the interface
  IP=$(gcloud compute instances describe "$VM" --zone "$ZONE" --project "$PROJECT" --format='value(networkInterfaces[0].accessConfigs[0].natIP)' 2>/dev/null || true)
}
update_run() {
  remote "set -e; cd /opt/tracker
    CH=\$(sudo sha256sum Caddyfile 2>/dev/null | cut -c1-64 || true)
    for f in docker-compose.yml Caddyfile .env.example backup.sh update.sh restore.sh archive.py; do sudo install -m \$( [ \"\${f##*.}\" = sh ] && echo 755 || echo 644 ) ~/deploy/\$f \$f; done
    if [ -n '$IP' ] && ! sudo grep -q '^PUBLIC_IP=' .env; then echo 'PUBLIC_IP=$IP' | sudo tee -a .env >/dev/null; fi
    sudo ./update.sh
    if [ \"\$CH\" != \"\$(sudo sha256sum Caddyfile | cut -c1-64)\" ]; then sudo docker compose restart caddy >/dev/null 2>&1 || true; echo 'Caddy restarted with the new configuration.'; fi"
}
cmd_update() {
  : >"$LOG"; chmod 600 "$LOG"
  if [ ! -f "$HERE/terraform.tfvars" ]; then
    local go
    tell ""; tell "  Tacuìn has not been installed on Google Cloud from this folder yet."
    ask go "Install it now? (Y/n)" "y"
    [[ "${go,,}" =~ ^[ys] ]] || die "cancelled"
    KEEP_LOG=1 cmd_up; return
  fi
  target
  if ! remote "test -f /opt/tracker/.env" >>"$LOG" 2>&1; then
    tell ""; tell "  Tacuìn is not on VM «$VM» yet (new VM or interrupted install): installing it now."
    KEEP_LOG=1 cmd_up; return
  fi
  local IP=""
  bar_begin "Updating $INSTANCE_NAME" 2
  step "Copying the updated files" update_files
  step "Backup, new version and restart" update_run
  bar_end
  tell "✓ Updated. Details in $LOG"
}
cmd_ssh()    { target; gcloud compute ssh "$VM" --zone "$ZONE" --project "$PROJECT" --tunnel-through-iap; }
cmd_logs()   { target; remote "cd /opt/tracker && sudo docker compose logs -f --tail 100 tracker"; }
cmd_status() { target; remote "cd /opt/tracker && sudo docker compose ps && uptime && df -h / | tail -1"; }
cmd_backup() {
  : >"$LOG"; target
  bar_begin "Backup" 1
  step "Encrypted backup to the bucket" remote "sudo /opt/tracker/backup.sh"
  bar_end
  tell "✓ Backup done."
}

stop_backup() { remote "sudo /opt/tracker/backup.sh" || echo "(backup failed: stopping anyway, the data stays on the disk)"; }
cmd_stop() {
  : >"$LOG"; target
  [ "$(vm_status)" = RUNNING ] || { tell "The VM is already stopped ($(vm_status))."; return; }
  bar_begin "Stopping the VM" 2
  step "Backup before stopping" stop_backup
  step "Stopping the VM" gcloud compute instances stop "$VM" --zone "$ZONE" --project "$PROJECT" --quiet
  bar_end
  tell ""
  tell "Stopped. The site, notifications, reminders and the nightly backup are off until you start it again."
  tell "While it is stopped you only pay for disk, snapshots and static IP (a few euros a month), not the VM."
  tell "To start it again:  ./deploy.sh start"
}

wait_app() {
  for _ in $(seq 1 18); do
    if remote "cd /opt/tracker && sudo docker compose exec -T tracker python -c \"import urllib.request;urllib.request.urlopen('http://127.0.0.1:8080/api/health',timeout=5)\""; then return 0; fi
    sleep 10
  done
  remote "cd /opt/tracker && sudo docker compose up -d && sudo docker compose ps"
}
cmd_start() {
  : >"$LOG"; target
  bar_begin "Starting Tacuìn again" 3
  step "Starting the VM" vm_on
  step "Waiting for the VM to answer" wait_ssh
  step "Waiting for Tacuìn to restart" wait_app
  bar_end
  tell "✓ Tacuìn is online again: https://$(grep '^DOMAIN=' "$SECRETS" 2>/dev/null | cut -d= -f2)"
}

# Start from scratch: no old data anywhere (VM, backups in the bucket, disk snapshots).
# The static IP, the network and the bucket stay: the domain keeps pointing here.
reset_unprotect() {
  terraform -chdir="$HERE" init -input=false -no-color
  terraform -chdir="$HERE" apply -input=false -no-color -auto-approve -var deletion_protection=false -target=google_compute_instance.vm
}
reset_bucket() {
  local BUCKET; BUCKET=$(tfout backup_bucket || true)
  [ -z "$BUCKET" ] || gcloud storage rm --recursive --all-versions "gs://$BUCKET/**" --project "$PROJECT" --quiet || echo "(bucket already empty)"
}
reset_vm() {
  terraform -chdir="$HERE" apply -input=false -no-color -auto-approve -var deletion_protection=false \
    -replace=google_compute_instance.vm -replace=google_compute_disk_resource_policy_attachment.snapshots
  # the old disk snapshots stay until I delete them (KEEP_AUTO_SNAPSHOTS rule)
  local SNAPS
  SNAPS=$(gcloud compute snapshots list --project "$PROJECT" --filter="sourceDisk~/disks/$VM\$" --format='value(name)' 2>/dev/null || true)
  # shellcheck disable=SC2086
  [ -z "$SNAPS" ] || gcloud compute snapshots delete $SNAPS --project "$PROJECT" --quiet
}
cmd_reset() {
  need gcloud; : >"$LOG"; target
  export PATH="$HOME/.local/bin:$PATH"
  tell ""
  tell "WARNING: this command permanently deletes"
  tell "  • the VM «$VM» and its disk: Tacuìn users, expenses, appointments, journal, settings"
  tell "  • all the backups in the bucket and all the disk snapshots"
  tell "Then it recreates the VM from scratch and starts an empty Tacuìn. The static IP, the network and the (empty) bucket stay."
  tell "There is no going back."
  local ok again
  ask ok "To continue type DELETE EVERYTHING"
  [ "$ok" = "DELETE EVERYTHING" ] || die "cancelled: nothing was touched"
  ask again "Also redo the root email and password? (y/N)" "n"

  bar_begin "Deleting everything" 4
  step "Preparing the tools" ensure_terraform
  step "Removing deletion protection" reset_unprotect
  step "Deleting the backups in the bucket" reset_bucket
  step "Recreating the VM from scratch" reset_vm
  bar_end
  if [[ "${again,,}" =~ ^[ys] ]] && [ -f "$SECRETS" ]; then
    mv "$SECRETS" "$SECRETS.old"; tell "  The old configuration is in $SECRETS.old"
  fi
  KEEP_LOG=1 cmd_up   # also puts deletion protection back (deletion_protection in terraform.tfvars)
  tell "Tacuìn restarted empty. For 7 days Google keeps the files deleted from the bucket in a recoverable bin."
}

case "${1:-}" in
  up) cmd_up ;; update) cmd_update ;; ssh) cmd_ssh ;; logs) cmd_logs ;; status) cmd_status ;; backup) cmd_backup ;;
  stop) cmd_stop ;; start) cmd_start ;; reset) cmd_reset ;;
  *) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
