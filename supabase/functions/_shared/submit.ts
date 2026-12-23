import { fingerprintCandidates, rateHashCandidates } from "./crypto.ts";
import { allowedOrigins, loadKeyring, requiredEnv } from "./env.ts";
import { HttpError } from "./errors.ts";
import {
  errorResponse,
  idempotencyKey,
  jsonResponse,
  readJsonBody,
  validateRequestOrigin,
} from "./http.ts";
import { submitEnquiryRpc } from "./rpc.ts";
import {
  isLocalTurnstileTestConfiguration,
  verifyTurnstile,
} from "./turnstile.ts";
import { PRIVACY_NOTICE_VERSION, validateContactPayload, validateTenderPayload } from "./validation.ts";

type Workflow = "contact" | "tender";

type SubmissionOperation =
  | "origin_config"
  | "request_validation"
  | "environment_config"
  | "turnstile"
  | "keyring_load"
  | "fingerprint_generation"
  | "rate_hash_generation"
  | "database_rpc"
  | "response_mapping";

type DiagnosticErrorCategory =
  | "http_error"
  | "abort_error"
  | "type_error"
  | "range_error"
  | "syntax_error"
  | "ordinary_error"
  | "non_error";

export function logSubmissionFailure(
  workflow: Workflow,
  operation: SubmissionOperation,
  error: unknown,
): void {
  const errorType = error instanceof HttpError
    ? "HttpError"
    : error instanceof Error
    ? "Error"
    : "non-Error";
  let category: DiagnosticErrorCategory;
  if (error instanceof HttpError) {
    category = "http_error";
  } else if (error instanceof Error) {
    switch (error.name) {
      case "AbortError":
        category = "abort_error";
        break;
      case "TypeError":
        category = "type_error";
        break;
      case "RangeError":
        category = "range_error";
        break;
      case "SyntaxError":
        category = "syntax_error";
        break;
      default:
        category = "ordinary_error";
    }
  } else {
    category = "non_error";
  }

  console.error({ workflow, operation, category, errorType });
}

export function createSubmissionHandler(workflow: Workflow) {
  return async (request: Request): Promise<Response> => {
    let origin = "";
    let operation: SubmissionOperation = "origin_config";
    try {
      const origins = allowedOrigins();
      operation = "request_validation";
      origin = validateRequestOrigin(request, origins);

      if (request.method === "OPTIONS") {
        return new Response(null, {
          status: 204,
          headers: {
            "access-control-allow-origin": origin,
            "access-control-allow-methods": "POST, OPTIONS",
            "access-control-allow-headers": "apikey, authorization, content-type, idempotency-key",
            "access-control-max-age": "600",
            "cache-control": "no-store",
            vary: "Origin",
          },
        });
      }
      if (request.method !== "POST") {
        throw new HttpError(405, "METHOD_NOT_ALLOWED", "Use POST to submit an enquiry.");
      }

      const key = idempotencyKey(request);
      const body = await readJsonBody(request);
      const payload = workflow === "contact"
        ? validateContactPayload(body)
        : validateTenderPayload(body);
      operation = "environment_config";
      const expectedHostname = requiredEnv("TURNSTILE_EXPECTED_HOSTNAME");
      const turnstileSecret = requiredEnv("TURNSTILE_SECRET_KEY");
      const privacyNoticeVersion = requiredEnv("PRIVACY_NOTICE_VERSION");
      const turnstileTestMode = Deno.env.get("TURNSTILE_TEST_MODE") === "true";
      if (privacyNoticeVersion !== PRIVACY_NOTICE_VERSION) {
        throw new Error("Privacy notice version does not match the deployed form version");
      }
      if (turnstileTestMode && !isLocalTurnstileTestConfiguration({
        enabled: true,
        secret: turnstileSecret,
        expectedHostname,
        supabaseUrl: requiredEnv("SUPABASE_URL"),
        allowedOrigins: origins,
      })) {
        throw new Error("TURNSTILE_TEST_MODE is only valid with Cloudflare test keys and local URLs");
      }

      operation = "turnstile";
      await verifyTurnstile(
        payload.turnstileToken,
        turnstileSecret,
        expectedHostname,
        workflow === "contact" ? "contact-enquiry" : "tender-enquiry",
        turnstileTestMode,
      );

      operation = "keyring_load";
      const fingerprintKeyring = loadKeyring("IDEMPOTENCY");
      const rateKeyring = loadKeyring("RATE_LIMIT");
      operation = "fingerprint_generation";
      const fingerprints = await fingerprintCandidates(
        fingerprintKeyring,
        workflow,
        payload,
        privacyNoticeVersion,
      );
      operation = "rate_hash_generation";
      const rateHashes = await rateHashCandidates(rateKeyring, workflow, payload.email);
      const { turnstileToken: _turnstileToken, ...databasePayload } = payload;

      operation = "database_rpc";
      const result = await submitEnquiryRpc(workflow, {
        p_idempotency_key: key,
        p_fingerprints: fingerprints,
        p_fingerprint_key_version: fingerprintKeyring.activeVersion,
        p_fingerprint_format_version: 1,
        p_payload: databasePayload,
        p_rate_hashes: rateHashes,
        p_rate_key_version: rateKeyring.activeVersion,
        p_privacy_notice_version: privacyNoticeVersion,
      });

      operation = "response_mapping";
      if (result.outcome === "conflict") {
        throw new HttpError(
          409,
          "IDEMPOTENCY_KEY_REUSED",
          "This submission key was already used for different enquiry details.",
        );
      }
      if (result.outcome === "rate_limited") {
        throw new HttpError(
          429,
          "RATE_LIMITED",
          "Too many submissions. Please wait before trying again.",
        );
      }
      if (result.outcome === "fingerprint_key_unavailable") {
        throw new HttpError(
          503,
          "TEMPORARILY_UNAVAILABLE",
          "We could not confirm this submission. Please try again shortly.",
        );
      }
      if ((result.outcome !== "created" && result.outcome !== "duplicate")
        || !result.enquiry_id) {
        throw new Error("Unexpected enquiry submission outcome");
      }

      return jsonResponse(202, {
        ok: true,
        reference: result.enquiry_id,
        message: "Your enquiry has been received.",
      }, origin);
    } catch (error) {
      logSubmissionFailure(workflow, operation, error);
      if (error instanceof HttpError && error.status === 429 && origin) {
        return jsonResponse(429, {
          ok: false,
          error: {
            code: error.code,
            message: error.message,
          },
        }, origin, { "retry-after": "60" });
      }
      if (origin) return errorResponse(error, origin);
      return new Response(null, {
        status: 403,
        headers: { "cache-control": "no-store" },
      });
    }
  };
}
