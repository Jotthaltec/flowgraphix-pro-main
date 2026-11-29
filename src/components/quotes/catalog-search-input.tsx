import { useRef, type KeyboardEvent, type ReactNode } from "react";
import { Search } from "lucide-react";
import { highlightSegments } from "@/lib/catalog-search";

/**
 * Campo da busca preditiva do catálogo: mostra o fim sugerido da palavra
 * (Tab ou → aceita) e navega pela lista com ↑ ↓ Enter; Esc fecha.
 * O ranking e a sugestão vêm de `useCatalogSearch` (src/hooks/use-catalog-search.ts).
 */
export function CatalogSearchInput({
  value,
  onChange,
  completion,
  resultCount,
  activeIndex,
  onActiveIndexChange,
  onPick,
  onEscape,
  onFocus,
  placeholder,
  autoFocus,
  listId,
  trailing,
}: {
  value: string;
  onChange: (value: string) => void;
  completion: string | null;
  resultCount: number;
  activeIndex: number;
  onActiveIndexChange: (index: number) => void;
  onPick: (index: number) => void;
  onEscape?: () => void;
  onFocus?: () => void;
  placeholder: string;
  autoFocus?: boolean;
  listId: string;
  trailing?: ReactNode;
}) {
  const inputRef = useRef<HTMLInputElement>(null);
  const ghost = completion && completion.startsWith(value) ? completion.slice(value.length) : "";

  function handleKeyDown(e: KeyboardEvent<HTMLInputElement>) {
    const atEnd = e.currentTarget.selectionStart === value.length;
    if (ghost && atEnd && (e.key === "Tab" || e.key === "ArrowRight") && !e.shiftKey) {
      e.preventDefault();
      onChange(completion!);
      return;
    }
    if (e.key === "ArrowDown" && resultCount > 0) {
      e.preventDefault();
      onActiveIndexChange((activeIndex + 1) % resultCount);
    } else if (e.key === "ArrowUp" && resultCount > 0) {
      e.preventDefault();
      onActiveIndexChange((activeIndex - 1 + resultCount) % resultCount);
    } else if (e.key === "Enter" && resultCount > 0) {
      e.preventDefault();
      onPick(Math.min(activeIndex, resultCount - 1));
    } else if (e.key === "Escape" && onEscape) {
      e.preventDefault();
      onEscape();
    }
  }

  return (
    <>
      <Search className="h-4 w-4 text-muted-foreground shrink-0" />
      <div className="relative flex-1 min-w-0">
        {ghost && (
          <div
            aria-hidden
            className="pointer-events-none absolute inset-0 flex items-center text-sm whitespace-pre overflow-hidden"
          >
            <span className="invisible">{value}</span>
            <span className="text-muted-foreground/60">{ghost}</span>
          </div>
        )}
        <input
          ref={inputRef}
          type="text"
          role="combobox"
          aria-expanded={resultCount > 0}
          aria-controls={listId}
          aria-autocomplete="both"
          aria-activedescendant={resultCount > 0 ? `${listId}-${activeIndex}` : undefined}
          placeholder={placeholder}
          value={value}
          onChange={(e) => onChange(e.target.value)}
          onKeyDown={handleKeyDown}
          onFocus={onFocus}
          autoFocus={autoFocus}
          autoComplete="off"
          spellCheck={false}
          className="relative w-full bg-transparent text-sm outline-none"
        />
      </div>
      {ghost && (
        <kbd className="hidden sm:inline text-[9px] px-1 rounded border text-muted-foreground shrink-0">
          Tab
        </kbd>
      )}
      {trailing}
    </>
  );
}

/** Nome do produto com o trecho buscado em negrito. */
export function HighlightedName({ text, term }: { text: string; term: string }) {
  return (
    <>
      {highlightSegments(text, term).map((seg, i) =>
        seg.match ? (
          <mark
            key={i}
            className="bg-transparent text-foreground font-semibold underline decoration-primary/60"
          >
            {seg.text}
          </mark>
        ) : (
          <span key={i}>{seg.text}</span>
        ),
      )}
    </>
  );
}
