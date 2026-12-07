import { IconExternal, IconMoon, IconRefresh, IconSun, Mark } from './Icons'
import { Led, cx } from './ui'
import type { Theme } from '../hooks'
import { OVERALL_META, type Overall } from '../state'
import type { Status } from '../types'

export function Header({
  overall,
  status,
  theme,
  refreshing,
  onRefresh,
  onToggleTheme,
}: {
  overall: Overall
  status: Status | null
  theme: Theme
  refreshing: boolean
  onRefresh: () => void
  onToggleTheme: () => void
}) {
  const meta = OVERALL_META[overall]
  return (
    <header className="topbar">
      <div className="topbar-inner">
        <a className="brand" href="./" aria-label="TubeHaus Control – Startseite">
          <Mark />
          <div className="brand-text">
            <strong>TubeHaus Control</strong>
            <span>LXC {status?.ct.hostname || 'tubehaus'}</span>
          </div>
        </a>
        <div className="topbar-actions">
          <span className={cx('chip', `chip-${meta.tone}`)} title={meta.title}>
            <Led tone={meta.tone} size="sm" pulse={overall === 'starting'} />
            {meta.short}
          </span>
          {status?.url && (
            <a className="btn btn-primary" href={status.url} target="_blank" rel="noopener noreferrer">
              TubeHaus öffnen
              <IconExternal width="16" height="16" />
            </a>
          )}
          <button
            type="button"
            className="btn btn-ghost btn-icon"
            onClick={onRefresh}
            aria-label="Status aktualisieren"
            title="Status aktualisieren"
          >
            <IconRefresh className={refreshing ? 'spin' : undefined} />
          </button>
          <button
            type="button"
            className="btn btn-ghost btn-icon"
            onClick={onToggleTheme}
            aria-label={theme === 'dark' ? 'Helles Design' : 'Dunkles Design'}
            title={theme === 'dark' ? 'Helles Design' : 'Dunkles Design'}
          >
            {theme === 'dark' ? <IconSun /> : <IconMoon />}
          </button>
        </div>
      </div>
    </header>
  )
}
