import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

// Menu lateral: todo item leva a uma rota que existe. Rede de proteção da
// migração gradual de telas entre a loja e o CRM (docs/separacao-site-crm.md).
const ROOT = join(__dirname, "..", "..");
const sidebar = readFileSync(join(ROOT, "components", "app-sidebar.tsx"), "utf8");
const urls = [...sidebar.matchAll(/url:\s*"([^"]+)"/g)].map((m) => m[1]);

describe("menu lateral do CRM", () => {
  it("encontra os itens", () => {
    expect(urls.length).toBeGreaterThan(5);
  });

  it.each(urls)("%s tem rota", (url) => {
    const segment = url.replace(/^\//, "");
    expect(existsSync(join(ROOT, "routes", "_app", `${segment}.tsx`))).toBe(true);
  });

  it("não repete itens", () => {
    expect(new Set(urls).size).toBe(urls.length);
  });
});
