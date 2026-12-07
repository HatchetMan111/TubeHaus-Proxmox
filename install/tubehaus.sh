#!/usr/bin/env bash
# =============================================================================
#  🏠 TubeHaus – One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/TubeHaus-Proxmox
#
#  Erstellt einen unprivilegierten LXC-Container und installiert darin
#  TubeHaus (https://github.com/biolend83/tubehaus, AGPL-3.0): ein privater
#  YouTube-Client ohne Google-Konto und ohne Tracking – YouTube-identische
#  Oberfläche, eine Bibliothek (Abos, Verlauf, Playlists) für alle Geräte,
#  Live-Captions, Send-to-TV, Offline-Speicher. Nach dem Vorbild der
#  Proxmox VE Community Scripts.
#
#  Architektur im Container: Docker CE + die offiziellen Images
#  (ghcr.io/biolend83/tubehaus-web, ghcr.io/biolend83/tubehaus, bgutil) in
#  der Compose-Datei aus diesem Repo – kein Build im CT. Bewusst OHNE
#  Cloudflare WARP (braucht NET_ADMIN + /dev/net/tun, im unprivilegierten LXC
#  wackelig); auf einem Heimanschluss fragt TubeHaus YouTube direkt.
#  Dazu das eigene Dashboard „TubeHaus Control" (React/Vite + kleine
#  Status-API): Status, Einrichtungs-Code, Protokoll – auf Port 8086.
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 214 --memory 4096 --port 8080
#
#  Update / Deinstall / Status / Debug:
#    ... " --update        |  ... " --uninstall  |  ... " --status  |  ... " --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"   # wird in --status/-Logs ausgegeben – hilft bei Fehlersuche
APP_NAME="tubehaus"
UPSTREAM_OWNER="biolend83"
UPSTREAM_REPO="tubehaus"
REPO_OWNER="HatchetMan111"
REPO_NAME="TubeHaus-Proxmox"
REPO_REF="main"             # Ref, aus dem der Container die Stack-Dateien lädt
APP_DIR="/opt/tubehaus"     # Projektverzeichnis im Container
CONF_DIR="/etc/tubehaus"
# Image-Pin: "latest" folgt jedem Release (bei YouTube-Clients sinnvoll –
# Upstream liefert Fixes für YouTube-Änderungen oft innerhalb von Tagen);
# --version pinnt einen Tag (z. B. v2.6.1 oder 2.6.1 – die Images tragen die
# Versionsnummer OHNE „v“).
IMAGE_TAG="latest"
BGUTIL_IMAGE_TAG="latest"
CT_ID=""                    # leer = nächste freie ID (pvesh get /cluster/nextid)
CT_HOSTNAME="tubehaus"
CT_STORAGE=""               # leer = automatisch (Thin-Pools vor dir-Storages)
CT_ROOTFS=12                # GB – Images (~1,3 GB entpackt) + Offline-Speicher-Volume
CT_CORES=2                  # Server + Caddy + bgutil; Live-Captions brauchen einen Kern extra
CT_MEMORY=4096             # MB – Python-Server, Deno-SABR-Helper, ffmpeg-Merges
CT_SWAP=1024               # MB Puffer für Pull-/Entpack-Spitzen
CT_BRIDGE="vmbr0"
CT_IP="dhcp"
CT_GATEWAY=""               # nur bei statischer IP nötig, z. B. 192.168.178.1
CT_PASSWORD=""              # leer = automatisch generieren
CT_SSHKEY=""                # Pfad ODER URL zu einer Public-Key-Datei (optional)
SSH_KEY_FILE=""             # aufgelöste Key-Datei für pct create
UI_PORT=8080                # TubeHaus (Upstream-Default des Home-Stacks)
CONTROL_PORT=8086           # Dashboard „TubeHaus Control“ (8095 ist in Philips Flotte belegt)
WITH_CONTROL=1              # 0 = --no-dashboard (kein nginx, keine Status-API)
URL_MODE="keep"             # keep = feste URL unverändert lassen | set = --url gesetzt
URL_FIXED=""                # feste öffentliche Adresse (leer = http://<CT-IP>:<PORT>)
YT_PROXY=""                 # optional: YouTube-Traffic über eigenen Proxy (host:port)
SUB_LANG=""                 # optional: Standard-Zielsprache für übersetzte Untertitel
FORCE_RECREATE=false
UNINSTALL=false
UPDATE=false
STATUS_CHECK=false
ASSUME_YES=false
TMP_DIR=""
LOG_FILE="/tmp/${APP_NAME}-installer-$(date +%Y%m%d-%H%M%S).log"
# Der fertige Einzeiler für Hinweise/Fehlerausgaben – exakt kopierbar (Optionen
# hinter dem schließenden Anführungszeichen; der Installer erkennt sie via $0-Fallback)
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)"'
# Caddy liefert "/" nur als index.html, wenn der Request wie ein Browser
# `Accept: text/html` schickt (Upstream-Caddyfile, @page-Matcher). Ohne Header
# geht "/" an den API-Proxy und antwortet nicht mit 2xx. Gilt für Host- und
# In-Container-Prüfungen (das Inner-Script setzt sie ebenfalls).
BROWSER_UA="Mozilla/5.0 (X11; Linux x86_64) TubeHaus-Installer"
ACCEPT_HTML='Accept: text/html,application/xhtml+xml'

# ── Farben & Logging ───────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'; BOLD='\033[1m'

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

# ── Vollständiges Log mitschneiden (Debugging-Anforderung) ─────────────────
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
exec > >(tee "$LOG_FILE") 2>&1

# ── Cleanup & Fehlerkette ──────────────────────────────────────────────────
cleanup() {
    # if statt [[ ]] && – sonst gibt cleanup() bei leerem TMP_DIR Exit-Code 1
    # zurück und überschreibt den eigentlichen Exit-Status des Scripts.
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
    # `exec > >(tee …)` ist ein Prozess-Substitutions-Hintergrundjob: ohne
    # Flush-Chance kann der letzte Puffer (Summary!) beim Verlassen verloren
    # gehen.
    sleep 0.3 2>/dev/null || true
}
trap cleanup EXIT

# Gibt bei Fehlern die KOMPLETTE Fehlerkette aus: Zeile, Befehl, Exit-Code,
# letzte Logzeilen sowie Container-Logs (Setup + Docker), falls schon ein
# Container existiert.
on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    if [[ -f "$LOG_FILE" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 30 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container-Logs (Setup + Docker):"
        # timeout an jedem compose-Aufruf: nie auf einen Lock endlos warten
        pct exec "$CT_ID" -- sh -c '
            tail -n 40 /var/log/tubehaus-setup.log 2>/dev/null
            echo "--- docker compose ps -a ---"
            timeout 20 docker compose -f /opt/tubehaus/docker-compose.yml ps -a 2>&1 || true
            echo "--- docker compose logs (letzte 40 Zeilen) ---"
            timeout 20 docker compose -f /opt/tubehaus/docker-compose.yml logs --tail 40 2>&1 || true
            echo "--- journalctl -u tubehaus -u tubehaus-control -u docker ---"
            journalctl -u tubehaus --no-pager 2>/dev/null | tail -n 15 || true
            journalctl -u tubehaus-control --no-pager 2>/dev/null | tail -n 10 || true
            journalctl -u docker --no-pager 2>/dev/null | tail -n 10 || true
        ' 2>/dev/null | sed 's/^/    /' || true
        info "Container $CT_ID wurde NICHT gelöscht – Inspektion: pct enter $CT_ID"
        info "Aufräumen: pct stop $CT_ID && pct destroy $CT_ID --purge"
    fi
    info "Vollständiges Log: $LOG_FILE"
    info "Neu ausführen mit vollem bash -x-Trace (exakter Befehl):"
    echo "    ${ONE_LINER} --debug"
    exit "$ec"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

# ── Debug-Modus (voller bash -x-Trace) ─────────────────────────────────────
if [[ "${1:-}" == "--debug" || "$0" == "--debug" ]]; then
    set -x
fi

# ── Hilfsfunktionen ────────────────────────────────────────────────────────
ct_exists() {
    # Name ist in `pct list` IMMER die letzte Spalte (Lock kann leer sein).
    if pct list 2>/dev/null | awk '{print $NF}' | grep -qx "${1:-}"; then
        return 0
    fi
    return 1
}

find_free_id() {
    # Die nächste freie ID liefert Proxmox selbst (kleinste unbenutzte VMID).
    local id="" used
    if command -v pvesh >/dev/null 2>&1; then
        id=$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]' || true)
    fi
    if [[ "$id" =~ ^[0-9]+$ && "$id" -ge 100 ]]; then
        echo "$id"
        return 0
    fi
    # Fallback: kleinste unbenutzte ID ab 100 über CT- und VM-Liste
    used=$({ pct list 2>/dev/null; qm list 2>/dev/null; } | awk 'NR>1 {print $1}' || true)
    id=100
    while grep -qx "$id" <<< "$used"; do
        id=$((id + 1))
    done
    echo "$id"
}

ct_hostname_of() {
    # Hostname eines CT (pct config), leer wenn unbekannt
    pct config "$1" 2>/dev/null | awk -F': ' '$1 == "hostname" {print $2}' || true
}

find_ct_id_by_hostname() {
    local id
    id=$(pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" '$NF==h {print $1; exit}' || true)
    if [[ -n "$id" ]]; then
        echo "$id"
        return 0
    fi
    # `pct list` zeigt nicht überall den Hostname in der letzten Spalte →
    # jede CT-Konfiguration prüfen (Exit-Code bewusst sauber halten).
    for id in $(pct list 2>/dev/null | awk 'NR>1 {print $1}' || true); do
        if [[ "$(ct_hostname_of "$id")" == "$CT_HOSTNAME" ]]; then
            echo "$id"
            return 0
        fi
    done
    return 0
}

get_ct_ip() {
    # Grube (pipefail): bei pct-exec-Fehlschlag stirbt die Substitution –
    # deshalb || true INNERHALB von $(). Bei statischer IP direkt nutzen.
    local ct_id="$1"
    if [[ "$CT_IP" != "dhcp" ]]; then
        echo "${CT_IP%%/*}"
        return 0
    fi
    pct exec "$ct_id" -- hostname -I 2>/dev/null | awk '{print $1}' || true
    return 0
}

wait_for_ct_network() {
    # Nach pct create --start nicht blind sleep 3 (DHCP/DNS-Race) – aktiv pollen.
    local id="$1" tries=0 ip=""
    info "Warte auf Netzwerk im Container (DHCP) ..."
    while true; do
        ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
        if [[ -n "$ip" ]]; then
            ok "Container-IP: $ip"
            return 0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 60 ]]; then
            err "Container hat nach 60 s keine IP bekommen."
            info "Prüfe: pct exec $id -- ip a   und DHCP am Bridge-Interface ($CT_BRIDGE)"
            return 1
        fi
        sleep 1
    done
}

