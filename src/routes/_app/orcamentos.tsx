import { createFileRoute, useNavigate } from "@tanstack/react-router";
import {
  Search,
  MoreVertical,
  Loader2,
  FilePlus2,
  CheckCircle2,
  XCircle,
  Package,
  Truck,
  ChevronDown,
  X,
  Eye,
} from "lucide-react";
import { QuoteDetailDialog } from "@/components/quotes/quote-detail-dialog";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { StatusBadge } from "@/components/status-badge";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/hooks/use-auth";
import { useState, useEffect, useMemo, useRef } from "react";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { rpcErrorMessage } from "@/lib/rpc-error";
import { catalogEmptyMessage } from "@/lib/catalog-search";
import { useCanSeeCosts } from "@/hooks/use-can-see-costs";
import { CatalogSearchInput, HighlightedName } from "@/components/quotes/catalog-search-input";
import { useCatalogSearch, useScrollActiveIntoView } from "@/hooks/use-catalog-search";
import { QUOTE_FILTERS, quoteStatusMeta, toneVariant } from "@/lib/store-domain-ui";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";

export const Route = createFileRoute("/_app/orcamentos")({
  component: OrcamentosPage,
  validateSearch: (search: Record<string, unknown>) => ({
    selectProductId: (search.selectProductId as string) || undefined,
  }),
});

type CatalogProduct = {
  id: string;
  name: string;
  commercial_name: string | null;
  type: string | null;
  origin: string | null;
  supplier_name: string | null;
  internal_sku: string | null;
  supplier_sku: string | null;
  category: string | null;
  cost_price: number | null;
  base_cost: number | null;
  sale_price: number | null;
  suggested_price: number | null;
  margin_percent: number | null;
  unit_measure: string | null;
  image_url: string | null;
  main_image_url: string | null;
  description: string | null;
  technical_description: string | null;
  supplier_id: string | null;
  production_deadline: string | null;
  imported_from_supplier: boolean | null;
};

const fmt = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });

function getOriginLabel(
  origin: string | null,
  type: string | null,
  imported_from_supplier?: boolean | null,
) {
  if (type === "service") return { label: "Serviço", variant: "accent" as const };
  if (origin === "supplier_import" || imported_from_supplier)
    return { label: "Fornecedor", variant: "info" as const };
  return { label: "Manual", variant: "muted" as const };
}

