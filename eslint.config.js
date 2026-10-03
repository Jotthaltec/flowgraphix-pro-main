import js from "@eslint/js";
import eslintPluginPrettier from "eslint-plugin-prettier/recommended";
import globals from "globals";
import reactHooks from "eslint-plugin-react-hooks";
import reactRefresh from "eslint-plugin-react-refresh";
import tseslint from "typescript-eslint";

export default tseslint.config(
  // .vercel/output guarda o bundle de produção minificado do último deploy.
  // Sem isto, o eslint-plugin-prettier tenta formatar JS minificado de uma
  // linha só — o pior caso para o algoritmo de diff do Prettier, e é isso
  // que fazia `npm run lint` levar dezenas de minutos em vez de segundos.
  // types.ts é gerado (supabase gen types): não se formata nem se revisa à mão.
  { ignores: ["dist", ".output", ".vinxi", ".vercel", "src/integrations/supabase/types.ts"] },
  {
    extends: [js.configs.recommended, ...tseslint.configs.recommended],
    files: ["**/*.{ts,tsx}"],
    languageOptions: {
      ecmaVersion: 2020,
      globals: globals.browser,
    },
    plugins: {
      "react-hooks": reactHooks,
      "react-refresh": reactRefresh,
    },
    rules: {
      ...reactHooks.configs.recommended.rules,
      "no-restricted-imports": [
        "error",
        {
          paths: [
            {
              name: "server-only",
              message:
                "TanStack Start does not use the Next.js `server-only` package. Rename the module to `*.server.ts` or mark it with `@tanstack/react-start/server-only`.",
            },
          ],
        },
      ],
      "react-refresh/only-export-components": ["warn", { allowConstantExport: true }],
      // Exceções intencionais, as mesmas que o tsconfig aceita:
      // - parâmetro ignorado de propósito (ex.: callback de String.replace) leva prefixo "_";
      // - `const { campo, ...resto } = obj` é o jeito de tirar um campo do payload.
      "@typescript-eslint/no-unused-vars": [
        "error",
        { argsIgnorePattern: "^_", ignoreRestSiblings: true },
      ],
    },
  },
  eslintPluginPrettier,
);
