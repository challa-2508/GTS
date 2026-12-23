const menuToggle = document.querySelector(".menu-toggle");
const siteNav = document.querySelector(".site-nav");

const setMenuOpen = (isOpen) => {
  menuToggle.setAttribute("aria-expanded", String(isOpen));
  menuToggle.setAttribute("aria-label", isOpen ? "Close navigation" : "Open navigation");
  siteNav.classList.toggle("is-open", isOpen);
};

menuToggle.addEventListener("click", () => {
  const isOpen = menuToggle.getAttribute("aria-expanded") === "true";
  setMenuOpen(!isOpen);
});

siteNav.addEventListener("click", (event) => {
  if (event.target.closest("a")) {
    setMenuOpen(false);
  }
});

document.addEventListener("click", (event) => {
  if (menuToggle.getAttribute("aria-expanded") === "true"
    && !siteNav.contains(event.target)
    && !menuToggle.contains(event.target)) {
    setMenuOpen(false);
  }
});

document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && menuToggle.getAttribute("aria-expanded") === "true") {
    setMenuOpen(false);
    menuToggle.focus();
  }
});

document.querySelector("#year").textContent = new Date().getFullYear();

const revealTargets = document.querySelectorAll([
  ".hero-copy",
  ".hero-art",
  ".intro-grid > *",
  ".section-heading",
  ".help-card",
  ".category-card",
  ".sourcing-heading",
  ".sourcing-step",
  ".support-copy",
  ".support-grid > *",
  ".example-brief",
  ".home-tender-grid > *",
  ".contact-content",
  ".tender-heading",
  ".forms-grid > *",
  ".readiness-grid > *",
  ".standalone-form",
  ".page-hero .eyebrow",
  ".page-hero h1",
  ".page-hero .page-lead",
  ".page-hero .page-actions",
  ".page-hero .tender-document-types",
  ".contact-hero-visual",
  ".page-section-heading",
  ".content-columns > *",
  ".page-band-grid > *",
  ".principle-card",
  ".page-cta",
  ".about-hero-inner > *",
  ".about-concept-copy > *",
  ".about-concept-visual",
  ".about-section-heading",
  ".about-principle-grid article",
  ".about-difference-grid > *",
  ".about-role-content > *"
].join(", "));

if (!window.matchMedia("(prefers-reduced-motion: reduce)").matches
  && "IntersectionObserver" in window
  && revealTargets.length) {
  document.documentElement.classList.add("motion-enabled");
  const revealObserver = new IntersectionObserver((entries, observer) => {
    entries.forEach((entry) => {
      if (entry.isIntersecting) {
        entry.target.classList.add("is-visible");
        observer.unobserve(entry.target);
      }
    });
  }, { threshold: 0.08, rootMargin: "0px 0px -8% 0px" });

  revealTargets.forEach((element) => {
    element.classList.add("motion-reveal");
    revealObserver.observe(element);
  });
}

const sourcingCountUps = document.querySelectorAll(".sourcing-count-up[data-count-to]");
if (!window.matchMedia("(prefers-reduced-motion: reduce)").matches
  && "IntersectionObserver" in window
  && sourcingCountUps.length) {
  const countObserver = new IntersectionObserver((entries, observer) => {
    entries.forEach((entry) => {
      if (!entry.isIntersecting) return;

      const count = entry.target;
      const target = Number(count.dataset.countTo);
      if (!Number.isInteger(target) || target < 0) {
        observer.unobserve(count);
        return;
      }

      const duration = 1200;
      const startedAt = performance.now();
      const updateCount = (now) => {
        const progress = Math.min((now - startedAt) / duration, 1);
        const easedProgress = 1 - (1 - progress) ** 3;
        count.textContent = String(Math.round(target * easedProgress));

        if (progress < 1) {
          requestAnimationFrame(updateCount);
        } else {
          count.textContent = String(target);
        }
      };

      requestAnimationFrame(updateCount);
      observer.unobserve(count);
    });
  }, { threshold: 0.6 });

  sourcingCountUps.forEach((count) => countObserver.observe(count));
}

document.querySelectorAll('.tenders-page input[type="file"][name="documents"]').forEach((input) => {
  const fileStatus = input.closest(".tender-file-field").querySelector(".selected-files");

  input.addEventListener("change", () => {
    const fileNames = [...input.files].map((file) => file.name);
    fileStatus.textContent = fileNames.length ? fileNames.join(", ") : "No files selected";
  });
});

