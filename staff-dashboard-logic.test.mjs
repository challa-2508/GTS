import assert from "node:assert/strict";
import test from "node:test";
import {
  formatStaffDirectoryLabel,
  formatWorkflowLabel,
  getAllowedStatusTransitions,
} from "./staff-dashboard-logic.mjs";

test("contact and tender transitions match the supported workflow", () => {
  assert.deepEqual(
    getAllowedStatusTransitions("contact", "new", false),
    [
      { value: "under_review", requiresReason: false },
      { value: "closed", requiresReason: false },
    ],
  );
  assert.deepEqual(
    getAllowedStatusTransitions("tender", "submitted", false).map((item) => item.value),
    ["awaiting_clarification", "awarded", "not_awarded", "withdrawn"],
  );
  assert.deepEqual(getAllowedStatusTransitions("contact", "unknown", true), []);
});

test("only Admins get reason-required reopen transitions", () => {
  assert.deepEqual(
    getAllowedStatusTransitions("contact", "won", false),
    [],
  );
  assert.deepEqual(
    getAllowedStatusTransitions("contact", "won", true),
    [{ value: "under_review", requiresReason: true }],
  );
  assert.deepEqual(
    getAllowedStatusTransitions("tender", "withdrawn", true),
    [
      { value: "closed", requiresReason: false },
      { value: "qualification", requiresReason: true },
    ],
  );
});

test("workflow labels are readable without changing unknown values", () => {
  assert.equal(formatWorkflowLabel("awaiting_information"), "Awaiting Information");
  assert.equal(formatWorkflowLabel("staff"), "Staff");
  assert.equal(formatWorkflowLabel(null), "");
});

test("staff directory labels prefer names and safely fall back to account identifiers", () => {
  assert.equal(
    formatStaffDirectoryLabel({ display_name: "Asha Rao", email: "asha@example.com" }),
    "Asha Rao · asha@example.com",
  );
  assert.equal(
    formatStaffDirectoryLabel({ display_name: "", email: "staff@example.com" }),
    "staff@example.com",
  );
  assert.equal(
    formatStaffDirectoryLabel({ user_id: "11111111-1111-1111-1111-111111111111" }),
    "11111111-1111-1111-1111-111111111111",
  );
});
