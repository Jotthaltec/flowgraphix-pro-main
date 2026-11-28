import { describe, expect, it } from "vitest";
import { resolveQuoteContacts, whatsappNumber } from "@/lib/quote-contact";

const customer = { name: "Maria Cadastro", email: "maria@empresa.com", phone: "(11) 98888-7777" };

describe("resolveQuoteContacts", () => {
  it("contato digitado diferente do cadastro: os dois, com a solicitação primeiro", () => {
    const r = resolveQuoteContacts({
      contact_name: "Maria",
      contact_email: "compras@empresa.com",
      contact_phone: "11 97777-6666",
      customer,
    });
    expect(r.diverges).toBe(true);
    expect(r.options.map((o) => o.source)).toEqual(["solicitacao", "cadastro"]);
    expect(r.options[0].email).toBe("compras@empresa.com");
    expect(r.options[0].phone).toBe("11977776666");
  });

  it("mesmo e-mail (caixa diferente) e mesmo telefone (com e sem DDI): um contato só", () => {
    const r = resolveQuoteContacts({
      contact_name: null,
      contact_email: "MARIA@empresa.com",
      contact_phone: "+55 11 98888-7777",
      customer,
    });
    expect(r.diverges).toBe(false);
    expect(r.options).toHaveLength(1);
    expect(r.options[0].source).toBe("solicitacao");
    expect(r.options[0].name).toBe("Maria Cadastro");
  });

  it("telefone diferente com mesmo e-mail também diverge", () => {
    const r = resolveQuoteContacts({
      contact_email: customer.email,
      contact_phone: "11 90000-0000",
      customer,
    });
    expect(r.diverges).toBe(true);
  });

  it("sem contato digitado usa o cadastro", () => {
    const r = resolveQuoteContacts({ contact_email: " ", customer });
    expect(r.options.map((o) => o.source)).toEqual(["cadastro"]);
  });

  it("sem cadastro usa a solicitação; sem nada, nenhuma opção", () => {
    expect(
      resolveQuoteContacts({ contact_email: "a@b.com", customer: null }).options[0].source,
    ).toBe("solicitacao");
    expect(resolveQuoteContacts({ customer: { name: "Só nome" } }).options).toEqual([]);
  });
});

describe("whatsappNumber", () => {
  it("acrescenta 55 só quando falta o DDI", () => {
    expect(whatsappNumber("(11) 98888-7777")).toBe("5511988887777");
    expect(whatsappNumber("+55 11 98888-7777")).toBe("5511988887777");
    expect(whatsappNumber("")).toBeNull();
  });
});
