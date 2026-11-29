/**
 * Busca do catálogo nos construtores de orçamento.
 *
 * Ignora acento, caixa e espaços extras, e exige que cada palavra digitada
 * apareça em algum dos campos (nome, nome comercial, SKU interno ou SKU do
 * fornecedor) — "adesivo person" acha "Adesivo Personalizado".
 *
 * Busca preditiva:
 * - `rankCatalog` ordena por relevância (SKU exato, nome que começa com o termo,
 *   palavra inteira, começo de palavra, trecho) e tolera um erro de digitação
 *   em palavras de 4+ letras ("adeivo" acha "Adesivo"; 2 erros a partir de 7);
 * - `predictCompletion` sugere o fim da palavra que está sendo digitada, com
 *   base nas palavras dos produtos que ainda casam com o resto do termo;
 * - `highlightSegments` marca na tela o trecho do nome que casou;
 * - sinônimos do ramo gráfico (`CATALOG_SYNONYMS`): "flyer" acha "Folheto",
 *   "sticker" acha "Adesivo", "mousepad" acha "Mouse Pad".
 *
 * O mesmo arquivo existe na loja (Nexus-Printi/src/lib/catalog-search.ts);
 * mantenha os dois iguais.
 */

export type CatalogSearchable = {
  name: string;
  commercial_name?: string | null;
  internal_sku?: string | null;
  supplier_sku?: string | null;
  /** Texto secundário (descrição curta, categoria, tags): casa com peso menor. */
  keywords?: string | null;
};

/**
 * Grupos de termos equivalentes (já normalizados: sem acento, minúsculos).
 * Um termo pode ter mais de uma palavra ("mouse pad"). Quem digita qualquer
 * termo do grupo acha produtos com qualquer outro.
 */
export const CATALOG_SYNONYMS: readonly (readonly string[])[] = [
  ["flyer", "flayer", "folheto", "panfleto", "filipeta"],
  ["folder", "prospecto"],
  ["cartao", "card"],
  ["adesivo", "sticker", "autocolante"],
  ["etiqueta", "rotulo"],
  ["lona", "frontlight"],
  ["roll up", "rollup"],
  ["wind banner", "windbanner", "wind flag", "bandeira"],
  ["ima", "magnetico", "magneto"],
  ["caneca", "xicara", "mug"],
  ["camiseta", "camisa", "blusa", "tshirt", "t shirt"],
  ["bone", "cap"],
  ["ecobag", "eco bag", "sacola", "bolsa"],
  ["quadro", "canvas", "tela"],
  ["calendario", "folhinha"],
  ["bloco", "talao"],
  ["display", "expositor"],
  ["placa", "plaquinha"],
  ["cartaz", "poster"],
  ["mouse pad", "mousepad"],
  ["caderneta", "moleskine"],
];

export function normalizeSearch(value: string | null | undefined): string {
  return (value ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim();
}

function tokensOf(term: string): string[] {
  return normalizeSearch(term).split(" ").filter(Boolean);
}

function haystackOf(product: CatalogSearchable): string {
  return normalizeSearch(
    [product.name, product.commercial_name, product.internal_sku, product.supplier_sku]
      .filter(Boolean)
      .join(" "),
  );
}

export function matchesCatalogSearch(product: CatalogSearchable, term: string): boolean {
  const tokens = tokensOf(term);
  if (tokens.length === 0) return true;
  const haystack = haystackOf(product);
  return tokens.every((token) => haystack.includes(token));
}

// ---------------------------------------------------------------------------
// Ranking com tolerância a erro de digitação

/** Distância de edição com transposição (Damerau restrita), com corte em `max`. */
export function editDistance(a: string, b: string, max = 2): number {
  if (Math.abs(a.length - b.length) > max) return max + 1;
  const rows = a.length + 1;
  const cols = b.length + 1;
  const d: number[][] = Array.from({ length: rows }, (_, i) =>
    Array.from({ length: cols }, (_, j) => (i === 0 ? j : j === 0 ? i : 0)),
  );
  for (let i = 1; i < rows; i++) {
    let rowMin = Infinity;
    for (let j = 1; j < cols; j++) {
      const cost = a[i - 1] === b[j - 1] ? 0 : 1;
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost);
      if (i > 1 && j > 1 && a[i - 1] === b[j - 2] && a[i - 2] === b[j - 1]) {
        d[i][j] = Math.min(d[i][j], d[i - 2][j - 2] + 1);
      }
      rowMin = Math.min(rowMin, d[i][j]);
    }
    if (rowMin > max) return max + 1;
  }
  return d[a.length][b.length];
}

