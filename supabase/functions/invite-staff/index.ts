import { allowedOrigins, requiredEnv } from "../_shared/env.ts";
import { HttpError } from "../_shared/errors.ts";
import {
  corsHeaders,
  errorResponse,
  jsonResponse,
  readJsonBody,
  validateRequestOrigin,
} from "../_shared/http.ts";
import {
  parseStaffInviteEmail,
  validateStaffInviteRedirect,
} from "../_shared/staff-invitations.mjs";

type StaffInviteDependencies = {
  getAllowedOrigins?: typeof allowedOrigins;
  getRequiredEnv?: typeof requiredEnv;
  fetchImpl?: typeof fetch;
};

function getBearerToken(request: Request): string {
  const authorization = request.headers.get("authorization") ?? "";
  const match = /^Bearer ([^\s]+)$/i.exec(authorization);
  if (!match) {
    throw new HttpError(401, "AUTHENTICATION_REQUIRED", "Sign in as an Admin to invite Staff.");
  }
  return match[1];
}

async function fetchWithTimeout(
  fetchImpl: typeof fetch,
  input: string,
  init: RequestInit,
): Promise<Response> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 8000);
  try {
    return await fetchImpl(input, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timeout);
  }
}

async function postUserRpc(
  fetchImpl: typeof fetch,
  projectUrl: string,
  anonKey: string,
  accessToken: string,
  name: string,
  body: Record<string, unknown>,
): Promise<Response> {
  return await fetchWithTimeout(
    fetchImpl,
    `${projectUrl}/rest/v1/rpc/${encodeURIComponent(name)}`,
    {
      method: "POST",
      headers: {
        apikey: anonKey,
        authorization: `Bearer ${accessToken}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(body),
    },
  );
}

async function inviteAuthUser(
  fetchImpl: typeof fetch,
  projectUrl: string,
  serviceKey: string,
  redirectUrl: string,
  email: string,
): Promise<Response> {
  const endpoint = new URL("/auth/v1/invite", projectUrl);
  endpoint.searchParams.set("redirect_to", redirectUrl);
  return await fetchWithTimeout(fetchImpl, endpoint.href, {
    method: "POST",
    headers: {
      apikey: serviceKey,
      authorization: `Bearer ${serviceKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({ email }),
  });
}

async function deleteAuthUser(
  fetchImpl: typeof fetch,
  projectUrl: string,
  serviceKey: string,
  userId: string,
): Promise<Response> {
  return await fetchWithTimeout(
    fetchImpl,
    `${projectUrl}/auth/v1/admin/users/${encodeURIComponent(userId)}`,
    {
      method: "DELETE",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
      },
    },
  );
}

export function createStaffInviteHandler(
  dependencies: StaffInviteDependencies = {},
): (request: Request) => Promise<Response> {
  const getAllowedOrigins = dependencies.getAllowedOrigins ?? allowedOrigins;
  const getRequiredEnv = dependencies.getRequiredEnv ?? requiredEnv;
  const fetchImpl = dependencies.fetchImpl ?? fetch;

  return async (request: Request): Promise<Response> => {
    let origin = "";
    let operation = "configuration";
    try {
      const origins = getAllowedOrigins();
      origin = validateRequestOrigin(request, origins);
      if (request.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: corsHeaders(origin) });
      }
      if (request.method !== "POST") {
        throw new HttpError(405, "METHOD_NOT_ALLOWED", "Use POST to invite Staff.");
      }

      const projectUrl = getRequiredEnv("SUPABASE_URL").replace(/\/+$/, "");
      const anonKey = getRequiredEnv("SUPABASE_ANON_KEY");
      const serviceKey = getRequiredEnv("SUPABASE_SERVICE_ROLE_KEY");
      const redirectUrl = validateStaffInviteRedirect(
        getRequiredEnv("GTS_STAFF_INVITE_REDIRECT_URL"),
        origins,
      );
      const accessToken = getBearerToken(request);

      const body = await readJsonBody(request);
      let email: string;
      try {
        email = parseStaffInviteEmail(body);
      } catch {
        throw new HttpError(400, "INVALID_INVITATION", "Enter a valid email address.");
      }

      operation = "admin_authorization";
      const authorization = await postUserRpc(
        fetchImpl,
        projectUrl,
        anonKey,
        accessToken,
        "gts_is_admin_mfa",
        {},
      );
      if (!authorization.ok) {
        console.error("Staff invitation authorization check failed", {
          status: authorization.status,
        });
        if (authorization.status === 401 || authorization.status === 403) {
          throw new HttpError(403, "ADMIN_MFA_REQUIRED", "Active Admin access with MFA is required.");
        }
        throw new Error("Staff invitation authorization could not be verified.");
      }
      if (await authorization.json() !== true) {
        throw new HttpError(403, "ADMIN_MFA_REQUIRED", "Active Admin access with MFA is required.");
      }

      operation = "auth_invitation";
      const invitation = await inviteAuthUser(
        fetchImpl,
        projectUrl,
        serviceKey,
        redirectUrl,
        email,
      );
      if (!invitation.ok) {
        console.error("Staff Auth invitation failed", { status: invitation.status });
        if (invitation.status === 422 || invitation.status === 409) {
          throw new HttpError(409, "INVITATION_NOT_CREATED", "The invitation could not be created. Check whether this email already has an account.");
        }
        throw new Error("Staff Auth invitation failed.");
      }

      let invitedUser: unknown;
      try {
        invitedUser = await invitation.json();
      } catch {
        throw new HttpError(
          503,
          "INVITATION_NEEDS_ADMIN_REVIEW",
          "The invitation may have been sent, but account setup could not be verified. Contact the GTS administrator before retrying.",
        );
      }
      const userId = typeof invitedUser === "object" && invitedUser !== null
        && "id" in invitedUser && typeof invitedUser.id === "string"
        ? invitedUser.id
        : "";
      if (!userId) {
        console.error("Staff Auth invitation response was incomplete");
        throw new Error("Staff Auth invitation response was incomplete.");
      }

      operation = "staff_profile_creation";
      const profile = await postUserRpc(
        fetchImpl,
        projectUrl,
        anonKey,
        accessToken,
        "manage_gts_staff_profile",
        { p_user_id: userId, p_role: "staff", p_is_active: true },
      );
      if (!profile.ok) {
        console.error("Staff profile creation failed", { status: profile.status });
        operation = "invitation_cleanup";
        const cleanup = await deleteAuthUser(fetchImpl, projectUrl, serviceKey, userId);
        if (!cleanup.ok) {
          console.error("Orphaned Staff invitation cleanup failed", {
            status: cleanup.status,
          });
          throw new HttpError(
            503,
            "INVITATION_NEEDS_ADMIN_REVIEW",
            "The invitation was sent but access setup did not finish. Contact the GTS administrator before retrying.",
          );
        }
        throw new HttpError(
          503,
          "INVITATION_NOT_COMPLETED",
          "The invitation could not be completed and the pending account was removed. Please retry or contact the GTS administrator.",
        );
      }

      return jsonResponse(200, { ok: true }, origin);
    } catch (error) {
      if (!(error instanceof HttpError)) {
        console.error("Staff invitation request failed", {
          operation,
          errorType: error instanceof Error ? error.name : "non-Error",
        });
      }
      if (!origin) {
        return new Response(null, {
          status: 403,
          headers: { "cache-control": "no-store" },
        });
      }
      const responseError = error instanceof HttpError
        ? error
        : new HttpError(
          503,
          "STAFF_INVITATION_UNAVAILABLE",
          operation === "staff_profile_creation"
            || operation === "invitation_cleanup"
            || operation === "auth_invitation"
            ? "The invitation may have been sent, but account setup could not be confirmed. Contact the GTS administrator before retrying."
            : "The Staff invitation could not be completed. Contact the GTS administrator.",
        );
      return errorResponse(responseError, origin);
    }
  }
}

if (import.meta.main) {
  Deno.serve(createStaffInviteHandler());
}
