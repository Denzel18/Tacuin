"""
Avvia Tacuìn. Il codice sta in app/; questo file resta qui perché avvio automatico, script e abitudini
(«python server.py») puntano alla cartella principale. .env e data/ restano accanto a questo file.
"""
import runpy
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent / "app"
sys.path.insert(0, str(APP))
runpy.run_path(str(APP / "server.py"), run_name="__main__")
