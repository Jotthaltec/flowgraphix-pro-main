/**
 * Destinatário dos atalhos (e-mail/WhatsApp) de um orçamento.
 *
 * Uma solicitação do site guarda o contato digitado (contact_*), que pode ser
 * diferente do cadastro vinculado (customer). A resposta àquela solicitação vai,
 * por padrão, para o contato digitado; o cadastro aparece como alternativa
 * explícita quando diverge.
 */

export type ContactSource = "solicitacao" | "cadastro";

export type QuoteContact = {
  source: ContactSource;
  name: string | null;
  email: string | null;
  /** Só dígitos. */
  phone: string | null;
};

type Person =
  { name?: string | null; email?: string | null; phone?: string | null } | null | undefined;

function clean(value: string | null | undefined): string | null {
  const v = (value ?? "").trim();
  return v ? v : null;
}

function digits(value: string | null | undefined): string | null {
  const d = (value ?? "").replace(/\D/g, "");
  return d ? d : null;
}

/** Telefone no formato do wa.me: com DDI 55 quando vier só DDD + número. */
export function whatsappNumber(phone: string | null | undefined): string | null {
  const d = digits(phone);
  if (!d) return null;
  return d.length <= 11 ? `55${d}` : d;
}

function samePhone(a: string | null, b: string | null): boolean {
  if (!a || !b) return a === b;
  return whatsappNumber(a) === whatsappNumber(b);
}

function toContact(source: ContactSource, p: Person): QuoteContact | null {
  const contact = { source, name: clean(p?.name), email: clean(p?.email), phone: digits(p?.phone) };
  return contact.email || contact.phone ? contact : null;
}

export function resolveQuoteContacts(quote: {
  contact_name?: string | null;
  contact_email?: string | null;
  contact_phone?: string | null;
  customer?: Person;
}): { options: QuoteContact[]; diverges: boolean } {
  const request = toContact("solicitacao", {
    name: quote.contact_name,
    email: quote.contact_email,
    phone: quote.contact_phone,
  });
  const registry = toContact("cadastro", quote.customer);

  if (!request) return { options: registry ? [registry] : [], diverges: false };
  if (!registry) return { options: [request], diverges: false };

  const sameEmail = (request.email ?? "").toLowerCase() === (registry.email ?? "").toLowerCase();
  const diverges = !sameEmail || !samePhone(request.phone, registry.phone);
  if (!diverges) {
    // Mesmo contato: um só, com o nome do cadastro quando a solicitação não trouxe.
    return { options: [{ ...request, name: request.name ?? registry.name }], diverges: false };
  }
  return { options: [request, registry], diverges: true };
}

export const CONTACT_SOURCE_LABEL: Record<ContactSource, string> = {
  solicitacao: "Contato da solicitação",
  cadastro: "Contato do cadastro",
};
