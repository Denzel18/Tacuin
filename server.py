"""
Starts Tacuìn. The code lives in app/; this file stays here because autostart, scripts and habits
(«python server.py») point to the project root. .env and data/ stay next to this file.
"""
import runpy
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent / "app"
sys.path.insert(0, str(APP))
runpy.run_path(str(APP / "server.py"), run_name="__main__")
