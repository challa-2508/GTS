import type { ContactPayload, TenderPayload } from "./validation.ts";

export type HmacKeyring = {
  activeVersion: number;
  keys: ReadonlyMap<number, string>;
};

export function canonicalPayload(
  workflow: "contact" | "tender",
  payload: ContactPayload | TenderPayload,
  privacyNoticeVersion: string,
): string {
  const data = { ...payload } as Record<string, unknown>;
  delete data.turnstileToken;

  return JSON.stringify({
    formatVersion: 1,
    workflow,
    privacyNoticeVersion,
    payload: data,
  });
}

export async function hmacHex(secret: string, value: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value));
  return [...new Uint8Array(signature)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

export async function fingerprintCandidates(
  keyring: HmacKeyring,
  workflow: "contact" | "tender",
  payload: ContactPayload | TenderPayload,
  privacyNoticeVersion: string,
): Promise<Record<string, string>> {
  const canonical = canonicalPayload(workflow, payload, privacyNoticeVersion);
  const candidates: Record<string, string> = {};
  for (const [version, secret] of keyring.keys) {
    candidates[`1:${version}`] = await hmacHex(secret, canonical);
  }
  if (!keyring.keys.has(keyring.activeVersion)) {
    throw new Error("Active fingerprint key is unavailable");
  }
  return candidates;
}

export async function rateHashCandidates(
  keyring: HmacKeyring,
  workflow: "contact" | "tender",
  email: string,
): Promise<Record<string, string>> {
  const value = `gts-rate-limit-v1\0${workflow}\0${email.trim().toLowerCase()}`;
  const candidates: Record<string, string> = {};
  for (const [version, secret] of keyring.keys) {
    candidates[String(version)] = await hmacHex(secret, value);
  }
  if (!keyring.keys.has(keyring.activeVersion)) {
    throw new Error("Active rate-limit key is unavailable");
  }
  return candidates;
}
