#!/usr/bin/env bash
# =============================================================================
#  Fake-docker für lokale Tests (Status-API, Dashboard-Vorschau, Harness)
#  ahmt genau die Aufrufe nach, die control/tubehaus_control.py macht:
#    docker ps -aq --filter label=…
#    docker inspect --format … <ids>
#    docker exec <id> cat /data/setup-code.txt
#    docker logs --timestamps --tail N <id>
#  Stellschrauben = Dateien in $MOCK_DOCKER_STATE (Default /tmp/th-mock-docker):
#    setup            -> Server noch nicht eingerichtet (Code 482917)
#    down-<dienst>    -> Container beendet   (web | tubehaus | bgutil)
#    unhealthy-<dienst>, starting-<dienst>
#    no-logs          -> Protokoll leer
#    docker-dead      -> jeder Aufruf scheitert (Exit 125)
# =============================================================================
set -u
STATE="${MOCK_DOCKER_STATE:-/tmp/th-mock-docker}"
mkdir -p "$STATE"
IMG_TAG="${MOCK_IMG_TAG:-2.6.1}"

if [[ -f "$STATE/docker-dead" ]]; then
    echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock." >&2
    exit 125
fi

svc_state() { # Zustand eines Dienstes
    if [[ -f "$STATE/down-$1" ]]; then echo exited; else echo running; fi
}
svc_health() { # Health-Status, wie Docker ihn meldet (none = kein Healthcheck)
    if [[ -f "$STATE/down-$1" ]]; then echo none; return; fi
    if [[ "$1" == bgutil ]]; then echo none; return; fi
    if [[ -f "$STATE/unhealthy-$1" ]]; then echo unhealthy; return; fi
    if [[ -f "$STATE/starting-$1" ]]; then echo starting; return; fi
    echo healthy
}
started() { # vor N Sekunden (UTC, Docker-Format)
    date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%S.000000000Z 2>/dev/null \
        || date -u +%Y-%m-%dT%H:%M:%S.000000000Z
}

case "${1:-}" in
    ps)
        printf 'c1d1e1\nf2a2b2\nd3e3f3\n' ;;
    inspect)
        printf 'c1d1e1\ttubehaus-web-1\t%s\t%s\t%s\tghcr.io/biolend83/tubehaus-web:%s\t0\tweb\n' \
            "$(svc_state web)" "$(svc_health web)" "$(started 9300)" "$IMG_TAG"
        printf 'f2a2b2\ttubehaus-tubehaus-1\t%s\t%s\t%s\tghcr.io/biolend83/tubehaus:%s\t137\ttubehaus\n' \
            "$(svc_state tubehaus)" "$(svc_health tubehaus)" "$(started 9300)" "$IMG_TAG"
        printf 'd3e3f3\ttubehaus-bgutil-1\t%s\t%s\t%s\tbrainicism/bgutil-ytdlp-pot-provider:latest\t0\tbgutil\n' \
            "$(svc_state bgutil)" "$(svc_health bgutil)" "$(started 4200)" ;;
    exec)
        # docker exec <id> cat /data/setup-code.txt
        if [[ -f "$STATE/setup" ]]; then echo "482917"; else echo "cat: /data/setup-code.txt: No such file or directory" >&2; exit 1; fi ;;
    logs)
        [[ -f "$STATE/no-logs" ]] && exit 0
        t() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%S.000000000Z; }
        printf '%s \x1b[1;32m INFO\x1b[0m  listening on 0.0.0.0:3010\n' "$(t 9300)"
        [[ -f "$STATE/setup" ]] && printf '%s ============================================================\n%s   TubeHaus setup code: 482917\n%s   Open TubeHaus in a browser and type it to set the server up.\n' "$(t 9299)" "$(t 9299)" "$(t 9299)"
        printf '%s WARP is off\n' "$(t 9298)"
        printf '%s warn: YouTube asked for a bot check on the watch page – retrying\n' "$(t 120)"
        printf '%s error: googlevideo 403 on itag 140 – falling back to SABR\n' "$(t 60)"
        printf '%s ✔ feed: 104 channels checked in 2.1 s\n' "$(t 30)" ;;
    *)
        echo "mock-docker: unbekannter Aufruf: $*" >&2
        exit 125 ;;
esac
