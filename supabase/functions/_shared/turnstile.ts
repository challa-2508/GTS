import { HttpError } from "./errors.ts";

type TurnstileResponse = {
  success?: boolean;
  hostname?: string;
  action?: string;
};

export const TURNSTILE_TEST_SECRET = "1x0000000000000000000000000000000AA";

const localHostnames = new Set([
  "127.0.0.1",
  "localhost",
  "kong",
  "host.docker.internal",
]);

export function isLocalTurnstileTestConfiguration(config: {
  enabled: boolean;
  secret: string;
  expectedHostname: string;
  supabaseUrl: string;
  allowedOrigins: readonly string[];
}): boolean {
  if (!config.enabled
    || config.secret !== TURNSTILE_TEST_SECRET
    || config.expectedHostname !== "example.com"
    || !config.allowedOrigins.length) {
    return false;
  }

  try {
    const supabaseUrl = new URL(config.supabaseUrl);
    if (supabaseUrl.protocol !== "http:"
      || !localHostnames.has(supabaseUrl.hostname)
      || supabaseUrl.username
      || supabaseUrl.password) {
      return false;
    }

    return config.allowedOrigins.every((origin) => {
      const url = new URL(origin);
      return url.origin === origin
        && url.protocol === "http:"
        && localHostnames.has(url.hostname);
    });
  } catch {
    return false;
  }
}

export function isValidTurnstileResponse(
  result: TurnstileResponse,
  secret: string,
  expectedHostname: string,
  expectedAction: "contact-enquiry" | "tender-enquiry",
  localTestMode = false,
): boolean {
  if (!result.success || result.hostname !== expectedHostname) return false;
  if (result.action === expectedAction) return true;
  return localTestMode
    && secret === TURNSTILE_TEST_SECRET
    && expectedHostname === "example.com"
    && result.action === undefined;
}

export async function verifyTurnstile(
  token: string,
  secret: string,
  expectedHostname: string,
  expectedAction: "contact-enquiry" | "tender-enquiry",
  localTestMode = false,
): Promise<void> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 5000);
  try {
    const response = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ secret, response: token }),
      signal: controller.signal,
    });
    if (!response.ok) throw new Error(`Turnstile returned ${response.status}`);
    const result = await response.json() as TurnstileResponse;
    if (!isValidTurnstileResponse(
      result,
      secret,
      expectedHostname,
      expectedAction,
      localTestMode,
    )) {
      throw new HttpError(403, "SPAM_CHECK_FAILED", "Please complete the spam check and try again.");
    }
  } catch (error) {
    if (error instanceof HttpError) throw error;
    throw new HttpError(
      503,
      "SPAM_CHECK_UNAVAILABLE",
      "The spam check is temporarily unavailable. Please try again shortly.",
    );
  } finally {
    clearTimeout(timeout);
  }
}
