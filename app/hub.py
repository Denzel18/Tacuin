"""
Hub di casa: più persone sullo stesso dispositivo (un tablet in cucina) e si passa dall'una all'altra con un tocco.

Ogni persona aggiunta all'hub ha un «collegamento»: un codice lungo e casuale che resta solo su quel dispositivo
(qui ne teniamo l'impronta, mai il codice). Con il collegamento, più il PIN se la persona l'ha attivato, l'hub apre una
sessione normale per quella persona: vede solo i suoi dati, come nell'app.
PIN: 4 cifre, 5 tentativi sbagliati = 5 minuti di blocco. Collegamenti validi 180 giorni dall'ultimo uso.
"""
import hashlib
import secrets
import time

from iam import check_password, hash_password

LIFE = 180 * 86400
MAX_FAILS = 5
LOCK = 5 * 60
MAX_LINKS = 8         # persone per hub

SCHEMA = """
CREATE TABLE IF NOT EXISTS hub_links (
  token_hash TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device TEXT NOT NULL,
  pin_hash TEXT,
  created REAL NOT NULL,
  last_used REAL NOT NULL,
  fails INTEGER NOT NULL DEFAULT 0,
  locked_until REAL NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_hub_device ON hub_links(device);
"""


def _h(t):
    return hashlib.sha256(str(t or "").encode()).hexdigest()


class Hub:
    def __init__(self, db):
        self.db = db
        with db.lock:
            db.conn.executescript(SCHEMA)

    def link(self, user_id, device):
        """Collega (o ricollega) una persona a questo hub: un collegamento per persona e dispositivo."""
        device = str(device or "")[:40]
        self.db.run("DELETE FROM hub_links WHERE user_id=? AND device=?", (user_id, device))
        if self.db.one("SELECT COUNT(*) n FROM hub_links WHERE device=?", (device,))["n"] >= MAX_LINKS:
            raise ValueError(f"Al massimo {MAX_LINKS} persone per hub.")
        t = secrets.token_urlsafe(32)
        now = time.time()
        self.db.run("INSERT INTO hub_links(token_hash,user_id,device,created,last_used) VALUES(?,?,?,?,?)",
                    (_h(t), user_id, device, now, now))
        return t

    def _get(self, token):
        r = self.db.one("SELECT * FROM hub_links WHERE token_hash=?", (_h(token),))
        if not r:
            return None
        if r["last_used"] + LIFE < time.time():
            self.db.run("DELETE FROM hub_links WHERE token_hash=?", (r["token_hash"],))
            return None
        return dict(r)

    def info(self, tokens):
        """Per la schermata «Chi sta usando l'hub?»: chi c'è dietro ogni collegamento e se ha il PIN."""
        out = []
        for t in tokens[:MAX_LINKS * 2]:
            r = self._get(t)
            out.append({"token_ok": bool(r), "user": r["user_id"] if r else None, "pin": bool(r and r["pin_hash"]),
                        "locked": max(0, int(r["locked_until"] - time.time())) if r else 0})
        return out

    def open(self, token, pin=None):
        """→ user_id se il collegamento (e il PIN, se c'è) va bene. Solleva PermissionError/ValueError con il motivo."""
        r = self._get(token)
        if not r:
            raise ValueError("Questa persona non è più collegata all'hub: aggiungila di nuovo.")
        now = time.time()
        if r["locked_until"] > now:
            raise PermissionError(f"Troppi PIN sbagliati: riprova tra {int(r['locked_until'] - now) // 60 + 1} minuti.")
        if r["pin_hash"]:
            if not pin:
                raise ValueError("Serve il PIN di questa persona.")
            if not check_password(str(pin), r["pin_hash"]):
                fails = r["fails"] + 1
                self.db.run("UPDATE hub_links SET fails=?, locked_until=? WHERE token_hash=?",
                            (0 if fails >= MAX_FAILS else fails, now + LOCK if fails >= MAX_FAILS else 0, r["token_hash"]))
                if fails >= MAX_FAILS:
                    raise PermissionError("Troppi PIN sbagliati: profilo bloccato per 5 minuti.")
                left = MAX_FAILS - fails
                raise ValueError(f"PIN sbagliato ({left} {'tentativo rimasto' if left == 1 else 'tentativi rimasti'}).")
        self.db.run("UPDATE hub_links SET fails=0, last_used=? WHERE token_hash=?", (now, r["token_hash"]))
        return r["user_id"]

    def set_pin(self, token, user_id, pin):
        r = self._get(token)
        if not r or r["user_id"] != user_id:
            raise PermissionError("Puoi cambiare solo il tuo PIN.")
        if pin and not (str(pin).isdigit() and len(str(pin)) == 4):
            raise ValueError("Il PIN è di 4 cifre.")
        self.db.run("UPDATE hub_links SET pin_hash=?, fails=0, locked_until=0 WHERE token_hash=?",
                    (hash_password(str(pin)) if pin else None, r["token_hash"]))

    def forget(self, user_id):
        """Password cambiata o reimpostata: la persona va riaggiunta su ogni hub."""
        self.db.run("DELETE FROM hub_links WHERE user_id=?", (str(user_id),))

    def unlink(self, token):
        """Toglie una persona dall'hub: basta avere il suo collegamento (sta solo su quel dispositivo)."""
        self.db.run("DELETE FROM hub_links WHERE token_hash=?", (_h(token),))
