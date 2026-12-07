import type { LogsResponse, Status } from './types'

export class ApiError extends Error {
  status: number
  constructor(message: string, status: number) {
    super(message)
    this.name = 'ApiError'
    this.status = status
  }
}

async function getJson<T>(url: string, signal?: AbortSignal): Promise<T> {
  let res: Response
  try {
    res = await fetch(url, { signal, cache: 'no-store', headers: { Accept: 'application/json' } })
  } catch (e) {
    if (e instanceof DOMException && e.name === 'AbortError') throw e
    throw new ApiError('Dashboard-API nicht erreichbar (nginx oder tubehaus-control gestoppt?)', 0)
  }
  const text = await res.text()
  let data: unknown = null
  try {
    data = text ? JSON.parse(text) : null
  } catch {
    data = null
  }
  const msg = (data as { error?: string } | null)?.error
  if (!res.ok) throw new ApiError(msg || `HTTP ${res.status}`, res.status)
  return data as T
}

export const api = {
  status: (signal?: AbortSignal) => getJson<Status>('/api/status', signal),
  logs: (service: string, lines: number, signal?: AbortSignal) =>
    getJson<LogsResponse>(`/api/logs?service=${encodeURIComponent(service)}&lines=${lines}`, signal),
}

/** In die Zwischenablage – mit Fallback für Browser ohne Clipboard-API (kein HTTPS im LAN) */
export async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text)
    return true
  } catch {
    /* Fallback unten */
  }
  try {
    const ta = document.createElement('textarea')
    ta.value = text
    ta.setAttribute('readonly', '')
    ta.className = 'sr-only'
    document.body.appendChild(ta)
    ta.select()
    const ok = document.execCommand('copy')
    document.body.removeChild(ta)
    return ok
  } catch {
    return false
  }
}
