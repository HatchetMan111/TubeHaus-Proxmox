#!/usr/bin/env python3
"""TubeHaus Control – der schreibgeschützte Status-Dienst hinter dem Dashboard.

Läuft nur auf 127.0.0.1 (nginx steht davor) und antwortet auf:
  GET /api/health                              lebt der Dienst?
  GET /api/status                              CT-Ressourcen, Stack, TubeHaus-Health, Setup-Code
  GET /api/logs?service=tubehaus&lines=100     Schwanz eines Container-Logs

Nur die Python-Standardbibliothek. Fragt Docker über das docker-CLI ab
(Dienst ist Mitglied der Gruppe docker) und schreibt nirgends.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse
from urllib.request import urlopen

HOST, _, PORT_S = os.environ.get("TH_LISTEN", "127.0.0.1:3011").rpartition(":")
HOST = HOST or "127.0.0.1"
PORT = int(PORT_S or "3011")
APP_DIR = os.environ.get("TH_APP_DIR", "/opt/tubehaus")
INSTALLER_VERSION = os.environ.get("TH_INSTALLER_VERSION", "unbekannt")
PROJECT = "tubehaus"
SERVICES = ("web", "tubehaus", "bgutil")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07?")
CTRL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f]")

# nur diese Schlüssel werden aus der Stack-.env gelesen (nie Hashes/Passwörter)
ENV_KEYS = ("TUBEHAUS_URL", "TUBEHAUS_PORT", "TUBEHAUS_IMAGE_TAG", "TUBEHAUS_PROXY", "TUBEHAUS_SUB_LANG")


def log(msg):
    print("%s tubehaus-control: %s" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg), flush=True)


def docker(args, timeout=10):
    """(rc, stdout, stderr) eines docker-Aufrufs; wirft nie eine Exception."""
    try:
        p = subprocess.run(["docker"] + args, capture_output=True, text=True,
                           errors="replace", timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return 125, "", "docker %s: %s" % (args[0] if args else "", e)


def env_file():
    """die whitelisted Schlüssel aus /opt/tubehaus/.env"""
    out = {}
    try:
        with open(os.path.join(APP_DIR, ".env"), encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                if k in ENV_KEYS:
                    out[k] = v.strip().strip('"').strip("'")
    except OSError:
        pass
    return out


def app_port():
    v = env_file().get("TUBEHAUS_PORT", "")
    return int(v) if v.isdigit() and 0 < int(v) < 65536 else 8080


def primary_ip():
    """IPv4, unter der dieser Container im Netz erreichbar ist (kein Paket geht raus)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except OSError:
        return ""
    finally:
        s.close()


