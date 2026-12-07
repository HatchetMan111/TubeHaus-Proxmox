import type { Status } from './types'
import type { Tone } from './components/ui'

export type Overall = 'loading' | 'error' | 'setup' | 'starting' | 'degraded' | 'running'

/** Aus API-Antwort und letztem Fehler den Gesamtzustand ableiten */
export function deriveOverall(status: Status | null, error: string | null): Overall {
  if (!status) return error ? 'error' : 'loading'
  if (status.stack.state === 'running') return status.setup.needed ? 'setup' : 'running'
  if (status.stack.state === 'starting') return 'starting'
  return 'degraded'
}

export const OVERALL_META: Record<Overall, { short: string; title: string; text: string; tone: Tone }> = {
  loading: {
    short: 'Lädt …',
    title: 'Status wird geladen',
    text: 'Die Status-API wird zum ersten Mal abgefragt.',
    tone: 'off',
  },
  error: {
    short: 'Offline',
    title: 'Dashboard-API nicht erreichbar',
    text: 'nginx oder der Dienst tubehaus-control antwortet nicht. TubeHaus selbst kann trotzdem laufen.',
    tone: 'bad',
  },
  setup: {
    short: 'Einrichtung',
    title: 'Ersteinrichtung nötig',
    text: 'Der Server läuft, verlangt aber beim ersten Öffnen den Setup-Code. Er steht in der Karte unten.',
    tone: 'warn',
  },
  starting: {
    short: 'Startet',
    title: 'Der Stack startet',
    text: 'Die Container kommen gerade hoch. Diese Seite aktualisiert sich von selbst.',
    tone: 'info',
  },
  degraded: {
    short: 'Eingeschränkt',
    title: 'Nicht alles läuft',
    text: 'Mindestens ein Dienst ist unten oder meldet sich nicht. Details bei „Dienste“ und im Protokoll.',
    tone: 'bad',
  },
  running: {
    short: 'Läuft',
    title: 'Alles läuft',
    text: 'TubeHaus ist bereit. Die Adresse steht bei „Netzwerk“ – oder oben rechts „TubeHaus öffnen“.',
    tone: 'ok',
  },
}
