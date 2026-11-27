"""
PP-OCRv6 (PaddleOCR) con ONNX Runtime: rilevamento delle righe di testo (DB) e lettura (CTC).
Nessuna dipendenza da PaddlePaddle: bastano onnxruntime, OpenCV e NumPy, che il servizio usa già.

I modelli si caricano alla prima richiesta (non all'avvio): a riposo il servizio resta leggero.
"""
import os
import threading

import cv2
import numpy as np

MODELS = os.getenv("OCR_MODELS", os.path.join(os.path.dirname(os.path.abspath(__file__)), "models"))
DET_SIDE = int(os.getenv("OCR_DET_SIDE", "736"))      # lato corto per il rilevamento: 736 legge come 960 con ~25% di memoria in meno
THREADS = int(os.getenv("OCR_THREADS", "2"))           # e2-small ha 2 vCPU: non serve di più
_lock = threading.Lock()
_eng = None


def _session(path):
    import onnxruntime as ort
    so = ort.SessionOptions()
    so.intra_op_num_threads = THREADS
    so.inter_op_num_threads = 1
    so.enable_cpu_mem_arena = False      # niente riserva di memoria tenuta da parte tra uno scontrino e l'altro
    so.enable_mem_pattern = False
    so.log_severity_level = 3
    return ort.InferenceSession(path, so, providers=["CPUExecutionProvider"])


def engine():
    global _eng
    with _lock:
        if _eng is None:
            det = _session(os.path.join(MODELS, "det.onnx"))
            rec = _session(os.path.join(MODELS, "rec.onnx"))
            chars = rec.get_modelmeta().custom_metadata_map.get("character", "").split("\n")
            dict_file = os.path.join(MODELS, "dict.txt")
            if (not chars or chars == [""]) and os.path.exists(dict_file):
                chars = open(dict_file, encoding="utf-8").read().split("\n")
            chars = [c for c in chars if c != ""] if chars[-1:] == [""] else chars
            _eng = (det, rec, ["<blank>"] + chars + [" "])
        return _eng


# ---------------------------------------------------------------- rilevamento (DB)
def _det_input(img):
    h, w = img.shape[:2]
    f = DET_SIDE / min(h, w)
    if max(h, w) * f > 4000:                 # scontrini lunghissimi: niente immagini enormi
        f = 4000 / max(h, w)
    nh, nw = max(32, int(round(h * f / 32)) * 32), max(32, int(round(w * f / 32)) * 32)
    x = cv2.resize(img, (nw, nh)).astype(np.float32) / 255.0
    x = (x - np.array([0.485, 0.456, 0.406], np.float32)) / np.array([0.229, 0.224, 0.225], np.float32)
    return x.transpose(2, 0, 1)[None], nh / h, nw / w


