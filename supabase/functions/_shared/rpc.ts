import { requiredEnv } from "./env.ts";

export type SubmissionOutcome =
  | { outcome: "created" | "duplicate"; enquiry_id: string }
  | { outcome: "conflict" | "rate_limited" | "fingerprint_key_unavailable"; enquiry_id: string | null };

export async function callPrivilegedRpc<T>(
  name: string,
  args: Record<string, unknown>,
): Promise<T> {
  const projectUrl = requiredEnv("SUPABASE_URL").replace(/\/+$/, "");
  const serviceKey = requiredEnv("SUPABASE_SERVICE_ROLE_KEY");
  const endpoint = `${projectUrl}/rest/v1/rpc/${encodeURIComponent(name)}`;
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8000);

  try {
    const response = await fetch(endpoint, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(args),
      signal: controller.signal,
    });
    if (!response.ok) {
      console.error("Enquiry database RPC failed", {
        rpc: name,
        status: response.status,
      });
      throw new Error("Enquiry database RPC failed");
    }
    return await response.json() as T;
  } finally {
    clearTimeout(timeout);
  }
}

export async function submitEnquiryRpc(
  workflow: "contact" | "tender",
  args: Record<string, unknown>,
): Promise<SubmissionOutcome> {
  const result = await callPrivilegedRpc<SubmissionOutcome[]>(
    `submit_${workflow}_enquiry`,
    args,
  );
  if (!Array.isArray(result) || result.length !== 1
    || typeof result[0].outcome !== "string") {
      console.error("Enquiry database RPC returned an invalid response", { workflow });
      throw new Error("Enquiry database RPC returned an invalid response");
  }
  return result[0];
}