verify_ct_dns() {
    # IP allein reicht nicht – Docker-Images + GitHub brauchen Namensauflösung.
    # 3 Erfolge in Folge verlangen (ein einzelner getent-Erfolg winkt flaky DNS durch).
    local id="$1" ok_count=0 tries=0
    info "Prüfe DNS im Container (3x hintereinander) ..."
    while true; do
        if pct exec "$id" -- getent hosts ghcr.io >/dev/null 2>&1; then
            ok_count=$((ok_count + 1))
            if [[ $ok_count -ge 3 ]]; then
                ok "DNS im Container funktioniert (3x bestätigt)"
                return 0
            fi
        else
            ok_count=0
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 10 ]]; then
            break
        fi
        sleep 2
    done
    # Fallback: DNS des Hosts (falls nicht loopback) + öffentliche Resolver eintragen
    local host_ns ns_list
    host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
    ns_list="1.1.1.1 8.8.8.8 9.9.9.9"
    if [[ -n "$host_ns" ]]; then
        ns_list="$host_ns $ns_list"
    fi
    warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list) nach /etc/resolv.conf"
    pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf"
    pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns'
    if pct exec "$id" -- getent hosts ghcr.io >/dev/null 2>&1; then
        ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt – Auflösung funktioniert"
        return 0
    fi
    die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).\n  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1\n  Firewall/Router: ausgehende DNS-Anfragen (Port 53) am Bridge-Netz erlauben."
}

ensure_ct_running() {
    # Update-/Verwaltungs-Pfade müssen einen GESTOPPTEN CT selbst starten –
    # pct exec auf gestopptem CT scheitert kryptisch (Exit 255).
    local ct_id="$1"
    local state
    state=$(pct status "$ct_id" 2>/dev/null || echo "unknown")
    state="${state#status: }"
    if [[ "$state" == *"running"* ]]; then
        return 0
    fi
    warn "Container $ct_id läuft nicht (Status: ${state}) – starte ihn ..."
    if ! pct start "$ct_id" 2>&1 | tail -2; then
        die "Container $ct_id konnte nicht gestartet werden.\n  Manuell prüfen: pct start $ct_id && pct status $ct_id"
    fi
    info "Warte auf Netzwerk des Containers ..."
    local i ip=""
    for i in $(seq 1 60); do
        ip=$(pct exec "$ct_id" -- hostname -I 2>/dev/null | tr -d ' \n' || true)
        if [[ -n "$ip" ]]; then
            ok "Container läuft (IP: ${ip%% *})"
            return 0
        fi
        sleep 1
    done
    die "Container $ct_id hat nach 60 s keine IP (Bridge/Netz prüfen: pct exec $ct_id -- ip a)"
}

host_arch() {
    # Host-Architektur auf die Template-Suffixe mappen (auf einem x86-Host darf
    # NIE ein arm64-Template gewählt werden, auch wenn es die neuere Version trägt).
    case "$(uname -m 2>/dev/null || echo unbekannt)" in
        x86_64)          echo "amd64" ;;
        aarch64|arm64)   echo "arm64" ;;
        *)               echo "" ;;
    esac
}

verify_ct_started() {
    # Exit-0-Täuschung: `pct create --start 1` kann Exit 0 liefern, obwohl der
    # Start intern scheitert (Architektur-Mismatch). Deshalb Status-Check.
    local id="$1" state out=""
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
        ok "Container $id läuft (Status: running)"
        return 0
    fi
    warn "Container $id läuft NICHT (Status: ${state:-unbekannt}) – 'pct create --start 1' hat es nicht gestartet."
    info "Start-Versuch mit vollständiger Fehlerausgabe:"
    out=$(pct start "$id" 2>&1 || true)
    while IFS= read -r line; do
        echo "    $line"
    done <<< "$out"
    if pct status "$id" 2>/dev/null | grep -q 'status: running'; then
        warn "Container $id läuft nach manuellem pct start – fahre fort."
        return 0
    fi
    die "Container $id startet nicht.\n  pct start sagte: ${out:-<keine Ausgabe>}\n  Häufigste Ursache: Template-Architektur ≠ Host-Architektur ($(uname -m) → $(host_arch || echo unbekannt)) – dies ist ein Installer-Bug, bitte melden.\n  Manuell prüfen: pct start $id && pct status $id && journalctl -u pveproxy -n 50"
}

# ── Storage-Wahl: Thin-Pools vor dir-Storages ──────────────────────────────
storage_rank() {
    case "$1" in
        lvmthin)                            echo 0 ;;
        zfspool)                            echo 1 ;;
        btrfs)                              echo 2 ;;
        lvm)                                echo 3 ;;
        cephfs)                             echo 4 ;;
        rbd)                                echo 5 ;;
        nfs|cifs|glusterfs|sheepdog)        echo 6 ;;
        dir)                                echo 9 ;;
        *)                                  echo 7 ;;
    esac
}

size_to_mb() {
    # pvesm-Größenangabe (157.00G, 512.00M, 900.00K, 12.50T, 0, -) → MB
    local v="$1" unit n
    unit="${v: -1}"
    n="${v%[A-Za-z]}"
    n="${n%%.*}"
    if ! [[ "$n" =~ ^[0-9]+$ ]]; then
        echo 0
        return 0
    fi
    case "$unit" in
        K|k) echo $(( n / 1024 )) ;;
        M|m) echo "$n" ;;
        G|g) echo $(( n * 1024 )) ;;
        T|t) echo $(( n * 1024 * 1024 )) ;;
        *)   echo $(( n / 1048576 )) ;;
    esac
}

detect_storage() {
    # Automatische Storage-Wahl: Thin-Pools (local-lvm, ZFS) statt dir-Storages
    # → neue Container landen nie aus Versehen auf der Host-Root-Platte.
    # Bei gleichem Rang gewinnt der Speicher mit dem meisten freien Platz.
    local out="" best="" best_rank=99 best_avail=-1
    local name type _total _used avail _pct rank mb
    out=$(pvesm status --content rootdir 2>/dev/null || true)
    if [[ -z "$out" ]]; then
        out=$(pvesm status 2>/dev/null || true)
    fi
    while read -r name type _total _used avail _pct; do
        if [[ -z "${name:-}" || "$name" == "Name" ]]; then
            continue
        fi
        mb=$(size_to_mb "${avail:--}")
        rank=$(storage_rank "$type")
        if [[ $rank -lt $best_rank || ( $rank -eq $best_rank && $mb -gt $best_avail ) ]]; then
            best="$name"
            best_rank=$rank
            best_avail=$mb
        fi
    done <<< "$out"
    echo "$best"
}

storage_free_mb() {
    local storage="$1" line avail
    line=$(pvesm status 2>/dev/null | awk -v s="$storage" '$1==s {print; exit}' || true)
    avail=$(awk '{print $5}' <<< "$line")
    size_to_mb "${avail:--}"
}

storage_type() {
    pvesm status 2>/dev/null | awk -v s="$1" '$1==s {print $2; exit}' || true
}

ct_uses_dhcp() {
    pct config "$1" 2>/dev/null | grep -q 'ip=dhcp'
}

get_env_value() { # CT-ID KEY – Wert aus der Stack-.env im Container (leer = nicht gesetzt)
    pct exec "$1" -- sed -n "s/^$2=//p" "${APP_DIR}/.env" 2>/dev/null | head -1 || true
}

find_template_storage() {
    # Template-Speicher = Storage mit Inhaltstyp vmtmpl (meist „local“).
    local s=""
    s=$(pvesm status --content vmtmpl 2>/dev/null | awk 'NR>1 && $1=="local" {print $1; exit}' || true)
    if [[ -z "$s" ]]; then
        s=$(pvesm status --content vmtmpl 2>/dev/null | awk 'NR>1 {print $1; exit}' || true)
    fi
    echo "${s:-local}"
}

pick_template() {
    # Debian 13 bevorzugt, Fallback 12 – gefiltert auf die Host-Architektur
    grep -o "debian-1[23]-standard[^ ]*_${1}\.tar[^ ]*" | sort -rV | head -1 || true
}

