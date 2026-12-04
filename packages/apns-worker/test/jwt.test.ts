import { expect, it } from "vitest";
import { providerToken } from "../src/jwt";

it("signs a verifiable ES256 JWT and reuses it for less than 45 minutes", async () => {
  const keys = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  if (!("privateKey" in keys)) throw new Error("Expected P-256 key pair");
  const key = await crypto.subtle.exportKey("pkcs8", keys.privateKey);
  if (!(key instanceof ArrayBuffer)) throw new Error("Expected binary PKCS#8 key");
  const pkcs8 = new Uint8Array(key).toBase64();
  const credentials = { APNS_KEY_ID: "jwt-test", APNS_TEAM_ID: "synthetic-team",
    APNS_AUTH_KEY_P8: `-----BEGIN PRIVATE KEY-----\n${pkcs8}\n-----END PRIVATE KEY-----` };
  const now = Date.now();
  const jwt = await providerToken(credentials, now);
  const [header, claims, signature] = jwt.split(".");
  if (!header || !claims || !signature) throw new Error("Expected compact JWS");
  const decoder = new TextDecoder();
  const encoding = { alphabet: "base64url" } as const;
  expect(JSON.parse(decoder.decode(Uint8Array.fromBase64(header, encoding)))).toEqual({ alg: "ES256", kid: "jwt-test" });
  expect(JSON.parse(decoder.decode(Uint8Array.fromBase64(claims, encoding)))).toEqual({ iss: "synthetic-team", iat: Math.floor(now / 1000) });
  const raw = Uint8Array.fromBase64(signature, encoding);
  expect(raw.byteLength).toBe(64);
  expect(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, keys.publicKey, raw, new TextEncoder().encode(header + "." + claims))).toBe(true);
  expect(await providerToken(credentials, now + 44 * 60_000)).toBe(jwt);
  expect(await providerToken(credentials, now + 45 * 60_000)).not.toBe(jwt);
});
