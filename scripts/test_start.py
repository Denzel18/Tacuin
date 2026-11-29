"""
Start for testing: updates the code, starts the receipt service, runs Tacuìn and records everything.

    python scripts/test_start.py [--no-pull] [--no-vision] [--keep-vision]

1. Code: checks GitHub for a newer version and downloads it (git pull, only if you have no local changes).
2. Receipt scanning: starts Docker Desktop if needed, then the «vision» service (docker compose), and waits for it.
3. Tacuìn: starts it, shows the logs in the window and writes them to file as they arrive (nothing gets lost).
4. On exit (Ctrl+C): stops everything, writes the session.json summary, zips the session and archives it
   (local folder or S3, see deploy/archive.py). If you close the window with the X, the session is closed and
   archived on the next start.

Everything goes to logs/ (or TEST_LOG_DIR in .env):
    logs/sessions/<date>_<commit>/   start.log  tracker.log  vision.log  docker.log  session.json
    logs/archive/YYYY/MM/<session>.zip       (local destination)
    logs/pending-upload/                     (zips not uploaded yet: retried on the next start)
Tokens and passwords from .env are masked in the logs.
"""
import argparse
import datetime as dt
import getpass
import json
import os
import platform
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.request
import zipfile
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE / "deploy"))  # archive.py is the same one used by the server backups
import archive  # noqa: E402

WIN = os.name == "nt"
NO_WINDOW = 0x08000000 if WIN else 0  # CREATE_NO_WINDOW: no black windows for git and docker


# ------------------------------------------------------------------ configuration
def read_env(path):
    vals = {}
    if path.exists():
        for line in path.read_text(encoding="utf-8-sig").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k, v = k.strip(), v.strip().strip('"').strip("'")
            if v or k not in vals:
                vals[k] = v
    return {**vals, **{k: v for k, v in os.environ.items() if k in vals or k.startswith(("TEST_", "ARCHIVE_", "S3_"))}}


CFG = read_env(BASE / ".env")
LOG_ROOT = Path(CFG.get("TEST_LOG_DIR") or "logs")
LOG_ROOT = LOG_ROOT if LOG_ROOT.is_absolute() else BASE / LOG_ROOT
SESSIONS, QUEUE = LOG_ROOT / "sessions", LOG_ROOT / "pending-upload"
PORT = int(CFG.get("PORT") or 8080)
VISION_PORT = int(CFG.get("TEST_VISION_PORT") or 8090)
KEEP_DAYS = int(CFG.get("TEST_KEEP_DAYS") or 30)

# values never to be written to the logs (tokens, passwords, keys)
SECRETS = sorted({v for k, v in CFG.items() if len(v) >= 6 and re.search(r"TOKEN|PASSWORD|SECRET|_KEY|PASSPHRASE", k)},
                 key=len, reverse=True)
BOT_RE = re.compile(r"bot\d{5,}:[A-Za-z0-9_-]{20,}")


def mask(s):
    for v in SECRETS:
        s = s.replace(v, "***")
    return BOT_RE.sub("bot***", s)


# ------------------------------------------------------------------ session and logs
class Session:
    def __init__(self):
        self.start = dt.datetime.now()
        self.id = self.start.strftime("%Y-%m-%d_%H-%M-%S")
        self.dir = None
        self.info = {"session": self.id, "start": self.start.isoformat(timespec="seconds"), "end": None,
                     "computer": platform.node(), "user": _user(), "system": f"{platform.system()} {platform.release()}",
                     "python": platform.python_version(), "git": {}, "vision": {}, "tracker": {}, "archive": None}
        self._lock = threading.Lock()
        self._startlog = None
        self._buf = []  # lines written before the commit (= folder name) is known

    def open(self, commit):
        self.id = f"{self.id}_{commit or 'no-git'}"
        self.info["session"] = self.id
        self.dir = SESSIONS / self.id
        self.dir.mkdir(parents=True, exist_ok=True)
        (self.dir / ".running").write_text(str(os.getpid()))
        self._startlog = open(self.dir / "start.log", "a", encoding="utf-8", buffering=1)
        for r in self._buf:
            self._startlog.write(r + "\n")
        self._buf = []
        self.save()

    def log(self, msg, level="INFO"):
        line = f"{dt.datetime.now():%Y-%m-%d %H:%M:%S}  {level:<7} {mask(msg)}"
        with self._lock:
            print(line, flush=True)
            if self._startlog:
                self._startlog.write(line + "\n")
            else:
                self._buf.append(line)

    def save(self):
        if self.dir:
            tmp = self.dir / "session.json.tmp"
            tmp.write_text(json.dumps(self.info, ensure_ascii=False, indent=2), encoding="utf-8")
            tmp.replace(self.dir / "session.json")

    def close_file(self):
        if self._startlog:
            self._startlog.close()
            self._startlog = None


