#!/usr/bin/env bash
# Linux (and Mac): start for testing. Updates the code, starts the receipt service (Docker), runs Tacuìn
# and archives the logs on exit (Ctrl+C). Options: --no-pull --no-vision --keep-vision
cd "$(dirname "$0")/../.." || exit 1   # scripts live in scripts/linux: work from the project root
PY=$(command -v python3 || command -v python)
if [ -z "$PY" ] || ! "$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
  echo "  Python 3.9 or newer not found: sudo apt install python3"; exit 1
fi
command -v git >/dev/null || echo "  Git not found: without git updates can't be downloaded (sudo apt install git)."
if [ ! -f .env ]; then
  cp .env.example .env && chmod 600 .env
  echo "  Created the .env file: fill it in, save and close the editor."
  "${VISUAL:-${EDITOR:-nano}}" .env 2>/dev/null || true
fi
"$PY" scripts/test_start.py "$@"
echo; read -rp "  Press Enter to close… " _
