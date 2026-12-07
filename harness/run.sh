#!/usr/bin/env bash
# =============================================================================
#  🧪 TubeHaus-Proxmox – Mock-Harness
#  Testet install/tubehaus.sh End-to-End gegen eine gemockte Proxmox-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#   - pct/pvesh/pveam/pvesm/curl/apt-get/docker/systemctl/nginx/useradd/usermod
#     als Mocks (Fakebin), echte Binaries per Symlink (env -i gegen Profil-Grep)
#   - Inner-Script läuft ECHT (Pfade auf Mock-Root umgeschrieben, Docker &
#     systemctl gemockt) – inkl. Bootstrap (nacktes Debian: kein curl, kein
#     docker → apt "installiert" beides), GitHub-first-Archivdownload,
#     .env idempotent, Compose-Validierung, systemd-Units, Sync, Health-Warte.
#   - sync-url.sh/stack-run.sh laufen ECHT gegen das gemockte docker.
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/tubehaus.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

MK=$(mktemp -d /tmp/th-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then
        echo "(Behalten: $MK)"
    else
        rm -rf "$MK"
    fi
}
trap cleanup EXIT

HS="$MK/state"                 # Mock-Status (ct_list, Calls, Hebel)
HOSTBIN="$MK/bin-host"         # Mocks für das HOST-Script
INNERBIN="$MK/bin-inner"       # Mocks für pct-exec (im CT)
CASES="$MK/cases"
MOCKROOT="$MK/mockroot"        # Wurzel für umgeschriebene CT-Pfade
mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$CASES" "$MOCKROOT" "$MK/fixtures"

CT_IP="10.120.5.42"
echo "$CT_IP" > "$HS/ct_ip"
: > "$HS/ct_list"                       # Zeilen: "VMID Status Name" (Name = letztes Feld)
echo "x86_64" > "$HS/host_arch"          # Host-Architektur (uname-Mock)

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; N=0

pass() { PASSED=$((PASSED+1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED+1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

t()    { N=$((N+1)); CUR_NAME="$1"; CUR_DIR=$(mktemp -d "$CASES/case.$(printf %02d $N).XXXXXX"); KEEP_CASE="${HARNESS_CASE:-0}"; if [[ "$KEEP_CASE" != "0" && "$KEEP_CASE" != "$N" ]]; then SKIP_CASE=1; else SKIP_CASE=0; fi; }
# In übersprungenen Cases nur den State zurücksetzen (ohne Fixtures/Logs).
t_skip() { reset_state; }
assert_exit() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; fi
}
assert_out() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; fi
}
assert_out_re() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
    else fail "Ausgabe matcht NICHT: $1"; fi
}
assert_no_out() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht: $1"; fi
}
assert_file() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if [[ -f "$1" ]]; then pass "Datei: ${1#$MOCKROOT}"
    else fail "Datei fehlt: ${1#$MOCKROOT}"; fi
}
assert_no_file() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if [[ -f "$1" ]]; then fail "Datei existiert (sollte nicht): ${1#$MOCKROOT}"
    else pass "Datei fehlt (korrekt): ${1#$MOCKROOT}"; fi
}
assert_fcontains() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "${1#$MOCKROOT} enthält: $2"
    else fail "${1#$MOCKROOT} enthält NICHT: $2"; fi
}
assert_fregex() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "${1#$MOCKROOT} matcht: $2"
    else fail "${1#$MOCKROOT} matcht NICHT: $2"; fi
}
assert_no_fcontains() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "${1#$MOCKROOT} enthält (sollte nicht): $2"
    else pass "${1#$MOCKROOT} enthält nicht (korrekt): $2"; fi
}
assert_calls() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0 # COUNT needle im Host-Call-Log (pct/pvesh/pveam/pvesm/systemctl)
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
    else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_docker() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0 # COUNT needle im Docker-Call-Log (auch aus dem Inner)
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Docker-Calls ≥$want: $needle (ist $got)"
    else fail "Docker-Calls <$want: $needle (ist $got)"; fi
}
assert_no_docker() {
    [[ "${SKIP_CASE:-0}" == "1" ]] && return 0
    local needle="$1" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "keine Docker-Calls: $needle"
    else fail "Docker-Calls (sollten nicht): $needle ($got)"; fi
}