function OrcamentosPage() {
  const { profile } = useAuth();
  const queryClient = useQueryClient();
  const navigate = useNavigate();
  const search = Route.useSearch();
  const selectProductId = search.selectProductId;

  const [searchTerm, setSearchTerm] = useState("");
  const [statusFilter, setStatusFilter] = useState("");
  const [isModalOpen, setIsModalOpen] = useState(false);
  const autoOpenedRef = useRef(false);
  const modalQuoteKey = useRef(`flow-quick-quote:${crypto.randomUUID()}`);

  // Estado do formulário
  const [selectedProduct, setSelectedProduct] = useState<CatalogProduct | null>(null);
  const [viewingQuoteId, setViewingQuoteId] = useState<string | null>(null);
  const [productSearch, setProductSearch] = useState("");
  // Custo, lucro e margem só para admin e financeiro (src/lib/permissions.ts).
  const showCosts = useCanSeeCosts();
  const [productFilterOrigin, setProductFilterOrigin] = useState("all");
  const [showProductList, setShowProductList] = useState(false);

  const [formData, setFormData] = useState({
    client_id: "",
    service_desc: "",
    quantity: 1,
    cost_value: 0,
    sale_price: 0,
    discount: 0,
    final_value: 0,
    estimated_profit: 0,
    margin_percentage: 0,
    notes: "",
    status: "rascunho",
  });

  // Calculate final values when cost, sale, or discount changes
  useEffect(() => {
    const sale = Number(formData.sale_price) || 0;
    const discount = Number(formData.discount) || 0;
    const cost = Number(formData.cost_value) || 0;
    const qty = Number(formData.quantity) || 1;

    const totalSale = sale * qty;
    const final_value = totalSale - discount;
    const totalCost = cost * qty;
    const profit = final_value - totalCost;
    const margin = final_value > 0 ? (profit / final_value) * 100 : 0;

    setFormData((prev) => ({
      ...prev,
      final_value: Number(final_value.toFixed(2)),
      estimated_profit: Number(profit.toFixed(2)),
      margin_percentage: Number(margin.toFixed(2)),
    }));
  }, [formData.sale_price, formData.discount, formData.cost_value, formData.quantity]);

  // Busca clientes
  const { data: clients } = useQuery({
    queryKey: ["clients_list"],
    queryFn: async () => {
      const { data, error } = await supabase
        .schema("store")
        .from("customers")
        .select("id, name")
        .eq("active", true)
        .order("name");
      if (error) throw error;
      return data;
    },
    enabled: !!profile,
  });

  // Busca catálogo de produtos (tabela unificada)
  const {
    data: catalogProducts,
    isLoading: catalogLoading,
    error: catalogError,
  } = useQuery({
    queryKey: ["products_catalog"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("products")
        .select(
          `
          id, name, commercial_name, type, origin, supplier_name,
          internal_sku, supplier_sku, category, cost_price, base_cost,
          sale_price, suggested_price, margin_percent, unit_measure, image_url,
          main_image_url, description, technical_description, supplier_id,
          production_deadline, imported_from_supplier
        `,
        )
        .or("status.eq.Ativo,status.is.null")
        .order("name");
      if (error) throw error;
      return data as CatalogProduct[];
    },
    enabled: !!profile,
  });

  // Busca orçamentos
  const { data: quotes, isLoading } = useQuery({
    queryKey: ["quotes"],
    queryFn: async () => {
      const { data, error } = await supabase
        .schema("store")
        .from("quotes")
        .select(
          `
          *,
          clients:customer_id (name),
          quote_items (description, quantity, internal_cost)
        `,
        )
        .order("created_at", { ascending: false });

      if (error) throw error;
      return (data ?? []).map((quote) => ({
        ...quote,
        quote_number: quote.number,
        client_id: quote.customer_id,
        service_desc:
          quote.title ||
          quote.quote_items?.map((item) => item.description).join(", ") ||
          "Orçamento",
        quantity:
          quote.quote_items?.reduce((sum, item) => sum + Number(item.quantity || 0), 0) || 0,
        final_value: Number(quote.total || 0),
        cost_value:
          quote.quote_items?.reduce(
            (sum, item) => sum + Number(item.internal_cost || 0) * Number(item.quantity || 0),
            0,
          ) || 0,
        status: quote.status,
      }));
    },
    enabled: !!profile,
  });

  // Busca items de orçamento para exibir badge de origem
  const { data: quoteItemsMap } = useQuery({
    queryKey: ["quote_items_all"],
    queryFn: async () => {
      const { data, error } = await supabase
        .schema("store")
        .from("quote_items")
        .select("quote_id, source_origin, description");
      if (error) throw error;
      const map: Record<string, { source_origin: string | null; item_name: string }[]> = {};
      data?.forEach((item) => {
        if (!map[item.quote_id]) map[item.quote_id] = [];
        map[item.quote_id].push({ ...item, item_name: item.description });
      });
      return map;
    },
    enabled: !!profile,
  });

  // Pré-selecionar produto via URL e abrir modal
  useEffect(() => {
    if (selectProductId && catalogProducts && !autoOpenedRef.current) {
      const product = catalogProducts.find((p) => p.id === selectProductId);
      if (product) {
        handleSelectProduct(product);
        setIsModalOpen(true);
        autoOpenedRef.current = true;
      }
    }
  }, [selectProductId, catalogProducts]);

  // Filtra produtos no seletor
  const originCatalogProducts = useMemo(() => {
    return (
      catalogProducts?.filter((p) => {
        let matchesOrigin = true;
        if (productFilterOrigin === "manual")
          matchesOrigin = (p.origin === "manual" || p.origin === null) && !p.imported_from_supplier;
        if (productFilterOrigin === "supplier")
          matchesOrigin = p.origin === "supplier_import" || p.imported_from_supplier === true;
        if (productFilterOrigin === "service") matchesOrigin = p.type === "service";

        return matchesOrigin;
      }) || []
    );
  }, [catalogProducts, productFilterOrigin]);

  const {
    results: filteredCatalogProducts,
    completion: productCompletion,
    activeIndex: productActiveIndex,
    setActiveIndex: setProductActiveIndex,
  } = useCatalogSearch(originCatalogProducts, productSearch);
  useScrollActiveIntoView("quote-form-catalog", productActiveIndex);

  // Filtra orçamentos
  const filteredData = quotes?.filter((item) => {
    const matchesSearch =
      item.quote_number.toLowerCase().includes(searchTerm.toLowerCase()) ||
      item.clients?.name?.toLowerCase().includes(searchTerm.toLowerCase()) ||
      item.service_desc?.toLowerCase().includes(searchTerm.toLowerCase());
    const matchesStatus = !statusFilter || item.status === statusFilter;
    return matchesSearch && matchesStatus;
  });

  // Indicadores do painel da loja (Nexus-Printi/src/app/admin/orcamentos/page.tsx).
  const awaitingReply = (filteredData ?? []).filter((q) =>
    ["enviado", "visualizado", "em_negociacao"].includes(q.status || ""),
  ).length;
  const convertedCount = (filteredData ?? []).filter((q) => q.status === "convertido").length;
  const listedValue = (filteredData ?? []).reduce((acc, q) => acc + Number(q.final_value || 0), 0);

  // Selecionar produto do catálogo e auto-preencher
  function handleSelectProduct(product: CatalogProduct) {
    setSelectedProduct(product);
    setShowProductList(false);
    setProductSearch("");

    const costVal = product.cost_price || product.base_cost || 0;
    const saleVal = product.sale_price || product.suggested_price || 0;

    setFormData((prev) => ({
      ...prev,
      service_desc: product.name,
      cost_value: costVal,
      sale_price: saleVal,
      notes: product.technical_description || product.description || "",
    }));
  }

  // Remover seleção de produto
  function clearSelectedProduct() {
    setSelectedProduct(null);
    setFormData((prev) => ({
      ...prev,
      service_desc: "",
      cost_value: 0,
      sale_price: 0,
      notes: "",
    }));
  }

  const saveMutation = useMutation({
    mutationFn: async (data: typeof formData) => {
      if (!data.client_id) throw new Error("Selecione o cliente.");
      const { error } = await supabase.schema("store").rpc("create_quote", {
        p_quote: {
          customer_id: data.client_id,
          title: data.service_desc,
          discount_total: data.discount,
          notes: data.notes || null,
          source: "flow",
        },
        p_items: [
          {
            product_id: selectedProduct?.id || null,
            description: data.service_desc,
            detail: data.notes || null,
            quantity: data.quantity,
            unit_price: data.sale_price,
            base_price: data.sale_price,
            internal_cost: data.cost_value,
            source_origin: selectedProduct?.origin || "manual",
            production_days: Number.parseInt(selectedProduct?.production_deadline || "3", 10) || 3,
            position: 0,
            options: {},
          },
        ],
        p_idempotency_key: modalQuoteKey.current,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["quotes"] });
      queryClient.invalidateQueries({ queryKey: ["quote_items_all"] });
      toast.success("Orçamento gerado com sucesso!");
      modalQuoteKey.current = `flow-quick-quote:${crypto.randomUUID()}`;
      setIsModalOpen(false);
      resetForm();
      // Limpa o query param
      navigate({ to: "/orcamentos", search: { selectProductId: undefined } });
    },
    onError: (err) => {
      toast.error("Erro ao gerar: " + err.message);
    },
  });

  const statusMutation = useMutation({
    mutationFn: async ({ id, status }: { id: string; status: string }) => {
      if (status === "convertido") {
        const { data, error } = await supabase
          .schema("store")
          .rpc("convert_quote_to_order", { p_quote_id: id });
        if (error) throw error;
        const converted = data as { reused?: boolean; number?: string } | null;
        return {
          converted: true as const,
          reused: Boolean(converted?.reused),
          number: converted?.number ?? "",
        };
      }

      // Matriz de transições, permissão e histórico no banco (migração 20261003020000).
      const { error } = await supabase.schema("store").rpc("change_quote_status", {
        p_quote_id: id,
        p_status: status,
      });
      if (error) throw error;
      return { converted: false as const, status };
    },
    onSuccess: (result, variables) => {
      queryClient.invalidateQueries({ queryKey: ["quotes"] });
      if (result.converted) {
        queryClient.invalidateQueries({ queryKey: ["orders"] });
        toast.success(
          result.reused
            ? `Este orçamento já gerou o pedido ${result.number}.`
            : `Pedido ${result.number} criado com pagamento e financeiro vinculados.`,
        );
        navigate({ to: "/pedidos" });
      } else {
        toast.success(`Orçamento marcado como ${quoteStatusMeta(variables.status).label}.`);
      }
    },
    onError: (err) => toast.error(rpcErrorMessage(err, "Não foi possível alterar a situação.")),
  });

  function resetForm() {
    setSelectedProduct(null);
    setProductSearch("");
    setShowProductList(false);
    setFormData({
      client_id: "",
      service_desc: "",
      quantity: 1,
      cost_value: 0,
      sale_price: 0,
      discount: 0,
      final_value: 0,
      estimated_profit: 0,
      margin_percentage: 0,
      notes: "",
      status: "rascunho",
    });
  }

  function getQuoteOriginBadge(quoteId: string) {
    const items = quoteItemsMap?.[quoteId];
    if (!items || items.length === 0) return null;
    const origin = items[0].source_origin;
    const { label, variant } = getOriginLabel(origin, origin === "service" ? "service" : null);
    return <StatusBadge variant={variant}>{label}</StatusBadge>;
  }

  return (
    <>
      <PageHeader
        title="Orçamentos"
        description="Crie, envie e acompanhe orçamentos integrados ao catálogo"
        action="Novo orçamento"
        onAction={() => navigate({ to: "/novo-orcamento" })}
      />

      <div className="mb-4 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        <Card className="p-4">
          <p className="text-xs text-muted-foreground">Orçamentos listados</p>
          <p className="text-2xl font-bold">{filteredData?.length ?? 0}</p>
        </Card>
        <Card className="p-4">
          <p className="text-xs text-muted-foreground">Aguardando resposta</p>
          <p className="text-2xl font-bold text-warning-foreground">{awaitingReply}</p>
        </Card>
        <Card className="p-4">
          <p className="text-xs text-muted-foreground">Convertidos em pedido</p>
          <p className="text-2xl font-bold text-success">{convertedCount}</p>
        </Card>
        <Card className="p-4">
          <p className="text-xs text-muted-foreground">Valor listado</p>
          <p className="text-2xl font-bold text-primary">
            {new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(
              listedValue,
            )}
          </p>
        </Card>
      </div>
      <Card className="p-4 mb-4">
        <div className="flex flex-col md:flex-row gap-3">
          <div className="relative flex-1">
            <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-muted-foreground" />
            <Input
              placeholder="Buscar por número, cliente ou produto..."
              value={searchTerm}
              onChange={(e) => setSearchTerm(e.target.value)}
              className="pl-9"
            />
          </div>
        </div>
        <div className="mt-3 flex flex-wrap gap-2">
          {QUOTE_FILTERS.map((f) => (
            <button
              key={f.value || "todos"}
              type="button"
              onClick={() => setStatusFilter(f.value)}
              className={`rounded-full border px-3 py-1 text-xs font-semibold transition-colors ${
                statusFilter === f.value
                  ? "border-primary bg-primary text-primary-foreground"
                  : "border-border hover:border-primary"
              }`}
            >
              {f.label}
            </button>
          ))}
        </div>
      </Card>

      <Card>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>Número</TableHead>
              <TableHead>Cliente</TableHead>
              <TableHead className="hidden md:table-cell">Produto/Serviço</TableHead>
              <TableHead className="hidden md:table-cell">Itens</TableHead>
              <TableHead className="hidden md:table-cell">Origem</TableHead>
              <TableHead>Valor Final</TableHead>
              {showCosts && <TableHead className="hidden lg:table-cell">Lucro</TableHead>}
              <TableHead>Status</TableHead>
              <TableHead className="w-12"></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading ? (
              <TableRow>
                <TableCell colSpan={showCosts ? 8 : 7} className="text-center py-6">
                  <Loader2 className="mx-auto animate-spin" />
                </TableCell>
              </TableRow>
            ) : filteredData?.length === 0 ? (
              <TableRow>
                <TableCell
                  colSpan={showCosts ? 8 : 7}
                  className="text-center py-6 text-muted-foreground"
                >
                  Nenhum orçamento encontrado.
                </TableCell>
              </TableRow>
            ) : (
              filteredData?.map((q) => (
                <TableRow key={q.id}>
                  <TableCell className="font-mono font-semibold text-primary">
                    <button
                      type="button"
                      className="hover:underline"
                      onClick={() => setViewingQuoteId(q.id)}
                    >
                      {q.quote_number}
                    </button>
                  </TableCell>
                  <TableCell className="font-medium">
                    {q.clients?.name || q.contact_name || "—"}
                  </TableCell>
                  <TableCell className="hidden md:table-cell text-muted-foreground text-sm">
                    {q.service_desc}
                  </TableCell>
                  <TableCell className="hidden md:table-cell">
                    <span className="text-xs font-semibold px-2 py-0.5 rounded-full bg-secondary">
                      {quoteItemsMap?.[q.id]?.length ?? 0} item(ns)
                    </span>
                  </TableCell>
                  <TableCell className="hidden md:table-cell">
                    {getQuoteOriginBadge(q.id)}
                  </TableCell>
                  <TableCell className="font-semibold">{fmt.format(q.final_value)}</TableCell>
                  {showCosts && (
                    <TableCell className="hidden lg:table-cell text-success font-medium">
                      {fmt.format((q.final_value || 0) - (q.cost_value || 0))}
                    </TableCell>
                  )}
                  <TableCell>
                    <StatusBadge variant={toneVariant(quoteStatusMeta(q.status || "").tone)}>
                      {quoteStatusMeta(q.status || "").label}
                    </StatusBadge>
                  </TableCell>
                  <TableCell>
                    <DropdownMenu>
                      <DropdownMenuTrigger asChild>
                        <Button size="icon" variant="ghost">
                          <MoreVertical className="h-4 w-4" />
                        </Button>
                      </DropdownMenuTrigger>
                      <DropdownMenuContent align="end">
                        <DropdownMenuItem onClick={() => setViewingQuoteId(q.id)}>
                          <Eye className="h-4 w-4 mr-2" /> Ver detalhes
                        </DropdownMenuItem>
                        <DropdownMenuItem
                          onClick={() => statusMutation.mutate({ id: q.id, status: "aprovado" })}
                        >
                          <CheckCircle2 className="h-4 w-4 mr-2 text-success" /> Aprovar
                        </DropdownMenuItem>
                        <DropdownMenuItem
                          onClick={() => statusMutation.mutate({ id: q.id, status: "recusado" })}
                        >
                          <XCircle className="h-4 w-4 mr-2 text-destructive" /> Recusar
                        </DropdownMenuItem>
                        <DropdownMenuItem
                          disabled={q.status !== "aprovado" || !quoteItemsMap?.[q.id]?.length}
                          onClick={() => statusMutation.mutate({ id: q.id, status: "convertido" })}
                        >
                          <FilePlus2 className="h-4 w-4 mr-2" /> Converter p/ Pedido
                        </DropdownMenuItem>
                      </DropdownMenuContent>
                    </DropdownMenu>
                  </TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </Card>

      {viewingQuoteId ? (
        <QuoteDetailDialog quoteId={viewingQuoteId} onClose={() => setViewingQuoteId(null)} />
      ) : null}

      {/* Modal: Novo Orçamento */}
      <Dialog
        open={isModalOpen}
        onOpenChange={(open) => {
          setIsModalOpen(open);
          if (!open) {
            resetForm();
            navigate({ to: "/orcamentos", search: { selectProductId: undefined } });
          }
        }}
      >
        <DialogContent className="sm:max-w-[560px] max-h-[90vh] overflow-y-auto">
          <DialogHeader>
            <DialogTitle>Novo Orçamento</DialogTitle>
          </DialogHeader>
          <div className="grid gap-4 py-4">
            {/* Seletor de Cliente */}
            <div className="grid gap-2">
              <Label>Cliente *</Label>
              <Select
                value={formData.client_id}
                onValueChange={(val) => setFormData({ ...formData, client_id: val })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Selecione o cliente" />
                </SelectTrigger>
                <SelectContent>
                  {clients?.map((c) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>

            {/* Seletor de Produto do Catálogo */}
            <div className="grid gap-2">
              <Label>Produto / Serviço do Catálogo</Label>
              {selectedProduct ? (
                <div className="flex items-center gap-3 p-3 bg-secondary/50 rounded-md border">
                  {selectedProduct.image_url || selectedProduct.main_image_url ? (
                    <img
                      src={selectedProduct.image_url || selectedProduct.main_image_url || ""}
                      alt=""
                      className="h-10 w-10 rounded object-cover border"
                    />
                  ) : (
                    <div className="h-10 w-10 rounded bg-secondary flex items-center justify-center">
                      <Package className="h-4 w-4 text-muted-foreground" />
                    </div>
                  )}
                  <div className="flex-1 min-w-0">
                    <p className="font-semibold text-sm truncate">{selectedProduct.name}</p>
                    <div className="flex items-center gap-2 mt-0.5">
                      <StatusBadge
                        variant={
                          getOriginLabel(
                            selectedProduct.origin,
                            selectedProduct.type,
                            selectedProduct.imported_from_supplier,
                          ).variant
                        }
                      >
                        {
                          getOriginLabel(
                            selectedProduct.origin,
                            selectedProduct.type,
                            selectedProduct.imported_from_supplier,
                          ).label
                        }
                      </StatusBadge>
                      {selectedProduct.internal_sku && (
                        <span className="text-[10px] font-mono text-muted-foreground">
                          {selectedProduct.internal_sku}
                        </span>
                      )}
                      <span className="text-xs font-semibold ml-auto">
                        {fmt.format(
                          selectedProduct.sale_price || selectedProduct.suggested_price || 0,
                        )}
                      </span>
                    </div>
                  </div>
                  <Button
                    size="icon"
                    variant="ghost"
                    className="h-7 w-7 shrink-0"
                    onClick={clearSelectedProduct}
                  >
                    <X className="h-3.5 w-3.5" />
                  </Button>
                </div>
              ) : (
                <div className="relative">
                  <div
                    className="flex items-center gap-2 p-2.5 border rounded-md cursor-pointer hover:bg-secondary/30 transition-colors"
                    onClick={() => setShowProductList(!showProductList)}
                  >
                    <CatalogSearchInput
                      listId="quote-form-catalog"
                      placeholder="Buscar no catálogo por nome ou SKU..."
                      value={productSearch}
                      onChange={(v) => {
                        setProductSearch(v);
                        setShowProductList(true);
                      }}
                      completion={productCompletion}
                      resultCount={showProductList ? filteredCatalogProducts.length : 0}
                      activeIndex={productActiveIndex}
                      onActiveIndexChange={setProductActiveIndex}
                      onPick={(i) => handleSelectProduct(filteredCatalogProducts[i])}
                      onEscape={() => setShowProductList(false)}
                      onFocus={() => setShowProductList(true)}
                      trailing={<ChevronDown className="h-4 w-4 text-muted-foreground shrink-0" />}
                    />
                  </div>

                  {showProductList && (
                    <div
                      id="quote-form-catalog"
                      role="listbox"
                      className="absolute z-50 top-full left-0 right-0 mt-1 bg-background border rounded-md shadow-lg max-h-64 overflow-y-auto"
                    >
                      {/* Filtros rápidos dentro do seletor */}
                      <div className="sticky top-0 bg-background border-b p-2 flex gap-1">
                        {[
                          { value: "all", label: "Todos" },
                          { value: "manual", label: "Manual" },
                          { value: "supplier", label: "Fornecedor" },
                          { value: "service", label: "Serviço" },
                        ].map((opt) => (
                          <button
                            key={opt.value}
                            onClick={() => setProductFilterOrigin(opt.value)}
                            className={`text-[10px] px-2 py-1 rounded-full transition-colors ${
                              productFilterOrigin === opt.value
                                ? "bg-primary text-primary-foreground font-semibold"
                                : "bg-secondary hover:bg-primary/20"
                            }`}
                          >
                            {opt.label}
                          </button>
                        ))}
                      </div>

                      {filteredCatalogProducts.length === 0 ? (
                        <div
                          className={`p-4 text-center text-sm ${catalogError ? "text-destructive" : "text-muted-foreground"}`}
                          role={catalogError ? "alert" : undefined}
                        >
                          {catalogEmptyMessage({
                            isLoading: catalogLoading,
                            error: catalogError,
                            total: catalogProducts?.length ?? 0,
                            term: productSearch,
                          })}
                        </div>
                      ) : (
                        filteredCatalogProducts.map((p, index) => {
                          const imgSrc = p.image_url || p.main_image_url;
                          const { label, variant } = getOriginLabel(
                            p.origin,
                            p.type,
                            p.imported_from_supplier,
                          );
                          return (
                            <div
                              key={p.id}
                              id={`quote-form-catalog-${index}`}
                              role="option"
                              aria-selected={index === productActiveIndex}
                              className={`flex items-center gap-3 p-2.5 hover:bg-secondary/50 cursor-pointer transition-colors border-b last:border-b-0 ${index === productActiveIndex ? "bg-secondary/60" : ""}`}
                              onMouseEnter={() => setProductActiveIndex(index)}
                              onClick={() => handleSelectProduct(p)}
                            >
                              {imgSrc ? (
                                <img
                                  src={imgSrc}
                                  alt=""
                                  className="h-8 w-8 rounded object-cover border shrink-0"
                                />
                              ) : (
                                <div className="h-8 w-8 rounded bg-secondary flex items-center justify-center shrink-0">
                                  <Package className="h-3 w-3 text-muted-foreground" />
                                </div>
                              )}
                              <div className="flex-1 min-w-0">
                                <p className="text-sm font-medium truncate">
                                  <HighlightedName text={p.name} term={productSearch} />
                                </p>
                                <div className="flex items-center gap-1.5 mt-0.5">
                                  <StatusBadge variant={variant}>{label}</StatusBadge>
                                  {p.internal_sku && (
                                    <span className="text-[9px] font-mono text-muted-foreground">
                                      {p.internal_sku}
                                    </span>
                                  )}
                                  {p.supplier_name && (
                                    <span className="text-[9px] text-info flex items-center gap-0.5">
                                      <Truck className="h-2 w-2" /> {p.supplier_name}
                                    </span>
                                  )}
                                </div>
                              </div>
                              <div className="text-right shrink-0">
                                <p className="text-xs font-bold">
                                  {fmt.format(p.sale_price || p.suggested_price || 0)}
                                </p>
                                {showCosts && (
                                  <p className="text-[9px] text-muted-foreground">
                                    Custo: {fmt.format(p.cost_price || p.base_cost || 0)}
                                  </p>
                                )}
                              </div>
                            </div>
                          );
                        })
                      )}
                    </div>
                  )}
                </div>
              )}
            </div>

            {/* Nome manual (editável, pré-preenchido pelo produto) */}
            <div className="grid gap-2">
              <Label>Descrição do Serviço/Produto *</Label>
              <Input
                value={formData.service_desc}
                onChange={(e) => setFormData({ ...formData, service_desc: e.target.value })}
              />
            </div>

            {/* Quantidade */}
            <div className="grid gap-2">
              <Label>Quantidade</Label>
              <Input
                type="number"
                min="1"
                value={formData.quantity}
                onChange={(e) =>
                  setFormData({ ...formData, quantity: parseInt(e.target.value) || 1 })
                }
              />
            </div>

            {/* Custo e Venda */}
            <div className={`grid gap-4 ${showCosts ? "grid-cols-2" : "grid-cols-1"}`}>
              {/* O custo continua preenchido pelo catálogo; só não aparece para quem não pode ver. */}
              <div className={showCosts ? "grid gap-2" : "hidden"}>
                <Label>Custo Unitário (R$)</Label>
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  value={formData.cost_value}
                  onChange={(e) =>
                    setFormData({ ...formData, cost_value: parseFloat(e.target.value) || 0 })
                  }
                />
              </div>
              <div className="grid gap-2">
                <Label>Preço de Venda Unitário (R$)</Label>
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  value={formData.sale_price}
                  onChange={(e) =>
                    setFormData({ ...formData, sale_price: parseFloat(e.target.value) || 0 })
                  }
                />
              </div>
            </div>

            {/* Desconto */}
            <div className="grid gap-2">
              <Label>Desconto Total (R$)</Label>
              <Input
                type="number"
                min="0"
                step="0.01"
                value={formData.discount}
                onChange={(e) =>
                  setFormData({ ...formData, discount: parseFloat(e.target.value) || 0 })
                }
              />
            </div>

            {/* Resumo financeiro */}
            <div
              className={`p-3 bg-secondary/50 rounded-md grid gap-2 ${showCosts ? "grid-cols-3" : "grid-cols-1"}`}
            >
              <div>
                <p className="text-xs text-muted-foreground">Valor Final</p>
                <p className="font-bold text-sm">{fmt.format(formData.final_value)}</p>
              </div>
              {showCosts && (
                <>
                  <div>
                    <p className="text-xs text-muted-foreground">Lucro Esperado</p>
                    <p
                      className={`font-bold text-sm ${formData.estimated_profit >= 0 ? "text-success" : "text-destructive"}`}
                    >
                      {fmt.format(formData.estimated_profit)}
                    </p>
                  </div>
                  <div>
                    <p className="text-xs text-muted-foreground">Margem</p>
                    <p
                      className={`font-bold text-sm ${formData.margin_percentage >= 30 ? "text-success" : formData.margin_percentage >= 15 ? "text-warning" : "text-destructive"}`}
                    >
                      {formData.margin_percentage.toFixed(1)}%
                    </p>
                  </div>
                </>
              )}
            </div>

            {/* Observações */}
            <div className="grid gap-2">
              <Label>Observações / Descrição Técnica</Label>
              <Textarea
                rows={3}
                value={formData.notes}
                onChange={(e) => setFormData({ ...formData, notes: e.target.value })}
                placeholder="Detalhes técnicos, especificações, instruções..."
              />
            </div>
          </div>

          <DialogFooter>
            <Button variant="outline" onClick={() => setIsModalOpen(false)}>
              Cancelar
            </Button>
            <Button
              disabled={!formData.service_desc || saveMutation.isPending}
              onClick={() => saveMutation.mutate(formData)}
            >
              {saveMutation.isPending && <Loader2 className="h-4 w-4 mr-2 animate-spin" />}
              Gerar Orçamento
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
