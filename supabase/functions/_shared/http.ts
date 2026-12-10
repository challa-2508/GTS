import { HttpError } from "./errors.ts";
import { MAX_BODY_BYTES } from "./validation.ts";

export const corsHeaders = (origin: string) => ({
  "access-control-allow-origin": origin,
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-allow-headers": "apikey, authorization, content-type, idempotency-key",
  "access-control-max-age": "600",
  "cache-control": "no-store",
  vary: "Origin",
});

export function jsonResponse(
  status: number,
  body: unknown,
  origin: string,
  extraHeaders: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders(origin),
      ...extraHeaders,
      "content-type": "application/json; charset=utf-8",
      "x-content-type-options": "nosniff",
    },
  });
}

export function validateRequestOrigin(request: Request, allowedOrigins: readonly string[]): string {
  const origin = request.headers.get("origin");
  if (!origin || !allowedOrigins.includes(origin)) {
    throw new HttpError(403, "ORIGIN_NOT_ALLOWED", "This request is not allowed.");
  }
  return origin;
}

export async function readJsonBody(request: Request): Promise<unknown> {
  const contentType = request.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if (contentType !== "application/json") {
    throw new HttpError(415, "UNSUPPORTED_MEDIA_TYPE", "Submit the form as JSON.");
  }

  const declaredLength = request.headers.get("content-length");
  if (declaredLength && Number(declaredLength) > MAX_BODY_BYTES) {
    throw new HttpError(413, "REQUEST_TOO_LARGE", "The submitted form is too large.");
  }

  if (!request.body) {
    throw new HttpError(400, "INVALID_JSON", "The request body is not valid JSON.");
  }

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > MAX_BODY_BYTES) {
      await reader.cancel();
      throw new HttpError(413, "REQUEST_TOO_LARGE", "The submitted form is too large.");
    }
    chunks.push(value);
  }

  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  try {
    const body = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return JSON.parse(body);
  } catch {
    throw new HttpError(400, "INVALID_JSON", "The request body is not valid JSON.");
  }
}

export function idempotencyKey(request: Request): string {
  const value = request.headers.get("idempotency-key") ?? "";
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value)) {
    throw new HttpError(400, "INVALID_IDEMPOTENCY_KEY", "A valid idempotency key is required.");
  }
  return value.toLowerCase();
}

export function errorResponse(error: unknown, origin: string): Response {
  if (error instanceof HttpError) {
    return jsonResponse(error.status, {
      ok: false,
      error: {
        code: error.code,
        message: error.message,
        ...(error.fields ? { fields: error.fields } : {}),
      },
    }, origin);
  }
  return jsonResponse(503, {
    ok: false,
    error: {
      code: "TEMPORARILY_UNAVAILABLE",
      message: "We could not submit your enquiry. Please try again shortly.",
    },
  }, origin);
}
