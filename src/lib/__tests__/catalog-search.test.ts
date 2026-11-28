import { describe, expect, it } from "vitest";
import { catalogEmptyMessage, matchesCatalogSearch, normalizeSearch } from "@/lib/catalog-search";

const adesivo = {
  name: "Adesivo Personalizado",
  commercial_name: null,
  internal_sku: null,
  supplier_sku: "FUT-123",
};
const cartao = {
  name: "Cartão de Visita",
  commercial_name: "Cartão Premium",
  internal_sku: "CV-01",
};

describe("normalizeSearch", () => {
  it("remove acento, caixa e espaços extras", () => {
    expect(normalizeSearch("  Cartão   de VISITA ")).toBe("cartao de visita");
  });
});

describe("matchesCatalogSearch", () => {
  it("acha pelo nome completo e por pedaços de palavras", () => {
    expect(matchesCatalogSearch(adesivo, "Adesivo Personalizado")).toBe(true);
    expect(matchesCatalogSearch(adesivo, "adesivo person")).toBe(true);
    expect(matchesCatalogSearch(adesivo, "personalizado adesivo")).toBe(true);
  });

  it("ignora acento nos dois sentidos", () => {
    expect(matchesCatalogSearch(cartao, "cartao")).toBe(true);
    expect(matchesCatalogSearch({ name: "Cartao" }, "cartão")).toBe(true);
  });

  it("acha por nome comercial, SKU interno e SKU do fornecedor", () => {
    expect(matchesCatalogSearch(cartao, "premium")).toBe(true);
    expect(matchesCatalogSearch(cartao, "cv-01")).toBe(true);
    expect(matchesCatalogSearch(adesivo, "fut-123")).toBe(true);
  });

  it("exige todas as palavras", () => {
    expect(matchesCatalogSearch(adesivo, "adesivo vinil")).toBe(false);
  });

  it("busca vazia aceita tudo", () => {
    expect(matchesCatalogSearch(adesivo, "   ")).toBe(true);
  });
});

describe("catalogEmptyMessage", () => {
  it("mostra a falha da consulta em vez de 'nenhum produto'", () => {
    const msg = catalogEmptyMessage({
      isLoading: false,
      error: { message: "permission denied" },
      total: 0,
      term: "adesivo",
    });
    expect(msg).toBe("Não foi possível carregar o catálogo: permission denied");
  });

  it("separa catálogo vazio de busca sem resultado", () => {
    expect(catalogEmptyMessage({ isLoading: false, error: null, total: 0, term: "" })).toBe(
      "Nenhum produto ativo no catálogo.",
    );
    expect(catalogEmptyMessage({ isLoading: false, error: null, total: 5, term: "xyz" })).toBe(
      'Nenhum produto encontrado para "xyz".',
    );
  });
});
