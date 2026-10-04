/**
 * Mensagem de erro das RPCs para a tela — mesma regra do site
 * (Nexus-Printi/src/lib/rpc-error.ts). As funções canônicas do banco levantam
 * erros curtos para o usuário com estes códigos; o resto (rede, constraint,
 * bug) vira a mensagem genérica, sem expor detalhes internos.
 */
const USER_FACING_CODES = new Set(["42501", "P0002", "22023"]);

export function rpcErrorMessage(error: unknown, fallback: string): string {
  const e = error as { code?: unknown; message?: unknown } | null;
  if (
    e &&
    typeof e.code === "string" &&
    USER_FACING_CODES.has(e.code) &&
    typeof e.message === "string" &&
    e.message
  ) {
    return e.message;
  }
  return fallback;
}
