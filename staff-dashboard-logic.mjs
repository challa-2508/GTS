const transitions = {
  contact: {
    new: ["under_review", "closed"],
    under_review: ["in_progress", "awaiting_information", "closed"],
    in_progress: ["awaiting_information", "quoted", "won", "lost", "closed"],
    awaiting_information: ["under_review", "in_progress", "closed"],
    quoted: ["in_progress", "won", "lost", "closed"],
  },
  tender: {
    new: ["qualification", "withdrawn", "closed"],
    qualification: ["bid_decision", "withdrawn", "closed"],
    bid_decision: ["preparing", "not_awarded", "withdrawn"],
    preparing: ["submitted", "awaiting_clarification", "withdrawn", "closed"],
    submitted: ["awaiting_clarification", "awarded", "not_awarded", "withdrawn"],
    awaiting_clarification: ["submitted", "awarded", "not_awarded", "withdrawn"],
    awarded: ["closed"],
    not_awarded: ["closed"],
    withdrawn: ["closed"],
  },
};

const terminalStatuses = new Set([
  "closed",
  "won",
  "lost",
  "awarded",
  "not_awarded",
  "withdrawn",
]);

export function getAllowedStatusTransitions(sourceType, status, isAdmin) {
  const allowed = transitions[sourceType] && transitions[sourceType][status]
    ? transitions[sourceType][status].map((value) => ({ value, requiresReason: false }))
    : [];

  if (isAdmin && terminalStatuses.has(status)) {
    allowed.push({
      value: sourceType === "contact" ? "under_review" : "qualification",
      requiresReason: true,
    });
  }

  return allowed;
}

export function formatWorkflowLabel(value) {
  return typeof value === "string"
    ? value.split("_").map((part) => part.charAt(0).toUpperCase() + part.slice(1)).join(" ")
    : "";
}

export function formatStaffDirectoryLabel(staff) {
  if (!staff || typeof staff !== "object") return "";
  const name = typeof staff.display_name === "string" ? staff.display_name.trim() : "";
  const email = typeof staff.email === "string" ? staff.email.trim() : "";
  if (name && email) return `${name} · ${email}`;
  return name || email || staff.user_id || "";
}