def _boxes(prob, sy, sx, thresh=0.3, box_thresh=0.6, unclip=1.6):
    bitmap = (prob > thresh).astype(np.uint8)
    cnts, _ = cv2.findContours(bitmap, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
    out = []
    for c in cnts[:2000]:
        if len(c) < 4:
            continue
        rect = cv2.minAreaRect(c)
        (cx, cy), (rw, rh), ang = rect
        if min(rw, rh) < 3:
            continue
        # punteggio: probabilità media dentro il contorno
        x0, y0, w0, h0 = cv2.boundingRect(c)
        mask = np.zeros((h0, w0), np.uint8)
        cv2.fillPoly(mask, [c - [x0, y0]], 1)
        score = cv2.mean(prob[y0:y0 + h0, x0:x0 + w0], mask)[0]
        if score < box_thresh:
            continue
        # «unclip»: il modello vede il nucleo della riga, la allarga di una distanza proporzionale
        area, peri = rw * rh, 2 * (rw + rh)
        d = area * unclip / max(peri, 1)
        box = cv2.boxPoints(((cx, cy), (rw + 2 * d, rh + 2 * d), ang))
        box[:, 0] /= sx
        box[:, 1] /= sy
        out.append((box, score))
    return out


def _order(box):
    s, d = box.sum(1), np.diff(box, axis=1).ravel()
    return np.array([box[np.argmin(s)], box[np.argmin(d)], box[np.argmax(s)], box[np.argmax(d)]], np.float32)


def _crop(img, box):
    tl, tr, br, bl = _order(box)
    w = int(max(np.linalg.norm(tr - tl), np.linalg.norm(br - bl)))
    h = int(max(np.linalg.norm(bl - tl), np.linalg.norm(br - tr)))
    if w < 2 or h < 2:
        return None
    M = cv2.getPerspectiveTransform(np.array([tl, tr, br, bl]), np.array([[0, 0], [w, 0], [w, h], [0, h]], np.float32))
    c = cv2.warpPerspective(img, M, (w, h), borderMode=cv2.BORDER_REPLICATE, flags=cv2.INTER_CUBIC)
    if h > 1.5 * w:          # riga verticale: la giro
        c = np.rot90(c)
    return c


# ---------------------------------------------------------------- lettura (CTC)
def _rec(rec, chars, crops, batch=4):
    res = [None] * len(crops)
    order = np.argsort([c.shape[1] / c.shape[0] for c in crops])
    for b in range(0, len(order), batch):
        idx = order[b:b + batch]
        maxr = max(crops[i].shape[1] / crops[i].shape[0] for i in idx)
        W = min(3200, max(48, int(np.ceil(48 * maxr))))
        x = np.zeros((len(idx), 3, 48, W), np.float32)
        for k, i in enumerate(idx):
            c = crops[i]
            w = min(W, max(1, int(np.ceil(48 * c.shape[1] / c.shape[0]))))
            r = cv2.resize(c, (w, 48)).astype(np.float32) / 255.0
            x[k, :, :, :w] = ((r - 0.5) / 0.5).transpose(2, 0, 1)
        probs = rec.run(None, {rec.get_inputs()[0].name: x})[0]
        for k, i in enumerate(idx):
            p = probs[k]
            ids, conf = p.argmax(1), p.max(1)
            keep = (ids != 0) & np.concatenate([[True], ids[1:] != ids[:-1]])
            txt = "".join(chars[j] if j < len(chars) else "" for j in ids[keep])
            res[i] = (txt, float(conf[keep].mean()) if keep.any() else 0.0)
    return res


# ---------------------------------------------------------------- righe dello scontrino
def _lines(items):
    """Mette sulla stessa riga i pezzi allineati in orizzontale (descrizione ... prezzo)."""
    items = sorted(items, key=lambda t: t["cy"])
    rows = []
    for it in items:
        for r in rows:
            if abs(r["cy"] - it["cy"]) < 0.55 * min(r["h"], it["h"]):
                r["parts"].append(it)
                r["cy"] = (r["cy"] * (len(r["parts"]) - 1) + it["cy"]) / len(r["parts"])
                break
        else:
            rows.append({"cy": it["cy"], "h": it["h"], "parts": [it]})
    out = []
    for r in sorted(rows, key=lambda r: r["cy"]):
        parts = sorted(r["parts"], key=lambda t: t["x"])
        text = " ".join(p["text"] for p in parts).strip()
        if text:
            conf = sum(p["conf"] * len(p["text"]) for p in parts) / max(1, sum(len(p["text"]) for p in parts))
            out.append({"text": text, "conf": round(conf * 100, 1)})
    return out


def read(img, min_conf=0.5):
    """img: BGR (OpenCV). → righe [{text, conf 0-100}] dall'alto in basso, nello stesso formato che usava Tesseract."""
    if img.ndim == 2:
        img = cv2.cvtColor(img, cv2.COLOR_GRAY2BGR)
    det, rec, chars = engine()
    x, sy, sx = _det_input(img)
    prob = det.run(None, {det.get_inputs()[0].name: x})[0][0, 0]
    boxes = _boxes(prob, sy, sx)
    crops, geo = [], []
    for box, _ in boxes:
        c = _crop(img, box)
        if c is not None:
            crops.append(c)
            o = _order(box)
            geo.append({"x": float(o[:, 0].min()), "cy": float(o[:, 1].mean()),
                        "h": float(max(np.linalg.norm(o[3] - o[0]), np.linalg.norm(o[2] - o[1])))})
    items = []
    for g, (txt, conf) in zip(geo, _rec(rec, chars, crops) if crops else []):
        if txt.strip() and conf >= min_conf:
            items.append({**g, "text": txt, "conf": conf})
    return _lines(items)
