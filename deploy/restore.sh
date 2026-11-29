#!/usr/bin/env bash
# Restores a backup made by backup.sh.  Usage: ./restore.sh backups/tracker-2026-11-01_0330.tar.gz[.enc]
set -euo pipefail
cd "$(dirname "$0")"
f=${1:?"give the backup file, e.g. ./restore.sh backups/tracker-....tar.gz"}
[ -f "$f" ] || { echo "File not found: $f" >&2; exit 1; }

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
if [[ "$f" == *.enc ]]; then
  read -rsp "Backup passphrase: " BACKUP_PASS_ENV; echo; export BACKUP_PASS_ENV
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in "$f" -out "$tmp/b.tar.gz" -pass env:BACKUP_PASS_ENV
  f="$tmp/b.tar.gz"
fi
mkdir "$tmp/data"; tar -xzf "$f" -C "$tmp/data"
[ -f "$tmp/data/backup/snapshot.db" ] || { echo "The database is missing from the backup" >&2; exit 1; }

docker compose stop tracker
[ -d data ] && mv data "data.before-restore.$(date +%s)"
mv "$tmp/data" data
mv data/backup/snapshot.db data/tracker.db
chown -R 1000:1000 data 2>/dev/null || true
docker compose up -d
echo "Restored. The previous folder was kept as data.before-restore.*"