# ── Argumente parsen ───────────────────────────────────────────────────────
parse_args() {
    # Grube (bash -c): `bash -c "$(wget -qLO - URL)" --id 5` belegt das ERSTE
    # Argument nach dem Script-String mit $0, nicht $1 – die Option würde still
    # geschluckt. Fallback: startet $0 mit "-", ist es eine Option.
    # Grube (--): `... " -- --update` belegt $0 mit "--" → extra case.
    local args=("$@")
    if [[ "$0" == -* ]]; then
        args=("$0" "$@")
    fi
    local i=0
    while [[ $i -lt ${#args[@]} ]]; do
        case "${args[$i]}" in
            --id)             CT_ID="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --hostname)       CT_HOSTNAME="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --storage)        CT_STORAGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --rootfs)         CT_ROOTFS="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --cores)          CT_CORES="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --memory)         CT_MEMORY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --swap)           CT_SWAP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --bridge)         CT_BRIDGE="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --ip)             CT_IP="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --gateway)        CT_GATEWAY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --password)       CT_PASSWORD="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --sshkey)         CT_SSHKEY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --port)           UI_PORT="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --control-port)   CONTROL_PORT="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --no-dashboard)   WITH_CONTROL=0; i=$((i+1)) ;;
            --url)            URL_MODE="set"; URL_FIXED="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --proxy)          YT_PROXY="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --sub-lang)       SUB_LANG="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --version)        IMAGE_TAG="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --bgutil-version) BGUTIL_IMAGE_TAG="${args[$((i+1))]:-}"; i=$((i+2)) ;;
            --force)          FORCE_RECREATE=true; i=$((i+1)) ;;
            --yes|-y)         ASSUME_YES=true; i=$((i+1)) ;;
            --update)         UPDATE=true; i=$((i+1)) ;;
            --uninstall)      UNINSTALL=true; i=$((i+1)) ;;
            --status)         STATUS_CHECK=true; i=$((i+1)) ;;
            --debug)          set -x; i=$((i+1)) ;;
            # Nackter `--`-Trenner (`... " -- --update`). WICHTIG: hier das
            # ARRAY hochzählen, NICHT `shift`.
            --)               i=$((i+1)) ;;
            --help|-h)        print_help; exit 0 ;;
            *) die "Unbekannte Option: ${args[$i]}  (--help zeigt alle Optionen)" ;;
        esac
    done
    # Ports hart validieren – sie landen in Compose-Config und nginx.
    local p
    for p in "$UI_PORT" "$CONTROL_PORT"; do
        if ! [[ "$p" =~ ^[0-9]+$ ]] || [[ "$p" -lt 1 || "$p" -gt 65535 ]]; then
            die "Ungültiger Port: '$p' (1–65535 erwartet, z. B. --port 8080)"
        fi
    done
    if [[ "$UI_PORT" == "$CONTROL_PORT" ]]; then
        die "TubeHaus-Port und Dashboard-Port dürfen nicht identisch sein ($UI_PORT)."
    fi
    # Image-Pin: Versionsnummern der Images tragen KEIN „v“ (ghcr: 2.6.1).
    IMAGE_TAG="${IMAGE_TAG#v}"
    if ! [[ "$IMAGE_TAG" =~ ^[0-9A-Za-z._-]+$ ]]; then
        die "Ungültiger Image-Pin: '$IMAGE_TAG' (erwartet z. B. latest oder 2.6.1)"
    fi
    if ! [[ "$BGUTIL_IMAGE_TAG" =~ ^[0-9A-Za-z._-]+$ ]]; then
        die "Ungültiger bgutil-Image-Pin: '$BGUTIL_IMAGE_TAG'"
    fi
    for p in "$CT_ROOTFS" "$CT_CORES" "$CT_MEMORY" "$CT_SWAP"; do
        if ! [[ "$p" =~ ^[0-9]+$ ]]; then
            die "Ungültiger Zahlenwert: '$p'"
        fi
    done
    if [[ "$CT_ROOTFS" -lt 8 ]]; then
        die "--rootfs: mindestens 8 GB (Images + Offline-Speicher)."
    fi
    if [[ "$CT_MEMORY" -lt 2048 ]]; then
        die "--memory: mindestens 2048 MB (Docker + Server + SABR-Helper)."
    fi
    if [[ "$CT_SWAP" -lt 0 ]]; then
        die "--swap: darf nicht negativ sein."
    fi
    if ! [[ "$CT_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]]; then
        die "Ungültiger Hostname: '$CT_HOSTNAME' (kleinbuchstaben, Ziffern, Bindestrich)"
    fi
    if [[ -n "$CT_ID" ]] && ! [[ "$CT_ID" =~ ^[0-9]+$ && "$CT_ID" -ge 100 ]]; then
        die "Ungültige CT-ID: '$CT_ID' (ab 100)"
    fi
    # YouTube-Proxy: nur host:port (landet in der Compose-.env, ohne Shell-
    # Metazeichen).
    if [[ -n "$YT_PROXY" ]]; then
        if [[ "$YT_PROXY" == *'...'* || "$YT_PROXY" == *"…"* ]]; then
            die "--proxy ist noch ein Platzhalter: '$YT_PROXY'\n  Bitte eine echte Adresse im Format host:port angeben (z. B. 192.168.178.135:1080)."
        fi
        if ! [[ "$YT_PROXY" =~ ^[A-Za-z0-9._-]+:[0-9]{1,5}$ ]]; then
            die "--proxy muss im Format host:port sein (z. B. 192.168.178.135:1080) – erhalten: '$YT_PROXY'"
        fi
    fi
    # Feste URL: http(s)://… ohne Leerzeichen, Anführungszeichen, $ und ;.
    if [[ "$URL_MODE" == "set" ]]; then
        case "$URL_FIXED" in
            auto|""|http://*|https://*) ;;
            *) die "--url muss mit http:// oder https:// beginnen (oder 'auto' für http://<CT-IP>:<PORT>) – erhalten: '$URL_FIXED'" ;;
        esac
        if [[ -n "$URL_FIXED" && "$URL_FIXED" != "auto" ]]; then
            URL_FIXED="${URL_FIXED%/}"
            if ! [[ "$URL_FIXED" =~ ^https?://[A-Za-z0-9._:/@%+-]+$ ]]; then
                die "--url enthält ungültige Zeichen: '$URL_FIXED'"
            fi
        fi
        if [[ "$URL_FIXED" == "auto" ]]; then
            URL_FIXED=""     # 'auto' = zurück auf http://<CT-IP>:<PORT>
        fi
    fi
    if [[ -n "$SUB_LANG" ]] && ! [[ "$SUB_LANG" =~ ^[A-Za-z]{2,3}(-[A-Za-z]{2,4})?$ ]]; then
        die "--sub-lang: ein Sprachcode, z. B. de oder pt-BR – erhalten: '$SUB_LANG'"
    fi
}

print_help() {
    cat <<'EOF'
🏠 TubeHaus – Proxmox-Installer (privater YouTube-Client, biolend83/tubehaus)

Installation:   bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 214):
  --id ID            Container-ID (Default: nächste freie ID)
  --hostname NAME    Container-Hostname (Default: tubehaus)
  --storage NAME     Storage für rootfs (Default: automatisch – Thin-Pools vor
                     dir-Storages, z. B. local-lvm statt local)
  --rootfs GB        Disk-Größe (Default: 12)
  --cores N          vCPUs (Default: 2)
  --memory MB        RAM (Default: 4096, mindestens 2048)
  --swap MB          Swap (Default: 1024)
  --bridge BR        Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR          Statt DHCP, z. B. 192.168.178.50/24 (+ --gateway 192.168.178.1)
                     Empfohlen (oder DHCP-Reservierung), damit die URL stabil bleibt.
  --gateway GW       Gateway für statische IP
  --password PW      Root-Passwort (Default: automatisch generiert)
  --sshkey PFAD      Public-Key-Datei oder URL – ssh-key-Login als root im CT
  --port PORT        TubeHaus-Port (Default: 8080)
  --control-port P   Dashboard „TubeHaus Control“ (Default: 8086)
  --no-dashboard     Dashboard + Status-API nicht installieren (nur TubeHaus)
  --url URL          Feste Adresse, unter der Browser TubeHaus öffnen (z. B.
                     https://tube.example.com hinter einem Reverse-Proxy).
                     Default: http://<CT-IP>:<PORT>, bei jedem Boot neu ermittelt;
                     'auto' setzt das wieder zurück.
  --proxy HOST:PORT  YouTube-Traffic durch einen eigenen Proxy (z. B. einen
                     WireGuard-Gateway-LXC). Default: direkt.
  --sub-lang CODE    Standard-Zielsprache für übersetzte Untertitel (z. B. de)
  --version V        Image-Pin (Default: latest; z. B. 2.6.1 oder v2.6.1)
  --bgutil-version V Pin des PO-Token-Dienstes (Default: latest)
  --force            Vorhandenen Container mit gleichem Hostname löschen und neu anlegen
  --yes / -y         Rückfragen überspringen
  --update           TubeHaus im bestehenden Container aktualisieren (.env + Daten bleiben)
  --uninstall        Container stoppen und löschen (ALLE Daten gehen verloren!)
  --status           Status anzeigen
  --debug            Vollständiges bash -x-Trace

  Modus:  Install (Default) / --update / --uninstall / --status / --debug
EOF
}

# ── In-Container-Setup-Script (idempotent) ─────────────────────────────────
# ACHTUNG: QUOTETER Heredoc ('INNEREOF') – nichts wird vom HOST-Script expandiert.
# Alle Werte kommen als Umgebungsvariablen via `pct exec -- env …` in den
# Container. Das vermeidet Escaping-Gruben komplett.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# TubeHaus In-Container-Setup (idempotent – sicher für Update & Re-Run)
# Variablen via env: APP_DIR, CONF_DIR, IMAGE_TAG, BGUTIL_IMAGE_TAG, UI_PORT,
#   CONTROL_PORT, WITH_CONTROL, URL_MODE, URL_FIXED, YT_PROXY, SUB_LANG,
#   ARCHIVE_URL, INSTALLER_VERSION, UPDATE_MODE
# =============================================================================
# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail
# Browser-Header für die UI-Prüfung (sonst liefert Caddy "/" kein index.html)
BROWSER_UA="Mozilla/5.0 (X11; Linux x86_64) TubeHaus-Installer"
ACCEPT_HTML='Accept: text/html,application/xhtml+xml'
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C   # verhindert perl/locale-Warnungen im frischen Debian-CT
# PATH nur ERGÄNZEN (nie überschreiben): /usr/local/bin ist im pct-exec-PATH
# nicht garantiert.
export PATH="${PATH}:/usr/local/sbin:/usr/local/bin"

err(){ echo "✘ $1" >&2; }
ok(){ echo "✔ $1"; }
warn(){ echo "⚠ $1"; }
die(){ err "$1"; exit 1; }

: "${APP_DIR:?APP_DIR fehlt (env)}"
: "${CONF_DIR:?CONF_DIR fehlt (env)}"
: "${IMAGE_TAG:?IMAGE_TAG fehlt (env)}"
: "${BGUTIL_IMAGE_TAG:?BGUTIL_IMAGE_TAG fehlt (env)}"
: "${UI_PORT:?UI_PORT fehlt (env)}"
: "${CONTROL_PORT:?CONTROL_PORT fehlt (env)}"
: "${WITH_CONTROL:?WITH_CONTROL fehlt (env)}"
: "${URL_MODE:?URL_MODE fehlt (env)}"
: "${ARCHIVE_URL:?ARCHIVE_URL fehlt (env)}"
: "${INSTALLER_VERSION:?INSTALLER_VERSION fehlt (env)}"
UPDATE_MODE="${UPDATE_MODE:-0}"
URL_FIXED="${URL_FIXED:-}"
YT_PROXY="${YT_PROXY:-}"
SUB_LANG="${SUB_LANG:-}"
COMPOSE_FILE="${APP_DIR}/docker-compose.yml"

echo ">>> Resolver-Dateien lesbar für den apt-Sandbox-Benutzer _apt stellen (getent-ok/apt-tot-Grube) ..."
chmod 0644 /etc/resolv.conf /etc/hosts /etc/hostname 2>/dev/null || true

apt_update() {
    # apt lädt als Benutzer _apt – kann der die Resolver-Dateien nicht lesen,
    # stirbt apt trotz funktionierendem DNS. Dann: Sandbox ab, erneut.
    if ! apt-get update -qq; then
        warn "apt-get update fehlgeschlagen – schalte die apt-Sandbox ab und versuche es erneut"
        mkdir -p /etc/apt/apt.conf.d
        echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99tubehaus-sandbox
        apt-get update -qq || return 1
    fi
}

echo ">>> curl sicherstellen (nacktes Debian-Template hat KEIN curl) ..."
apt_update || die "apt-get update schlägt auch mit abgeschalteter Sandbox fehl.\n  Debug: pct enter <CT> && apt-get update && cat /etc/resolv.conf"
if ! command -v curl >/dev/null 2>&1; then
    apt-get install -y -qq curl ca-certificates >/dev/null \
        || die "curl lässt sich nicht installieren.\n  Debug: pct enter <CT> && apt-get install curl"
fi
command -v curl >/dev/null 2>&1 || die "curl fehlt nach apt-get install."
ok "curl vorhanden"

echo ">>> DNS festschreiben (DHCP-DNS des Netzes ist unzuverlässig) ..."
# Der Host hat DNS geprüft (verify_ct_dns) und nötigenfalls Fallbacks gesetzt.
# Die übernommenen Nameserver bleiben nun fix: die DHCP-Lease darf resolv.conf
# bei Erneuerung nicht mehr überschreiben (Grube: DNS ging erst NACH Boot kaputt).
mkdir -p /etc/dhcp/dhclient-enter-hooks.d
printf '# TubeHaus: resolv.conf nicht von DHCP überschreiben lassen\n# (DNS im LAN geändert? diese Datei entfernen und resolv.conf anpassen)\nmake_resolv_conf() { :; }\n' \
    > /etc/dhcp/dhclient-enter-hooks.d/no-dns
chmod 0644 /etc/resolv.conf /etc/hosts /etc/hostname 2>/dev/null || true

echo ">>> Basis-Pakete installieren ..."
pkgs=(curl ca-certificates openssl python3)
if [[ "$WITH_CONTROL" == "1" ]]; then
    pkgs+=(nginx)
fi
apt-get install -y -qq "${pkgs[@]}" >/dev/null \
    || die "Basis-Pakete lassen sich nicht installieren.\n  Debug: pct enter <CT> && apt-get install ${pkgs[*]}"
ok "Basis-Pakete vorhanden"

echo ">>> Docker installieren / prüfen ..."
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
    echo "    lade get.docker.com ..."
    curl -fsSL --retry 3 --retry-delay 2 -o /tmp/get-docker.sh https://get.docker.com \
        || die "get.docker.com nicht ladbar.\n  Debug: pct enter <CT> && curl -fsSL https://get.docker.com | head"
    sh /tmp/get-docker.sh || die "Docker-Installation (get.docker.com) fehlgeschlagen.\n  Debug: pct enter <CT> && sh -x /tmp/get-docker.sh"
else
    echo "    Docker bereits vorhanden: $(docker --version 2>/dev/null || echo unbekannt)"
fi
command -v docker >/dev/null 2>&1 || die "docker fehlt nach der Installation (PATH: $PATH).\n  Debug: pct enter <CT> && ls -l /usr/bin/docker"
docker compose version >/dev/null 2>&1 || die "docker compose (v2-Plugin) fehlt – get.docker.com hätte es installieren müssen.\n  Debug: ls /usr/libexec/docker/cli-plugins/"
systemctl enable docker >/dev/null 2>&1 || true
if ! docker info >/dev/null 2>&1; then
    systemctl start docker
    for _ in $(seq 1 30); do
        if docker info >/dev/null 2>&1; then break; fi
        sleep 1
    done
    docker info >/dev/null 2>&1 || die "Docker-Daemon startet nicht.\n  Debug: journalctl -u docker -e"
fi
ok "Docker bereit: $(docker --version 2>/dev/null | head -1)"

echo ">>> Stack-Dateien aus dem Repository laden (${ARCHIVE_URL}) ..."
# GitHub-first: Compose, Units, Skripte, Dashboard und Status-API kommen als
# Archiv aus diesem Repo (gleicher Ref wie der Installer).
SRC="$(mktemp -d /tmp/tubehaus-src.XXXXXX)"
fetch() { # URL OUTFILE – mit Retry
    curl -fsSL --proto-redir =https --retry 3 --retry-delay 2 -o "$2" "$1"
}
fetch "$ARCHIVE_URL" "$SRC/repo.tar.gz" \
    || die "Repository-Archiv nicht ladbar (${ARCHIVE_URL}).\n  Debug: pct enter <CT> && curl -fsSL --proto-redir =https --retry 3 -o /tmp/repo.tar.gz ${ARCHIVE_URL}\n  Prüfen: existiert das Repo/der Ref? DNS im Container? (getent hosts github.com)"
tar -xzf "$SRC/repo.tar.gz" -C "$SRC" --strip-components=1 \
    || die "Repository-Archiv lässt sich nicht entpacken.\n  Debug: ls -l $SRC/repo.tar.gz"
for f in deploy/docker-compose.yml deploy/stack-run.sh deploy/sync-url.sh deploy/tubehaus.service; do
    if [[ ! -f "$SRC/$f" ]]; then
        die "Repository-Archiv unvollständig: $f fehlt."
    fi
done
if [[ "$WITH_CONTROL" == "1" ]]; then
    for f in deploy/tubehaus-control.service deploy/nginx-control.conf \
             control/tubehaus_control.py dashboard/dist/index.html; do
        if [[ ! -f "$SRC/$f" ]]; then
            die "Repository-Archiv unvollständig: $f fehlt."
        fi
    done
fi
ok "Stack-Dateien geladen"

echo ">>> Stack-Dateien installieren (${APP_DIR}) ..."
install -d -m 0755 "$APP_DIR" "$CONF_DIR"
install -o root -g root -m 0644 "$SRC/deploy/docker-compose.yml" "$COMPOSE_FILE"
install -o root -g root -m 0755 "$SRC/deploy/stack-run.sh" "$SRC/deploy/sync-url.sh" "$APP_DIR/"
install -o root -g root -m 0644 "$SRC/deploy/tubehaus.service" /etc/systemd/system/tubehaus.service

# ── .env erzeugen (idempotent) ────────────────────────────────────────────
# dotenv_set: KEY VALUE – ersetzt vorhandene Zeile oder hängt an (idempotent).
touch "$APP_DIR/.env"
chmod 600 "$APP_DIR/.env"
if [[ -s "$APP_DIR/.env" && -n "$(tail -c 1 "$APP_DIR/.env")" ]]; then
    printf '\n' >> "$APP_DIR/.env"   # Datei ohne Zeilenende -> sonst klebt der nächste Eintrag dran
fi
ENV_FILE="${APP_DIR}/.env"
dotenv_set() {
    local key="$1" value="$2" found=0 line
    local tmp="${ENV_FILE}.tmp.$$"
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            "$key"=*) printf '%s=%s\n' "$key" "$value"; found=1 ;;
            *)         printf '%s\n' "$line" ;;
        esac
    done < "$ENV_FILE" > "$tmp"
    if [[ "$found" -eq 0 ]]; then
        printf '%s=%s\n' "$key" "$value" >> "$tmp"
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$ENV_FILE"
}
dotenv_set_if_missing() { # KEY VALUE
    if ! grep -q "^$1=" "$ENV_FILE"; then
        printf '%s=%s\n' "$1" "$2" >> "$ENV_FILE"
    fi
}

