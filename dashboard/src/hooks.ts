import { useCallback, useEffect, useRef, useState } from 'react'
import { api } from './api'
import type { Status } from './types'

/** Status alle 10 s neu holen; pausiert, solange der Tab unsichtbar ist */
export const REFRESH_MS = 10000

export function useStatus() {
  const [status, setStatus] = useState<Status | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [lastUpdated, setLastUpdated] = useState<number | null>(null)
  const [refreshing, setRefreshing] = useState(false)
  const busy = useRef(false)
  const again = useRef(false)

  const refresh = useCallback(async (manual = false) => {
    // nie zwei Anfragen parallel; ein Klick während einer laufenden Abfrage wird nachgeholt
    if (busy.current) {
      if (manual) again.current = true
      return
    }
    busy.current = true
    if (manual) setRefreshing(true)
    try {
      const s = await api.status()
      setStatus(s)
      setError(null)
      setLastUpdated(Date.now())
    } catch (e) {
      if (e instanceof DOMException && e.name === 'AbortError') return
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      busy.current = false
      if (manual) setRefreshing(false)
      if (again.current) {
        again.current = false
        void refresh(true)
      }
    }
  }, [])

  useEffect(() => {
    void refresh()
    const t = window.setInterval(() => {
      if (!document.hidden) void refresh()
    }, REFRESH_MS)
    const onVisible = () => {
      if (!document.hidden) void refresh()
    }
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      window.clearInterval(t)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [refresh])

  return { status, error, lastUpdated, refreshing, refresh }
}

export type Theme = 'dark' | 'light'

function initialTheme(): Theme {
  try {
    const saved = localStorage.getItem('th-theme')
    if (saved === 'dark' || saved === 'light') return saved
  } catch {
    /* localStorage gesperrt */
  }
  return window.matchMedia?.('(prefers-color-scheme: light)').matches ? 'light' : 'dark'
}

export function useTheme(): [Theme, () => void] {
  const [theme, setTheme] = useState<Theme>(initialTheme)
  useEffect(() => {
    document.documentElement.dataset.theme = theme
    try {
      localStorage.setItem('th-theme', theme)
    } catch {
      /* nicht schlimm */
    }
  }, [theme])
  const toggle = useCallback(() => setTheme((t) => (t === 'dark' ? 'light' : 'dark')), [])
  return [theme, toggle]
}

export interface Toast {
  id: number
  text: string
  kind: 'ok' | 'err'
}

export function useToasts() {
  const [toasts, setToasts] = useState<Toast[]>([])
  const nextId = useRef(0)
  const notify = useCallback((text: string, kind: Toast['kind'] = 'ok') => {
    const id = ++nextId.current
    setToasts((t) => [...t.slice(-2), { id, text, kind }])
    window.setTimeout(() => setToasts((t) => t.filter((x) => x.id !== id)), 2600)
  }, [])
  return { toasts, notify }
}

export type Notify = (text: string, kind?: Toast['kind']) => void
