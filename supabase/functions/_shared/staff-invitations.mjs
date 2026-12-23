export function parseStaffInviteEmail(payload) {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)
    || Object.keys(payload).length !== 1 || !Object.hasOwn(payload, "email")) {
    throw new TypeError("Invalid staff invitation payload.");
  }

  if (typeof payload.email !== "string") {
    throw new TypeError("Invalid staff invitation email.");
  }

  const email = payload.email.trim().toLowerCase();
  if (email.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    throw new TypeError("Invalid staff invitation email.");
  }
  return email;
}

export function validateStaffInviteRedirect(value, allowedOrigins) {
  if (typeof value !== "string" || !Array.isArray(allowedOrigins)) {
    throw new TypeError("Invalid staff invitation redirect configuration.");
  }

  let url;
  try {
    url = new URL(value);
  } catch {
    throw new TypeError("Invalid staff invitation redirect configuration.");
  }

  const isLocalHttp = url.protocol === "http:"
    && ["localhost", "127.0.0.1"].includes(url.hostname);
  if (!allowedOrigins.includes(url.origin)
    || (url.protocol !== "https:" && !isLocalHttp)
    || url.pathname !== "/auth-callback.html"
    || url.search || url.hash || url.username || url.password) {
    throw new TypeError("Invalid staff invitation redirect configuration.");
  }

  return url.href;
}