document.querySelectorAll('.requirement-form input[type="file"][name="documents"]').forEach((input) => {
  const fileStatus = input.closest(".file-field").querySelector(".selected-files");

  input.addEventListener("change", () => {
    const fileNames = [...input.files].map((file) => file.name);
    fileStatus.textContent = fileNames.length ? fileNames.join(", ") : "No files selected";
  });
});

const pendingSubmissionKeys = new WeakMap();
const turnstileWidgets = new WeakMap();

function getBackendConfig() {
  const config = window.GTS_BACKEND_CONFIG;
  if (!config || typeof config !== "object") return null;

  const supabaseUrl = typeof config.supabaseUrl === "string"
    ? config.supabaseUrl.trim().replace(/\/+$/, "")
    : "";
  const publishableKey = typeof config.publishableKey === "string"
    ? config.publishableKey.trim()
    : "";
  const turnstileSiteKey = typeof config.turnstileSiteKey === "string"
    ? config.turnstileSiteKey.trim()
    : "";
  if (!supabaseUrl || !publishableKey || !turnstileSiteKey) return null;

  try {
    const url = new URL(supabaseUrl);
    const localHttp = url.protocol === "http:"
      && ["localhost", "127.0.0.1"].includes(url.hostname);
    if ((url.protocol !== "https:" && !localHttp)
      || url.pathname !== "/" || url.search || url.hash || url.username || url.password) {
      return null;
    }
  } catch {
    return null;
  }

  return { supabaseUrl, publishableKey, turnstileSiteKey };
}

function optionalFormValue(values, name) {
  const value = values.get(name);
  return typeof value === "string" && value.trim() ? value : undefined;
}

function getSubmissionDetails(form) {
  const values = new FormData(form);
  const details = {
    company: values.get("company"),
    project: optionalFormValue(values, "project"),
    contactName: values.get("contact"),
    email: values.get("email"),
    privacyAcknowledged: form.querySelector('[name="privacy-acknowledgement"]').checked,
  };

  if (form.id === "tender-form") {
    return {
      ...details,
      reference: optionalFormValue(values, "reference"),
      telephone: optionalFormValue(values, "telephone"),
      requirementTitle: values.get("requirement-title"),
      requirement: values.get("requirement"),
      category: optionalFormValue(values, "category"),
      estimatedQuantity: Number(values.get("quantity")),
      unit: optionalFormValue(values, "unit"),
      deliveryLocation: values.get("location"),
      requiredDeliveryDate: values.get("required-date"),
      tenderClosingDate: values.get("closing-date"),
    };
  }

  return {
    ...details,
    requirement: values.get("requirement"),
    quantityScope: optionalFormValue(values, "quantity"),
    deliveryLocation: optionalFormValue(values, "location"),
    requiredDate: optionalFormValue(values, "required-date"),
  };
}

function getIdempotencyKey(form, details) {
  const fingerprint = JSON.stringify(details);
  const previous = pendingSubmissionKeys.get(form);
  if (previous && previous.fingerprint === fingerprint) return previous.key;

  if (!window.crypto || typeof window.crypto.randomUUID !== "function") {
    throw new Error("Secure request identifiers are unavailable.");
  }
  const key = window.crypto.randomUUID();
  pendingSubmissionKeys.set(form, { fingerprint, key });
  return key;
}

function getTurnstileToken(form, config, action) {
  return new Promise((resolve, reject) => {
    if (!window.turnstile) {
      reject(new Error("Spam protection is still loading. Please try again."));
      return;
    }

    let widget = turnstileWidgets.get(form);
    if (!widget) {
      const container = document.createElement("div");
      container.setAttribute("aria-hidden", "true");
      form.append(container);
      widget = { id: null, resolve: null, reject: null };
      widget.id = window.turnstile.render(container, {
        sitekey: config.turnstileSiteKey,
        action,
        size: "invisible",
        execution: "execute",
        callback: (token) => {
          if (widget.resolve) widget.resolve(token);
          widget.resolve = null;
          widget.reject = null;
        },
        "error-callback": () => {
          if (widget.reject) widget.reject(new Error("Spam protection could not be verified."));
          widget.resolve = null;
          widget.reject = null;
        },
        "expired-callback": () => {
          if (widget.reject) widget.reject(new Error("Spam protection expired. Please try again."));
          widget.resolve = null;
          widget.reject = null;
        },
      });
      turnstileWidgets.set(form, widget);
    }

    widget.resolve = resolve;
    widget.reject = reject;
    try {
      window.turnstile.execute(widget.id);
    } catch {
      widget.resolve = null;
      widget.reject = null;
      reject(new Error("Spam protection could not be started."));
    }
  });
}

