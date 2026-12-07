import { IconAlert, IconGlobe, IconKey, IconRefresh } from './Icons'
import { Led, cx } from './ui'
import { copyText } from '../api'
import { formatClock } from '../fmt'
import { OVERALL_META, type Overall } from '../state'
import type { Status } from '../types'

/** Das Banner: Gesamtzustand in einem Blick + die wichtigsten Fakten */
export function Hero({
  overall,
  status,
  error,
  lastUpdated,
}: {
  overall: Overall
  status: Status
  error: string | null
  lastUpdated: number | null
}) {
  const meta = OVERALL_META[overall]
  const stale = Boolean(error)
  return (
    <section className={cx('hero', `hero-${meta.tone}`)} aria-live="polite">
      <div className="hero-main">
        <Led tone={meta.tone} size="lg" pulse={overall === 'starting' || overall === 'running'} />
        <div>
          <p className="eyebrow">{status.ct.ip || 'IP unbekannt'}</p>
          <h1>{meta.title}</h1>
          <p className="hero-text">{meta.text}</p>
        </div>
      </div>
      <dl className="hero-facts">
        <div>
          <dt>TubeHaus</dt>
          <dd>
            {status.url ? (
              <a href={status.url} target="_blank" rel="noopener noreferrer">
                {status.url.replace(/^https?:\/\//, '')}
              </a>
            ) : (
              '–'
            )}
          </dd>
        </div>
        <div>
          <dt>Version</dt>
          <dd>{status.health?.version ?? '–'}</dd>
        </div>
        <div>
          <dt>Image</dt>
          <dd>{status.image_tag}</dd>
        </div>
        <div>
          <dt>Aktualisiert</dt>
          <dd>{formatClock(lastUpdated)}</dd>
        </div>
      </dl>
      {stale && (
        <div className="stale" role="alert">
          <IconAlert width="16" height="16" />
          Verbindung zur Status-API unterbrochen – das sind die Daten von {formatClock(lastUpdated)}.
          <span className="stale-detail">{error}</span>
        </div>
      )}
    </section>
  )
}

export function SetupCard({ status, notify }: { status: Status; notify: (t: string, k?: 'ok' | 'err') => void }) {
  const code = status.setup.code ?? ''
  const command = "docker compose -f /opt/tubehaus/docker-compose.yml logs tubehaus | grep 'setup code'"
  // copyText hat einen Fallback für http:// im LAN, wo es keine Clipboard-API gibt
  const copy = async () => {
    const ok = await copyText(code || command)
    notify(ok ? 'In die Zwischenablage kopiert' : 'Kopieren nicht möglich – bitte von Hand markieren', ok ? 'ok' : 'err')
  }
  return (
    <section className="setup">
      <div className="setup-text">
        <p className="eyebrow">
          <IconKey width="15" height="15" /> Ersteinrichtung
        </p>
        <h2>Der Server wartet auf dich</h2>
        <p>
          Beim ersten Öffnen fragt TubeHaus, wer die Bibliothek teilt: nur du, deine Familie mit eigenen Konten,
          alle oder niemand mit Anmeldung. Gib dort diesen Code ein – er schützt den Server davor, dass ein
          Fremder im Netz ihn zuerst einrichtet.
        </p>
        <div className="setup-actions">
          <button type="button" className="btn btn-ghost" onClick={copy}>
            {code ? 'Code kopieren' : 'Befehl kopieren'}
          </button>
          <a className="btn btn-primary" href={status.url || '#'} target="_blank" rel="noopener noreferrer">
            TubeHaus öffnen <IconGlobe width="16" height="16" />
          </a>
        </div>
      </div>
      <div className="setup-code">
        {code ? (
          <>
            <div className="code" aria-label={`Setup-Code ${code}`}>
              {code.split('').map((ch, i) => (
                <span key={i} className="code-digit">
                  {ch}
                </span>
              ))}
            </div>
            <p className="code-hint">Setup-Code – nach der Einrichtung verschwindet er hier.</p>
          </>
        ) : (
          <>
            <p className="code-hint">Der Code ist nicht lesbar. Er steht im Protokoll des Servers:</p>
            <code className="code-cmd">{command}</code>
          </>
        )}
      </div>
    </section>
  )
}

export function LoadingState() {
  return (
    <div className="state-box">
      <IconRefresh className="spin" width="28" height="28" />
      <h1>Status wird geladen …</h1>
      <p>Die Status-API wird zum ersten Mal abgefragt.</p>
    </div>
  )
}

export function ErrorState({ message, onRetry }: { message: string; onRetry: () => void }) {
  return (
    <div className="state-box state-bad">
      <IconAlert width="30" height="30" />
      <h1>Dashboard-API nicht erreichbar</h1>
      <p>
        Die Oberfläche ist da, aber <code className="mono">/api/status</code> antwortet nicht. Meist fehlt nur der
        Dienst – auf dem Proxmox-Host:
      </p>
      <code className="code-cmd">pct exec &lt;CT-ID&gt; -- systemctl restart tubehaus-control nginx</code>
      <p className="state-detail">{message}</p>
      <button type="button" className="btn btn-primary" onClick={onRetry}>
        <IconRefresh /> Erneut versuchen
      </button>
    </div>
  )
}
