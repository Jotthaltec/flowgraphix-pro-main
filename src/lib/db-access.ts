import {
  READ_ONLY_MESSAGE,
  productionWritesAllowed,
  readOnlyFetch,
  resolveDeployEnv,
} from "./app-env";

/**
 * Ambiente desta build e acesso ao banco. VITE_DEPLOY_ENV é o VERCEL_ENV da
 * build, embutido pelo vite.config.ts (vale no navegador e no servidor).
 */
export const DEPLOY_ENV = resolveDeployEnv({
  vercelEnv: import.meta.env.VITE_DEPLOY_ENV,
  dev: import.meta.env.DEV,
});

export function isDatabaseReadOnly(supabaseUrl: string | undefined): boolean {
  return !productionWritesAllowed(DEPLOY_ENV, supabaseUrl);
}

/** Opção `global.fetch` dos clients: barra escritas quando o banco é só leitura. */
export function supabaseFetchFor(supabaseUrl: string | undefined): typeof fetch | undefined {
  return isDatabaseReadOnly(supabaseUrl) ? readOnlyFetch() : undefined;
}

/** Chave administrativa só existe onde a produção aceita gravação. */
export function assertAdminAllowed(supabaseUrl: string | undefined): void {
  if (isDatabaseReadOnly(supabaseUrl)) {
    throw new Error(`Operação administrativa indisponível. ${READ_ONLY_MESSAGE}`);
  }
}
