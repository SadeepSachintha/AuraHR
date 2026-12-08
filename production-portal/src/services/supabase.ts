import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL || '';
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY || '';

/**
 * Rejects privileged Supabase secret / service_role keys so they can never be
 * used inside a browser bundle even if misconfigured in environment variables.
 */
function isPrivilegedSupabaseKey(key: string): boolean {
  if (!key) return false;
  if (key.startsWith('sb_secret_')) return true;

  const parts = key.split('.');
  if (parts.length === 3) {
    try {
      const normalized = parts[1].replace(/-/g, '+').replace(/_/g, '/');
      const padded = normalized + '='.repeat((4 - (normalized.length % 4)) % 4);
      const payload = JSON.parse(atob(padded)) as { role?: string };
      if (payload?.role === 'service_role') {
        return true;
      }
    } catch {
      // Non-JWT or malformed key; handled below by client configuration checks.
    }
  }
  return false;
}

if (isPrivilegedSupabaseKey(supabaseAnonKey)) {
  throw new Error(
    'Refusing to initialize browser Supabase client with a privileged service_role/secret key. Use VITE_SUPABASE_ANON_KEY only.'
  );
}

export const isSupabaseConfigured = Boolean(supabaseUrl && supabaseAnonKey);

if (!isSupabaseConfigured) {
  console.warn(
    'Supabase public credentials (VITE_SUPABASE_URL / VITE_SUPABASE_ANON_KEY) are missing from build environment.'
  );
}

export const supabase = createClient(
  supabaseUrl || 'https://placeholder-url.supabase.co',
  supabaseAnonKey || 'placeholder-key'
);
