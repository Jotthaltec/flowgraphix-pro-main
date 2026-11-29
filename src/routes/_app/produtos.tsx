import { createFileRoute, useNavigate } from "@tanstack/react-router";
import {
  Search,
  MoreVertical,
  Loader2,
  Edit,
  Trash2,
  Copy,
  FilePlus2,
  Tag,
  Package,
  Store,
  Truck,
  Hand,
  Layers,
  Plus,
  Sparkles,
  Settings2,
  EyeOff,
  Archive,
} from "lucide-react";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { StatusBadge } from "@/components/status-badge";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { useQuery, useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import type { Tables } from "@/integrations/supabase/types";
import { useAuth } from "@/hooks/use-auth";
import { canSeeCosts } from "@/lib/permissions";
import { useEffect, useState, useMemo } from "react";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
import { toast } from "sonner";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { MarketplaceVariationsModal } from "@/components/hub/marketplace-variations-modal";
import { DialogDescription } from "@/components/ui/dialog";
import { ProductEditor } from "@/components/products/product-editor";
import { generateCommercialProducts } from "@/integrations/supabase/combination-client";
import { normalizeUrlForMatch } from "@/lib/importer-persistence";
import {
  describeSyncHealth,
  isWithdrawn,
  syncStatusDisplay,
  type ProductSyncHealth,
  type ProductSyncStatus,
} from "@/lib/product-sync";
import {
  WITHDRAW_LABEL,
  describePublishSuccess,
  publishCrmProduct,
  withdrawCrmProduct,
  type WithdrawMode,
} from "@/lib/store-publication";

export const Route = createFileRoute("/_app/produtos")({
  // ?editar=<id> abre o editor do produto (link do painel de integração).
  validateSearch: (search: Record<string, unknown>): { editar?: string } =>
    typeof search.editar === "string" && search.editar.trim() ? { editar: search.editar } : {},
  component: ProdutosPage,
});

const CATEGORIAS = [
  "DTF Têxtil",
  "DTF UV",
  "Sublimação",
  "Offset",
  "Comunicação visual",
  "Design",
  "Acabamento",
];

const FILTER_OPTIONS = [
  { value: "all", label: "Todos", icon: Layers },
  { value: "manual", label: "Cadastrados", icon: Hand },
  { value: "supplier", label: "Importados", icon: Truck },
  { value: "services", label: "Serviços", icon: Tag },
  { value: "products", label: "Produtos", icon: Package },
  { value: "marketplace", label: "Marketplace", icon: Store },
];

/** Linha de public.products com o "ativo" derivado do status. */
type Product = Tables<"products"> & { active: boolean };

/** Item do Hub de Fornecedores (supplier_imports + nome do fornecedor). */
type HubImportItem = Tables<"supplier_imports"> & { suppliers: { name: string } | null };

type StoreSync = {
  crm_id: string | null;
  slug: string;
  sync_status: ProductSyncStatus;
  synced_at: string | null;
  imagens: number;
  grupos_opcao: number;
  opcoes: number;
  variantes: number;
  tiragens: number;
};

const fmt = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });

function getOriginBadge(
  origin: string | null,
  type: string | null,
  imported_from_supplier?: boolean | null,
) {
  if (type === "service") return <StatusBadge variant="accent">Serviço</StatusBadge>;
  if (origin === "supplier_import" || imported_from_supplier)
    return <StatusBadge variant="info">Fornecedor</StatusBadge>;
  return <StatusBadge variant="muted">Manual</StatusBadge>;
}