echo ">>> .env schreiben (keine Secrets nötig – TubeHaus richtet sich im Browser ein) ..."
dotenv_set TUBEHAUS_IMAGE_TAG "${IMAGE_TAG}"
dotenv_set BGUTIL_IMAGE_TAG "${BGUTIL_IMAGE_TAG}"
dotenv_set TUBEHAUS_PORT "${UI_PORT}"
dotenv_set TUBEHAUS_BIND "0.0.0.0"
# Platzhalter bis sync-url.sh die echte CT-IP einsetzt (läuft vor jedem Start).
dotenv_set_if_missing TUBEHAUS_URL "http://127.0.0.1:${UI_PORT}"
if [[ -n "$YT_PROXY" ]]; then
    dotenv_set TUBEHAUS_PROXY "${YT_PROXY}"
    echo "    TUBEHAUS_PROXY gesetzt (YouTube über ${YT_PROXY})"
fi
if [[ -n "$SUB_LANG" ]]; then
    dotenv_set TUBEHAUS_SUB_LANG "${SUB_LANG}"
    echo "    TUBEHAUS_SUB_LANG=${SUB_LANG}"
fi
chmod 600 "$APP_DIR/.env"

# Feste öffentliche Adresse (Installer-Flag --url); bei --update ohne --url bleibt,
# was bisher galt.
if [[ "$URL_MODE" == "set" ]]; then
    printf 'TUBEHAUS_URL_FIXED=%s\n' "$URL_FIXED" > "$CONF_DIR/url.conf"
    if [[ -n "$URL_FIXED" ]]; then
        echo "    feste URL: ${URL_FIXED}"
    else
        echo "    URL-Modus: http://<CT-IP>:${UI_PORT} (bei jedem Boot neu ermittelt)"
    fi
