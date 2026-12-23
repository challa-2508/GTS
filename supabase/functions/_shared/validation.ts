import { HttpError } from "./errors.ts";

export const MAX_BODY_BYTES = 32 * 1024;
export const PRIVACY_NOTICE_VERSION = "gts-enquiry-privacy-v1";

export const tenderCategories = [
  "Timber & Sheet Materials",
  "Thermal & Acoustic Insulation",
  "Sanitaryware & Washrooms",
  "Commercial Furniture & FF&E",
  "Electrical & MEP",
  "Bespoke & Manufactured",
  "High-Volume Sourcing",
  "Specialist Assets & Transport",
  "Other sourcing requirement",
] as const;

export const tenderUnits = [
  "Pieces",
  "Tonnes",
  "Metres",
  "Square metres",
  "Cubic metres",
  "Other",
] as const;

type CommonPayload = {
  company: string;
  contactName: string;
  email: string;
  privacyAcknowledged: true;
  turnstileToken: string;
};

export type ContactPayload = CommonPayload & {
  project?: string;
  requirement: string;
  quantityScope?: string;
  deliveryLocation?: string;
  requiredDate?: string;
};

export type TenderPayload = CommonPayload & {
  project: string;
  reference?: string;
  telephone?: string;
  requirementTitle: string;
  requirement: string;
  category?: (typeof tenderCategories)[number];
  estimatedQuantity: number;
  unit?: (typeof tenderUnits)[number];
  deliveryLocation: string;
  requiredDeliveryDate: string;
  tenderClosingDate: string;
};

const contactKeys = new Set([
  "company",
  "project",
  "contactName",
  "email",
  "requirement",
  "quantityScope",
  "deliveryLocation",
  "requiredDate",
  "privacyAcknowledged",
  "turnstileToken",
]);

const tenderKeys = new Set([
  "company",
  "project",
  "reference",
  "contactName",
  "email",
  "telephone",
  "requirementTitle",
  "requirement",
  "category",
  "estimatedQuantity",
  "unit",
  "deliveryLocation",
  "requiredDeliveryDate",
  "tenderClosingDate",
  "privacyAcknowledged",
  "turnstileToken",
]);

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function rejectUnknownKeys(value: Record<string, unknown>, allowed: Set<string>) {
  const unknown = Object.keys(value).filter((key) => !allowed.has(key));
  if (unknown.length) {
    throw new HttpError(400, "VALIDATION_FAILED", "The request contains unsupported fields.", {
      [unknown[0]]: "This field is not accepted.",
    });
  }
}

function text(
  value: unknown,
  field: string,
  required: boolean,
  maxLength: number,
): string | undefined {
  if (value === undefined || value === null || value === "") {
    if (required) throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: "This field is required.",
    });
    return undefined;
  }
  if (typeof value !== "string") {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: "Enter text for this field.",
    });
  }
  const normalized = value.trim();
  if (!normalized && required) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: "This field is required.",
    });
  }
  if (normalized.length > maxLength) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: `Use no more than ${maxLength} characters.`,
    });
  }
  return normalized || undefined;
}

function email(value: unknown): string {
  const normalized = text(value, "email", true, 254)!.toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalized)) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      email: "Enter a valid email address.",
    });
  }
  return normalized;
}

function date(value: unknown, field: string, required: boolean): string | undefined {
  const normalized = text(value, field, required, 10);
  if (normalized === undefined) return undefined;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(normalized)) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: "Use a valid date.",
    });
  }
  const parsed = new Date(`${normalized}T00:00:00.000Z`);
  if (Number.isNaN(parsed.valueOf()) || parsed.toISOString().slice(0, 10) !== normalized) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      [field]: "Use a valid date.",
    });
  }
  return normalized;
}

function common(value: Record<string, unknown>) {
  const acknowledged = value.privacyAcknowledged === true;
  if (!acknowledged) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please acknowledge the Privacy Notice.", {
      privacyAcknowledged: "Acknowledgement is required.",
    });
  }

  const token = text(value.turnstileToken, "turnstileToken", true, 2048)!;
  return {
    company: text(value.company, "company", true, 200)!,
    contactName: text(value.contactName, "contactName", true, 200)!,
    email: email(value.email),
    privacyAcknowledged: true as const,
    turnstileToken: token,
  };
}

export function validateContactPayload(input: unknown): ContactPayload {
  if (!isRecord(input)) {
    throw new HttpError(400, "VALIDATION_FAILED", "The request body must be a JSON object.");
  }
  rejectUnknownKeys(input, contactKeys);
  return {
    ...common(input),
    project: text(input.project, "project", false, 200),
    requirement: text(input.requirement, "requirement", true, 5000)!,
    quantityScope: text(input.quantityScope, "quantityScope", false, 500),
    deliveryLocation: text(input.deliveryLocation, "deliveryLocation", false, 300),
    requiredDate: date(input.requiredDate, "requiredDate", false),
  };
}

export function validateTenderPayload(input: unknown, now = new Date()): TenderPayload {
  if (!isRecord(input)) {
    throw new HttpError(400, "VALIDATION_FAILED", "The request body must be a JSON object.");
  }
  rejectUnknownKeys(input, tenderKeys);

  const requiredDeliveryDate = date(input.requiredDeliveryDate, "requiredDeliveryDate", true)!;
  const tenderClosingDate = date(input.tenderClosingDate, "tenderClosingDate", true)!;
  const today = now.toISOString().slice(0, 10);
  if (requiredDeliveryDate < today || tenderClosingDate < today) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted dates.", {
      requiredDeliveryDate: "Dates must not be in the past.",
      tenderClosingDate: "Dates must not be in the past.",
    });
  }
  if (tenderClosingDate >= requiredDeliveryDate) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted dates.", {
      tenderClosingDate: "The closing date must be before the required delivery date.",
    });
  }

  const quantity = input.estimatedQuantity;
  if (
    typeof quantity !== "number"
    || !Number.isInteger(quantity)
    || quantity < 1
    || quantity > 2_147_483_647
  ) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      estimatedQuantity: "Enter a whole number between 1 and 2,147,483,647.",
    });
  }
  const category = text(input.category, "category", false, 100);
  if (category && !tenderCategories.includes(category as (typeof tenderCategories)[number])) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      category: "Choose a listed category.",
    });
  }
  const unit = text(input.unit, "unit", false, 50);
  if (unit && !tenderUnits.includes(unit as (typeof tenderUnits)[number])) {
    throw new HttpError(400, "VALIDATION_FAILED", "Please check the submitted fields.", {
      unit: "Choose a listed unit.",
    });
  }

  return {
    ...common(input),
    project: text(input.project, "project", true, 200)!,
    reference: text(input.reference, "reference", false, 100),
    telephone: text(input.telephone, "telephone", false, 40),
    requirementTitle: text(input.requirementTitle, "requirementTitle", true, 250)!,
    requirement: text(input.requirement, "requirement", true, 10000)!,
    category: category as TenderPayload["category"],
    estimatedQuantity: quantity,
    unit: unit as TenderPayload["unit"],
    deliveryLocation: text(input.deliveryLocation, "deliveryLocation", true, 500)!,
    requiredDeliveryDate,
    tenderClosingDate,
  };
}
