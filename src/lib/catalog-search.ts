/**
 * Busca do catálogo nos construtores de orçamento.
 *
 * Ignora acento, caixa e espaços extras, e exige que cada palavra digitada
 * apareça em algum dos campos (nome, nome comercial, SKU interno ou SKU do
 * fornecedor) — "adesivo person" acha "Adesivo Personalizado".
 */

export type CatalogSearchable = {
  name: string;
  commercial_name?: string | null;
  internal_sku?: string | null;
  supplier_sku?: string | null;
};

export function normalizeSearch(value: string | null | undefined): string {
  return (value ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

export function matchesCatalogSearch(product: CatalogSearchable, term: string): boolean {
  const tokens = normalizeSearch(term).split(" ").filter(Boolean);
  if (tokens.length === 0) return true;
  const haystack = normalizeSearch(
    [product.name, product.commercial_name, product.internal_sku, product.supplier_sku]
      .filter(Boolean)
      .join(" "),
  );
  return tokens.every((token) => haystack.includes(token));
}

/** Mensagem para a lista vazia: distingue falha de consulta de busca sem resultado. */
export function catalogEmptyMessage(state: {
  isLoading: boolean;
  error: unknown;
  total: number;
  term: string;
}): string {
  if (state.isLoading) return "Carregando catálogo…";
  if (state.error) {
    const detail =
      state.error instanceof Error
        ? state.error.message
        : typeof state.error === "object" && state.error && "message" in state.error
          ? String((state.error as { message: unknown }).message)
          : "";
    return `Não foi possível carregar o catálogo${detail ? `: ${detail}` : "."}`;
  }
  if (state.total === 0) return "Nenhum produto ativo no catálogo.";
  return state.term.trim()
    ? `Nenhum produto encontrado para "${state.term.trim()}".`
    : "Nenhum produto encontrado.";
}
