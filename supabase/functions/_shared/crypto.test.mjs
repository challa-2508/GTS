import assert from "node:assert/strict";
import test from "node:test";
import {
  canonicalPayload,
  fingerprintCandidates,
  hmacHex,
  rateHashCandidates,
} from "./crypto.ts";

const payload = {
  company: "Example Ltd",
  contactName: "Casey Example",
  email: "casey@example.com",
  requirement: "Source timber.",
  privacyAcknowledged: true,
  turnstileToken: "first-token",
};

test("fingerprints exclude single-use Turnstile tokens", async () => {
  const first = canonicalPayload("contact", payload, "privacy-v1");
  const second = canonicalPayload(
    "contact",
    { ...payload, turnstileToken: "retry-token" },
    "privacy-v1",
  );
  assert.equal(first, second);
  assert.ok(!first.includes("first-token"));
});

test("fingerprint candidates retain old and active key versions", async () => {
  const keyring = { activeVersion: 2, keys: new Map([[1, "a".repeat(32)], [2, "b".repeat(32)]]) };
  const candidates = await fingerprintCandidates(keyring, "contact", payload, "privacy-v1");
  assert.deepEqual(Object.keys(candidates).sort(), ["1:1", "1:2"]);
  assert.notEqual(candidates["1:1"], candidates["1:2"]);
  assert.equal(
    candidates["1:2"],
    await hmacHex("b".repeat(32), canonicalPayload("contact", payload, "privacy-v1")),
  );
});

test("rate-limit hashes are workflow-specific and versioned", async () => {
  const keyring = { activeVersion: 1, keys: new Map([[1, "c".repeat(32)]]) };
  const contact = await rateHashCandidates(keyring, "contact", "CASEY@example.com");
  const tender = await rateHashCandidates(keyring, "tender", "casey@example.com");
  assert.equal(Object.keys(contact).length, 1);
  assert.notEqual(contact["1"], tender["1"]);
  assert.equal(
    contact["1"],
    await rateHashCandidates(keyring, "contact", "casey@example.com").then((value) => value["1"]),
  );
});
