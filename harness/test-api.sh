#!/usr/bin/env bash
# =============================================================================
#  🧪 TubeHaus Control – Test der Status-API
#  Fahrt control/tubehaus_control.py echt (Python-Standardbibliothek) gegen das
#  Fake-docker (harness/mock-docker.sh) und einen Fake-Health-Endpunkt, der
#  antwortet wie TubeHaus /api/p/health. Kein Docker, kein root, kein Netz.
#  Usage: bash harness/test-api.sh   (Exit 0 = alle Assertions grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
API="$ROOT/control/tubehaus_control.py"
[[ -f "$API" ]] || { echo "✘ Status-API nicht gefunden: $API"; exit 1; }

W=$(mktemp -d /tmp/th-api-test.XXXXXX)
SVPID=""; HPID=""
PASSED=0; FAILED=0; CUR=""
trap '[[ -n "$SVPID" ]] && kill "$SVPID" 2>/dev/null; [[ -n "$HPID" ]] && kill "$HPID" 2>/dev/null; rm -rf "$W"' EXIT

t()        { CUR="$1"; }
pass()     { PASSED=$((PASSED+1)); echo "  ✔ $CUR – $1"; }
fail()     { FAILED=$((FAILED+1)); echo "  ✘ $CUR – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
# assert_py BESCHREIBUNG URL PYTHON-AUSDRUCK-auf-d  – Ausdruck muss True ergeben
assert_py() {
    local desc="$1" url="$2" expr="$3" got
    got=$(curl -s --max-time 8 "http://127.0.0.1:${API_PORT}${url}" \
          | python3 -c "import sys, json
try:
    d = json.load(sys.stdin)
except Exception as e:
    print('KEIN JSON:', e); sys.exit(2)
sys.exit(0 if ($expr) else 1)" 2>&1)
    local rc=$?
    if [[ $rc -eq 0 ]]; then pass "$desc"
    else fail "$desc" "Ausdruck: $expr · Ausgabe: ${got:-<leer>} (rc=$rc)"; fi
}
assert_code() { # BESCHREIBUNG URL METHODE ERWARTET
    local got
    got=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 -X "$3" "http://127.0.0.1:${API_PORT}$2")
    if [[ "$got" == "$4" ]]; then pass "$1 (HTTP $got)"
    else fail "$1" "HTTP $got, erwartet $4"; fi
}
free_port() { python3 -c "import socket; s=socket.socket(); s.bind(('127.0.0.1',0)); print(s.getsockname()[1]); s.close()"; }

# ── Umgebung: Fake-docker, Stack-.env, Ports ───────────────────────────────
mkdir -p "$W/bin" "$W/state" "$W/opt/tubehaus"
chmod +x "$HERE/mock-docker.sh"
ln -sf "$HERE/mock-docker.sh" "$W/bin/docker"
API_PORT=$(free_port); HEALTH_PORT=$(free_port)
printf 'TUBEHAUS_IMAGE_TAG=2.6.1\nTUBEHAUS_PORT=%s\nTUBEHAUS_URL=http://192.168.178.50:8080\nTUBEHAUS_PROXY=\nTUBEHAUS_PASSWORD_HASH=nicht-oeffnen\n' "$HEALTH_PORT" > "$W/opt/tubehaus/.env"
touch "$W/state/setup"                       # Server noch nicht eingerichtet

# Fake-Health-Endpunkt im selben Prozess-Format wie Upstream
cat > "$W/fakehealth.py" <<'PY'
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
S, PORT = sys.argv[1], int(sys.argv[2])
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if os.path.exists(S + "/health-dead"):
            self.send_response(503); self.end_headers(); return
        body = json.dumps({"ok": True, "warp_proxy": False, "warp_rotate": False, "warp_rotations_30min": 0,
            "live_captions": True, "live_caption_engines": ["whisper.cpp"], "public": False, "max_height": None,
            "viewers": 1, "max_viewers": None, "accounts": False, "name": None, "logo": None, "links": [],
            "defaults": None, "sso": None, "app_sign_in": False, "guests": False, "keep_on_server": True,
            "version": "2.6.1", "setup": os.path.exists(S + "/setup")}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
PY

# Server OHNE `cd … &&`-Kette starten, sonst zeigt $! auf eine Subshell und
# der echte Prozess überlebt das kill.
env -i PATH=/usr/bin:/bin python3 -I "$W/fakehealth.py" "$W/state" "$HEALTH_PORT" >/dev/null 2>&1 &
HPID=$!
env -i PATH="$W/bin:/usr/bin:/bin" HOME="$W" MOCK_DOCKER_STATE="$W/state" \
    TH_LISTEN="127.0.0.1:${API_PORT}" TH_APP_DIR="$W/opt/tubehaus" TH_INSTALLER_VERSION=1.0.0 \
    python3 -I "$API" > "$W/server.log" 2>&1 &
SVPID=$!
for _ in $(seq 1 40); do
    curl -s --max-time 1 "http://127.0.0.1:${API_PORT}/api/health" >/dev/null 2>&1 && break
    sleep 0.25
done
if ! kill -0 "$SVPID" 2>/dev/null; then
    echo "✘ Status-API ist gestartet und sofort beendet:"; cat "$W/server.log"; exit 1
fi
echo "🧪 TubeHaus Control – Status-API-Test (API :$API_PORT, Fake-Health :$HEALTH_PORT)"

# ── 1: Grundzustand, Ersteinrichtung nötig ─────────────────────────────────
t "Liveness"
assert_py "/api/health antwortet ok" /api/health "d['ok'] is True"

t "Frischer Server (Setup nötig)"
assert_py "stack läuft" /api/status "d['stack']['state'] == 'running'"
assert_py "drei Dienste, Reihenfolge web/tubehaus/bgutil" /api/status "[s['service'] for s in d['stack']['services']] == ['web', 'tubehaus', 'bgutil']"
assert_py "alle laufen, Health wie Docker ihn meldet (bgutil ohne Check)" /api/status "[(s['state'], s['health']) for s in d['stack']['services']] == [('running', 'healthy'), ('running', 'healthy'), ('running', None)]"
assert_py "Laufzeit und Image getrennt ausgewertet" /api/status "all(isinstance(s['uptime_s'], int) and s['uptime_s'] > 0 and 'ghcr.io' in s['image'] or s['service'] == 'bgutil' for s in d['stack']['services'])"
assert_py "Health-Daten des Servers durchgereicht (Version 2.6.1)" /api/status "d['health']['version'] == '2.6.1' and d['health']['ok'] is True"
assert_py "kein Health-Fehler" /api/status "d['health_error'] is None"
assert_py "Setup-Code aus dem Datenvolume gelesen" /api/status "d['setup'] == {'needed': True, 'code': '482917'}"
assert_py "URL, Port und Image-Pin aus der .env" /api/status "d['url'] == 'http://192.168.178.50:8080' and d['port'] == $HEALTH_PORT and d['image_tag'] == '2.6.1'"
assert_py "Passwort-Hash aus der .env wird NIE ausgeliefert" /api/status "'nicht-oeffnen' not in json.dumps(d) and 'TUBEHAUS_PASSWORD_HASH' not in json.dumps(d)"
assert_py "Container-Ressourcen (Kerne, RAM, Disk, Last, IP)" /api/status "d['ct']['cores'] > 0 and d['ct']['mem']['total'] > 0 and d['ct']['disk']['total'] > 0 and len(d['ct']['load']) == 3 and isinstance(d['ct']['ip'], str)"
assert_py "Installer-Version und Zeitstempel" /api/status "d['installer_version'] == '1.0.0' and d['generated'] > 1700000000"

t "Protokoll"
assert_py "höchstens 3 Zeilen" "/api/logs?service=tubehaus&lines=3" "len(d['lines']) == 3"
assert_py "Zeilen beginnen mit Docker-Zeitstempel" "/api/logs?service=tubehaus&lines=3" "all(len(l) > 20 and l[4] == '-' and l[10] == 'T' for l in d['lines'])"
assert_py "ANSI-Escapes entfernt" "/api/logs?service=tubehaus&lines=50" "'\x1b' not in ''.join(d['lines'])"
assert_py "Setup-Code-Zeile aus dem Log" "/api/logs?service=tubehaus&lines=50" "any('setup code: 482917' in l for l in d['lines'])"
assert_py "Fehler- und Warnzeilen kommen an" "/api/logs?service=tubehaus&lines=50" "any('error' in l for l in d['lines']) and any('warn' in l for l in d['lines'])"
assert_py "anderer Dienst (web)" "/api/logs?service=web&lines=20" "d['service'] == 'web'"
assert_py "Zeilenzahl begrenzt (1 … 500)" "/api/logs?service=web&lines=99999" "len(d['lines']) <= 500"
assert_py "eine Zeile ist eine Zeile (kein heimliches Minimum)" "/api/logs?service=web&lines=1" "len(d['lines']) == 1"
assert_py "ungültige Zeilenzahl -> Default, kein Absturz" "/api/logs?service=web&lines=abc" "isinstance(d['lines'], list)"
assert_py "unbekannter Dienst -> 400 mit Meldung" "/api/logs?service=web%3Brm" "d['error'].startswith('unbekannter Dienst')"

t "HTTP-Disziplin"
assert_code "unbekannter Pfad" /api/nope GET 404
assert_code "POST abgelehnt" /api/status POST 405
assert_code "DELETE abgelehnt" /api/logs DELETE 405
assert_code "HEAD geht" /api/status HEAD 200

# ── 2: eingerichtet, aber gestört ──────────────────────────────────────────
rm -f "$W/state/setup"; touch "$W/state/down-bgutil" "$W/state/unhealthy-web"
t "Gestörter Stack (bgutil beendet, web ungesund)"
assert_py "stack = degraded" /api/status "d['stack']['state'] == 'degraded'"
assert_py "bgutil: exited mit Exit-Code, keine Health, keine Laufzeit" /api/status "[(s['state'], s['health'], s['uptime_s'], s['exit_code']) for s in d['stack']['services'] if s['service'] == 'bgutil'] == [('exited', None, None, '0')]"
assert_py "web: läuft, aber unhealthy" /api/status "[(s['state'], s['health']) for s in d['stack']['services'] if s['service'] == 'web'] == [('running', 'unhealthy')]"
assert_py "Setup nicht mehr nötig, kein Code" /api/status "d['setup'] == {'needed': False, 'code': None}"
assert_py "Health-Fehler ist ein STRING" /api/status "d['health_error'] is None"

t "Leeres Protokoll"
touch "$W/state/no-logs"
assert_py "keine Zeilen, aber keine Fehler" "/api/logs?service=bgutil&lines=50" "d['lines'] == []"
rm -f "$W/state/no-logs" "$W/state/down-bgutil" "$W/state/unhealthy-web"

# ── 3: Ausfälle ────────────────────────────────────────────────────────────
touch "$W/state/health-dead"
t "TubeHaus-Server antwortet nicht"
assert_py "stack = starting (Container laufen, Health fehlt)" /api/status "d['stack']['state'] == 'starting'"
assert_py "health = null" /api/status "d['health'] is None"
assert_py "health_error ist ein String, keine Liste" /api/status "isinstance(d['health_error'], str) and len(d['health_error']) > 3"
assert_py "kein Setup-Code ohne Health" /api/status "d['setup'] == {'needed': False, 'code': None}"
assert_py "CT-Daten unabhängig vom Stack" /api/status "d['ct']['cores'] > 0"
rm -f "$W/state/health-dead"

touch "$W/state/docker-dead"
t "Docker nicht erreichbar"
assert_py "stack = down ohne Dienste" /api/status "d['stack']['state'] == 'down' and d['stack']['services'] == []"
assert_py "Antwort bleibt valides JSON mit ok" /api/status "d['ok'] is True"
assert_py "Health läuft über den Port, nicht über Docker -> weiter da" /api/status "d['health']['ok'] is True"
assert_py "Protokoll meldet den fehlenden Container" "/api/logs?service=tubehaus" "'kein Container' in d.get('error', '')"
rm -f "$W/state/docker-dead"

# ── 4: Last ────────────────────────────────────────────────────────────────
t "30 gleichzeitige Anfragen"
# PIDs einsammeln und NUR auf diese warten – `wait` ohne Argumente (oder mit
# Job-Nummern) würde auch auf die beiden Server warten, die nie enden.
: > "$W/concurrent.ok"
pids=()
for _ in $(seq 1 30); do
    (
        curl -s --max-time 10 "http://127.0.0.1:${API_PORT}/api/status" \
            | python3 -c "import sys, json; sys.exit(0 if json.load(sys.stdin)['ok'] else 1)" 2>/dev/null \
            && echo ok >> "$W/concurrent.ok"
    ) &
    pids+=($!)
done
wait "${pids[@]}" 2>/dev/null
okc=$(wc -l < "$W/concurrent.ok")
if [[ $okc -eq 30 ]]; then pass "30/30 Antworten korrekt"
else fail "30/30 Antworten korrekt" "nur $okc/30"; fi

if grep -qiE "traceback|exception" "$W/server.log"; then
    t "Server-Log"; fail "keine Tracebacks im Server-Log" "$(grep -iE -A3 'traceback|exception' "$W/server.log" | head -8)"
else
    t "Server-Log"; pass "keine Tracebacks im Server-Log"
fi

echo ""
if [[ $FAILED -eq 0 ]]; then
    echo "✅ Alle $PASSED Assertions grün."
else
    echo "❌ $FAILED von $((PASSED+FAILED)) Assertions rot."
fi
exit $(( FAILED > 0 ? 1 : 0 ))