function ProdutosPage() {
  const { profile } = useAuth();
  // Custo e margem só para admin e financeiro (src/lib/permissions.ts).
  const showCosts = canSeeCosts(profile?.role);
  const queryClient = useQueryClient();
  const navigate = useNavigate();
  const [searchTerm, setSearchTerm] = useState("");
  const [selectedCat, setSelectedCat] = useState("Todos");
  const [filterType, setFilterType] = useState("all");
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [isImportModalOpen, setIsImportModalOpen] = useState(false);
  const [editingProduct, setEditingProduct] = useState<Product | null>(null);
  const [marketplaceProduct, setMarketplaceProduct] = useState<Product | null>(null);
  const [deleteConfirmProduct, setDeleteConfirmProduct] = useState<Product | null>(null);
  const [withdrawTarget, setWithdrawTarget] = useState<{
    product: Product;
    mode: WithdrawMode;
  } | null>(null);
  const [withdrawReason, setWithdrawReason] = useState("");

  const {
    data: dbProducts,
    isLoading,
    isError,
    error,
  } = useQuery({
    queryKey: ["products"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("products")
        .select("*")
        .order("created_at", { ascending: false });

      if (error) {
        throw error;
      }

      const mapped = (data || []).map((p) => ({
        ...p,
        active: p.status === "Ativo" || p.status === null,
      })) as Product[];
      return mapped;
    },
    enabled: !!profile,
  });

  const { data: storeProducts } = useQuery({
    queryKey: ["site_products"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("site_products")
        .select("crm_id,slug,sync_status,synced_at,imagens,grupos_opcao,opcoes,variantes,tiragens");
      if (error) throw error;
      return (data ?? []) as StoreSync[];
    },
    enabled: !!profile,
  });

  // Por que o status é esse: lado que divergiu, fila e último erro. A chave fica
  // sob "site_products" para ser invalidada junto a cada publicação.
  const { data: syncHealth } = useQuery({
    queryKey: ["site_products", "health"],
    queryFn: async () => {
      const { data, error } = await supabase
        .schema("store")
        .from("crm_product_sync_health")
        .select(
          "crm_id,divergence,synced_at,crm_updated_at,site_updated_at,last_sync_error,queue_status,queue_attempts,queue_next_attempt_at,queue_last_error,archived_at,unpublished_at,withdrawn_reason",
        );
      if (error) throw error;
      return (data ?? []) as ProductSyncHealth[];
    },
    enabled: !!profile,
  });

  const healthByCrmId = useMemo(
    () =>
      new Map(
        (syncHealth ?? [])
          .filter((item) => item.crm_id)
          .map((item) => [item.crm_id as string, item]),
      ),
    [syncHealth],
  );

  const storeByCrmId = useMemo(
    () =>
      new Map(
        (storeProducts ?? [])
          .filter((item) => item.crm_id)
          .map((item) => [item.crm_id as string, item]),
      ),
    [storeProducts],
  );

  // Busca itens do Hub de Fornecedores (supplier_imports)
  const { data: hubCatalogItems, isLoading: isHubLoading } = useQuery({
    queryKey: ["hub_supplier_imports"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("supplier_imports")
        .select(`*, suppliers:supplier_id (name)`)
        .order("created_at", { ascending: false });
      if (error) throw error;
      return data;
    },
    enabled: isImportModalOpen,
  });

  const importFromHubMutation = useMutation({
    mutationFn: async ({ item, type }: { item: HubImportItem; type: "product" | "service" }) => {
      const { data: profileData } = await supabase
        .from("profiles")
        .select("company_id")
        .eq("user_id", (await supabase.auth.getUser()).data.user?.id || "")
        .single();
      if (!profileData?.company_id) throw new Error("Empresa não identificada.");

      // Dedup robusto (mesma lógica do importador "por link"): casa por source_url
      // normalizada — a chave mais forte — OU por supplier_sku, em QUALQUER dos dois
      // fluxos de importação (imported_from_supplier true/false). Evita criar a linha
      // duplicada que fazia o produto "continuar em Produtos" após excluir do Hub.
      let existingId: string | null = null;

      const targetUrl = normalizeUrlForMatch(item.source_url);
      if (targetUrl) {
        const { data: candidates } = await supabase
          .from("products")
          .select("id, source_url")
          .eq("company_id", profileData.company_id)
          .not("source_url", "is", null);
        existingId =
          (candidates || []).find((c) => normalizeUrlForMatch(c.source_url) === targetUrl)?.id ??
          null;
      }

      if (!existingId && item.supplier_sku) {
        const { data: bySku } = await supabase
          .from("products")
          .select("id")
          .eq("company_id", profileData.company_id)
          .eq("supplier_sku", item.supplier_sku)
          .eq("origin", "supplier_import")
          .maybeSingle();
        existingId = bySku?.id ?? null;
      }

      // Já existe (importado por qualquer caminho): não duplica. Só garante que o
      // registro de staging fique marcado como importado e sinaliza para a UI.
      if (existingId) {
        await supabase
          .from("supplier_imports")
          .update({ extraction_status: "imported" })
          .eq("id", item.id);
        return { alreadyExisted: true };
      }

      const margin = 50;
      const cost = Number(item.current_price) || 0;
      const suggested = parseFloat((cost * (1 + margin / 100)).toFixed(2));

      const productName = item.product_name?.trim();
      if (!productName) throw new Error("Item do Hub sem nome de produto.");

      const payload = {
        company_id: profileData.company_id,
        name: productName,
        commercial_name: productName,
        type: type,
        origin: "supplier_import",
        supplier_id: item.supplier_id,
        supplier_name: item.suppliers?.name,
        supplier_sku: item.supplier_sku,
        source_url: item.source_url,
        internal_sku: `HUB-${item.supplier_sku || Math.random().toString(36).substring(2, 8).toUpperCase()}`,
        category: item.category || "Impressos",
        subcategory: item.subcategory || "Geral",
        unit_measure: "Unidade",
        base_cost: cost,
        cost_price: cost,
        target_margin: margin,
        margin_percent: margin,
        suggested_price: suggested,
        sale_price: suggested,
        min_price: parseFloat((suggested * 0.9).toFixed(2)),
        description: productName,
        main_image_url: item.main_image_url || null,
        image_url: item.main_image_url || null,
        gallery_images: item.gallery_images || null,
        specifications: item.specifications || null,
        variations: item.variations || null,
        quantity_prices: item.quantity_prices || null,
        extra_services: item.extra_services || null,
        template_links: item.template_links || null,
        production_deadline: item.production_deadline || null,
        // origin "supplier_import" é a fonte única: o produto aparece tanto em
        // Produtos & Serviços quanto no Hub de Fornecedores. O flag abaixo só
        // registra por qual fluxo entrou (aqui, via modal); o Hub não depende dele.
        imported_from_supplier: false,
        status: "Ativo",
      };

      const { error } = await supabase.from("products").insert([payload]);
      if (error) throw error;

      // Marca o registro de supplier_imports como importado
      await supabase
        .from("supplier_imports")
        .update({ extraction_status: "imported" })
        .eq("id", item.id);

      return { alreadyExisted: false };
    },
    onSuccess: (res) => {
      queryClient.invalidateQueries({ queryKey: ["products"] });
      queryClient.invalidateQueries({ queryKey: ["hub_supplier_imports"] });
      queryClient.invalidateQueries({ queryKey: ["imported-products"] });
      if (res?.alreadyExisted) {
        toast.info("Este produto já estava no catálogo — nenhuma cópia duplicada foi criada.");
      } else {
        toast.success("Produto importado com sucesso para Produtos & Serviços!");
      }
    },
    onError: (err) => {
      toast.error("Erro ao importar produto: " + err.message);
    },
  });

  const filteredData = useMemo(() => {
    console.log(
      "Calculando filteredData. dbProducts:",
      dbProducts,
      "searchTerm:",
      searchTerm,
      "selectedCat:",
      selectedCat,
      "filterType:",
      filterType,
    );
    const result = dbProducts?.filter((item) => {
      const name = item.name || "";
      const matchesSearch =
        name.toLowerCase().includes(searchTerm.toLowerCase()) ||
        (item.commercial_name &&
          item.commercial_name.toLowerCase().includes(searchTerm.toLowerCase())) ||
        (item.internal_sku && item.internal_sku.toLowerCase().includes(searchTerm.toLowerCase())) ||
        (item.supplier_sku && item.supplier_sku.toLowerCase().includes(searchTerm.toLowerCase())) ||
        (item.supplier_name && item.supplier_name.toLowerCase().includes(searchTerm.toLowerCase()));

      const matchesCat = selectedCat === "Todos" ? true : item.category === selectedCat;

      let matchesFilter = true;
      if (filterType === "manual") {
        matchesFilter =
          (item.origin === "manual" || item.origin === null) && !item.imported_from_supplier;
      } else if (filterType === "supplier") {
        matchesFilter = item.origin === "supplier_import" || item.imported_from_supplier === true;
      } else if (filterType === "services") {
        matchesFilter = item.type === "service";
      } else if (filterType === "products") {
        matchesFilter = item.type === "product" || item.type === null;
      } else if (filterType === "marketplace") {
        matchesFilter = !!item.marketplace_title;
      }

      const match = matchesSearch && matchesCat && matchesFilter;
      console.log(
        `Produto "${item.name}": matchesSearch=${matchesSearch}, matchesCat=${matchesCat}, matchesFilter=${matchesFilter} -> match=${match}`,
      );
      return match;
    });
    console.log("Resultado final filteredData:", result);
    return result;
  }, [dbProducts, searchTerm, selectedCat, filterType]);

  // Identificadores dos produtos que JÁ existem de fato no catálogo (vindos de fornecedor).
  // Usamos a tabela real `products` em vez do flag `extraction_status` do supplier_imports,
  // que pode dessincronizar (ex.: produto excluído mas registro do Hub ainda marcado como "imported").
  const importedKeys = useMemo(() => {
    const urls = new Set<string>();
    const skus = new Set<string>();
    (dbProducts || []).forEach((p) => {
      if (p.origin === "supplier_import") {
        if (p.source_url) urls.add(p.source_url);
        if (p.supplier_sku) skus.add(p.supplier_sku);
      }
    });
    return { urls, skus };
  }, [dbProducts]);

  // Contadores para os filtros
  const filterCounts = useMemo(() => {
    if (!dbProducts) return {};
    return {
      all: dbProducts.length,
      manual: dbProducts.filter(
        (p) => (p.origin === "manual" || p.origin === null) && !p.imported_from_supplier,
      ).length,
      supplier: dbProducts.filter(
        (p) => p.origin === "supplier_import" || p.imported_from_supplier === true,
      ).length,
      services: dbProducts.filter((p) => p.type === "service").length,
      products: dbProducts.filter((p) => p.type === "product" || p.type === null).length,
      marketplace: dbProducts.filter((p) => !!p.marketplace_title).length,
    };
  }, [dbProducts]);

  // Lista de fornecedores ativos para o vínculo no editor
  const { data: suppliers = [] } = useQuery({
    queryKey: ["suppliers"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("suppliers")
        .select("id, name")
        .order("name", { ascending: true });
      if (error) throw error;
      return data as { id: string; name: string }[];
    },
    enabled: !!profile,
  });

  const duplicateMutation = useMutation({
    mutationFn: async (product: Product) => {
      const { data: profileData } = await supabase
        .from("profiles")
        .select("company_id")
        .eq("user_id", (await supabase.auth.getUser()).data.user?.id || "")
        .single();

      if (!profileData?.company_id) throw new Error("Empresa não identificada.");

      const payload = {
        company_id: profileData.company_id,
        name: `${product.name} (Cópia)`,
        commercial_name: product.commercial_name
          ? `${product.commercial_name} (Cópia)`
          : `${product.name} (Cópia)`,
        type: product.type || "product",
        origin: "manual",
        internal_sku: `PRD-${Math.random().toString(36).substring(2, 8).toUpperCase()}`,
        category: product.category,
        unit_measure: product.unit_measure || "Unidade",
        base_cost: product.cost_price || product.base_cost || 0,
        cost_price: product.cost_price || product.base_cost || 0,
        margin_percent: product.margin_percent || product.target_margin || 45,
        target_margin: product.margin_percent || product.target_margin || 45,
        suggested_price: product.sale_price || product.suggested_price || 0,
        sale_price: product.sale_price || product.suggested_price || 0,
        min_price: (product.sale_price || product.suggested_price || 0) * 0.9,
        description: product.description,
        technical_description: product.technical_description,
        image_url: product.image_url,
        main_image_url: product.image_url,
        status: product.status || "Ativo",
      };

      const { error } = await supabase.from("products").insert([payload]);
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["products"] });
      queryClient.invalidateQueries({ queryKey: ["imported-products"] });
      toast.success("Produto duplicado com sucesso!");
    },
    onError: (err) => {
      toast.error("Erro ao duplicar produto: " + err.message);
    },
  });

  const deleteMutation = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from("products").delete().eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["products"] });
      queryClient.invalidateQueries({ queryKey: ["imported-products"] });
      // Só chega aqui produto nunca publicado: o banco recusa excluir o que tem
      // par na loja (tr_crm_product_delete_guard).
      queryClient.invalidateQueries({ queryKey: ["site_products"] });
      toast.success("Produto excluído do CRM.");
    },
    onError: (err) => {
      toast.error("Erro ao remover produto: " + err.message);
    },
  });

  const publishToStoreMutation = useMutation({
    // Só confirma depois do retorno do banco; ok:false vira erro (a falha já
    // ficou registrada em store.sync_log e no status do produto).
    mutationFn: (product: Product) => publishCrmProduct(supabase, product.id),
    onSuccess: (result) => {
      queryClient.invalidateQueries({ queryKey: ["site_products"] });
      const { level, title, description } = describePublishSuccess(result);
      toast[level](title, { description });
    },
    onError: (err: Error) => {
      queryClient.invalidateQueries({ queryKey: ["site_products"] });
      toast.error("Falha ao publicar na loja: " + err.message);
    },
  });

  const withdrawMutation = useMutation({
    // Despublicar/arquivar nunca apaga; só confirma com o retorno do banco.
    mutationFn: ({
      product,
      mode,
      reason,
    }: {
      product: Product;
      mode: WithdrawMode;
      reason: string;
    }) => withdrawCrmProduct(supabase, product.id, mode, reason),
    onSuccess: (result) => {
      queryClient.invalidateQueries({ queryKey: ["site_products"] });
      const queued = result.cancelled_queue_items
        ? ` ${result.cancelled_queue_items} republicação(ões) agendada(s) cancelada(s).`
        : "";
      toast.success(WITHDRAW_LABEL[result.action].done + queued);
      setWithdrawTarget(null);
      setWithdrawReason("");
    },
    onError: (err: Error) => {
      toast.error("Não foi possível retirar da loja: " + err.message);
    },
  });

  const generateCombinationsMutation = useMutation({
    mutationFn: async (product: Product) => {
      const { data: userData } = await supabase.auth.getUser();
      const userId = userData.user?.id || "";
      const { data: profileData } = await supabase
        .from("profiles")
        .select("company_id")
        .eq("user_id", userId)
        .single();
      if (!profileData?.company_id) throw new Error("Empresa não identificada.");

      return await generateCommercialProducts({
        product_id: product.id,
        company_id: profileData.company_id,
        supplier_id: product.supplier_id || undefined,
        executed_by: userId || null,
      });
    },
    onSuccess: (result) => {
      queryClient.invalidateQueries({ queryKey: ["products"] });
      queryClient.invalidateQueries({ queryKey: ["imported-products"] });
      if (result.errors.length > 0) {
        toast.error("Falha ao gerar combinações: " + result.errors.join("; "));
        return;
      }
      const parts = [
        `${result.commercial_products_created} criados`,
        result.commercial_products_updated
          ? `${result.commercial_products_updated} atualizados`
          : "",
        result.price_changes ? `${result.price_changes} preços alterados` : "",
        result.commercial_products_removed ? `${result.commercial_products_removed} removidos` : "",
      ].filter(Boolean);
      toast.success(`Produtos comerciais: ${parts.join(", ")}.`);
      // Mostra o motivo, não só a contagem — ex.: produto importado sem varredura.
      if (result.warnings.length > 0) {
        toast.warning(result.warnings[0], { duration: 8000 });
      }
    },
    onError: (err: Error) => {
      toast.error("Erro ao gerar combinações: " + err.message);
    },
  });

  // Backfill em massa: gera as combinações de TODOS os produtos de fornecedor
  // já importados (catalogação do motor técnico para o que já existe).
  const generateAllMutation = useMutation({
    mutationFn: async () => {
      const { data: userData } = await supabase.auth.getUser();
      const userId = userData.user?.id || "";
      const { data: profileData } = await supabase
        .from("profiles")
        .select("company_id")
        .eq("user_id", userId)
        .single();
      if (!profileData?.company_id) throw new Error("Empresa não identificada.");

      const supplierProducts = (dbProducts || []).filter(
        (p) => p.supplier_id || p.imported_from_supplier,
      );
      if (supplierProducts.length === 0)
        throw new Error("Nenhum produto de fornecedor para catalogar.");

      let ok = 0,
        fail = 0,
        totalCombos = 0;
      for (const p of supplierProducts) {
        try {
          const gen = await generateCommercialProducts({
            product_id: p.id,
            company_id: profileData.company_id,
            supplier_id: p.supplier_id || undefined,
            executed_by: userId || null,
          });
          totalCombos += gen.commercial_products_created + gen.commercial_products_updated;
          ok++;
        } catch {
          fail++;
        }
      }
      return { ok, fail, totalCombos, total: supplierProducts.length };
    },
    onSuccess: (r) => {
      queryClient.invalidateQueries({ queryKey: ["products"] });
      queryClient.invalidateQueries({ queryKey: ["imported-products"] });
      toast.success(
        `Catalogação concluída: ${r.ok}/${r.total} produtos · ${r.totalCombos} produtos comerciais` +
          (r.fail ? ` · ${r.fail} falharam` : "") +
          ".",
      );
    },
    onError: (err: Error) => {
      toast.error("Erro na catalogação em massa: " + err.message);
    },
  });

  function handleEdit(product: Product) {
    setEditingProduct(product);
    setIsModalOpen(true);
  }

  const { editar } = Route.useSearch();
  useEffect(() => {
    if (!editar || !dbProducts) return;
    const product = (dbProducts as Product[]).find((p) => p.id === editar);
    if (product) handleEdit(product);
    else toast.error("Produto não encontrado no Flow.");
    navigate({ to: "/produtos", search: {}, replace: true });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editar, dbProducts]);

  function handleNew() {
    setEditingProduct(null);
    setIsModalOpen(true);
  }

  function handleGenerateQuote(product: Product) {
    navigate({ to: "/novo-orcamento", search: { productId: product.id } });
  }

  return (
    <>
      <PageHeader
        title="Produtos & Serviços"
        description="Catálogo unificado — manuais e importados de fornecedores"
        action={
          <div className="flex gap-3 items-center">
            <Button
              onClick={() => navigate({ to: "/produtos/importar" })}
              className="bg-gradient-to-r from-violet-600 to-indigo-600 hover:from-violet-700 hover:to-indigo-700 text-white border-0 shadow-lg shadow-indigo-500/20 transition-all hover:scale-105"
            >
              <Sparkles className="h-4 w-4 mr-2 animate-pulse" />
              Importar por link
            </Button>

            <div className="h-6 w-[1px] bg-border mx-1 hidden sm:block"></div>

            <Button
              variant="outline"
              onClick={() => setIsImportModalOpen(true)}
              className="border-dashed border-2 hover:bg-secondary/80 transition-all"
            >
              <Truck className="h-4 w-4 mr-2 text-muted-foreground" /> Hub
            </Button>

            <Button
              variant="outline"
              disabled={generateAllMutation.isPending}
              onClick={() => {
                if (
                  window.confirm(
                    "Gerar as combinações do fornecedor para TODOS os produtos importados? Isso cria/atualiza os produtos comerciais e não duplica.",
                  )
                ) {
                  generateAllMutation.mutate();
                }
              }}
              className="shadow-sm hover:shadow-md transition-all"
            >
              {generateAllMutation.isPending ? (
                <Loader2 className="h-4 w-4 mr-2 animate-spin" />
              ) : (
                <Layers className="h-4 w-4 mr-2 text-muted-foreground" />
              )}
              Catalogar combinações
            </Button>

            <Button
              variant="outline"
              onClick={() => navigate({ to: "/motor-produtos" })}
              className="shadow-sm hover:shadow-md transition-all"
            >
              <Settings2 className="h-4 w-4 mr-2 text-muted-foreground" /> Motor Técnico
            </Button>

            <Button
              onClick={handleNew}
              className="shadow-md hover:shadow-lg transition-all hover:scale-105"
            >
              <Plus className="h-4 w-4 mr-2" /> Novo Produto
            </Button>
          </div>
        }
      />

      {/* Filtros superiores */}
      <Card className="p-4 mb-4">
        <div className="flex flex-col md:flex-row gap-3">
          <div className="relative flex-1">
            <Search className="absolute left-3 top-1/2 -translate-y-1/2 h-4 w-4 text-muted-foreground" />
            <Input
              placeholder="Buscar por nome, SKU ou fornecedor..."
              value={searchTerm}
              onChange={(e) => setSearchTerm(e.target.value)}
              className="pl-9"
            />
          </div>
          <Select value={filterType} onValueChange={setFilterType}>
            <SelectTrigger className="w-full md:w-52">
              <SelectValue placeholder="Filtrar por tipo" />
            </SelectTrigger>
            <SelectContent>
              {FILTER_OPTIONS.map((opt) => (
                <SelectItem key={opt.value} value={opt.value}>
                  <span className="flex items-center gap-2">
                    <opt.icon className="h-3.5 w-3.5" />
                    {opt.label}
                    {filterCounts[opt.value as keyof typeof filterCounts] !== undefined && (
                      <span className="text-muted-foreground text-[10px] ml-1">
                        ({filterCounts[opt.value as keyof typeof filterCounts]})
                      </span>
                    )}
                  </span>
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        {/* Chips de categoria */}
        <div className="flex flex-wrap gap-2 mt-4">
          <button
            onClick={() => setSelectedCat("Todos")}
            className={`text-xs px-3 py-1.5 rounded-full transition-colors ${selectedCat === "Todos" ? "bg-primary text-primary-foreground font-semibold" : "bg-secondary hover:bg-primary hover:text-primary-foreground"}`}
          >
            Todos
          </button>
          {CATEGORIAS.map((c) => (
            <button
              key={c}
              onClick={() => setSelectedCat(c)}
              className={`text-xs px-3 py-1.5 rounded-full transition-colors ${selectedCat === c ? "bg-primary text-primary-foreground font-semibold" : "bg-secondary hover:bg-primary hover:text-primary-foreground"}`}
            >
              {c}
            </button>
          ))}
        </div>
      </Card>

      {/* Tabela */}
      <Card>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead className="w-12"></TableHead>
              <TableHead>Produto</TableHead>
              <TableHead className="hidden md:table-cell">Origem</TableHead>
              <TableHead className="hidden lg:table-cell">SKU</TableHead>
              <TableHead>Categoria</TableHead>
              <TableHead className="hidden md:table-cell">Unidade</TableHead>
              {showCosts && <TableHead>Custo</TableHead>}
              <TableHead>Preço Venda</TableHead>
              {showCosts && <TableHead className="hidden lg:table-cell">Margem</TableHead>}
              <TableHead>Status</TableHead>
              <TableHead className="w-12"></TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading ? (
              <TableRow>
                <TableCell
                  colSpan={showCosts ? 11 : 9}
                  className="text-center py-6 text-muted-foreground"
                >
                  <Loader2 className="h-6 w-6 animate-spin mx-auto" />
                </TableCell>
              </TableRow>
            ) : isError ? (
              <TableRow>
                <TableCell
                  colSpan={showCosts ? 11 : 9}
                  className="text-center py-6 text-destructive font-semibold"
                >
                  Erro ao carregar produtos:{" "}
                  {error instanceof Error ? error.message : String(error)}
                </TableCell>
              </TableRow>
            ) : filteredData?.length === 0 ? (
              <TableRow>
                <TableCell
                  colSpan={showCosts ? 11 : 9}
                  className="text-center py-6 text-muted-foreground"
                >
                  Nenhum produto encontrado.
                </TableCell>
              </TableRow>
            ) : (
              filteredData?.map((p) => {
                try {
                  const imgSrc = p.image_url || p.main_image_url;
                  const costVal = Number(p.cost_price || p.base_cost || 0);
                  const saleVal = Number(p.sale_price || p.suggested_price || 0);
                  const marginVal = Number(p.margin_percent || p.target_margin || 0);
                  const skuDisplay = p.internal_sku || p.supplier_sku || "—";
                  const isMarginValid = !isNaN(marginVal);
                  const storeSync = storeByCrmId.get(p.id);
                  const health = healthByCrmId.get(p.id);
                  const syncDetail = health ? describeSyncHealth(health) : null;
                  const withdrawn = isWithdrawn(health);

                  let formattedCost = "R$ 0,00";
                  try {
                    formattedCost = fmt.format(costVal);
                  } catch (e) {
                    console.error("Erro ao formatar custo:", e);
                  }

                  let formattedSale = "R$ 0,00";
                  try {
                    formattedSale = fmt.format(saleVal);
                  } catch (e) {
                    console.error("Erro ao formatar preço de venda:", e);
                  }

                  return (
                    <TableRow key={p.id}>
                      {/* Imagem */}
                      <TableCell>
                        {imgSrc ? (
                          <img
                            src={imgSrc}
                            alt={p.name || "Sem nome"}
                            className="h-10 w-10 rounded-md object-cover border"
                          />
                        ) : (
                          <div className="h-10 w-10 rounded-md bg-secondary flex items-center justify-center">
                            <Package className="h-4 w-4 text-muted-foreground" />
                          </div>
                        )}
                      </TableCell>
                      {/* Nome + nome comercial + fornecedor */}
                      <TableCell>
                        <div className="flex flex-col">
                          <span className="font-semibold text-sm leading-tight">
                            {p.name || "Sem nome"}
                          </span>
                          {p.commercial_name && p.commercial_name !== p.name && (
                            <span className="text-xs text-muted-foreground">
                              {p.commercial_name}
                            </span>
                          )}
                          {p.supplier_name && (
                            <span className="text-[10px] text-info flex items-center gap-1 mt-0.5">
                              <Truck className="h-2.5 w-2.5" /> {p.supplier_name}
                            </span>
                          )}
                          {storeSync ? (
                            <span className="mt-1 flex flex-wrap items-center gap-1 text-[10px]">
                              <StatusBadge
                                variant={syncStatusDisplay(storeSync.sync_status).variant}
                              >
                                {syncStatusDisplay(storeSync.sync_status).label}
                              </StatusBadge>
                              <span className="text-muted-foreground">
                                {storeSync.imagens} mídia(s) · {storeSync.opcoes} opção(ões) ·{" "}
                                {storeSync.tiragens} tiragem(ns)
                              </span>
                            </span>
                          ) : null}
                          {syncDetail && syncDetail.summary.length > 0 ? (
                            <span
                              className="mt-0.5 text-[10px] text-warning"
                              title={syncDetail.dates.join("\n")}
                            >
                              {syncDetail.summary.join(" · ")}
                            </span>
                          ) : syncDetail ? (
                            <span className="mt-0.5 text-[10px] text-muted-foreground">
                              {syncDetail.dates.join(" · ")}
                            </span>
                          ) : null}
                        </div>
                      </TableCell>
                      {/* Origem */}
                      <TableCell className="hidden md:table-cell">
                        {getOriginBadge(p.origin, p.type, p.imported_from_supplier)}
                      </TableCell>
                      {/* SKU */}
                      <TableCell className="hidden lg:table-cell">
                        <span className="font-mono text-xs text-muted-foreground">
                          {skuDisplay}
                        </span>
                      </TableCell>
                      {/* Categoria */}
                      <TableCell>
                        <StatusBadge variant="muted">{p.category || "Geral"}</StatusBadge>
                      </TableCell>
                      {/* Unidade */}
                      <TableCell className="hidden md:table-cell text-muted-foreground">
                        {p.unit_measure || "—"}
                      </TableCell>
                      {/* Custo */}
                      {showCosts && <TableCell className="text-sm">{formattedCost}</TableCell>}
                      {/* Preço venda */}
                      <TableCell className="font-bold text-foreground text-sm">
                        {formattedSale}
                      </TableCell>
                      {/* Margem */}
                      {showCosts && (
                        <TableCell className="hidden lg:table-cell">
                          <span
                            className={`font-semibold text-sm ${marginVal >= 30 ? "text-success" : marginVal >= 15 ? "text-warning" : "text-destructive"}`}
                          >
                            {isMarginValid ? `${marginVal.toFixed(0)}%` : "—%"}
                          </span>
                        </TableCell>
                      )}
                      {/* Status */}
                      <TableCell>
                        <StatusBadge variant={p.status === "Ativo" ? "success" : "muted"}>
                          {p.status || "Ativo"}
                        </StatusBadge>
                      </TableCell>
                      {/* Ações */}
                      <TableCell>
                        <DropdownMenu>
                          <DropdownMenuTrigger asChild>
                            <Button size="icon" variant="ghost">
                              <MoreVertical className="h-4 w-4" />
                            </Button>
                          </DropdownMenuTrigger>
                          <DropdownMenuContent align="end">
                            <DropdownMenuItem onClick={() => handleEdit(p)}>
                              <Edit className="h-4 w-4 mr-2" /> Editar
                            </DropdownMenuItem>
                            <DropdownMenuItem onClick={() => duplicateMutation.mutate(p)}>
                              <Copy className="h-4 w-4 mr-2" /> Duplicar
                            </DropdownMenuItem>
                            <DropdownMenuSeparator />
                            <DropdownMenuItem onClick={() => handleGenerateQuote(p)}>
                              <FilePlus2 className="h-4 w-4 mr-2" /> Gerar Orçamento
                            </DropdownMenuItem>
                            <DropdownMenuItem
                              onClick={() => publishToStoreMutation.mutate(p)}
                              disabled={publishToStoreMutation.isPending}
                            >
                              <Store className="h-4 w-4 mr-2" />{" "}
                              {storeSync && !withdrawn ? "Ressincronizar loja" : "Publicar na loja"}
                            </DropdownMenuItem>
                            {storeSync && !withdrawn ? (
                              <>
                                <DropdownMenuItem
                                  onClick={() =>
                                    setWithdrawTarget({ product: p, mode: "unpublish" })
                                  }
                                >
                                  <EyeOff className="h-4 w-4 mr-2" />{" "}
                                  {WITHDRAW_LABEL.unpublish.action}
                                </DropdownMenuItem>
                                <DropdownMenuItem
                                  onClick={() => setWithdrawTarget({ product: p, mode: "archive" })}
                                >
                                  <Archive className="h-4 w-4 mr-2" />{" "}
                                  {WITHDRAW_LABEL.archive.action}
                                </DropdownMenuItem>
                              </>
                            ) : null}
                            <DropdownMenuItem onClick={() => setMarketplaceProduct(p)}>
                              <Store className="h-4 w-4 mr-2" /> Rascunho Marketplace
                            </DropdownMenuItem>
                            {(p.supplier_id || p.imported_from_supplier) && (
                              <DropdownMenuItem
                                onClick={() => generateCombinationsMutation.mutate(p)}
                                disabled={generateCombinationsMutation.isPending}
                              >
                                <Layers className="h-4 w-4 mr-2" /> Gerar Combinações do Fornecedor
                              </DropdownMenuItem>
                            )}
                            <DropdownMenuSeparator />
                            {/* Publicado nunca é excluído: o banco recusa (despublique ou arquive). */}
                            <DropdownMenuItem
                              className="text-destructive focus:text-destructive"
                              disabled={!!storeSync}
                              title={
                                storeSync
                                  ? "Já publicado na loja: despublique ou arquive."
                                  : undefined
                              }
                              onClick={() => setDeleteConfirmProduct(p)}
                            >
                              <Trash2 className="h-4 w-4 mr-2" />{" "}
                              {storeSync ? "Remover (publicado)" : "Remover"}
                            </DropdownMenuItem>
                          </DropdownMenuContent>
                        </DropdownMenu>
                      </TableCell>
                    </TableRow>
                  );
                } catch (err) {
                  console.error("Erro renderizando produto na tabela:", p, err);
                  return (
                    <TableRow key={p?.id || Math.random().toString()}>
                      <TableCell
                        colSpan={showCosts ? 11 : 9}
                        className="text-destructive text-xs py-2 text-center"
                      >
                        Erro ao exibir produto "{p?.name || "Sem nome"}". Verifique o console de
                        desenvolvedor.
                      </TableCell>
                    </TableRow>
                  );
                }
              })
            )}
          </TableBody>
        </Table>
      </Card>

      {/* Editor Avançado de Produto (drawer) */}
      <ProductEditor
        open={isModalOpen}
        onOpenChange={(open) => {
          setIsModalOpen(open);
          if (!open) setEditingProduct(null);
        }}
        product={editingProduct}
        suppliers={suppliers}
        onRequestQuote={(id) => navigate({ to: "/orcamentos", search: { selectProductId: id } })}
        onRequestMarketplace={(p) => {
          setIsModalOpen(false);
          setMarketplaceProduct(p);
        }}
        onRequestDuplicate={(p) => duplicateMutation.mutate(p)}
      />

      {/* Modal de Importação do Hub */}
      <Dialog open={isImportModalOpen} onOpenChange={setIsImportModalOpen}>
        <DialogContent className="sm:max-w-3xl max-h-[85vh] flex flex-col">
          <DialogHeader>
            <DialogTitle className="flex items-center gap-2">
              <Truck className="h-5 w-5 text-info" />
              Importar do Hub de Fornecedores
            </DialogTitle>
            <DialogDescription>
              Selecione produtos capturados pelo Hub para incluí-los em Produtos & Serviços.
            </DialogDescription>
          </DialogHeader>
          <div className="flex-1 overflow-y-auto mt-2 pr-2">
            {isHubLoading ? (
              <div className="h-32 flex items-center justify-center">
                <Loader2 className="h-6 w-6 text-primary animate-spin" />
              </div>
            ) : hubCatalogItems && hubCatalogItems.length > 0 ? (
              <div className="border rounded-lg overflow-hidden">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead className="w-12"></TableHead>
                      <TableHead>Produto</TableHead>
                      <TableHead>Fornecedor</TableHead>
                      <TableHead>SKU</TableHead>
                      {showCosts && <TableHead>Custo</TableHead>}
                      <TableHead>Status</TableHead>
                      <TableHead className="text-right">Ação</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {hubCatalogItems.map((item) => {
                      // "Já no catálogo" é decidido pela existência real em `products`,
                      // não pelo flag extraction_status (que pode estar dessincronizado).
                      const isAlreadyImported =
                        (!!item.source_url && importedKeys.urls.has(item.source_url)) ||
                        (!!item.supplier_sku && importedKeys.skus.has(item.supplier_sku));
                      const cost = Number(item.current_price) || 0;
                      return (
                        <TableRow key={item.id} className={isAlreadyImported ? "opacity-60" : ""}>
                          <TableCell>
                            {item.main_image_url ? (
                              <img
                                src={item.main_image_url}
                                alt={item.product_name ?? ""}
                                className="h-9 w-9 rounded-md object-cover border"
                              />
                            ) : (
                              <div className="h-9 w-9 rounded-md bg-secondary flex items-center justify-center">
                                <Package className="h-4 w-4 text-muted-foreground" />
                              </div>
                            )}
                          </TableCell>
                          <TableCell className="font-semibold text-sm max-w-[200px] truncate">
                            {item.product_name}
                          </TableCell>
                          <TableCell>
                            <StatusBadge variant="info">
                              {item.suppliers?.name || "Parceiro"}
                            </StatusBadge>
                          </TableCell>
                          <TableCell className="font-mono text-xs">
                            {item.supplier_sku || "—"}
                          </TableCell>
                          {showCosts && (
                            <TableCell className="text-sm font-medium">
                              {fmt.format(cost)}
                            </TableCell>
                          )}
                          <TableCell>
                            {isAlreadyImported ? (
                              <StatusBadge variant="success">Importado</StatusBadge>
                            ) : (
                              <StatusBadge variant="warning">Pendente</StatusBadge>
                            )}
                          </TableCell>
                          <TableCell className="text-right">
                            {isAlreadyImported ? (
                              <span className="text-xs text-muted-foreground">Já no catálogo</span>
                            ) : (
                              <DropdownMenu>
                                <DropdownMenuTrigger asChild>
                                  <Button
                                    size="sm"
                                    variant="outline"
                                    disabled={importFromHubMutation.isPending}
                                  >
                                    {importFromHubMutation.isPending ? (
                                      <Loader2 className="h-3 w-3 mr-1 animate-spin" />
                                    ) : (
                                      <Plus className="h-3 w-3 mr-1" />
                                    )}
                                    Importar...
                                  </Button>
                                </DropdownMenuTrigger>
                                <DropdownMenuContent align="end">
                                  <DropdownMenuItem
                                    onClick={() =>
                                      importFromHubMutation.mutate({ item, type: "product" })
                                    }
                                  >
                                    <Package className="h-4 w-4 mr-2" /> Como Produto
                                  </DropdownMenuItem>
                                  <DropdownMenuItem
                                    onClick={() =>
                                      importFromHubMutation.mutate({ item, type: "service" })
                                    }
                                  >
                                    <Tag className="h-4 w-4 mr-2" /> Como Serviço
                                  </DropdownMenuItem>
                                </DropdownMenuContent>
                              </DropdownMenu>
                            )}
                          </TableCell>
                        </TableRow>
                      );
                    })}
                  </TableBody>
                </Table>
              </div>
            ) : (
              <div className="text-center p-8 border border-dashed rounded-lg">
                <Package className="h-10 w-10 mx-auto mb-3 text-muted-foreground/30" />
                <p className="text-muted-foreground mb-2 font-semibold">
                  Nenhum produto capturado ainda.
                </p>
                <p className="text-xs text-muted-foreground mb-4">
                  Use o Importador por Link para trazer produtos do fornecedor.
                </p>
                <Button onClick={() => navigate({ to: "/produtos/importar" })}>
                  <Sparkles className="h-4 w-4 mr-2" />
                  Ir para o Importador por Link
                </Button>
              </div>
            )}
          </div>
          <DialogFooter className="mt-4 pt-4 border-t">
            <Button
              variant="ghost"
              onClick={() => navigate({ to: "/produtos/importar" })}
              className="mr-auto text-muted-foreground"
            >
              Não achou o que procurava? Importar por link
            </Button>
            <Button onClick={() => setIsImportModalOpen(false)}>Concluir</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* Dialog de confirmação de exclusão */}
      <Dialog
        open={!!withdrawTarget}
        onOpenChange={(open) => {
          if (!open) {
            setWithdrawTarget(null);
            setWithdrawReason("");
          }
        }}
      >
        <DialogContent className="sm:max-w-[440px]">
          <DialogHeader>
            <DialogTitle>
              {withdrawTarget ? WITHDRAW_LABEL[withdrawTarget.mode].action : ""}
            </DialogTitle>
            <DialogDescription>
              {withdrawTarget?.mode === "archive"
                ? "O produto sai de venda e fica preservado com pedidos e histórico. Só volta publicando de novo pelo Flow."
                : "O produto sai da vitrine e pode voltar a qualquer momento com “Publicar na loja”."}{" "}
              Nada é apagado.
            </DialogDescription>
          </DialogHeader>
          <p className="text-sm">
            <strong>{withdrawTarget?.product.name}</strong>
          </p>
          <Textarea
            placeholder="Motivo (obrigatório), ex.: fornecedor sem estoque"
            value={withdrawReason}
            maxLength={500}
            onChange={(e) => setWithdrawReason(e.target.value)}
          />
          <DialogFooter>
            <Button variant="outline" onClick={() => setWithdrawTarget(null)}>
              Cancelar
            </Button>
            <Button
              variant="destructive"
              disabled={!withdrawReason.trim() || withdrawMutation.isPending}
              onClick={() => {
                if (withdrawTarget) {
                  withdrawMutation.mutate({ ...withdrawTarget, reason: withdrawReason });
                }
              }}
            >
              {withdrawMutation.isPending && <Loader2 className="h-4 w-4 mr-2 animate-spin" />}
              {withdrawTarget?.mode === "archive" ? "Arquivar" : "Despublicar"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog
        open={!!deleteConfirmProduct}
        onOpenChange={(open) => !open && setDeleteConfirmProduct(null)}
      >
        <DialogContent className="sm:max-w-[400px]">
          <DialogHeader>
            <DialogTitle>Confirmar exclusão</DialogTitle>
          </DialogHeader>
          <p className="text-muted-foreground text-sm">
            Tem certeza que deseja remover o produto <strong>{deleteConfirmProduct?.name}</strong>?
            Ele nunca foi publicado na loja; esta ação não pode ser desfeita.
          </p>
          <DialogFooter>
            <Button variant="outline" onClick={() => setDeleteConfirmProduct(null)}>
              Cancelar
            </Button>
            <Button
              variant="destructive"
              disabled={deleteMutation.isPending}
              onClick={() => {
                if (deleteConfirmProduct) {
                  deleteMutation.mutate(deleteConfirmProduct.id, {
                    onSuccess: () => setDeleteConfirmProduct(null),
                  });
                }
              }}
            >
              {deleteMutation.isPending && <Loader2 className="h-4 w-4 mr-2 animate-spin" />}
              Remover
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* Modal de Marketplace (do Hub) */}
      {marketplaceProduct && (
        <MarketplaceVariationsModal
          open={!!marketplaceProduct}
          onClose={() => setMarketplaceProduct(null)}
          product={marketplaceProduct}
          onNavigateToDrafts={() => navigate({ to: "/hub-fornecedores" })}
        />
      )}
    </>
  );
}
