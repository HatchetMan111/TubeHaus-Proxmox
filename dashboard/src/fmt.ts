// Zahl- und Zeitformate, deutsch

const nf = new Intl.NumberFormat('de-DE')

export function formatBytes(bytes: number, digits = 1): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const i = Math.min(units.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)))
  const v = bytes / 1024 ** i
  return `${v.toLocaleString('de-DE', { maximumFractionDigits: i === 0 ? 0 : digits })} ${units[i]}`
}

/** 2 GB von 4 GB, in derselben Einheit */
export function formatBytesPair(used: number, total: number): string {
  if (!Number.isFinite(total) || total <= 0) return '–'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  const i = Math.min(units.length - 1, Math.floor(Math.log(total) / Math.log(1024)))
  const d = i === 0 ? 0 : 1
  const f = (b: number) => b.toLocaleString('de-DE', { maximumFractionDigits: d })
  return `${f(used / 1024 ** i)} von ${f(total / 1024 ** i)} ${units[i]}`
}

export function formatUptime(seconds: number | null | undefined): string {
  if (seconds === null || seconds === undefined || !Number.isFinite(seconds) || seconds < 0) return '–'
  const s = Math.floor(seconds)
  const d = Math.floor(s / 86400)
  const h = Math.floor((s % 86400) / 3600)
  const m = Math.floor((s % 3600) / 60)
  if (d > 0) return `${d} ${d === 1 ? 'Tag' : 'Tage'} ${h} Std.`
  if (h > 0) return `${h} Std. ${m} min`
  if (m > 0) return `${m} min ${s % 60} s`
  return `${s} s`
}

export function formatClock(ts: number | null): string {
  if (!ts) return '–'
  return new Date(ts).toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit', second: '2-digit' })
}

export function formatPercent(used: number, total: number): number {
  if (!Number.isFinite(total) || total <= 0) return 0
  return Math.max(0, Math.min(100, (used / total) * 100))
}

export function formatNumber(n: number | null | undefined): string {
  if (n === null || n === undefined || !Number.isFinite(n)) return '–'
  return nf.format(n)
}

export function hostOf(url: string): string {
  try {
    return new URL(url).host
  } catch {
    return url
  }
}
