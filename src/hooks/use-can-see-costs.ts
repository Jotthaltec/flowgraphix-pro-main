import { useAuth } from "@/hooks/use-auth";
import { canSeeCosts } from "@/lib/permissions";

/** true para admin e financeiro (ver src/lib/permissions.ts). */
export function useCanSeeCosts(): boolean {
  const { profile } = useAuth();
  return canSeeCosts(profile?.role);
}
