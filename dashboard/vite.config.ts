import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Statischer Build → dashboard/dist (wird committet und im LXC von nginx
// ausgeliefert; kein Node im Container). Relative Asset-Pfade, damit das
// Dashboard auch unter einem Pfad-Präfix hinter einem Reverse-Proxy läuft.
export default defineConfig({
  plugins: [react()],
  base: './',
  build: {
    outDir: 'dist',
    sourcemap: false,
    assetsDir: 'assets',
    emptyOutDir: true,
  },
  server: { host: '127.0.0.1', port: 5173 },
})
