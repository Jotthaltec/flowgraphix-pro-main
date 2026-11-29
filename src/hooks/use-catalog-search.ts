import { useEffect, useMemo, useState } from "react";
import { predictCompletion, rankCatalog, type CatalogSearchable } from "@/lib/catalog-search";

/**
 * Busca preditiva do catálogo: ranking por relevância, sugestão do fim da
 * palavra (Tab ou → aceita) e navegação pelo teclado (↑ ↓ Enter, Esc fecha).
 */
export function useCatalogSearch<T extends CatalogSearchable>(
  products: readonly T[],
  term: string,
) {
  const results = useMemo(() => rankCatalog(products, term), [products, term]);
  const completion = useMemo(() => predictCompletion(products, term), [products, term]);
  const [activeIndex, setActiveIndex] = useState(0);

  useEffect(() => setActiveIndex(0), [term, products]);

  return { results, completion, activeIndex, setActiveIndex };
}

/** Rola a lista para manter o item ativo visível. */
export function useScrollActiveIntoView(listId: string, activeIndex: number) {
  useEffect(() => {
    document.getElementById(`${listId}-${activeIndex}`)?.scrollIntoView({ block: "nearest" });
  }, [listId, activeIndex]);
}
