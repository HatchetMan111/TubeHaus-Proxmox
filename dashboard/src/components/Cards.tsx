import { IconGauge, IconGlobe, IconLayers, IconServer } from './Icons'
import { Bar, Card, Kv, Led, Mono, cx, type Tone } from './ui'
import { formatBytes, formatBytesPair, formatNumber, formatPercent, formatUptime } from '../fmt'
import {
  SERVICES,
  SERVICE_HINT,
  SERVICE_LABEL,
  type ContainerService,
  type Status,
  type TubeHausHealth,
} from '../types'

function serviceState(s: ContainerService | undefined): { tone: Tone; text: string } {
  if (!s) return { tone: 'bad', text: 'Container fehlt' }
  if (s.state !== 'running') {
    if (s.state === 'exited') return { tone: 'bad', text: `beendet (Exit ${s.exit_code ?? '?'})` }
    if (s.state === 'restarting') return { tone: 'bad', text: 'startet immer wieder neu' }
    return { tone: 'warn', text: s.state }
  }
  if (s.health === 'unhealthy') return { tone: 'bad', text: 'läuft, Health-Check fehlgeschlagen' }
  if (s.health === 'starting') return { tone: 'warn', text: 'startet …' }
  if (s.health === 'healthy') return { tone: 'ok', text: 'läuft, gesund' }
  return { tone: 'ok', text: 'läuft' }
}

function tagOf(image: string): string {
  const i = image.lastIndexOf(':')
  return i > image.lastIndexOf('/') ? image.slice(i + 1) : 'latest'
}

export function ServicesCard({ services }: { services: ContainerService[] }) {
  const healthy = SERVICES.filter((n) => serviceState(services.find((s) => s.service === n)).tone === 'ok').length
  return (
    <Card
      className="span-6"
      icon={<IconLayers />}
      title="Dienste"
      hint={`${healthy} von ${SERVICES.length} laufen sauber – Docker-Compose-Projekt „tubehaus“`}
    >
      <ul className="svc-list">
        {SERVICES.map((name) => {
          const svc = services.find((s) => s.service === name)
          const st = serviceState(svc)
          return (
            <li key={name} className={cx('svc', `svc-${st.tone}`)}>
              <Led tone={st.tone} pulse={st.tone === 'warn'} />
              <div className="svc-text">
                <strong>{SERVICE_LABEL[name]}</strong>
                <span>
                  {SERVICE_HINT[name]} · <em>{st.text}</em>
                </span>
              </div>
              <div className="svc-meta">
                <span title={svc?.image || ''}>{svc ? tagOf(svc.image) : '–'}</span>
                <span>{formatUptime(svc?.uptime_s)}</span>
              </div>
            </li>
          )
        })}
      </ul>
    </Card>
  )
}

function modeText(h: TubeHausHealth): string {
  let mode: string
  if (h.public) mode = 'Öffentlich – jede Bibliothek bleibt im Browser'
  else if (h.accounts) mode = 'Konten – jedes hat eine eigene Bibliothek'
  else mode = 'Ohne Anmeldung – eine geteilte Bibliothek'
  if (h.guests && h.accounts) mode += ', Gäste dürfen umsehen'
  return mode
}

function heightText(max: number | null | undefined): string {
  if (!max) return 'unbegrenzt'
  return max >= 2160 ? 'bis 4K' : max >= 1080 ? `bis ${max}p` : `bis ${max}p`
}

