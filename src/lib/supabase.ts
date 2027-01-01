import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL
const supabaseApiKey = import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY
  ?? import.meta.env.VITE_SUPABASE_ANON_KEY

export const isSupabaseConfigured = () => Boolean(supabaseUrl && supabaseApiKey)

let client: SupabaseClient | null = null

export function getSupabase() {
  if (!isSupabaseConfigured()) throw new Error('Supabase n’est pas configuré.')
  if (supabaseApiKey?.startsWith('sb_secret_')) {
    throw new Error('La clé Supabase fournie est secrète ; configure une clé sb_publishable_ pour le navigateur.')
  }
  if (!client) {
    client = createClient(supabaseUrl, supabaseApiKey, {
      auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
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