reset_state() { # frischer CT-Zustand für den nächsten Case
    : > "$HS/ct_list"; : > "$HS/calls.log"; : > "$HS/docker_calls.log"
    rm -f "$HS"/ct_*.status "$HS"/ct_*.create "$HS"/ct_*.hostname "$HS"/*_fail "$HS"/*_down \
          "$HS"/web_302 "$HS"/host_curl_fail "$HS"/no_ip "$HS"/no_hostname_ip "$HS"/exec_fail \
          "$HS"/create_spawn_fail "$HS"/stack_up "$HS"/setup_done "$HS"/health_down \
          "$HS"/docker_active "$HS"/tubehaus_active "$HS"/tubehaus-control_active "$HS"/nginx_active
    rm -f "$HS"/enabled_units "$HS"/getent_count
    # Persistente Fixture-Flags, die kein "*_fail"/"*_down"-Muster treffen:
    rm -f "$HS"/pveam_empty "$HS"/template_downloaded "$HS"/nextid "$HS"/pvesm_fail \
          "$HS"/no_thin "$HS"/arch_mismatch "$HS"/setup_code_missing \
          "$HS"/no_containers "$HS"/ps_empty "$HS"/events_die
    echo "ok" > "$HS/getent_mode"
    # shellcheck disable=SC2115  # MOCKROOT endet auf th-harness.*, nie auf "/"
    rm -rf "$MOCKROOT"/* "$MK/fixtures"/*
    mkdir -p "$MOCKROOT/etc/nginx/sites-available" "$MOCKROOT/etc/nginx/sites-enabled" \
             "$MOCKROOT/etc/systemd/system" "$MOCKROOT/var/log" "$MOCKROOT/var/www" "$MOCKROOT/root"
    # Repo-Archiv-Fixture: echter Dateibaum wie im GitHub-Archiv (top-level
    # Ordner + Dateien), damit tar --strip-components=1 ECHT läuft.
    mkdir -p "$MK/fixtures/repo-1.0.0/deploy" "$MK/fixtures/repo-1.0.0/control" "$MK/fixtures/repo-1.0.0/dashboard/dist/assets"
    cp "$ROOT/deploy/docker-compose.yml" "$ROOT/deploy/stack-run.sh" "$ROOT/deploy/sync-url.sh" \
       "$ROOT/deploy/tubehaus.service" "$ROOT/deploy/tubehaus-control.service" "$ROOT/deploy/nginx-control.conf" \
       "$MK/fixtures/repo-1.0.0/deploy/"
    cp "$ROOT/control/tubehaus_control.py" "$MK/fixtures/repo-1.0.0/control/"
    cp "$ROOT/dashboard/dist/index.html" "$MK/fixtures/repo-1.0.0/dashboard/dist/"
    cp "$ROOT"/dashboard/dist/assets/* "$MK/fixtures/repo-1.0.0/dashboard/dist/assets/"
    cp "$ROOT/dashboard/dist/favicon.svg" "$MK/fixtures/repo-1.0.0/dashboard/dist/"
    # --owner=0 --group=0: GitHub-Archive gehören uid 0; im User-Namespace
    # scheitert tar sonst am chown (uid 1000 unmapped).
    tar --owner=0 --group=0 -czf "$MK/fixtures/repo.tar.gz" -C "$MK/fixtures" repo-1.0.0
    # nacktes Debian: Weder curl noch docker in der Inner-Fakebin
    rm -f "$INNERBIN/curl" "$INNERBIN/docker"
}

# ── Mock-Umgebung bauen (env -i: Profil-Funktionen wie grep→ugrep meiden) ──
realbin() { # absoluten Pfad liefern – auch für Shell-Builtins (test, printf …):
    # `command -v` gibt dort nur den nackten Namen zurück, `type -P` kennt dash nicht.
    local p b="$1"
    p=$(env -i /bin/sh -c "command -v $b" 2>/dev/null || true)
    if [[ -z "$p" || "$p" != /* ]]; then
        for p in "/usr/bin/$b" "/bin/$b" "/usr/sbin/$b" "/sbin/$b"; do
            [[ -x "$p" ]] && break
            p=""
        done
    fi
    if [[ -z "$p" ]]; then
        echo "✘ real binary fehlt: $b" >&2; exit 1
    fi
    printf '%s\n' "$p"
}
link_real() { # echte Binaries per Symlink verfügbar halten
    local dest="$1"; shift
    local b
    for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
    seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
    stat id hostname tar sleep
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm \
    mkdir chmod dirname basename sort uniq printf ls touch readlink stat uname \
    tee openssl wc ln base64 tar sleep

# ══════════════════════════ Mock-Binaries ══════════════════════════════════
cat > "$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
# Kein echtes Warten: die Warte-Schleifen des Installers zählen Versuche.
exit 0
EOF

cat > "$MK/mock-uname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
arch=$(/bin/cat "$HS/host_arch" 2>/dev/null || echo "x86_64")
if [[ "${1:-}" == "-m" ]]; then echo "$arch"; else echo "Linux"; fi
exit 0
EOF

cat > "$MK/mock-id" <<'EOF'
#!/usr/bin/env bash
# Echte Root-Rechte kommen vom Runner (setpriv); id bleibt echt.
set -u
exec /usr/bin/id "$@"
EOF

cat > "$MK/mock-hostname" <<'EOF'
#!/usr/bin/env bash
# hostname-Mock: -I liefert die CT-IP (DHCP), sonst der Hostname.
# HARNESS_STATE ist optional (sync-url.sh/stack-run.sh rufen hostname ohne State).
set -u
HS="${HARNESS_STATE:-}"
if [[ "${1:-}" == "-I" ]]; then
    if [[ -n "$HS" && -f "$HS/no_hostname_ip" ]]; then exit 0; fi
    /bin/cat "${HS:+$HS/}ct_ip" 2>/dev/null || echo "10.120.5.42"
    exit 0
fi
echo "tubehaus"
exit 0
EOF

cat > "$MK/mock-getent" <<'EOF'
#!/usr/bin/env bash
# DNS-Mock: ok | fail | flaky (jeder 4. Aufruf failt) | fail_then_ok
set -u
HS="${HARNESS_STATE:?}"
mode="ok"
[[ -f "$HS/getent_mode" ]] && mode=$(/bin/sed -n 's/^getent_mode=//p' "$HS/getent_mode")
case "$mode" in
    ok) exit 0 ;;
    fail) exit 2 ;;
    flaky)
        n=$(cat "$HS/getent_count" 2>/dev/null || echo 0)
        n=$((n+1)); echo "$n" > "$HS/getent_count"
        if [[ $((n % 4)) -eq 0 ]]; then exit 2; fi
        exit 0 ;;
    fail_then_ok)
        n=$(cat "$HS/getent_count" 2>/dev/null || echo 0)
        n=$((n+1)); echo "$n" > "$HS/getent_count"
        [[ "$n" -le 9 ]] && exit 2
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-ip" <<'EOF'
#!/usr/bin/env bash
# ip-Mock: -4 -o addr show scope global → EINE Zeile, Felder wie echt:
# $1="2:", $2=eth0, $3=inet, $4=IP/24 … (kein docker0).
set -u
HS="${HARNESS_STATE:-}"
if [[ -n "$HS" && -f "$HS/no_ip" ]]; then exit 0; fi
IP=$(/bin/cat "${HS:+$HS/}ct_ip" 2>/dev/null || echo "10.120.5.42")
printf '2: eth0 inet %s/24 brd 10.120.5.255 scope global eth0\n' "$IP"
exit 0
EOF

cat > "$MK/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
# pvesh-Mock: nächste freie ID (Fixture nextid), sonst 214.
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ -s "$HS/nextid" ]]; then /bin/cat "$HS/nextid"; else echo 214; fi
exit 0
EOF

cat > "$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
# pct-Mock: State in $HARNESS_STATE, Mock-Root = $MKROOT
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
MKROOT="${MKROOT:?MKROOT fehlt}"
# $MKROOT liegt unter $MK/mockroot → HARNESS_MK = $MK; Fakebin = $MK/bin-inner
MKROOT_HARNESS="$(dirname "$MKROOT")"
INNERBIN="${HARNESS_MK:-$(dirname "$HS")}/bin-inner"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"
case "$cmd" in
    list)
        printf 'VMID       Status     Lock Name\n'
        [[ -s "$HS/ct_list" ]] && cat "$HS/ct_list"
        exit 0 ;;
    status)
        id="${2:-}"
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    config)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
        if [[ -f "$HS/ct_${id}.dhcp" ]]; then echo "net0: name=eth0,bridge=vmbr0,ip=dhcp"; fi
        exit 0 ;;
    create)
        id="${2:-}"
        if [[ -f "$HS/create_fail" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$3"
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        hostname="ct-$id"; prev=""
        for a in "$@"; do
            if [[ "$prev" == "--hostname" ]]; then hostname="$a"; fi
            prev="$a"
        done
        { echo "TEMPLATE=$tmpl"; echo "ARGS=$*"; } > "$HS/ct_${id}.create"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        if [[ -f "$HS/create_spawn_fail" ]]; then
            echo "sync_wait: 34 An error occurred in another process (expected sequence number 7)" >&2
            echo '__lxc_start: 2127 Failed to spawn container "'"$id"'"' >&2
            echo "$id stopped $hostname" >> "$HS/ct_list"
            echo "stopped" > "$HS/ct_${id}.status"
            exit 0
        fi
        if /bin/grep -q 'ip=dhcp' <<< "$*"; then touch "$HS/ct_${id}.dhcp"; fi
        echo "$id running $hostname" >> "$HS/ct_list"
        echo "running" > "$HS/ct_${id}.status"
        exit 0 ;;
    start)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        if [[ -f "$HS/create_spawn_fail" ]]; then
            echo "sync_wait: 34 An error occurred in another process (expected sequence number 7)" >&2
            echo '__lxc_start: 2127 Failed to spawn container "'"$id"'"' >&2
            exit 1
        fi
        echo "running" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    stop)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "stopped" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    destroy)
        id="${2:-}"
        /bin/sed -i "/^$id /d" "$HS/ct_list"
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname "$HS/ct_${id}".dhcp
        exit 0 ;;
    push)
        # pct push <id> <src> <dst> → $1=push $2=id $3=src $4=dst
        src="$3"; dst="$4"
        mkdir -p "$MKROOT$(dirname "$dst")"
        # /tmp zuerst (Mock-Root liegt selbst unter /tmp) und /opt VOR /etc:
        # /opt/tubehaus-control ist kein /etc-Pfad.
        # /tmp NICHT umschreiben: $MKROOT liegt selbst unter /tmp (Mock-Root
        # /tmp/…/mockroot) → sonst wird /tmp/get-docker.sh zu …/mockroot/tmp/…
        /bin/sed -e "s|/opt/tubehaus|$MKROOT/opt/tubehaus|g" \
                 -e "s|/var/www|$MKROOT/var/www|g" \
                 -e "s|/etc/|$MKROOT/etc/|g" "$src" > "$MKROOT$dst"
        exit 0 ;;
    exec)
        id="${2:-}"; shift 2
        [[ "${1:-}" == "--" ]] && shift
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
        envs=()
        if [[ "${1:-}" == "env" ]]; then
            shift
            while [[ $# -gt 0 && "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
        fi
        rewrite_path() {
            local a="$1"
            a="${a//\/opt\/tubehaus/$MKROOT/opt/tubehaus}"
            a="${a//\/opt\/tubehaus-control/$MKROOT/opt/tubehaus-control}"
            a="${a//\/var\/www\/tubehaus-control/$MKROOT/var/www/tubehaus-control}"
            a="${a//\/root\//$MKROOT/root/}"
            a="${a//\/var\/log/$MKROOT/var/log}"
            a="${a//\/var\/www/$MKROOT/var/www}"
            a="${a//\/etc\//$MKROOT/etc/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
        newenvs=()
        # WICHTIG: env-WERTE (APP_DIR=… Pfade) NICHT umschreiben – sie zeigen
        # im echten CT auf /opt/…; nur pct-Argumente (Pfade) werden gemappt.
        # ABER: die Werte müssen im Mock-Root liegen, sonst schreibt das
        # Inner-Script am Mock-Root vorbei → "$MKROOT" anhängen.
        for a in ${envs[@]+"${envs[@]}"}; do
            k="${a%%=*}"; v="${a#*=}"
            # APP_DIR/CONF_DIR sind bereits gemockte Pfade (pct exec bekam sie
            # vom Installer als $MOCKROOT/… – der Host hat sie beim Aufruf
            # expandiert). Nur ein rohes /opt/… (ohne Mock-Root) wird gemappt.
            case "$k" in
                APP_DIR|CONF_DIR)
                    [[ "$v" == "$MKROOT"* ]] || v="$MKROOT$v" ;;
            esac
            newenvs+=("$k=$v")
        done
        if [[ "${HARNESS_DEBUG:-0}" == "1" ]]; then
            { echo "=== pct exec $id: $*"; echo "PATH=$INNERBIN"; ls "$INNERBIN" | tr '\n' ' '; echo; } >> "$HS/debug.log"
        fi
        exec env -i PATH="$INNERBIN" \
            HARNESS_STATE="$HS" MKROOT="$MKROOT" HARNESS_MK="$MKROOT_HARNESS" \
            MKROOT_HARNESS="$MKROOT_HARNESS" \
            HOME="$MKROOT/root" TERM=dumb LANG=C.UTF-8 LC_ALL=C.UTF-8 \
            ${newenvs[@]+"${newenvs[@]}"} \
            "${newargs[@]}"
        ;;
    enter|rollback|clone|resume|suspend|reboot|snapshot|delvolume|mount|resize|move|reindex|set)
        exit 0 ;;
    *)
        echo "mock-pct: unbekannter Befehl $cmd" >&2; exit 1 ;;
esac
EOF

cat > "$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
# pveam-Mock: Templates je Host-Architektur. amd64-Host bekommt ein passendes
# amd64 + ein NEUERES arm64 (das der Installer ignorieren MUSS).
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
ARCH=$(/bin/cat "$HS/host_arch" 2>/dev/null || echo "x86_64")
case "${1:-}" in
    list)
        if [[ -f "$HS/template_downloaded" && ! -f "$HS/pveam_empty" ]]; then
            if [[ "$ARCH" == "aarch64" ]]; then
                echo "debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            else
                echo "debian-13-standard_13.6-1_amd64.tar.zst  123456789"
                echo "debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            fi
        fi
        exit 0 ;;
    available)
        if [[ ! -f "$HS/pveam_empty" ]]; then
            if [[ "$ARCH" == "aarch64" ]]; then
                echo "system          debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            else
                echo "system          debian-13-standard_13.6-1_amd64.tar.zst  123456789"
                echo "system          debian-13-standard_13.9-1_arm64.tar.zst  123456789"
            fi
        fi
        exit 0 ;;
    update)   exit 0 ;;
    download)
        mkdir -p "$HS/templates"
        if [[ "$ARCH" == "aarch64" ]]; then
            touch "$HS/templates/debian-13-standard_13.9-1_arm64.tar.zst"
        else
            touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
        fi
        touch "$HS/template_downloaded"
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
# pvesm-Mock: Storage-Liste. local = dir (klein), local-lvm = lvmthin (groß),
# zfs = zfspool (noch größer) – die automatische Wahl MUSS local-lvm nehmen.
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
if [[ -f "$HS/pvesm_fail" ]]; then exit 1; fi
if [[ -f "$HS/no_thin" ]]; then
    printf 'Name            Type     Total           Used       Available     Capacity\n'
    printf 'local           dir      20.00G          3.00G      17.00G            15%%\n'
else
    printf 'Name            Type     Total           Used       Available     Capacity\n'
    printf 'local           dir      20.00G          3.00G      17.00G            15%%\n'
    printf 'local-lvm       lvmthin  157.00G         10.00G     147.00G             6%%\n'
    printf 'zfs             zfspool  200.00G         50.00G     150.00G            25%%\n'
fi
exit 0
EOF

cat > "$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
# curl-Mock: GitHub-Archiv, get.docker.com und Health-Checks.
# URL ist NICHT das letzte Argument → aus ALLEN Args extrahieren.
set -u
HS="${HARNESS_STATE:?}"
MKROOT="${MKROOT:-}"
MK="${HARNESS_MK:-$(dirname "$HS")}"   # curl läuft auch außerhalb von pct exec
INNERBIN="${HARNESS_MK:-$(dirname "$HS")}/bin-inner"
url=""; outfile=""; prev=""
for a in "$@"; do
    if [[ "$prev" == "-o" ]]; then outfile="$a"; fi
    case "$a" in http://*|https://*) url="$a" ;; esac
    prev="$a"
done
echo "curl $*" >> "$HS/calls.log" 2>/dev/null || true

case "$url" in
    https://github.com/*/archive/*.tar.gz)
        [[ -n "$outfile" ]] || { echo "curl mock: Archiv ohne -o" >&2; exit 1; }
        if [[ -f "$HS/archive_fail" ]]; then echo "curl: (22) error downloading" >&2; exit 22; fi
        /bin/cp "$MK/fixtures/repo.tar.gz" "$outfile"
        exit 0 ;;
    https://get.docker.com)
        [[ -n "$outfile" ]] || { echo "curl mock: get.docker.com ohne -o" >&2; exit 1; }
        # Absolute Pfade einbrennen: der Stub läuft mit env -i (keine HARNESS_MK).
        cat > "$outfile" <<STUB
#!/usr/bin/env bash
# get.docker.com-Mock-Stub: installiert docker-CLI + compose (Mock)
ln -sf "$MK/mock-docker" "$INNERBIN/docker"
ln -sf "$MK/mock-curl"   "$INNERBIN/curl" 2>/dev/null || true
echo "    (mock) docker installiert"
exit 0
STUB
        chmod +x "$outfile"
        exit 0 ;;
esac

# Health-/HTTP-Checks (2xx/3xx zählen beide als "antwortet").
# Ohne MKROOT = Host-Verify (echte CT-IP); mit MKROOT = Inner-Checks (Loopback).
code="200"
if [[ -n "${MKROOT:-}" ]]; then
    [[ -f "$HS/health_down" ]] && code="000"
    [[ -f "$HS/web_302"    ]] && code="302"
else
    [[ -f "$HS/host_curl_fail" ]] && code="000"
fi
# ECHTES Caddy-Verhalten für "/": ohne `Accept: text/html` liefert der
# @page-Matcher kein index.html, die Anfrage fällt an den API-Proxy und
# antwortet mit 404. Genau daran scheiterte der Live-Lauf (2026-12-07) –
# der Mock bildet das immer nach, damit die Prüfung nie wieder zu lasch wird.
if [[ "$url" == *":8080/" || "$url" == *":8080" ]]; then
    case " $* " in
        *"text/html"*) : ;;   # Browser-Accept -> index.html (200)
        *) code="404" ;;      # ohne Accept -> Caddy-API-Fallback
    esac
fi
# -w '%{http_code}' (Status-Checks): NUR die Zahl ausgeben, kein Body
if [[ "$*" == *"-w"* ]]; then
    echo "$code"
    [[ "$code" == "000" ]] && exit 7 || exit 0
fi
# -fsS auf /api/p/health: der Installer prüft den Body auf "ok": true
if [[ "$url" == */api/p/health && "$code" == "200" ]]; then
    echo '{"ok": true, "version": "2.6.1", "setup": true}'
    exit 0