fi
printf 'TH_PORT=%s\nTH_APP_DIR=%s\nTH_INSTALLER_VERSION=%s\n' "${UI_PORT}" "${APP_DIR}" "${INSTALLER_VERSION}" \
    > "$CONF_DIR/control.env"

echo ">>> Adresse synchronisieren und Compose-Konfiguration prüfen ..."
"${APP_DIR}/sync-url.sh"
docker compose -f "$COMPOSE_FILE" config -q \
    || die "docker compose config meldet Fehler (Compose-Datei/.env prüfen).\n  Debug: cd $APP_DIR && docker compose config"

echo ">>> Docker-Images ziehen (tubehaus-web, tubehaus, bgutil; Pin ${IMAGE_TAG}) ..."
pull_ok=0
for attempt in 1 2 3; do
    if docker compose -f "$COMPOSE_FILE" pull; then
        pull_ok=1
        break
    fi
    echo "    Pull-Versuch ${attempt}/3 fehlgeschlagen – warte 10 s und retry ..."
    sleep 10
done
if [[ "$pull_ok" -ne 1 ]]; then
    die "docker compose pull nach 3 Versuchen fehlgeschlagen.\n  Debug: cd $APP_DIR && docker compose pull\n  (Exit 137 = OOM/externer Kill: CT-RAM erhöhen, z. B. --memory 6144)"
fi
ok "Images gepullt"

if [[ "$WITH_CONTROL" == "1" ]]; then
    echo ">>> Dashboard „TubeHaus Control“ installieren (nginx + Status-API) ..."
    if ! id -u tubehaus-control >/dev/null 2>&1; then
        useradd --system --home-dir /var/lib/tubehaus-control --shell /usr/sbin/nologin tubehaus-control
    fi
    # Gruppe docker = darf docker ps/inspect/logs/exec; ohne sudo.
    usermod -aG docker tubehaus-control
    install -d -m 0755 /opt/tubehaus-control
    install -o root -g root -m 0755 "$SRC/control/tubehaus_control.py" /opt/tubehaus-control/
    # Dashboard (statischer React/Vite-Build) – atomarer Wechsel
    rm -rf /var/www/tubehaus-control.new
    cp -r "$SRC/dashboard/dist" /var/www/tubehaus-control.new
    if [[ -d /var/www/tubehaus-control ]]; then
        rm -rf /var/www/tubehaus-control.old
        mv /var/www/tubehaus-control /var/www/tubehaus-control.old
    fi
    mv /var/www/tubehaus-control.new /var/www/tubehaus-control
    rm -rf /var/www/tubehaus-control.old
    chmod -R a+rX /var/www/tubehaus-control
    sed "s/__CONTROL_PORT__/${CONTROL_PORT}/" "$SRC/deploy/nginx-control.conf" \
        > /etc/nginx/sites-available/tubehaus-control
    ln -sfn /etc/nginx/sites-available/tubehaus-control /etc/nginx/sites-enabled/tubehaus-control
    # Debian-Default-Seite weg: sonst antwortet Port 80 mit der nginx-Welcome-Seite
    rm -f /etc/nginx/sites-enabled/default
    install -o root -g root -m 0644 "$SRC/deploy/tubehaus-control.service" /etc/systemd/system/tubehaus-control.service
    nginx -t || die "nginx-Konfiguration ungültig.\n  Debug: nginx -t && cat /etc/nginx/sites-available/tubehaus-control"
    ok "Dashboard installiert"
fi

echo ">>> systemd-Units aktivieren und Stack starten ..."
systemctl daemon-reload
systemctl enable tubehaus >/dev/null 2>&1 || true
# restart statt start: bei --update soll die geänderte Compose-Datei/.env greifen.
# Die Unit (Type=simple) zieht den Stack hoch und wartet auf Bereitschaft.
systemctl restart tubehaus \
    || die "Service tubehaus startet nicht.\n  Debug: systemctl status tubehaus; journalctl -u tubehaus -e -n 50"
if [[ "$WITH_CONTROL" == "1" ]]; then
    systemctl enable nginx tubehaus-control >/dev/null 2>&1 || true
    systemctl restart tubehaus-control || die "Service tubehaus-control startet nicht.\n  Debug: journalctl -u tubehaus-control -e -n 30"
    systemctl reload-or-restart nginx || die "nginx startet nicht.\n  Debug: journalctl -u nginx -e -n 30; nginx -t"
fi

# ── Warten auf Bereitschaft ────────────────────────────────────────────────
# Caddy liefert "/" NUR als index.html aus, wenn der Request wie ein Browser
# `Accept: text/html` schickt (siehe Upstream-Caddyfile @page-Matcher). Ohne
# Header fällt "/" an den API-Proxy und antwortet nicht mit 2xx – der Stack ist
# dabei längst gesund. Darum prüfen wir mit Browser-Header.
wait_http() { # URL VERSUCHE PAUSE_S – 2xx/3xx nötig (zählt Versuche statt Uhrzeit)
    local url="$1" tries="$2" pause="$3" i="" code
    for (( i=0; i<tries; i++ )); do
        code=$(curl -s -o /dev/null --max-time 4 -L -w '%{http_code}' \
               -H "$ACCEPT_HTML" -A "$BROWSER_UA" "$url" || true)
        if [[ "$code" =~ ^[23][0-9][0-9]$ ]]; then
            return 0
        fi
        sleep "$pause"
    done
    return 1
}

echo ">>> Warte auf TubeHaus (http://127.0.0.1:${UI_PORT}/) ..."
# 80 × 3 s = rund 4 Minuten: der Server startet in Sekunden, nach einem
# Reboot mit langsamer Platte darf es länger dauern.
if ! wait_http "http://127.0.0.1:${UI_PORT}/api/p/health" 80 3; then
    die "TubeHaus-Server antwortet nicht (Health-Check nach rund 240 s fehlgeschlagen).\n  Debug: docker compose -f $COMPOSE_FILE ps -a && docker compose -f $COMPOSE_FILE logs --tail 60 tubehaus"
fi
if ! curl -fsS --max-time 5 "http://127.0.0.1:${UI_PORT}/api/p/health" 2>/dev/null | grep -q '"ok": *true'; then
    die "Health-Endpunkt liefert kein ok=true.\n  Debug: curl -s http://127.0.0.1:${UI_PORT}/api/p/health"
fi
if ! wait_http "http://127.0.0.1:${UI_PORT}/" 20 3; then
    die "TubeHaus-Web-UI antwortet nicht auf / (auch mit Browser-Accept-Header).\n  Debug: curl -sI -H 'Accept: text/html' http://127.0.0.1:${UI_PORT}/ && docker compose -f $COMPOSE_FILE logs --tail 40 web"
fi
ok "TubeHaus antwortet (Health + Web-UI auf Port ${UI_PORT})"
if [[ "$WITH_CONTROL" == "1" ]]; then
    if ! wait_http "http://127.0.0.1:${CONTROL_PORT}/api/health" 20 3; then
        die "Dashboard-API antwortet nicht (Port ${CONTROL_PORT}).\n  Debug: curl -s http://127.0.0.1:${CONTROL_PORT}/api/health; journalctl -u tubehaus-control -n 30; journalctl -u nginx -n 20"
    fi
    ok "Dashboard „TubeHaus Control“ antwortet (Port ${CONTROL_PORT})"
