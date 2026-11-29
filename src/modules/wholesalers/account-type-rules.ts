import { conflict } from "../../shared/errors/app-error.js";
import type { AppError } from "../../shared/errors/app-error.js";
import type { DocumentKind, VerificationStatus } from "../verification/types.js";

// How a seller operates. It decides which licence they upload: a business a Premises Licence, an individual a Practice Licence.
// null means they have not said yet, and the account page asks.
export type OperatingAs = "individual" | "business";
export const OPERATING_AS = ["individual", "business"] as const;

export const licenceKindFor = (t: OperatingAs): "premises" | "practice" => (t === "business" ? "premises" : "practice");
export const operatingAsFor = (kind: "premises" | "practice"): OperatingAs => (kind === "premises" ? "business" : "individual");

// A document that is waiting for review or approved. A rejected or withdrawn one is history, so it holds nothing in place.
export const ACTIVE: VerificationStatus[] = ["submitted", "under_review", "verified"];

// What a seller may upload, by how they operate. Other (supporting) documents are open to everyone. Pure, so it is tested.
export function checkSellerDocument(operatingAs: OperatingAs | null, kind: DocumentKind): AppError | null {
  if (kind === "other") return null;
  if (!operatingAs) return conflict("Tell us whether you sell as an individual or as a business before you upload your licence.", "account_type_required");
  if (kind === "cac") return operatingAs === "business" ? null : conflict("A CAC certificate is for businesses.", "wrong_document_for_account_type");
  if (kind === licenceKindFor(operatingAs)) return null;
  return conflict(
    operatingAs === "business" ? "You sell as a business, so upload your Premises Licence." : "You sell as an individual, so upload your Practice Licence.",
    "wrong_document_for_account_type",
  );
}
