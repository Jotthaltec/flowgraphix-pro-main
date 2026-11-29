import { describe, expect, it } from "vitest";
import { canSeeCosts } from "@/lib/permissions";

describe("canSeeCosts", () => {
  it("só admin e financeiro veem custo e margem", () => {
    expect(canSeeCosts("admin")).toBe(true);
    expect(canSeeCosts("financeiro")).toBe(true);
    for (const role of ["vendedor", "atendente", "producao", "revendedor", "cliente"]) {
      expect(canSeeCosts(role)).toBe(false);
    }
  });

  it("sem cargo carregado não vê", () => {
    expect(canSeeCosts(null)).toBe(false);
    expect(canSeeCosts(undefined)).toBe(false);
  });
});
