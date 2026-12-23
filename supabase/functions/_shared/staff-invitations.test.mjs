import assert from "node:assert/strict";
import test from "node:test";
import {
  parseStaffInviteEmail,
  validateStaffInviteRedirect,
} from "./staff-invitations.mjs";
import { createStaffInviteHandler } from "../invite-staff/index.ts";

const origins = ["https://groundtosuperstructure.com"];
const environment = {
  SUPABASE_URL: "https://project.supabase.co",
  SUPABASE_ANON_KEY: "public-test-key",
  SUPABASE_SERVICE_ROLE_KEY: "server-test-key",
  GTS_STAFF_INVITE_REDIRECT_URL: "https://groundtosuperstructure.com/auth-callback.html",
};

function createRequest(email = "staff@example.com") {
  return new Request("https://project.supabase.co/functions/v1/invite-staff", {
    method: "POST",
    headers: {
      origin: origins[0],
      authorization: "Bearer admin-user-token",
      "content-type": "application/json",
    },
    body: JSON.stringify({ email }),
  });
}

test("staff invitations normalize valid email addresses", () => {
  assert.equal(
    parseStaffInviteEmail({ email: "  Alex@Example.com " }),
    "alex@example.com",
  );
});

test("staff invitations reject malformed, oversized, or extended payloads", () => {
  for (const payload of [
    null,
    { email: 123 },
    { email: "not-an-email" },
    { email: `${"a".repeat(246)}@example.com` },
    { email: "staff@example.com", role: "admin" },
  ]) {
    assert.throws(() => parseStaffInviteEmail(payload), TypeError);
  }
});

test("staff invite redirect is restricted to the configured callback", () => {
  assert.equal(
    validateStaffInviteRedirect(
      "https://groundtosuperstructure.com/auth-callback.html",
      origins,
    ),
    "https://groundtosuperstructure.com/auth-callback.html",
  );

  for (const url of [
    "https://attacker.example/auth-callback.html",
    "https://groundtosuperstructure.com/other.html",
    "https://groundtosuperstructure.com/auth-callback.html?next=https://attacker.example",
    "http://groundtosuperstructure.com/auth-callback.html",
  ]) {
    assert.throws(() => validateStaffInviteRedirect(url, origins), TypeError);
  }
});

test("non-Admin requests are rejected before creating an Auth invitation", async () => {
  const calls = [];
  const handler = createStaffInviteHandler({
    getAllowedOrigins: () => origins,
    getRequiredEnv: (name) => environment[name],
    fetchImpl: async (input) => {
      calls.push(String(input));
      return new Response("false", { status: 200 });
    },
  });

  const response = await handler(createRequest());
  assert.equal(response.status, 403);
  assert.equal(calls.length, 1);
  assert.match(calls[0], /gts_is_admin_mfa$/);
});

test("Admin invitation creates a Staff profile using the caller's authenticated RPC", async () => {
  const calls = [];
  const handler = createStaffInviteHandler({
    getAllowedOrigins: () => origins,
    getRequiredEnv: (name) => environment[name],
    fetchImpl: async (input, init) => {
      const url = new URL(String(input));
      calls.push({ url, init });
      if (url.pathname.endsWith("/gts_is_admin_mfa")) {
        return new Response("true", { status: 200 });
      }
      if (url.pathname === "/auth/v1/invite") {
        return new Response(JSON.stringify({
          id: "11111111-1111-4111-8111-111111111111",
        }), { status: 200 });
      }
      return new Response(null, { status: 204 });
    },
  });

  const response = await handler(createRequest("Staff@Example.com"));
  assert.equal(response.status, 200);
  assert.equal(calls.length, 3);
  assert.equal(calls[0].init.headers.authorization, "Bearer admin-user-token");
  assert.equal(calls[1].init.headers.authorization, "Bearer server-test-key");
  assert.equal(
    calls[1].url.searchParams.get("redirect_to"),
    environment.GTS_STAFF_INVITE_REDIRECT_URL,
  );
  assert.equal(calls[2].url.pathname.endsWith("/manage_gts_staff_profile"), true);
  assert.equal(calls[2].init.headers.authorization, "Bearer admin-user-token");
  assert.deepEqual(JSON.parse(calls[2].init.body), {
    p_user_id: "11111111-1111-4111-8111-111111111111",
    p_role: "staff",
    p_is_active: true,
  });
});

test("failed Staff profile creation removes the invited Auth user", async () => {
  const calls = [];
  const handler = createStaffInviteHandler({
    getAllowedOrigins: () => origins,
    getRequiredEnv: (name) => environment[name],
    fetchImpl: async (input) => {
      const url = new URL(String(input));
      calls.push(url.pathname);
      if (url.pathname.endsWith("/gts_is_admin_mfa")) {
        return new Response("true", { status: 200 });
      }
      if (url.pathname === "/auth/v1/invite") {
        return new Response(JSON.stringify({
          id: "11111111-1111-4111-8111-111111111111",
        }), { status: 200 });
      }
      if (url.pathname.endsWith("/manage_gts_staff_profile")) {
        return new Response("profile insert failed", { status: 500 });
      }
      return new Response(null, { status: 204 });
    },
  });

  const originalError = console.error;
  console.error = () => {};
  let response;
  try {
    response = await handler(createRequest());
  } finally {
    console.error = originalError;
  }
  const result = await response.json();
  assert.equal(response.status, 503);
  assert.equal(result.error.code, "INVITATION_NOT_COMPLETED");
  assert.equal(calls.at(-1), "/auth/v1/admin/users/11111111-1111-4111-8111-111111111111");
});
