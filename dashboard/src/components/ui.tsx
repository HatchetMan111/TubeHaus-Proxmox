import type { CSSProperties, ReactNode } from 'react'

export type Tone = 'ok' | 'warn' | 'bad' | 'off' | 'info'

/** Klassennamen zusammenfügen, leere überspringen */
export function cx(...parts: Array<string | false | null | undefined>): string {
  return parts.filter(Boolean).join(' ')
}

export function Led({ tone = 'ok', pulse = false, size = 'md' }: { tone?: Tone; pulse?: boolean; size?: 'sm' | 'md' | 'lg' }) {
  return <span className={cx('led', `led-${tone}`, `led-${size}`, pulse && 'led-pulse')} aria-hidden="true" />
}

export function Card({
  title,
  hint,
  icon,
  actions,
  className,
  children,
}: {
  title: ReactNode
  hint?: ReactNode
  icon?: ReactNode
  actions?: ReactNode
  className?: string
  children: ReactNode
}) {
  return (
    <section className={cx('card', className)}>
      <header className="card-head">
        <div className="card-title">
          {icon && <span className="card-icon">{icon}</span>}
          <div>
            <h2>{title}</h2>
            {hint && <p>{hint}</p>}
          </div>
        </div>
        {actions && <div className="card-actions">{actions}</div>}
      </header>
      <div className="card-body">{children}</div>
    </section>
  )
}

export function Bar({ value, tone = 'accent', label }: { value: number; tone?: 'accent' | Tone; label: string }) {
  return (
    <div className="bar" role="img" aria-label={label}>
      <div className={cx('bar-fill', `fill-${tone}`)} style={{ '--pct': `${value}%` } as CSSProperties} />
    </div>
  )
}

export function Kv({ items }: { items: Array<{ k: ReactNode; v: ReactNode; tone?: Tone }> }) {
  return (
    <dl className="kv">
      {items.map((it, i) => (
        <div className="kv-row" key={i}>
          <dt>{it.k}</dt>
          <dd className={it.tone ? `tone-${it.tone}` : undefined}>{it.v}</dd>
        </div>
      ))}
    </dl>
  )
}

export function Mono({ children }: { children: ReactNode }) {
  return <code className="mono">{children}</code>
}