def started_at(text):
    """Docker-Zeitstempel (2026-12-04T16:00:00.123456789Z) -> Epoke oder None"""
    try:
        return datetime.strptime(text[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp()
    except (ValueError, TypeError):
        return None


def containers():
    """die Container des Compose-Projekts, nach Dienst sortiert"""
    rc, out, err = docker(["ps", "-aq", "--filter", "label=com.docker.compose.project=" + PROJECT])
    ids = out.split()
    if rc != 0 or not ids:
        return []
    fmt = (r'{{.Id}}\t{{.Name}}\t{{.State.Status}}\t'
           r'{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}\t'
           r'{{.State.StartedAt}}\t{{.Config.Image}}\t{{.State.ExitCode}}\t'
           r'{{index .Config.Labels "com.docker.compose.service"}}')
    rc, out, err = docker(["inspect", "--format", fmt] + ids)
    if rc != 0:
        return []
    now = time.time()
    items = []
    for line in out.splitlines():
        f = line.split("\t")
        if len(f) != 8:
            continue
        running = f[2] == "running"
        start = started_at(f[4])
        items.append({
            "id": f[0].lstrip("/")[:12],
            "name": f[1].lstrip("/"),
            "service": f[7],
            "state": f[2],
            "health": f[3] if running and f[3] != "none" else None,
            "uptime_s": int(now - start) if running and start else None,
            "image": f[5],
            "exit_code": None if running else f[6],
        })
    items.sort(key=lambda c: SERVICES.index(c["service"]) if c["service"] in SERVICES else 99)
    return items


def health():
    """GET /api/p/health des TubeHaus-Servers -> (Antwort oder None, Fehler oder None)"""
    try:
        with urlopen("http://127.0.0.1:%d/api/p/health" % app_port(), timeout=4) as r:
            data = json.loads(r.read().decode("utf-8"))
    except Exception as e:  # nicht erreichbar, kaputtes JSON, Timeout
        return None, str(getattr(e, "reason", None) or e)
    if not isinstance(data, dict):
        return None, "Health-Antwort ist kein JSON-Objekt"
    return data, None


def setup_code(cts, h):
    """der 6-stellige Einrichtungscode, solange der Server noch nicht eingerichtet ist"""
    if not h or not h.get("setup"):
        return {"needed": False, "code": None}
    cid = next((c["id"] for c in cts if c["service"] == "tubehaus" and c["state"] == "running"), "")
    if not cid:
        return {"needed": True, "code": None}
    rc, out, err = docker(["exec", cid, "cat", "/data/setup-code.txt"], timeout=6)
    code = "".join(ch for ch in out if ch.isdigit())
    return {"needed": True, "code": code if rc == 0 and len(code) == 6 else None}


def ct_info():
    mem_total = mem_avail = 0
    try:
        with open("/proc/meminfo", encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("MemTotal:"):
                    mem_total = int(line.split()[1]) * 1024
                elif line.startswith("MemAvailable:"):
                    mem_avail = int(line.split()[1]) * 1024
    except (OSError, ValueError, IndexError):
        pass
    try:
        load = list(os.getloadavg())
    except OSError:
        load = [0.0, 0.0, 0.0]
    try:
        with open("/proc/uptime", encoding="utf-8") as fh:
            uptime = int(float(fh.read().split()[0]))
    except (OSError, ValueError, IndexError):
        uptime = 0
    disk = shutil.disk_usage("/")
    return {
        "hostname": socket.gethostname(),
        "ip": primary_ip(),
        "uptime_s": uptime,
        "load": [round(x, 2) for x in load],
        "cores": os.cpu_count() or 0,
        "mem": {"total": mem_total, "available": mem_avail},
        "disk": {"total": disk.total, "used": disk.used},
    }


def stack_state(cts, h):
    found = {c["service"] for c in cts}
    if not cts:
        return "down"
    if not h or not h.get("ok"):
        return "starting" if all(c["state"] == "running" for c in cts) else "degraded"
    bad = [c for c in cts if c["state"] != "running" or c["health"] == "unhealthy"]
    if bad or not set(SERVICES) <= found:
        return "degraded"
    return "running"


def status():
    env = env_file()
    cts = containers()
    h, h_err = health()
    ip = primary_ip()
    port = app_port()
    return {
        "ok": True,
        "generated": int(time.time()),
        "installer_version": INSTALLER_VERSION,
        "image_tag": env.get("TUBEHAUS_IMAGE_TAG", "latest"),
        "url": env.get("TUBEHAUS_URL") or ("http://%s:%d" % (ip, port) if ip else ""),
        "port": port,
        "proxy": env.get("TUBEHAUS_PROXY", ""),
        "sub_lang": env.get("TUBEHAUS_SUB_LANG", ""),
        "ct": ct_info(),
        "stack": {"state": stack_state(cts, h), "services": cts},
        "health": h,
        "health_error": h_err,
        "setup": setup_code(cts, h),
    }


def logs(service, lines):
    if service not in SERVICES:
        return 400, {"error": "unbekannter Dienst: %s" % service}
    cid = next((c["id"] for c in containers() if c["service"] == service), "")
    if not cid:
        return 404, {"error": "kein Container für %s" % service}
    # --timestamps: jede Zeile beginnt mit der UTC-Zeit des Dockers
    rc, out, err = docker(["logs", "--timestamps", "--tail", str(lines), cid], timeout=15)
    if rc != 0:
        return 502, {"error": "docker logs: %s" % (err.strip() or "unbekannt")}
    text = CTRL.sub("", ANSI.sub("", out + err))
    return 200, {"service": service, "lines": text.splitlines()[-lines:]}


class Handler(BaseHTTPRequestHandler):
    server_version = "TubeHausControl/1.0"
    protocol_version = "HTTP/1.1"
    timeout = 30

    def _send(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        try:
            if u.path == "/api/health":
                return self._send(200, {"ok": True})
            if u.path == "/api/status":
                return self._send(200, status())
            if u.path == "/api/logs":
                raw = (q.get("lines") or ["100"])[0]
                # ehrlich zu dem, der fragt: höchstens N Zeilen (1 … 500)
                n = max(1, min(500, int(raw))) if raw.isdigit() else 100
                return self._send(*logs((q.get("service") or ["tubehaus"])[0], n))
            self._send(404, {"error": "nicht gefunden"})
        except Exception as e:  # nie mit leerer Antwort enden
            try:
                self._send(500, {"error": "%s: %s" % (type(e).__name__, e)})
            except OSError:
                pass

    do_HEAD = do_GET

    def _reject(self):
        self._send(405, {"error": "nur GET"})

    do_POST = do_PUT = do_DELETE = do_PATCH = _reject

    def log_message(self, fmt, *args):
        log("%s %s" % (self.address_string(), fmt % args))


if __name__ == "__main__":
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    srv.daemon_threads = True
    log("höre auf %s:%d (TubeHaus-Port %d)" % (HOST, PORT, app_port()))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