def _user():
    try:
        return getpass.getuser()
    except Exception:
        return ""


S = Session()


def run(cmd, timeout=120):
    """Runs a command. → (exit code, output text)"""
    try:
        p = subprocess.run(cmd, cwd=BASE, capture_output=True, text=True, encoding="utf-8", errors="replace",
                           timeout=timeout, creationflags=NO_WINDOW)
    except FileNotFoundError:
        return 127, f"{cmd[0]} not found"
    except subprocess.TimeoutExpired:
        return 124, f"{' '.join(cmd)}: timed out ({timeout} s)"
    out = (p.stdout + p.stderr).strip()
    return p.returncode, out


# ------------------------------------------------------------------ 0. sessions left open and pending uploads
def recover_previous(store):
    for d in sorted(SESSIONS.glob("*/.running")) if SESSIONS.exists() else []:
        sd = d.parent
        if sd == S.dir:
            continue
        try:
            pid = int(d.read_text() or 0)
        except ValueError:
            pid = 0
        if pid and _pid_alive(pid):
            continue  # another test session is still running
        info = _read_json(sd / "session.json")
        info["end"] = info.get("end") or dt.datetime.fromtimestamp(_last_modified(sd)).isoformat(timespec="seconds")
        info["closed"] = "window closed without Ctrl+C: closed on the next start"
        (sd / "session.json").write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
        d.unlink()
        S.log(f"Previous session {sd.name} was not closed: closing and archiving it")
        archive_session(sd, store)
    for z in sorted(QUEUE.glob("*.zip")) if QUEUE.exists() else []:
        try:
            where = store.put(z, _key(z.name))
            z.unlink()
            S.log(f"Uploaded the pending archive: {where}")
            sd = SESSIONS / z.name[len("session-"):-len(".zip")]
            if (sd / "session.json").exists():
                _mark_archive(sd, {"destination": store.name, "where": where, "uploaded_later": True})
        except Exception as e:
            S.log(f"Archive {z.name} still pending: {e}", "WARNING")
            break


def _pid_alive(pid):
    if pid == os.getpid():
        return True
    if WIN:
        c, out = run(["tasklist", "/FI", f"PID eq {pid}", "/NH"], timeout=10)
        return str(pid) in out
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def _last_modified(d):
    return max((f.stat().st_mtime for f in d.iterdir()), default=time.time())


def _read_json(p):
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        return {"session": p.parent.name}


# ------------------------------------------------------------------ 1. code
def update_code(do_pull):
    g = S.info["git"]
    if not (BASE / ".git").exists():
        S.log("This folder is not a git repository: skipping the update (download it with git clone to get updates)", "WARNING")
        return None, False
    _, head = run(["git", "rev-parse", "--short", "HEAD"])
    _, branch = run(["git", "rev-parse", "--abbrev-ref", "HEAD"])
    g.update({"branch": branch, "commit_before": head})
    if not do_pull:
        S.log(f"Code: {branch} @ {head} (update skipped)")
        g["commit"] = head
        return head, False
    S.log("Checking GitHub for a newer version…")
    c, out = run(["git", "fetch", "--quiet", "origin"], timeout=60)
    if c:
        S.log(f"Can't reach GitHub ({out.splitlines()[-1] if out else c}): using the version you have", "WARNING")
        g.update({"commit": head, "update": "GitHub not reachable"})
        return head, False
    _, behind = run(["git", "rev-list", "--count", "HEAD..@{u}"])
    _, ahead = run(["git", "rev-list", "--count", "@{u}..HEAD"])
    behind, ahead = int(behind or 0) if behind.isdigit() else 0, int(ahead or 0) if ahead.isdigit() else 0
    _, changes = run(["git", "status", "--porcelain", "--untracked-files=no"])
    if behind == 0:
        S.log(f"Code already up to date: {branch} @ {head}")
        g.update({"commit": head, "update": "already up to date"})
        return head, False
    _, news = run(["git", "log", "--format=%h %s", "HEAD..@{u}"])
    S.log("There is 1 new update:" if behind == 1 else f"There are {behind} new updates:")
    for r in news.splitlines()[:15]:
        S.log("   · " + r)
    if changes:
        S.log("You have modified files in this folder: not downloading updates so they don't get overwritten.", "WARNING")
        S.log("   (to download them: discard the changes or run «git stash», then restart)", "WARNING")
        g.update({"commit": head, "update": f"skipped: {behind} new commits but there are local changes",
                  "local_changes": changes.splitlines()})
        return head, False
    if ahead:
        S.log(f"Your code has {ahead} unpublished commits: trying to catch up anyway", "WARNING")
    c, out = run(["git", "pull", "--ff-only", "--quiet"], timeout=120)
    if c:
        S.log(f"Update failed: {out.splitlines()[-1] if out else c}. Using the version you have", "ERROR")
        g.update({"commit": head, "update": "pull failed"})
        return head, False
    _, new = run(["git", "rev-parse", "--short", "HEAD"])
    _, changed = run(["git", "diff", "--name-only", f"{head}..{new}"])
    S.log(f"Code updated: {head} → {new}")
    g.update({"commit": new, "update": f"{behind} commits downloaded", "commits_downloaded": news.splitlines()})
    restart = any(f.startswith("scripts/") or f == "deploy/archive.py" for f in changed.splitlines())
    return new, restart


