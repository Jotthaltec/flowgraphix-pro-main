import { describe, expect, it } from "vitest";
import {
  isWriteRequest,
  previewBuildProblem,
  productionWritesAllowed,
  readOnlyFetch,
  resolveDeployEnv,
} from "@/lib/app-env";

const PROD = "https://gkbbzypdakjrvxwvfjlc.supabase.co";
const LOCAL = "http://127.0.0.1:54321";
const at = (path: string) => `${PROD}${path}`;

describe("resolveDeployEnv", () => {
  it("distingue dev, produção, preview e build local", () => {
    expect(resolveDeployEnv({ dev: true, vercelEnv: "production" })).toBe("development");
    expect(resolveDeployEnv({ vercelEnv: "production" })).toBe("production");
    expect(resolveDeployEnv({ vercelEnv: "preview" })).toBe("preview");
    expect(resolveDeployEnv({ vercelEnv: "" })).toBe("local");
  });
});

describe("productionWritesAllowed", () => {
  it("produção só grava a partir do deploy de produção", () => {
    expect(productionWritesAllowed("production", PROD)).toBe(true);
    expect(productionWritesAllowed("preview", PROD)).toBe(false);
    expect(productionWritesAllowed("local", PROD)).toBe(false);
    expect(productionWritesAllowed("development", PROD)).toBe(false);
  });

  it("banco local da homologação continua livre", () => {
    expect(productionWritesAllowed("development", LOCAL)).toBe(true);
    expect(productionWritesAllowed("local", LOCAL)).toBe(true);
  });
});

describe("previewBuildProblem", () => {
  it("recusa preview com chave administrativa", () => {
    expect(previewBuildProblem({ deployEnv: "preview", hasAdminKey: true })).toMatch(/Preview/);
    expect(previewBuildProblem({ deployEnv: "preview", hasAdminKey: false })).toBeNull();
    expect(previewBuildProblem({ deployEnv: "production", hasAdminKey: true })).toBeNull();
  });
});

describe("isWriteRequest", () => {
  it("leituras passam; tabelas e RPCs de escrita são barradas", () => {
    expect(isWriteRequest("GET", at("/rest/v1/orders"))).toBe(false);
    expect(isWriteRequest("PATCH", at("/rest/v1/orders?id=eq.1"))).toBe(true);
    expect(isWriteRequest("POST", at("/rest/v1/rpc/update_order_status"))).toBe(true);
    expect(isWriteRequest("POST", at("/rest/v1/rpc/crm_set_order_payment"))).toBe(true);
    expect(isWriteRequest("POST", at("/rest/v1/rpc/marketing_overview"))).toBe(false);
    expect(isWriteRequest("POST", at("/rest/v1/rpc/data_mode"))).toBe(false);
  });

  it("login passa; cadastro e upload são barrados", () => {
    expect(isWriteRequest("POST", at("/auth/v1/token?grant_type=password"))).toBe(false);
    expect(isWriteRequest("POST", at("/auth/v1/signup"))).toBe(true);
    expect(isWriteRequest("POST", at("/storage/v1/object/arquivos/a.pdf"))).toBe(true);
    expect(isWriteRequest("POST", at("/storage/v1/object/list/arquivos"))).toBe(false);
  });
});

describe("readOnlyFetch", () => {
  it("responde 403 sem tocar a rede e repassa leituras", async () => {
    const calls: string[] = [];
    const base = (async (input: RequestInfo | URL) => {
      calls.push(String(input));
      return new Response("[]");
    }) as typeof fetch;
    const guarded = readOnlyFetch(base);

    const blocked = await guarded(at("/rest/v1/rpc/cancel_order"), { method: "POST" });
    expect(blocked.status).toBe(403);
    expect((await blocked.json()).code).toBe("READ_ONLY_ENVIRONMENT");
    expect(calls).toEqual([]);

    await guarded(at("/rest/v1/orders"));
    expect(calls).toEqual([at("/rest/v1/orders")]);
  });
});
