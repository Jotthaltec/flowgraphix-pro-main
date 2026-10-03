import { SidebarTrigger } from "@/components/ui/sidebar";
import { APP_ENVIRONMENT_LABEL, classifySupabaseUrl } from "@/lib/app-env";
import { isDatabaseReadOnly } from "@/lib/db-access";

const ENVIRONMENT = classifySupabaseUrl(import.meta.env.VITE_SUPABASE_URL);
// Preview ou build local sobre a produção: lê, mas não grava (lib/db-access).
const READ_ONLY = isDatabaseReadOnly(import.meta.env.VITE_SUPABASE_URL);

// Produção fica discreta; qualquer outro banco precisa saltar aos olhos.
const ENVIRONMENT_STYLE = {
  producao: "border-border text-muted-foreground",
  homologacao: "border-amber-500 bg-amber-500/15 text-amber-700 dark:text-amber-300",
  local: "border-sky-500 bg-sky-500/15 text-sky-700 dark:text-sky-300",
  desconhecido: "border-destructive bg-destructive/15 text-destructive",
} as const;

export function AppHeader({ title }: { title?: string }) {
  return (
    <header className="sticky top-0 z-30 flex h-16 items-center gap-3 border-b bg-card/80 backdrop-blur px-4 md:px-6">
      <SidebarTrigger />
      <span
        className={`shrink-0 rounded-md border px-2 py-0.5 text-xs font-medium ${READ_ONLY ? ENVIRONMENT_STYLE.homologacao : ENVIRONMENT_STYLE[ENVIRONMENT]}`}
        title={`Supabase: ${import.meta.env.VITE_SUPABASE_URL ?? "não configurado"}`}
      >
        {APP_ENVIRONMENT_LABEL[ENVIRONMENT]}
        {READ_ONLY ? " · somente leitura" : ""}
      </span>
      {title && <h1 className="hidden md:block text-lg font-semibold tracking-tight">{title}</h1>}
    </header>
  );
}
