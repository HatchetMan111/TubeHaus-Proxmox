import { useCallback, useEffect, useState } from 'react'
import { Header } from './components/Header'
import { ErrorState, Hero, LoadingState, SetupCard } from './components/Hero'
import { NetworkCard, ResourcesCard, ServerCard, ServicesCard } from './components/Cards'
import { LogsCard } from './components/LogsCard'
import { Toasts } from './components/Toasts'
import { useTheme, useToasts, useStatus } from './hooks'
import { deriveOverall, OVERALL_META } from './state'

export default function App() {
  const { status, error, lastUpdated, refreshing, refresh } = useStatus()
  const [theme, toggleTheme] = useTheme()
  const { toasts, notify } = useToasts()
  const [live, setLive] = useState(true)
  const overall = deriveOverall(status, error)
  const meta = OVERALL_META[overall]

  const onRefresh = useCallback(() => {
    void refresh(true)
  }, [refresh])

  useEffect(() => {
    document.title = `${meta.short} · TubeHaus Control`
  }, [meta.short])

  return (
    <div className="app">
      <Header
        overall={overall}
        status={status}
        theme={theme}
        refreshing={refreshing}
        onRefresh={onRefresh}
        onToggleTheme={toggleTheme}
      />
      <main className="main">
        {!status ? (
          error ? (
            <ErrorState message={error} onRetry={onRefresh} />
          ) : (
            <LoadingState />
          )
        ) : (
          <>
            <Hero overall={overall} status={status} error={error} lastUpdated={lastUpdated} />
            {status.setup.needed && <SetupCard status={status} notify={notify} />}
            <div className="grid">
              <ServicesCard services={status.stack.services} />
              <ServerCard status={status} />
              <ResourcesCard status={status} />
              <NetworkCard status={status} />
              <LogsCard live={live} onLiveChange={setLive} tick={lastUpdated} notify={notify} />
            </div>
          </>
        )}
      </main>
      <footer className="foot">
        <span>
          TubeHaus Control · Installer v{status?.installer_version ?? '–'} · Image {status?.image_tag ?? '–'}
        </span>
        <span>
          Schreibgeschützt – Änderungen laufen über den Installer (<code className="mono">--update</code>,{' '}
          <code className="mono">--status</code>).
        </span>
      </footer>
      <Toasts toasts={toasts} />
    </div>
  )
}
