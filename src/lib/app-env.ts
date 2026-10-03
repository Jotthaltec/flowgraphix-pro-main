/**
 * Qual banco o CRM está usando, deduzido da URL do Supabase.
 *
 * Existe porque o Vite carrega `.env.local` em todos os modos, inclusive no
 * `vite build`: um arquivo local apontando para 127.0.0.1 já gerou builds de
 * produção que só funcionariam na máquina de quem compilou. O mesmo
 * classificador alimenta a trava do `vite.config.ts` e o selo do cabeçalho.
 *
 * Sem dependências de propósito: é importado pelo `vite.config.ts`.
 */

/** Projeto Supabase compartilhado pela loja e pelo CRM em produção. */
export const PRODUCTION_PROJECT_REF = "gkbbzypdakjrvxwvfjlc";

export type AppEnvironment = "local" | "homologacao" | "producao" | "desconhecido";

const LOCAL_HOSTS = new Set([
  "localhost",
  "127.0.0.1",
  "0.0.0.0",
  "::1",
  "[::1]",
  "host.docker.internal",
]);

export function classifySupabaseUrl(url: string | undefined | null): AppEnvironment {
  const raw = url?.trim();
  if (!raw) return "desconhecido";

  let host: string;
  try {
    host = new URL(raw).hostname.toLowerCase();
  } catch {
    return "desconhecido";
  }

  if (LOCAL_HOSTS.has(host) || host.endsWith(".localhost")) return "local";
  if (host === `${PRODUCTION_PROJECT_REF}.supabase.co`) return "producao";
  if (host.endsWith(".supabase.co")) return "homologacao";
  return "desconhecido";
}

/**
 * Motivo para recusar uma build de produção, ou `null` se ela pode seguir.
 *
 * Só a produção é aceita: um projeto de homologação publicado como produção
 * seria o mesmo erro silencioso, com outro endereço.
 */
export function productionBuildProblem(urls: Record<string, string | undefined>): string | null {
  const problems = Object.entries(urls)
    .filter(([, value]) => value !== undefined && value.trim() !== "")
    .map(([name, value]) => [name, value!, classifySupabaseUrl(value)] as const)
    .filter(([, , env]) => env !== "producao")
    .map(([name, value, env]) => `${name}=${value} (${env})`);

  const configured = Object.values(urls).some((value) => value?.trim());
  if (!configured) return "nenhuma URL do Supabase configurada (VITE_SUPABASE_URL / SUPABASE_URL)";
  return problems.length ? problems.join(", ") : null;
}

export const APP_ENVIRONMENT_LABEL: Record<AppEnvironment, string> = {
  local: "Banco local",
  homologacao: "Homologação",
  producao: "Produção",
  desconhecido: "Banco desconhecido",
};

/* ==========================================================================
   Quem pode gravar em produção — mesma regra do site (Nexus-Printi,
   src/lib/supabase/environment.ts).

   O banco de produção só aceita gravação a partir do deploy de produção da
   Vercel. Preview e build local apontando para produção ficam SOMENTE
   LEITURA: sem chave administrativa e com as escritas barradas antes de sair
   da aplicação. Não existe projeto de homologação na nuvem; a jornada
   completa roda na homologação local (scripts/homolog-local.sh).
   ========================================================================== */

export type DeployEnv = "production" | "preview" | "development" | "local";

/** `vercelEnv` é o VERCEL_ENV da build (embutido como VITE_DEPLOY_ENV). */
export function resolveDeployEnv(input: { vercelEnv?: string | null; dev?: boolean }): DeployEnv {
  if (input.dev) return "development";
  if (input.vercelEnv === "production") return "production";
  if (input.vercelEnv === "preview" || input.vercelEnv === "development") return "preview";
  return "local";
}

export function productionWritesAllowed(
  deployEnv: DeployEnv,
  supabaseUrl: string | undefined,
): boolean {
  return classifySupabaseUrl(supabaseUrl) !== "producao" || deployEnv === "production";
}

/** Motivo para recusar a build de preview, ou `null`. */
export function previewBuildProblem(input: {
  deployEnv: DeployEnv;
  hasAdminKey: boolean;
}): string | null {
  if (input.deployEnv === "preview" && input.hasAdminKey) {
    return (
      "SUPABASE_SERVICE_ROLE_KEY/SUPABASE_SECRET_KEY está definida no ambiente Preview da Vercel. " +
      "O preview lê a produção em modo somente leitura e não pode ter a chave administrativa: remova-a do Preview."
    );
  }
  return null;
}

/** RPCs que só leem (são POST no PostgREST): liberadas no modo somente leitura. */
export const READ_ONLY_RPCS: ReadonlySet<string> = new Set([
  "data_mode",
  "marketing_overview",
  "marketing_signal_status",
  "marketing_correction_options",
  "marketing_attributed_orders",
  "meta_capi_config",
]);

const SAFE_METHODS = new Set(["GET", "HEAD", "OPTIONS"]);
const AUTH_ALLOWED = [/^\/auth\/v1\/token$/, /^\/auth\/v1\/logout$/];
const STORAGE_ALLOWED = [/^\/storage\/v1\/object\/list\//, /^\/storage\/v1\/object\/sign\//];

export function isWriteRequest(method: string | undefined, url: string): boolean {
  if (SAFE_METHODS.has((method ?? "GET").toUpperCase())) return false;
  let path: string;
  try {
    path = new URL(url).pathname;
  } catch {
    return true;
  }
  const rpc = /^\/rest\/v1\/rpc\/([^/?]+)$/.exec(path);
  if (rpc) return !READ_ONLY_RPCS.has(decodeURIComponent(rpc[1]));
  if (path.startsWith("/auth/v1/")) return !AUTH_ALLOWED.some((re) => re.test(path));
  if (path.startsWith("/storage/v1/")) return !STORAGE_ALLOWED.some((re) => re.test(path));
  return true;
}

export const READ_ONLY_MESSAGE =
  "Ambiente somente leitura: este endereço lê os dados de produção, mas não grava nada.";

/** fetch dos clients Supabase no modo somente leitura: escritas recebem 403. */
export function readOnlyFetch(base: typeof fetch = fetch): typeof fetch {
  return async (input, init) => {
    const request = input instanceof Request ? input : null;
    const url = request ? request.url : String(input);
    const method = init?.method ?? request?.method ?? "GET";
    if (isWriteRequest(method, url)) {
      return new Response(
        JSON.stringify({
          code: "READ_ONLY_ENVIRONMENT",
          message: READ_ONLY_MESSAGE,
          details: null,
          hint: null,
          msg: READ_ONLY_MESSAGE,
          error: "read_only_environment",
          error_description: READ_ONLY_MESSAGE,
        }),
        { status: 403, headers: { "content-type": "application/json" } },
      );
    }
    return base(input, init);
  };
}
