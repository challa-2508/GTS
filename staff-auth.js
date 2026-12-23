(() => {
  "use strict";

  const status = document.getElementById("auth-status");
  const panels = [...document.querySelectorAll("[data-auth-panel]")];
  const config = window.GTS_BACKEND_CONFIG;
  let authClient = null;
  let activeFactorId = "";
  let invitationMode = new URLSearchParams(window.location.hash.slice(1)).get("type") === "invite"
    || new URLSearchParams(window.location.search).get("type") === "invite";
  let recoveryMode = new URLSearchParams(window.location.hash.slice(1)).get("type") === "recovery"
    || new URLSearchParams(window.location.search).get("type") === "recovery";

  function setStatus(message, state) {
    status.textContent = message;
    status.dataset.state = state || "info";
  }

  function showPanel(panelId) {
    panels.forEach((panel) => {
      panel.hidden = panel.id !== panelId;
    });
  }

  function setFormBusy(form, busy) {
    const button = form.querySelector('button[type="submit"]');
    if (button) button.disabled = busy;
    form.setAttribute("aria-busy", String(busy));
  }

  function getErrorMessage(error) {
    return error && typeof error.message === "string"
      ? error.message
      : "The authentication service returned an unexpected error.";
  }

  function localSignOut() {
    return authClient.auth.signOut({ scope: "local" });
  }

  async function rejectStaffSession(message) {
    const { error } = await localSignOut();
    showPanel("login-panel");
    setStatus(
      error
        ? `${message} The browser session was cleared locally, but server revocation could not be confirmed.`
        : message,
      "error",
    );
  }

  function showAuthenticatedState(session, role) {
    document.getElementById("account-email").textContent = session.user.email || "Signed-in account";
    document.getElementById("account-role").textContent =
      `Access level: ${role === "admin" ? "Admin" : "Staff"}`;
    showPanel("signed-in-panel");
    setStatus(
      role === "admin"
        ? "Admin sign-in and multi-factor verification are complete."
        : "Staff sign-in is complete.",
      "success",
    );
  }

  async function verifyFactor(factorId, code, role) {
    const { error } = await authClient.auth.mfa.challengeAndVerify({ factorId, code });
    if (error) {
      setStatus("That code was not accepted. Check your authenticator app and try again.", "error");
      return;
    }

    const { data, error: assuranceError } =
      await authClient.auth.mfa.getAuthenticatorAssuranceLevel();
    if (assuranceError) {
      setStatus(`Your code was accepted, but the session level could not be confirmed: ${getErrorMessage(assuranceError)}`, "error");
      return;
    }
    if (role === "admin" && data.currentLevel !== "aal2") {
      setStatus("The session has not reached the required Admin assurance level. Sign out and contact the GTS administrator.", "error");
      return;
    }

    const { data: sessionData, error: sessionError } = await authClient.auth.getSession();
    if (sessionError || !sessionData.session) {
      setStatus(
        sessionError
          ? `The verified session could not be loaded: ${getErrorMessage(sessionError)}`
          : "The verified session is no longer active. Sign in again.",
        "error",
      );
      return;
    }
    showAuthenticatedState(sessionData.session, role);
  }

  async function beginTotpEnrollment() {
    const { data, error } = await authClient.auth.mfa.enroll({
      factorType: "totp",
      friendlyName: "GTS staff authenticator",
    });
    if (error) {
      await rejectStaffSession(
        `Admin authenticator setup could not start: ${getErrorMessage(error)}`,
      );
      return;
    }

    const qrCode = data && data.totp && data.totp.qr_code;
    const secret = data && data.totp && data.totp.secret;
    if (!data || !data.id || typeof qrCode !== "string" || typeof secret !== "string") {
      await rejectStaffSession("The authenticator setup response was incomplete. Contact the GTS administrator.");
      return;
    }

    activeFactorId = data.id;
    const qrImage = document.getElementById("totp-qr");
    if (!qrCode.startsWith("data:image/")) {
      await rejectStaffSession("The authenticator QR code could not be displayed safely. Contact the GTS administrator.");
      return;
    }
    qrImage.src = qrCode;
    qrImage.hidden = false;
    document.getElementById("totp-secret").textContent = secret;
    showPanel("mfa-enroll-panel");
    setStatus("Scan the QR code or enter its key, then verify a current code.", "info");
  }

  async function processSession(session) {
    if (!session || !session.user) {
      showPanel("login-panel");
      return;
    }

    const { data: profile, error: profileError } = await authClient
      .from("staff_profiles")
      .select("role,is_active")
      .eq("user_id", session.user.id)
      .maybeSingle();
    if (profileError) {
      await rejectStaffSession(
        `Staff access could not be verified. Confirm the staff workflow migration is deployed. Details: ${getErrorMessage(profileError)}`,
      );
      return;
    }
    if (!profile || profile.is_active !== true || !["admin", "staff"].includes(profile.role)) {
      await rejectStaffSession("This account does not have an active GTS Staff profile.");
      return;
    }

    if (invitationMode && profile.role === "staff") {
      document.getElementById("password-heading").textContent = "Set your Staff password";
      showPanel("password-panel");
      setStatus("Set a password for your invited GTS Staff account.", "info");
      return;
    }

    const { data: factorData, error: factorError } = await authClient.auth.mfa.listFactors();
    if (factorError) {
      await rejectStaffSession(`Multi-factor settings could not be loaded: ${getErrorMessage(factorError)}`);
      return;
    }

    const totpFactors = factorData && Array.isArray(factorData.totp) ? factorData.totp : [];
    const verifiedFactor = totpFactors.find((factor) => factor.status === "verified");
    const pendingFactor = totpFactors.find((factor) => factor.status === "unverified");
    const adminRequiresTotp = profile.role === "admin";

    if (adminRequiresTotp && !verifiedFactor) {
      if (pendingFactor) {
        await rejectStaffSession("An unfinished authenticator setup already exists. Contact the GTS administrator to reset it.");
        return;
      }
      await beginTotpEnrollment();
      return;
    }

    const { data: assurance, error: assuranceError } =
      await authClient.auth.mfa.getAuthenticatorAssuranceLevel();
    if (assuranceError) {
      await rejectStaffSession(`The session assurance level could not be checked: ${getErrorMessage(assuranceError)}`);
      return;
    }

    if (verifiedFactor && assurance.currentLevel !== "aal2" && assurance.nextLevel === "aal2") {
      activeFactorId = verifiedFactor.id;
      showPanel("mfa-challenge-panel");
      document.getElementById("challenge-code").focus();
      setStatus("Enter a current code from your authenticator app.", "info");
      return;
    }

    if (adminRequiresTotp && assurance.currentLevel !== "aal2") {
      await rejectStaffSession("Admin access requires a verified authenticator code. Sign in again and retry.");
      return;
    }

    showAuthenticatedState(session, profile.role);
  }

  function redirectCallbackUrl() {
    return new URL("auth-callback.html", window.location.href).href;
  }

  const loginForm = document.getElementById("login-form");
  loginForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!authClient) return;
    setFormBusy(loginForm, true);
    setStatus("Signing in…", "info");
    try {
      const email = loginForm.elements.email.value.trim();
      const password = loginForm.elements.password.value;
      const { data, error } = await authClient.auth.signInWithPassword({ email, password });
      if (error) {
        setStatus("Sign-in failed. Check your email and password, then try again.", "error");
        return;
      }
      if (!data.session) {
        setStatus("Sign-in did not create an active session. Contact the GTS administrator.", "error");
        return;
      }
      await processSession(data.session);
    } catch (error) {
      setStatus(`Sign-in could not be completed: ${getErrorMessage(error)}`, "error");
    } finally {
      setFormBusy(loginForm, false);
    }
  });

  document.getElementById("show-recovery").addEventListener("click", () => {
    showPanel("recovery-panel");
    setStatus("", "info");
    document.getElementById("recovery-email").focus();
  });

  document.getElementById("back-to-login").addEventListener("click", () => {
    showPanel("login-panel");
    setStatus("", "info");
    document.getElementById("login-email").focus();
  });

  const recoveryForm = document.getElementById("recovery-form");
  recoveryForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!authClient) return;
    setFormBusy(recoveryForm, true);
    setStatus("Requesting recovery email…", "info");
    try {
      const email = recoveryForm.elements.email.value.trim();
      const { error } = await authClient.auth.resetPasswordForEmail(email, {
        redirectTo: redirectCallbackUrl(),
      });
      if (error) {
        setStatus(`The recovery request could not be sent: ${getErrorMessage(error)}`, "error");
        return;
      }
      setStatus("If the email belongs to a GTS staff account, recovery instructions will be sent.", "success");
    } catch (error) {
      setStatus(`The recovery request could not be sent: ${getErrorMessage(error)}`, "error");
    } finally {
      setFormBusy(recoveryForm, false);
    }
  });

  const passwordForm = document.getElementById("password-form");
  passwordForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!authClient) return;
    setFormBusy(passwordForm, true);
    try {
      const password = passwordForm.elements.password.value;
      const confirmation = passwordForm.elements.confirmPassword.value;
      if (password.length < 12) {
        setStatus("Choose a password with at least 12 characters.", "error");
        return;
      }
      if (password !== confirmation) {
        setStatus("The password entries do not match.", "error");
        return;
      }

      const { error } = await authClient.auth.updateUser({ password });
      if (error) {
        setStatus(`The password could not be updated: ${getErrorMessage(error)}`, "error");
        return;
      }
      invitationMode = false;
      recoveryMode = false;
      window.history.replaceState(null, "", window.location.pathname);
      const { error: signOutError } = await localSignOut();
      showPanel("login-panel");
      setStatus(
        signOutError
          ? "Password updated. This browser session was cleared locally, but server revocation could not be confirmed."
          : "Password updated. Sign in with your new password.",
        signOutError ? "error" : "success",
      );
      passwordForm.reset();
    } catch (error) {
      setStatus(`The password could not be updated: ${getErrorMessage(error)}`, "error");
    } finally {
      setFormBusy(passwordForm, false);
    }
  });

  const enrollmentForm = document.getElementById("enroll-form");
  enrollmentForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!authClient || !activeFactorId) return;
    setFormBusy(enrollmentForm, true);
    try {
      const code = enrollmentForm.elements.code.value.trim();
      await verifyFactor(activeFactorId, code, "admin");
    } catch (error) {
      setStatus(`Authenticator verification could not be completed: ${getErrorMessage(error)}`, "error");
    } finally {
      setFormBusy(enrollmentForm, false);
    }
  });

  const challengeForm = document.getElementById("challenge-form");
  challengeForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!authClient || !activeFactorId) return;
    setFormBusy(challengeForm, true);
    try {
      const code = challengeForm.elements.code.value.trim();
      const { data: sessionData, error: sessionError } = await authClient.auth.getSession();
      if (sessionError || !sessionData.session) {
        setStatus(
          sessionError
            ? `The session could not be loaded: ${getErrorMessage(sessionError)}`
            : "Your session has expired. Sign in again.",
          "error",
        );
        return;
      }
      const { data: profile, error: profileError } = await authClient
        .from("staff_profiles")
        .select("role,is_active")
        .eq("user_id", sessionData.session.user.id)
        .maybeSingle();
      if (profileError || !profile || profile.is_active !== true
        || !["admin", "staff"].includes(profile.role)) {
        await rejectStaffSession(
          profileError
            ? `Staff access could not be checked: ${getErrorMessage(profileError)}`
            : "This account no longer has an active GTS Staff profile.",
        );
        return;
      }
      await verifyFactor(activeFactorId, code, profile.role);
    } catch (error) {
      setStatus(`Authenticator verification could not be completed: ${getErrorMessage(error)}`, "error");
    } finally {
      setFormBusy(challengeForm, false);
    }
  });

  async function signOutAndReturn(message) {
    if (!authClient) return;
    try {
      const { error } = await localSignOut();
      showPanel("login-panel");
      setStatus(
        error
          ? "The browser session was cleared locally, but server revocation could not be confirmed."
          : message,
        error ? "error" : "info",
      );
    } catch (error) {
      setStatus(`Sign-out could not be completed: ${getErrorMessage(error)}`, "error");
    }
  }

  document.getElementById("cancel-enrollment").addEventListener("click", () => {
    signOutAndReturn("Authenticator setup cancelled. Sign in again to continue.");
  });
  document.getElementById("cancel-challenge").addEventListener("click", () => {
    signOutAndReturn("Verification cancelled. Sign in again when ready.");
  });

  document.getElementById("sign-out").addEventListener("click", async () => {
    try {
      const { error } = await localSignOut();
      activeFactorId = "";
      showPanel("login-panel");
      setStatus(
        error
          ? "The browser session was cleared locally, but server revocation could not be confirmed."
          : "You have signed out.",
        error ? "error" : "success",
      );
    } catch (error) {
      setStatus(`Sign-out could not be completed: ${getErrorMessage(error)}`, "error");
    }
  });

  if (!config || typeof config.supabaseUrl !== "string" || typeof config.publishableKey !== "string") {
    setStatus("Staff sign-in is not configured. Contact the GTS administrator.", "error");
    document.querySelectorAll('.auth-form button[type="submit"]').forEach((button) => {
      button.disabled = true;
    });
    return;
  }

  try {
    const serviceUrl = new URL(config.supabaseUrl);
    const localHttp = serviceUrl.protocol === "http:"
      && ["localhost", "127.0.0.1"].includes(serviceUrl.hostname);
    if ((serviceUrl.protocol !== "https:" && !localHttp)
      || serviceUrl.pathname !== "/" || serviceUrl.search || serviceUrl.hash
      || serviceUrl.username || serviceUrl.password) {
      throw new Error("The configured Supabase URL is not an allowed HTTPS or local URL.");
    }
    if (!window.supabase || typeof window.supabase.createClient !== "function") {
      throw new Error("The Supabase JavaScript client did not load.");
    }
    authClient = window.supabase.createClient(
      serviceUrl.origin,
      config.publishableKey.trim(),
      {
        auth: {
          autoRefreshToken: true,
          persistSession: true,
          detectSessionInUrl: true,
        },
      },
    );
  } catch (error) {
    setStatus(`Staff sign-in could not start: ${getErrorMessage(error)}`, "error");
    document.querySelectorAll('.auth-form button[type="submit"]').forEach((button) => {
      button.disabled = true;
    });
    return;
  }

  authClient.auth.onAuthStateChange((event) => {
    if (event === "PASSWORD_RECOVERY") {
      recoveryMode = true;
      showPanel("password-panel");
      setStatus("Choose a new password for your account.", "info");
    } else if (event === "SIGNED_OUT") {
      activeFactorId = "";
      showPanel("login-panel");
    }
  });

  (async () => {
    try {
      const { data, error } = await authClient.auth.getSession();
      if (error) {
        setStatus(`The saved session could not be checked: ${getErrorMessage(error)}`, "error");
        return;
      }
      if (recoveryMode) {
        showPanel("password-panel");
        setStatus("Choose a new password for your account.", "info");
      } else if (data.session) {
        await processSession(data.session);
      } else {
        showPanel("login-panel");
      }
    } catch (error) {
      setStatus(`Staff sign-in could not be initialized: ${getErrorMessage(error)}`, "error");
    }
  })();
})();