document.querySelectorAll(".enquiry-form").forEach((form) => {
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const values = new FormData(form);
    const status = form.querySelector(".form-status");
    const submitButton = form.querySelector('[type="submit"]');
    const fileInput = form.querySelector('input[type="file"][name="documents"]');
    if (fileInput && fileInput.files.length) {
      status.textContent = "Document uploads are not available. Remove selected files before submitting your enquiry.";
      return;
    }

    const config = getBackendConfig();
    if (!config) {
      status.textContent = "The enquiry service is not configured. Your information has not been sent.";
      return;
    }

    submitButton.disabled = true;
    status.textContent = "Submitting your enquiry securely…";
    let receivedReference = null;
    try {
      const details = getSubmissionDetails(form);
      const key = getIdempotencyKey(form, details);
      const action = form.id === "tender-form" ? "tender-enquiry" : "contact-enquiry";
      const turnstileToken = await getTurnstileToken(form, config, action);
      const response = await fetch(
        `${config.supabaseUrl}/functions/v1/${action}`,
        {
          method: "POST",
          headers: {
            apikey: config.publishableKey,
            "content-type": "application/json",
            "idempotency-key": key,
          },
          body: JSON.stringify({ ...details, turnstileToken }),
          cache: "no-store",
        },
      );
      let result = null;
      try {
        result = await response.json();
      } catch {
        result = null;
      }

      if (response.status === 202 && result?.ok === true && typeof result.reference === "string") {
        receivedReference = result.reference;
        status.textContent = `Your enquiry has been received. Reference: ${receivedReference}`;
        return;
      }

      if (response.status === 409) {
        pendingSubmissionKeys.delete(form);
        status.textContent = "The details changed after a previous attempt. Please submit again to retry with a new request.";
      } else if (response.status === 429) {
        status.textContent = "There have been too many submissions. Please wait a little before trying again.";
      } else if ([400, 403, 503].includes(response.status)
        && typeof result?.error?.message === "string") {
        status.textContent = result.error.message;
      } else {
        status.textContent = "We could not confirm your submission. Please try again; repeating the same request is safe.";
      }
    } catch (error) {
      status.textContent = error instanceof Error
        ? error.message
        : "We could not confirm your submission. Please try again.";
    } finally {
      const widget = turnstileWidgets.get(form);
      if (widget && window.turnstile) {
        try {
          window.turnstile.reset(widget.id);
        } catch {
          turnstileWidgets.delete(form);
          status.textContent = receivedReference
            ? `Your enquiry has been received. Reference: ${receivedReference}. Spam protection will restart before another submission.`
            : "Spam protection needs to restart. Please try again.";
        }
      }
      submitButton.disabled = false;
    }
  });
});

// ── GTS Visual Excellence – Enhanced Interactions ──────────────────────

// Header scroll effect
(function () {
  const header = document.querySelector('.site-header');
  if (!header) return;
  const onScroll = () => {
    header.classList.toggle('scrolled', window.scrollY > 48);
  };
  window.addEventListener('scroll', onScroll, { passive: true });
  onScroll();
})();

// Enhanced scroll-reveal (js-reveal, js-reveal-left, js-reveal-right, js-stagger)
(function () {
  if (!('IntersectionObserver' in window)) return;
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

  const revealClasses = ['.js-reveal', '.js-reveal-left', '.js-reveal-right', '.js-stagger'];
  const targets = document.querySelectorAll(revealClasses.join(', '));
  if (!targets.length) return;

  const observer = new IntersectionObserver((entries, obs) => {
    entries.forEach(entry => {
      if (entry.isIntersecting) {
        entry.target.classList.add('is-visible');
        obs.unobserve(entry.target);
      }
    });
  }, { threshold: 0.08, rootMargin: '0px 0px -6% 0px' });

  targets.forEach(el => observer.observe(el));
})();
