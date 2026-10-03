import { createClient } from "@supabase/supabase-js";
import { supabaseFetchFor } from "@/lib/db-access";

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
// Suporte as variáveis de ambiente (PUBLISHABLE_KEY) ou o padrão normal (ANON_KEY)
const supabaseAnonKey =
  import.meta.env.VITE_SUPABASE_ANON_KEY || import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY;

if (!supabaseUrl || !supabaseAnonKey) {
  console.error(
    "Faltam variáveis de ambiente do Supabase (VITE_SUPABASE_URL ou VITE_SUPABASE_ANON_KEY)",
  );
}

const readOnlyFetch = supabaseFetchFor(supabaseUrl);
export const supabase = createClient(supabaseUrl || "", supabaseAnonKey || "", {
  global: readOnlyFetch ? { fetch: readOnlyFetch } : undefined,
  auth: {
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: true,
  },
});
