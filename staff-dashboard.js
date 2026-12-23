import {
  formatStaffDirectoryLabel,
  formatWorkflowLabel,
  getAllowedStatusTransitions,
} from "./staff-dashboard-logic.mjs";

(() => {
  "use strict";

  const PAGE_SIZE = 50;
  const config = window.GTS_BACKEND_CONFIG;
  const statusElement = document.getElementById("dashboard-status");
  const listElement = document.getElementById("enquiry-list");
  const state = {
    client: null,
    user: null,
    role: "",
    page: 0,
    items: [],
    selectedId: "",
    staffIds: [],
    staffDirectory: [],
    detailRequest: 0,
  };

  const byId = (id) => document.getElementById(id);

  function setStatus(message, stateName) {
    statusElement.textContent = message;
    statusElement.dataset.state = stateName || "info";
  }

  function getErrorMessage(error) {
    return error && typeof error.message === "string"
      ? error.message
      : "The service returned an unexpected error.";
  }

  async function getFunctionErrorMessage(error) {
    const response = error && error.context;
    if (response && typeof response.clone === "function") {
      try {
        const payload = await response.clone().json();
        if (payload && payload.error && typeof payload.error.message === "string") {
          return payload.error.message;
        }
      } catch {
        return getErrorMessage(error);
      }
    }
    return getErrorMessage(error);
  }

  function createElement(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  }

  function formatDate(value, includeTime) {
    if (!value) return "Not provided";
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return "Date unavailable";
    return new Intl.DateTimeFormat(undefined, includeTime
      ? { dateStyle: "medium", timeStyle: "short" }
      : { dateStyle: "medium" }).format(date);
  }

  function itemTitle(item) {
    const source = item.source || {};
    return [source.company, source.project].filter(Boolean).join(" · ") || "Enquiry";
  }

  function itemSearchText(item) {
    const source = item.source || {};
    return [
      item.source_type,
      item.status,
      source.company,
      source.project,
      source.contact_name,
      source.email,
      source.requirement_title,
      source.requirement,
      source.reference,
      source.category,
      source.delivery_location,
    ].filter(Boolean).join(" ").toLowerCase();
  }

  function setFormBusy(form, busy) {
    form.setAttribute("aria-busy", String(busy));
    const submit = form.querySelector('button[type="submit"]');
    if (submit) submit.disabled = busy;
  }

  async function fetchSourceRows(table, ids, columns) {
    if (ids.length === 0) return [];
    const { data, error } = await state.client
      .from(table)
      .select(columns)
      .in("id", ids);
    if (error) throw error;
    if (!Array.isArray(data)) throw new Error(`The ${table} response was incomplete.`);
    return data;
  }

  async function loadWorkItems(preferredId) {
    setStatus("Loading enquiries…", "info");
    const start = state.page * PAGE_SIZE;
    const { data, error } = await state.client
      .from("enquiry_work_items")
      .select("id,source_type,contact_enquiry_id,tender_enquiry_id,status,priority,assigned_staff_id,created_at,updated_at,version")
      .order("updated_at", { ascending: false })
      .order("id", { ascending: false })
      .range(start, start + PAGE_SIZE - 1);
    if (error) throw error;
    if (!Array.isArray(data)) throw new Error("The enquiry list response was incomplete.");

    const contactIds = data
      .filter((item) => item.source_type === "contact")
      .map((item) => item.contact_enquiry_id);
    const tenderIds = data
      .filter((item) => item.source_type === "tender")
      .map((item) => item.tender_enquiry_id);
    const [contacts, tenders] = await Promise.all([
      fetchSourceRows(
        "contact_enquiries",
        contactIds,
        "id,company,project,contact_name,email,requirement,quantity_scope,delivery_location,required_date,created_at",
      ),
      fetchSourceRows(
        "tender_enquiries",
        tenderIds,
        "id,company,project,reference,contact_name,email,telephone,requirement_title,requirement,category,estimated_quantity,unit,delivery_location,required_delivery_date,tender_closing_date,created_at",
      ),
    ]);

    const sourceById = new Map();
    contacts.forEach((record) => sourceById.set(`contact:${record.id}`, record));
    tenders.forEach((record) => sourceById.set(`tender:${record.id}`, record));
    state.items = data.map((item) => ({
      ...item,
      source: sourceById.get(
        `${item.source_type}:${item.source_type === "contact"
          ? item.contact_enquiry_id : item.tender_enquiry_id}`,
      ) || null,
    }));

    byId("page-label").textContent = `Page ${state.page + 1}`;
    byId("previous-page").disabled = state.page === 0;
    byId("next-page").disabled = data.length < PAGE_SIZE;
    renderList();

    const selected = state.items.find((item) => item.id === preferredId)
      || state.items[0];
    if (selected) {
      return await selectWorkItem(selected.id);
    } else {
      state.selectedId = "";
      byId("active-detail").hidden = true;
      byId("empty-detail").hidden = false;
      byId("result-count").textContent = "No enquiries on this page";
      setStatus("No enquiries are available to your account on this page.", "info");
      return true;
    }
  }

  function renderList() {
    listElement.replaceChildren();
    const search = byId("search-input").value.trim().toLowerCase();
    const statusFilter = byId("status-filter").value;
    const visibleItems = state.items.filter((item) => {
      const matchesSearch = !search || itemSearchText(item).includes(search);
      return matchesSearch && (!statusFilter || item.status === statusFilter);
    });

    byId("result-count").textContent = `${visibleItems.length} shown`;
    if (visibleItems.length === 0) {
      const empty = createElement("li", "dashboard-footnote",
        state.items.length ? "No enquiries match these filters." : "No enquiries found on this page.");
      listElement.append(empty);
      return;
    }

    visibleItems.forEach((item) => {
      const listItem = createElement("li");
      const button = createElement("button", "enquiry-card");
      button.type = "button";
      button.setAttribute("aria-pressed", String(item.id === state.selectedId));

      const topline = createElement("span", "enquiry-card-topline");
      topline.append(
        createElement("span", "enquiry-card-meta", formatWorkflowLabel(item.source_type)),
        createElement("span", "status-badge", formatWorkflowLabel(item.status)),
      );
      button.append(
        topline,
        createElement("span", "enquiry-card-title", itemTitle(item)),
        createElement("span", "enquiry-card-meta",
          `${item.source && item.source.contact_name ? `${item.source.contact_name} · ` : ""}Updated ${formatDate(item.updated_at, true)}`),
      );
      button.addEventListener("click", () => selectWorkItem(item.id));
      listItem.append(button);
      listElement.append(listItem);
    });
  }

  function appendField(label, value) {
    if (value === null || value === undefined || value === "") return;
    byId("enquiry-fields").append(
      createElement("dt", "", label),
      createElement("dd", "", String(value)),
    );
  }

  function renderSource(sourceType, source) {
    const fields = byId("enquiry-fields");
    fields.replaceChildren();
    if (!source) {
      appendField("Enquiry details", "The source record is unavailable to this account.");
      return;
    }

    appendField("Company", source.company);
    appendField("Project", source.project);
    appendField("Contact", source.contact_name);
    appendField("Email", source.email);
    if (sourceType === "contact") {
      appendField("Requirement", source.requirement);
      appendField("Quantity / scope", source.quantity_scope);
      appendField("Delivery location", source.delivery_location);
      appendField("Required date", source.required_date && formatDate(source.required_date, false));
    } else {
      appendField("Tender reference", source.reference);
      appendField("Telephone", source.telephone);
      appendField("Requirement title", source.requirement_title);
      appendField("Requirement", source.requirement);
      appendField("Category", source.category);
      appendField("Estimated quantity", [source.estimated_quantity, source.unit].filter(Boolean).join(" "));
      appendField("Delivery location", source.delivery_location);
      appendField("Required delivery", source.required_delivery_date && formatDate(source.required_delivery_date, false));
      appendField("Tender closes", source.tender_closing_date && formatDate(source.tender_closing_date, false));
    }
    appendField("Received", formatDate(source.created_at, true));
  }

  async function loadActivity(workItemId) {
    const [notesResult, eventsResult, followUpsResult] = await Promise.all([
      state.client.from("enquiry_notes")
        .select("id,body,created_at")
        .eq("work_item_id", workItemId)
        .order("created_at", { ascending: false })
        .limit(50),
      state.client.from("enquiry_activity_events")
        .select("id,event_type,from_status,to_status,created_at")
        .eq("work_item_id", workItemId)
        .order("created_at", { ascending: false })
        .limit(100),
      state.client.from("follow_up_tasks")
        .select("id,title,description,due_at,status,assigned_staff_id,version,created_at")
        .eq("work_item_id", workItemId)
        .order("due_at", { ascending: true })
        .limit(100),
    ]);
    if (notesResult.error) throw notesResult.error;
    if (eventsResult.error) throw eventsResult.error;
    if (followUpsResult.error) throw followUpsResult.error;
    if (!Array.isArray(notesResult.data) || !Array.isArray(eventsResult.data)
      || !Array.isArray(followUpsResult.data)) {
      throw new Error("The enquiry history response was incomplete.");
    }
    return {
      notes: notesResult.data,
      events: eventsResult.data,
      followUps: followUpsResult.data,
    };
  }

  function renderTimeline(target, entries, renderEntry, emptyMessage) {
    target.replaceChildren();
    if (entries.length === 0) {
      target.append(createElement("li", "dashboard-footnote", emptyMessage));
      return;
    }
    entries.forEach((entry) => target.append(renderEntry(entry)));
  }

  function renderNotes(notes) {
    renderTimeline(byId("note-list"), notes, (note) => {
      const entry = createElement("li", "timeline-entry");
      entry.append(
        createElement("p", "", note.body),
        createElement("time", "", formatDate(note.created_at, true)),
      );
      return entry;
    }, "No internal notes yet.");
  }

  function renderActivity(events) {
    renderTimeline(byId("activity-list"), events, (event) => {
      let description = formatWorkflowLabel(event.event_type);
      if (event.event_type === "status_changed") {
        description = `Status changed from ${formatWorkflowLabel(event.from_status)} to ${formatWorkflowLabel(event.to_status)}`;
      }
      const entry = createElement("li", "timeline-entry");
      entry.append(
        createElement("p", "", description),
        createElement("time", "", formatDate(event.created_at, true)),
      );
      return entry;
    }, "No activity recorded yet.");
  }

  function renderFollowUps(followUps, item) {
    renderTimeline(byId("follow-up-list"), followUps, (task) => {
      const entry = createElement("li", "timeline-entry");
      const heading = createElement("div", "timeline-entry-heading");
      heading.append(createElement("p", "", task.title));
      if (task.status === "pending"
        && (state.role === "admin" || task.assigned_staff_id === state.user.id)) {
        const complete = createElement("button", "follow-up-complete", "Complete");
        complete.type = "button";
        complete.addEventListener("click", () => completeFollowUp(task, complete));
        heading.append(complete);
      }
      entry.append(heading);
      if (task.description) entry.append(createElement("p", "", task.description));
      entry.append(
        createElement("p", "dashboard-footnote",
          `${formatWorkflowLabel(task.status)} · Due ${formatDate(task.due_at, true)}`),
        createElement("time", "", `Created ${formatDate(task.created_at, true)}`),
      );
      return entry;
    }, "No follow-ups yet.");

    const followUpForm = byId("follow-up-form");
    const cannotAssign = state.role === "admin" && !item.assigned_staff_id;
    followUpForm.querySelector('button[type="submit"]').disabled = cannotAssign;
    byId("follow-up-title").disabled = cannotAssign;
    byId("follow-up-description").disabled = cannotAssign;
    byId("follow-up-due").disabled = cannotAssign;
    let help = byId("follow-up-assignment-help");
    if (cannotAssign) {
      followUpForm.setAttribute("aria-describedby", "follow-up-assignment-help");
      if (!help) {
        help = createElement("p", "dashboard-footnote",
          "Assign this enquiry to active Staff before creating a follow-up.");
        help.id = "follow-up-assignment-help";
        followUpForm.append(help);
      }
      help.hidden = false;
    } else {
      followUpForm.removeAttribute("aria-describedby");
      if (help) help.hidden = true;
    }
  }

  function populateStatusTransitions(item) {
    const select = byId("status-target");
    select.replaceChildren();
    const transitions = getAllowedStatusTransitions(item.source_type, item.status, state.role === "admin");
    transitions.forEach((transition) => {
      const option = createElement("option", "", formatWorkflowLabel(transition.value));
      option.value = transition.value;
      option.dataset.requiresReason = String(transition.requiresReason);
      select.append(option);
    });
    const noTransitions = transitions.length === 0;
    if (noTransitions) {
      const option = createElement("option", "", "No status changes available");
      option.value = "";
      select.append(option);
    }
    byId("status-submit").disabled = noTransitions;
    updateReasonRequirement();
  }

  function updateActionAvailability() {
    const item = state.items.find((candidate) => candidate.id === state.selectedId);
    if (!item) return;
    byId("assignment-form").querySelector('button[type="submit"]').disabled =
      state.role !== "admin" || state.staffIds.length === 0;
    byId("priority-form").querySelector('button[type="submit"]').disabled =
      state.role !== "admin";
    byId("status-submit").disabled =
      getAllowedStatusTransitions(item.source_type, item.status, state.role === "admin").length === 0;
    byId("follow-up-form").querySelector('button[type="submit"]').disabled =
      state.role === "admin" && !item.assigned_staff_id;
  }

  function updateReasonRequirement() {
    const option = byId("status-target").selectedOptions[0];
    const required = Boolean(option && option.dataset.requiresReason === "true");
    byId("status-reason").required = required;
    byId("reason-required-label").textContent = required ? "(required)" : "(required when reopening)";
  }

  function populateAssignment(item) {
    const select = byId("assignment-user");
    select.replaceChildren();
    const placeholder = createElement("option", "", "Choose active Staff account");
    placeholder.value = "";
    placeholder.disabled = true;
    select.append(placeholder);

    if (item.assigned_staff_id && !state.staffIds.includes(item.assigned_staff_id)) {
      const current = state.staffDirectory.find((staff) => staff.user_id === item.assigned_staff_id);
      const existing = createElement(
        "option",
        "",
        `Current assignee · ${current ? formatStaffDirectoryLabel(current) : item.assigned_staff_id}`,
      );
      existing.value = item.assigned_staff_id;
      existing.dataset.inactive = "true";
      select.append(existing);
    }
    state.staffDirectory
      .filter((staff) => staff.role === "staff" && staff.is_active)
      .forEach((staff) => {
        const option = createElement("option", "", formatStaffDirectoryLabel(staff));
        option.value = staff.user_id;
        select.append(option);
      });
    select.value = item.assigned_staff_id || "";
    byId("assignment-form").querySelector('button[type="submit"]').disabled =
      state.staffIds.length === 0;
  }

  async function selectWorkItem(id) {
    const item = state.items.find((candidate) => candidate.id === id);
    if (!item) return;
    state.selectedId = id;
    renderList();
    byId("empty-detail").hidden = true;
    byId("active-detail").hidden = false;
    byId("detail-type").textContent = formatWorkflowLabel(item.source_type);
    byId("detail-title").textContent = itemTitle(item);
    byId("detail-status").textContent = formatWorkflowLabel(item.status);
    byId("detail-meta").textContent =
      `Received ${formatDate(item.source && item.source.created_at || item.created_at, true)} · Updated ${formatDate(item.updated_at, true)}`;
    renderSource(item.source_type, item.source);
    appendField("Priority", `Priority ${item.priority}`);
    const assignedStaff = state.staffDirectory.find(
      (staff) => staff.user_id === item.assigned_staff_id,
    );
    appendField("Assignment", state.role === "admin"
      ? (assignedStaff ? formatStaffDirectoryLabel(assignedStaff) : item.assigned_staff_id || "Unassigned")
      : "Assigned to you");
    byId("admin-controls").hidden = state.role !== "admin";
    byId("priority-value").value = String(item.priority);
    if (state.role === "admin") populateAssignment(item);
    byId("status-form").reset();
    populateStatusTransitions(item);
    updateActionAvailability();
    byId("follow-up-form").reset();

    const requestId = ++state.detailRequest;
    try {
      const history = await loadActivity(id);
      if (requestId !== state.detailRequest) return true;
      renderNotes(history.notes);
      renderActivity(history.events);
      renderFollowUps(history.followUps, item);
      setStatus("Enquiry details loaded.", "success");
      return true;
    } catch (error) {
      if (requestId === state.detailRequest) {
        setStatus(`Enquiry history could not be loaded: ${getErrorMessage(error)}`, "error");
      }
      return false;
    }
  }

  async function completeFollowUp(task, button) {
    button.disabled = true;
    try {
      const { error } = await state.client.rpc("complete_gts_follow_up", {
        p_task_id: task.id,
        p_expected_version: task.version,
      });
      if (error) throw error;
    } catch (error) {
      try {
        await loadWorkItems(state.selectedId);
      } catch (refreshError) {
        setStatus(
          `Follow-up could not be completed: ${getErrorMessage(error)}. The view could not be refreshed: ${getErrorMessage(refreshError)}`,
          "error",
        );
        button.disabled = false;
        return;
      }
      setStatus(`Follow-up could not be completed: ${getErrorMessage(error)}`, "error");
      button.disabled = false;
      return;
    }

    try {
      const historyLoaded = await loadWorkItems(state.selectedId);
      setStatus(
        historyLoaded
          ? "Follow-up completed."
          : "Follow-up completed, but enquiry history could not be loaded.",
        historyLoaded ? "success" : "error",
      );
    } catch (error) {
      setStatus(
        `Follow-up completed, but the view could not be refreshed: ${getErrorMessage(error)}`,
        "error",
      );
    } finally {
      button.disabled = false;
    }
  }

  async function runMutation(form, operation, successMessage, errorPrefix) {
    setFormBusy(form, true);
    try {
      try {
        const { error } = await operation();
        if (error) throw error;
      } catch (error) {
        try {
          await loadWorkItems(state.selectedId);
        } catch (refreshError) {
          setStatus(
            `${errorPrefix}: ${getErrorMessage(error)}. The view could not be refreshed: ${getErrorMessage(refreshError)}`,
            "error",
          );
          return;
        }
        setStatus(`${errorPrefix}: ${getErrorMessage(error)}`, "error");
        return;
      }

      try {
        const historyLoaded = await loadWorkItems(state.selectedId);
        setStatus(
          historyLoaded
            ? successMessage
            : `${successMessage} The change was saved, but enquiry history could not be loaded.`,
          historyLoaded ? "success" : "error",
        );
      } catch (error) {
        setStatus(
          `${successMessage} The change was saved, but the view could not be refreshed: ${getErrorMessage(error)}`,
          "error",
        );
      }
    } finally {
      setFormBusy(form, false);
      updateActionAvailability();
    }
  }

  function bindForms() {
    byId("status-target").addEventListener("change", updateReasonRequirement);

    const inviteForm = byId("invite-staff-form");
    inviteForm.addEventListener("submit", async (event) => {
      event.preventDefault();
      const email = byId("invite-staff-email").value.trim();
      setFormBusy(inviteForm, true);
      setStatus("Sending Staff invitation…", "info");
      try {
        const { data, error } = await state.client.functions.invoke("invite-staff", {
          body: { email },
        });
        if (error) throw error;
        if (!data || data.ok !== true) {
          throw new Error("The invitation service returned an incomplete response.");
        }
        inviteForm.reset();
        try {
          await loadStaffDirectory();
        } catch (error) {
          setStatus(
            `Invitation sent to ${email}, but the Staff list could not be refreshed: ${getErrorMessage(error)}`,
            "error",
          );
          return;
        }
        setStatus(`Staff invitation sent to ${email}.`, "success");
      } catch (error) {
        setStatus(`Staff invitation failed: ${await getFunctionErrorMessage(error)}`, "error");
      } finally {
        setFormBusy(inviteForm, false);
      }
    });

    const directoryBody = byId("staff-directory-body");
    directoryBody.addEventListener("click", (event) => {
      const target = event.target;
      const button = target instanceof Element ? target.closest("[data-save-staff]") : null;
      if (button instanceof HTMLButtonElement) {
        saveStaffAccess(button);
      }
    });
    directoryBody.addEventListener("change", (event) => {
      const target = event.target;
      if (target instanceof HTMLInputElement && target.type === "checkbox") {
        const label = target.closest("label");
        const text = label && label.querySelector("span");
        if (text) text.textContent = target.checked ? "Active" : "Inactive";
      }
    });

    byId("assignment-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const item = state.items.find((candidate) => candidate.id === state.selectedId);
      const staffUserId = byId("assignment-user").value;
      if (!item || !staffUserId) {
        setStatus("Choose an active Staff account before saving the assignment.", "error");
        return;
      }
      runMutation(
        event.currentTarget,
        () => state.client.rpc("assign_gts_enquiry", {
          p_work_item_id: item.id,
          p_expected_version: item.version,
          p_staff_user_id: staffUserId,
        }),
        "Enquiry assigned.",
        "Assignment failed",
      );
    });

    byId("priority-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const item = state.items.find((candidate) => candidate.id === state.selectedId);
      if (!item) return;
      runMutation(
        event.currentTarget,
        () => state.client.rpc("set_gts_enquiry_priority", {
          p_work_item_id: item.id,
          p_expected_version: item.version,
          p_priority: Number(byId("priority-value").value),
        }),
        "Priority updated.",
        "Priority update failed",
      );
    });

    byId("status-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const item = state.items.find((candidate) => candidate.id === state.selectedId);
      const option = byId("status-target").selectedOptions[0];
      if (!item || !option || !option.value) return;
      const reason = byId("status-reason").value.trim();
      if (option.dataset.requiresReason === "true" && !reason) {
        setStatus("A reason is required to reopen this enquiry.", "error");
        byId("status-reason").focus();
        return;
      }
      runMutation(
        event.currentTarget,
        () => state.client.rpc("transition_gts_enquiry", {
          p_work_item_id: item.id,
          p_expected_version: item.version,
          p_to_status: option.value,
          p_reason: reason || null,
        }),
        "Enquiry status updated.",
        "Status update failed",
      );
    });

    byId("note-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const form = event.currentTarget;
      const item = state.items.find((candidate) => candidate.id === state.selectedId);
      const body = byId("note-body").value.trim();
      if (!item || !body) return;
      runMutation(
        form,
        async () => {
          const result = await state.client.rpc("add_gts_enquiry_note", {
            p_work_item_id: item.id,
            p_body: body,
          });
          if (!result.error) form.reset();
          return result;
        },
        "Internal note added.",
        "Note could not be added",
      );
    });

    byId("follow-up-form").addEventListener("submit", (event) => {
      event.preventDefault();
      const form = event.currentTarget;
      const item = state.items.find((candidate) => candidate.id === state.selectedId);
      if (!item) return;
      const assignedStaffId = state.role === "admin" ? item.assigned_staff_id : state.user.id;
      if (!assignedStaffId) {
        setStatus("Assign this enquiry to active Staff before creating a follow-up.", "error");
        return;
      }
      const dueAt = new Date(byId("follow-up-due").value);
      if (Number.isNaN(dueAt.getTime())) {
        setStatus("Enter a valid follow-up due date and time.", "error");
        byId("follow-up-due").focus();
        return;
      }
      const title = byId("follow-up-title").value.trim();
      const description = byId("follow-up-description").value.trim();
      runMutation(
        form,
        async () => {
          const result = await state.client.rpc("create_gts_follow_up", {
            p_work_item_id: item.id,
            p_assigned_staff_id: assignedStaffId,
            p_title: title,
            p_description: description || null,
            p_due_at: dueAt.toISOString(),
            p_remind_at: null,
          });
          if (!result.error) form.reset();
          return result;
        },
        "Follow-up created.",
        "Follow-up could not be created",
      );
    });
  }

  async function initializeSession() {
    if (!config || typeof config.supabaseUrl !== "string"
      || typeof config.publishableKey !== "string") {
      throw new Error("Staff sign-in is not configured. Contact the GTS administrator.");
    }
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

    state.client = window.supabase.createClient(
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
    state.client.auth.onAuthStateChange((event) => {
      if (event === "SIGNED_OUT") window.location.replace("staff-login.html");
    });

    const { data: sessionData, error: sessionError } = await state.client.auth.getSession();
    if (sessionError) throw sessionError;
    if (!sessionData.session) {
      window.location.replace("staff-login.html");
      return false;
    }
    state.user = sessionData.session.user;

    const { data: profile, error: profileError } = await state.client
      .from("staff_profiles")
      .select("role,is_active")
      .eq("user_id", state.user.id)
      .maybeSingle();
    if (profileError) throw profileError;
    if (!profile || profile.is_active !== true || !["admin", "staff"].includes(profile.role)) {
      await state.client.auth.signOut({ scope: "local" });
      window.location.replace("staff-login.html");
      return false;
    }
    state.role = profile.role;

    if (state.role === "admin") {
      const { data: assurance, error: assuranceError } =
        await state.client.auth.mfa.getAuthenticatorAssuranceLevel();
      if (assuranceError) throw assuranceError;
      if (assurance.currentLevel !== "aal2") {
        window.location.replace("staff-login.html");
        return false;
      }

      byId("staff-management-panel").hidden = false;
      await loadStaffDirectory();
    }

    byId("account-name").textContent = state.user.email || "Signed-in account";
    byId("account-role").textContent =
      `Access level: ${state.role === "admin" ? "Admin · MFA verified" : "Staff"}`;
    byId("dashboard-intro").textContent = state.role === "admin"
      ? "Review enquiries, manage Staff access, assign work, and coordinate follow-up."
      : "Review enquiries assigned to you and keep their workflow up to date.";
    return true;
  }

  async function loadStaffDirectory() {
    const { data, error } = await state.client.rpc("list_gts_staff_directory");
    if (error) throw error;
    if (!Array.isArray(data) || data.some((entry) =>
      !entry || typeof entry.user_id !== "string"
      || !["admin", "staff"].includes(entry.role)
      || typeof entry.is_active !== "boolean")) {
      throw new Error("The Staff directory response was incomplete.");
    }

    state.staffDirectory = data
      .slice()
      .sort((left, right) => formatStaffDirectoryLabel(left).localeCompare(formatStaffDirectoryLabel(right)));
    state.staffIds = state.staffDirectory
      .filter((entry) => entry.role === "staff" && entry.is_active)
      .map((entry) => entry.user_id);
    renderStaffDirectory();
    const selectedItem = state.items.find((item) => item.id === state.selectedId);
    if (selectedItem) {
      populateAssignment(selectedItem);
      updateActionAvailability();
    }
  }

  function renderStaffDirectory() {
    const body = byId("staff-directory-body");
    body.replaceChildren();
    if (state.staffDirectory.length === 0) {
      const row = createElement("tr", "");
      const cell = createElement("td", "staff-empty-row", "No Staff accounts yet.");
      cell.colSpan = 4;
      row.append(cell);
      body.append(row);
      return;
    }

    state.staffDirectory.forEach((staff) => {
      const row = createElement("tr", "");
      row.dataset.userId = staff.user_id;
      const label = formatStaffDirectoryLabel(staff);
      const account = createElement("td", "staff-account-label", label);
      const roleCell = createElement("td", "");
      const role = createElement("select", "staff-role-select");
      role.setAttribute("aria-label", `Role for ${label}`);
      [
        ["staff", "Staff"],
        ["admin", "Admin"],
      ].forEach(([value, name]) => {
        const option = createElement("option", "", name);
        option.value = value;
        role.append(option);
      });
      role.value = staff.role;
      roleCell.append(role);

      const accessCell = createElement("td", "");
      const accessLabel = createElement("label", "staff-access-toggle");
      const active = createElement("input", "");
      active.type = "checkbox";
      active.checked = staff.is_active;
      active.setAttribute("aria-label", `Active access for ${label}`);
      accessLabel.append(active, createElement("span", "", staff.is_active ? "Active" : "Inactive"));
      accessCell.append(accessLabel);

      const actionCell = createElement("td", "");
      const save = createElement("button", "staff-row-save", "Save changes");
      save.type = "button";
      save.dataset.saveStaff = "true";
      const isSelf = staff.user_id === state.user.id;
      if (isSelf) {
        role.disabled = true;
        active.disabled = true;
        save.disabled = true;
        save.title = "You cannot change your own Admin access.";
      }
      actionCell.append(save);
      row.append(account, roleCell, accessCell, actionCell);
      body.append(row);
    });
  }

  async function saveStaffAccess(button) {
    const row = button.closest("tr");
    const staff = row && state.staffDirectory.find(
      (entry) => entry.user_id === row.dataset.userId,
    );
    if (!staff || staff.user_id === state.user.id) {
      setStatus("You cannot change your own Admin access.", "error");
      return;
    }

    const role = row.querySelector(".staff-role-select").value;
    const isActive = row.querySelector('input[type="checkbox"]').checked;
    if (!["admin", "staff"].includes(role)) {
      setStatus("Choose a valid Staff role.", "error");
      return;
    }
    if (role === staff.role && isActive === staff.is_active) {
      setStatus("There are no Staff access changes to save.", "info");
      return;
    }
    if (role === "admin" && staff.role !== "admin"
      && !window.confirm(`Promote ${formatStaffDirectoryLabel(staff)} to Admin? Admin access requires MFA.`)) {
      return;
    }
    if (!isActive && staff.is_active
      && !window.confirm(`Deactivate ${formatStaffDirectoryLabel(staff)}? They will lose GTS staff access.`)) {
      return;
    }

    button.disabled = true;
    button.textContent = "Saving…";
    try {
      const { error } = await state.client.rpc("manage_gts_staff_profile", {
        p_user_id: staff.user_id,
        p_role: role,
        p_is_active: isActive,
      });
      if (error) throw error;
      try {
        await loadStaffDirectory();
      } catch (error) {
        setStatus(
          `Access was updated for ${formatStaffDirectoryLabel(staff)}, but the Staff list could not be refreshed: ${getErrorMessage(error)}`,
          "error",
        );
        return;
      }
      setStatus(`Access updated for ${formatStaffDirectoryLabel(staff)}.`, "success");
    } catch (error) {
      setStatus(`Staff access could not be updated: ${getErrorMessage(error)}`, "error");
      renderStaffDirectory();
    } finally {
      if (button.isConnected) button.disabled = false;
    }
  }

  async function signOut() {
    byId("sign-out").disabled = true;
    try {
      const { error } = await state.client.auth.signOut({ scope: "local" });
      if (error) throw error;
      window.location.replace("staff-login.html");
    } catch (error) {
      setStatus(`Sign-out could not be completed: ${getErrorMessage(error)}`, "error");
      byId("sign-out").disabled = false;
    }
  }

  byId("search-input").addEventListener("input", renderList);
  byId("status-filter").addEventListener("change", renderList);
  byId("refresh-button").addEventListener("click", () => {
    loadWorkItems(state.selectedId).catch((error) => {
      setStatus(`Enquiries could not be refreshed: ${getErrorMessage(error)}`, "error");
    });
  });
  byId("previous-page").addEventListener("click", () => {
    if (state.page === 0) return;
    state.page -= 1;
    loadWorkItems("").catch((error) => {
      setStatus(`Enquiries could not be loaded: ${getErrorMessage(error)}`, "error");
    });
  });
  byId("next-page").addEventListener("click", () => {
    if (byId("next-page").disabled) return;
    state.page += 1;
    loadWorkItems("").catch((error) => {
      state.page -= 1;
      setStatus(`Enquiries could not be loaded: ${getErrorMessage(error)}`, "error");
    });
  });
  byId("sign-out").addEventListener("click", signOut);
  bindForms();

  (async () => {
    try {
      if (!await initializeSession()) return;
      const requestedId = new URLSearchParams(window.location.search).get("enquiry") || "";
      await loadWorkItems(requestedId);
    } catch (error) {
      setStatus(`Dashboard could not be opened: ${getErrorMessage(error)}`, "error");
    }
  })();
})();
