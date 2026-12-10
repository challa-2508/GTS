export type NotificationPayload = {
  outbox_id: string;
  enquiry_type: "contact" | "tender";
  resend_idempotency_key: string;
  attempt_count: number;
  created_at: string;
  enquiry_data: Record<string, unknown>;
};

export type NotificationMessage = {
  from: string;
  to: string[];
  reply_to: string;
  subject: string;
  text: string;
  html: string;
};

export type SendResult =
  | { kind: "sent"; id: string }
  | { kind: "retry"; code: string }
  | { kind: "failed"; code: string };

export function escapeHtml(value: unknown): string {
  return String(value ?? "").replace(/[&<>"']/g, (character) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  })[character]!);
}

export function buildNotificationMessage(
  notification: NotificationPayload,
  recipient: string,
  sender: string,
): NotificationMessage {
  const data = notification.enquiry_data;
  const fields: Array<[string, unknown]> = notification.enquiry_type === "contact"
    ? [
      ["Company", data.company],
      ["Project", data.project],
      ["Contact", data.contactName],
      ["Email", data.email],
      ["Requirement", data.requirement],
      ["Quantity / scope", data.quantityScope],
      ["Delivery location", data.deliveryLocation],
      ["Required date", data.requiredDate],
    ]
    : [
      ["Company", data.company],
      ["Project", data.project],
      ["Tender reference", data.reference],
      ["Contact", data.contactName],
      ["Email", data.email],
      ["Telephone", data.telephone],
      ["Requirement", data.requirementTitle],
      ["Scope", data.requirement],
      ["Category", data.category],
      ["Estimated quantity", data.estimatedQuantity],
      ["Unit", data.unit],
      ["Delivery location", data.deliveryLocation],
      ["Required delivery date", data.requiredDeliveryDate],
      ["Tender closing date", data.tenderClosingDate],
    ];
  const subject = notification.enquiry_type === "contact"
    ? "New GTS sourcing enquiry"
    : "New GTS tender enquiry";
  const plainText = [
    `${subject} (reference ${notification.outbox_id})`,
    "",
    ...fields.map(([label, value]) => `${label}: ${value || "Not provided"}`),
  ].join("\n");
  const html = [
    `<h1>${escapeHtml(subject)}</h1>`,
    `<p>Reference: ${escapeHtml(notification.outbox_id)}</p>`,
    "<dl>",
    ...fields.map(([label, value]) =>
      `<dt><strong>${escapeHtml(label)}</strong></dt><dd>${escapeHtml(value || "Not provided")}</dd>`
    ),
    "</dl>",
  ].join("");

  return {
    from: sender,
    to: [recipient],
    reply_to: String(data.email),
    subject,
    text: plainText,
    html,
  };
}

export async function sendResendNotification(
  notification: NotificationPayload,
  apiKey: string,
  recipient: string,
  sender: string,
  fetcher: typeof fetch = fetch,
): Promise<SendResult> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8000);
  try {
    const response = await fetcher("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        authorization: `Bearer ${apiKey}`,
        "content-type": "application/json",
        "idempotency-key": notification.resend_idempotency_key,
      },
      body: JSON.stringify(buildNotificationMessage(notification, recipient, sender)),
      signal: controller.signal,
    });
    if (response.ok) {
      const body = await response.json() as { id?: unknown };
      return typeof body.id === "string"
        ? { kind: "sent", id: body.id }
        : { kind: "retry", code: "RESEND_INVALID_RESPONSE" };
    }
    return response.status === 429 || response.status >= 500
      ? { kind: "retry", code: response.status === 429 ? "RESEND_RATE_LIMIT" : "RESEND_SERVER_ERROR" }
      : { kind: "failed", code: "RESEND_REJECTED" };
  } catch {
    return { kind: "retry", code: "RESEND_NETWORK_ERROR" };
  } finally {
    clearTimeout(timeout);
  }
}

export function retryDecision(
  attemptCount: number,
  createdAt: string,
  now: number,
): { outcome: "retry"; nextAttemptAt: string } | { outcome: "failed"; code: string } {
  const idempotencyCutoff = Date.parse(createdAt) + 20 * 60 * 60 * 1000;
  if (now >= idempotencyCutoff) {
    return { outcome: "failed", code: "IDEMPOTENCY_WINDOW_CUTOFF" };
  }
  if (attemptCount >= 8) return { outcome: "failed", code: "RETRY_LIMIT" };

  const delay = Math.min(60_000 * (2 ** (attemptCount - 1)), 60 * 60 * 1000);
  const nextAttempt = now + delay;
  if (nextAttempt >= idempotencyCutoff) {
    return { outcome: "failed", code: "IDEMPOTENCY_WINDOW_CUTOFF" };
  }
  return { outcome: "retry", nextAttemptAt: new Date(nextAttempt).toISOString() };
}

export function sendDecision(
  attemptCount: number,
  createdAt: string,
  now: number,
): { outcome: "send" } | { outcome: "failed"; code: string } {
  if (now >= Date.parse(createdAt) + 20 * 60 * 60 * 1000) {
    return { outcome: "failed", code: "IDEMPOTENCY_WINDOW_CUTOFF" };
  }
  if (attemptCount > 8) return { outcome: "failed", code: "RETRY_LIMIT" };
  return { outcome: "send" };
}