fi
echo "$code"
[[ "$code" == "000" ]] && exit 7 || exit 0
EOF

cat > "$MK/mock-wget" <<'EOF'
#!/usr/bin/env bash
# wget-Mock: generischer Download (SSH-Key-URL) – Stub in -O-Ziel.
set -u
HS="${HARNESS_STATE:?}"
outfile=""; prev=""
for a in "$@"; do
    if [[ "$prev" == "-O" ]]; then outfile="$a"; fi
    prev="$a"
done
echo "wget $*" >> "$HS/calls.log" 2>/dev/null || true
if [[ -n "$outfile" ]]; then echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMockKey mock@example" > "$outfile"; fi
exit 0
EOF

cat > "$MK/mock-aptget" <<'EOF'
#!/usr/bin/env bash
# apt-Mock: installiert curl+docker in der Inner-Fakebin (Bootstrap-Reihenfolge).
# apt_update() des Installers darf NIE fehlschlagen, sonst greift der
# Sandbox-Fallback und schreibt 99tubehaus-sandbox (Case unten prüft das).
set -u
HS="${HARNESS_STATE:?}"
MKROOT="${MKROOT:?}"
# HARNESS_MK = das echte Harness-Verzeichnis ($MK); MKROOT ist der Mock-Root.
INNERBIN_DIR="${HARNESS_MK:-$(dirname "$HS")}/bin-inner"
echo "apt-get $*" >> "$HS/calls.log"
[[ "${1:-}" == "update" && -f "$HS/apt_update_fail" ]] && { echo "mock: apt update fehlgeschlagen" >&2; exit 100; }
if [[ "${1:-}" == "install" ]]; then
    for a in "$@"; do
        # $HARNESS_MK = $MK (echtes Harness-Verzeichnis); MKROOT ist der Mock-Root
        if [[ "$a" == "curl" ]]; then ln -sf "$HARNESS_MK/mock-curl" "$INNERBIN_DIR/curl"; fi
        if [[ "$a" == "nginx" ]]; then ln -sf "$HARNESS_MK/mock-nginx" "$INNERBIN_DIR/nginx"; fi
    done
