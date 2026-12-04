const encoder = new TextEncoder();

export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", encoder.encode(value));
  return new Uint8Array(digest).toHex();
}

export function bearerSecret(header: string | null): string | undefined {
  // The bearer is a capability to its own namespace, not a deployment-wide credential.
  return /^Bearer +([A-Za-z0-9._~+/-]{1,512}={0,2})$/i.exec(header ?? "")?.[1];
}

export function userKey(secret: string, pepper = ""): Promise<string> {
  return sha256Hex(pepper + ":" + secret);
}
