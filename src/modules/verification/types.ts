export type VerificationKind = "pcn" | "cac" | "premises";
export type VerificationStatus = "submitted" | "under_review" | "verified" | "rejected" | "revoked";

export type VerificationRow = {
  id: string;
  user_id: string;
  kind: VerificationKind;
  number: string;
  document_key: string | null;
  status: VerificationStatus;
  reason: string | null;
  reviewed_by: string | null;
  reviewed_at: string | null;
  created_at: string;
};
