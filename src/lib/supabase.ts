import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL
const supabaseApiKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY
  ?? import.meta.env.VITE_SUPABASE_ANON_KEY

export const isSupabaseConfigured = () => Boolean(supabaseUrl && supabaseApiKey)

let client: SupabaseClient | null = null

export function prepareTabSession(roomStorageKey?: string) {
  if (typeof window === 'undefined' || !supabaseUrl) return
  const projectRef = new URL(supabaseUrl).hostname.split('.')[0]
  const authStorageKey = `sb-${projectRef}-auth-token`
  if (window.sessionStorage.getItem(authStorageKey)) return

  const sharedSession = window.localStorage.getItem(authStorageKey)
  if (!sharedSession) return

  window.sessionStorage.setItem(authStorageKey, sharedSession)
  window.localStorage.removeItem(authStorageKey)
  if (roomStorageKey) {
    const sharedRoomId = window.localStorage.getItem(roomStorageKey)
    if (sharedRoomId) {
      window.sessionStorage.setItem(roomStorageKey, sharedRoomId)
      window.localStorage.removeItem(roomStorageKey)
    }
  }
}

export function getSupabase() {
  if (!isSupabaseConfigured()) throw new Error('Supabase n’est pas configuré.')
  if (supabaseApiKey?.startsWith('sb_secret_')) {
    throw new Error('La clé Supabase fournie est secrète ; configure une clé sb_publishable_ pour le navigateur.')
  }
  if (!client) {
    prepareTabSession()
    client = createClient(supabaseUrl, supabaseApiKey, {
      auth: { storage: window.sessionStorage, persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
    })
  }
  return client
}

export async function ensureAnonymousSession() {
  const supabase = getSupabase()
  const { data: { session }, error } = await supabase.auth.getSession()
  if (error) throw error
  if (session) return
  const { error: signInError } = await supabase.auth.signInAnonymously()
  if (signInError) throw signInError
}
