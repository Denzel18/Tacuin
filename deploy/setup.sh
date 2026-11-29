#!/usr/bin/env bash
# Prepares a new Ubuntu/Debian server for Tacuìn. Run as root, once:
#   curl -fsSL <this file> -o setup.sh   (or copy it with scp)   →   sudo bash setup.sh
# Does: automatic security updates, firewall, swap, Docker, /opt/tracker folder, nightly backup.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Run it as root (sudo bash setup.sh)"; exit 1; }
DIR=/opt/tracker
REPO_RAW=${REPO_RAW:-}   # optional: "raw" URL of the deploy folder if you want to download the files from there

echo "== Packages and automatic updates"
export DEBIAN_FRONTEND=noninteractive
# on a freshly started VM automatic updates keep apt busy: wait instead of failing
APT="apt-get -o DPkg::Lock::Timeout=600"
$APT update -q
$APT upgrade -yq
$APT install -yq ca-certificates curl ufw unattended-upgrades rsync openssl python3
dpkg-reconfigure -f noninteractive unattended-upgrades

echo "== Swap (useful on 1-2 GB servers)"
if ! swapon --show | grep -q . && [ "$(awk '/MemTotal/{print $2}' /proc/meminfo)" -lt 4000000 ]; then
  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

echo "== Docker"
if ! command -v docker >/dev/null; then
  curl -fsSL https://get.docker.com | sh
fi
systemctl enable --now docker

echo "== Firewall: SSH always, 80/443 only when needed (https profile)"
ufw default deny incoming
ufw default allow outgoing
ufw allow OpenSSH
if [ "${TUNNEL_ONLY:-0}" != 1 ]; then
  ufw allow 80/tcp; ufw allow 443/tcp; ufw allow 443/udp
fi
ufw --force enable

echo "== SSH: no passwords if there is already a key"
if [ -s /root/.ssh/authorized_keys ] || ls /home/*/.ssh/authorized_keys >/dev/null 2>&1; then
  mkdir -p /etc/ssh/sshd_config.d
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' \
    > /etc/ssh/sshd_config.d/10-tracker.conf
  systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
else
  echo "   (no SSH key found: keeping password login. Add a key and run again.)"
fi

echo "== Folder $DIR"
mkdir -p "$DIR/data" "$DIR/backups"
here=$(cd "$(dirname "$0")" && pwd)
for f in docker-compose.yml Caddyfile .env.example backup.sh update.sh restore.sh archive.py aws-s3-backup-policy.json; do
  if [ -f "$here/$f" ] && [ "$here" != "$DIR" ]; then cp "$here/$f" "$DIR/"; fi
  if [ ! -f "$DIR/$f" ] && [ -n "$REPO_RAW" ]; then curl -fsSL "$REPO_RAW/$f" -o "$DIR/$f"; fi
done
chmod +x "$DIR"/*.sh 2>/dev/null || true
chown -R 1000:1000 "$DIR/data"          # Tacuìn runs as user 1000 in the container
if [ ! -f "$DIR/.env" ] && [ -f "$here/.env" ] && [ "$here" != "$DIR" ]; then install -m 600 "$here/.env" "$DIR/.env"; fi
[ -f "$DIR/.env" ] || { cp "$DIR/.env.example" "$DIR/.env"; chmod 600 "$DIR/.env"; }
chmod 600 "$DIR/.env"
# internal key between Tacuìn and the receipt service: create it if missing (nobody needs to remember it)
if grep -q '^VISION_TOKEN=$' "$DIR/.env"; then
  sed -i "s/^VISION_TOKEN=$/VISION_TOKEN=$(openssl rand -hex 24)/" "$DIR/.env"
fi

if [ "${BLOCK_METADATA:-0}" = 1 ]; then
  echo "== Containers can't talk to the VM metadata server (169.254.169.254)"
  # The VM token is only needed by the backup, which runs outside the containers. If one day the app had a flaw
  # that made it call an address chosen by someone else, the token would still be out of reach.
  cat > /etc/systemd/system/tracker-metadata-block.service <<'UNIT'
[Unit]
Description=Blocks Docker containers from reaching the metadata server
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
# On Google Cloud 169.254.169.254 is also the DNS server: block only the metadata API (TCP 80), DNS (53) stays open
ExecStart=/bin/sh -c 'iptables -C DOCKER-USER -d 169.254.169.254 -p tcp --dport 80 -j DROP 2>/dev/null || iptables -I DOCKER-USER -d 169.254.169.254 -p tcp --dport 80 -j DROP'
ExecStop=/bin/sh -c 'iptables -D DOCKER-USER -d 169.254.169.254 -p tcp --dport 80 -j DROP 2>/dev/null || true'

[Install]
WantedBy=multi-user.target
UNIT
  # previous version: blocked everything, DNS included
  iptables -D DOCKER-USER -d 169.254.169.254 -j DROP 2>/dev/null || true
  systemctl daemon-reload
  systemctl enable tracker-metadata-block.service
  systemctl restart tracker-metadata-block.service
fi

echo "== Backup every night at 03:30"
echo "30 3 * * * root $DIR/backup.sh >> /var/log/tracker-backup.log 2>&1" > /etc/cron.d/tracker-backup

# launched by deploy/gcp/deploy.sh: the script does the next steps, no manual instructions
[ "${FROM_DEPLOY:-0}" = 1 ] && { echo "== Server ready"; exit 0; }

cat <<EOF

Done. Next steps:
  1) nano $DIR/.env            → DOMAIN, ROOT_*, SMTP_*, COMPOSE_PROFILES
  2) if the repository is private:
       docker login ghcr.io -u <github-user>   (password = GitHub token with read:packages permission)
  3) cd $DIR && docker compose up -d
  4) open https://<your domain>
EOF