function typoBudget(token: string): number {
  if (token.length >= 7) return 2;
  if (token.length >= 4) return 1;
  return 0;
}

function isTypoOf(token: string, word: string): boolean {
  const budget = typoBudget(token);
  if (budget === 0) return false;
  if (editDistance(token, word, budget) <= budget) return true;
  // Palavra ainda sendo digitada: compara com o começo da palavra do catálogo.
  for (const len of [token.length, token.length + 1]) {
    if (word.length > len && editDistance(token, word.slice(0, len), budget) <= budget) {
      return true;
    }
  }
  return false;
}

type Indexed = {
  words: string[];
  skus: string[];
  name: string;
  haystack: string;
  extra: string[];
};

function splitWords(text: string): string[] {
  return normalizeSearch(text)
    .split(/[^a-z0-9]+/)
    .filter(Boolean);
}

/** Outros termos do mesmo grupo de sinônimos (token completo ou começo de um termo, 3+ letras). */
function synonymsOf(token: string): string[][] {
  if (token.length < 3) return [];
  const out: string[][] = [];
  for (const group of CATALOG_SYNONYMS) {
    const hit = group.find(
      (t) => t === token || t.replace(" ", "") === token || t.startsWith(token),
    );
    if (!hit) continue;
    for (const t of group) if (t !== token) out.push(t.split(" "));
  }
  return out;
}

function phraseIn(words: string[], phrase: string[]): boolean {
  return phrase.every((p) => words.some((w) => w === p || w.startsWith(p)));
}

function indexProduct(product: CatalogSearchable): Indexed {
  const textWords = normalizeSearch(
    [product.name, product.commercial_name].filter(Boolean).join(" "),
  )
    .split(/[^a-z0-9]+/)
    .filter(Boolean);
  const skus = [product.internal_sku, product.supplier_sku]
    .map((s) => normalizeSearch(s))
    .filter(Boolean);
  const skuWords = skus.flatMap((s) => s.split(/[^a-z0-9]+/).filter(Boolean));
  return {
    words: [...textWords, ...skuWords],
    skus,
    name: normalizeSearch(product.name),
    haystack: haystackOf(product),
    extra: splitWords(product.keywords ?? ""),
  };
}

function tokenScore(token: string, idx: Indexed): number {
  if (idx.skus.includes(token)) return 100;
  if (idx.words.includes(token)) return 30;
  if (idx.words.some((w) => w.startsWith(token))) return 20;
  if (idx.haystack.includes(token)) return 10;
  const synonyms = synonymsOf(token);
  if (synonyms.some((phrase) => phraseIn(idx.words, phrase))) return 8;
  if (idx.extra.some((w) => w === token || (token.length >= 3 && w.startsWith(token)))) return 6;
  if (idx.words.some((w) => isTypoOf(token, w))) return 4;
  if (synonyms.some((phrase) => phraseIn(idx.extra, phrase))) return 3;
  return 0;
}

/** Pontua um produto para o termo; 0 = não casa. Termo vazio vale 1 para todos. */
export function catalogScore(product: CatalogSearchable, term: string): number {
  const tokens = tokensOf(term);
  if (tokens.length === 0) return 1;
  const idx = indexProduct(product);
  let total = 0;
  for (const token of tokens) {
    const s = tokenScore(token, idx);
    if (s === 0) return 0;
    total += s;
  }
  const phrase = tokens.join(" ");
  if (idx.name === phrase) total += 80;
  else if (idx.name.startsWith(phrase)) total += 50;
  return total;
}

/** Filtra e ordena por relevância. Termo vazio mantém a ordem original. */
export function rankCatalog<T extends CatalogSearchable>(
  products: readonly T[],
  term: string,
): T[] {
  if (tokensOf(term).length === 0) return [...products];
  return products
    .map((product, order) => ({ product, order, score: catalogScore(product, term) }))
    .filter((r) => r.score > 0)
    .sort(
      (a, b) =>
        b.score - a.score || a.product.name.length - b.product.name.length || a.order - b.order,
    )
    .map((r) => r.product);
}

