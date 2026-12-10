import assert from "node:assert/strict";
import test from "node:test";
import {
  isLocalTurnstileTestConfiguration,
  isValidTurnstileResponse,
  TURNSTILE_TEST_SECRET,
} from "./turnstile.ts";

const localConfig = {
  enabled: true,
  secret: TURNSTILE_TEST_SECRET,
  expectedHostname: "example.com",
  supabaseUrl: "http://kong:8000",
  allowedOrigins: [
    "http://127.0.0.1:8000",
    "http://localhost:8000",
  ],
};

test("Cloudflare dummy response is accepted only in explicitly guarded local test mode", () => {
  assert.equal(isLocalTurnstileTestConfiguration(localConfig), true);
  assert.equal(isValidTurnstileResponse(
    { success: true, hostname: "example.com" },
    TURNSTILE_TEST_SECRET,
    "example.com",
    "contact-enquiry",
    true,
  ), true);
});

test("production Turnstile validation still requires the expected hostname and action", () => {
  const dummyResponse = { success: true, hostname: "example.com" };
  assert.equal(isValidTurnstileResponse(
    dummyResponse,
    TURNSTILE_TEST_SECRET,
    "example.com",
    "contact-enquiry",
  ), false);
  assert.equal(isValidTurnstileResponse(
    { success: true, hostname: "gts.example", action: "contact-enquiry" },
    "production-secret",
    "gts.example",
    "contact-enquiry",
  ), true);
});

test("test mode rejects remote URLs, non-local origins, or other secrets", () => {
  assert.equal(isLocalTurnstileTestConfiguration({
    ...localConfig,
    supabaseUrl: "https://project.supabase.co",
  }), false);
  assert.equal(isLocalTurnstileTestConfiguration({
    ...localConfig,
    allowedOrigins: ["https://gts.example"],
  }), false);
  assert.equal(isLocalTurnstileTestConfiguration({
    ...localConfig,
    secret: "not-the-test-key",
  }), false);
  assert.equal(isValidTurnstileResponse(
    { success: true, hostname: "wrong.example" },
    TURNSTILE_TEST_SECRET,
    "example.com",
    "contact-enquiry",
    true,
  ), false);
});
