import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CheckCircle2, CircleDashed, Loader2 } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { supabase } from "@/integrations/supabase/client";
import { rpcErrorMessage } from "@/lib/rpc-error";
import { ART_STATUS_META, type ArtStatus } from "@/lib/store-domain";

const brl = (v: number) =>
  new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(v);

type Release = {
  deposit_pct: number;
  deposit_amount: number;
  amount_paid: number;
  amount_open: number;
  payment_released: boolean;
  art_resolved: boolean;
  items_pending_art: number;
  in_production: boolean;
};

const PARTIAL_METHODS = [
  { value: "pix", label: "Pix" },
  { value: "dinheiro", label: "Dinheiro" },
  { value: "cartao_credito", label: "Cartão" },
  { value: "boleto", label: "Boleto" },
];

const CLOSED = ["cancelado", "enviado", "entregue", "concluido"];

/**
 * Liberação para produção (migração 20261130010000): a OP só nasce com a arte
 * de cada item aprovada ou dispensada e a entrada (0/50/100%) paga. O banco
 * aplica a regra; aqui a equipe vê o que falta e resolve:
 * - entrada: store.set_order_deposit (0% só admin ou vendedor autorizado);
 * - pagamento parcial: store.register_order_payment;
 * - arte: aprovação registrada em nome do cliente (store.art_approvals, com
 *   nota de como ele aprovou) ou store.waive_item_art (motivo obrigatório).
 */