// ---------------------------------------------------------------------------
// Complemento da palavra que está sendo digitada

/**
 * Devolve o termo completo sugerido (o que o usuário digitou + o fim da
 * palavra), ou null. Só sugere com 2+ letras na última palavra, sem espaço no
 * fim, e entre os produtos que casam com as palavras anteriores.
 */
export function predictCompletion(
  products: readonly CatalogSearchable[],
  term: string,
): string | null {
  if (!term || /\s$/.test(term)) return null;
  const tokens = tokensOf(term);
  const last = tokens[tokens.length - 1];
  if (!last || last.length < 2) return null;
  const previous = tokens.slice(0, -1).join(" ");

  const counts = new Map<string, { display: string; count: number }>();
  for (const product of products) {
    if (previous && !matchesCatalogSearch(product, previous)) continue;
    const seen = new Set<string>();
    for (const raw of [product.name, product.commercial_name].filter(Boolean) as string[]) {
      for (const display of raw.normalize("NFC").split(/[^\p{L}\p{N}]+/u)) {
        const norm = normalizeSearch(display);
        if (norm.length <= last.length || !norm.startsWith(last) || seen.has(norm)) continue;
        if (norm.length !== display.length) continue; // letra que não mapeia 1:1
        seen.add(norm);
        const entry = counts.get(norm);
        if (entry) entry.count++;
        else counts.set(norm, { display, count: 1 });
      }
    }
  }
  let best: { norm: string; display: string; count: number } | null = null;
  for (const [norm, { display, count }] of counts) {
    if (
      !best ||
      count > best.count ||
      (count === best.count &&
        (norm.length < best.norm.length || (norm.length === best.norm.length && norm < best.norm)))
    ) {
      best = { norm, display, count };
    }
  }
  if (!best) {
    // Nenhuma palavra do catálogo começa assim: tenta um sinônimo que leve a produto.
    for (const group of CATALOG_SYNONYMS) {
      for (const t of group) {
        if (t.includes(" ") || t.length <= last.length || !t.startsWith(last)) continue;
        const candidate = previous ? `${previous} ${t}` : t;
        if (products.some((p) => catalogScore(p, candidate) > 0)) {
          best = { norm: t, display: t, count: 0 };
          break;
        }
      }
      if (best) break;
    }
  }
  if (!best) return null;
  const typedLast = term.slice(term.length - last.length);
  const suffix = best.display.slice(last.length);
  const upper = typedLast === typedLast.toUpperCase() && typedLast !== typedLast.toLowerCase();
  return term + (upper ? suffix.toUpperCase() : suffix.toLowerCase());
}

// ---------------------------------------------------------------------------
// Destaque do trecho encontrado

export type HighlightSegment = { text: string; match: boolean };

/** Quebra `text` em trechos, marcando onde aparecem as palavras do termo. */
export function highlightSegments(text: string, term: string): HighlightSegment[] {
  const tokens = tokensOf(term);
  if (!text || tokens.length === 0) return [{ text, match: false }];

  // Texto normalizado caractere a caractere, guardando a posição original.
  const chars = Array.from(text.normalize("NFC"));
  let norm = "";
  const origin: number[] = [];
  chars.forEach((ch, i) => {
    const n = ch.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
    for (let k = 0; k < n.length; k++) {
      norm += n[k];
      origin.push(i);
    }
  });

  const marked = new Array<boolean>(chars.length).fill(false);
  for (const token of tokens) {
    let from = 0;
    let at: number;
    while ((at = norm.indexOf(token, from)) !== -1) {
      for (let k = at; k < at + token.length; k++) marked[origin[k]] = true;
      from = at + token.length;
    }
  }

  const segments: HighlightSegment[] = [];
  chars.forEach((ch, i) => {
    const lastSeg = segments[segments.length - 1];
    if (lastSeg && lastSeg.match === marked[i]) lastSeg.text += ch;
    else segments.push({ text: ch, match: marked[i] });
  });
  return segments;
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
