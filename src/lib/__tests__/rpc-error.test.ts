import { describe, expect, it } from "vitest";
import { rpcErrorMessage } from "@/lib/rpc-error";

describe("rpcErrorMessage", () => {
  it("mostra a mensagem das RPCs canônicas", () => {
    expect(
      rpcErrorMessage({ code: "22023", message: "Mudança de situação não permitida." }, "x"),
    ).toBe("Mudança de situação não permitida.");
    expect(rpcErrorMessage({ code: "42501", message: "Sem permissão." }, "x")).toBe(
      "Sem permissão.",
    );
  });

  it("esconde detalhes internos", () => {
    expect(
      rpcErrorMessage(
        { code: "23505", message: 'duplicate key value violates unique constraint "x"' },
        "Falhou.",
      ),
    ).toBe("Falhou.");
    expect(rpcErrorMessage(new Error("fetch failed"), "Falhou.")).toBe("Falhou.");
    expect(rpcErrorMessage(null, "Falhou.")).toBe("Falhou.");
  });
});
