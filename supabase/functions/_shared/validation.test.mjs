import assert from "node:assert/strict";
import test from "node:test";
import { validateContactPayload, validateTenderPayload } from "./validation.ts";

const contactInput = {
  company: "  Example Ltd ",
  project: "Project A",
  contactName: "Casey Example",
  email: "CASEY@example.com",
  requirement: "Source 120 timber sheets",
  quantityScope: "120",
  deliveryLocation: "Leeds",
  requiredDate: "2027-02-01",
  privacyAcknowledged: true,
  turnstileToken: "test-token",
};

const tenderInput = {
  company: "Example Ltd",
  project: "Project A",
  contactName: "Casey Example",
  email: "casey@example.com",
  requirementTitle: "Timber supply",
  requirement: "Supply timber sheets for the project.",
  category: "Timber & Sheet Materials",
  estimatedQuantity: 120,
  unit: "Pieces",
  deliveryLocation: "Leeds",
  requiredDeliveryDate: "2027-06-01",
  tenderClosingDate: "2027-01-01",
  privacyAcknowledged: true,
  turnstileToken: "test-token",
};

test("normalizes contact values and accepts optional fields", () => {
  const result = validateContactPayload(contactInput);
  assert.equal(result.company, "Example Ltd");
  assert.equal(result.email, "casey@example.com");
  assert.equal(result.quantityScope, "120");
});

test("rejects unapproved document fields", () => {
  assert.throws(
    () => validateContactPayload({ ...contactInput, documents: ["drawing.pdf"] }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateTenderPayload({ ...tenderInput, documents: ["drawing.pdf"] }),
    { code: "VALIDATION_FAILED" },
  );
});

test("requires privacy acknowledgement and an email address", () => {
  assert.throws(
    () => validateContactPayload({ ...contactInput, privacyAcknowledged: false }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateContactPayload({ ...contactInput, email: "not-an-email" }),
    { code: "VALIDATION_FAILED" },
  );
});

test("accepts only current tender categories and units", () => {
  assert.equal(validateTenderPayload(tenderInput).unit, "Pieces");
  assert.equal(
    validateTenderPayload({ ...tenderInput, estimatedQuantity: 2_147_483_647 })
      .estimatedQuantity,
    2_147_483_647,
  );
  assert.throws(
    () => validateTenderPayload({ ...tenderInput, category: "Other" }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateTenderPayload({ ...tenderInput, unit: "Boxes" }),
    { code: "VALIDATION_FAILED" },
  );
});

test("rejects invalid dates, dates in the past, and non-positive quantities", () => {
  assert.throws(
    () => validateContactPayload({ ...contactInput, requiredDate: "2027-02-30" }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateTenderPayload({ ...tenderInput, estimatedQuantity: 0 }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateTenderPayload({ ...tenderInput, estimatedQuantity: 2_147_483_648 }),
    { code: "VALIDATION_FAILED" },
  );
  assert.throws(
    () => validateTenderPayload({
      ...tenderInput,
      requiredDeliveryDate: "2025-01-01",
    }, new Date("2026-01-01T00:00:00Z")),
    { code: "VALIDATION_FAILED" },
  );
});
