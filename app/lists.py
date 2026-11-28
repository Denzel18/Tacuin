"""
Liste condivise (la lista della spesa): ogni lista è un documento a sé, visibile e modificabile solo dai suoi membri.
Chi la crea ne è il proprietario; può aggiungere altre persone con il loro nome utente (@nome).

Le voci si raggruppano da sole per reparto (frutta e verdura, latte e formaggi, …) con un elenco di parole chiave.
"""
import json
import re
import secrets
import unicodedata
from datetime import datetime

MAX_LISTS = 20        # liste per persona
MAX_ITEMS = 300       # voci per lista
MAX_MEMBERS = 12
TEXT_MAX = 80

SCHEMA = """
CREATE TABLE IF NOT EXISTS lists (
  id TEXT PRIMARY KEY,
  owner TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  members TEXT NOT NULL,
  items TEXT NOT NULL,
  rev INTEGER NOT NULL DEFAULT 1,
  updated TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_lists_owner ON lists(owner);
"""

# reparti, nell'ordine in cui di solito li incontri in un supermercato
AISLES = [
    ("Frutta e verdura", "mel pere pera banan aranc mandarin clementin limon kiwi uva fragol frutt ciliegi pesc albicocc prugn ananas mango avocado "
                         "melon anguri fichi frutti di bosco mirtill lampon verdur insalat lattug rucol spinac pomodor zucchin melanzan peperon carot "
                         "cipoll aglio patat finocch sedan cavol broccol verz cetriol funghi zucca asparag carciof porr bietol radicch basilico prezzemol "
                         "rosmarin salvia menta legumi fagiolin piselli"),
    ("Pane e forno", "pane panin baguette focacc piadin grissin crackers cracker fette biscottate tarall cornett brioche croissant pizza base"),
    ("Latte, uova e formaggi", "latte yogurt uova uovo burro panna formagg mozzarell parmigian grana pecorin ricott stracchin gorgonzol "
                               "mascarpon scamorz provol emmental fontin kefir"),
    ("Carne e pesce", "carne pollo tacchin manzo vitell maial salsicc hamburger macinat bistecc fettin cotolett prosciutt salam bresaol "
                      "mortadell speck pancett wurstel pesce salmon tonno fresco merluzz orata branzin gamber cozze vongol calamar polp alici"),
    ("Pasta, riso e dispensa", "pasta spaghett penne fusill rigaton tagliatell lasagn gnocch riso farro orzo quinoa farina zucchero sale olio "
                               "aceto pelati passata sugo pesto tonno in scatola legumi in scatola ceci lenticch fagioli cereali fiocchi avena "
                               "muesli biscott marmellat miele nutella cioccolat caffe caffè te tè tisan spezie pepe dado brodo maionese ketchup "
                               "senape snack patatine frutta secca noci mandorl nocciol"),
    ("Surgelati", "surgelat gelat bastoncini findus pisellini surgelati minestrone surgelato"),
    ("Bevande", "acqua birra vino spumante prosecco succo succhi aranciata coca cola bibit tonic"),
    ("Casa e pulizia", "detersiv ammorbident candeggin sgrassator spugn carta igienica scottex tovaglioli carta da cucina sacchetti "
                       "spazzatur pellicol alluminio piatti di carta bicchieri di plastica lavastoviglie pastiglie anticalcare"),
    ("Igiene e farmacia", "shampoo balsamo bagnoschiuma sapon dentifric spazzolin deodorant rasoi assorbent cotton fioc crema cerott "
                          "tachipirin aspirin ibuprofen moment medicin vitamin"),
]
OTHER = "Altro"


def fold(s):
    s = unicodedata.normalize("NFD", str(s or "").lower())
    return "".join(c for c in s if unicodedata.category(c) != "Mn")


_STOP = {"con", "per", "del", "della", "da", "di", "in", "base", "fresco"}
_KEYS = [(name, [fold(k) for k in keys.split() if len(fold(k)) > 2 and fold(k) not in _STOP]) for name, keys in AISLES]


def aisle(text):
    """Reparto di una voce: la parola chiave più lunga che compare all'inizio di una parola del testo."""
    words = re.findall(r"[a-z0-9]+", fold(text))
    best, blen = OTHER, 0
    for name, keys in _KEYS:
        for k in keys:
            if len(k) > blen and any(w.startswith(k) for w in words):
                best, blen = name, len(k)
    return best


def clean_text(t):
    t = re.sub(r"\s+", " ", str(t or "")).strip(" ,.;")
    return t[:TEXT_MAX]


def split_items(text):
    """«latte, uova e 2 kg di mele» → ["latte", "uova", "2 kg di mele"]."""
    parts = re.split(r"\s*(?:,|;|\be\b|\bed\b|\+)\s*", str(text or ""), flags=re.I)
    out = []
    for p in parts:
        p = re.sub(r"^(?:il|lo|la|i|gli|le|l'|un|uno|una|un'|del|dello|della|dei|degli|delle|dell'|anche)\s+", "", p.strip(), flags=re.I)
        p = clean_text(p)
        if p:
            out.append(p[:1].upper() + p[1:])
    return out[:30]


