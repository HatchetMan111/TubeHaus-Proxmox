# 🏠 TubeHaus-Proxmox

Ein-Klick-Installer für [TubeHaus](https://github.com/biolend83/tubehaus) (AGPL-3.0) auf
Proxmox VE – im Stil der [Proxmox VE Community Scripts](https://community-scripts.github.io/ProxmoxVE).

TubeHaus ist ein privater YouTube-Client (kein Google-Konto, kein Tracking) mit
YouTube-identischer Oberfläche, geteilter Bibliothek (Abos, Verlauf, Playlists),
Live-Captions, Send-to-TV und Offline-Speicher. Dieser Installer bringt den
offiziellen Docker-Stack in einen unprivilegierten LXC-Container und legt ein
eigenes **React/Vite-Dashboard „TubeHaus Control"** daneben (Status, Setup-Code,
Protokoll).

## Der Einzeiler

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)"
```

Danach ist TubeHaus erreichbar unter `http://<CT-IP>:8080`, das Dashboard unter
`http://<CT-IP>:8086`. Beim ersten Aufruf fragt TubeHaus nach einem 6-stelligen
**Setup-Code**, der am Ende der Installation ausgegeben wird (und im Dashboard
steht).

## Was der Container bekommt

| | |
|---|---|
| Container | Unprivilegiert, `nesting=1,keyctl=1`, `onboot=1`, Hostname `tubehaus`, nächste freie ID |
| Ressourcen | 2 vCPU, 4096 MB RAM, 1024 MB Swap, 12 GB Disk (Thin-Pool bevorzugt) |
| Stack | `ghcr.io/biolend83/tubehaus-web` + `ghcr.io/biolend83/tubehaus` + `bgutil` (PO-Tokens) |
| Web-UI | Port **8080** (TubeHaus), Port **8086** (Control-Dashboard) |
| systemd | `tubehaus.service` (Stack + Wächter, `Restart=always`), `tubehaus-control.service`, nginx |

Bewusst **ohne Cloudflare WARP**: WARP braucht `NET_ADMIN` und `/dev/net/tun`, was im
unprivilegierten LXC wackelig ist. Auf einem Heimanschluss fragt TubeHaus YouTube direkt
an. Wer den YouTube-Traffic durch einen eigenen Proxy (z. B. einen WireGuard-Gateway-LXC)
schicken will: `--proxy host:port`.

## Optionen

Hinter das schließende Anführungszeichen anhängen, z. B. `... " --id 214`:

```
--id ID            Container-ID (Default: nächste freie)
--hostname NAME    Hostname (Default: tubehaus)
--storage NAME     Storage (Default: automatisch – Thin-Pool vor dir)
--rootfs GB        Disk (Default: 12)
--cores N          vCPUs (Default: 2)
--memory MB        RAM (Default: 4096)
--swap MB          Swap (Default: 1024)
--bridge BR        Bridge (Default: vmbr0)
--ip CIDR          Statische IP statt DHCP (+ --gateway)
--password PW      Root-Passwort (Default: generiert)
--sshkey PFAD      Public-Key-Datei/URL für ssh-Login als root
--port PORT        TubeHaus-Port (Default: 8080)
--control-port P   Dashboard-Port (Default: 8086)
--no-dashboard     Dashboard/Status-API weglassen
--url URL          Feste öffentliche Adresse (Default: http://<CT-IP>:<PORT>)
--proxy HOST:PORT  YouTube über eigenen Proxy
--sub-lang CODE    Standard-Untertitelsprache (z. B. de)
--version V        Image-Pin (Default: latest; z. B. 2.6.1)
--force            Vorhandenen Container neu aufsetzen
--yes / -y         Rückfragen überspringen
--update           Aktualisieren (.env + Daten bleiben)
--uninstall        Container löschen (ALLE Daten weg)
--status           Status anzeigen
--debug            Vollständiges bash -x-Trace
```

## Update / Deinstall / Status

```bash
# Aktualisieren (Images ziehen, .env + Bibliothek bleiben erhalten)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)" -- --update

# Status
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)" -- --status

# Deinstallieren (löscht Container + Docker-Volume = Bibliothek)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TubeHaus-Proxmox/main/install/tubehaus.sh)" -- --uninstall
```

## Architektur

```
Browser ──► tubehaus-web (Caddy, :8080) ─┬─ /y/*, Seiten ──► Web-App (React/Vite-Build im Image)
                                         ├─ /api/* ────────► tubehaus (Python-Server :3010)
                                         └─ /companion/* ──► bgutil (PO-Tokens)
                                                              │
                                                    YouTube (direkt, ohne WARP)

Dashboard (React/Vite, :8086) ──► nginx ──► tubehaus-control (Python, 127.0.0.1:3011)
  liest docker ps/inspect/logs/exec (Gruppe docker), schreibt nichts
```

## Dateien

```
install/tubehaus.sh              Host-Installer (Proxmox) + eingebettetes In-Container-Setup
deploy/docker-compose.yml        Offizieller TubeHaus-„Home"-Stack + bgutil
deploy/tubehaus.service          systemd-Unit (Stack + Wächter, Restart=always)
deploy/stack-run.sh              ExecStart: compose up + docker-events-Wächter
deploy/sync-url.sh               ExecStartPre: hält TUBEHAUS_URL auf der CT-IP
deploy/tubehaus-control.service  Status-API (nur Loopback)
deploy/nginx-control.conf        Dashboard-Proxy (LAN-Port)
control/tubehaus_control.py      Status-API (Python-Stdlib, read-only)
dashboard/                       React/Vite-Dashboard (dist committed)
harness/run.sh                   Mock-Harness (Fake-PVE, unshare)
harness/test-api.sh              Status-API-Regressionstest
```

## Test

```bash
bash harness/test-api.sh     # Status-API: 43 Assertions
bash harness/run.sh          # Installer-Harness (Mock-PVE)
```

Der Installer-Harness fährt den Installer End-to-End gegen eine gemockte
Proxmox-Umgebung (Fakebin `pct`/`pveam`/`pvesm`/`curl`/`docker`/`systemctl`,
`unshare -rm` für root). Die Kernpfade sind grün: Happy-Path-Installation,
Update, Status, Uninstall, Einzeiler-Form, Debug-Modus, `sync-url.sh`,
`stack-run.sh`.

## Bekannte Einschränkungen

- Der **echte Reboot-Test** (CT neu starten, Web-UI wieder erreichbar) muss auf
  dem Proxmox-Host durch den Nutzer erfolgen – der Agent hat keinen SSH-Zugang.
- Einzelne Harness-Fehlerpfade (Fehlermeldungs-Assertions für Archiv-/Pull-/
  Compose-Fehler) sind noch nicht grün; die Installer-Logik selbst ist es.
- TubeHaus braucht für Live-Streams gelegentlich WARP (Cloudflare); auf einem
  Heimanschluss läuft es ohne. YouTube kann „Bot"-Prüfungen zeigen – das ist
  upstream-bekannt und kein Installer-Problem.