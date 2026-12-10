import { callPrivilegedRpc } from "../_shared/rpc.ts";
import {
  retryDecision,
  sendDecision,
  sendResendNotification,
  type NotificationPayload,
} from "../_shared/notifications.ts";

type ClaimedNotification = NotificationPayload & { lease_token: string };

type RpcRow = { completed: boolean };

function constantTimeEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const a = encoder.encode(left);
  const b = encoder.encode(right);
  let difference = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let index = 0; index < length; index += 1) {
    difference |= (a[index] ?? 0) ^ (b[index] ?? 0);
  }
  return difference === 0;
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new Error(`Missing server configuration: ${name}`);
  return value;
}

async function updateOutbox(
  notification: ClaimedNotification,
  outcome: "sent" | "retry" | "failed",
  options: {
    resendEmailId?: string;
    errorCode?: string;
    nextAttemptAt?: string;
  } = {},
): Promise<void> {
  const result = await callPrivilegedRpc<RpcRow[]>("complete_email_notification", {
    p_outbox_id: notification.outbox_id,
    p_lease_token: notification.lease_token,
    p_outcome: outcome,
    p_resend_email_id: options.resendEmailId ?? null,
    p_error_code: options.errorCode ?? null,
    p_next_attempt_at: options.nextAttemptAt ?? null,
  });
  if (!Array.isArray(result) || result.length !== 1 || result[0].completed !== true) {
    throw new Error("Notification lease is no longer current");
  }
}

async function processNotification(
  notification: ClaimedNotification,
  resendKey: string,
  recipient: string,
  sender: string,
): Promise<"sent" | "retry" | "failed"> {
  const canSend = sendDecision(
    notification.attempt_count,
    notification.created_at,
    Date.now(),
  );
  if (canSend.outcome === "failed") {
    await updateOutbox(notification, "failed", {
      errorCode: canSend.code,
    });
    return "failed";
  }

  const result = await sendResendNotification(
    notification,
    resendKey,
    recipient,
    sender,
  );
  if (result.kind === "sent") {
    await updateOutbox(notification, "sent", { resendEmailId: result.id });
    return "sent";
  }
  if (result.kind === "failed") {
    await updateOutbox(notification, "failed", { errorCode: result.code });
    return "failed";
  }

  const nextAttempt = retryDecision(
    notification.attempt_count,
    notification.created_at,
    Date.now(),
  );
  if (nextAttempt.outcome === "failed") {
    await updateOutbox(notification, "failed", { errorCode: nextAttempt.code });
    return "failed";
  }
  await updateOutbox(notification, "retry", {
    errorCode: result.code,
    nextAttemptAt: nextAttempt.nextAttemptAt,
  });
  return "retry";
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return new Response(null, { status: 405, headers: { "cache-control": "no-store" } });
  }

  const expectedSecret = requiredEnv("INTERNAL_WORKER_SECRET");
  const providedSecret = request.headers.get("x-internal-worker-secret") ?? "";
  if (expectedSecret.length < 32 || !constantTimeEqual(expectedSecret, providedSecret)) {
    return new Response(null, { status: 401, headers: { "cache-control": "no-store" } });
  }

  try {
    const resendKey = requiredEnv("RESEND_API_KEY");
    const recipient = requiredEnv("GTS_ENQUIRY_TO");
    const sender = requiredEnv("GTS_FROM_EMAIL");
    const claimed = await callPrivilegedRpc<ClaimedNotification[]>(
      "claim_email_notifications",
      { p_batch_size: 10 },
    );
    if (!Array.isArray(claimed)) throw new Error("Invalid notification batch");

    const counts = { sent: 0, retry: 0, failed: 0 };
    for (const notification of claimed) {
      try {
        counts[await processNotification(notification, resendKey, recipient, sender)] += 1;
      } catch {
        console.error("Notification processing failed", {
          outboxId: notification.outbox_id,
        });
      }
    }
    return Response.json({ ok: true, claimed: claimed.length, ...counts }, {
      headers: { "cache-control": "no-store" },
    });
  } catch {
    console.error("Notification worker could not claim or process its batch");
    return Response.json({ ok: false, error: "TEMPORARILY_UNAVAILABLE" }, {
      status: 503,
      headers: { "cache-control": "no-store" },
    });
  }
});