class Lists:
    def __init__(self, db):
        self.db = db
        with db.lock:
            db.conn.executescript(SCHEMA)

    # ------------------------------------------------------------ lettura
    @staticmethod
    def _row(r):
        return {"id": r["id"], "owner": r["owner"], "name": r["name"], "members": json.loads(r["members"]),
                "items": json.loads(r["items"]), "rev": r["rev"], "updated": r["updated"]}

    def mine(self, uid):
        rows = self.db.q("SELECT * FROM lists WHERE members LIKE ? ORDER BY updated DESC", (f'%"{uid}"%',))
        return [x for x in map(self._row, rows) if uid in x["members"]]

    def get(self, lid, uid):
        r = self.db.one("SELECT * FROM lists WHERE id=?", (str(lid or ""),))
        x = self._row(r) if r else None
        if not x or uid not in x["members"]:
            raise PermissionError("Lista non trovata.")
        return x

    def default(self, uid):
        """La lista della spesa di questa persona: la prima che si chiama «spesa», altrimenti la prima; se non ne ha, la crea."""
        L = self.mine(uid)
        for x in L:
            if "spesa" in fold(x["name"]):
                return x
        return L[0] if L else self.create(uid, "Lista della spesa")

    # ------------------------------------------------------------ scrittura
    def create(self, uid, name):
        if len([x for x in self.mine(uid) if x["owner"] == uid]) >= MAX_LISTS:
            raise ValueError(f"Puoi avere al massimo {MAX_LISTS} liste.")
        lid = secrets.token_hex(6)
        now = datetime.now().isoformat(timespec="seconds")
        self.db.run("INSERT INTO lists(id, owner, name, members, items, rev, updated) VALUES(?,?,?,?,?,1,?)",
                    (lid, uid, clean_text(name) or "Lista della spesa", json.dumps([uid]), "[]", now))
        return self.get(lid, uid)

    def change(self, lid, uid, fn):
        """Modifica atomica: legge, controlla che tu sia nella lista, applica fn(lista) e salva."""
        with self.db.tx() as c:
            r = c.execute("SELECT * FROM lists WHERE id=?", (str(lid or ""),)).fetchone()
            x = self._row(r) if r else None
            if not x or uid not in x["members"]:
                raise PermissionError("Lista non trovata.")
            out = fn(x)
            if x.get("_delete"):
                c.execute("DELETE FROM lists WHERE id=?", (x["id"],))
                return out
            c.execute("UPDATE lists SET owner=?, name=?, members=?, items=?, rev=rev+1, updated=? WHERE id=?",
                      (x["owner"], x["name"], json.dumps(x["members"]), json.dumps(x["items"], ensure_ascii=False),
                       datetime.now().isoformat(timespec="seconds"), x["id"]))
            return out

    def add(self, lid, uid, texts):
        added = []

        def fn(x):
            have = {fold(i["text"]) for i in x["items"] if not i.get("done")}
            for t in texts:
                t = clean_text(t)
                t = t[:1].upper() + t[1:]
                if not t or fold(t) in have:
                    continue
                if len(x["items"]) >= MAX_ITEMS:
                    raise ValueError(f"La lista è piena ({MAX_ITEMS} voci): svuota quelle prese.")
                it = {"id": secrets.token_hex(4), "text": t, "aisle": aisle(t), "by": uid, "done": False,
                      "at": datetime.now().isoformat(timespec="seconds")}
                x["items"].append(it)
                have.add(fold(t))
                added.append(it)
            return added
        return self.change(lid, uid, fn)

    def item(self, lid, uid, iid, op, text=None):
        def fn(x):
            it = next((i for i in x["items"] if i["id"] == iid), None)
            if not it:
                return None
            if op == "toggle":
                it["done"] = not it.get("done")
                it["doneBy"] = uid if it["done"] else None
            elif op == "del":
                x["items"].remove(it)
            elif op == "edit" and clean_text(text):
                it["text"] = clean_text(text)
                it["aisle"] = aisle(it["text"])
            return it
        return self.change(lid, uid, fn)

    def clear_done(self, lid, uid):
        def fn(x):
            n = len([i for i in x["items"] if i.get("done")])
            x["items"] = [i for i in x["items"] if not i.get("done")]
            return n
        return self.change(lid, uid, fn)

    def rename(self, lid, uid, name):
        def fn(x):
            if clean_text(name):
                x["name"] = clean_text(name)
        return self.change(lid, uid, fn)

    def add_member(self, lid, uid, other_id):
        def fn(x):
            if other_id in x["members"]:
                return False
            if len(x["members"]) >= MAX_MEMBERS:
                raise ValueError(f"Al massimo {MAX_MEMBERS} persone per lista.")
            x["members"].append(other_id)
            return True
        return self.change(lid, uid, fn)

    def remove_member(self, lid, uid, other_id):
        """Il proprietario toglie qualcuno; chiunque può uscire da solo. Se esce il proprietario, passa al primo rimasto."""
        def fn(x):
            if other_id != uid and x["owner"] != uid:
                raise PermissionError("Solo chi ha creato la lista può togliere altre persone.")
            if other_id in x["members"]:
                x["members"].remove(other_id)
            if not x["members"]:
                x["_delete"] = True
            elif x["owner"] == other_id:
                x["owner"] = x["members"][0]
        return self.change(lid, uid, fn)

    def delete(self, lid, uid):
        def fn(x):
            if x["owner"] != uid:
                raise PermissionError("Solo chi ha creato la lista può eliminarla.")
            x["_delete"] = True
        return self.change(lid, uid, fn)

    def forget(self, uid):
        """Prima di eliminare un account: esce da tutte le liste (le sue passano al primo membro rimasto)."""
        for x in self.mine(uid):
            try:
                self.remove_member(x["id"], uid, uid)
            except Exception:
                pass
