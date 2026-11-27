"""
Prova della lettura scontrini: due foto di prova (scontrini inventati, una nitida e una sfocata con luce storta).
  python vision/tests/test_receipt.py
Esce con errore se negozio, totale o data non sono quelli giusti.
"""
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = {"scontrino.jpg": ("Coop", 44.40, "2026-07-16"), "scontrino-difficile.jpg": ("Eurospin", 79.59, "2026-06-06")}
bad = 0
for name, (merchant, total, day) in CASES.items():
    t0 = time.time()
    p = subprocess.run([sys.executable, os.path.join(HERE, "..", "receipt.py")], input=open(os.path.join(HERE, name), "rb").read(),
                       capture_output=True, timeout=120)
    if p.returncode:
        print(name, "ERRORE", p.stderr.decode()[-600:])
        bad += 1
        continue
    r = json.loads(p.stdout)
    ok = (r["merchant"] or "").startswith(merchant) and r["total"] == total and r["date"] == day
    bad += not ok
    print(f"{name}: {'ok' if ok else 'SBAGLIATO'} · {r['merchant']} · {r['total']} · {r['date']} · {time.time() - t0:.1f} s")
sys.exit(1 if bad else 0)