fi
exit 0
EOF

cat > "$MK/mock-docker" <<'EOF'
#!/usr/bin/env bash
# docker-Mock: deckt Installer (compose) UND sync-url.sh/stack-run.sh ab.
set -u
HS="${HARNESS_STATE:?}"
echo "docker $*" >> "$HS/docker_calls.log"
sub="${1:-}"
case "$sub" in
    --version|-v) echo "Docker version 27.5.1, build mock"; exit 0 ;;
    info) exit 0 ;;
    compose)
        shift
        # -f/DATEI VOR dem Wegshiften merken (config braucht sie)
        cf=""
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --project-directory|--file|-f) cf="${2:-}"; shift 2 ;;
                *) break ;;
            esac
        done
        c="${1:-}"
        case "$c" in
            version) echo "Docker Compose version v2.39.2"; exit 0 ;;
            config)
                [[ -f "$HS/docker_config_fail" ]] && exit 1
                # YAML ECHT prüfen, wenn die Datei im Mock-Root liegt
                [[ -n "$cf" && -f "$cf" ]] && python3 -c "import sys, yaml; yaml.safe_load(open(sys.argv[1]))" "$cf"
                exit $? ;;
            pull)
                [[ -f "$HS/pull_fail" ]] && { echo "mock: pull fehlgeschlagen" >&2; exit 1; }
                exit 0 ;;
            up)    touch "$HS/stack_up"; exit 0 ;;
            stop)  rm -f "$HS/stack_up"; exit 0 ;;
            ps)
                [[ -f "$HS/ps_empty" ]] && exit 0
                if [[ -f "$HS/stack_up" ]]; then
                    web_state="running";    [[ -f "$HS/web_down"    ]] && web_state="exited"
                    th_state="running";     [[ -f "$HS/th_down"     ]] && th_state="exited"
                    bg_state="running";     [[ -f "$HS/bg_down"     ]] && bg_state="exited"
                    printf 'web %s\ntubehaus %s\nbgutil %s\n' "$web_state" "$th_state" "$bg_state"
                fi
                exit 0 ;;
            logs)  echo "mock-compose-log-line"; exit 0 ;;
            *)     exit 0 ;;
        esac ;;
    events)
        # stack-run.sh blockiert hier im echten Leben; der Mock beendet sich
        # nach kurzer Zeit (oder sofort bei events_die) → Exit != 0
        [[ -f "$HS/events_die" ]] && exit 1
        sleep 1
        exit 0 ;;
    ps)
        # Status-API/Stack-Run: "docker ps -aq --filter …" → IDs, sonst Tabelle
        ids=0
        for a in "$@"; do [[ "$a" == "-aq" || "$a" == "-a" && "$a" == *q* ]] && ids=1; done
        if [[ "$ids" == "1" ]]; then
            [[ -f "$HS/no_containers" ]] && exit 0
            printf 'c1d1e1\nf2a2b2\nd3e3f3\n'
        else
            printf 'web running\ntubehaus running\nbgutil running\n'
        fi
        exit 0 ;;
    inspect)
        printf 'c1d1e1\tweb-1\trunning\thealthy\t2026-12-05T00:00:00.000000000Z\tghcr.io/biolend83/tubehaus-web:2.6.1\t0\tweb\n'
        printf 'f2a2b2\ttubehaus-1\trunning\thealthy\t2026-12-05T00:00:00.000000000Z\tghcr.io/biolend83/tubehaus:2.6.1\t0\ttubehaus\n'
        printf 'd3e3f3\tbgutil-1\trunning\tnone\t2026-12-05T00:00:00.000000000Z\tbrainicism/bgutil-ytdlp-pot-provider:latest\t0\tbgutil\n'
        exit 0 ;;
    exec)
        # nur für den Setup-Code (Status-API/get_setup_code)
        echo "482917"; exit 0 ;;
    logs)
        printf '2026-12-05T00:00:01.000000000Z mock line one\n2026-12-05T00:00:02.000000000Z mock line two\n'
        exit 0 ;;
    *)
        echo "mock-docker: $sub (ignored)"; exit 0 ;;