export function ProductionRelease({
  order,
  items,
}: {
  order: { id: string; status: string };
  items: { id: string; product_name: string; art_status: string }[];
}) {
  const qc = useQueryClient();
  const [amount, setAmount] = useState("");
  const [method, setMethod] = useState("pix");
  const [itemAction, setItemAction] = useState<{
    itemId: string;
    mode: "aprovar" | "dispensar";
    text: string;
  } | null>(null);

  const { data: release, isLoading } = useQuery({
    queryKey: ["order-release", order.id],
    queryFn: async () => {
      const { data, error } = await supabase
        .schema("store")
        .rpc("order_release_status", { p_order_id: order.id });
      if (error) throw error;
      return data as unknown as Release;
    },
  });

  const refresh = () => {
    void qc.invalidateQueries({ queryKey: ["order-release", order.id] });
    void qc.invalidateQueries({ queryKey: ["order-detail", order.id] });
    void qc.invalidateQueries({ queryKey: ["orders"] });
  };

  const releasedToast = (released?: boolean) => (released ? " Pedido liberado para produção." : "");

  const depositMutation = useMutation({
    mutationFn: async (pct: number) => {
      const { data, error } = await supabase
        .schema("store")
        .rpc("set_order_deposit", { p_order_id: order.id, p_pct: pct });
      if (error) throw error;
      return data as { released?: boolean } | null;
    },
    onSuccess: (r) => {
      toast.success(`Entrada atualizada.${releasedToast(r?.released)}`);
      refresh();
    },
    onError: (e: Error) => toast.error(rpcErrorMessage(e, "Não foi possível alterar a entrada.")),
  });

  const paymentMutation = useMutation({
    mutationFn: async () => {
      const value = Number(amount.replace(/\./g, "").replace(",", "."));
      const { data, error } = await supabase.schema("store").rpc("register_order_payment", {
        p_order_id: order.id,
        p_amount: value,
        p_method: method,
      });
      if (error) throw error;
      return data as { partial?: boolean; released?: boolean; already?: boolean } | null;
    },
    onSuccess: (r) => {
      toast.success(
        r?.already
          ? "Este pedido já estava pago."
          : r?.partial
            ? `Pagamento parcial registrado.${releasedToast(r.released)}`
            : "Pagamento quitado.",
      );
      setAmount("");
      refresh();
    },
    onError: (e: Error) =>
      toast.error(rpcErrorMessage(e, "Não foi possível registrar o pagamento.")),
  });

  const itemMutation = useMutation({
    mutationFn: async () => {
      if (!itemAction) return null;
      if (itemAction.mode === "dispensar") {
        const { data, error } = await supabase.schema("store").rpc("waive_item_art", {
          p_item_id: itemAction.itemId,
          p_reason: itemAction.text.trim(),
        });
        if (error) throw error;
        return data as { released?: boolean } | null;
      }
      const { error } = await supabase.schema("store").from("art_approvals").insert({
        order_id: order.id,
        order_item_id: itemAction.itemId,
        status: "aprovada",
        comment: itemAction.text.trim(),
      });
      if (error) throw error;
      return null;
    },
    onSuccess: (r) => {
      toast.success(
        itemAction?.mode === "dispensar"
          ? `Prova dispensada.${releasedToast(r?.released)}`
          : "Aprovação do cliente registrada.",
      );
      setItemAction(null);
      refresh();
    },
    onError: (e: Error) => toast.error(rpcErrorMessage(e, "Não foi possível salvar.")),
  });

  if (isLoading || !release) {
    return <Loader2 className="mx-auto animate-spin" />;
  }

  const closed = CLOSED.includes(order.status);
  const depositMissing = Math.max(0, release.deposit_amount - release.amount_paid);
  const pending = items.filter((i) => !["aprovada", "dispensada"].includes(i.art_status));
  const canChange = !closed && !release.in_production;

  const Check = ({ ok, label }: { ok: boolean; label: string }) => (
    <span className={`flex items-center gap-1 ${ok ? "text-success" : "text-muted-foreground"}`}>
      {ok ? <CheckCircle2 className="h-4 w-4" /> : <CircleDashed className="h-4 w-4" />}
      {label}
    </span>
  );

  return (
    <section className="space-y-3 rounded-md border p-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="font-semibold">Liberação para produção</h3>
        {release.in_production ? (
          <span className="text-xs text-success">Liberado: ordens de produção criadas.</span>
        ) : null}
      </div>

      <div className="flex flex-wrap gap-x-4 gap-y-1 text-sm">
        <Check
          ok={release.art_resolved}
          label={
            release.art_resolved
              ? "Arte resolvida"
              : `Arte: ${release.items_pending_art} item(ns) pendente(s)`
          }
        />
        <Check
          ok={release.payment_released}
          label={
            release.payment_released
              ? `Entrada de ${release.deposit_pct}% paga`
              : `Falta entrada: ${brl(depositMissing)}`
          }
        />
      </div>
      <p className="text-xs text-muted-foreground tabular-nums">
        Pago {brl(release.amount_paid)} · Em aberto {brl(release.amount_open)} · O pedido só sai
        (envio ou entrega) com 100% pago.
      </p>

      {canChange ? (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
          <span className="text-xs font-medium text-muted-foreground sm:w-40">
            Entrada para produzir
          </span>
          <Select
            value={String(release.deposit_pct)}
            onValueChange={(v) => depositMutation.mutate(Number(v))}
            disabled={depositMutation.isPending}
          >
            <SelectTrigger className="sm:w-56">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="100">100% (pago antes)</SelectItem>
              <SelectItem value="50">50% de entrada</SelectItem>
              <SelectItem value="0">0% (sem entrada, autorizado)</SelectItem>
            </SelectContent>
          </Select>
        </div>
      ) : null}

      {!closed && release.amount_open > 0 ? (
        <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
          <span className="text-xs font-medium text-muted-foreground sm:w-40">
            Registrar pagamento
          </span>
          <Input
            inputMode="decimal"
            className="sm:w-36"
            placeholder={(depositMissing || release.amount_open).toFixed(2).replace(".", ",")}
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
          />
          <Select value={method} onValueChange={setMethod}>
            <SelectTrigger className="sm:w-36">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {PARTIAL_METHODS.map((m) => (
                <SelectItem key={m.value} value={m.value}>
                  {m.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
          <Button
            variant="outline"
            size="sm"
            disabled={paymentMutation.isPending || !amount.trim()}
            onClick={() => paymentMutation.mutate()}
          >
            {paymentMutation.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
            Registrar
          </Button>
        </div>
      ) : null}

      {!closed && pending.length > 0 ? (
        <div className="space-y-2">
          <p className="text-xs font-medium text-muted-foreground">Arte pendente</p>
          {pending.map((i) => {
            const active = itemAction?.itemId === i.id ? itemAction : null;
            return (
              <div key={i.id} className="space-y-2 rounded-md bg-muted/50 p-2">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <span>
                    {i.product_name}{" "}
                    <span className="text-xs text-muted-foreground">
                      ({ART_STATUS_META[i.art_status as ArtStatus]?.label ?? i.art_status})
                    </span>
                  </span>
                  <div className="flex gap-2">
                    <Button
                      size="sm"
                      variant="outline"
                      onClick={() => setItemAction({ itemId: i.id, mode: "aprovar", text: "" })}
                    >
                      Registrar aprovação
                    </Button>
                    <Button
                      size="sm"
                      variant="ghost"
                      onClick={() => setItemAction({ itemId: i.id, mode: "dispensar", text: "" })}
                    >
                      Dispensar prova
                    </Button>
                  </div>
                </div>
                {active ? (
                  <div className="flex flex-col gap-2 sm:flex-row">
                    <Input
                      autoFocus
                      placeholder={
                        active.mode === "aprovar"
                          ? "Como o cliente aprovou? Ex.: WhatsApp em 29/11"
                          : "Motivo. Ex.: produto sem personalização"
                      }
                      value={active.text}
                      onChange={(e) => setItemAction({ ...active, text: e.target.value })}
                    />
                    <Button
                      size="sm"
                      disabled={itemMutation.isPending || !active.text.trim()}
                      onClick={() => itemMutation.mutate()}
                    >
                      {itemMutation.isPending && <Loader2 className="mr-2 h-4 w-4 animate-spin" />}
                      Confirmar
                    </Button>
                    <Button size="sm" variant="ghost" onClick={() => setItemAction(null)}>
                      Voltar
                    </Button>
                  </div>
                ) : null}
              </div>
            );
          })}
        </div>
      ) : null}
    </section>
  );
}
