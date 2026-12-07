#!/usr/bin/env bash
# =============================================================================
# Hält TUBEHAUS_URL auf der Adresse, unter der Browser TubeHaus öffnen.
# (ExecStartPre der systemd-Unit tubehaus.service, läuft bei jedem Boot.)
#
# Der Server baut daraus absolute Links (Thumbnails, HLS-Playlists, DASH-
# Manifest). Steht sie auf localhost, laden Geräte im LAN keine Vorschaubilder.
# Bei DHCP kann die IP wechseln, deshalb wird sie bei jedem Start neu gelesen.
# Eine feste Adresse (Installer-Flag --url, z. B. hinter einem Reverse-Proxy)
# steht in /etc/tubehaus/url.conf und gewinnt.
# =============================================================================
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/tubehaus}"
ENV_FILE="$APP_DIR/.env"
CONF_DIR="${TUBEHAUS_CONF_DIR:-/etc/tubehaus}"

# Kein Stack konfiguriert (z. B. Unit ohne Installer) -> nichts zu tun.
[[ -r "$ENV_FILE" ]] || exit 0

PORT="$(/bin/sed -n 's/^TUBEHAUS_PORT=//p' "$ENV_FILE" | head -1)"
PORT="${PORT:-8080}"

url=""
if [[ -r "$CONF_DIR/url.conf" ]]; then
    # enthält nur: TUBEHAUS_URL_FIXED=https://...
    # shellcheck disable=SC1091  # Absicht: Konfigurationsdatei des Installers
    . "$CONF_DIR/url.conf"
    url="${TUBEHAUS_URL_FIXED:-}"
fi

if [[ -z "$url" ]]; then
    # erste globale IPv4 außer docker0 (eth0 im LXC); keine IP -> unverändert lassen
    ip="$(ip -4 -o addr show scope global 2>/dev/null \
           | /bin/awk '$2 != "docker0" {split($4, a, "/"); print a[1]; exit}' || true)"
    if [[ -z "$ip" ]]; then
        echo "tubehaus-sync: keine globale IPv4 gefunden – TUBEHAUS_URL bleibt unverändert"
        exit 0
    fi
    url="http://${ip}:${PORT}"
fi

current="$(/bin/sed -n 's/^TUBEHAUS_URL=//p' "$ENV_FILE" | head -1 || true)"
if [[ "$current" == "$url" ]]; then
    exit 0
fi

tmp="${ENV_FILE}.tmp.$$"
while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
        TUBEHAUS_URL=*) printf 'TUBEHAUS_URL=%s\n' "$url" ;;
        *)              printf '%s\n' "$line" ;;
    esac
done < "$ENV_FILE" > "$tmp"
if ! /bin/grep -q '^TUBEHAUS_URL=' "$tmp"; then
    printf 'TUBEHAUS_URL=%s\n' "$url" >> "$tmp"
fi
chmod 600 "$tmp"
mv -f "$tmp" "$ENV_FILE"
echo "tubehaus-sync: TUBEHAUS_URL -> ${url}"