export function ServerCard({ status }: { status: Status }) {
  const h = status.health
  return (
    <Card className="span-6" icon={<IconServer />} title="TubeHaus-Server" hint="Antwort des Health-Endpunkts /api/p/health">
      {h ? (
        <Kv
          items={[
            { k: 'Zustand', v: h.ok ? 'in Ordnung' : 'meldet Fehler', tone: h.ok ? 'ok' : 'bad' },
            { k: 'Modus', v: modeText(h) },
            { k: 'Zuschauer', v: `${formatNumber(h.viewers ?? 0)}${h.max_viewers ? ` von max. ${formatNumber(h.max_viewers)}` : ' gleichzeitig'}` },
            { k: 'Live-Captions', v: h.live_captions ? `an (${(h.live_caption_engines ?? []).join(', ') || 'whisper.cpp'})` : 'aus' },
            { k: 'Qualität', v: heightText(h.max_height) },
            { k: 'Auf Server behalten', v: h.keep_on_server ? 'ja – Offline-Speicher im Volume' : 'nein (öffentliche Instanz)' },
            ...(h.name ? [{ k: 'Name der Instanz', v: h.name }] : []),
            ...(h.sso ? [{ k: 'Single Sign-on', v: h.sso }] : []),
          ]}
        />
      ) : (
        <div className="inline-alert">
          <Led tone="bad" />
          Der Server antwortet nicht
          {status.health_error ? ` – ${status.health_error}` : '. Die Container kommen vielleicht gerade hoch.'}
        </div>
      )}
    </Card>
  )
}

export function ResourcesCard({ status }: { status: Status }) {
  const { ct } = status
  const memUsed = Math.max(0, ct.mem.total - ct.mem.available)
  const memPct = formatPercent(memUsed, ct.mem.total)
  const diskPct = formatPercent(ct.disk.used, ct.disk.total)
  const toneOf = (p: number) => (p >= 90 ? 'bad' : p >= 75 ? 'warn' : 'accent')
  return (
    <Card className="span-6" icon={<IconGauge />} title="Container" hint={`${ct.cores} vCPU · läuft seit ${formatUptime(ct.uptime_s)}`}>
      <div className="meter">
        <div className="meter-head">
          <span>Arbeitsspeicher</span>
          <span>
            {formatBytesPair(memUsed, ct.mem.total)} <em>({Math.round(memPct)} %)</em>
          </span>
        </div>
        <Bar value={memPct} tone={toneOf(memPct)} label={`Arbeitsspeicher: ${Math.round(memPct)} Prozent belegt`} />
      </div>
      <div className="meter">
        <div className="meter-head">
          <span>Festplatte</span>
          <span>
            {formatBytesPair(ct.disk.used, ct.disk.total)} <em>({Math.round(diskPct)} %)</em>
          </span>
        </div>
        <Bar value={diskPct} tone={toneOf(diskPct)} label={`Festplatte: ${Math.round(diskPct)} Prozent belegt`} />
      </div>
      <Kv
        items={[
          { k: 'Last (1 / 5 / 15 min)', v: ct.load.map((l) => l.toLocaleString('de-DE')).join(' · ') },
          { k: 'Prozessoren', v: `${ct.cores} Kerne` },
          { k: 'frei auf Disk', v: formatBytes(ct.disk.total - ct.disk.used) },
        ]}
      />
    </Card>
  )
}

export function NetworkCard({ status }: { status: Status }) {
  return (
    <Card className="span-6" icon={<IconGlobe />} title="Netzwerk">
      <Kv
        items={[
          { k: 'Container-IP', v: <Mono>{status.ct.ip || '–'}</Mono> },
          { k: 'TubeHaus', v: status.url ? <a href={status.url} target="_blank" rel="noopener noreferrer">{status.url}</a> : '–' },
          { k: 'Port', v: `${status.port} (0.0.0.0, im LAN offen)` },
          { k: 'YouTube-Ausgang', v: status.proxy ? <>über Proxy <Mono>{status.proxy}</Mono></> : 'direkt, ohne WARP' },
          ...(status.sub_lang ? [{ k: 'Untertitel-Übersetzung', v: status.sub_lang }] : []),
          { k: 'Image-Pin', v: status.image_tag },
          { k: 'Installer', v: `v${status.installer_version}` },
        ]}
      />
    </Card>
  )
}
