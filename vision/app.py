#!/usr/bin/env python3
"""
Servizio "vision": legge la foto di uno scontrino e ne estrae negozio, totale, data, ora, articoli.

Questo processo fa solo da server HTTP (libreria standard, pochi MB): ogni foto la legge receipt.py,
avviato per l'occasione con OpenCV e il modello PP-OCRv6. Quando ha finito esce, e la memoria torna libera.
A riposo quindi il servizio non tiene caricato niente.

API:
  GET  /health              -> {"ok": true, ...}
  POST /analyze  (immagine) -> {"ok": true, "merchant": ..., "total": ..., "date": ..., ...}
"""
import hmac
import json
import logging
import os
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

logging.basicConfig(level=logging.INFO, format="%(asctime)s  %(levelname)-7s %(message)s")
log = logging.getLogger("vision")

PORT = int(os.getenv("PORT", "8090"))
TOKEN = os.getenv("VISION_TOKEN", "")
MAX_BYTES = 15 * 1024 * 1024
HERE = os.path.dirname(os.path.abspath(__file__))
# uno scontrino alla volta: il picco di memoria resta quello di una sola lettura (~200 MB per un secondo)
SLOTS = threading.BoundedSemaphore(int(os.getenv("VISION_PARALLEL", "1")))


def analyze(data):
    with SLOTS:
        p = subprocess.run([sys.executable, "-E", "-s", os.path.join(HERE, "receipt.py")], input=data,
                           capture_output=True, timeout=90, cwd=HERE)
    if p.returncode != 0:
        log.error("lettura non riuscita: %s", p.stderr.decode("utf-8", "replace")[-800:])
        raise RuntimeError("analisi non riuscita")
    return json.loads(p.stdout)


class Handler(BaseHTTPRequestHandler):
    server_version = "TacuinVision"

    def log_message(self, *a):
        pass

    def _json(self, code, obj):
        b = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        if self.path == "/health":
            return self._json(200, {"ok": True, "engine": "PP-OCRv6 tiny (ONNX Runtime)"})
        self._json(404, {"error": "non trovato"})

    def do_POST(self):
        if self.path != "/analyze":
            return self._json(404, {"error": "non trovato"})
        if TOKEN and not hmac.compare_digest(self.headers.get("X-Vision-Token") or "", TOKEN):
            return self._json(401, {"error": "non autorizzato"})
        n = int(self.headers.get("Content-Length", "0"))
        if not n or n > MAX_BYTES:
            return self._json(413, {"error": "immagine mancante o troppo grande (max 15 MB)"})
        try:
            res = analyze(self.rfile.read(n))
            if not res.get("ok"):
                return self._json(res.get("status", 400), {"error": res.get("error", "immagine non valida")})
            log.info("Scontrino letto in %d ms", res["ms"])
            self._json(200, res)
        except Exception:
            log.exception("analisi")
            self._json(500, {"error": "analisi non riuscita"})


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    log.info("Servizio vision in ascolto sulla porta %d (OCR: PP-OCRv6 tiny, un processo per foto)", PORT)
    srv.serve_forever()
