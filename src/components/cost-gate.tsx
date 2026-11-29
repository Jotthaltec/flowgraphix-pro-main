import type { ReactNode } from "react";
import { Lock } from "lucide-react";
import { useAuth } from "@/hooks/use-auth";
import { canSeeCosts } from "@/lib/permissions";

/** Mostra o conteúdo só para quem pode ver custo e margem (admin e financeiro). */
export function CostGate({
  children,
  fallback = null,
}: {
  children: ReactNode;
  fallback?: ReactNode;
}) {
  const { profile } = useAuth();
  return <>{canSeeCosts(profile?.role) ? children : fallback}</>;
}

/** Página inteira de custo (ex.: Custos & Lucro): aviso para quem não pode ver. */
export function CostRoute({ children }: { children: ReactNode }) {
  const { profile } = useAuth();
  if (!profile) return null; // perfil ainda carregando
  if (canSeeCosts(profile.role)) return <>{children}</>;
  return (
    <div className="mx-auto mt-16 max-w-md rounded-lg border p-6 text-center">
      <Lock className="mx-auto h-6 w-6 text-muted-foreground" />
      <p className="mt-3 font-semibold">Acesso restrito</p>
      <p className="mt-1 text-sm text-muted-foreground">
        Custos e margens são visíveis só para administrador e financeiro.
      </p>
    </div>
  );
}
