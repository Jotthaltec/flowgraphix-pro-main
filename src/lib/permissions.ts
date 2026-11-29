/**
 * Permissões por cargo no CRM. O cargo vem de store.profiles.role (o mesmo da
 * loja): admin, vendedor, atendente, producao, financeiro, revendedor, cliente.
 *
 * Custo e margem (decisão de 29/11/2026): só admin e financeiro veem. Os outros
 * cargos montam orçamento com o preço de venda, sem ver custo, lucro ou margem.
 */
export const COST_ROLES = ["admin", "financeiro"] as const;

export function canSeeCosts(role: string | null | undefined): boolean {
  return !!role && (COST_ROLES as readonly string[]).includes(role);
}
