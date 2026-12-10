import assert from "node:assert/strict";
import test from "node:test";
import {
  buildNotificationMessage,
  retryDecision,
  sendDecision,
  sendResendNotification,
} from "./notifications.ts";

const notification = {
  outbox_id: "a1b2c3",
  enquiry_type: "contact",
  resend_idempotency_key: "gts/contact/a1b2c3",
  attempt_count: 1,
  created_at: "2026-12-01T00:00:00.000Z",
  enquiry_data: {
    company: "<script>alert(1)</script>",
    email: "client@example.com",
    requirement: "Source timber.",
  },
};

test("notification email uses a fixed recipient and escapes submitted HTML", () => {
  const message = buildNotificationMessage(notification, "gts@example.com", "GTS <noreply@gts.example>");
  assert.deepEqual(message.to, ["gts@example.com"]);
  assert.equal(message.reply_to, "client@example.com");
  assert.ok(message.html.includes("&lt;script&gt;"));
  assert.ok(!message.html.includes("<script>"));
  assert.ok(!message.html.includes(notification.resend_idempotency_key));
});

test("Resend uses a stable idempotency key and classifies transient failures", async () => {
  let received;
  const fetcher = async (_url, init) => {
    received = init;
    return new Response(JSON.stringify({ id: "email-id" }), { status: 200 });
  };
  const result = await sendResendNotification(
    notification,
    "server-only-key",
    "gts@example.com",
    "GTS <noreply@gts.example>",
    fetcher,
  );
  assert.deepEqual(result, { kind: "sent", id: "email-id" });
  assert.equal(received.headers["idempotency-key"], notification.resend_idempotency_key);

  const transient = await sendResendNotification(
    notification,
    "server-only-key",
    "gts@example.com",
    "GTS <noreply@gts.example>",
    async () => new Response(null, { status: 503 }),
  );
  assert.deepEqual(transient, { kind: "retry", code: "RESEND_SERVER_ERROR" });

  const networkFailure = await sendResendNotification(
    notification,
    "server-only-key",
    "gts@example.com",
    "GTS <noreply@gts.example>",
    async () => {
      throw new Error("offline");
    },
  );
  assert.deepEqual(networkFailure, { kind: "retry", code: "RESEND_NETWORK_ERROR" });
});

test("retry schedule stops before the provider deduplication window", () => {
  const createdAt = "2026-12-01T00:00:00.000Z";
  assert.deepEqual(sendDecision(8, createdAt, Date.parse(createdAt)), { outcome: "send" });
  assert.deepEqual(sendDecision(9, createdAt, Date.parse(createdAt)), {
    outcome: "failed",
    code: "RETRY_LIMIT",
  });
  assert.deepEqual(retryDecision(1, createdAt, Date.parse(createdAt)), {
    outcome: "retry",
    nextAttemptAt: "2026-12-01T00:01:00.000Z",
  });
  assert.deepEqual(retryDecision(8, createdAt, Date.parse(createdAt)), {
    outcome: "failed",
    code: "RETRY_LIMIT",
  });
  assert.deepEqual(retryDecision(2, createdAt, Date.parse(createdAt) + 20 * 60 * 60 * 1000), {
    outcome: "failed",
    code: "IDEMPOTENCY_WINDOW_CUTOFF",
  });
});
