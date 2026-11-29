#!/usr/bin/env bash
# Linux (and Mac): runs Tacuìn in this window. To stop it: Ctrl+C or close the window.
cd "$(dirname "$0")/../.." || exit 1   # scripts live in scripts/linux: work from the project root
PY=$(command -v python3 || command -v python)
if [ -z "$PY" ] || ! "$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
  echo; echo "  Python 3.9 or newer not found."
  echo "  Install it: sudo apt install python3   (Fedora: sudo dnf install python3)"; echo
  read -rp "  Press Enter to close… " _; exit 1
fi
if [ ! -f .env ]; then   # first run: create the configuration file
  cp .env.example .env && chmod 600 .env
  echo; echo "  Created the configuration file .env"
  echo "  Check the settings (ROOT_EMAIL, email…), save and close the editor."; echo
  "${VISUAL:-${EDITOR:-nano}}" .env 2>/dev/null || xdg-open .env 2>/dev/null || echo "  Open the .env file with a text editor."
fi
echo; echo "  Starting Tacuìn… the browser will open by itself."
echo "  To stop it press Ctrl+C (or close this window)."; echo
OPEN_BROWSER=1 "$PY" server.py
echo; read -rp "  Press Enter to close… " _
