import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";
import { generateKeyPairSync } from "node:crypto";

// Explicit test bindings avoid loading any local .env, .dev.vars, or shell secrets.
const { privateKey } = generateKeyPairSync("ec", {
  namedCurve: "prime256v1",
  privateKeyEncoding: { type: "pkcs8", format: "pem" },
  publicKeyEncoding: { type: "spki", format: "pem" },
});

export default defineConfig({
  plugins: [cloudflareTest({
    main: "./src/index.ts",
    miniflare: {
      compatibilityDate: "2026-12-04",
      durableObjects: { USER_PUSH_COORDINATOR: { className: "UserPushCoordinator", useSQLite: true } },
      outboundService: () => new Response(null, { status: 502 }),
      bindings: {
        APNS_KEY_ID: "test-key",
        APNS_TEAM_ID: "test-team",
        APNS_AUTH_KEY_P8: privateKey,
        ACCESS_SHARED_PEPPER: "test-pepper",
      },
    },
  })],
});
