// Form der Antworten der Status-API (control/tubehaus_control.py)

export type StackState = 'down' | 'starting' | 'degraded' | 'running'

export interface ContainerService {
  id: string
  name: string
  service: string
  state: string
  health: string | null
  uptime_s: number | null
  image: string
  exit_code: string | null
}

/** GET /api/p/health des TubeHaus-Servers, wie ihn Upstream ausgeben würde */
export interface TubeHausHealth {
  ok?: boolean
  version?: string
  accounts?: boolean
  public?: boolean
  guests?: boolean
  viewers?: number
  max_viewers?: number | null
  live_captions?: boolean
  live_caption_engines?: string[]
  max_height?: number | null
  name?: string | null
  warp_proxy?: boolean
  keep_on_server?: boolean
  sso?: string | null
  setup?: boolean
}

export interface Status {
  ok: boolean
  generated: number
  installer_version: string
  image_tag: string
  url: string
  port: number
  proxy: string
  sub_lang: string
  ct: {
    hostname: string
    ip: string
    uptime_s: number
    load: number[]
    cores: number
    mem: { total: number; available: number }
    disk: { total: number; used: number }
  }
  stack: { state: StackState; services: ContainerService[] }
  health: TubeHausHealth | null
  health_error: string | null
  setup: { needed: boolean; code: string | null }
}

export interface LogsResponse {
  service: string
  lines: string[]
  error?: string
}

export const SERVICES = ['tubehaus', 'web', 'bgutil'] as const
export type ServiceName = (typeof SERVICES)[number]

export const SERVICE_LABEL: Record<ServiceName, string> = {
  tubehaus: 'TubeHaus-Server',
  web: 'Web-UI (Caddy)',
  bgutil: 'PO-Token-Dienst',
}

export const SERVICE_HINT: Record<ServiceName, string> = {
  tubehaus: 'YouTube-Engine, Bibliothek, Live-Captions, Offline-Speicher',
  web: 'Das Front door auf Port 8080 – UI, API, Video-Streams',
  bgutil: 'PO-Tokens für yt-dlp, hält Live-Stream-URLs am Leben',
}