esac
EOF

cat > "$MK/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MKROOT="${MKROOT:?}"
echo "systemctl $*" >> "$HS/calls.log"
unitdir="$MKROOT/etc/systemd/system"
sub="${1:-}"
case "$sub" in
    daemon-reload) exit 0 ;;
    enable)
        mkdir -p "$unitdir"; echo "${2:-}" >> "$HS/enabled_units"; exit 0 ;;
    start)
        case "${2:-}" in
            tubehaus)
                [[ -f "$unitdir/tubehaus.service" ]] || { echo "mock: tubehaus.service fehlt" >&2; exit 1; }
                touch "$HS/tubehaus_active"; exit 0 ;;
            tubehaus-control)
                [[ -f "$unitdir/tubehaus-control.service" ]] || { echo "mock: tubehaus-control.service fehlt" >&2; exit 1; }
                touch "$HS/tubehaus-control_active"; exit 0 ;;
            nginx)    touch "$HS/nginx_active"; exit 0 ;;
            docker)   touch "$HS/docker_active"; exit 0 ;;
        esac
        exit 0 ;;
    restart)
        case "${2:-}" in
            tubehaus)
                [[ -f "$unitdir/tubehaus.service" ]] || { echo "mock: tubehaus.service fehlt" >&2; exit 1; }
                [[ -f "$HS/restart_fail" ]] && { echo "mock: restart fehlgeschlagen" >&2; exit 1; }
                touch "$HS/tubehaus_active"; exit 0 ;;
            tubehaus-control) touch "$HS/tubehaus-control_active"; exit 0 ;;
            nginx)            touch "$HS/nginx_active"; exit 0 ;;
        esac
        exit 0 ;;
    stop)
        case "${2:-}" in
            tubehaus)         rm -f "$HS/tubehaus_active" ;;
            tubehaus-control) rm -f "$HS/tubehaus-control_active" ;;
            nginx)            rm -f "$HS/nginx_active" ;;
            docker)           rm -f "$HS/docker_active" ;;
        esac
        exit 0 ;;
    reload-or-restart)
        [[ "${2:-}" == "nginx" ]] && touch "$HS/nginx_active"; exit 0 ;;
    is-active)
        svc="${3:-${2:-}}"
        case "$svc" in
            tubehaus)         [[ -f "$HS/tubehaus_active" ]] && exit 0 ;;
            tubehaus-control) [[ -f "$HS/tubehaus-control_active" ]] && exit 0 ;;
            nginx)            [[ -f "$HS/nginx_active" ]] && exit 0 ;;
            docker)           [[ -f "$HS/docker_active" ]] && exit 0 ;;
        esac
        exit 3 ;;
    status) echo "mock: ${2:-} active-ish"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-nginx" <<'EOF'
#!/usr/bin/env bash
# nginx-Mock: -t scheitert bei Datei nginx_test_fail, sonst 0.
set -u
HS="${HARNESS_STATE:?}"
echo "nginx $*" >> "$HS/calls.log"
[[ "${1:-}" == "-t" && -f "$HS/nginx_test_fail" ]] && { echo "mock: nginx -t fehlgeschlagen" >&2; exit 1; }
exit 0
EOF

cat > "$MK/mock-useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
[[ -f "$HS/useradd_fail" ]] && exit 9
exit 0
EOF

cat > "$MK/mock-usermod" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "usermod $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MK/mock-install" <<'EOF'
#!/usr/bin/env bash
# install-Mock: wie GNU install ohne chown (User-NS kann nicht chownen).
# -d: Verzeichnisse anlegen; sonst: Quelle(n) in Ziel kopieren, Modus setzen.
set -u
HS="${HARNESS_STATE:?}"
echo "install $*" >> "$HS/calls.log"
mode="0644"
dodir=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -d) dodir=1; shift ;;
        -m) mode="${2:-0644}"; shift 2 ;;
        -o|-g) shift 2 ;;
        *) break ;;
    esac
