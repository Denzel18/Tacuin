#!/usr/bin/env bash
# Updates Tacuìn to the latest image published by GitHub Actions (makes a backup first).
set -euo pipefail
cd "$(dirname "$0")"
./backup.sh || echo "Backup failed: updating anyway" >&2
docker compose pull
# receipt service first, then the rest: so Tacuìn finds it ready
docker compose up -d --wait --wait-timeout 180 vision || echo "WARNING: the receipt service is not answering yet" >&2
docker compose up -d --remove-orphans
docker image prune -f >/dev/null
docker compose ps
