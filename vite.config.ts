import react from '@vitejs/plugin-react'
import { defineConfig, loadEnv } from 'vite'

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), '')
  const apiKey = env.VITE_SUPABASE_PUBLISHABLE_KEY ?? env.VITE_SUPABASE_ANON_KEY

  if (apiKey?.startsWith('sb_secret_')) {
    throw new Error('A secret Supabase API key cannot be included in a browser build. Use an sb_publishable_ key.')
  }

  return {
    base: '/OSDT/',
    plugins: [react()],
  }
})
