type Credentials = { APNS_KEY_ID: string; APNS_TEAM_ID: string; APNS_AUTH_KEY_P8: string };
const encoder = new TextEncoder();
const maxAge = 45 * 60;
const cache = new Map<string, { team: string; pem: string; issued: number; jwt: string }>();

export async function providerToken(credentials: Credentials, now = Date.now()): Promise<string> {
  const { APNS_KEY_ID: kid, APNS_TEAM_ID: iss, APNS_AUTH_KEY_P8: pem } = credentials;
  const iat = Math.floor(now / 1000);
  const cached = cache.get(kid);
  if (cached?.team === iss && cached.pem === pem && iat >= cached.issued && iat - cached.issued < maxAge) {
    return cached.jwt;
  }
  const pkcs8 = Uint8Array.fromBase64(pem.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, ""));
  const key = await crypto.subtle.importKey("pkcs8", pkcs8, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const input = [ { alg: "ES256", kid }, { iss, iat } ]
    .map(part => encoder.encode(JSON.stringify(part)).toBase64({ alphabet: "base64url", omitPadding: true }))
    .join(".");
  // WebCrypto ECDSA returns a raw 64-byte r || s signature, as required by JOSE.
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(input));
  const jwt = input + "." + new Uint8Array(signature).toBase64({ alphabet: "base64url", omitPadding: true });
  cache.set(kid, { team: iss, pem, issued: iat, jwt });
  return jwt;
}
