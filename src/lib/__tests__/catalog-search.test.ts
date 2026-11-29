import { describe, expect, it } from "vitest";
import {
  catalogEmptyMessage,
  editDistance,
  highlightSegments,
  matchesCatalogSearch,
  normalizeSearch,
  predictCompletion,
  rankCatalog,
} from "@/lib/catalog-search";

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

const catalogo = [
  { name: "Banner em Lona", internal_sku: "BN-01" },
  { name: "Adesivo Vinil Recortado", supplier_sku: "FUT-900" },
  adesivo,
  { name: "Etiqueta Adesiva", internal_sku: "ET-10" },
  cartao,
  { name: "Cartão de Visita Laminado", internal_sku: "CV-02" },
];

describe("editDistance", () => {
  it("conta troca, falta, sobra e inversão de letras", () => {
    expect(editDistance("adesivo", "adesivo")).toBe(0);
    expect(editDistance("adeivo", "adesivo")).toBe(1);
    expect(editDistance("adesvio", "adesivo")).toBe(1);
    expect(editDistance("banner", "lona", 2)).toBe(3);
  });
});

describe("rankCatalog", () => {
  it("coloca primeiro o nome que começa com o termo", () => {
    const nomes = rankCatalog(catalogo, "adesivo").map((p) => p.name);
    expect(nomes.slice(0, 2)).toEqual(["Adesivo Personalizado", "Adesivo Vinil Recortado"]);
    expect(nomes).not.toContain("Banner em Lona");
  });

  it("SKU exato vem primeiro", () => {
    expect(rankCatalog(catalogo, "cv-02")[0].name).toBe("Cartão de Visita Laminado");
  });

  it("tolera um erro de digitação em palavras de 4+ letras", () => {
    expect(rankCatalog(catalogo, "adeivo personalizado")[0].name).toBe("Adesivo Personalizado");
    expect(rankCatalog(catalogo, "banenr").map((p) => p.name)).toEqual(["Banner em Lona"]);
  });

  it("não inventa resultado para palavra curta errada", () => {
    expect(rankCatalog(catalogo, "xyz")).toEqual([]);
  });

  it("termo vazio mantém a ordem original", () => {
    expect(rankCatalog(catalogo, " ")).toEqual(catalogo);
  });
});

describe("predictCompletion", () => {
  it("completa a palavra mais comum entre os produtos", () => {
    expect(predictCompletion(catalogo, "ades")).toBe("adesivo");
    expect(predictCompletion(catalogo, "Cart")).toBe("Cartão");
  });

  it("usa as palavras anteriores para escolher", () => {
    expect(predictCompletion(catalogo, "adesivo p")).toBeNull();
    expect(predictCompletion(catalogo, "adesivo pe")).toBe("adesivo personalizado");
    expect(predictCompletion(catalogo, "adesivo vi")).toBe("adesivo vinil");
  });

  it("respeita maiúsculas digitadas", () => {
    expect(predictCompletion(catalogo, "BAN")).toBe("BANNER");
  });

  it("não sugere com espaço no fim, palavra completa ou sem candidato", () => {
    expect(predictCompletion(catalogo, "adesivo ")).toBeNull();
    expect(predictCompletion(catalogo, "banner")).toBeNull();
    expect(predictCompletion(catalogo, "zz")).toBeNull();
  });
});

describe("highlightSegments", () => {
  it("marca o trecho buscado, mesmo com acento diferente", () => {
    expect(highlightSegments("Cartão de Visita", "cartao")).toEqual([
      { text: "Cartão", match: true },
      { text: " de Visita", match: false },
    ]);
  });

  it("sem termo devolve o texto inteiro", () => {
    expect(highlightSegments("Banner", "")).toEqual([{ text: "Banner", match: false }]);
  });
});

describe("sinônimos", () => {
  const grafica = [
    { name: "Folheto em Couché Brilho" },
    { name: "Folder 2 Dobras" },
    { name: "Adesivo em Vinil" },
    { name: "Mouse Pad Personalizado" },
    { name: "Imã de Geladeira" },
    { name: "Caneca de Porcelana", keywords: "presente brinde" },
  ];

  it("flyer e panfleto acham folheto", () => {
    expect(rankCatalog(grafica, "flyer").map((p) => p.name)).toEqual(["Folheto em Couché Brilho"]);
    expect(rankCatalog(grafica, "panfleto").map((p) => p.name)).toEqual([
      "Folheto em Couché Brilho",
    ]);
  });

  it("vale para começo de palavra, termo de duas palavras e acento", () => {
    expect(rankCatalog(grafica, "panfl")[0].name).toBe("Folheto em Couché Brilho");
    expect(rankCatalog(grafica, "mousepad")[0].name).toBe("Mouse Pad Personalizado");
    expect(rankCatalog(grafica, "magnético")[0].name).toBe("Imã de Geladeira");
    expect(rankCatalog(grafica, "sticker vinil")[0].name).toBe("Adesivo em Vinil");
  });

  it("nome direto vale mais que sinônimo", () => {
    const lista = [{ name: "Adesivo em Vinil" }, { name: "Sticker Redondo" }];
    expect(rankCatalog(lista, "sticker").map((p) => p.name)).toEqual([
      "Sticker Redondo",
      "Adesivo em Vinil",
    ]);
  });

  it("palavras-chave casam com peso menor que o nome", () => {
    const lista = [
      { name: "Caneca de Porcelana", keywords: "brinde" },
      { name: "Brinde Corporativo" },
    ];
    expect(rankCatalog(lista, "brinde").map((p) => p.name)).toEqual([
      "Brinde Corporativo",
      "Caneca de Porcelana",
    ]);
  });

  it("completa com o sinônimo quando nenhum nome começa assim", () => {
    expect(predictCompletion(grafica, "fly")).toBe("flyer");
    expect(predictCompletion(grafica, "xica")).toBe("xicara");
    expect(predictCompletion([{ name: "Banner" }], "fly")).toBeNull();
  });
});