done
if [[ "$dodir" == "1" ]]; then
    while [[ $# -gt 0 ]]; do /bin/mkdir -p "$1"; shift; done
    exit 0
fi
dst="${!#}"
if [[ $# -ge 2 ]]; then
    # mehrere Quellen → Ziel ist ein Verzeichnis
    if [[ $# -gt 2 ]]; then
        /bin/mkdir -p "$dst"
        for src in "$@"; do
            [[ "$src" == "$dst" ]] && continue
            /bin/cp "$src" "$dst/"
        done
    else
        /bin/cp "$1" "$dst"
    fi
fi
/bin/chmod "$mode" "$dst" 2>/dev/null || true
exit 0
EOF

# ── Runner: fährt den Installer in der gemockten Umgebung ──────────────────
# Heißt mock-*, damit ihn das chmod +x "$MK"/mock-* weiter unten mitnimmt.
cat > "$MK/mock-runner.sh" <<'EOF'
#!/usr/bin/env bash
# wird mit env -i gestartet: HARNESS_STATE, MKROOT, SCRIPT, HOSTBIN, INNERBIN
set -u
# HARNESS_PATH erlaubt Fälle, die gezielt ein Binary "verstecken" (z. B. ohne pct).
export PATH="${HARNESS_PATH:-$HOSTBIN}"
# Der Harness-Prozess selbst ist UID 1000; unshare -rm mappt ihn auf 0, und
# setpriv setzt die EUID echt auf 0 (der Installer prüft EUID, nicht UID).
# --keep-groups: setgroups ist im User-Namespace gesperrt.
if [[ "${HARNESS_REALROOT:-0}" != "1" ]] && [[ "$EUID" != "0" ]]; then
    exec /usr/bin/unshare -rm /usr/bin/setpriv --reuid 0 --regid 0 --keep-groups \
        "$HOSTBIN/bash" "$0" "$@"
fi
exec "$HOSTBIN/bash" "$SCRIPT" "$@"
EOF
chmod +x "$MK"/mock-*

# Mocks NACH link_real setzen: sonst überschreibt link_real die
# Symlinks (id, uname …) wieder mit den echten Binaries.
ln -sf "$MK/mock-pct"       "$HOSTBIN/pct"
ln -sf "$MK/mock-pvesh"     "$HOSTBIN/pvesh"
ln -sf "$MK/mock-pveam"     "$HOSTBIN/pveam"
ln -sf "$MK/mock-pvesm"     "$HOSTBIN/pvesm"
ln -sf "$MK/mock-curl"      "$HOSTBIN/curl"
ln -sf "$MK/mock-wget"      "$HOSTBIN/wget"
ln -sf "$MK/mock-uname"     "$HOSTBIN/uname"
ln -sf "$MK/mock-hostname"  "$HOSTBIN/hostname"
ln -sf "$MK/mock-id"        "$HOSTBIN/id"
ln -sf "$MK/mock-sleep"     "$HOSTBIN/sleep"
ln -sf "$(realbin timeout)" "$HOSTBIN/timeout"

ln -sf "$(realbin sh)"       "$INNERBIN/sh"
ln -sf "$(realbin test)"     "$INNERBIN/test"
ln -sf "$MK/mock-hostname"  "$INNERBIN/hostname"
ln -sf "$MK/mock-getent"    "$INNERBIN/getent"
ln -sf "$MK/mock-ip"        "$INNERBIN/ip"
ln -sf "$(realbin mktemp)"   "$INNERBIN/mktemp"
ln -sf "$MK/mock-install"   "$INNERBIN/install"
ln -sf "$(realbin python3)" "$INNERBIN/python3"
ln -sf "$(realbin timeout)"  "$INNERBIN/timeout"
ln -sf "$(realbin usermod)"  "$INNERBIN/usermod"
ln -sf "$(realbin useradd)"  "$INNERBIN/useradd"
ln -sf "$(realbin gzip)"    "$INNERBIN/gzip"
ln -sf "$(realbin date)"     "$INNERBIN/date"
ln -sf "$MK/mock-aptget"    "$INNERBIN/apt-get"
ln -sf "$MK/mock-systemctl" "$INNERBIN/systemctl"
ln -sf "$MK/mock-curl"      "$INNERBIN/curl"
ln -sf "$MK/mock-docker"    "$INNERBIN/docker"
ln -sf "$MK/mock-nginx"     "$INNERBIN/nginx"
ln -sf "$MK/mock-useradd"   "$INNERBIN/useradd"
ln -sf "$MK/mock-usermod"   "$INNERBIN/usermod"
ln -sf "$MK/mock-id"        "$INNERBIN/id"
ln -sf "$MK/mock-sleep"     "$INNERBIN/sleep"

run_case() { # UMGEBUNGSVAR=… … -- args…  → setzt CUR_DIR/out.log + Exit-Code
    local out="$CUR_DIR/out.log" rc=0
    if [[ "${SKIP_CASE:-0}" == "1" ]]; then LAST_RC=0; return 0; fi
    # Basis-Env; KEY=VAL-Argumente VOR "$@" gewinnen (spätere env-Zuweisung).
    env -i \
        HARNESS_STATE="$HS" MKROOT="$MOCKROOT" SCRIPT="$SCRIPT" \
        HOSTBIN="$HOSTBIN" INNERBIN="$INNERBIN" \
        PATH="$HOSTBIN" HOME="$MOCKROOT/root" TERM=dumb \
        HARNESS_DEBUG="${HARNESS_DEBUG:-0}" HARNESS_CASE="${HARNESS_CASE:-0}" \
        "$@" > "$out" 2>&1 || rc=$?
    LAST_RC=$rc
}

# ══════════════════════════════ Cases ══════════════════════════════════════

t "Hilfe & Unbekanntes"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --help
assert_exit 0 "$LAST_RC"
assert_out "TubeHaus – Proxmox-Installer"
assert_out "--control-port"
run_case timeout 60 "$MK/mock-runner.sh" --bogus
assert_exit 1 "$LAST_RC"
assert_out "Unbekannte Option: --bogus"

t "Ungültige Argumente"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --port 99999
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Port"
run_case timeout 60 "$MK/mock-runner.sh" --port 8080 --control-port 8080
assert_exit 1 "$LAST_RC"; assert_out "dürfen nicht identisch sein"
run_case timeout 60 "$MK/mock-runner.sh" --memory 1024
assert_exit 1 "$LAST_RC"; assert_out "mindestens 2048 MB"
run_case timeout 60 "$MK/mock-runner.sh" --rootfs 4
assert_exit 1 "$LAST_RC"; assert_out "mindestens 8 GB"
run_case timeout 60 "$MK/mock-runner.sh" --hostname "schlecht name"
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Hostname"
run_case timeout 60 "$MK/mock-runner.sh" --id 42
assert_exit 1 "$LAST_RC"; assert_out "Ungültige CT-ID"
run_case timeout 60 "$MK/mock-runner.sh" --version "v1.0;rm"
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Image-Pin"
run_case timeout 60 "$MK/mock-runner.sh" --proxy "192.168.178.135:..."
assert_exit 1 "$LAST_RC"; assert_out "Platzhalter"
run_case timeout 60 "$MK/mock-runner.sh" --proxy "hostohneport"
assert_exit 1 "$LAST_RC"; assert_out "Format host:port"
run_case timeout 60 "$MK/mock-runner.sh" --url "ftp://x"
assert_exit 1 "$LAST_RC"; assert_out "mit http:// oder https://"
run_case timeout 60 "$MK/mock-runner.sh" --sub-lang "deutsch"
assert_exit 1 "$LAST_RC"; assert_out "Sprachcode"

t "Ohne Proxmox (pct fehlt)"
reset_state
# Alle Host-Mocks ausser pct/pvesh/pveam/pvesm: so startet das Script normal
# und scheitert exakt an der Proxmox-Prüfung (nicht an fehlendem tee/sed).
mkdir -p "$MK/nopctbin"
for f in "$HOSTBIN"/*; do
    b=$(basename "$f")
    case "$b" in pct|pvesh|pveam|pvesm) continue ;; esac
    ln -sf "$f" "$MK/nopctbin/$b"
done
run_case timeout 60 env HARNESS_PATH="$MK/nopctbin" "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "pct nicht gefunden"

t "Installation (Happy Path)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "Nächste freie CT-ID: 214"
assert_out "Automatisch gewählt: local-lvm"
assert_out "Container-Disk: local-lvm, 12 GB"
assert_out "Web-UI antwortet im Container (HTTP 200 auf Port 8080)"
assert_out "Health-Endpunkt meldet ok=true"
# shellcheck disable=SC1111  # die typografischen Anfuehrungszeichen stehen so in der Ausgabe
assert_out "Dashboard „TubeHaus Control“ antwortet (Port 8086)"
assert_out "Vom Host erreichbar: http://10.120.5.42:8080 (HTTP 200)"
assert_out_re "Setup-Code:  .*482917"
assert_out "TubeHaus ist bereit!"
assert_out "http://10.120.5.42:8080"
assert_out "http://10.120.5.42:8086"
assert_out_re "Root-PW:       [A-Za-z0-9+/=]{12}"
assert_fcontains "$MOCKROOT/opt/tubehaus/docker-compose.yml" "ghcr.io/biolend83/tubehaus-web"
assert_fcontains "$MOCKROOT/opt/tubehaus/docker-compose.yml" "brainicism/bgutil-ytdlp-pot-provider"
assert_fcontains "$MOCKROOT/opt/tubehaus/docker-compose.yml" "HT_WARP: \"0\""
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_IMAGE_TAG=latest$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_PORT=8080$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_URL=http://10.120.5.42:8080$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_BIND=0.0.0.0$"
assert_file "$MOCKROOT/etc/systemd/system/tubehaus.service"
assert_fcontains "$MOCKROOT/etc/systemd/system/tubehaus.service" "Restart=always"
assert_fcontains "$MOCKROOT/etc/systemd/system/tubehaus.service" "ExecStartPre=/opt/tubehaus/sync-url.sh"
assert_fcontains "$MOCKROOT/etc/systemd/system/tubehaus.service" "ExecStart=/opt/tubehaus/stack-run.sh"
assert_file "$MOCKROOT/etc/systemd/system/tubehaus-control.service"
assert_file "$MOCKROOT/etc/nginx/sites-available/tubehaus-control"
assert_fregex "$MOCKROOT/etc/nginx/sites-available/tubehaus-control" "listen 8086;"
assert_fcontains "$MOCKROOT/etc/nginx/sites-available/tubehaus-control" "proxy_pass http://127.0.0.1:3011"
assert_file "$MOCKROOT/var/www/tubehaus-control/index.html"
assert_file "$MOCKROOT/opt/tubehaus-control/tubehaus_control.py"
assert_fcontains "$MOCKROOT/etc/tubehaus/control.env" "TH_PORT=8080"
assert_calls 1 "pct create 214"
assert_calls 1 "pvesh get /cluster/nextid"
assert_docker 1 "compose"
assert_docker 1 "pull"
assert_no_docker "events"   # stack-run.sh wird NUR von systemd gestartet, nicht vom Inner
# nacktes Debian: curl kam per apt, docker per get.docker.com
assert_fcontains "$CUR_DIR/out.log" "curl vorhanden"
assert_fcontains "$CUR_DIR/out.log" "Docker bereit"
# .env einmal mit Zeilenende-Test (Grube: fehlendes newline klebt Einträge)
env_lines=$(/bin/grep -c '^TUBEHAUS_' "$MOCKROOT/opt/tubehaus/.env")
[[ "$env_lines" -ge 4 ]] && pass ".env hat $env_lines Zeilen (keine Klebe-Einträge)" \
                          || fail ".env hat $env_lines Zeilen" "erwartet ≥4"
# Setup-Code-Kopie im Container-State (docker exec wurde gemockt → 482917)

t "Arch-Falle (arm64-Template auf amd64-Host)"
reset_state
echo "aarch64" > "$HS/host_arch"
# Templates: nur arm64 vorhanden → Installer MUSS passen (Host ist ja arm64)
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "Host-Architektur: aarch64 → Template-Suffix 'arm64'"
assert_out "Template: local:debian-13-standard_13.9-1_arm64.tar.zst"
echo "x86_64" > "$HS/host_arch"

t "Spawn-Fehler (pct create --start 1 lügt Exit 0)"
reset_state
touch "$HS/create_spawn_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Container 214 startet nicht"
assert_out "Template-Architektur ≠ Host-Architektur"

t "Kein Template vorhanden (pveam leer)"
reset_state
touch "$HS/pveam_empty"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Kein debian-12/13-standard-Template für amd64 gefunden"

t "Archiv-Download scheitert"
reset_state
touch "$HS/archive_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Repository-Archiv nicht ladbar"
assert_out "curl -fsSL --proto-redir =https --retry 3"
# Fehlerkette: Container existiert noch und wird zur Inspektion angeboten
assert_out "Container 214 wurde NICHT gelöscht"

t "Compose-Config scheitert"
reset_state
touch "$HS/docker_config_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "docker compose config meldet Fehler"

t "Pull scheitert nach 3 Versuchen"
reset_state
touch "$HS/pull_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "docker compose pull nach 3 Versuchen fehlgeschlagen"
assert_out "Pull-Versuch 3/3"

t "Service startet nicht (restart_fail)"
reset_state
touch "$HS/restart_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Service tubehaus startet nicht"

t "Health kommt nicht hoch"
reset_state
touch "$HS/health_down"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "TubeHaus-Server antwortet nicht"

# Regression 2026-12-07 (Live-Lauf CT 121): Der Stack war komplett healthy,
# aber "/" ohne Accept: text/html liefert bei Caddy 404 -> Installation brach
# ab. Der Root-Check MUSS mit Browser-Header laufen; sonst ist er rot.
t "Root-Check braucht Browser-Accept ( Caddy liefert sonst 404 )"
reset_state
# Direkt gegen den Mock: ohne Header 404, mit Header 200
no_hdr=$(env HARNESS_STATE="$HS" MKROOT="$MOCKROOT" "$MK/mock-curl" -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:8080/" 2>/dev/null)
hdr=$(env HARNESS_STATE="$HS" MKROOT="$MOCKROOT" "$MK/mock-curl" -s -o /dev/null -w '%{http_code}' -H 'Accept: text/html' "http://127.0.0.1:8080/" 2>/dev/null)
if [[ "$no_hdr" == "404" ]]; then pass "ohne Accept -> 404 (Caddy-Verhalten nachgebildet)"
else fail "ohne Accept -> 404 (Caddy-Verhalten nachgebildet)" "got=$no_hdr"; fi
if [[ "$hdr" == "200" ]]; then pass "mit Accept -> 200"
else fail "mit Accept -> 200" "got=$hdr"; fi
# Und der Installer selbst muss den Browser-Header senden:
grep -qF 'ACCEPT_HTML' "$SCRIPT" && pass "Installer nutzt ACCEPT_HTML" \
    || fail "Installer nutzt ACCEPT_HTML" "Variable fehlt im Skript"

t "nginx -t scheitert"
reset_state
touch "$HS/nginx_test_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "nginx-Konfiguration ungültig"

t "Ohne Dashboard (--no-dashboard)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --no-dashboard
assert_exit 0 "$LAST_RC"
assert_out "TubeHaus antwortet (Health + Web-UI auf Port 8080)"
# shellcheck disable=SC1111
assert_no_out "Dashboard „TubeHaus Control“ antwortet"
assert_no_file "$MOCKROOT/etc/nginx/sites-available/tubehaus-control"
assert_no_file "$MOCKROOT/etc/systemd/system/tubehaus-control.service"

t "Eigene Werte (--id/--port/--memory/--version/--proxy/--url)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --id 230 --port 8085 --memory 6144 --cores 4 \
    --version v2.6.1 --bgutil-version 1.2.3 --proxy 192.168.178.135:1080 \
    --url https://tube.example.com/ --sub-lang de
assert_exit 0 "$LAST_RC"
assert_no_out "Nächste freie CT-ID" # darf nicht erscheinen, --id war gesetzt
assert_fcontains "$CUR_DIR/out.log" "Erzeuge Container 230"
assert_fcontains "$CUR_DIR/out.log" "https://tube.example.com"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_IMAGE_TAG=2.6.1$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^BGUTIL_IMAGE_TAG=1.2.3$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_PROXY=192.168.178.135:1080$"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_SUB_LANG=de$"
assert_fcontains "$MOCKROOT/etc/tubehaus/url.conf" "TUBEHAUS_URL_FIXED=https://tube.example.com"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_URL=http://10.120.5.42:8085$"

t "Vorhandener Container ohne --force"
reset_state
echo "214 running tubehaus" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "existiert bereits"

t "--force löscht und legt neu an (mit --yes)"
reset_state
echo "214 running tubehaus" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --force --yes
assert_exit 0 "$LAST_RC"
assert_out "stoppe und lösche Container 214"

t "Update (bestehender CT, .env bleibt)"
reset_state
echo "214 running tubehaus" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
mkdir -p "$MOCKROOT/opt/tubehaus"
printf 'TUBEHAUS_IMAGE_TAG=2.0.0\nTUBEHAUS_PORT=8080\nTUBEHAUS_URL=http://10.120.5.42:8080\nMEIN_EIGENER_WERT=bleibt\n' > "$MOCKROOT/opt/tubehaus/.env"
touch "$HS/tubehaus_active" "$HS/tubehaus-control_active" "$HS/nginx_active" "$HS/docker_active"
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 0 "$LAST_RC"
assert_fcontains "$MOCKROOT/opt/tubehaus/.env" "MEIN_EIGENER_WERT=bleibt"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_IMAGE_TAG=latest$"
assert_fcontains "$CUR_DIR/out.log" "Update abgeschlossen"
assert_calls 0 "pct create"   # kein Neuanlegen

t "Update ohne Container"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 1 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tubehaus' gefunden"

t "Update findet gestoppten CT und startet ihn"
reset_state
echo "214 stopped tubehaus" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 0 "$LAST_RC"
assert_out "Container 214 läuft nicht (Status: stopped) – starte ihn"
assert_calls 1 "pct start 214"

t "Status ( läuft, eingerichtet )"
reset_state
echo "214 running tubehaus" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
touch "$HS/tubehaus_active" "$HS/tubehaus-control_active"
touch "$HS/stack_up"
# do_status prueft die Existenz der Control-Unit im CT -> Datei anlegen.
touch "$MOCKROOT/etc/systemd/system/tubehaus-control.service"
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Service:    tubehaus läuft"
assert_out "Service:    tubehaus-control läuft"
assert_out "Web-UI:     http://10.120.5.42:8080  (HTTP 200)"
assert_out "Control:    http://10.120.5.42:8086  (HTTP 200)"
assert_out "YouTube:    direkter Anschluss (ohne WARP)"

t "Status ( CT gestoppt )"
reset_state
echo "214 stopped tubehaus" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Container 214 ist nicht gestartet (stopped)"

t "Status ( unbekannt )"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tubehaus' gefunden"

t "Uninstall ( --yes )"
reset_state
echo "214 running tubehaus" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tubehaus" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --uninstall --yes
assert_exit 0 "$LAST_RC"
assert_out "Container 214 entfernt"
assert_calls 1 "pct destroy 214 --purge"

t "Uninstall ( ohne Container )"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --uninstall --yes
assert_exit 0 "$LAST_RC"
assert_out "nichts zu tun"

t "Einzeiler-Form ( $0-Fallback & -- Trenner )"
reset_state
# exakt die Form aus dem README: bash -c "<script>" -- --status
run_case timeout 60 "$HOSTBIN/bash" -c 'if [[ "$0" == -* ]]; then set -- "$0" "$@"; fi; exec "$0" "$@"' \
    "$SCRIPT" -- --status
assert_exit 0 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tubehaus' gefunden"

t "Debug-Modus ( bash -x )"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --debug --status
assert_exit 0 "$LAST_RC"
assert_out "+ "
assert_out "Kein Container mit Hostname 'tubehaus' gefunden"

t "sync-url.sh ( echter Lauf )"
reset_state
mkdir -p "$MOCKROOT/opt/tubehaus"
cp "$ROOT/deploy/sync-url.sh" "$MOCKROOT/opt/tubehaus/sync-url.sh"
printf 'TUBEHAUS_IMAGE_TAG=latest\nTUBEHAUS_PORT=8080\nTUBEHAUS_URL=http://127.0.0.1:8080\n' > "$MOCKROOT/opt/tubehaus/.env"
# ip-Mock: erste globale IPv4 = 10.120.5.42 (kein docker0) – liegt in der
# INNER-Fakebin (dorthin zeigt PATH bei pct exec).
cat > "$INNERBIN/ip" <<'IPEOF'
#!/usr/bin/env bash
# Format wie `ip -4 -o addr show scope global`: eine Zeile pro Adresse,
# nur globale Adressen (lo/scope host fehlt also ganz).
if [[ "$*" == *"-o"* ]]; then
    echo '2: eth0    inet 10.120.5.42/24 brd 10.120.5.255 scope global eth0'
else
    printf '2: eth0: <BROADCAST,UP> mtu 1500\n    inet 10.120.5.42/24 scope global eth0\n'
fi
exit 0
IPEOF
chmod +x "$INNERBIN/ip"
run_case timeout 60 env -i PATH="$INNERBIN:/usr/bin:/bin" APP_DIR="$MOCKROOT/opt/tubehaus" \
    TUBEHAUS_CONF_DIR="$MOCKROOT/etc/tubehaus" \
    "$INNERBIN/bash" "$MOCKROOT/opt/tubehaus/sync-url.sh"
assert_exit 0 "$LAST_RC"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_URL=http://10.120.5.42:8080$"
# feste URL aus /etc/tubehaus/url.conf gewinnt
mkdir -p "$MOCKROOT/etc/tubehaus"
echo "TUBEHAUS_URL_FIXED=https://tube.example.com" > "$MOCKROOT/etc/tubehaus/url.conf"
run_case timeout 60 env -i PATH="$INNERBIN:/usr/bin:/bin" APP_DIR="$MOCKROOT/opt/tubehaus" \
    TUBEHAUS_CONF_DIR="$MOCKROOT/etc/tubehaus" \
    "$INNERBIN/bash" "$MOCKROOT/opt/tubehaus/sync-url.sh"
assert_exit 0 "$LAST_RC"
assert_fregex "$MOCKROOT/opt/tubehaus/.env" "^TUBEHAUS_URL=https://tube.example.com$"
# keine .env → Exit 0 ohne Änderung
rm -f "$MOCKROOT/opt/tubehaus/.env"
run_case timeout 60 env -i PATH="$INNERBIN:/usr/bin:/bin" APP_DIR="$MOCKROOT/opt/tubehaus" \
    TUBEHAUS_CONF_DIR="$MOCKROOT/etc/tubehaus" \
    "$INNERBIN/bash" "$MOCKROOT/opt/tubehaus/sync-url.sh"
assert_exit 0 "$LAST_RC"

t "stack-run.sh ( echter Lauf )"
reset_state
mkdir -p "$MOCKROOT/opt/tubehaus"
cp "$ROOT/deploy/stack-run.sh" "$MOCKROOT/opt/tubehaus/stack-run.sh"
ln -sf "$MK/mock-docker" "$INNERBIN/docker"
run_case timeout 60 env -i PATH="$INNERBIN:/usr/bin:/bin" APP_DIR="$MOCKROOT/opt/tubehaus" \
    HARNESS_STATE="$HS" MKROOT="$MOCKROOT" \
    "$INNERBIN/bash" "$MOCKROOT/opt/tubehaus/stack-run.sh"
# events-Mock endet nach 1 s (kein echtes Blockieren) → stack-run endet 0
assert_exit 0 "$LAST_RC"
assert_docker 1 "compose"
assert_file "$HS/stack_up"
# events bricht sofort ab → stack-run endet ebenfalls (Exit != 0)
touch "$HS/events_die"
run_case timeout 60 env -i PATH="$INNERBIN:/usr/bin:/bin" APP_DIR="$MOCKROOT/opt/tubehaus" \
    HARNESS_STATE="$HS" MKROOT="$MOCKROOT" \
    "$INNERBIN/bash" "$MOCKROOT/opt/tubehaus/stack-run.sh"
[[ "$LAST_RC" -ne 0 ]] && pass "events-Daemon tot -> stack-run endet (exit=$LAST_RC)" \
                          || fail "events-Daemon tot -> stack-run endet" "exit=0"

echo ""
if [[ $FAILED -eq 0 ]]; then
    echo "✅ Alle $PASSED Assertions grün."
else
    echo "❌ $FAILED von $((PASSED+FAILED)) Assertions rot."
fi
exit $(( FAILED > 0 ? 1 : 0 ))