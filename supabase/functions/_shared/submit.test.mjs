import assert from "node:assert/strict";
import test from "node:test";
import { HttpError } from "./errors.ts";
import { errorResponse } from "./http.ts";
import { logSubmissionFailure } from "./submit.ts";

test("submission diagnostics log only fixed metadata", () => {
  const originalError = console.error;
  const entries = [];
  console.error = (...args) => entries.push(args);

  try {
    const secretText = "turnstile-token-secret email@example.com private-enquiry-payload";
    const abortError = new Error(secretText);
    abortError.name = "AbortError";
    const nonError = {
      message: secretText,
      token: "another-turnstile-token",
      email: "private@example.com",
      payload: "private payload",
    };
    const cases = [
      {
        operation: "database_rpc",
        error: new Error(secretText),
        category: "ordinary_error",
        errorType: "Error",
      },
      {
        operation: "fingerprint_generation",
        error: new TypeError(secretText),
        category: "type_error",
        errorType: "Error",
      },
      {
        operation: "turnstile",
        error: abortError,
        category: "abort_error",
        errorType: "Error",
      },
      {
        operation: "rate_hash_generation",
        error: new RangeError(secretText),
        category: "range_error",
        errorType: "Error",
      },
      {
        operation: "request_validation",
        error: new SyntaxError(secretText),
        category: "syntax_error",
        errorType: "Error",
      },
      {
        operation: "request_validation",
        error: new HttpError(400, "VALIDATION_FAILED", secretText, {
          email: secretText,
        }),
        category: "http_error",
        errorType: "HttpError",
      },
      {
        operation: "response_mapping",
        error: nonError,
        category: "non_error",
        errorType: "non-Error",
      },
    ];

    for (const { operation, error } of cases) {
      logSubmissionFailure("contact", operation, error);
    }

    assert.deepEqual(
      entries.map(([entry]) => entry),
      cases.map(({ operation, category, errorType }) => ({
        workflow: "contact",
        operation,
        category,
        errorType,
      })),
    );
    for (const [entry] of entries) {
      assert.deepEqual(
        Object.keys(entry).sort(),
        ["category", "errorType", "operation", "workflow"],
      );
    }
  } finally {
    console.error = originalError;
  }

  const logged = JSON.stringify(entries);
  for (const sensitiveValue of [
    "turnstile-token-secret",
    "another-turnstile-token",
    "email@example.com",
    "private@example.com",
    "private-enquiry-payload",
    "private payload",
  ]) {
    assert.equal(logged.includes(sensitiveValue), false);
  }
});

test("submission error responses retain their existing status and body", async () => {
  const origin = "https://gts.example";
  const validationResponse = errorResponse(
    new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields."),
    origin,
  );
  assert.equal(validationResponse.status, 400);
  assert.deepEqual(await validationResponse.json(), {
    ok: false,
    error: {
      code: "VALIDATION_FAILED",
      message: "Please check the submitted fields.",
    },
  });

  const unavailableResponse = errorResponse(new Error("private diagnostic detail"), origin);
  assert.equal(unavailableResponse.status, 503);
  assert.deepEqual(await unavailableResponse.json(), {
    ok: false,
    error: {
      code: "TEMPORARILY_UNAVAILABLE",
      message: "We could not submit your enquiry. Please try again shortly.",
    },
  });
});
