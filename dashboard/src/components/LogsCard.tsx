import { useCallback, useEffect, useRef, useState } from 'react'
import { api, copyText } from '../api'
import { IconCopy, IconRefresh, IconTerminal } from './Icons'
import { Card, cx } from './ui'
import type { Notify } from '../hooks'
import { SERVICES, SERVICE_LABEL, type ServiceName } from '../types'

const COUNTS = [50, 200, 500] as const
const TS = /^(\d{4}-\d{2}-\d{2}T[\d:.]+Z)\s?(.*)$/

function levelOf(line: string): 'err' | 'warn' | 'ok' | '' {
  if (/(traceback|exception|error|critical|fatal|\bFAIL|✘|refused|unhealthy|exit(ed)? [1-9])/i.test(line)) return 'err'
  if (/(warn|⚠|retry|retrying|blocked|rate.?limit|\b429\b|timeout|timed out|not a bot|rotat)/i.test(line)) return 'warn'
  if (/(✔|\bok\b|ready|listening|is on|started|start\b|healthy|set up as)/i.test(line)) return 'ok'
  return ''
}

export function LogsCard({
  live,
  onLiveChange,
  tick,
  notify,
}: {
  live: boolean
  onLiveChange: (v: boolean) => void
  tick: number | null
  notify: Notify
}) {
  const [service, setService] = useState<ServiceName>('tubehaus')
  const [count, setCount] = useState<(typeof COUNTS)[number]>(200)
  const [lines, setLines] = useState<string[] | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const box = useRef<HTMLDivElement>(null)
  const stick = useRef(true)

  const load = useCallback(async () => {
    setLoading(true)
    try {
      const r = await api.logs(service, count)
      setLines(r.lines)
      setError(r.error ?? null)
    } catch (e) {
      setLines(null)
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      setLoading(false)
    }
  }, [service, count])

  // neu laden, wenn Dienst/Zeilenzahl wechseln; im Live-Modus bei jedem Status-Poll
  useEffect(() => {
    void load()
  }, [load])
  const lastTick = useRef<number | null>(null)
  useEffect(() => {
    // der erste Tick gehört zur Erstbefüllung (schon durch load() abgedeckt)
    if (live && tick !== null && lastTick.current !== null) void load()
    lastTick.current = tick
    // Auslöser ist allein der Poll-Tick; `load` hängt an Dienst und Zeilenzahl
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tick, live])

  // am unteren Rand bleiben, sofern man nicht hochgescrollt hat
  useEffect(() => {
    const el = box.current
    if (!el || !lines) return
    if (stick.current) el.scrollTop = el.scrollHeight
  }, [lines])

  const onScroll = () => {
    const el = box.current
    if (!el) return
    stick.current = el.scrollTop + el.clientHeight >= el.scrollHeight - 32
  }

  const copyAll = async () => {
    const ok = await copyText((lines ?? []).join('\n'))
    notify(ok ? `${(lines ?? []).length} Zeilen kopiert` : 'Kopieren nicht möglich – bitte von Hand markieren', ok ? 'ok' : 'err')
  }

  return (
    <Card
      className="span-12 logs-card"
      icon={<IconTerminal />}
      title="Protokoll"
      hint={SERVICE_LABEL[service] + (live ? ' · aktualisiert sich mit dem Status' : '')}
      actions={
        <>
          <div className="seg" role="group" aria-label="Dienst">
            {SERVICES.map((s) => (
              <button
                key={s}
                type="button"
                className={cx('seg-btn', s === service && 'is-active')}
                aria-pressed={s === service}
                onClick={() => setService(s)}
              >
                {s}
              </button>
            ))}
          </div>
          <label className="select">
            <span className="sr-only">Zeilenzahl</span>
            <select value={count} onChange={(e) => setCount(Number(e.target.value) as (typeof COUNTS)[number])}>
              {COUNTS.map((c) => (
                <option key={c} value={c}>
                  {c} Zeilen
                </option>
              ))}
            </select>
          </label>
          <label className="switch" title="Mit dem Status aktualisieren">
            <input type="checkbox" checked={live} onChange={(e) => onLiveChange(e.target.checked)} />
            <span className="switch-track" aria-hidden="true" />
            Live
          </label>
          <button type="button" className="btn btn-ghost btn-icon" onClick={() => void load()} aria-label="Protokoll neu laden" title="Protokoll neu laden">
            <IconRefresh className={loading ? 'spin' : undefined} />
          </button>
          <button type="button" className="btn btn-ghost btn-icon" onClick={() => void copyAll()} aria-label="Protokoll kopieren" title="Protokoll kopieren">
            <IconCopy />
          </button>
        </>
      }
    >
      <div className="logs" ref={box} onScroll={onScroll} role="log" aria-live="off" aria-busy={loading}>
        {error ? (
          <div className="logs-empty logs-error">{error}</div>
        ) : !lines ? (
          <div className="logs-empty">Wird geladen …</div>
        ) : lines.length === 0 ? (
          <div className="logs-empty">Noch keine Zeilen – der Container hat bisher nichts ausgegeben.</div>
        ) : (
          lines.map((raw, i) => {
            const m = TS.exec(raw)
            const ts = m ? m[1].slice(11, 19) : ''
            const text = m ? m[2] : raw
            return (
              <div key={i} className={cx('log-line', levelOf(text))}>
                <span className="log-n">{i + 1}</span>
                {ts && <span className="log-ts">{ts}</span>}
                <span className="log-t">{text || ' '}</span>
              </div>
            )
          })
        )}
      </div>
    </Card>
  )
}