# ------------------------------------------------------------------ 2. receipt service (vision)
def docker_running():
    c, _ = run(["docker", "info", "--format", "{{.ServerVersion}}"], timeout=25)
    return c == 0


def start_docker_desktop():
    if not WIN:
        return False
    for p in (Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Docker" / "Docker" / "Docker Desktop.exe",):
        if p.exists():
            S.log("Docker Desktop is off: starting it (may take a minute)…")
            subprocess.Popen([str(p)], creationflags=NO_WINDOW)
            for _ in range(36):
                time.sleep(5)
                if docker_running():
                    return True
            return False
    return False


def vision_health():
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{VISION_PORT}/health", timeout=3) as r:
            return json.loads(r.read() or b"{}")
    except Exception:
        return None


def start_vision():
    v = S.info["vision"]
    already = vision_health()
    if already:
        S.log(f"Receipt service already running on port {VISION_PORT}")
        v.update({"running": True, "started_by_this_session": False, **{k: already.get(k) for k in ("engine",)}})
        return True, False
    c, out = run(["docker", "--version"], timeout=15)
    if c:
        S.log("Docker is not installed: receipt scanning won't be available in this session", "WARNING")
        S.log("   (to enable it install Docker Desktop from docker.com)", "WARNING")
        v.update({"running": False, "reason": "docker not installed"})
        return False, False
    if not docker_running() and not start_docker_desktop():
        S.log("Docker Desktop is not running: open it and restart; meanwhile continuing without receipt scanning", "WARNING")
        v.update({"running": False, "reason": "docker off"})
        return False, False
    S.log("Starting the receipt service (the first time it builds: a few minutes)…")
    c, out = run(["docker", "compose", "up", "-d", "--build", "vision"], timeout=1200)
    (S.dir / "docker.log").write_text(mask(out) + "\n", encoding="utf-8")  # full output
    for r in [r for r in out.splitlines() if r.strip()][-(8 if c else 3):]:
        S.log("   docker: " + r.strip())
    if c:
        S.log("The receipt service did not start: continuing without it (details above and in docker.log)", "ERROR")
        v.update({"running": False, "reason": "docker compose up failed"})
        return False, False
    for _ in range(60):
        h = vision_health()
        if h:
            S.log(f"Receipt service ready (OCR: {h.get('engine', '?')})")
            v.update({"running": True, "started_by_this_session": True, **{k: h.get(k) for k in ("engine",)}})
            return True, True
        time.sleep(1)
    S.log(f"The receipt service is not answering on port {VISION_PORT}: continuing without it", "ERROR")
    v.update({"running": False, "reason": "not answering"})
    return False, True


def follow_vision_log(stop):
    """docker compose logs -f vision → vision.log (until shutdown)."""
    since = S.start.astimezone().isoformat(timespec="seconds")
    try:
        p = subprocess.Popen(["docker", "compose", "logs", "-f", "--no-color", "--timestamps", "--since", since, "vision"],
                             cwd=BASE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                             errors="replace", creationflags=NO_WINDOW)
    except OSError:
        return None

    def pump():
        with open(S.dir / "vision.log", "a", encoding="utf-8", buffering=1) as f:
            for line in p.stdout:
                f.write(mask(line))
                if stop.is_set():
                    break
    threading.Thread(target=pump, daemon=True).start()
    return p


# ------------------------------------------------------------------ 3. Tacuìn
def port_in_use(port):
    with socket.socket() as s:
        s.settimeout(1)
        return s.connect_ex(("127.0.0.1", port)) == 0


def start_tracker(vision_ok):
    env = {**os.environ, "PYTHONUNBUFFERED": "1", "PYTHONIOENCODING": "utf-8", "OPEN_BROWSER": CFG.get("TEST_OPEN_BROWSER", "1")}
    if vision_ok:
        env["VISION_URL"] = f"http://localhost:{VISION_PORT}"
    p = subprocess.Popen([sys.executable, "-u", "server.py"], cwd=BASE, env=env, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    t = S.info["tracker"]
    t.update({"start": dt.datetime.now().isoformat(timespec="seconds"), "warnings": 0, "errors": 0, "port": PORT})

    def pump():
        with open(S.dir / "tracker.log", "a", encoding="utf-8", buffering=1) as f:
            for line in p.stdout:
                line = mask(line)
                f.write(line)
                print(line, end="", flush=True)
                if " WARNING " in line:
                    t["warnings"] += 1
                elif " ERROR " in line or "Traceback" in line or " CRITICAL " in line:
                    t["errors"] += 1
    th = threading.Thread(target=pump, daemon=True)
    th.start()
    return p, th


# ------------------------------------------------------------------ 4. shutdown and archive
def _key(zip_name):
    d = zip_name.replace("session-", "")[:10]  # YYYY-MM-DD
    return f"sessions/{d[:4]}/{d[5:7]}/{zip_name}"


def archive_session(sd, store):
    name = f"session-{sd.name}.zip"
    LOG_ROOT.mkdir(parents=True, exist_ok=True)
    tmp = LOG_ROOT / (name + ".tmp")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as z:
        for f in sorted(sd.iterdir()):
            if f.is_file() and not f.name.startswith("."):
                z.write(f, f"{sd.name}/{f.name}")
    try:
        where = store.put(tmp, _key(name))
        tmp.unlink()
        _mark_archive(sd, {"destination": store.name, "where": where})
        return where
    except Exception as e:
        QUEUE.mkdir(parents=True, exist_ok=True)
        tmp.replace(QUEUE / name)
        _mark_archive(sd, {"destination": store.name, "pending": str(QUEUE / name), "error": str(e)})
        S.log(f"Archiving failed ({e}): the zip stays in {QUEUE} and is uploaded on the next start", "WARNING")
        return None


def _mark_archive(sd, data):
    p = sd / "session.json"
    info = _read_json(p)
    info["archive"] = data
    p.write_text(json.dumps(info, ensure_ascii=False, indent=2), encoding="utf-8")
    if sd == S.dir:
        S.info["archive"] = data


def clean_old():
    """Session folders already archived and older than TEST_KEEP_DAYS days are deleted (the zip stays)."""
    if not SESSIONS.exists() or KEEP_DAYS <= 0:
        return
    limit = time.time() - KEEP_DAYS * 86400
    for sd in SESSIONS.iterdir():
        if sd.is_dir() and sd != S.dir and not (sd / ".running").exists() and _last_modified(sd) < limit:
            if (_read_json(sd / "session.json").get("archive") or {}).get("where"):
                shutil.rmtree(sd, ignore_errors=True)


# ------------------------------------------------------------------ program
def main():
    ap = argparse.ArgumentParser(description="Start Tacuìn for testing, with archived logs")
    ap.add_argument("--no-pull", action="store_true", help="don't download updates")
    ap.add_argument("--no-vision", action="store_true", help="don't start the receipt service")
    ap.add_argument("--keep-vision", action="store_true", help="leave the receipt service running on exit")
    a = ap.parse_args()
    signal.signal(signal.SIGINT, signal.default_int_handler)  # Ctrl+C always handled, even if inherited as «ignored»
    if WIN:
        try:
            sys.stdout.reconfigure(encoding="utf-8")
        except Exception:
            pass

    S.log("=" * 64)
    S.log("Tacuìn · start for testing")
    S.log(f"Logs of this session in: {SESSIONS}")
    try:
        store = archive.make_store(CFG, BASE)
    except archive.ArchiveError as e:
        S.log(f"{e}: using the local archive", "WARNING")
        store = archive.LocalStore(LOG_ROOT / "archive")

    commit, restart = update_code(not a.no_pull and os.environ.get("TRACKER_TEST_RESTARTED") != "1")
    if restart:
        S.log("The start script was updated too: restarting with the new version…")
        env = {**os.environ, "TRACKER_TEST_RESTARTED": "1", "TRACKER_TEST_GIT": json.dumps(S.info["git"])}
        return subprocess.call([sys.executable, str(Path(__file__).resolve())] + sys.argv[1:], env=env)
    if os.environ.get("TRACKER_TEST_GIT"):  # restarted after the update: keep what was downloaded
        S.info["git"] = {**json.loads(os.environ["TRACKER_TEST_GIT"]), "commit": commit}
    S.open(commit)
    recover_previous(store)
    clean_old()

    stop = threading.Event()
    vision_ok, vision_ours, follow = False, False, None
    busy = port_in_use(PORT)  # checked right away: if Tacuìn is already running there's nothing else to start
    if busy:
        pass
    elif a.no_vision:
        S.info["vision"] = {"running": False, "reason": "--no-vision"}
    else:
        vision_ok, vision_ours = start_vision()
        if vision_ok:
            follow = follow_vision_log(stop)

    code = 0
    if busy:
        S.log(f"Port {PORT} is already in use: Tacuìn is probably already running (autostart?).", "ERROR")
        S.log("   Close it (or run scripts/windows/autostart-off.bat / scripts/linux/autostart-off.sh) and start this again.", "ERROR")
        S.info["tracker"] = {"error": f"port {PORT} in use"}
        code = 2
    else:
        S.log(f"Starting Tacuìn on http://localhost:{PORT} — press Ctrl+C to stop everything")
        S.log("-" * 64)
        S.save()
        p, th = start_tracker(vision_ok)
        _handle_window_close(p)
        try:
            while p.poll() is None:
                time.sleep(0.5)
        except KeyboardInterrupt:
            S.log("Ctrl+C: stopping Tacuìn…")
            _stop(p)
        th.join(timeout=5)
        code = p.returncode if p.returncode is not None else -1
        S.info["tracker"]["end"] = dt.datetime.now().isoformat(timespec="seconds")
        S.info["tracker"]["exit_code"] = code
        S.log("-" * 64)
        S.log(f"Tacuìn stopped (code {code})")

    shutdown(stop, follow, vision_ours and not a.keep_vision, store)
    return code


def _stop(p):
    if p.poll() is not None:
        return
    try:
        # on Windows Ctrl+C reaches Tacuìn too (same window): give it time to close by itself
        p.wait(timeout=8)
        return
    except (subprocess.TimeoutExpired, KeyboardInterrupt):
        pass
    p.terminate()
    try:
        p.wait(timeout=8)
    except subprocess.TimeoutExpired:
        p.kill()


def _handle_window_close(p):
    """Closing with the X: Windows allows only a few seconds. Write the end time and leave archiving to the next start."""
    if not WIN:
        def from_terminal(*_):
            raise KeyboardInterrupt
        signal.signal(signal.SIGTERM, from_terminal)
        return
    try:
        import ctypes
        HANDLER = ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_uint)

        def handler(event):
            if event in (2, 5, 6):  # window closed, logoff, shutdown
                S.info["end"] = dt.datetime.now().isoformat(timespec="seconds")
                S.info["closed"] = "window closed"
                S.save()
                try:
                    p.terminate()
                except Exception:
                    pass
            return 0
        _handle_window_close.h = HANDLER(handler)  # the reference must stay alive
        ctypes.windll.kernel32.SetConsoleCtrlHandler(_handle_window_close.h, True)
    except Exception:
        pass


def shutdown(stop, follow, stop_vision, store):
    stop.set()
    if stop_vision:
        S.log("Stopping the receipt service…")
        c, out = run(["docker", "compose", "stop", "vision"], timeout=60)
        if c:
            S.log(f"   failed: {out[-200:]}", "WARNING")
    if follow:
        time.sleep(1)  # the last vision lines
        follow.terminate()
    S.info["end"] = dt.datetime.now().isoformat(timespec="seconds")
    S.info.setdefault("closed", "normal")
    seconds = int((dt.datetime.now() - S.start).total_seconds())
    S.info["duration"] = f"{seconds // 3600}h {seconds % 3600 // 60}m {seconds % 60}s"
    t = S.info.get("tracker") or {}
    S.log(f"Summary: duration {S.info['duration']}, {t.get('errors', 0)} errors and {t.get('warnings', 0)} warnings in Tacuìn")
    S.save()
    (S.dir / ".running").unlink(missing_ok=True)
    S.close_file()
    where = archive_session(S.dir, store)
    S.close_file()
    print(f"\n  Session logs: {S.dir}")
    if where:
        print(f"  Archive:      {where}\n")


if __name__ == "__main__":
    sys.exit(main())
