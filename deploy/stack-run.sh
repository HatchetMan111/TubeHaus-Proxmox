#!/usr/bin/env bash
# =============================================================================
# TubeHaus-Stack-Laufzeit (ExecStart der systemd-Unit tubehaus.service)
#
# Ein echter lang laufender Prozess, damit systemd `Restart=always` tragen kann
# (Type=oneshot mit Restart= lehnt systemd ab):
#   1. Stack hochziehen und auf Bereitschaft warten. Schlägt das fehl, endet
#      der Prozess mit Exit 1 und systemd versucht es nach RestartSec erneut.
#   2. Wächter: blockiert, bis ein Container des Stacks stirbt, gestoppt oder
#      gelöscht wird – oder die Verbindung zum Docker-Daemon abreißt. Dann endet
#      der Prozess, systemd startet die Unit neu und Schritt 1 richtet alles
#      wieder auf.
# Kein `docker compose up` im Vordergrund: das hielte den Compose-Projekt-Lock
# dauerhaft und ließe jeden weiteren compose-Aufruf endlos warten.
# =============================================================================
set -euo pipefail

APP_DIR="${APP_DIR:-/opt/tubehaus}"
cd "$APP_DIR"

compose() { docker compose -f "$APP_DIR/docker-compose.yml" "$@"; }

compose up -d --pull=missing --wait --wait-timeout "${STACK_WAIT_TIMEOUT:-300}"

exec docker events \
    --filter type=container \
    --filter label=com.docker.compose.project=tubehaus \
    --filter event=die --filter event=stop --filter event=destroy
