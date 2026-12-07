import { IconAlert, IconCheck } from './Icons'
import { cx } from './ui'
import type { Toast } from '../hooks'

export function Toasts({ toasts }: { toasts: Toast[] }) {
  return (
    <div className="toasts" role="status" aria-live="polite">
      {toasts.map((t) => (
        <div key={t.id} className={cx('toast', `toast-${t.kind}`)}>
          {t.kind === 'ok' ? <IconCheck width="16" height="16" /> : <IconAlert width="16" height="16" />}
          {t.text}
        </div>
      ))}
    </div>
  )
}