fi

echo ">>> Aufräumen ..."
rm -rf "$SRC" /tmp/get-docker.sh

echo ">>> Setup abgeschlossen."
INNEREOF
}

run_inner_setup() {
    local ct_id="$1" update_mode="0"
    header "⚙️  Richte TubeHaus im Container $ct_id ein"
    if $UPDATE; then
        update_mode="1"
    fi
    write_inner_script
    pct push "$ct_id" "$TMP_DIR/setup-inner.sh" /root/setup-inner.sh
    # Variablen via env in den Container (kein Expansion-Heredoc → keine
    # Escaping-Gruben). set -o pipefail: ein Crash im Inner-Script darf nicht
    # durch `tee` maskiert werden.
    pct exec "$ct_id" -- env \
        APP_DIR="$APP_DIR" CONF_DIR="$CONF_DIR" \
        IMAGE_TAG="$IMAGE_TAG" BGUTIL_IMAGE_TAG="$BGUTIL_IMAGE_TAG" \
        UI_PORT="$UI_PORT" CONTROL_PORT="$CONTROL_PORT" WITH_CONTROL="$WITH_CONTROL" \
        URL_MODE="$URL_MODE" URL_FIXED="$URL_FIXED" \
        YT_PROXY="$YT_PROXY" SUB_LANG="$SUB_LANG" \
        ARCHIVE_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/archive/${REPO_REF}.tar.gz" \
        INSTALLER_VERSION="$INSTALLER_VERSION" UPDATE_MODE="$update_mode" \
        bash -c 'set -o pipefail; bash /root/setup-inner.sh 2>&1 | tee /var/log/tubehaus-setup.log'
}

# ── Setup-Code (Ersteinrichtung) ───────────────────────────────────────────
needs_setup() {
    # true, solange der Server noch nicht eingerichtet ist (Health: "setup": true)
    pct exec "$1" -- curl -fsS --max-time 5 "http://127.0.0.1:${UI_PORT}/api/p/health" 2>/dev/null \
        | grep -q '"setup": *true'
}

get_setup_code() {
    # Der 6-stellige Code steht im Datenvolume des Servers
    # (/data/setup-code.txt) und im Log des tubehaus-Containers.
    local ct_id="$1" code=""
    # shellcheck disable=SC2016  # Absicht: die Container-Shell soll expandieren
    code=$(pct exec "$ct_id" -- sh -c '
        cid=$(docker ps -q --filter label=com.docker.compose.project=tubehaus --filter label=com.docker.compose.service=tubehaus 2>/dev/null | head -n1)
        [ -n "$cid" ] && docker exec "$cid" cat /data/setup-code.txt 2>/dev/null
    ' 2>/dev/null | tr -d '[:space:]' || true)
    if [[ "$code" =~ ^[0-9]{6}$ ]]; then
        echo "$code"
    fi
    return 0
}

print_setup_hint() {
    # Zeigt den Einrichtungs-Code, solange der Server noch nicht eingerichtet ist.
    local ct_id="$1" ct_ip="$2" code=""
    if needs_setup "$ct_id"; then
        code=$(get_setup_code "$ct_id")
        echo ""
        echo -e "  ${YELLOW}${BOLD}🔑 Ersteinrichtung nötig${NC}"
        if [[ -n "$code" ]]; then
            echo -e "  ${YELLOW}   Setup-Code:  ${BOLD}${code}${NC}"
        else
            echo -e "  ${YELLOW}   Setup-Code:  siehe  pct exec ${ct_id} -- docker compose -f ${APP_DIR}/docker-compose.yml logs tubehaus | grep 'setup code'${NC}"
        fi
        echo "   Der erste Aufruf von http://${ct_ip}:${UI_PORT} fragt, wie der Server genutzt"
        echo "   wird (nur ich / Familie mit Konten / öffentlich / ohne Anmeldung) und verlangt"
        echo "   diesen Code. Erst danach ist TubeHaus nutzbar. Den Code nachlesen:"
        if [[ "$WITH_CONTROL" -eq 1 ]]; then
            echo "   Dashboard http://${ct_ip}:${CONTROL_PORT} oder ${ONE_LINER} --status"
        else
            echo "   ${ONE_LINER} --status"
        fi
    fi
}

# ── Verifikation ───────────────────────────────────────────────────────────
verify_installation() {
    local ct_id="$1" tries=0 code=""

    header "✅ Verifikation"

    # systemd-Service aktiv?
    while true; do
        if pct exec "$ct_id" -- systemctl is-active --quiet tubehaus 2>/dev/null; then
            ok "Service tubehaus läuft (systemctl is-active)"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            die "Service tubehaus läuft nicht.\n  Debug: pct exec $ct_id -- journalctl -u tubehaus -e && pct exec $ct_id -- systemctl status tubehaus"
        fi
        sleep 1
    done

    # Web-UI + Health im CT? (Grube: curl -w gibt bei Verbindungsfehler bereits
    # 000 aus – NIE zusätzlich || echo 000 anhängen, sonst falsch-positiv.
    # Accept: text/html ist Pflicht, sonst liefert Caddy für "/" kein index.html.)
    tries=0
    code="000"
    while true; do
        code=$(pct exec "$ct_id" -- curl -s -o /dev/null --max-time 4 -L -w '%{http_code}' \
               -H "$ACCEPT_HTML" -A "$BROWSER_UA" \
               "http://127.0.0.1:${UI_PORT}/" || true)
        if [[ "$code" =~ ^[2][0-9][0-9]$ ]]; then
            ok "Web-UI antwortet im Container (HTTP ${code} auf Port ${UI_PORT})"
            break
        fi
        tries=$((tries + 1))
        if [[ $tries -ge 30 ]]; then
            die "Web-UI antwortet nicht (letzter HTTP-Code: ${code:-unbekannt}).\n  Debug: pct exec $ct_id -- docker compose -f ${APP_DIR}/docker-compose.yml logs --tail 50 web"
        fi
        sleep 2
    done
    if pct exec "$ct_id" -- curl -fsS --max-time 5 "http://127.0.0.1:${UI_PORT}/api/p/health" 2>/dev/null \
            | grep -q '"ok": *true'; then
        ok "Health-Endpunkt meldet ok=true"
    else
        die "Health-Endpunkt liefert kein ok=true.\n  Debug: pct exec $ct_id -- curl -s http://127.0.0.1:${UI_PORT}/api/p/health"
    fi
    if [[ "$WITH_CONTROL" -eq 1 ]]; then
        if pct exec "$ct_id" -- systemctl is-active --quiet tubehaus-control 2>/dev/null; then
            ok "Service tubehaus-control läuft (systemctl is-active)"
        else
            die "Service tubehaus-control läuft nicht.\n  Debug: pct exec $ct_id -- journalctl -u tubehaus-control -e"
        fi
    fi

    # Erreichbarkeit vom PROXMOX-HOST aus (die Nutzer-URL läuft über die CT-IP;
    # im CT-Loopback kann alles OK sein, während eine Firewall draußen blockt).
    local ct_ip="" host_code=""
    ct_ip=$(get_ct_ip "$ct_id")
    if [[ -n "$ct_ip" ]]; then
        host_code=$(curl -s -o /dev/null -L -w '%{http_code}' --max-time 5 \
                    "http://${ct_ip}:${UI_PORT}/api/p/health" || true)
        if [[ "$host_code" == "200" ]]; then
            ok "Vom Host erreichbar: http://${ct_ip}:${UI_PORT} (HTTP ${host_code})"
        else
            warn "Im CT OK, aber vom Proxmox-Host nicht erreichbar (HTTP ${host_code:-000} über http://${ct_ip}:${UI_PORT})."
            info "Prüfe CT-Firewall (pct config $ct_id | grep -E 'net0|firewall') und Bridge-Setup."
        fi
    fi
}

# ── Zusammenfassung ────────────────────────────────────────────────────────
print_summary() {
    local ct_id="$1"
    header "🏠  TubeHaus ist bereit!"

    local ct_ip=""
    ct_ip=$(get_ct_ip "$ct_id")
    if [[ -z "$ct_ip" ]]; then
        ct_ip="<IP-ADRESSE>"
    fi

    echo ""
    # Öffentliche Adresse: eine feste --url (url.conf im Container) gewinnt,
    # sonst die CT-IP. So zeigt die Zusammenfassung exakt das, was TubeHaus
    # als TUBEHAUS_URL benutzt (Thumbnails/Manifeste hängen daran).
    local pub_url=""
    pub_url=$(pct exec "$ct_id" -- sed -n 's/^TUBEHAUS_URL_FIXED=//p' /etc/tubehaus/url.conf 2>/dev/null | head -1 || true)
    if [[ -z "$pub_url" ]]; then
        pub_url="http://${ct_ip}:${UI_PORT}"
    fi
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}  🌐 TubeHaus:     ${pub_url}${NC}"
    if [[ -n "$ct_ip" && "$pub_url" != *"$ct_ip"* ]]; then
        echo -e "  ${GREEN}  🖧  Im LAN:       http://${ct_ip}:${UI_PORT}${NC}"
    fi
    if [[ "$WITH_CONTROL" -eq 1 ]]; then
        echo -e "  ${GREEN}  📊 Control:      http://${ct_ip}:${CONTROL_PORT}${NC}"
    fi
    echo -e "  ${GREEN}  🐚 Terminal:      pct enter ${ct_id}${NC}"
    if [[ -n "${CT_PASSWORD:-}" ]]; then
        echo -e "  ${GREEN}  🔑 Root-PW:       ${CT_PASSWORD}${NC}"
    fi
    echo -e "  ${GREEN}  🔧 Installer:     v${INSTALLER_VERSION} (Upstream ${UPSTREAM_OWNER}/${UPSTREAM_REPO}, Image ${IMAGE_TAG})${NC}"
    # YouTube-Ausgang aus der .env lesen (stimmt auch nach --update ohne --proxy)
    local proxy=""
    proxy=$(get_env_value "$ct_id" TUBEHAUS_PROXY)
    if [[ -n "$proxy" ]]; then
        echo -e "  ${GREEN}  📦 YouTube-Ausgang: Proxy ${proxy}${NC}"
    else
        echo -e "  ${GREEN}  📦 YouTube-Ausgang: direkt (ohne WARP)${NC}"
    fi
    echo -e "  ${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"

    print_setup_hint "$ct_id" "$ct_ip"

    echo ""
    echo -e "  ${CYAN}Erste Schritte:${NC}"
    echo "  1. http://${ct_ip}:${UI_PORT} öffnen – der erste Aufruf fragt nach dem Setup-Code"
    echo "     (siehe oben) und danach, wer die Bibliothek teilt (nur ich, Familie mit"
    echo "     Konten, öffentlich, ohne Anmeldung)."
    echo "  2. Abos und Verlauf mitbringen: Einstellungen → Meine Daten (Google Takeout,"
    echo "     Invidious, NewPipe, FreeTube, OPML)."
    echo "  3. TV, Handy, Desktop: Adresse im Browser öffnen oder zum Startbildschirm"
    echo "     hinzufügen; die TubeHaus-Apps (Android, Windows, macOS, Linux, iPad) verbinden"
    echo "     sich unter Einstellungen → TubeHaus-Server mit diesem Server."
    if [[ "$WITH_CONTROL" -eq 1 ]]; then
        echo "  4. Status, Setup-Code und Protokoll: http://${ct_ip}:${CONTROL_PORT}"
    fi
    echo ""
    echo -e "  ${CYAN}Nützliche Befehle (exakt kopierbar):${NC}"
    echo "  Status:      ${ONE_LINER} --status"
    echo "  Update:      ${ONE_LINER} --update"
    echo "  Deinstall:   ${ONE_LINER} --uninstall"
    echo "  Stack-Logs:  pct exec ${ct_id} -- docker compose -f ${APP_DIR}/docker-compose.yml logs -f"
    echo ""
    warn "Die Bibliothek (Abos, Verlauf, Playlists, Offline-Speicher) liegt im"
    warn "Docker-Volume tubehaus_tubehaus-data im CT – --update erhält sie,"
    warn "--uninstall löscht sie. Für Backups: pct backup / vzdump."
    if ct_uses_dhcp "$ct_id"; then
        warn "CT hat DHCP – TUBEHAUS_URL wird bei jedem Boot auf die aktuelle IP gesetzt;"
        warn "empfohlen: DHCP-Reservierung im Router (oder --ip), damit die URL stabil bleibt."
    fi
    if [[ "$WITH_CONTROL" -eq 1 ]]; then
        warn "Das Dashboard ist schreibgeschützt und ohne Login – nur fürs LAN,"
        warn "nicht ins Internet stellen. TubeHaus selbst schützt die Einrichtung"
        warn "über den Setup-Code und danach über den in der Web-UI gewählten Modus."
    fi
}

