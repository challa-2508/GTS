import type { HmacKeyring } from "./crypto.ts";

export function requiredEnv(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new Error(`Missing required server configuration: ${name}`);
  return value;
}

export function allowedOrigins(): string[] {
  const origins = requiredEnv("GTS_ALLOWED_ORIGINS")
    .split(",")
    .map((origin) => origin.trim())
    .filter(Boolean);
  if (!origins.length || origins.some((origin) => {
    try {
      return new URL(origin).origin !== origin;
    } catch {
      return true;
    }
  })) {
    throw new Error("Invalid GTS_ALLOWED_ORIGINS configuration");
  }
  return origins;
}

export function loadKeyring(prefix: "IDEMPOTENCY" | "RATE_LIMIT"): HmacKeyring {
  const keysRaw = requiredEnv(`${prefix}_HMAC_KEYS_JSON`);
  const activeRaw = requiredEnv(`${prefix}_HMAC_ACTIVE_VERSION`);
  const activeVersion = Number(activeRaw);
  if (!Number.isSafeInteger(activeVersion) || activeVersion < 1) {
    throw new Error(`Invalid ${prefix}_HMAC_ACTIVE_VERSION configuration`);
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(keysRaw);
  } catch {
    throw new Error(`Invalid ${prefix}_HMAC_KEYS_JSON configuration`);
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    throw new Error(`Invalid ${prefix}_HMAC_KEYS_JSON configuration`);
  }

  const keys = new Map<number, string>();
  for (const [versionText, secret] of Object.entries(parsed)) {
    const version = Number(versionText);
    if (!Number.isSafeInteger(version) || version < 1
      || typeof secret !== "string" || new TextEncoder().encode(secret).byteLength < 32) {
      throw new Error(`Invalid ${prefix} HMAC key configuration`);
    }
    keys.set(version, secret);
  }
  if (!keys.has(activeVersion)) {
    throw new Error(`Active ${prefix} HMAC key is unavailable`);
  }
  return { activeVersion, keys };
}