# ── Install ────────────────────────────────────────────────────────────────
do_install() {
    header "🏠 Installiere TubeHaus (LXC)"
    info "Installer-Version: v${INSTALLER_VERSION}"

    if [[ $EUID -ne 0 ]]; then
        die "Bitte als root ausführen (auf dem Proxmox-Host)."
    fi
    if ! command -v pct >/dev/null 2>&1; then
        die "pct nicht gefunden – das Script muss auf einem Proxmox-VE-Host laufen."
    fi

    # Bereits vorhanden?
    local existing
    existing=$(find_ct_id_by_hostname)
    if [[ -n "$existing" ]]; then
        if $FORCE_RECREATE; then
            if ! $ASSUME_YES; then
                local answer=""
                warn "Container $existing ($CT_HOSTNAME) wird mit ALLEN Daten gelöscht."
                if ! read -r -t 60 -p "Wirklich neu aufsetzen? (ja/NEIN): " answer; then
                    die "Keine Bestätigung erhalten – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --force --yes"
                fi
                if [[ "$answer" != "ja" ]]; then
                    die "Abgebrochen – nichts gelöscht."
                fi
            fi
            warn "--force: stoppe und lösche Container $existing."
            pct stop "$existing" || true
            pct destroy "$existing" --purge
        else
            die "Container $existing ($CT_HOSTNAME) existiert bereits.\n  Update:  ${ONE_LINER} --update\n  Neu aufsetzen:  ${ONE_LINER} --force"
        fi
    fi
    if [[ -n "$CT_ID" ]]; then
        if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
            die "Die ID $CT_ID ist bereits vergeben.\n  Frei lassen (nächste freie ID) oder eine andere --id wählen."
        fi
    fi

    # Debian-Template sicherstellen (13 bevorzugt; Arch-Filter gegen Fremd-Arch!).
    header "🧱 Container-Template"
    local arch template="" t_arch tmpl_storage
    arch=$(host_arch)
    if [[ -z "$arch" ]]; then
        die "Host-Architektur $(uname -m) wird nicht unterstützt (amd64/arm64 erwartet)."
    fi
    info "Host-Architektur: $(uname -m) → Template-Suffix '${arch}'"
    tmpl_storage=$(find_template_storage)
    template=$(pveam list "$tmpl_storage" 2>/dev/null | pick_template "$arch")
    if [[ -z "$template" ]]; then
        info "Kein passendes Debian-12/13-Template (${arch}) auf '${tmpl_storage}' vorhanden – lade es herunter ..."
        pveam update
        template=$(pveam available --section system 2>/dev/null | pick_template "$arch")
        if [[ -z "$template" ]]; then
            die "Kein debian-12/13-standard-Template für ${arch} gefunden (pveam available leer?)."
        fi
        pveam download "$tmpl_storage" "$template"
    fi
    ok "Template: $tmpl_storage:$template"

    # Gegenprobe: geladenes Template muss zur Host-Architektur passen.
    t_arch="${template%.tar*}"      # debian-13-standard_13.6-1_amd64
    t_arch="${t_arch##*_}"          # amd64
    if [[ "$t_arch" != "$arch" ]]; then
        die "Template '${template}' passt nicht zur Host-Architektur ($(uname -m) → ${arch}).\n  Bitte ein ${arch}-Template bereitstellen: pveam available --section system | grep ${arch}"
    fi

    # Storage: automatisch (Thin-Pool vor dir) oder --storage
    header "💾 Storage"
    if [[ -z "$CT_STORAGE" ]]; then
        CT_STORAGE=$(detect_storage)
        if [[ -z "$CT_STORAGE" ]]; then
            die "Kein Storage für Container (rootdir) gefunden.\n  Übersicht: pvesm status   – dann: ${ONE_LINER} --storage NAME"
        fi
        info "Automatisch gewählt: ${CT_STORAGE} (Typ $(storage_type "$CT_STORAGE"))"
    fi
    if [[ "$(storage_type "$CT_STORAGE")" == "dir" ]]; then
        warn "Storage '${CT_STORAGE}' ist ein dir-Storage (liegt auf dem Dateisystem des Hosts,"
        warn "meist der Host-Root-Platte). Kein Thin-Pool (local-lvm/ZFS) gefunden –"
        warn "bei Bedarf: ${ONE_LINER} --storage local-lvm"
    fi
    if ! pvesm status 2>/dev/null | awk -v s="$CT_STORAGE" '$1==s {f=1} END {exit f ? 0 : 1}'; then
        die "Storage '$CT_STORAGE' existiert nicht auf diesem Host.\n  Übersicht: pvesm status"
    fi
    local free_mb
    free_mb=$(storage_free_mb "$CT_STORAGE")
    if [[ "$free_mb" -gt 0 && "$free_mb" -lt $(( CT_ROOTFS * 1024 )) ]]; then
        warn "Storage '${CT_STORAGE}' hat nur ~${free_mb} MB frei – ${CT_ROOTFS} GB angefragt."
    fi
    ok "Container-Disk: ${CT_STORAGE}, ${CT_ROOTFS} GB"

    # ID & Passwort
    if [[ -z "$CT_ID" ]]; then
        CT_ID=$(find_free_id)
        info "Nächste freie CT-ID: $CT_ID"
    fi
    if [[ -z "$CT_PASSWORD" ]]; then
        CT_PASSWORD=$(openssl rand -base64 12 2>/dev/null || true)
        if [[ -z "$CT_PASSWORD" ]]; then
            CT_PASSWORD="tubehaus-$(date +%s)"
        fi
    fi

    # Container anlegen
    header "🚀 Erzeuge Container $CT_ID ($CT_HOSTNAME)"
    local net0="name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP}"
    if [[ -n "$CT_GATEWAY" ]]; then
        net0+=",gateway=${CT_GATEWAY}"
    fi
    net0+=",firewall=0"
    local ssh_keys_args=()
    if [[ -n "$CT_SSHKEY" ]]; then
        if [[ "$CT_SSHKEY" == http://* || "$CT_SSHKEY" == https://* ]]; then
            info "Lade SSH-Public-Key herunter ..."
            if command -v curl >/dev/null 2>&1; then
                curl -fsSL --retry 3 -o "$TMP_DIR/sshkey.pub" "$CT_SSHKEY" \
                    || die "SSH-Key-URL nicht ladbar: $CT_SSHKEY"
            elif command -v wget >/dev/null 2>&1; then
                wget -q --tries=3 -O "$TMP_DIR/sshkey.pub" "$CT_SSHKEY" \
                    || die "SSH-Key-URL nicht ladbar: $CT_SSHKEY"
            else
                die "Weder curl noch wget vorhanden – SSH-Key-URL nicht ladbar.\n  curl/wget installieren oder --sshkey mit einer lokalen Datei nutzen."
            fi
        elif [[ -f "$CT_SSHKEY" ]]; then
            cp "$CT_SSHKEY" "$TMP_DIR/sshkey.pub"
        else
            die "SSH-Key-Datei nicht gefunden: $CT_SSHKEY"
        fi
        if [[ ! -s "$TMP_DIR/sshkey.pub" ]]; then
            die "SSH-Key-Datei ist leer: $CT_SSHKEY"
        fi
        SSH_KEY_FILE="$TMP_DIR/sshkey.pub"
        ok "SSH-Public-Key wird in den Container installiert (ssh-key-Login als root)"
        ssh_keys_args=(--ssh-public-keys "$SSH_KEY_FILE")
    fi
    pct create "$CT_ID" "${tmpl_storage}:vztmpl/${template}" \
        --hostname "$CT_HOSTNAME" \
        --cores "$CT_CORES" \
        --memory "$CT_MEMORY" \
        --swap "$CT_SWAP" \
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
        --net0 "$net0" \
        --unprivileged 1 \
        --features nesting=1,keyctl=1 \
        --onboot 1 \
        --start 1 \
        --password "$CT_PASSWORD" \
        "${ssh_keys_args[@]}"
    verify_ct_started "$CT_ID"

    wait_for_ct_network "$CT_ID"
    verify_ct_dns "$CT_ID"

    run_inner_setup "$CT_ID"
    verify_installation "$CT_ID"
    print_summary "$CT_ID"
}

# ── Update ─────────────────────────────────────────────────────────────────
do_update() {
    header "🔄 Update TubeHaus (Image ${IMAGE_TAG} ziehen, .env + Daten bleiben erhalten)"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden.\n  Erst installieren:  ${ONE_LINER}\n  Oder per ID:  ${ONE_LINER} --update --id <CT-ID>"
    fi
    CT_ID="$ct_id"

    ensure_ct_running "$ct_id"
    verify_ct_dns "$ct_id"

    run_inner_setup "$ct_id"
    verify_installation "$ct_id"

    ok "Update abgeschlossen – Daten (Docker-Volume) blieben erhalten."
    print_summary "$ct_id"
}

# ── CT finden (Hostname oder --id) ─────────────────────────────────────────
resolve_ct_id() {
    # Gibt die CT-ID zurück; leer, wenn nichts gefunden. --id gewinnt.
    if [[ -n "$CT_ID" ]]; then
        if pct status "$CT_ID" &>/dev/null; then
            echo "$CT_ID"
        else
            warn "Kein Container mit ID $CT_ID gefunden."
        fi
        return 0
    fi
    find_ct_id_by_hostname
}

# ── Uninstall ──────────────────────────────────────────────────────────────
do_uninstall() {
    header "🗑️  Deinstalliere TubeHaus"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – nichts zu tun."
        return 0
    fi
    CT_ID="$ct_id"

    warn "Container $ct_id wird GESTOPPT und GELÖSCHT."
    warn "ALLE Daten gehen verloren: Abos, Verlauf, Playlists, Offline-Speicher (Docker-Volume)."
    if ! $ASSUME_YES; then
        local answer=""
        if ! read -r -t 60 -p "Wirklich löschen? (ja/NEIN): " answer; then
            die "Keine Bestätigung erhalten (nicht-interaktiv?) – nichts gelöscht.\n  Erzwingen:  ${ONE_LINER} --uninstall --yes"
        fi
        if [[ "$answer" != "ja" ]]; then
            info "Abgebrochen – nichts gelöscht."
            return 0
        fi
    fi
    pct stop "$ct_id" || true
    pct destroy "$ct_id" --purge
    ok "Container $ct_id entfernt."
}

# ── Status ─────────────────────────────────────────────────────────────────
do_status() {
    header "📊 Status TubeHaus"
    info "Installer-Version: v${INSTALLER_VERSION}"

    local ct_id
    ct_id=$(resolve_ct_id)
    if [[ -z "$ct_id" ]]; then
        warn "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
        info "Installieren:  ${ONE_LINER}"
        return 0
    fi
    CT_ID="$ct_id"

    pct list 2>/dev/null | awk -v id="$ct_id" '$1==id {print "Container:  " $1 " (" $2 ") – " $NF}'

    local state
    state=$(pct status "$ct_id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" != "running" ]]; then
        warn "Container $ct_id ist nicht gestartet (${state:-unbekannt}) – Service/Stack/Web-UI ohne Start nicht prüfbar."
        info "Starten:    pct start $ct_id"
        return 0
    fi

    if pct exec "$ct_id" -- systemctl is-active --quiet tubehaus 2>/dev/null; then
        ok "Service:    tubehaus läuft (systemctl is-active)"
    else
        err "Service:    tubehaus läuft NICHT"
        info "Logs:       pct exec $ct_id -- journalctl -u tubehaus -e"
    fi
    if pct exec "$ct_id" -- test -f /etc/systemd/system/tubehaus-control.service 2>/dev/null; then
        if pct exec "$ct_id" -- systemctl is-active --quiet tubehaus-control 2>/dev/null; then
            ok "Service:    tubehaus-control läuft (Dashboard-API)"
        else
            warn "Service:    tubehaus-control läuft NICHT"
            info "Logs:       pct exec $ct_id -- journalctl -u tubehaus-control -e"
        fi
        WITH_CONTROL=1
    else
        info "Control:    nicht installiert (--no-dashboard)"
        WITH_CONTROL=0
    fi

    # Stack-Zustand lockfrei (docker ps mit Compose-Label, kein compose-Lock)
    local ps_out=""
    ps_out=$(pct exec "$ct_id" -- docker ps -a --filter label=com.docker.compose.project=tubehaus \
             --format '{{.Label "com.docker.compose.service"}} {{.State}} {{.Status}}' 2>/dev/null || true)
    if [[ -n "$ps_out" ]]; then
        info "Stack:"
        while IFS= read -r line; do
            echo "    $line"
        done <<< "$ps_out"
        if grep -q 'exited\|dead\|restarting' <<< "$ps_out"; then
            warn "           Achtung: Container unten – Logs: pct exec $ct_id -- docker compose -f ${APP_DIR}/docker-compose.yml logs --tail 50"
        fi
    else
        warn "Stack:      kein Container des Stacks gefunden (noch nie gestartet?)"
    fi

    # Health des Servers (Version, Modus)
    local health_json="" ver=""
    health_json=$(pct exec "$ct_id" -- curl -fsS --max-time 5 "http://127.0.0.1:${UI_PORT}/api/p/health" 2>/dev/null || true)
    if [[ -n "$health_json" ]]; then
        ver=$(printf '%s' "$health_json" | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p')
        info "Server:     TubeHaus ${ver:-Version unbekannt} (Health ok)"
        case "$health_json" in
            *'"accounts": true'*)  info "Modus:      Konten erforderlich" ;;
            *'"public": true'*)    info "Modus:      öffentliche Instanz" ;;
            *)                     info "Modus:      ohne Anmeldung (eine geteilte Bibliothek)" ;;
        esac
    else
        warn "Server:     Health-Endpunkt antwortet nicht"
    fi
    local proxy=""
    proxy=$(get_env_value "$ct_id" TUBEHAUS_PROXY)
    if [[ -n "$proxy" ]]; then
        info "YouTube:    über Proxy ${proxy}"
    else
        info "YouTube:    direkter Anschluss (ohne WARP)"
    fi

    local ip code=""
    ip=$(get_ct_ip "$ct_id")
    if [[ -n "$ip" ]]; then
        # Accept: text/html – sonst liefert Caddy für "/" kein index.html (404)
        code=$(curl -s -o /dev/null -L -w '%{http_code}' --max-time 5 \
               -H "$ACCEPT_HTML" -A "$BROWSER_UA" "http://${ip}:${UI_PORT}/" || true)
        if [[ "$code" =~ ^[2][0-9][0-9]$ ]]; then
            ok "Web-UI:     http://${ip}:${UI_PORT}  (HTTP ${code})"
        else
            warn "Web-UI:     HTTP-Code ${code:-unbekannt} von http://${ip}:${UI_PORT}"
        fi
        code=$(curl -s -o /dev/null -L -w '%{http_code}' --max-time 5 "http://${ip}:${CONTROL_PORT}/api/health" || true)
        if [[ "$WITH_CONTROL" -eq 1 ]]; then
            if [[ "$code" =~ ^[2][0-9][0-9]$ ]]; then
                ok "Control:    http://${ip}:${CONTROL_PORT}  (HTTP ${code})"
            else
                warn "Control:    HTTP-Code ${code:-unbekannt} von http://${ip}:${CONTROL_PORT}"
            fi
        fi
    else
        warn "Container hat keine IP (läuft er?)."
    fi
    print_setup_hint "$ct_id" "${ip:-<IP-ADRESSE>}"
}

# ── Main ───────────────────────────────────────────────────────────────────
parse_args "$@"

TMP_DIR=$(mktemp -d)

if $UNINSTALL; then
    do_uninstall
elif $UPDATE; then
    do_update
elif $STATUS_CHECK; then
    do_status
else
    do_install
fi
